import {normalizeTicker, sectorNames} from './state.js';

const sectorAliases = new Map(Object.entries(sectorNames).flatMap(([id, name]) => [[id.toLowerCase(), id], [name.toLowerCase(), id]]));
const separators = /[\n,，、;；]+/;
export const archiveLimit = 50;

export function archiveSector(value) {
  const clean = value.trim().replace(/^['"“”]+|['"“”]+$/g, '').trim();
  return clean.length <= 32 ? sectorAliases.get(clean.toLowerCase()) ?? clean : '';
}

export function sectorLabel(sector) {
  return Object.hasOwn(sectorNames, sector) ? sectorNames[sector] : sector;
}

export function archiveDraft(sectors, symbols) {
  const boards = sectors.split(separators).map(archiveSector).filter(Boolean);
  const parsed = symbols.split(/[\s,，、;；]+/).filter(Boolean).map((value) => ({value, symbol: normalizeTicker(value)}));
  return {sectors: [...new Set(boards)], symbols: [...new Set(parsed.map((item) => item.symbol).filter(Boolean))],
    invalid: parsed.filter((item) => !item.symbol).map((item) => item.value),
    invalidSectors: sectors.split(separators).filter((value) => value.trim() && !archiveSector(value))};
}

export function archiveForReport(report, stocks, catalog) {
  if (Array.isArray(report.archive?.sectors) && Array.isArray(report.archive?.symbols)) {
    const saved = archiveDraft(report.archive.sectors.filter((item) => typeof item === 'string').join('\n'),
      report.archive.symbols.filter((item) => typeof item === 'string').join('\n'));
    return {sectors: saved.sectors.slice(0, archiveLimit), symbols: saved.symbols.slice(0, archiveLimit)};
  }
  const text = report.content.replace(/https?:\/\/[^\s)>]+/gi, '');
  const sectors = new Set();
  const symbols = new Set();
  for (const match of text.matchAll(/^(?:\s*[-*]\s*)?\s*(?:\*\*)?(?:板块|行业|sectors?)(?:\*\*)?\s*[:：]\s*([^\n]+)/gim)) {
    for (const value of match[1].replace(/[\[\]*]/g, '').split(separators)) {
      const sector = archiveSector(value);
      if (sector) sectors.add(sector);
    }
  }
  for (const [id, name] of Object.entries(sectorNames)) {
    if ((id === 'PCB' && /\bPCB\b/i.test(text)) || (id !== 'PCB' && (text.includes(id) || text.includes(name)))) sectors.add(id);
  }
  const pattern = /(?<![A-Z0-9./])(?:(?:SH|SZ|BJ)?[036489]\d{5}(?:\.(?:SZ|SH|SS|BJ))?|\d{1,5}\.HK|(?:NASDAQ:|NYSE:|\$)[A-Z][A-Z0-9-]{0,9})(?![A-Z0-9/]|\.\d)/gi;
  for (const [value] of text.matchAll(pattern)) {
    const symbol = normalizeTicker(value.replace(/^(?:NASDAQ:|NYSE:|\$)/i, ''));
    if (symbol) symbols.add(symbol);
  }
  let codeColumn = -1;
  for (const line of text.split('\n')) {
    if (!line.trim().startsWith('|')) {
      codeColumn = -1;
      const field = /^\s*(?:[-*]\s*)?(?:\*\*)?(?:股票代码|证券代码|tickers?|symbols?)(?:\*\*)?\s*[:：]\s*([^\n]+)/i.exec(line);
      for (const value of field?.[1].replace(/[\[\]*`]/g, '').split(/[\s,，、;；]+/) ?? []) {
        const symbol = normalizeTicker(value);
        if (symbol) symbols.add(symbol);
      }
      continue;
    }
    const cells = line.trim().slice(1).split('|').map((cell) => cell.trim().replace(/[*`]/g, ''));
    const header = cells.findIndex((cell) => /^(?:股票代码|证券代码|ticker|symbol)$/i.test(cell));
    if (header >= 0) codeColumn = header;
    else if (codeColumn >= 0 && cells[codeColumn]) {
      const symbol = normalizeTicker(cells[codeColumn]);
      if (symbol) symbols.add(symbol);
    }
  }
  const uppercaseCodes = new Set(text.match(/\b[A-Z][A-Z0-9-]{1,9}\b/g));
  for (const stock of [...stocks, ...Object.values(catalog).flat()]) {
    const symbol = normalizeTicker(stock.symbol);
    if (!symbol) continue;
    const name = stock.name?.trim();
    if (name && name !== stock.symbol && /[\p{Script=Han}]/u.test(name) && text.includes(name)) symbols.add(symbol);
    if (uppercaseCodes.has(symbol)) symbols.add(symbol);
  }
  return {sectors: [...sectors].slice(0, archiveLimit), symbols: [...symbols].slice(0, archiveLimit)};
}
