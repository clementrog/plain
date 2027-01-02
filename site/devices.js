/* One file, open in Plain on a Mac and on an iPhone. You write in the window, Claude adds its line,
   and the iPhone ticks boxes.

   There are 3 texts, as with the real apps: the one in the window, the one on the iPhone, and the
   file itself between them. The window saves when you leave it. The iPhone saves with its button. */
import { about, calm, createEditor, createRows, endOfList, slideLines, ticked } from './editor.js';

const win = document.querySelector('.win'), $ = s => win.querySelector(s), ed = $('.ed'), sheet = $('.sheet'), pill = $('.pill');
const note = document.querySelector('.note'), save = document.querySelector('.save'), aloud = document.querySelector('.aloud');
const sleep = ms => new Promise(r => setTimeout(r, ms));

const file = [...ed.children].map(row => row.textContent), last = [...ed.children].findIndex(row => row.matches('.claude'));
const LINE = file[last], alone = calm();   // alone: nothing plays, Claude's line is there from the start
const mac = createEditor(ed, { caret: $('.over .caret'), over: $('.over'), changed: () => { unsaved = true; update(); } });
let unsaved = false;                       // you wrote in the window, and did not leave it yet
let claude = null;                         // its line, once it has one
let busy = false;                          // it is writing there

mac.start(alone ? file : file.toSpliced(last, 1), alone ? last : null, '10% of events');
const list = mac.lines[last - 1].id;       // the line over Claude's: it goes under that list

// What shows who wrote what. Until Claude writes, its room is kept under the list.
function update() {
  pill.classList.toggle('on', mac.bar != null);
  if (!alone) room(ed, mac.lines, mac.rowOf, claude != null);
}
function room(box, lines, rowOf, taken) {
  const under = taken ? null : rowOf(lines[endOfList(lines, list)].id);
  for (const row of box.children) row.classList.toggle('room', row === under && row.matches('.task'));
}

/* ---------- the file, and the iPhone ---------- */
let disk = mac.lines;
const rows = createRows(note), wants = new Map();   // wants: the boxes the iPhone changed and did not save
function show() {
  for (const [id, on] of wants) { const line = disk.find(l => l.id === id); if (!line || about(line.s).kind !== 'task' || about(line.s).done === on) wants.delete(id); }
  let fresh = [];
  slideLines(note, () => {
    fresh = rows.render(disk.map(l => wants.has(l.id) ? ticked(l, wants.get(l.id)) : l));
    if (!alone) room(note, disk, rows.of, disk.some(l => l.id === claude));
  });
  for (const row of fresh) if (row.textContent) row.animate({ opacity: [0, 1] }, { duration: 240, easing: 'ease' });
  save.classList.toggle('on', wants.size > 0);
}
note.replaceChildren(); show(); note.getAnimations({ subtree: true }).forEach(a => a.finish());

// You left the window: Plain saves, and the iPhone has the file open.
let soon = 0;
function leave() {
  if (!unsaved) return;
  unsaved = false; disk = busy ? mac.lines.filter(l => l.id !== claude) : mac.lines;
  clearTimeout(soon); soon = setTimeout(show, 250);
}
function tap(box) {
  const id = rows.idOf(box.closest('.ln')), on = box.getAttribute('aria-checked') !== 'true';
  wants.set(id, on); show();
}
save.addEventListener('click', () => {
  disk = disk.map(l => wants.has(l.id) ? ticked(l, wants.get(l.id)) : l);
  wants.forEach((on, id) => mac.set(id, on));
  if (document.activeElement === save) rows.of([...wants.keys()].at(-1))?.querySelector('.cb')?.focus({ preventScroll: true });
  wants.clear(); show(); aloud.textContent = 'Saved to the Mac';
});

/* ---------- Claude writes its line, once ---------- */
// Its place is on the screen, or the foot of the window is when your own lines pushed it further down.
function inSight() {
  const at = mac.rowOf(mac.lines[endOfList(mac.lines, list)].id).getBoundingClientRect(), foot = Math.min(at.bottom + at.height, sheet.getBoundingClientRect().bottom);
  return !document.hidden && foot > 0 && foot <= innerHeight + 1;
}
const moved = () => new Promise(r => { for (const [on, what] of [[window, 'scroll'], [window, 'resize'], [document, 'visibilitychange']]) on.addEventListener(what, r, { once: true, passive: true }); });
async function play() {
  await sleep(1000);
  while (!inSight()) { await moved(); await sleep(350); }
  const words = LINE.slice(6);
  busy = true; win.classList.add('busy');
  const grown = n => ed.style.setProperty('--grown', n);   // how much of the green bar
  grown(0); claude = mac.add(list); update();
  mac.rowOf(claude).querySelector('.cb').animate({ opacity: [0, 1] }, { duration: 240, easing: 'ease' });
  await sleep(260);
  for (let i = 0; i < words.length; i++) {
    while (!mac.letter(words[i])) await sleep(120);
    grown((i + 1) / words.length);
    await sleep(words[i] === ' ' ? 130 : 48 + i * 37 % 45);   // a hand is never even
  }
  mac.done(); busy = false; win.classList.remove('busy'); aloud.textContent = 'Claude added a line: ' + words;
  // Its line is in the file. Your own words get there when you leave.
  const line = mac.lines.find(l => l.id === claude);
  if (!unsaved) disk = mac.lines; else if (line) disk = disk.toSpliced(endOfList(disk, list) + 1, 0, line);
  await sleep(550); show();
}
update();
if (!alone) play();
delete document.documentElement.dataset.play;

/* ---------- hands ---------- */
document.addEventListener('touchstart', () => {}, { passive: true });   // Safari shows a press only if somebody listens
let finger = false, outside = false;
document.addEventListener('pointerdown', e => { finger = e.pointerType !== 'mouse'; outside = !win.contains(e.target); }, true);
document.addEventListener('pointerup', () => { if (!outside) return; if (win.contains(document.activeElement)) document.activeElement.blur(); leave(); }, true);
win.addEventListener('focusout', e => { if (!win.contains(e.relatedTarget)) setTimeout(leave); });   // after the last letter you were composing

win.addEventListener('mousedown', e => {
  if (e.target.closest('.cb') || !e.target.closest('.ed')) e.preventDefault();   // the caret stays where it is
  else if (!finger) mac.open();
});
ed.addEventListener('click', e => {
  const box = e.target.closest('.cb');
  if (box) mac.tick(mac.idOf(box.parentNode)); else if (finger && !mac.writing) mac.writeAt(e.clientX, e.clientY);
});
note.addEventListener('click', e => { const box = e.target.closest('.cb'); if (box) tap(box); });
for (const text of [ed, note]) text.addEventListener('keydown', e => {
  if (e.target.matches('.cb') && (e.key === ' ' || e.key === 'Enter')) { e.preventDefault(); e.target.click(); }
});
ed.addEventListener('keydown', e => {
  if (e.isComposing || mac.writing === false) return;
  if (e.key === 'Escape') { ed.blur(); return; }
  if (!(/Mac/.test(navigator.platform) ? e.metaKey : e.ctrlKey) || e.altKey) return;
  const key = e.key.toLowerCase(), act = key === 'z' ? (e.shiftKey ? mac.redo : mac.undo) : { b: mac.bold, i: mac.italic }[key];
  if (act) { e.preventDefault(); act(); }
});
