// Pure quote→display transforms (governance G006 stage 2). Leaf module: it
// imports nothing from src/ and holds no state, so the orchestrator and any
// workspace module may depend on it without cycles.
//
// These four were previously defined only in main.js and handed to workspace
// modules as DI parameters; they are now a single canonical leaf. `preferredName`
// deliberately stays in main.js — it reads quotes/catalog/account state rather
// than just the passed quote, so it is not a pure transform (see MAPS D-godfile).

export function priceText(quote) {
  return Number.isFinite(quote?.price) ? quote.price.toFixed(2) : '—';
}

export function changeText(quote) {
  const change = quote?.change_pct;
  return Number.isFinite(change) ? `${change > 0 ? '+' : ''}${change.toFixed(2)}%` : '—';
}

export function changeSign(quote) {
  return quote?.change_pct > 0 ? 'up' : quote?.change_pct < 0 ? 'down' : '';
}

export function quoteTime(quote) {
  if (!quote?.as_of) return '';
  const at = new Date(quote.as_of);
  return Number.isNaN(at.valueOf()) ? '' : new Intl.DateTimeFormat('sv-SE', {
    dateStyle: 'short', timeStyle: 'short', timeZone: 'Asia/Shanghai',
  }).format(at);
}