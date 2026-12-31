# Lectern docs

GitHub Pages serves this folder as `/guide/`, from the branch `website`, which gets each release
(`app/release.sh`). What is written on `main` shows with the next one. Every page uses the shared shell in
`docs.css` and `docs.js`. `tools/build_docs.py` writes the pages; do not edit the
`.html` files by hand, because the next build overwrites them.

## Where the text of a page is

Each page has one Markdown source:

| Page | Source |
|---|---|
| `install.html` | `sections/install.md` |
| `intel.html` | `sections/intel.md` |
| `first-recording.html` | `sections/first-recording.md` |
| `recording.html` | `sections/recording.md` |
| `classes.html` | `sections/classes.md` |
| `schedule.html` | `sections/schedule.md` |
| `import.html` | `sections/import.md` |
| `transcripts.html` | `sections/transcripts.md` |
| `study-tools.html` | `sections/study-tools.md` |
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

To change a page, edit only its section file:

1. Keep the `# Title` line. It must match the title in `PAGES` in `tools/build_docs.py`.
2. Keep or rewrite the one-sentence purpose under the title. It becomes the lede.
3. Use `##` and `###` headings. Each one gets an id from its text and a place in "On this page"
   and in the search index. Other pages, the README, and old bookmarks link to those ids, so
   do not rename a heading that something links to. To reword a heading and keep its id, write the
   old id after it: `## New wording {#old-id}`.
4. The guide is written for Macs with Apple Silicon. What is different on an Intel Mac goes in
   `sections/intel.md`; another page only links there, where a sentence would be false without it.
5. Link to other docs pages as `install.html`, `settings.html#advanced-settings`, and so on, and to
   the release notes as `../releases/index.html`.
6. Make the same change in `docs/GUIDE.md`, or in `docs/FORMAT.md` for `format.md`, if it says
   the same thing. Those two are kept by hand: nothing copies text between them and these pages.
7. Rebuild, and commit the generated files together with the Markdown. A test compares them.

Do not edit the generated `.html` files. The next build overwrites them.

What the generator does with Markdown:

- A table sits in a box that scrolls sideways (`.table-wrap`), so a wide table never makes a phone
  page scroll. A table with three or more columns and a cell of more than 60 characters, or with one
  very long word, does not scroll on a phone: each row becomes a block there, with the name of the
  column in front of a cell. Give every column a header: the first cell of a header row should not be
  empty.
- A code fence becomes a focusable `<pre>`. A fence tagged `json` or `markdown` is left out of the
  search index, because sample output would match every query.
- A line that starts with `<` begins a raw HTML block. `src="images/..."` and `href="images/..."`
  in it are pointed at `../images/`. The pipeline diagram on `pipeline.md` is written this way, as
  a `<figure class="diagram">` that scrolls sideways on a phone and links to the full-size SVG.
- `<!-- ... -->` comments are not written to the page.

The "The transcript JSON" section of `docs/GUIDE.md` is checked against the schema by
`app/testdata/check_transcript.py`.

The text of the overview (`index.html`), the list of pages, and the line about each page are in
`tools/build_docs.py`.

## Rebuild

From the repository root. The Python 3.9 that ships with macOS is enough:

```sh
python3 tools/build_docs.py
python3 tools/check_docs.py
```

The build writes:

- the HTML pages in this folder;
- `search.js`, the search index, with one entry per section: page, heading, anchor, and the text a
  reader sees (link targets and URLs left out);
- `../404.html`, a self-contained page for any missing address under `/lectern/`;
- `../sitemap.xml`: the website, this guide, every guide page, and the release notes.

`tools/check_docs.py` checks every link, anchor and image on the website, these pages, the release
notes and the 404 page, the links into the guide from the README and `GUIDE.md`, the sitemap, and
the search ranking (the queries and the page that must come first are listed in the script). It runs `docs.js` in Node for
the search part. Add a query there when a page should be easy to find.

## Search

`docs.js` loads `search.js` the first time the search box is focused, so a page that is only read
does not download the index. A section matches when every word typed starts a word in it
("lid" finds "lid" and not "slide"). A typed word loses an ending in "ed" or "ing" first, so
"blocked" also finds "blocks". The index drops apostrophes, so "won't" is searched as "wont". Ranking: a match in the page title scores 10, in a heading 5
(2 for the parent heading), and in the text 1 to 2.5 by how often it appears. A tutorial page's text
scores 0.85 times that, and the overview's 0.5 times, so the how-to page comes first when they
all mention a word. A small synonym
map in `docs.js` stands in for a word only when no page uses it. The first screen shows 8
sections, at most two from one page, with "Show all" and an honest count.

## Header, drawer, and focus

The header has Website, Docs, Release notes, GitHub, and the download. On a phone it keeps the Menu
button, the brand, and search, and the same links are at the bottom of the Menu drawer. The sidebar
is a `nav` named "Docs" and scrolls itself so the current page is in view. Search is a combobox over
a listbox; Escape returns focus to the search box, or to the Menu button when the drawer is open.
The results panel is not a tab stop (`tabindex="-1"`), so Tab from the search box moves on to the
Download link and closes the results.

## Read locally

Open `docs/guide/index.html`, or serve the site:

```sh
python3 -m http.server --directory docs 8000
```

Then open http://127.0.0.1:8000/guide/.

After a change to `docs.css` or the shell, look at a few pages at 360, 390, 768 and 1280 px wide, in
light and dark. `document.documentElement.scrollWidth` should equal `innerWidth` on every page at 360 and 390.
