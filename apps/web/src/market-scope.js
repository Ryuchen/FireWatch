import {marketFor, markets, normalizeTicker} from './state.js';
export {marketFor};

export let selectedMarket = 'CN';
export function setMarket(code) {
  if (Object.hasOwn(markets, code)) selectedMarket = code;
}
export const inMarket = (symbol) => marketFor(symbol) === selectedMarket;
export const marketRows = (rows) => rows.filter(({symbol}) => inMarket(symbol));
export const marketName = () => markets[selectedMarket][0];
export const marketCurrency = () => markets[selectedMarket][1];

export function runSymbols(turn) {
  return [...new Set([...(turn.archive?.symbols ?? []), ...(turn.resolvedSymbols ?? []),
    ...(turn.requestedScope?.symbols ?? []), ...(turn.artifact?.rows ?? []).map(row => row.symbol),
    ...(turn.records ?? []).filter(row => row.channel !== 'benchmark').map(row => row.symbol)].filter(symbol => typeof symbol === 'string').map(normalizeTicker).filter(Boolean))];
}
