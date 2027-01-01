// MyEden Group CMS V1.0 · clear button for date boxes (v2027.01.01)
// Phones' and browsers' own date pickers often cannot go back to blank. Every optional date / month / date-time box in the CMS gets a small × that
// empties it (and tells the page, as if the person had cleared it). Not on required, disabled or read-only boxes, boxes narrower than 90px,
// or boxes marked data-noclear.
(function () {
  'use strict';
  const SEL = 'input[type=date]:not([data-dtc]),input[type=month]:not([data-dtc]),input[type=datetime-local]:not([data-dtc]),input[type=week]:not([data-dtc])';
  const eligible = (i) => !i.required && !i.disabled && !i.readOnly && !i.hasAttribute('data-noclear');
  function sync(i) { const w = i.parentElement; if (w && w.classList.contains('dtc')) w.classList.toggle('has', !!i.value && eligible(i)); }
  function enhance(i) {
    i.setAttribute('data-dtc', '1');
    if (i.hasAttribute('data-noclear') || i.closest('.doc-ov')) return;
    const cs = getComputedStyle(i); const wpx = i.getBoundingClientRect().width;
    if (wpx && wpx < 90) return;
    const w = document.createElement('span'); w.className = 'dtc';
    const block = cs.display === 'block' || cs.width === '100%' || (i.parentElement && getComputedStyle(i.parentElement).display.includes('flex') && getComputedStyle(i.parentElement).flexDirection === 'column');
    w.style.display = block ? 'block' : 'inline-block';
    if (cs.flexGrow !== '0' || cs.flexShrink !== '1') w.style.flex = `${cs.flexGrow} ${cs.flexShrink} ${cs.flexBasis}`;
    if (i.style.width) { w.style.width = i.style.width; i.style.width = '100%'; } else if (block) i.style.width = '100%';
    i.parentNode.insertBefore(w, i); w.appendChild(i);
    const b = document.createElement('button'); b.type = 'button'; b.className = 'dtc-x'; b.setAttribute('aria-label', 'Clear date'); b.title = 'Clear'; b.textContent = '×';
    b.addEventListener('mousedown', (e) => e.preventDefault());
    b.addEventListener('click', (e) => {
      e.preventDefault(); e.stopPropagation();
      if (!eligible(i)) return;
      i.value = ''; i.dispatchEvent(new Event('input', { bubbles: true })); i.dispatchEvent(new Event('change', { bubbles: true })); sync(i); i.focus();
    });
    w.appendChild(b);
    ['input', 'change', 'blur'].forEach((ev) => i.addEventListener(ev, () => sync(i)));
    w.addEventListener('pointerenter', () => sync(i));
    sync(i);
  }
  let queued = false;
  const scan = () => { queued = false; document.querySelectorAll(SEL).forEach(enhance); document.querySelectorAll('.dtc > input').forEach(sync); };
  const queue = () => { if (!queued) { queued = true; requestAnimationFrame(scan); } };
  const start = () => { new MutationObserver(queue).observe(document.body, { childList: true, subtree: true }); scan(); };
  if (document.body) start(); else document.addEventListener('DOMContentLoaded', start);
  window.CMS_DATE_CLEAR = { scan };
})();
