// Light and Dark: as the system is, and with it, until someone picks.
const sides = document.querySelectorAll('[name=side]'), night = matchMedia('(prefers-color-scheme: dark)');
const turn = dark => {
  sides[+dark].checked = true;
  for (const m of document.querySelectorAll('meta[name=theme-color]')) m.content = dark ? '#000000' : '#ffffff';
};
const follow = () => turn(night.matches);
follow();
night.addEventListener('change', follow);
for (const s of sides) s.addEventListener('change', () => { night.removeEventListener('change', follow); turn(sides[1].checked); });

// Add to Plain is a link to the file. A Mac opens it in Plain, a phone or a tablet shares it when its browser can.
const on = document.documentElement.dataset.on;
for (const a of document.querySelectorAll('.t-add')) {
  if (on === 'mac') {
    a.href = a.dataset.link;
    a.removeAttribute('download');
    // An older Plain, or none, says nothing.
    a.addEventListener('click', () => { a.previousElementSibling.innerHTML = 'Nothing happened? <a href="https://github.com/clementrog/plain/releases/latest/download/Plain.zip">Download Plain</a>'; }, { once: true });
  } else if (on === 'touch' && navigator.canShare) {
    const code = a.dataset.link.split('file=')[1].replaceAll('-', '+').replaceAll('_', '/');
    const files = [new File([Uint8Array.from(atob(code), c => c.charCodeAt(0))], decodeURIComponent(a.pathname.split('/').pop()), { type: 'application/json' })];
    const share = async e => {
      e.preventDefault();
      try { await navigator.share({ files }); } catch (x) {
        if (x.name === 'AbortError' || x.name === 'InvalidStateError') return;   // closed, or already open
        a.removeEventListener('click', share);
        a.click();
      }
    };
    if (navigator.canShare({ files })) a.addEventListener('click', share);
  }
}
