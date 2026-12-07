// Adapted from Lucian UX/UI Prompt #039, MIT License (c) 2026 Seokwoooo. https://lucianlabs.dev/uxui-prompt/
export function mountMarketSegments(track) {
  track.classList.add('market-segments');
  const buttons = () => [...track.querySelectorAll('button:not([hidden]):not(:disabled)')];
  function movePill() {
    const current = track.querySelector('button[aria-selected="true"]:not([hidden]), button[aria-pressed="true"]:not([hidden])');
    track.toggleAttribute('data-puck', Boolean(current?.offsetWidth));
    if (!current?.offsetWidth) return;
    track.style.setProperty('--segment-x', current.offsetLeft + 'px');
    track.style.setProperty('--segment-y', current.offsetTop + 'px');
    track.style.setProperty('--segment-w', current.offsetWidth + 'px');
    track.style.setProperty('--segment-h', current.offsetHeight + 'px');
  }
  new ResizeObserver(movePill).observe(track);
  new MutationObserver(movePill).observe(track, {subtree: true, childList: true, attributes: true,
    attributeFilter: ['aria-selected', 'aria-pressed', 'hidden', 'disabled']});
  if (track.getAttribute('role') !== 'tablist') track.addEventListener('keydown', event => {
    const available = buttons(), index = available.indexOf(event.target);
    if (index < 0 || event.altKey || event.ctrlKey || event.metaKey) return;
    const steps = {ArrowRight: 1, ArrowLeft: -1, Home: -available.length, End: available.length};
    if (!Object.hasOwn(steps, event.key)) return;
    const next = available[Math.min(available.length - 1, Math.max(0, index + steps[event.key]))];
    event.preventDefault();
    next.focus();
    next.click();
  });
  movePill();
}
