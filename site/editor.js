/* The text in the two devices: Markdown, and in the Mac window you can write it.

   The page holds the source itself, marks included, and hides them. So a place in the page is a
   place in the text, and what the page shows is always drawn from the text.

   A line keeps its id for as long as it lives. That is how you, Claude and the iPhone write in one
   file at the same moment: each finds its own line, whatever the others did above it. */

const esc = s => s.replace(/[&<>]/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;' })[c]);
const BOX = '<span class="cb" role="checkbox" tabindex="0" contenteditable="false"><svg viewBox="0 0 20 20" aria-hidden="true"><rect x=".75" y=".75" width="18.5" height="18.5" rx="4.4"/><path d="M5.8 10.3 8.5 12.9 14.2 7"/></svg></span>';
const TOKEN = /(\*\*|~~|`)(\S|\S.*?\S)\1|(?<!\*)(\*)([^\s*]|[^\s*].*?[^\s*])\*(?!\*)/g;
const TAG = { '**': 'b', '*': 'em', '~~': 's', '`': 'code' };
const OUT = 'cubic-bezier(.23,1,.32,1)';
export const calm = () => matchMedia('(prefers-reduced-motion: reduce)').matches;

// What the start of a line says. in: its blanks, in columns. step: from there to the words of an item, its box not counted.
const columns = blanks => [...blanks].reduce((n, c) => n + (c === '\t' ? 4 - n % 4 : 1), 0);
export function about(s) {
  const m = s.match(/^(?:(#{1,3}) |[ \t]*(?:(- \[([ xX])\] )|([-*] )|(\d+)\. ))?/), blanks = s.match(/^[ \t]*/)[0];
  const kind = !s ? 'blank' : m[1] ? 'h' + m[1].length : m[2] ? 'task' : m[4] ? 'li' : m[5] ? 'ol' : 'p';
  return { pre: m[0].length, kind, done: !!m[3] && m[3] !== ' ', item: /task|li|ol/.test(kind), blanks, in: columns(blanks), step: (m[5]?.length ?? 0) + 2 };
}
export const ticked = (line, on) => ({ ...line, s: line.s.replace(/\[.\]/, on ? '[x]' : '[ ]') });
// Where a line from Claude goes: under the list that holds this line.
export function endOfList(lines, id) {
  let i = lines.findIndex(l => l.id === id);
  if (i < 0) i = lines.findLastIndex(l => about(l.s).kind === 'task');
  if (i < 0) return lines.length - 1;
  while (i + 1 < lines.length && about(lines[i + 1].s).item) i++;
  return i;
}

/* ---------- lists in lists ----------
   As in the app: an item goes in to where the words of the one over it start, and takes the lines under it along. */
// Where each line stands: how many items it is under, how far in it shows, and the numbered list it counts in.
function outline(all) {
  const open = [];
  return all.map(s => {
    const l = about(s); if (!s.trim()) return {};
    while (open.length && (open.at(-1).in > l.in || !l.item && open.at(-1).in === l.in)) open.pop();
    if (!l.item) return {};
    if (open.at(-1)?.in !== l.in) open.push({ in: l.in });
    const top = open.at(-1), deep = open.length - 1;
    top.list = l.kind === 'ol' ? top.list || {} : null;
    return { deep, inset: deep + (open[0].in > 0), list: top.list };
  });
}
// The item over line k that says where it may go: in, the one on its own level. Out, the one it is under.
function decider(all, k, out) {
  const at = about(all[k]).in;
  while (k-- > 0) {
    const l = about(all[k]); if (!all[k].trim()) continue;
    if (l.item ? l.in < at || !out && l.in === at : !l.in || !out && l.in < at) return l.item && (out || l.in === at) ? all[k] : null;
  }
  return null;
}
// The start of the item after this one.
const nextOf = s => { const l = about(s); return l.blanks + { task: '- [ ] ', li: s.slice(l.blanks.length, l.pre), ol: parseInt(s) + 1 + '. ' }[l.kind]; };
const moved = (s, by) => ' '.repeat(Math.max(0, about(s).in + by)) + s.slice(about(s).blanks.length);

// The numbers in the list around line k count by one again. start: the number of an item that is the first of its list.
function count(all, k, start = (k, n) => n) {
  const is = outline(all), last = new Map(), within = s => !s.trim() || about(s).item || about(s).in > 0;
  while (k && within(all[k - 1])) k--;
  for (; k < all.length && within(all[k]); k++) {
    const { list } = is[k], n = parseInt(all[k]); if (!list) continue;
    const to = last.has(list) ? last.get(list) + 1 : start(k, n), l = about(all[k]), by = about(to + '. ').step - l.step;
    last.set(list, to); if (to === n) continue;
    all[k] = l.blanks + to + all[k].slice(l.blanks.length + l.step - 2);
    if (by) for (let u = k + 1; u < all.length && (!all[u].trim() || about(all[u]).in > l.in); u++) if (all[u].trim()) all[u] = moved(all[u], by);
  }
}
const withText = (lines, all) => lines.map((l, k) => l.s === all[k] ? l : { ...l, s: all[k] });

// The items in lines i to j, one level in or out. Null: these are not all items. The same lines: they cannot go.
function nest(lines, i, j, out) {
  const all = lines.map(l => l.s), was = outline(all), tops = [];
  for (let k = i; k <= j; k++) {
    if (tops.length && (!all[k].trim() || about(all[k]).in > about(all[tops.at(-1)]).in)) continue;   // it goes with the one it is under
    if (!about(all[k]).item) return null;
    tops.push(k);
  }
  for (const k of tops) {
    const l = about(all[k]), up = decider(all, k, out), o = up && about(up);
    if (out ? !l.in : !up) { if (k === tops[0]) return lines; continue; }
    const to = out ? o?.blanks ?? '' : ' '.repeat(o.in + o.step);
    all[k] = to + all[k].slice(l.blanks.length);
    for (let n = k + 1; all[n]?.trim() && about(all[n]).in > l.in; n++) all[n] = moved(all[n], columns(to) - l.in);
  }
  // A list that starts anew starts at 1, or where the one that left it did.
  count(all, tops[0], (k, n) => {
    const { list } = was[k], first = list && was.findIndex(w => w.list === list);
    return tops.includes(k) ? 1 : list && first < k && tops.some(t => was[t].list === list) ? (out ? 1 : parseInt(lines[first].s)) : n;
  });
  return withText(lines, all);
}

// The line in pieces: [from, to, tag or 'mk', token].
function pieces(s, pre) {
  const out = []; let k = pre, n = 0;
  const add = (...p) => p[0] < p[1] && out.push(p);
  for (const m of s.slice(pre).matchAll(TOKEN)) {
    const a = pre + m.index, b = a + m[0].length, q = m[1] || m[3];
    add(k, a); add(a, a + q.length, 'mk', n); add(a + q.length, b - q.length, TAG[q], n); add(b - q.length, b, 'mk', n);
    k = b; n++;
  }
  add(k, s.length);
  return out;
}

/* ---------- lines on the page ---------- */
export function createRows(box) {
  const rows = new Map();
  function paint(row, s, deep, inset) {
    const { el } = row, { pre, kind, done } = about(s), shape = (pre ? 'pre ' : '') + (kind === 'task');
    if (row.shape !== shape) {
      el.innerHTML = (pre ? '<span class="mk pre"></span>' : '') + (kind === 'task' ? BOX : '') + '<span class="tx"></span>';
      row.shape = shape; row.html = null;
    }
    el.classList.remove(row.kind); el.classList.add('ln', row.kind = kind); el.classList.toggle('done', done);
    if (pre) el.firstChild.textContent = s.slice(0, pre);
    if (kind === 'ol' || kind === 'li') el.dataset.n = kind === 'ol' ? parseInt(s) + '.' : '•◦▪'[deep % 3];
    if (row.inset !== inset) el.style.setProperty('--in', inset);
    const tx = el.lastChild, fresh = pieces(s, pre).map(([a, b, tag, n]) => {
      const words = esc(s.slice(a, b));
      return tag === 'mk' ? `<span class="mk" data-t="${n}">${words}</span>` : tag ? `<${tag}>${words}</${tag}>` : words;
    }).join('') || '<br>', other = row.html !== fresh, shifted = row.inset !== undefined && row.inset !== inset;
    row.inset = inset;
    if (other) {   // marks that show go on showing, until the caret says otherwise
      const seen = [...tx.querySelectorAll('.seen')].map(e => e.dataset.t);
      tx.innerHTML = row.html = fresh;
      tx.querySelectorAll('.mk').forEach(e => e.classList.toggle('seen', seen.includes(e.dataset.t)));
    }
    const check = kind === 'task' && el.querySelector('.cb');
    if (check) { check.setAttribute('aria-checked', done); check.setAttribute('aria-label', tx.textContent.trim() || 'Empty line'); }
    row.s = s; row.deep = deep;
    return other || shifted;
  }
  return {
    of: id => rows.get(id)?.el,
    idOf: el => [...rows].find(([, r]) => r.el === el)?.[0],
    forget() { rows.forEach(r => { r.s = r.shape = null; }); },
    // A line that did not change keeps its element, so what moves in it goes on. Gives the lines with new words, or in a new place.
    render(lines) {
      const ids = new Set(lines.map(l => l.id)), fresh = [];
      for (const [id, r] of rows) if (!ids.has(id)) { r.el.remove(); rows.delete(id); }
      const mine = new Set([...rows.values()].map(r => r.el));
      for (const n of [...box.childNodes]) if (!mine.has(n)) n.remove();
      const stands = outline(lines.map(l => l.s)); let next = box.firstChild;
      for (const [i, { id, s }] of lines.entries()) {
        let row = rows.get(id);
        if (!row) rows.set(id, row = { el: document.createElement('div'), kind: 'ln' });
        const { deep = 0, inset = 0 } = stands[i];
        if ((row.s !== s || row.deep !== deep || row.inset !== inset) && paint(row, s, deep, inset)) fresh.push(row.el);
        if (row.el === next) next = next.nextSibling; else box.insertBefore(row.el, next);
      }
      return fresh;
    },
  };
}

/* ---------- lines that move ---------- */
const topOf = e => e.getBoundingClientRect().top;
const stop = e => e.getAnimations().forEach(a => a.id === 'slide' && a.cancel());
const slide = (e, d, ms) => Math.abs(d) > .5 && e.animate({ transform: [`translateY(${d}px)`, 'none'] }, { id: 'slide', duration: ms, easing: OUT });
// Runs fn. The lines it moved slide from where they were seen.
export function slideLines(box, fn, ms = 240) {
  if (calm()) { fn(); return; }
  const was = [...box.children].map(e => [e, topOf(e)]);
  was.forEach(([e]) => stop(e)); fn();
  was.filter(([e]) => e.isConnected).map(([e, y]) => [e, y - topOf(e)]).forEach(([e, d]) => slide(e, d, ms));
}

/* ---------- the text you write in ---------- */
export function createEditor(ed, { caret, over, changed }) {
  const rows = createRows(ed);
  let ids = 0, composing = false, down = false, rest = 0, native = false;
  let past = [], undone = [], lastKind = '', lastTime = 0;
  let marked = true;      // the marks at the caret show
  let arrived = false;    // with the keyboard, and nothing typed or moved yet
  // lines: [{ id, s }]. sel: the caret, as 2 places in the text. claude: where it is writing. bar: the line that is Claude's.
  let now = { lines: [], sel: [0, 0], claude: null, bar: null };

  const join = t => t.lines.map(l => l.s).join('\n');
  const startOf = (t, i) => { let n = 0; for (let k = 0; k < i; k++) n += t.lines[k].s.length + 1; return n; };
  const at = (t, x) => { let i = 0; while (i < t.lines.length - 1 && x > t.lines[i].s.length) x -= t.lines[i++].s.length + 1; return [i, Math.min(x, t.lines[i].s.length)]; };
  const lineOf = (t, id) => t.lines.findIndex(l => l.id === id);

  /* ---------- a text, and the same text after one change ---------- */
  function put(t, a, b, str) {
    const [i, o] = at(t, a), [j, p] = at(t, b), first = t.lines[i], last = t.lines[j];
    const words = (first.s.slice(0, o) + str + last.s.slice(p)).split('\n'), end = words.length - 1;
    const head = o > about(first.s).pre, tail = p < last.s.length, next = words.map(s => ({ id: 0, s }));
    // The id goes with the words. A line with none of its words left is gone, and what is there now is another one.
    if (i < j && tail) next[end].id = last.id;
    if (head || i === j && !end) next[0].id = first.id; else if (i === j && tail) next[end].id = first.id;
    next.forEach(l => { l.id ||= ++ids; });
    const to = { ...t, lines: [...t.lines.slice(0, i), ...next, ...t.lines.slice(j + 1)] };
    if (t.claude) {
      const x = startOf(t, lineOf(t, t.claude.id)) + t.claude.o, y = a < x && b <= x ? x + str.length - (b - a) : a >= x ? x : null;   // null: you took out the words it was in
      const [l, c] = y == null ? [] : at(to, y);
      to.claude = y == null ? null : { id: to.lines[l].id, o: c };
    }
    // You wrote in Claude's line: it is yours now.
    if (t.bar && to.lines.find(l => l.id === t.bar)?.s !== t.lines.find(l => l.id === t.bar)?.s) to.bar = null;
    return to;
  }
  // The same lines with another start. Your caret and Claude's stay on their letter.
  function restart(t, lines) {
    const to = { ...t, lines }, by = i => lines[i].s.length - t.lines[i].s.length;
    const sel = t.sel.map(x => { const [i, o] = at(t, x); return startOf(to, i) + Math.max(0, o + by(i)); });
    const claude = t.claude && { ...t.claude, o: t.claude.o + by(lineOf(t, t.claude.id)) };
    return { ...to, sel, claude, bar: t.bar && lines[lineOf(t, t.bar)]?.s === t.lines[lineOf(t, t.bar)]?.s ? t.bar : null };
  }
  // What the others write is no step of yours. It goes into the text as it is and as it was, so undo never takes it out.
  function everywhere(fn) { now = fn(now); past = past.map(fn); undone = undone.map(fn); }

  function render() {
    rows.render(now.lines);
    for (const { id } of now.lines) rows.of(id).classList.toggle('bar', id === now.bar);
  }

  // You compose over several lines: the browser took them out of the page, and they are read back when you are done.
  const torn = () => composing && at(now, now.sel[0])[0] !== at(now, now.sel[1])[0];

  /* ---------- places ---------- */
  const writing = () => ed.isContentEditable && document.activeElement === ed;
  const shows = t => !t.parentElement.closest('.cb') && (!t.parentElement.classList.contains('mk') || t.parentElement.classList.contains('seen'));
  // A place in the page: [line, place in the line].
  function placeIn(node, off) {
    if (node === ed) return off < ed.children.length ? [off, 0] : [ed.children.length - 1, Infinity];
    const row = (node.nodeType === 3 ? node.parentElement : node)?.closest('.ln');
    if (!row || row.parentNode !== ed) return null;
    const r = document.createRange(); r.setStart(row, 0);
    try { r.setEnd(node, off); } catch { return null; }
    return [[...ed.children].indexOf(row), r.toString().length];
  }
  function placeOf(node, off) {
    const q = placeIn(node, off); if (!q || !now.lines[q[0]]) return null;
    const { s } = now.lines[q[0]];
    return startOf(now, q[0]) + Math.min(Math.max(q[1], about(s).pre), s.length);
  }
  function selection() {
    const s = getSelection();
    if (!writing() || !s.rangeCount) return now.sel;
    const a = placeOf(s.anchorNode, s.anchorOffset), b = placeOf(s.focusNode, s.focusOffset);
    return a == null || b == null ? now.sel : [Math.min(a, b), Math.max(a, b)];
  }
  // The page tells of a new selection a little late. So this is asked too before anybody else writes.
  function follow() {
    const sel = composing ? now.sel : selection(); if (sel.join() === now.sel.join()) return;
    now = { ...now, sel }; lastKind = ''; arrived = false;
  }
  function textsIn(row) {
    const walk = document.createTreeWalker(row, NodeFilter.SHOW_TEXT), out = []; let n = 0;
    for (let t; (t = walk.nextNode()); n += t.data.length) if (shows(t)) out.push([t, n]);
    return out;
  }
  function pointAt(x) {
    const [l, o] = at(now, x), row = ed.children[l]; let near = null;
    for (const [t, n] of textsIn(row)) {
      if (o <= n + t.data.length) return o < n && near ? near : [t, Math.max(0, o - n)];
      near = [t, t.data.length];
    }
    return near || [row.lastChild, 0];
  }
  function select(a, b = a) {
    now = { ...now, sel: [a, b] };
    if (!writing()) return;
    getSelection().setBaseAndExtent(...pointAt(a), ...pointAt(b));
    place(); caret.scrollIntoView({ block: 'nearest', inline: 'nearest' });
  }

  // The text after an edit, the caret where the edit leaves it. Its marks open first: a caret has no place in hidden ones.
  function show(a, b = a) {
    render(); now = { ...now, sel: [a, b] }; near().forEach(e => e.classList.add('seen'));
    select(a, b); marks(true); changed();
  }

  // Where a range is drawn. Safari puts an empty box before a word that starts a line.
  const boxesOf = r => { const all = [...r.getClientRects()], drawn = all.filter(q => q.width > 0); return drawn.length ? drawn : all; };

  /* ---------- the caret ----------
     Drawn here with a mouse and keys, so it is the same from the first frame on, and goes with the
     words when they slide. By finger it is the phone's own. */
  function place(from) {
    const s = getSelection(), on = writing() && s.rangeCount;
    const [l, o] = on && placeIn(s.focusNode, s.focusOffset) || at(now, now.sel[1]), row = ed.children[l]; if (!row) return;
    caret.classList.toggle('off', native || !marked || on && !s.isCollapsed);
    const tx = row.lastChild, sheet = over.getBoundingClientRect(), r = document.createRange(); let before, after;
    for (const [t, n] of textsIn(row)) {
      if (o > n && o <= n + t.data.length) { r.setStart(t, o - n - 1); r.setEnd(t, o - n); before = boxesOf(r).at(-1); }
      if (o >= n && o < n + t.data.length) { r.setStart(t, o - n); r.setEnd(t, o - n + 1); after = boxesOf(r)[0]; }
      if (after) break;
    }
    const q = before && !(after && after.top > before.top + 4) ? { x: before.right, y: (before.top + before.bottom) / 2 } : after ? { x: after.left, y: (after.top + after.bottom) / 2 } : null;
    const size = parseFloat(getComputedStyle(tx).fontSize), h = Math.round(size * (size > 23 ? 1.2 : 1.35)), b = tx.getBoundingClientRect(), dot = devicePixelRatio;
    const x = Math.round(((q ? q.x : b.left) - sheet.left) * dot) / dot, y = Math.round((q ? q.y : (b.top + b.bottom) / 2) - sheet.top - h / 2);
    const style = `left: ${x}px; top: ${y}px; height: ${h}px;`, moved = style !== caret.style.cssText;
    caret.style.cssText = style;
    for (const a of caret.getAnimations()) if (a.id === 'slide') a.cancel(); else if (moved) a.currentTime = 0;   // it does not blink while you type
    if (from && Math.abs(from.top - y) < 4) caret.animate({ transform: [`translateX(${from.left - x}px)`, 'none'] }, { id: 'slide', duration: GLIDE, easing: OUT });
  }
  const caretAt = () => { const c = caret.getBoundingClientRect(), o = over.getBoundingClientRect(); return { left: c.left - o.left, top: c.top - o.top }; };

  /* ---------- marks ----------
     Those of the words the caret is in, and the # of its line. They wait for the caret to rest, so
     clicking and arrowing through a line moves nothing. Then the words beside them slide. */
  function near() {
    const [a, b] = now.sel, [i, o] = at(now, a), [j, p] = at(now, b); if (!marked || i !== j) return new Set();
    const { s } = now.lines[i], { pre, kind } = about(s), row = ed.children[i], all = pieces(s, pre), out = new Set();
    if (kind[0] === 'h') out.add(row.firstChild);
    for (const n of new Set(all.map(q => q[3]))) if (n != null) {
      const own = all.filter(q => q[3] === n);
      if (p >= own[0][0] && o <= own.at(-1)[1]) row.querySelectorAll(`[data-t="${n}"]`).forEach(e => out.add(e));
    }
    return out;
  }
  function marks(typed) {
    clearTimeout(rest);
    const want = near(); if (typed) want.forEach(e => e.classList.add('seen'));
    const turn = [...ed.querySelectorAll('.mk.seen')].filter(e => !want.has(e)).concat([...want].filter(e => !e.classList.contains('seen')));
    if (!turn.length) return;
    const from = caretAt();
    glide([...new Set(turn.map(e => e.closest('.ln')))], () => turn.forEach(e => e.classList.toggle('seen')));
    place(calm() ? null : from);
  }
  function settle() { clearTimeout(rest); if (!down && !composing) rest = setTimeout(marks, 250); }

  const GLIDE = 200, LOOK = ['fontFamily', 'fontSize', 'fontWeight', 'fontStyle', 'letterSpacing', 'color', 'backgroundColor', 'borderRadius', 'textDecorationLine'], gliding = new Map();
  const land = row => gliding.get(row)?.land();
  // The words of a line, by their place in it: what is seen, and where.
  function wordsIn(row) {
    const out = new Map(), r = document.createRange();
    for (const [t, n] of textsIn(row)) {
      const like = t.parentElement, style = getComputedStyle(like), look = Object.fromEntries(LOOK.map(p => [p, style[p]])), cut = [...t.data.matchAll(/\S+/g)];
      r.selectNodeContents(t);
      if (like.matches('code, s') && boxesOf(r).length === 1) cut.splice(0, cut.length, Object.assign([t.data], { index: 0 }));
      for (const m of cut) {
        r.setStart(t, m.index); r.setEnd(t, m.index + m[0].length);
        const q = boxesOf(r)[0]; if (q) out.set(n + m.index, { text: m[0], mark: like.matches('.mk'), look, q, opacity: 1 });
      }
    }
    return out;
  }
  // Runs `change`, which opens and closes marks in these lines. The text is in its last state at once. What slides is a copy of each word, over it.
  function glide(changed, change) {
    if (calm()) { change(); return; }
    const all = [...ed.children], tops = all.map(topOf), was = changed.map(row => gliding.get(row)?.where() || wordsIn(row));
    changed.forEach(land); all.forEach(stop); change();
    const moved = all.map((e, i) => tops[i] - topOf(e)), is = changed.map(wordsIn), sheet = over.getBoundingClientRect();
    all.forEach((e, i) => slide(e, moved[i], GLIDE));
    changed.forEach((row, i) => {
      const dy = moved[all.indexOf(row)], ghosts = new Map(), moves = [], before = [...was[i].keys()], keys = [...is[i].keys()];
      const line = (a, b) => Math.abs(a.q.top - dy - b.q.top) < 4;   // on the same line of the paragraph, before and after
      const go = (key, w, q, frames) => {
        const g = document.createElement('span'); g.textContent = w.text; Object.assign(g.style, w.look);
        g.style.cssText += `;left:${q.left - sheet.left}px;top:${q.top - sheet.top}px;height:${q.height}px;line-height:${q.height}px`;
        over.append(g); ghosts.set(key, [g, w]);
        moves.push(g.animate(frames, { duration: GLIDE, easing: OUT, fill: 'both' }));
      };
      const by = (x, y = 0) => `translate(${x}px, ${y}px)`;
      const shift = k => { const a = was[i].get(k), b = is[i].get(k); return a && b && line(a, b) ? a.q.left - b.q.left : null; };
      // A word with no neighbour to follow goes as far as the marks are wide.
      keys.forEach((k, n) => {
        const b = is[i].get(k), a = was[i].get(k), d = shift(k);
        if (d != null) go(k, b, b.q, { transform: [by(d, dy), 'none'], opacity: [a.opacity, 1] });
        else go(k, b, b.q, { transform: [by(a ? shift(keys[n - 1]) ?? (a.q.top > b.q.top ? 24 : -24) : b.mark ? shift(keys[n - 1]) ?? 0 : 0, dy), 'none'], opacity: [0, 1] });
      });
      before.forEach((k, n) => {
        const a = was[i].get(k), b = is[i].get(k); if (b && line(a, b)) return;
        const d = b ? -(shift(before[n + 1]) ?? (a.q.top > b.q.top ? 24 : -24)) : -(shift(before[n - 1]) ?? 0);
        go(b ? 'gone ' + k : k, a, a.q, { transform: ['none', by(d, -dy)], opacity: [a.opacity, 0, 0] });
      });
      row.classList.add('gliding');
      const flight = {
        where: () => new Map([...ghosts].map(([k, [g, w]]) => [k, { ...w, q: g.getBoundingClientRect(), opacity: +getComputedStyle(g).opacity }])),
        land() { if (gliding.get(row) !== flight) return; gliding.delete(row); ghosts.forEach(([g]) => g.remove()); row.classList.remove('gliding'); },
      };
      gliding.set(row, flight);
      Promise.all(moves.map(m => m.finished)).then(flight.land, () => {});
    });
  }

  /* ---------- your edits ---------- */
  function remember(kind) {
    const time = Date.now();
    if (!(kind === 'type' && lastKind === 'type' && time - lastTime < 1200)) past.push({ ...now, sel: selection() });
    undone = []; lastKind = kind; lastTime = time; arrived = false;
  }
  function write(a, b, str, kind = 'edit', to = [a + str.length]) {
    remember(kind); now = put(now, a, b, str);
    gliding.forEach(f => f.land()); show(...to);
  }
  function back(from, to) {
    if (!from.length) return;
    to.push({ ...now, sel: selection() }); now = from.pop(); lastKind = '';
    gliding.forEach(f => f.land()); show(...now.sel);
  }
  const undo = () => back(past, undone), redo = () => back(undone, past);
  function relist(lines) {
    if (lines === now.lines) return;
    const sel = selection(); remember('edit'); now = restart({ ...now, sel }, lines);
    gliding.forEach(f => f.land()); show(...now.sel);
  }
  // Tab, or ⇧Tab. False: you came with the keyboard and did nothing here yet, so the key goes on to the next control.
  function tab(out) {
    if (arrived) return false;
    const [a, b] = selection(), [i] = at(now, a), [j, p] = at(now, b);
    const to = nest(now.lines, i, j > i && p <= about(now.lines[j].s).pre ? j - 1 : j, out);
    if (to) relist(to); else if (!out) write(...whole(a, b), '\t', 'type');
    return true;
  }

  function newLine(a, b) {
    const [i, o] = at(now, a), { s } = now.lines[i], { pre, kind, item, blanks } = about(s), start = startOf(now, i);
    // In the same step: the numbers below count on.
    const on = () => { if (kind !== 'ol') return; const all = now.lines.map(l => l.s); count(all, i); now = restart(now, withText(now.lines, all)); show(...now.sel); };
    if (item && a === b && s.length === pre) {   // Return on an empty item: it is the next one of the list around it. With none around, the list ends
      if (!blanks) { write(start, start + pre, ''); return on(); }
      const up = decider(now.lines.map(l => l.s), i, true);
      return relist(nest(up ? now.lines.with(i, { ...now.lines[i], s: blanks + nextOf(up).trimStart() }) : now.lines, i, i, true));
    }
    write(a, b, '\n' + (item && o >= pre ? nextOf(s) : '')); on();
  }
  function around(a, b, q) {
    if (at(now, a)[0] !== at(now, b)[0]) return;
    const s = join(now), n = q.length, words = s.slice(a, b), stars = s.slice(0, a).match(/\**$/)[0].length;
    if ((q === '*' ? stars % 2 : stars > 1) && s.slice(b, b + n) === q) write(a - n, b + n, words, 'edit', [a - n, b - n]);
    else if (words.length > 2 * n && words.startsWith(q) && words.endsWith(q) && (n > 1 || words[1] !== '*')) write(a, b, words.slice(n, -n), 'edit', [a, b - 2 * n]);
    else write(a, b, q + words + q, 'edit', [a + n, b + n]);
  }
  // From one line's first word to another's: whole lines, with their boxes.
  function whole(a, b) {
    const [i, o] = at(now, a), [j, p] = at(now, b);
    if (i === j || o > about(now.lines[i].s).pre) return [a, b];
    if (p <= about(now.lines[j].s).pre) return [startOf(now, i), startOf(now, j)];
    return i === 0 && b === join(now).length ? [0, b] : [a, b];
  }

  ed.addEventListener('beforeinput', e => {
    const t = e.inputType;
    if (composing || /Composition/.test(t)) return;
    e.preventDefault();
    let [a, b] = selection();
    if (a !== b) [a, b] = whole(a, b);
    else if (t === 'deleteContentBackward') {
      const [i, o] = at(now, a), { pre, item, blanks } = about(now.lines[i].s);
      if (o <= pre) { if (item && blanks) relist(nest(now.lines, i, i, true)); else if (pre) write(a - o, a - o + pre, ''); else if (a) write(a - 1, a, ''); return; }   // a level out, then the box goes, then the line joins the one above
    }
    if (a === b && (t.startsWith('delete') || t === 'insertReplacementText')) {
      const r = e.getTargetRanges?.()[0], x = r && placeOf(r.startContainer, r.startOffset), y = r && placeOf(r.endContainer, r.endOffset);
      if (x != null && y != null) [a, b] = [Math.min(x, y), Math.max(x, y)];
    }
    if (t === 'insertText') write(a, b, e.data ?? '', 'type');
    else if (t === 'insertParagraph' || t === 'insertLineBreak') newLine(a, b);
    else if (t === 'formatBold') around(a, b, '**');
    else if (t === 'formatItalic') around(a, b, '*');
    else if (t === 'historyUndo') undo();
    else if (t === 'historyRedo') redo();
    else if (t.startsWith('insert')) write(a, b, (e.dataTransfer?.getData('text/plain') || e.data || '').replace(/\r\n?/g, '\n'));
    else if (t.startsWith('delete') && a !== b) write(a, b, '', 'delete');
  });
  // A keyboard that composes, or anything else that wrote in the page by itself: read it back.
  function readBack() {
    const was = join(now), lines = [...ed.childNodes].map(n => n.textContent), is = lines.join('\n'), s = getSelection();
    const q = s.focusNode && placeIn(s.focusNode, s.focusOffset), caretNow = q ? lines.slice(0, q[0]).reduce((n, l) => n + l.length + 1, 0) + Math.min(q[1], lines[q[0]].length) : null;
    if (was !== is) {
      let end = 0, start = 0;
      while (end < Math.min(was.length, is.length - (caretNow ?? 0)) && was.at(-1 - end) === is.at(-1 - end)) end++;
      while (start < Math.min(was.length, is.length) - end && was[start] === is[start]) start++;
      remember('type'); now = put(now, start, was.length - end, is.slice(start, is.length - end));
    }
    rows.forget(); show(Math.min(caretNow ?? now.sel[1], join(now).length));
  }
  ed.addEventListener('compositionstart', () => { follow(); composing = true; clearTimeout(rest); gliding.forEach(f => f.land()); });
  ed.addEventListener('compositionend', () => { composing = false; readBack(); });
  ed.addEventListener('input', () => { if (!composing) readBack(); });
  function copy(e, cut) {
    const [a, b] = whole(...selection()); e.preventDefault(); if (a === b) return;
    e.clipboardData.setData('text/plain', join(now).slice(a, b)); if (cut) write(a, b, '');
  }
  ed.addEventListener('copy', e => copy(e));
  ed.addEventListener('cut', e => copy(e, true));
  ed.addEventListener('dragstart', e => e.preventDefault());
  ed.addEventListener('drop', e => e.preventDefault());
  document.addEventListener('selectionchange', () => {
    if (!writing()) return;
    follow(); place(); settle();
  });

  /* ---------- writing starts when you ask for it ----------
     Until then the text is a page like any other, and its caret a picture: a finger on a box never opens a keyboard. */
  function open() {
    if (ed.isContentEditable) return;
    marked = true; ed.contentEditable = 'true'; ed.setAttribute('role', 'textbox'); ed.setAttribute('aria-multiline', 'true');
  }
  // By finger: the caret goes to the nearest edge of the word.
  function writeAt(x, y) {
    open();
    const p = document.caretPositionFromPoint?.(x, y), r = !p && document.caretRangeFromPoint?.(x, y);
    const to = p ? placeOf(p.offsetNode, p.offset) : r ? placeOf(r.startContainer, r.startOffset) : null, t = join(now);
    let a = to ?? t.length, b = a;
    while (a > 0 && /[\p{L}\p{N}]/u.test(t[a - 1])) a--;
    while (b < t.length && /[\p{L}\p{N}]/u.test(t[b])) b++;
    ed.focus(); select(to == null ? t.length : to - a < b - to ? a : b); settle();
  }
  ed.addEventListener('pointerdown', e => { down = true; arrived = false; native = e.pointerType !== 'mouse'; ed.classList.toggle('native', native); });
  for (const end of ['pointerup', 'pointercancel']) addEventListener(end, () => { if (down) { down = false; settle(); } });
  // Escape. The keyboard stays on the text, closed again, so Tab goes on from here.
  let closing = false;
  function close() { closing = true; ed.blur(); ed.focus({ preventScroll: true }); closing = false; }
  ed.addEventListener('focus', () => {
    if (closing) return;
    marked = true;
    if (!ed.isContentEditable && ed.matches(':focus-visible')) { open(); select(...now.sel); arrived = true; }
    place(); settle();
  });
  ed.addEventListener('blur', () => {
    lastKind = ''; caret.classList.add('off');
    if (document.activeElement === ed) return;   // the browser went to the back, the text is still the one you write in
    ed.removeAttribute('contenteditable'); ed.removeAttribute('aria-multiline'); ed.setAttribute('role', 'group');
    marked = false; marks();
  });
  new ResizeObserver(() => { gliding.forEach(f => f.land()); place(); }).observe(ed);
  ed.spellcheck = false; ed.setAttribute('autocorrect', 'off'); ed.tabIndex = 0; ed.setAttribute('role', 'group');

  return {
    open, close, writeAt, undo, redo, tab,
    bold: () => around(...selection(), '**'), italic: () => around(...selection(), '*'),
    get lines() { return now.lines; },
    get bar() { return now.bar; },
    get writing() { return writing(); },
    rowOf: rows.of, idOf: rows.idOf,
    // The text as it was written in the page, the caret at the end of these words.
    start(lines, bar, words) {
      now = { lines: lines.map(s => ({ id: ++ids, s })), sel: [0, 0], claude: null, bar: null };
      if (bar != null) now.bar = now.lines[bar].id;
      const x = join(now).indexOf(words) + words.length;
      ed.replaceChildren(); now.sel = [x, x]; render(); near().forEach(e => e.classList.add('seen')); place();
    },
    tick(id) {
      const i = lineOf(now, id), sel = selection();
      remember('edit'); now = restart({ ...now, sel }, now.lines.with(i, ticked(now.lines[i], !about(now.lines[i].s).done)));
      render(); select(...sel); changed();
    },
    // The same, from the iPhone.
    set(id, on) {
      everywhere(t => { const i = lineOf(t, id); return i < 0 || about(t.lines[i].s).kind !== 'task' ? t : restart(t, t.lines.with(i, ticked(t.lines[i], on))); });
      render();
    },
    // Claude's own line, after the list this one is in: empty at first, then a letter at a time.
    add(after) {
      follow(); if (torn()) return null;
      const id = ++ids, s = '- [ ] ';
      everywhere(t => {
        const i = endOfList(t.lines, after), x = startOf(t, i) + t.lines[i].s.length;
        return { ...t, lines: t.lines.toSpliced(i + 1, 0, { id, s }), sel: t.sel.map(y => y > x ? y + s.length + 1 : y), claude: { id, o: s.length }, bar: id };
      });
      render(); place();
      return id;
    },
    // Not while you compose a letter in the very same line, or over several.
    letter(c) {
      follow();
      const mine = now.claude && lineOf(now, now.claude.id), [i] = at(now, now.sel[0]), [j] = at(now, now.sel[1]);
      if (torn() || composing && mine === i) return false;
      everywhere(t => {
        if (!t.claude) return t;
        const i = lineOf(t, t.claude.id), { o } = t.claude, l = t.lines[i], x = startOf(t, i) + o;
        return { ...t, lines: t.lines.with(i, { id: l.id, s: l.s.slice(0, o) + c + l.s.slice(o) }), sel: t.sel.map(y => y >= x ? y + 1 : y), claude: { id: l.id, o: o + 1 } };
      });
      if (mine == null) return true;
      const range = getSelection(), turned = range.focusNode && range.anchorNode && placeOf(range.anchorNode, range.anchorOffset) > placeOf(range.focusNode, range.focusOffset);
      render();
      if (writing() && (mine === i || mine === j)) { const [a, b] = turned ? [now.sel[1], now.sel[0]] : now.sel; getSelection().setBaseAndExtent(...pointAt(a), ...pointAt(b)); }
      place();
      return true;
    },
    done() { everywhere(t => ({ ...t, claude: null })); },
  };
}
