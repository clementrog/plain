---
title: Every element
tags: [sample, plain]
---

# Heading one

## Heading two with `code` and a [link](https://example.com)

Underlined heading
==================

Second underlined
-----------------

A paragraph with **bold**, *italic*, ***both***, ~~struck~~ and `inline code`. A [link to a site](https://example.com/a/long/path?query=1) and a bare URL https://example.com/bare, then an image ![the alt text](picture.png). Accents: Déjà vu, ça marche, café (two characters). Emoji: 👍.

- A list item with **bold**
* Another marker
+ A third marker
  - A nested item that is long enough to wrap onto a second visual line, so the indent of wrapped lines can be judged by eye
1. A numbered item
2. Another numbered item
- [ ] An open task
- [x] A done task

> A quote with **bold** and `code`.
> Its second line is long enough to wrap onto the next visual line, so the indent of wrapped quote lines can be seen as well.

```swift
let x = **not bold** // [not a link](nope)

func plain() {}
```

| Element | Shown as | Note |
|---|---|---|
| **Bold** cell | `code` cell | plain |
| Déjà vu | [link](https://example.com) | 👍 |

---

<div align="center">Raw <b>HTML</b> as typed</div>

A footnote reference[^1] and math $x^2 + y_1$ stay as typed.

[^1]: The footnote text.
