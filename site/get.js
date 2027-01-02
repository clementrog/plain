/* The button. On a Mac it is a plain link to the file, and the line over it then says what comes
   next. On a phone it opens the share sheet, or copies the link. */
const say = document.querySelector('.say'), then = say.querySelector('.then');
let back;
function tell(text, ms) {
  clearTimeout(back); then.textContent = text; say.classList.add('said');
  back = setTimeout(() => say.classList.remove('said'), ms);
}
for (const a of document.querySelectorAll('a[href$="Plain.zip"]')) a.addEventListener('click', () => tell('Unzip it, then drag it to Applications.', 20000));

const send = document.querySelector('.button.for-touch');
send.addEventListener('click', async e => {
  e.preventDefault();
  const url = 'https://plainmac.com/';
  if (navigator.share) try { await navigator.share({ title: 'Plain', url }); return; } catch (x) { if (x.name === 'AbortError' || x.name === 'InvalidStateError') return; }
  try { await navigator.clipboard.writeText(url); tell('Link copied. Open it on your Mac.', 6000); } catch { location.href = send.href; }
});
