"""Size an opening buy against the cash budget and the account's marked CNY exposure."""

from decimal import Decimal

from firewatch_paper import cents


EXPOSURES = ("stock_exposure_pct", "group_exposure_pct", "gross_exposure_pct")


def has_exposure_limit(rules):
    return any(key in rules for key in EXPOSURES)


def matched_entry(audit, opening, quantity, amount, fee):
    """Keep the original limit-order approval, and mark the actual IOC quantity at the same opening basis."""
    marked = cents(opening * quantity)
    nav = audit["nav_before"] + marked - amount - fee
    limits = []
    for limit in audit["limits"]:
        after = limit["before"] + (marked if limit["includes_order"] else 0)
        ceiling = nav * int(Decimal(str(limit["pct"])) * 100) // 10000
        if after > ceiling:
            raise ValueError("实际撮合后的开盘敞口超限")
        limits.append({**limit, "after": after, "ceiling": ceiling})
    return {**audit, "limits": limits, "nav_after": nav, "matched_quantity": quantity,
            "matched_amount": amount, "matched_fee": fee, "matched_open_value": marked}


def largest_lot(count, accepts):
    low, high = 0, count
    while low < high:
        middle = (low + high + 1) // 2
        if accepts(middle):
            low = middle
        else:
            high = middle - 1
    return low


def budget_fit_lots(price, lot, budget, fee_for):
    """Largest share count whose gross plus fees fit within the budget; 0 when even one lot does not."""
    quantity = min(10_000_000, int(Decimal(max(0, budget)) / 100 / price / lot) * lot)
    while quantity:
        gross = cents(price * quantity)
        if gross + fee_for(gross) <= budget:
            return quantity
        quantity -= lot
    return 0


def sized_entry(symbol, price, budget, cash, positions, marks, mark_issues, memberships, rules, fee_for):
    """Amounts are cents. Mark every existing lot at its verified open; fees reduce the post-buy NAV."""
    lot = rules["lot"]
    def cost(lots):
        if not lots:
            return 0, 0
        amount = cents(price * (lots * lot))
        return amount, fee_for(amount)

    max_lots = min(10_000_000 // lot, int(Decimal(max(0, budget)) / 100 / price / lot))
    requested = largest_lot(max_lots, lambda n: sum(cost(n)) <= budget)
    audit = {"cash_before": cash, "budget": max(0, budget), "requested_quantity": requested * lot,
             "approved_quantity": 0, "nav_before": None, "nav_after": None, "limits": []}
    values = {stock: cents(marks[stock] * positions[stock]) for stock in positions if stock in marks}
    audit["holdings"] = [{"symbol": stock, "quantity": positions[stock], "value": values.get(stock),
                          "open": format(marks[stock], "f") if stock in marks else None,
                          "groups": memberships.get(stock, [])} for stock in sorted(positions)]
    missing = [{"symbol": stock, "reason": mark_issues.get(stock, "缺少可核验的当日开盘价")}
               for stock in sorted(positions) if stock not in marks]
    if missing:
        audit["missing_marks"] = missing
        return 0, "现有持仓开盘估值待核对", audit
    market_value = sum(values.values())
    nav = cash + market_value
    audit.update(market_before=market_value, nav_before=nav, nav_after=nav)
    if nav <= 0:
        return 0, "人民币账户开盘净值不足", audit
    groups = memberships.get(symbol, [])
    if "group_exposure_pct" in rules and not groups:
        return 0, "缺少标的在信号日的板块成分依据", audit

    def add_limit(key, name, before, includes_order):
        audit["limits"].append({"key": key, "name": name, "pct": rules[key], "before": before,
                                "includes_order": includes_order})

    if "stock_exposure_pct" in rules:
        for stock in sorted(values.keys() | {symbol}):
            add_limit("stock_exposure_pct", stock, values.get(stock, 0), stock == symbol)
    if "group_exposure_pct" in rules:
        group_values = dict.fromkeys(groups, 0)
        for stock, value in values.items():
            for group in set(memberships.get(stock, ())):
                group_values[group] = group_values.get(group, 0) + value
        for group, value in sorted(group_values.items()):
            add_limit("group_exposure_pct", group, value, group in groups)
    if "gross_exposure_pct" in rules:
        add_limit("gross_exposure_pct", "账户总持仓", market_value, True)
    caps = [int(Decimal(str(limit["pct"])) * 100) for limit in audit["limits"]]

    def exposure(limit, amount):
        return limit["before"] + (amount if limit["includes_order"] else 0)

    def fits(lots):
        amount, fee = cost(lots)
        return all(exposure(limit, amount) <= (nav - fee) * bps // 10000
                   for limit, bps in zip(audit["limits"], caps))

    approved = largest_lot(requested, fits)
    requested_amount, requested_fee = cost(requested)
    amount, fee = cost(approved)
    excessive_fee = fee > amount
    if excessive_fee:
        approved = amount = fee = 0
    bound = []
    for limit, bps in zip(audit["limits"], caps):
        exceeded = requested > 0 and exposure(limit, requested_amount) > (nav - requested_fee) * bps // 10000
        limit.update(after=exposure(limit, amount), ceiling=(nav - fee) * bps // 10000, binding=exceeded)
        if exceeded:
            bound.append(limit["name"])
    audit.update(approved_quantity=approved * lot, nav_after=nav - fee)
    if excessive_fee:
        return 0, "费用超过成交金额", audit
    if not requested:
        return 0, "可用预算不足一手", audit
    if not approved:
        return 0, "敞口额度不足一手 · " + "、".join(bound), audit
    return approved * lot, None, audit
