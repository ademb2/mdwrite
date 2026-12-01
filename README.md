# mdwrite

A dead-simple Markdown writing app built with Qt Quick and C++ that automatically follows system dark/light mode. It started as a fork of [Omawrite](https://github.com/omacom-io/omawrite) and adds a rendered view mode.

![The same document in edit mode on the left and view mode on the right](docs/edit-and-view.png)

`mdwrite` keeps Omawrite's plain-text editor and adds a read-only view that
renders the document the way a reader expects: headings grow, bold and italic
look bold and italic, tables become real tables with borders and a shaded
header row, quotes are indented, and images appear. Spacing follows the
element: headings get generous air above and a smaller gap below, paragraphs a
blank-ish line, table frames space around them, and list items sit together.
Switch between the two with the eye/pencil button in the footer or `Ctrl+E`.
Existing non-empty files open in the rendered view so you can read them straight
away; new windows and empty or whitespace-only files open in edit mode so you
can start typing. Reloading a file keeps the mode you are in (a file that has
become empty returns to edit) and, in view mode, keeps your place in the
document. Text in the view is selectable: drag with the mouse, double-click for
a word, triple-click for the paragraph, `Ctrl+A` for the whole document, and
`Ctrl+C` to copy. Links show their destination in a tooltip and open with a
click, and `Up`, `Down`, `PageUp`, `PageDown`, `Home`, and `End` scroll the
rendered page.


## Install

This fork is not packaged; build it locally and put `build/mdwrite` on your `PATH`, as shown below. Omawrite itself is installable from the Omarchy Package Repository as the `omawrite` package.

## Command line

`mdwrite` opens an empty document and `mdwrite FILE` opens a Markdown file.
`mdwrite --help` answers in the terminal without opening a window.

## Shortcuts

- `Ctrl+S` saves. Unsaved documents use the XDG desktop portal file picker.
- `Ctrl+Shift+S` saves as.
- `Ctrl+O` opens a Markdown file through the portal picker.
- `Ctrl+E` switches between edit and view.
- In view mode, drag to select text, double-click for a word, triple-click for the paragraph, `Ctrl+A` selects all, and `Ctrl+C` copies the rendered text. `Escape` clears the selection.
- `Ctrl+P` opens the system print dialog.
- `Ctrl+N` opens a new mdwrite window.
- `Ctrl+Z`, `Ctrl+Shift+Z`, and `Ctrl+Y` handle undo and redo.
- `Super+F` toggles fullscreen. Qt maps this key as `Meta+F`.
- `Ctrl+F` searches the document. Use `Enter` or `Ctrl+G` for the next match and `Shift+Enter` for the previous match.
- `Ctrl+H` opens find and replace.
- `Ctrl+B`, `Ctrl+I`, and `Ctrl+Shift+X` toggle bold, italic, and strikethrough Markdown. `Ctrl+K` inserts a link.
- `Ctrl+=` and `Ctrl+-` change the text size, `Ctrl+0` returns to the default.
  `Ctrl+scroll` does the same.
- `Ctrl+Shift+C` copies the rendered document as HTML, with plain text as a fallback.
- `Ctrl+?`, `Ctrl+/`, or `F1` shows the keyboard shortcut reference.
- In the unsaved-changes dialog, `C`, `D`, and `S` choose Cancel, Discard, and Save, with or without `Alt`. `Escape` cancels.

Once a document has been saved to a file, edits are auto-saved to that file a
moment after you stop typing, so `Ctrl+S` is rarely needed. Untitled drafts are
never auto-saved — they wait for an explicit save so mdwrite never picks a file
name for you. Unsaved drafts are recovered after an abnormal exit. mdwrite also
watches open files and warns before an external change can replace local work;
auto-save pauses until you reload, keep your version, or save. A recovered draft
is never auto-saved over its file — save it to keep it.

The font button in the footer picks the writing font from any installed text font,
and mdwrite remembers the choice. IBM Plex Mono is the default.

Text follows the desktop text size — `omarchy display text size`, or GNOME's
`text-scaling-factor` — and re-flows without a restart. The default of 12px leaves
mdwrite at the size it is designed around; larger and smaller sizes scale from there.
`Ctrl+=`, `Ctrl+-`, and `Ctrl+scroll` set your own size on top of that, from 50% to
300% in browser-sized steps. It is remembered for the next window you open.

mdwrite speaks the language picked under Omarchy's Setup > Language and switches with it, without a restart. Right-to-left languages mirror the window. The translations live in `src/i18n/`, one JSON file per language keyed by the English text, and `src/i18n/en.json` lists every string to translate.

## Requirements

- Qt 6: `qt6-base` and `qt6-declarative` (which includes Qt Quick Controls)
- `xdg-desktop-portal` and a portal backend

The IBM Plex Mono font is bundled under the SIL Open Font License 1.1; see
`fonts/OFL.txt`. The font is copyright IBM Corp.

## Build

For a local build, install the Qt requirements above, a C++17 compiler such as `gcc`, `cmake`, and `make`. `bin/build` configures and builds into `build/`, and `bin/test` builds and runs the Qt test suite through `ctest`.

```sh
./bin/test
./build/mdwrite
```

`bin/test` runs the Qt test suite with the offscreen platform, so it does not
require an active graphical session. To open a file with the local build:

```sh
./build/mdwrite path/to/document.md
```
