#!/usr/bin/env python3
"""Word error rate of one or more systems on a benchmark set, against its human references.

  score.py <set_dir> <hyp.jsonl> [<hyp.jsonl> ...]

<set_dir>/refs.jsonl holds {"id", "ref", "seconds"}; each hyp file holds {"id", "hyp"}. Text is
normalized with Whisper's English normalizer, as on the Open ASR Leaderboard; "[inaudible]"
in a reference (your corrected clips) is dropped before scoring. Every system after the
first is compared with the first: the difference in WER points with a 95% paired bootstrap
(4000 resamples of the items), and on how many items it made fewer / more errors.
Needs jiwer and whisper-normalizer (put both in the bench venv).
"""

import json
import pathlib
import random
import re
import sys

import jiwer
from whisper_normalizer.english import EnglishTextNormalizer

norm = EnglishTextNormalizer()


def load(p):
    return {j["id"]: j for j in map(json.loads, open(p))}


def errors(ref: str, hyp: str) -> tuple[int, int]:
    """(errors, reference words) for one item. Markers are not words: [inaudible] in your
    references, [unclear] where the pipeline kept the draft's text."""
    r = norm(re.sub(r"\[inaudible\]", " ", ref, flags=re.I))
    y = norm(re.sub(r"\[unclear\]", " ", hyp, flags=re.I))
    n = len(r.split())
    if not n:
        return 0, 0
    if not y.strip():
        return n, n
    o = jiwer.process_words(r, y)
    return o.substitutions + o.deletions + o.insertions, n


def main():
    set_dir, hyp_files = pathlib.Path(sys.argv[1]), sys.argv[2:]
    refs = load(set_dir / "refs.jsonl")
    systems = {pathlib.Path(h).name.removesuffix(".jsonl"): load(h) for h in hyp_files}
    ids = [i for i in refs if all(i in h for h in systems.values())]
    per = {k: {i: errors(refs[i]["ref"], h[i]["hyp"]) for i in ids} for k, h in systems.items()}
    ids = [i for i in ids if per[next(iter(per))][i][1]]

    def wer(k, sample):
        return sum(per[k][i][0] for i in sample) / max(sum(per[k][i][1] for i in sample), 1)

    minutes = sum(refs[i].get("seconds", 0) for i in ids) / 60
    print(f"== {set_dir.name}: {len(ids)} items, {minutes:.0f} min, "
          f"{sum(per[next(iter(per))][i][1] for i in ids)} reference words")
    base = next(iter(systems))
    rng = random.Random(0)
    samples = [[rng.choice(ids) for _ in ids] for _ in range(4000)]
    for k in systems:
        line = f"   {k:28} WER {wer(k, ids):6.2%}"
        if k != base:
            diffs = sorted(wer(k, s) - wer(base, s) for s in samples)
            lo, hi = diffs[100], diffs[3899]
            better = sum(per[k][i][0] < per[base][i][0] for i in ids)
            worse = sum(per[k][i][0] > per[base][i][0] for i in ids)
            line += (f"   vs {base}: {wer(k, ids) - wer(base, ids):+.2%} [{lo:+.2%}, {hi:+.2%}], "
                     f"fewer errors on {better}, more on {worse}")
        print(line)


if __name__ == "__main__":
    main()
