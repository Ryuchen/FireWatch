// Pure helpers for multi-select stock capsule pickers (no DOM dependencies).

export function formatCodeUpper(symbol) {
  const raw = String(symbol ?? '').trim();
  const prefixMatch = /^(sh|sz|bj)(\d{6})$/i.exec(raw);
  if (prefixMatch) return `${prefixMatch[2]}.${prefixMatch[1].toUpperCase()}`;
  const suffixMatch = /^(\d{6})\.(sh|sz|bj)$/i.exec(raw);
  if (suffixMatch) return `${suffixMatch[1]}.${suffixMatch[2].toUpperCase()}`;
  return raw.toUpperCase();
}

export function codeForSubmit(symbol) {
  const raw = String(symbol ?? '').trim();
  const prefixMatch = /^(sh|sz|bj)(\d{6})$/i.exec(raw);
  if (prefixMatch) return prefixMatch[1].toUpperCase() + prefixMatch[2];
  return raw.toUpperCase();
}

export function mergeCapsules(existing, incoming) {
  const out = [];
  const seen = new Set();
  for (const item of [...(existing ?? []), ...(incoming ?? [])]) {
    if (!item || !item.symbol) continue;
    const key = String(item.symbol).toLowerCase();
    if (seen.has(key)) continue;
    seen.add(key);
    out.push({symbol: key, name: item.name || String(item.symbol)});
  }
  return out;
}

export function removeCapsule(items, symbol) {
  const key = String(symbol ?? '').toLowerCase();
  return (items ?? []).filter(item => String(item.symbol).toLowerCase() !== key);
}

export function replaceTailToken(text, replacement) {
  const raw = String(text ?? '');
  const parts = raw.split(/([,，、]+)/);
  for (let i = parts.length - 1; i >= 0; i -= 2) {
    if (parts[i].trim()) {
      const tail = parts[i];
      const pos = raw.lastIndexOf(tail);
      const next = raw.slice(0, pos) + replacement + raw.slice(pos + tail.length);
      return replacement ? next : next.replace(/[,，、\s]+$/, '');
    }
  }
  return replacement;
}

export function lastTailToken(text) {
  const parts = String(text ?? '').split(/[,，、]+/);
  return (parts.at(-1) || '').trim();
}

export function universeCapsuleItems(campaign) {
  const symbols = campaign?.symbols ?? [];
  const names = campaign?.names ?? {};
  return symbols.map(symbol => {
    const name = names[symbol] || symbol;
    const code = formatCodeUpper(symbol);
    return {symbol, name, code, label: name === code ? code : `${name} · ${code}`};
  });
}
