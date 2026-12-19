# YouTube lecture recordings

`catalog.json` lists public lecture videos used as recordings: calculus, linear algebra, physics, biology, algorithms, programming, chemistry, economics, differential equations, and probability.

```
python3 app/testdata/lectures/fetch.py
```

The script downloads each video's audio, or reuses a copy already on this Mac, and writes a two-minute clip under `media/clips/`. Full downloads stay in `media/full/`. Both folders are local test media, not source files.

`ATTRIBUTION.md` names the sources. The clips are excerpts for testing transcription and sorting.
