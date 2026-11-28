export function enhanceSelectTriggers() {
  if (!CSS.supports('appearance', 'base-select') || !CSS.supports('selector(::picker(select))')) return;
  for (const select of document.querySelectorAll('select:not([multiple], [size])')) {
    const trigger = document.createElement('button');
    trigger.type = 'button';
    trigger.append(document.createElement('selectedcontent'));
    select.prepend(trigger);
  }
}

export function replaceSelectOptions(select, ...options) {
  // Preserve the selected-value display when options are refreshed by the app.
  const trigger = select.firstElementChild;
  if (trigger?.localName === 'button') options.unshift(trigger);
  select.replaceChildren(...options);
}
