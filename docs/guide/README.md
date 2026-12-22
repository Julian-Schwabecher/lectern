# Lectern docs

GitHub Pages serves this folder as `/guide/`. Every page uses the shared shell in
`docs.css` and `docs.js`.

## Where the text of a page is

Each page has one Markdown source:

| Page | Source |
|---|---|
| `install.html` | `sections/install.md` |
| `first-recording.html` | `sections/first-recording.md` |
| `recording.html` | `sections/recording.md` |
| `classes.html` | `sections/classes.md` |
| `schedule.html` | `sections/schedule.md` |
| `import.html` | `sections/import.md` |
| `transcripts.html` | `sections/transcripts.md` |
| `pipeline.html` | `sections/pipeline.md` |
| `privacy.html` | `sections/privacy.md` |
| `accuracy.html` | `sections/accuracy.md` |
| `models.html` | `sections/models.md` |
| `settings.html` | `sections/settings.md` |
| `json.html` | `sections/json.md` |
| `format.html` | `sections/format.md` |
| `troubleshooting.html` | `sections/troubleshooting.md` |
| `uninstall.html` | `sections/uninstall.md` |
| `platforms.html` | `sections/platforms.md` |

To change a page:

1. Edit its file in `sections/`. Keep the `# Title` line and the one-sentence purpose under it.
2. Link to other pages as `install.html`, `settings.html#advanced-settings`, and so on.
3. Make the same change in `docs/GUIDE.md`, or in `docs/FORMAT.md` for `format.md`, if it says
   the same thing. Those two are kept by hand: nothing copies text between them and these pages.
4. Rebuild, and commit the generated files together with the Markdown.

Do not edit the generated `.html` files. The next build overwrites them.

The text of the overview (`index.html`), the list of pages, and the line about each page are in
`tools/build_docs.py`.

## Rebuild

From the repository root, with Python 3.12 or later:

```sh
python3 tools/build_docs.py
```

That writes the HTML pages, `search.js`, and `search.json`.

## Read locally

Open `docs/guide/index.html`, or serve the site:

```sh
python3 -m http.server --directory docs 8000
```

Then open http://127.0.0.1:8000/guide/.
