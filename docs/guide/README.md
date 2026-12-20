# Lectern docs frame

GitHub Pages serves this folder as `/guide/`. Every page uses the shared shell in
`docs.css` and `docs.js`.

## Where section content goes

Each listed page has one Markdown source:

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

A later writer should edit only that section file:

1. Keep the `# Title` line.
2. Keep or rewrite the one-sentence purpose under the title.
3. Remove the waiting note when the section is written.
4. Fill the headings. Add or rename headings if the article needs them.
5. Link to other docs pages as `install.html`, `privacy.html`, and so on.
6. Rebuild.

Do not paste a finished article into the generated `.html` files. The next build
would overwrite them.

`docs/GUIDE.md` and `docs/FORMAT.md` remain source material. They are not copied
into these pages automatically.

The overview (`index.html`) is part of the frame. Its copy lives in
`tools/build_docs.py`.

## Rebuild

From the repository root:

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
