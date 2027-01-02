/* The pictures under "Built for daily Markdown work", the commands to copy, and the last button. */
import { calm } from './editor.js';
import { $, $$, button, caretTo, draw, field, finger, list, near, seen, sleep, touch, waits } from './rest.js';

/* ---------- the iPhone's list ---------- */
near('.pocket', pic => {
  const input = $('input', pic), rows = $$('li', pic), none = $('.none', pic);
  input.addEventListener('input', () => {
    const words = input.value.toLowerCase().split(/\s+/).filter(Boolean); let n = 0;
    for (const r of rows) { const on = [$('b', r), $('small', r)].map(e => e.textContent.toLowerCase()), yes = words.every(w => on.some(t => t.includes(w))); r.hidden = !yes; n += yes; }
    none.textContent = n ? '' : `No results for "${input.value.trim()}"`;
  });
  input.addEventListener('keydown', e => {
    if (e.isComposing) return;
    if (e.key === 'Enter') input.blur();
    else if (e.key === 'Escape') { if (input.value) { input.value = ''; input.dispatchEvent(new Event('input')); } else input.blur(); }
  });
});

/* ---------- Settings ---------- */
near('.settings', pic => {
  const on = $('.switch', pic), shared = $('.shared', pic);
  on.addEventListener('click', () => { const yes = on.getAttribute('aria-checked') !== 'true'; on.setAttribute('aria-checked', yes); shared.classList.toggle('gone', !yes); });
});

/* ---------- @ and a file ---------- */
const FILES = [
  ['retries.md', 'webhooks', 'Retry five times, then park it'], ['replay-cli.md', 'webhooks/ops', 'Replay from the command line'], ['release-notes.md', 'webhooks/v2', 'Webhook v2 release notes'],
  ['rollout.md', 'webhooks', 'Webhook v2 rollout'], ['oncall.md', 'webhooks', 'On call this week'], ['ideas.md', 'notes', 'Ideas'],
];
// The best first, as in the app: the name starts with it, has it, the folder has it, or its letters are there in order.
function files(query) {
  const words = query.toLowerCase().split(/\s+/).filter(Boolean), inOrder = (w, t) => { let i = 0; for (const c of t) if (c === w[i]) i++; return i === w.length; };
  const score = ([name, folder]) => words.reduce((n, w) => { const path = `${folder}/${name}`, s = name.startsWith(w) ? 4 : name.includes(w) ? 3 : path.includes(w) ? 2 : inOrder(w, path) ? 1 : -99; return n + s; }, 0);
  return FILES.map(f => [score(f), f]).filter(([n]) => n >= 0).sort((a, b) => b[0] - a[0]).slice(0, 3).map(([, f]) => f);
}
// A field that narrows a list. The keyboard stays in the field, and the arrows go through the list.
function narrows(words, box, rows) {
  words.setAttribute('role', 'combobox'); words.setAttribute('aria-expanded', 'true'); words.setAttribute('aria-autocomplete', 'list'); words.setAttribute('aria-controls', box.id ||= 'list-' + box.parentNode.className.split(' ').at(-1));
  box.addEventListener('choose', e => {
    words.setAttribute('aria-activedescendant', e.detail);
    const on = $('.on', box), a = on.getBoundingClientRect(), b = box.getBoundingClientRect();   // in the list only: the page stays
    if (rows.at === 0) box.scrollTop = 0; else if (a.top < b.top) box.scrollTop -= b.top - a.top; else if (a.bottom > b.bottom) box.scrollTop += a.bottom - b.bottom;
  });
}
near('.pic.mention', pic => {
  const typed = $('.typed', pic), words = $('.w', typed), made = $('.made', pic), box = $('.list', pic), caret = $('.caret', pic); let found = files(words.textContent);
  function pick(i, keys) {
    if (!found[i]) return;
    made.textContent = found[i][2]; typed.hidden = true; made.hidden = false; box.classList.add('gone'); draw(caret, made, true); caret.classList.remove('off'); if (keys) made.focus({ preventScroll: true });
  }
  const rows = list(box, pick), line = touch ? { place: () => draw(caret, typed.hidden ? made : words) } : field(words, caret, {
    label: 'A file from the repo',
    changed() {
      found = files(words.textContent);
      box.innerHTML = found.map(([name, folder]) => `<div class="row" role="option">${name}<small>${folder}</small></div>`).join('') || '<p class="empty">No Markdown file matches.</p>'; if (found.length) rows.choose(0);
    },
    key(e) { if (e.key === 'Escape') words.blur(); else rows.key(e); },
  });
  if (!touch) { narrows(words, box, rows); typed.parentNode.classList.add('one-line'); }
  const place = () => { if (typed.hidden) return draw(caret, made); words.style.maxWidth = pic.getBoundingClientRect().right - 16 - words.getBoundingClientRect().left + 'px'; line.place(); };
  button(made, () => { made.hidden = true; typed.hidden = false; box.classList.remove('gone'); if (!finger) caretTo(words); place(); });
  waits({ place });
});

/* ---------- the command menu ---------- */
// Title, keys and the other words that find it, from Commands.swift and Menus.swift.
const COMMANDS = Object.entries({
  Text: 'Bold|⌘B|strong; Italic|⌘I|emphasis; Strikethrough|⇧⌘X|strike ~~; Code|⇧⌘C|inline `; Link|⇧⌘K|url [](); Open Link|⌘↵|url',
  Blocks: 'Heading 1|⌥⌘1|h1 # title; Heading 2|⌥⌘2|h2 ##; Heading 3|⌥⌘3|h3 ###; Heading 4|⌥⌘4|h4 ####; Heading 5|⌥⌘5|h5 #####; Heading 6|⌥⌘6|h6 ######; Body Text|⌥⌘0|text paragraph plain; Bulleted List|⇧⌘8|ul bullet -; Numbered List|⇧⌘7|ol 1.; Task|⇧⌘L|todo checkbox [_]; Tick Task|⇧⌘U|done check [x]; Quote|⇧⌘9|> blockquote; Code Block|⌥⌘C|code ``` fence; Table of Contents||toc contents index outline; Insert Picture, Movie or Drawing…||image img photo screenshot video clip excalidraw diagram media',
  Table: 'Insert Table|⌥⌘T|| grid; Add Row Above|⌥⌘↑|table; Add Row Below|⌥⌘↓|table; Add Column Left|⌥⌘←|table; Add Column Right|⌥⌘→|table; Delete Row|⌥⌘⌫|table; Delete Column|⌥⇧⌘⌫|table; Line Up Columns|⌥⌘L|align table',
  Navigate: 'Go to Section…|⇧⌘O|heading jump section goto; Next Change|⌥⌘G|diff edit; Previous Change|⌥⇧⌘G|diff edit',
  View: 'Show Contents|⌃⌘S|toc outline card hide; Show Notes in Margin|⌃⌘M|',
}).flatMap(([group, all]) => all.split('; ').map(c => { const [title, keys, ...more] = c.split('|'); return { group, title, keys: [...keys], also: more.join('|').split(' ').filter(Boolean).map(a => a.replace('_', ' ')) }; }));
const plain = t => t.normalize('NFD').replace(/\p{M}/gu, '').toLowerCase().trim();
function finds(query, { title, also = [] }) {
  const q = plain(query), t = plain(title), words = t.split(/\s+/);
  return t.startsWith(q) || q.split(/\s+/).every(w => words.some(x => x.startsWith(w))) || also.some(a => plain(a).startsWith(q));
}
near('.pic.palette', pic => {
  const panel = $('.panel', pic), box = $('.rows', pic), words = $('.w', pic), FIRST = words.textContent, titles = $$('h1, h2').map(at => ({ at, title: at.textContent.replace(/\s+/g, ' ').trim() }));
  let found = COMMANDS.filter(c => finds(FIRST, c)), back;
  const inTitles = () => panel.classList.contains('titles');
  function show() {
    clearTimeout(back); words.classList.toggle('blank', !words.textContent); words.dataset.hint = inTitles() ? 'Section…' : 'Format or table command…';
    found = (inTitles() ? titles : COMMANDS).filter(c => finds(words.textContent, c)); box.textContent = '';
    for (const [i, c] of found.entries()) {
      if (c.group && c.group !== found[i - 1]?.group) box.append(Object.assign(document.createElement('div'), { className: 'group', role: 'presentation', textContent: c.group }));
      const row = Object.assign(document.createElement('div'), { className: 'row', role: 'option' }); row.append(Object.assign(document.createElement('span'), { textContent: c.title }));
      if (c.keys?.length) { const caps = Object.assign(document.createElement('span'), { className: 'caps' }); caps.append(...c.keys.map(k => Object.assign(document.createElement('kbd'), { textContent: k }))); row.append(caps); }
      box.append(row);
    }
    if (found.length) rows.choose(0); else box.append(Object.assign(document.createElement('p'), { className: 'empty', textContent: inTitles() ? 'No section matches.' : 'No command matches.' }));
  }
  function turn(on, text = '') { panel.classList.toggle('titles', on); box.setAttribute('aria-label', on ? 'Sections of this page' : 'Commands'); ask.put(text); show(); }
  async function pick(i, keys, twice) {
    const c = found[i]; if (!c) return;
    if (c.at) {
      if (twice) return;   // a double-click on Go to Section… is one press
      words.blur(); const to = c.at.closest('.fast, .open, .last') ?? c.at;
      if (keys) { c.at.tabIndex = -1; c.at.focus({ preventScroll: true }); }
      scrollTo({ top: c.at.tagName === 'H1' ? 0 : to.getBoundingClientRect().top + scrollY, behavior: calm() ? 'instant' : 'smooth' });
      back = setTimeout(() => turn(false, FIRST), 900);
    } else if (c.title === 'Go to Section…') turn(true);
    else { const on = $('.on', box); on.classList.remove('on'); await sleep(70); if (!on.isConnected || $('.on', box)) return; on.classList.add('on'); await sleep(110); if (on.matches('.on') && on.isConnected) turn(false); }   // it blinks, as in a menu of the Mac
  }
  const rows = list(box, pick), ask = field(words, $('.caret', pic), { label: 'Command', changed: show, key(e) {
    if (e.key === 'Escape' || e.key === 'Backspace' && !words.textContent) { if (inTitles()) { e.preventDefault(); turn(false); } else if (e.key === 'Escape') words.blur(); } else rows.key(e);
  } });
  narrows(words, box, rows);
  $('.ask', pic).addEventListener('mousedown', e => { if (!words.contains(e.target)) { e.preventDefault(); caretTo(words); } });
  waits(ask);
});

/* ---------- the outline ---------- */
near('.pic.outline', pic => {
  const box = $('.list', pic), rows = list(box, () => {}, false);
  box.addEventListener('choose', e => box.setAttribute('aria-activedescendant', e.detail)); box.addEventListener('keydown', rows.key); rows.choose(rows.at);
});

/* ---------- the themes ---------- */
// Where its dark starts in the drawing of a phone and of a desktop, then its colours in light and in dark: page, words, done, line, link, green, a note, what was added.
const THEMES = [
  [318, 324, '#fff #000 #6c6c70 #e0e0e0 #007aff #2da44e #fef0cf #ddf0e3', '#151d2d #fff #9ba3b4 #3a414f #0a84ff #3fb950 #47412f #1d3c34'],
  [282, 288, '#faf4ed #464261 #6f6c87 #e4dfdc #286983 #56949f #f6dfc1 #e0e5e1', '#191724 #e0def4 #908caa #393745 #c4a7e7 #9ccfd8 #4a3c36 #333c48'],
  [246, 252, '#fbf1c7 #3c3836 #665c54 #e4dbb6 #076678 #79740e #ead39c #e6dda9', '#282828 #ebdbb2 #bdae93 #47453e #83a598 #b8bb26 #56492a #454528'],
  [204, 207, '#eff1f5 #4c4f69 #6a6d82 #dbdee4 #8839ef #40a02b #ebd9c1 #d3e4d5', '#1e1e2e #cdd6f4 #a6adc8 #3a3b4e #cba6f7 #a6e3a1 #4e494a #394545'],
  [168, 162, '#fff #17171a #5e5e66 #e3e3e4 #3d7a72 #2da44e #fef0cf #ddf0e3', '#1f1f21 #f0f0f2 #9d9d9f #404042 #74a8a1 #3fb950 #4f4226 #253e2a'],
  [108, 126, '#e1e2e7 #2f53a6 #536297 #ccd1df #2462b6 #587539 #e1d1bc #d1d5d2', '#1a1b26 #c0caf5 #a9b1d6 #353747 #7aa2f7 #9ece6a #463c35 #343f34'],
  [44, 46, '#fbfaf8 #1c1c1e #6a6a6a #e0dfde #1c1c1e #2da44e #fbecca #daecdd', '#1f1f21 #f0f0f2 #9d9d9f #404042 #f0f0f2 #3fb950 #4f4226 #253e2a'],
];
near('.pic.themes', pic => {
  const paint = $('.paint', pic), note = $('.coat', paint), all = document.createElement('div'), names = $$('.theme', pic.parentNode), words = $('.words', pic.parentNode);
  all.className = 'skins'; all.setAttribute('aria-hidden', 'true');
  const skins = THEMES.map(([s, l, ...colours], i) => {
    const skin = document.createElement('div'); skin.className = 'skin'; skin.style.cssText = `--i: ${i}; --cut-s: ${s}; --cut-l: ${l}`;
    for (const [k, c] of colours.entries()) {
      const coat = note.cloneNode(true); coat.classList.toggle('night', k === 1);
      c.split(' ').forEach((x, n) => coat.style.setProperty('--t-' + ['page', 'ink', 'dim', 'line', 'link', 'green', 'note', 'add'][n], x)); skin.append(coat);
    }
    all.append(skin); return skin;
  });
  let roll, open = -1, rest;
  function unroll() { all.style.clipPath = ''; if (!calm()) roll = all.animate({ clipPath: ['inset(0 100% 0 0)', 'inset(0 0 0 0)'] }, { duration: 1400, easing: 'cubic-bezier(.65,.05,.25,1)' }); }
  // The one that opens goes over the others. When it is there, they are bands again under it.
  function show(i) {
    roll?.finish(); all.style.clipPath = ''; const was = open; open = i; clearTimeout(rest);
    skins.forEach((s, k) => { s.style.zIndex = k === i ? 3 : k === was ? 2 : ''; s.classList.toggle('still', k !== i && k !== was); s.classList.toggle('whole', k === i || i >= 0 && k === was); });
    names.forEach((n, k) => n.setAttribute('aria-pressed', k === i));
    rest = setTimeout(() => skins.forEach((s, k) => { if (k === open) return; s.classList.add('still'); s.classList.remove('whole'); s.style.zIndex = ''; s.offsetWidth; s.classList.remove('still'); }), calm() ? 0 : 520);
  }
  const at = x => { const q = paint.getBoundingClientRect(); return Math.max(0, Math.min(6, Math.floor((x - q.left) / q.width * 7))); };
  pic.addEventListener('click', e => show(open < 0 ? at(e.clientX) : -1));
  names.forEach((n, i) => { button(n, () => show(open === i ? -1 : i)); n.setAttribute('aria-pressed', 'false'); });
  // A thumb is larger than a name: the nearest one is meant.
  words.addEventListener('click', e => {
    if (!finger || e.target.closest('.theme, a')) return;
    const far = n => Math.min(...[...n.getClientRects()].map(q => Math.hypot(Math.max(q.left - e.clientX, 0, e.clientX - q.right), Math.max(q.top - e.clientY, 0, e.clientY - q.bottom)))), near = names.reduce((a, b) => far(b) < far(a) ? b : a);
    if (far(near) < 22) near.click();
  });
  if (!calm()) { all.style.clipPath = 'inset(0 100% 0 0)'; seen(pic, () => { if (all.style.clipPath) unroll(); }); }
  paint.append(all);
});

/* ---------- the commands ---------- */
near('.terminal', box => {
  const copy = $('.copy', box), lines = $('pre', box), told = $('.aloud', box); let back;
  copy.hidden = false;
  copy.addEventListener('click', async () => {
    try { await navigator.clipboard.writeText(lines.textContent); } catch { getSelection().selectAllChildren(lines); return; }
    clearTimeout(back); copy.classList.add('copied'); told.textContent = 'Copied';
    back = setTimeout(() => { copy.classList.remove('copied'); told.textContent = ''; }, 1500);
  });
});

/* ---------- the button again ----------
   It is the first one: it does the same, and the line under it says the same. */
{
  const first = $('.first .say'), last = $('.last .say');
  new MutationObserver(() => { $('.then', last).textContent = $('.then', first).textContent; last.classList.toggle('said', first.classList.contains('said')); }).observe(first, { subtree: true, childList: true, characterData: true, attributeFilter: ['class'] });
  $('.last .for-touch').addEventListener('click', e => { e.preventDefault(); $('.first .for-touch').click(); });
}
