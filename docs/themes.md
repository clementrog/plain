# Themes

A theme is the colors of Plain, light and dark, and a font if you like. Plain comes with seven. You can make your own, add one that someone sent you, and send yours in.

## Make one

1. Open Settings (<kbd>⌘,</kbd>), then General > Theme, and click New Theme….
2. Give it a name. It starts with the colors and the font of the theme you have on.
3. Change the colors. Type or paste a code such as `#0B6E8A`, or click the color to choose one. Light and Dark each have their own. The note at the right shows the side you are on, as Plain will draw it.
4. Click Save. The theme is on, and it is in the list with the others.

Words always stay readable: a text color that is too close to the page is drawn darker or lighter than you chose. Your file keeps the color you chose.

With None as its font, a theme leaves everyone their own. If you choose one, Plain changes to it with the theme. Anyone can still choose another in Settings, and a Mac without that font keeps the font it had.

To change your theme, turn it on and click "…" next to it in Settings. Edit… opens the same window. Delete puts its file in the Trash.

## Add one

Double-click a `.plaintheme` file, or click Add from File… under Settings > General > Theme. Plain shows the theme, light and dark, and asks before it adds it. "Add to Plain" on [plainmac.com/themes](https://plainmac.com/themes) does the same, with no file to download.

On an iPhone, open the file from AirDrop, Files or another app, or tap the same button on the website. Themes are made on a Mac.

If you already have a theme of that name, Plain asks before it replaces yours. A theme named like one of Plain's own seven gets a 2 after its name.

A theme holds only colors, a font's name and a few words. Nothing in it is run, and Plain never goes online for it.

## Share one

Turn your theme on, click "…" next to it in Settings, then Share…. It sends the file by AirDrop, Mail, Messages or any app in the Mac's share menu. Show in Finder shows the file itself.

## Send one in

Submit to plainmac.com…, in the same menu, opens a form on GitHub in your browser, with your theme filled in. You need a GitHub account. Add one line about it, and send. Each theme is looked at before it is on [plainmac.com/themes](https://plainmac.com/themes).

## The file

A theme is a text file in JSON that ends in `.plaintheme`. Yours are in `~/Library/Application Support/Plain/Themes`.

```json
{
  "name": "Seaside",
  "author": "Ada",
  "link": "https://example.com",
  "about": "[Salt air] and a long table.",
  "font": "System Serif",
  "light": {
    "page": "#F4F7F8",
    "panel": "#E6EDF0",
    "text": "#16323E",
    "muted": "#526A75",
    "accent": "#0B6E8A",
    "note": "#F2B84B",
    "added": "#2E9E6B",
    "removed": "#C8413B"
  },
  "dark": {
    "page": "#0F2129",
    "text": "#DCE9EE",
    "accent": "#6CC5DD"
  }
}
```

| Key | What it is |
|---|---|
| `name` | Its name, up to 40 characters. Needed |
| `author` | Who made it, up to 60 characters |
| `link` | The maker's page, `http` or `https` |
| `about` | One line for plainmac.com, up to 80 characters. Words in `[brackets]` have the color of a link there |
| `font` | `System Sans`, `System Mono`, `System Serif`, `System Rounded`, or a font by its name |
| `light`, `dark` | The colors. One side is enough: the other is then Plain's own |

Each side has these colors, each written as `#` and six digits or letters, A to F:

| Key | In the window | What it colors |
|---|---|---|
| `page` | Page | The page. Needed |
| `panel` | Cards | Notes, lists and panels over the page |
| `text` | Text | The text. Needed |
| `muted` | Quiet text | Finished tasks and other quiet words |
| `accent` | Links | Links, checked boxes and buttons. Needed |
| `note` | Your notes | Your notes and the words they are on |
| `added` | Added | New words in a change |
| `removed` | Removed | Words a change took out |

Plain makes the rest from these. Colors you leave out are filled in, and keys Plain does not know stay in the file. A file can be up to 64 KB. When something in it is wrong, Plain says what, such as "Its dark side has no text color."
