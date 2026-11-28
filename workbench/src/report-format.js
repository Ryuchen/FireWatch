export function safeReportLink(raw) {
  if (typeof raw !== 'string' || /[\u0000-\u001f\u007f]/.test(raw)) return null;
  if (raw.startsWith('#')) return raw.length > 1 ? raw : null;
  try {
    const url = new URL(raw);
    return ['https:', 'http:'].includes(url.protocol) && !url.username && !url.password ? url.href : null;
  } catch {
    return null;
  }
}

function plainLine(value) {
  return value.trim().replace(/[\\`*_\[\]<>|]/g, '\\$&');
}

function legacyMarkdown(text, base = 1) {
  const [first, ...lines] = text.trim().split(/\r?\n/);
  const label = /^【([^】]+)】$/.exec(first);
  if (!label) return null;
  const body = ["#".repeat(base) + ' ' + plainLine(label[1]), ''];
  let group = '';
  function heading(depth, title) {
    body.push('', '#'.repeat(base + depth) + ' ' + plainLine(title), '');
  }
  function section(id, title) {
    if (group === id) return;
    group = id;
    heading(1, title);
  }
  for (const line of lines) {
    const value = line.trim();
    if (!value) {
      if (body.at(-1) !== '') body.push('');
    } else if (value === '复核口径') {
      section('method', value);
    } else if (value.startsWith('基本面与合同证据')) {
      section('fundamentals', '基本面与合同证据');
      if (value.includes(' · ')) body.push('- ' + plainLine(value.slice(value.indexOf(' · ') + 3)));
    } else if (value.startsWith('排除 ')) {
      section('excluded', '未纳入标的');
      heading(2, value);
    } else if (/^\d+\.\s/.test(value)) {
      section('candidates', '候选与逐股分析');
      heading(2, value);
    } else if (/^(?:sh|sz|bj)\d{6}(?:\s.*)?$/i.test(value)) {
      if (!group || group === 'summary') section('instruments', '逐股观察');
      heading(2, value);
    } else {
      if (!group) section('summary', '研究摘要');
      body.push('- ' + plainLine(value.replace(/^•\s*/, '')));
    }
  }
  return body.join('\n').trim();
}

export function reportSource(turn, {headingBase = 1} = {}) {
  const text = turn.content ?? '';
  if (turn.reportFile || turn.mode === 'model') return text;
  return legacyMarkdown(text, headingBase) ?? text;
}
