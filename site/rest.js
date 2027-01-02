/* The pictures below the first screen. Each is a small piece of Plain that works, and does nothing
   until it is near. What you write in them stays in them. */
import { calm, createEditor } from './editor.js';

export const OUT = 'cubic-bezier(.23,1,.32,1)', $ = (s, el = document) => el.querySelector(s), $$ = (s, el = document) => [...el.querySelectorAll(s)];
export const sleep = ms => new Promise(r => setTimeout(r, ms)), touch = document.documentElement.dataset.on === 'touch';
export const mac = /Mac/.test(navigator.platform);
export let finger = touch;
let pressed = -1e9;
for (const t of ['pointerdown', 'pointerup']) document.addEventListener(t, e => { finger = e.pointerType !== 'mouse'; pressed = e.timeStamp; }, true);

/* ---------- when ---------- */
// fn, once, before the picture is on the screen. Tab may get there first.
const waiting = new Map(), soon = new IntersectionObserver(all => all.forEach(e => e.isIntersecting && wake(e.target)), { rootMargin: '100% 0px' });
function wake(el) { const fn = waiting.get(el); soon.unobserve(el); waiting.delete(el); fn?.(el); }
export function near(selector, fn) { const el = $(selector); waiting.set(el, fn); soon.observe(el); }
addEventListener('keydown', e => { if (e.key === 'Tab') [...waiting.keys()].forEach(wake); }, true);
// fn, once, when nearly all of it has been on the screen for a moment.
export function seen(el, fn) {
  let timer;
  const io = new IntersectionObserver(([e]) => { clearTimeout(timer); if (e.intersectionRatio > .8) timer = setTimeout(() => { io.disconnect(); fn(); }, 350); }, { threshold: [0, .8, 1] });
  io.observe(el);
}

/* ---------- the caret ----------
   The same as in the window above: drawn, and the phone's own by finger. */
// Puts it after `el`'s words, or where you are in them. All of them blink in step.
export function draw(caret, el, typed) {
  const s = getSelection(), on = el.isContentEditable && document.activeElement === el && s.rangeCount, r = document.createRange(), sheet = caret.offsetParent.getBoundingClientRect();
  let node = el.lastChild, off = node?.length ?? 0;
  if (on) [node, off] = [s.focusNode, s.focusOffset];
  if (node?.nodeType === 1) { const before = node.childNodes[off - 1]; [node, off] = before ? [before, before.length] : [node.firstChild, 0]; }   // Safari counts in the element, not in its words
  let q = null;
  if (node?.nodeType === 3 && node.length) {
    r.setStart(node, Math.max(0, off - 1)); r.setEnd(node, Math.max(1, off));
    const all = [...r.getClientRects()], b = off ? all.at(-1) : all[0];
    if (b) q = { x: off ? b.right : b.left, y: (b.top + b.bottom) / 2 };
  }
  const box = el.getBoundingClientRect(), dot = devicePixelRatio, look = getComputedStyle(el), h = Math.round(parseFloat(look.fontSize) * 1.35), half = parseFloat(look.lineHeight) / 2;
  q ??= { x: box.left, y: (box.top + box.bottom) / 2 };
  // Where the words have more lines or letters than their box, the caret's are the ones you see.
  const into = (a, b, from, to) => Math.min(0, a - from) || Math.max(0, b - to), left = el.scrollLeft, top = el.scrollTop;
  if (el.scrollWidth > el.clientWidth) { el.scrollLeft += into(q.x - 2, q.x + 2, box.left, box.right); q.x -= el.scrollLeft - left; }
  if (el.scrollHeight > el.clientHeight) { el.scrollTop += into(q.y - half, q.y + half, box.top, box.bottom); q.y -= el.scrollTop - top; }
  q.x = Math.min(q.x, box.right);   // a space at the end of a full line hangs out of it
  caret.classList.toggle('off', !!on && (finger || !s.isCollapsed));
  caret.style.cssText = `left: ${Math.round((q.x - sheet.left) * dot) / dot}px; top: ${Math.round(q.y - sheet.top - h / 2)}px; height: ${h}px;`;
  for (const a of caret.getAnimations()) if (typed) a.currentTime = 0; else a.startTime = 0;
}
// Words you can write in, without line breaks. They take all you type or paste. Where the picture has no more room, their box scrolls (rest.css), and ⌘Z stays the browser's.
let here = null;
export function field(el, caret, { label, changed = () => {}, key = () => {} } = {}) {
  try { el.contentEditable = 'plaintext-only'; } catch { el.contentEditable = 'true'; }
  for (const [k, v] of Object.entries({ role: 'textbox', 'aria-label': label, spellcheck: 'false', autocorrect: 'off', autocapitalize: 'off' })) if (v) el.setAttribute(k, v);
  let composing = false;
  const me = { el, place: typed => draw(caret, el, typed), put(words) { el.textContent = words; me.place(true); } }, check = () => { changed(); me.place(true); };
  el.addEventListener('beforeinput', e => { if (/Paragraph|LineBreak/.test(e.inputType)) e.preventDefault(); });
  el.addEventListener('paste', e => { e.preventDefault(); document.execCommand('insertText', false, e.clipboardData.getData('text/plain').replace(/[\r\n]+$/, '').replace(/\r\n?|\n/g, ' ')); });
  el.addEventListener('scroll', () => { if (here === me) me.place(); });
  el.addEventListener('compositionstart', () => { composing = true; });
  el.addEventListener('compositionend', () => { composing = false; check(); });
  el.addEventListener('input', () => { if (composing) me.place(true); else check(); });
  el.addEventListener('focus', e => {
    here = me; el.closest('.pic').classList.toggle('native', finger);
    if (e.timeStamp - pressed > 700) { const s = getSelection(); s.selectAllChildren(el); s.collapseToEnd(); }   // you came with the keyboard: after its words
    me.place();
  });
  el.addEventListener('blur', () => { if (here === me) here = null; });
  el.addEventListener('keydown', e => { if (!e.isComposing) key(e); });
  el.addEventListener('dragstart', e => e.preventDefault());
  el.addEventListener('drop', e => e.preventDefault());
  return me;
}
document.addEventListener('selectionchange', () => here?.place());
// Beside the words of a picture there is nothing to select. A press there leaves them.
$$('.pic').forEach(pic => pic.addEventListener('mousedown', e => { if (e.defaultPrevented || e.target.closest('[contenteditable], button, [tabindex], a, input')) return; e.preventDefault(); if (pic.contains(document.activeElement)) document.activeElement.blur(); }));
export function caretTo(el, end = true) { el.focus({ preventScroll: true }); const s = getSelection(); s.selectAllChildren(el); if (end) s.collapseToEnd(); }

/* ---------- 4. the giant line ---------- */
near('.big', box => {
  const ed = $('.line', box), slot = $('.slot', box), over = $('.over', box), caret = $('.caret', over), wide = matchMedia('(min-width: 700px)');
  const BOLD = 'Ship v2 **Tuesday';
  let text, flying = null, walk = 0, yours = false;
  const line = createEditor(ed, { caret, over, changed() { yours = true; } });
  ed.setAttribute('aria-label', 'One line of Markdown. Try it');
  if (touch) ed.removeAttribute('tabindex');

  // The caret after these words. Marks open or close around it, and the words beside them slide: copies, over a line already in its last state.
  function put(words) {
    const was = flying?.where() ?? spots(); flying?.land();
    line.start(text.split('\n'), null, words); at = words.length;
    const is = spots(), to = caret.getBoundingClientRect();
    for (const a of caret.getAnimations()) if (a.animationName) a.currentTime = 0;
    if (calm() || [...was.keys()].join() === [...is.keys()].join()) return;
    const sheet = over.getBoundingClientRect(), ghosts = new Map(), moves = []; let by = 0, along = 0;   // by: how far the words before it go. along: the word the caret is in
    for (const key of ['w0', 'm0', 'w1', 'm1', 'w2']) {
      const a = was.get(key), b = is.get(key), at = b ?? a; if (!at) continue;
      if (a && b) by = a.x - b.x;
      if (b && Math.abs(b.y - to.top) < b.h / 2 && b.x < to.left) along = by;
      const g = document.createElement('span'); g.textContent = at.text; g.style.cssText = `left: ${at.x - sheet.left}px; top: ${at.y - sheet.top}px; line-height: ${at.h}px; font-weight: ${at.bold}; color: ${at.color}`;
      over.append(g); ghosts.set(key, { ...at, g });
      moves.push(g.animate({ transform: b ? [`translateX(${by}px)`, 'none'] : ['none', `translateX(${-by}px)`], opacity: [a ? a.seen : 0, b ? 1 : 0] }, { duration: 320, easing: OUT, fill: 'both' }));
    }
    caret.animate({ transform: [`translateX(${along}px)`, 'none'] }, { duration: 320, easing: OUT });   // it is in its word at once, and goes with it
    ed.classList.add('gliding');
    const flight = flying = {
      where: () => new Map([...ghosts].map(([k, o]) => [k, { ...o, x: o.g.getBoundingClientRect().left, seen: +getComputedStyle(o.g).opacity }])),
      land() { if (flying !== flight) return; flying = null; ghosts.forEach(o => o.g.remove()); ed.classList.remove('gliding'); },
    };
    Promise.all(moves.map(m => m.finished)).then(flight.land, () => {});
  }
  function spots() {
    const walk = document.createTreeWalker(ed, NodeFilter.SHOW_TEXT), out = new Map(), r = document.createRange(), n = { w: 0, m: 0 };
    for (let t; (t = walk.nextNode());) {
      const up = t.parentElement, kind = up.matches('.mk') ? 'm' : 'w', key = kind + n[kind]++; if (kind === 'm' && !up.matches('.seen')) continue;
      r.selectNodeContents(t); const q = r.getBoundingClientRect(), style = getComputedStyle(up);
      out.set(key, { text: t.data, x: q.left, y: q.top, h: q.height, bold: style.fontWeight, color: style.color, seen: 1 });
    }
    return out;
  }
  // This caret is thick: it stands in the gap between two letters, measured from their ink, not on the next one.
  let at = 0;
  const pen = document.createElement('canvas').getContext('2d');
  function ink(node, i) {
    const r = document.createRange(), style = getComputedStyle(node.parentElement); r.setStart(node, i); r.setEnd(node, i + 1);
    const q = r.getBoundingClientRect(); pen.font = `${style.fontWeight} ${style.fontSize} ${style.fontFamily}`; const m = pen.measureText(node.data[i]);
    return { left: q.left - m.actualBoundingBoxLeft, right: q.left + m.actualBoundingBoxRight };
  }
  function between() {
    const s = getSelection(), live = line.writing && ed.contains(s.focusNode), shown = []; let n = 0, here = at;
    for (const row of ed.children) {
      const texts = document.createTreeWalker(row, NodeFilter.SHOW_TEXT), mine = [];
      for (let t; (t = texts.nextNode()); n += t.length) { if (live && t === s.focusNode) here = n + s.focusOffset; if (t.parentElement.getClientRects().length && !(t.parentElement.matches('.mk') && !t.parentElement.matches('.seen'))) for (let i = 0; i < t.length; i++) mine.push([n + i, t, i]); }
      shown.push([mine, n]); n++;
    }
    const [row] = shown.find(([, end]) => here <= end) ?? shown.at(-1), a = row.findLast(c => c[0] < here), b = row.find(c => c[0] >= here), solid = c => c && /\S/.test(c[1].data[c[2]]) && ink(c[1], c[2]);
    const l = solid(a)?.right, r = solid(b)?.left, wide = caret.offsetWidth, gap = parseFloat(getComputedStyle(ed).fontSize) * .035, sheet = over.getBoundingClientRect().left;
    const x = l && r ? (l + r - wide) / 2 : r ? r - wide - gap : l ? l + gap : null;
    if (x != null) over.style.setProperty('--nudge', `${Math.round((x - sheet - parseFloat(caret.style.left)) * devicePixelRatio) / devicePixelRatio}px`);
  }
  new MutationObserver(between).observe(caret, { attributeFilter: ['style'] });
  const set = () => { text = wide.matches ? 'Ship v2 **Tuesday** at 10.' : 'Ship v2\n**Tuesday**\nat 10.'; };
  set(); at = calm() ? BOLD.length : text.length; line.start(text.split('\n'), null, text.slice(0, at));
  wide.addEventListener('change', () => { if (yours) return; walk++; flying?.land(); set(); at = BOLD.length; line.start(text.split('\n'), null, text.slice(0, at)); });

  // Seen, the caret walks back into the bold word.
  if (!calm()) seen(box, async () => {
    if (walk) return; const mine = ++walk;
    for (const back of ['10.', 'at 10.', null]) {
      put(text.slice(0, back ? text.lastIndexOf(back) : BOLD.length)); await sleep(210);
      if (mine !== walk) return;
    }
  });

  // By finger the caret goes to the nearest edge of the word, and no keyboard opens.
  function tap(x, y) {
    const p = document.caretPositionFromPoint?.(x, y), r = !p && document.caretRangeFromPoint?.(x, y), node = p?.offsetNode ?? r?.startContainer, row = (node?.nodeType === 3 ? node.parentElement : node)?.closest('.ln');
    if (!row || !ed.contains(row)) return;
    const q = document.createRange(); q.setStart(row, 0); q.setEnd(node, p?.offset ?? r.startOffset);
    const rows = [...ed.children], to = rows.slice(0, rows.indexOf(row)).reduce((n, l) => n + l.textContent.length + 1, 0) + q.toString().length;
    let a = to, b = to; while (a > 0 && /[\p{L}\p{N}.]/u.test(text[a - 1])) a--; while (b < text.length && /[\p{L}\p{N}.]/u.test(text[b])) b++;
    put(text.slice(0, to - a < b - to ? a : b));
  }
  box.addEventListener('pointerdown', e => { walk++; if (finger) e.stopPropagation(); }, true);
  box.addEventListener('mousedown', e => { if (finger || !e.target.closest('.line')) e.preventDefault(); else { flying?.land(); line.open(); } });
  box.addEventListener('click', e => { if (finger) tap(e.clientX, e.clientY); });

  ed.addEventListener('focus', () => { walk++; });
  ed.addEventListener('blur', () => { slot.scrollLeft = 0; });
  box.addEventListener('beforeinput', e => { if (/Paragraph|LineBreak/.test(e.inputType)) { e.preventDefault(); e.stopPropagation(); } }, true);
  box.addEventListener('paste', e => { const t = e.clipboardData.getData('text/plain'); if (/\n/.test(t)) { e.preventDefault(); document.execCommand('insertText', false, t.trim().replace(/\s+/g, ' ')); } });
  ed.addEventListener('keydown', e => {
    if (e.isComposing || !line.writing) return;
    if (e.key === 'Escape') { line.close(); return; }
    if (!(mac ? e.metaKey : e.ctrlKey) || e.altKey) return;
    const key = e.key.toLowerCase(), act = key === 'z' ? (e.shiftKey ? line.redo : line.undo) : { b: line.bold, i: line.italic }[key];
    if (act) { e.preventDefault(); act(); }
  });
});

/* ---------- a table ---------- */
function table(el, caret, room) {
  const cells = () => $$('th span, td span', el), fits = () => {   // no more room: the widest column gives way, and its words scroll
    const over = () => el.offsetWidth - el.parentElement.clientWidth, heads = [...el.tHead.rows[0].cells]; for (const box of cells()) box.style.maxWidth = '';
    for (let n = heads.length, by; n && (by = over()) > 0; n--) {
      const wide = heads.map(h => h.firstElementChild.offsetWidth), most = Math.max(...wide), at = wide.indexOf(most);
      for (const row of el.rows) row.cells[at].firstElementChild.style.maxWidth = Math.max(48, most - by - 1) + 'px';
    }
  };
  let more = 2;
  function write(cell) {
    const box = document.createElement('span'); box.append(...cell.childNodes); cell.append(box);
    const head = el.tHead.rows[0].cells[cell.cellIndex].textContent;
    field(box, caret, { label: cell.tagName === 'TH' ? 'Column title' : head, changed: fits, key(e) {
      const all = cells(), i = all.indexOf(box), wide = el.tHead.rows[0].cells.length, to = { Tab: e.shiftKey ? i - 1 : i + 1, Enter: i + wide, ArrowDown: i + wide, ArrowUp: i - wide }[e.key];
      if (to == null || e.metaKey || e.ctrlKey || e.altKey) { if (e.key === 'Escape') box.blur(); return; }
      if (all[to]) { e.preventDefault(); caretTo(all[to]); }
      else if (e.key === 'Tab' && !e.shiftKey && grow()) { e.preventDefault(); caretTo(cells()[to]); }
      else if (e.key !== 'Tab') e.preventDefault();
    } });
    box.addEventListener('blur', () => { box.scrollLeft = 0; });
    cell.addEventListener('mousedown', e => { if (e.target === cell) { e.preventDefault(); caretTo(box); } });   // the room around the words is the cell's too
  }
  // A row more, in the room that is left.
  function grow() {
    const row = el.rows[1].offsetHeight, was = el.getBoundingClientRect().top; if (!more || el.offsetHeight + row > room - 16) return false;
    more--; const tr = el.tBodies[0].insertRow(); for (let i = el.tHead.rows[0].cells.length; i; i--) write(tr.insertCell());
    if (!calm()) el.animate({ transform: [`translateY(${was - el.getBoundingClientRect().top}px)`, 'none'] }, { duration: 240, easing: OUT });
    tr.animate({ opacity: [0, 1] }, { duration: 160, easing: 'ease' });
    return true;
  }
  $$('th, td', el).forEach(write);
  el.addEventListener('focusout', () => { caret.classList.add('off'); caret.style.left = 0; });
  addEventListener('resize', () => { fits(); here?.place(); });
}
near('.pic.table', pic => table($('table', pic), $('.caret', pic), pic.clientHeight));

/* ---------- the drawing ----------
   Stroke after stroke. A long stroke takes longer, as by hand. */
near('.draw', el => {
  const svg = $('svg', el), paths = $$('[pathLength]', svg), eyes = $('.eyes', svg), white = $('.white', svg);
  const time = paths.map(p => 4 + Math.sqrt(p.getTotalLength())), all = time.reduce((a, b) => a + b);
  let moves = [];
  function play() {
    moves.forEach(m => m.cancel()); el.classList.remove('waits'); if (calm()) return;
    let at = 0;
    moves = paths.map((p, i) => {
      const ms = time[i] / all * 1500, m = p.animate([{ strokeDasharray: '1 1', strokeDashoffset: 1, opacity: 0 }, { strokeDasharray: '1 1', opacity: 1, offset: .01 }, { strokeDasharray: '1 1', strokeDashoffset: 0, opacity: 1 }], { delay: at, duration: ms, easing: 'cubic-bezier(.45,.05,.55,.95)', fill: 'backwards' });
      at += ms; return m;
    });
    moves.push(white.animate({ opacity: [0, 1] }, { duration: 200, fill: 'backwards' }), eyes.animate([{ opacity: 0, transform: 'scaleY(1)' }, { opacity: 1, offset: .01 }, { transform: 'scaleY(1)', offset: .6 }, { transform: 'scaleY(.1)', offset: .8 }, { opacity: 1, transform: 'scaleY(1)' }], { delay: at, duration: 420, fill: 'backwards' }));
  }
  if (!calm()) { el.classList.add('waits'); seen(el, play); }
  el.addEventListener('click', play);
});

/* ---------- lists you choose from ---------- */
// The arrows and the pointer choose a row. Only a pointer that moves does: one that rests never takes a row by itself.
export function list(el, pick, hover = true) {
  const rows = () => $$('.row', el), me = {
    get at() { return rows().findIndex(r => r.matches('.on')); },
    choose(i) { rows().forEach((r, k) => { r.classList.toggle('on', k === i); r.setAttribute('aria-selected', k === i); }); const on = rows()[i]; if (on) { on.id ||= 'row-' + ++ids; el.dispatchEvent(new CustomEvent('choose', { detail: on.id })); } },
    key(e) {
      const n = rows().length, to = { ArrowDown: me.at + 1, ArrowUp: me.at - 1 }[e.key]; if (e.metaKey || e.ctrlKey || e.altKey) return;
      if (to != null && n) { e.preventDefault(); me.choose((to + n) % n); } else if (e.key === 'Enter' && n) { e.preventDefault(); pick(me.at, true); }
    },
  };
  if (hover) el.addEventListener('pointermove', e => { const r = e.target.closest('.row'); if (r && e.pointerType === 'mouse' && (e.movementX || e.movementY)) me.choose(rows().indexOf(r)); });
  el.addEventListener('mousedown', e => e.preventDefault());
  el.addEventListener('click', e => { const r = e.target.closest('.row'); if (!r) return; e.stopPropagation(); me.choose(rows().indexOf(r)); pick(me.at, false, e.detail > 1); });
  return me;
}
let ids = 0;

/* ---------- the / menu ---------- */
const TICK = '<span class="cb" role="checkbox" tabindex="0" aria-checked="false" aria-label="Done"><svg viewBox="0 0 20 20" aria-hidden="true"><rect x=".75" y=".75" width="18.5" height="18.5" rx="4.4"/><path d="M5.8 10.3 8.5 12.9 14.2 7"/></svg></span>';
const BLOCKS = [
  '<div class="h1"><span class="mk seen"># </span><span class="w">Retry policy</span></div>',
  `<div class="task">${TICK}<span class="tx w">Drain the old queue</span></div>`,
  '<div class="quote"><span class="w">Never drop an event.</span></div>',
  '<div class="code"><span class="w">retries = 5</span></div>',
  '<div><table><thead><tr><th>Step</th><th>Owner</th></tr></thead><tbody><tr><td>Drain queue</td><td>Maya</td></tr></tbody></table></div>',
];
near('.pic.slash', pic => {
  const menu = $('.list', pic), block = $('.block', pic), caret = $('.caret', pic); let me, first;
  const rows = list(menu, (i, keys) => {
    menu.classList.add('gone'); menu.tabIndex = -1; block.innerHTML = BLOCKS[i]; first = block.textContent; block.hidden = false; caret.hidden = false;
    const words = $('.w', block), cell = $('table', block), still = finger && cell ? $('td', cell) : words; me = still && { place: () => draw(caret, still) };
    if (cell && !finger) { table(cell, caret, 0); caretTo($('tbody span', cell)); }
    else if (words && !finger) { field(words, caret, { label: $$('.row', menu)[i].textContent }); caretTo(words); }
    draw(caret, finger && cell ? $('td', cell) : $('tbody span, .w', block)); caret.classList.toggle('off', false);
    block.firstChild.animate({ opacity: [0, 1] }, { duration: 140, easing: 'ease' });
    if (keys) menu.blur();
  });
  function back(focus) {
    if (block.hidden) return;
    block.hidden = caret.hidden = true; menu.classList.remove('gone'); menu.tabIndex = 0; if (focus) menu.focus({ preventScroll: true });
  }
  addEventListener('resize', () => { if (!block.hidden) me?.place(); });
  menu.tabIndex = 0; caret.hidden = true; caret.classList.remove('off');
  menu.addEventListener('choose', e => menu.setAttribute('aria-activedescendant', e.detail)); rows.choose(0);
  menu.addEventListener('keydown', rows.key);
  pic.addEventListener('keydown', e => {
    if (e.target.matches('.cb') && (e.key === ' ' || e.key === 'Enter')) { e.preventDefault(); e.target.click(); }
    else if (!block.hidden && (e.key === 'Escape' || e.key === '/' && ['', first].includes(block.textContent)) && !e.isComposing) { e.preventDefault(); back(true); }   // in words of yours, / is a letter
  });
  block.addEventListener('click', e => {
    const box = e.target.closest('.cb');
    if (box) box.setAttribute('aria-checked', box.parentNode.classList.toggle('done')); else if (!e.target.closest('[contenteditable], td, th') || finger) back(!finger);
  });
});

/* ---------- 5. a note ---------- */
// Its caret is there before you are: it is drawn again when the lines may have moved.
export function waits(me) { me.place(); addEventListener('resize', () => me.place()); }
export function button(el, fn) {
  el.setAttribute('role', 'button'); el.tabIndex = 0; el.addEventListener('click', e => fn(e.detail === 0));
  el.addEventListener('keydown', e => { if ((e.key === 'Enter' || e.key === ' ') && !e.metaKey && !e.ctrlKey && !e.altKey) { e.preventDefault(); el.click(); } });
}
near('.pic.comment', pic => {
  const amber = $('.amber', pic), bubble = $('.bubble', pic), words = $('.w', bubble), up = () => !bubble.classList.contains('gone');
  let keys = false, wrote = false;
  const note = field(words, $('.caret', bubble), { label: 'Your note', key(e) { if (e.key === 'Enter' || e.key === 'Escape') { e.preventDefault(); show(false); } } });
  function show(on) {
    const back = keys; keys = wrote = false; if (!on) words.blur();
    bubble.classList.toggle('gone', !on); bubble.inert = !on; amber.setAttribute('aria-expanded', on); note.place();
    if (!on && back) amber.focus({ preventScroll: true });
  }
  button(amber, byKey => { const on = !up(); show(on); if (on && !finger) { keys = byKey; caretTo(words); } });
  amber.setAttribute('aria-expanded', 'true'); amber.setAttribute('aria-controls', bubble.id);
  words.addEventListener('focus', () => { wrote = true; });
  bubble.addEventListener('mousedown', e => { if (!words.contains(e.target)) { e.preventDefault(); caretTo(words); } });
  bubble.addEventListener('transitionend', () => note.place());
  document.addEventListener('click', e => { if (up() && !bubble.contains(e.target) && !amber.contains(e.target) && (wrote || pic.contains(e.target))) show(false); });
  waits(note);
});

/* ---------- the wave ----------
   What the app's page does once your edits went: each thing on the screen lifts and settles, from the top
   down, and Claude's orange runs down with it. The grid and its squares stay where they are. */
const LIFTS = '.first :is(.name, nav, h1, .say, .buttons, .stage > section), .rest :is(h2, h3, p, li, dt, dd, .buttons):not(.pic *), .pic > :not(.aloud), .big .sheet';
let still = () => {};
function wave() {
  still(); if (calm()) return;
  const high = innerHeight, band = document.createElement('i'), over = new AbortController(), moves = [];
  band.className = 'wave'; band.style.top = scrollY - 160 + 'px'; document.body.append(band);
  moves.push(band.animate({ transform: ['none', `translateY(${high + 160}px)`] }, { duration: 620, easing: 'cubic-bezier(.4, 0, .6, 1)', fill: 'forwards' }));
  for (const [el, r] of $$(LIFTS).map(el => [el, el.getBoundingClientRect()])) if (r.height && r.bottom > 0 && r.top < high + 60)
    moves.push(el.animate({ transform: ['none', 'translateY(-4px)', 'none'], offset: [0, .35, 1], easing: 'cubic-bezier(.3, 0, .2, 1)' }, { duration: 480, delay: Math.max(0, r.top) / high * 340 }));
  const end = still = () => { over.abort(); moves.forEach(m => m.cancel()); band.remove(); };
  for (const what of ['scroll', 'wheel', 'touchmove', 'pointerdown', 'keydown', 'resize']) addEventListener(what, e => { if (!e.repeat) end(); }, { signal: over.signal, passive: true, capture: what !== 'scroll' });   // capture: not the key that started it
  Promise.allSettled(moves.map(m => m.finished)).then(end);
}

/* ---------- shift, command, D ---------- */
near('.pic.send', pic => {
  const keys = $('.keys', pic), caps = $$('span', keys), said = $('.aloud', pic), clawd = $('.walk', keys), legs = $$('.leg', clawd), body = $('g', clawd), eyes = $('.eyes', clawd);
  let turn = 0, moves = [];
  const lift = () => caps.forEach(c => c.classList.remove('down'));
  // Up from behind the first key, along their tops, over the two gaps, and down behind the last.
  function walk() {
    moves.forEach(m => m.cancel());
    const [a, b, c] = caps.map(k => k.offsetLeft), wide = caps[0].offsetWidth, x = k => `translateX(${k + (wide - 44) / 2}px)`, UP = 340, ON = 1440, all = UP + ON + 220, at = ms => ms / all, step = 180;
    if (calm()) { moves = [clawd.animate({ transform: [x(b), x(b)], translate: ['0 0', '0 0'], opacity: [0, 1, 1, 0], offset: [0, .08, .92, 1] }, 2000)]; return; }
    const hop = gap => { const t = UP + (gap - 5 - wide / 2) / c * ON; return [[-115, 0, 'cubic-bezier(.2, .6, .5, 1)'], [0, -7, 'cubic-bezier(.5, 0, .8, .4)'], [115, 0, 'linear']].map(([d, y, easing]) => ({ translate: `0 ${y}px`, offset: at(t + d), easing })); };
    const trot = (el, by, delay) => el.animate([{ transform: 'none', easing: 'step-end' }, { transform: `translateY(${by}px)`, offset: .5, easing: 'step-end' }, { transform: 'none' }], { duration: step, delay, iterations: ON / step });
    moves = [
      clawd.animate([{ transform: x(a) }, { transform: x(a), offset: at(UP) }, { transform: x(c), offset: at(UP + ON) }, { transform: x(c) }], all),
      clawd.animate([{ translate: '0 36px', easing: 'cubic-bezier(.3, 0, .2, 1)' }, { translate: '0 0', offset: at(UP - 40) }, { translate: '0 0', offset: at(UP) }, ...hop(b), ...hop(c), { translate: '0 0', offset: at(UP + ON), easing: 'cubic-bezier(.5, 0, .8, .4)' }, { translate: '0 36px', offset: at(all - 30) }, { translate: '0 36px' }], all),
      trot(legs[0], -1.4, UP), trot(legs[1], -1.4, UP + step / 2), trot(body, -.5, UP),
      eyes.animate([{ transform: 'translateX(.9px)' }, { transform: 'translateX(.9px)', offset: .48, easing: 'step-end' }, { transform: 'translateX(.9px) scaleY(.15)', offset: .5, easing: 'step-end' }, { transform: 'translateX(.9px)', offset: .56 }, { transform: 'translateX(.9px)' }], all),
    ];
  }
  // Pressed again while it walks: it ducks behind the keys.
  function duck() {
    if (!moves.some(m => m.playState === 'running')) return;
    const { transform, translate } = getComputedStyle(clawd); moves.forEach(m => m.cancel());
    moves = [clawd.animate({ transform: [transform, transform], translate: [translate, '0 36px'] }, { duration: 120, easing: 'ease' })];
  }
  let soon;
  function sent() {
    clearTimeout(soon); said.textContent = ''; wave(); soon = setTimeout(() => { said.textContent = 'Sent to Claude'; walk(); }, calm() ? 0 : 420);
  }
  keys.addEventListener('click', async () => {
    const mine = ++turn; keys.focus({ preventScroll: true }); lift(); clearTimeout(soon); duck();
    for (const [i, c] of caps.entries()) { c.classList.add('down'); await sleep(i < 2 ? 120 : 170); if (mine !== turn) return; }
    lift(); sent();
  });
  // The real ones, while it has the focus. macOS does not tell when D comes up under ⌘.
  const which = e => ({ shift: 0, [mac ? 'meta' : 'control']: 1, d: 2 })[e.key.toLowerCase()];
  keys.addEventListener('keydown', e => {
    const i = which(e); if (i == null) return;
    if (i === 2) { if (!e.shiftKey || !(mac ? e.metaKey : e.ctrlKey)) return; e.preventDefault(); if (e.repeat) return; sent(); setTimeout(() => caps[2].classList.remove('down'), 170); }
    turn++; duck(); caps[i].classList.add('down');
  });
  keys.addEventListener('keyup', e => { const i = which(e); if (i === 1) lift(); else if (i != null) caps[i].classList.remove('down'); });
  keys.addEventListener('blur', lift);
});

/* ---------- two writers ---------- */
near('.pic.merge', pic => {
  const changes = $$('ins', pic), words = $('.w', pic), caret = $('.caret', pic), LINE = words.textContent, START = 'If latency';
  const line = touch ? { place: typed => draw(caret, words, typed), put(t) { words.textContent = t; draw(caret, words, true); } }
    : field(words, caret, { label: 'Your line', key(e) { if (e.key === 'Escape') words.blur(); else if (e.key === 'Enter') e.preventDefault(); } });
  for (const c of changes) c.dataset.now = c.textContent;
  let typing = 0, agent = 0, began = calm();

  function change(c, on) {
    const dot = c.nextElementSibling, was = dot.getBoundingClientRect().left;
    c.textContent = on ? c.dataset.now : c.dataset.was; c.classList.toggle('was', !on); if (!on || calm()) return;
    dot.animate({ transform: [`translateX(${was - dot.getBoundingClientRect().left}px)`, 'none'] }, { duration: 240, easing: OUT });
    c.animate({ opacity: [.25, 1] }, { duration: 160, easing: 'ease' }); c.animate({ backgroundSize: ['0 2px', '100% 2px'] }, { duration: 480, delay: 60, easing: OUT, fill: 'backwards' });
  }
  // The agent changes its words again, whatever you are doing in your line.
  async function edits() {
    const mine = ++agent; began = true; changes.forEach(c => change(c, false));
    for (const c of changes) { await sleep(720); if (mine !== agent) return; change(c, true); }
  }
  async function types() {
    const mine = ++typing; line.put(START); await sleep(260);
    for (let i = START.length + 1; i <= LINE.length; i++) { if (mine !== typing) return; line.put(LINE.slice(0, i)); await sleep(LINE[i] === ' ' ? 130 : 45 + Math.random() * 50); }
  }
  if (!began) { changes.forEach(c => change(c, false)); line.put(START); seen(pic, () => { if (!began) { types(); edits(); } }); }
  words.addEventListener('focus', () => { typing++; if (!began) edits(); });
  pic.addEventListener('mousedown', e => { if (finger || words.contains(e.target)) return; e.preventDefault(); caretTo(words); edits(); }, true);
  pic.addEventListener('click', () => { if (!finger) return; if (touch) types(); edits(); });
  waits(line);
});
