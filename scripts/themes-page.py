#!/usr/bin/env python3
"""Writes themes/index.html, plainmac.com/themes, from the theme files: python3 scripts/themes-page.py

To accept a theme that came in as an issue:
1. Save its JSON as themes/community/<name>.plaintheme, and add its one line to it: "about": "…".
2. Run this script. A file that breaks a rule stops it, with one sentence, and the page stays as it was.
3. Look at the page, in light and in dark.
4. Commit the theme and the page, and push.
5. Close the issue.

With a folder as its argument, it does the same for a copy of the site there.
"""
import base64, html, json, re, sys, unicodedata, urllib.parse
from pathlib import Path

FIRST = ["graphite", "mineral", "catppuccin", "tokyo-night", "gruvbox", "rose-pine"]
SANS = '-apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, "Helvetica Neue", Arial, sans-serif'
FONTS = {
    "System Sans": SANS,
    "System Mono": "ui-monospace, Menlo, Consolas, monospace",
    "System Serif": 'ui-serif, "New York", Georgia, serif',
    "System Rounded": f'ui-rounded, "SF Pro Rounded", {SANS}',
}


class Problem(Exception):
    pass


# The colors, as Plain draws them: the same rule and the same mixes as its ThemeFile.swift.

def rgb(text):
    return tuple(int(text[i:i + 2], 16) / 255 for i in (1, 3, 5))

def code(color):
    return "#" + "".join(f"{int(value * 255 + 0.5):02X}" for value in color)

def lay(color, alpha, under):
    return tuple(u + (c - u) * alpha for c, u in zip(color, under))

def contrast(a, b):
    def luminance(color):
        r, g, b = (v / 12.92 if v <= 0.04045 else ((v + 0.055) / 1.055) ** 2.4 for v in color)
        return 0.2126 * r + 0.7152 * g + 0.0722 * b
    a, b = luminance(a), luminance(b)
    return (max(a, b) + 0.05) / (min(a, b) + 0.05)

BLACK, WHITE = (0.0, 0.0, 0.0), (1.0, 1.0, 1.0)

def is_dark(page):
    return contrast(page, WHITE) > contrast(page, BLACK)

def readable(color, pages):
    """A color that carries words goes toward black or white until it reads on everything it is drawn on."""
    end = WHITE if is_dark(pages[0]) else BLACK
    for step in range(51):
        moved = lay(end, step / 50, color)
        if all(contrast(moved, page) >= 4.5 for page in pages):
            return moved
    return end

def row(tint, alpha, text, page):
    """A changed line in Review Edits. It leaves room for the words on it, which are on a stronger tint."""
    strong = alpha * 2
    while strong > 0.1 and contrast(text, lay(tint, strong, page)) < 4.5:
        strong -= 0.01
    return lay(tint, min(alpha, strong - 0.08), page)

def side(colors):
    page = rgb(colors["page"])
    dark = is_dark(page)
    def given(role, otherwise):
        return rgb(colors[role]) if role in colors else otherwise
    ink = rgb(colors["text"])
    panel = given("panel", lay(ink, 0.07 if dark else 0.03, page))
    accent = readable(rgb(colors["accent"]), [page])
    note = given("note", rgb("#FABF38"))
    added = given("added", rgb("#3FB950" if dark else "#2DA44E"))
    removed = given("removed", rgb("#EF5B5B" if dark else "#D1242F"))
    noted, new, old, chosen = (0.22, 0.20, 0.16, 0.20) if dark else (0.24, 0.16, 0.10, 0.14)
    text = readable(ink, [page, lay(note, noted, page), lay(added, new, page),
                          panel, lay(note, noted, panel), lay(accent, chosen, panel)])
    return {
        "bg": page, "card": panel, "text": text, "accent": accent, "note": note,
        "muted": readable(given("muted", lay(ink, 0.6, page)), [page, panel]),
        "plus": readable(added, [page]), "minus": readable(removed, [page]),
        "line": lay(text, 0.16 if dark else 0.12, page),
        "noted": lay(note, noted, page), "new": lay(added, new, page),
        "new-row": row(added, new, text, page), "old-row": row(removed, old, text, page),
    }

# Plain's own look, for the side a theme leaves out: the system's colors and Plain's, laid on the page.
PLAIN = {name: {role: rgb(value) for role, value in colors.items()} for name, colors in {
    "light": {"bg": "#FFFFFF", "card": "#FFFFFF", "text": "#000000", "accent": "#0068DA", "note": "#F6AC25", "muted": "#808080",
              "plus": "#1A7F37", "minus": "#C2353F", "line": "#E6E6E6", "noted": "#FEF2D4", "new": "#DDF0E3", "new-row": "#EEF8F1", "old-row": "#FCF2F3"},
    "dark": {"bg": "#1E1E1E", "card": "#2C2C2E", "text": "#FFFFFF", "accent": "#419CFF", "note": "#F4BF4B", "muted": "#9A9A9A",
             "plus": "#3FB950", "minus": "#EF8A8A", "line": "#343434", "noted": "#433A25", "new": "#254029", "new-row": "#212E23", "old-row": "#2F2323"},
}.items()}


def read(file):
    """One theme, or the Problem that stops the script."""
    data = file.read_bytes()
    if len(data) > 64 * 1024:
        raise Problem("The file is larger than 64 KB.")
    try:
        source = data.decode("utf-8-sig")
        top = json.loads(source)
    except (ValueError, RecursionError) as error:
        raise Problem(f"The file is not JSON: {error}.")
    if not isinstance(top, dict):
        raise Problem("The file is not one { … } of names and values.")

    def line(key, most):
        value = top.get(key)
        if not isinstance(value, str):
            return ""
        if len(value) > most:
            raise Problem(f"The {key} is longer than {most} characters.")
        # Line breaks, control characters, and those that turn the writing around. An emoji may hold its joiner.
        if any(unicodedata.category(c) in ("Cc", "Cf", "Cs", "Zl", "Zp") and c not in "\u200c\u200d" for c in value):
            raise Problem(f"The {key} is not one plain line of text.")
        return value.strip()

    name = line("name", 40)
    if not name:
        raise Problem("The theme has no name.")
    sides = {}
    for key in ("light", "dark"):
        if key not in top:
            continue
        colors = top[key]
        if not isinstance(colors, dict):
            raise Problem(f"{key} is not one {{ … }} of colors.")
        for role in ("page", "text", "accent"):
            if role not in colors:
                raise Problem(f"{key} has no {role} color.")
        for role in ("page", "panel", "text", "muted", "accent", "note", "added", "removed"):
            if role in colors and not (isinstance(colors[role], str) and re.fullmatch("#[0-9A-Fa-f]{6}", colors[role])):
                raise Problem(f"{key} has a {role} color that is not like #1A2B3C: {colors[role]}")
        sides[key] = side(colors)
    if not sides:
        raise Problem("The theme has no light and no dark colors.")
    link = top.get("link")
    return {
        "file": file, "source": source, "name": name, "author": line("author", 60), "about": line("about", 80), "font": line("font", 200),
        "link": link if isinstance(link, str) and re.match("https?://", link, re.I) else "",
        "light": sides.get("light", PLAIN["light"]), "dark": sides.get("dark", PLAIN["dark"]),
    }


# The page. Every word that comes from a file goes through escape.

escape = html.escape

def css_string(text):
    return '"' + "".join(c if c == " " or c.isascii() and c.isalnum() else f"\\{ord(c):X} " for c in text) + '"'

def window(theme, level, community):
    look = "; ".join(f"--{role}: light-dark({code(theme['light'][role])}, {code(theme['dark'][role])})" for role in PLAIN["light"])
    if theme["font"]:
        look += f"; --font: {FONTS.get(theme['font']) or css_string(theme['font']) + ', ' + SANS}"
    # Without a line from its maker, the one Plain shows, so the color of a link is seen.
    about = re.sub(r"\[([^\[\]]+)\]", r"<u>\1</u>", escape(theme["about"] or "[Last year’s road] again, by the water."))
    maker = escape(theme["author"])
    if maker and theme["link"]:
        maker = f'<a href="{escape(theme["link"])}"{" rel=" + chr(34) + "nofollow ugc" + chr(34) if community else ""}>{maker}</a>'
    add = ""
    if community:
        whole = base64.urlsafe_b64encode(theme["source"].encode()).decode().rstrip("=")
        add = (f'\n    <a class="button t-add" href="community/{urllib.parse.quote(theme["file"].name)}" download'
               f' data-link="plainmac://theme?file={whole}" aria-label="Add to Plain: {escape(theme["name"])}">Add to Plain</a>')
    return f"""<article class="theme">
  <div class="t-win" style="{escape(look)}">
    <div class="t-bar" aria-hidden="true"><i></i><i></i><i></i><b>weekend.md</b></div>
    <div class="t-in">
      <div class="t-text">
        <{level}>{escape(theme["name"])}</{level}>
        <p>{about}</p>
        <div class="t-tasks" aria-hidden="true">
          <div class="t-done"><svg><use href="#t-done"/></svg>Pay the rent</div>
          <div><svg><use href="#t-open"/></svg><span>Buy bread <span class="t-new">and figs</span></span></div>
          <div><svg><use href="#t-open"/></svg><span class="t-noted">Call Rosa</span><svg><use href="#t-note"/></svg><span class="t-card">Before noon</span></div>
        </div>
      </div>
      <div class="t-side" aria-hidden="true">
        <b>Review Edits</b>
        <div class="t-change"><p><i>−</i>Buy bread</p><p><i>+</i>Buy bread and figs</p></div>
        <div class="t-ask"><span>Put Back</span><b>Keep</b></div>
      </div>
    </div>
  </div>
  <div class="t-by">
    <p{' role="status"' if community else ""}>{maker}</p>{add}
  </div>
</article>"""

def dots(top, step):
    """The eight colors of "Make yours": the one that is joined to the page is full."""
    return "".join(f'<circle{" class=" + chr(34) + "full" + chr(34) if (x, n) == (50, 2) else ""} cx="{x}" cy="{top + n * step:g}" r="11.5"/>'
                   for n in range(4) for x in (14, 50))

def page(own, community):
    people = f"""<section class="themes" aria-label="Themes people made">
{chr(10).join(window(theme, "h2", True) for theme in community)}
</section>

""" if community else ""
    return f"""<!doctype html>
<!-- Written by scripts/themes-page.py from the .plaintheme files. Change those, or the script. -->
<html lang="en">
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
<title>Themes for Plain</title>
<meta name="description" content="Colors and fonts for Plain, the Markdown editor for Mac, in light and dark. Make yours and share it.">
<link rel="icon" href="../site/favicon.png" sizes="32x32" type="image/png">
<link rel="icon" href="../site/favicon.svg" sizes="any" type="image/svg+xml">
<link rel="apple-touch-icon" href="../site/touch-icon.png">
<link rel="canonical" href="https://plainmac.com/themes/">
<meta name="theme-color" content="#ffffff" media="(prefers-color-scheme: light)">
<meta name="theme-color" content="#000000" media="(prefers-color-scheme: dark)">
<meta property="og:type" content="website">
<meta property="og:url" content="https://plainmac.com/themes/">
<meta property="og:title" content="Themes for Plain">
<meta property="og:description" content="Colors and fonts for Plain, the Markdown editor for Mac.">
<link rel="stylesheet" href="../site/site.css">
<link rel="stylesheet" href="themes.css">
<script>
// Known before the first paint, as on the home page. An iPad says it is a Mac.
{{
  const mac = /Mac/.test(navigator.platform);
  document.documentElement.dataset.on = /iPhone|iPad|iPod|Android/.test(navigator.userAgent) || mac && navigator.maxTouchPoints > 1 ? 'touch' : mac ? 'mac' : 'other';
}}
</script>
<script type="module" src="themes.js"></script>

<svg width="0" height="0" style="position: absolute" aria-hidden="true">
  <symbol id="t-open" viewBox="0 0 20 20"><rect x="1" y="1" width="18" height="18" rx="5" fill="none" stroke="var(--muted)" stroke-width="1.5"/></symbol>
  <symbol id="t-done" viewBox="0 0 20 20"><rect width="20" height="20" rx="5.5" fill="var(--accent)"/><path d="M5.2 10.4l3.4 3.4 6.4-7.4" fill="none" stroke="var(--bg)" stroke-width="2.3" stroke-linecap="round" stroke-linejoin="round"/></symbol>
  <symbol id="t-note" viewBox="0 0 16 16"><path d="M3.2 1.5h9.6A2.2 2.2 0 0 1 15 3.7v5.6a2.2 2.2 0 0 1-2.2 2.2H8.2L5 14.6v-3.1H3.2A2.2 2.2 0 0 1 1 9.3V3.7a2.2 2.2 0 0 1 2.2-2.2z" fill="var(--note)"/></symbol>
</svg>

<div class="grid">
<i class="v"></i><i class="v right"></i>

<header>
  <a class="name" href="/"><svg width="28" height="28" viewBox="0 0 28 28" aria-hidden="true"><defs><linearGradient id="tile" x2="0" y2="1"><stop stop-color="#fff"/><stop offset="1" stop-color="#ededed"/></linearGradient></defs><rect x=".5" y=".5" width="27" height="27" rx="6.5" fill="url(#tile)" stroke="#dedede"/><path transform="translate(1 1) scale(.065)" d="M267 62 297 311 263 316 237 100 219 102 245 319 211 323 198 218 180 220C140 223 102 192 98 150 95 110 124 79 163 74Z" fill="#141414"/></svg>Plain</a>
  <nav>
    <a href="./" aria-current="page">Themes</a>
    <a class="wide" href="https://github.com/clementrog/plain/blob/main/docs/manual.md">Manual</a>
    <a href="https://github.com/clementrog/plain">GitHub</a>
  </nav>
</header>

<div class="rule"><i></i><i class="right"></i></div>

<main>
<div class="t-top">
  <h1>Themes for Plain</h1>
  <div class="t-switch" role="radiogroup" aria-label="Appearance">
    <label><input type="radio" name="side" value="light" autocomplete="off">Light</label>
    <label><input type="radio" name="side" value="dark" autocomplete="off">Dark</label>
  </div>
</div>

<div class="rule"><i></i><i class="right"></i></div>

{people}<h2 class="t-own">Already in Plain</h2>
<section class="themes" aria-label="Already in Plain">
{chr(10).join(window(theme, "h3", False) for theme in own)}
</section>

<section class="t-make">
  <div>
    <h2>Make yours</h2>
    <p>Pick eight colors and a font in Plain on a Mac, then share your theme here.</p>
    <a href="https://github.com/clementrog/plain/blob/main/docs/themes.md">How themes work</a>
  </div>
  <svg class="t-large" width="420" height="220" aria-hidden="true">
    <rect class="edge" x="200.5" y="0.5" width="219" height="219" rx="14"/>
    <path class="text" d="M228 38h86v14h-86zM228 76h160v6h-160zM228 94h124v6h-124zM228 146h146v6h-146zM228 164h108v6h-108z"/>
    <path class="join" d="M66 123.5H224"/>{dots(51.5, 36)}
    <path class="full" d="M228 119h78v10h-78z"/><path class="end" d="M58.5 120.5h7v7h-7zM224.5 120.5h7v7h-7z"/>
  </svg>
  <svg class="t-small" height="184" aria-hidden="true">
    <svg x="66"><svg x="100%" overflow="visible"><path class="join" d="M-230 103.5H-900"/></svg></svg>{dots(31.5, 36)}<path class="end" d="M58.5 100.5h7v7h-7z"/>
    <svg x="100%" overflow="visible">
      <rect class="edge" x="-183.5" y="0.5" width="183" height="183" rx="14"/>
      <path class="text" d="M-160 32h72v12h-72zM-160 64h134v5h-134zM-160 79h104v5h-104zM-160 122h122v5h-122zM-160 137h90v5h-90z"/>
      <path class="full" d="M-160 99h66v9h-66z"/><path class="end" d="M-163.5 100.5h7v7h-7z"/>
    </svg>
  </svg>
</section>
</main>

<div class="rule"><i></i><i class="right"></i></div>

<footer>
  <a href="https://github.com/clementrog/plain/blob/main/docs/manual.md">Manual</a>
  <a href="/releases/">Release<span class="narrow">s</span><span class="wide">&nbsp;notes</span></a>
  <a href="https://github.com/clementrog/plain/issues/new">Report a problem</a>
  <a class="logo" href="https://github.com/clementrog/plain" aria-label="Plain on GitHub"><svg width="20" height="20" viewBox="0 0 16 16" aria-hidden="true"><path d="M8 0C3.58 0 0 3.58 0 8c0 3.54 2.29 6.53 5.47 7.59.4.07.55-.17.55-.38 0-.19-.01-.82-.01-1.49-2.01.37-2.53-.49-2.69-.94-.09-.23-.48-.94-.82-1.13-.28-.15-.68-.52-.01-.53.63-.01 1.08.58 1.23.82.72 1.21 1.87.87 2.33.66.07-.52.28-.87.51-1.07-1.78-.2-3.64-.89-3.64-3.95 0-.87.31-1.59.82-2.15-.08-.2-.36-1.02.08-2.12 0 0 .67-.21 2.2.82.64-.18 1.32-.27 2-.27s1.36.09 2 .27c1.53-1.04 2.2-.82 2.2-.82.44 1.1.16 1.92.08 2.12.51.56.82 1.27.82 2.15 0 3.07-1.87 3.75-3.65 3.95.29.25.54.73.54 1.48 0 1.07-.01 1.93-.01 2.2 0 .21.15.46.55.38A8.01 8.01 0 0 0 16 8c0-4.42-3.58-8-8-8z"/></svg></a>
  <a class="logo" href="https://x.com/clementrog" aria-label="@clementrog on X"><svg width="19" height="19" viewBox="0 0 24 24" aria-hidden="true"><path d="M18.244 2.25h3.308l-7.227 8.26 8.502 11.24H16.17l-5.214-6.817L4.990 21.75H1.680l7.730-8.835L1.254 2.25H8.080l4.713 6.231zm-1.161 17.52h1.833L7.084 4.126H5.117z"/></svg></a>
</footer>

</div>

<!-- Cloudflare Web Analytics, on plainmac.com only -->
<script>
if (/(^|\\.)plainmac\\.com$/.test(location.hostname)) {{
  const s = document.createElement('script');
  s.type = 'module'; s.src = 'https://static.cloudflareinsights.com/beacon.min.js';
  s.setAttribute('data-cf-beacon', '{{"token": "381fc0818ffc48ccb177eba26c96ea0e"}}');
  document.body.append(s);
}}
</script>
<!-- End Cloudflare Web Analytics -->
"""


def main():
    themes = Path(sys.argv[1] if len(sys.argv) > 1 else Path(__file__).resolve().parent.parent) / "themes"
    def all_in(folder):
        found = []
        for file in folder.glob("*.plaintheme"):
            try:
                found.append(read(file))
            except Problem as problem:
                sys.exit(f"{file}: {problem}")
        return sorted(found, key=lambda t: (FIRST.index(t["file"].stem) if t["file"].stem in FIRST else len(FIRST), t["name"].lower(), t["file"].name))
    (themes / "index.html").write_text(page(all_in(themes), all_in(themes / "community")), encoding="utf-8")


main()
