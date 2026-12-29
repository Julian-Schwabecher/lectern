#!/usr/bin/env python3
"""Word error rate of one or more systems on a benchmark set, against its human references.

  score.py <set_dir> <hyp.jsonl> [<hyp.jsonl> ...]

<set_dir>/refs.jsonl holds {"id", "ref", "seconds"} and, if you like, "group"; each hyp file holds
{"id", "hyp"}. Text is normalized with Whisper's English normalizer, as on the Open ASR Leaderboard; "[inaudible]"
in a reference (your corrected clips) is dropped before scoring. Every system after the
first is compared with the first: the difference in WER points with a 95% paired bootstrap
(4000 resamples), and on how many items it made fewer / more errors. The bootstrap draws whole
groups, such as a lecture or a lecturer: clips of one lecture are alike, and drawing them one by
one makes the interval too narrow. An item without a group is a group of its own.
Errors are split into wrong, missing and extra words. Only the items every system has are scored;
the others are named, because an item left out can hide a failure.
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


def errors(ref: str, hyp: str) -> tuple[int, int, int, int]:
    """(wrong, missing, extra, reference words) for one item. Markers are not words: [inaudible] in your
    references, [unclear] where the pipeline kept the draft's text."""
    r = norm(re.sub(r"\[inaudible\]", " ", ref, flags=re.I))
    y = norm(re.sub(r"\[unclear\]", " ", hyp, flags=re.I))
    n = len(r.split())
    if not n:
        return 0, 0, 0, 0
    if not y.strip():
        return 0, n, 0, n
    o = jiwer.process_words(r, y)
    return o.substitutions, o.deletions, o.insertions, n


def main():
    set_dir, hyp_files = pathlib.Path(sys.argv[1]), sys.argv[2:]
    refs = load(set_dir / "refs.jsonl")
    systems = {pathlib.Path(h).name.removesuffix(".jsonl"): load(h) for h in hyp_files}
    ids = [i for i in refs if all(i in h for h in systems.values())]
    for k, h in systems.items():
        if missing := [i for i in refs if i not in h]:
            print(f"!! {k} has no answer for {len(missing)} of {len(refs)} items, not scored for any system: "
                  + ", ".join(map(str, missing[:5])) + (", …" if len(missing) > 5 else ""))
    if not ids:
        sys.exit("No item has an answer from every system.")
    per = {k: {i: errors(refs[i]["ref"], h[i]["hyp"]) for i in ids} for k, h in systems.items()}
    ids = [i for i in ids if per[next(iter(per))][i][3]]
    if not ids:
        sys.exit("No reference has any words.")

    def wer(k, sample):
        return sum(sum(per[k][i][:3]) for i in sample) / max(sum(per[k][i][3] for i in sample), 1)

    def share(k, part):
        return sum(per[k][i][part] for i in ids) / sum(per[k][i][3] for i in ids)

    minutes = sum(refs[i].get("seconds", 0) for i in ids) / 60
    print(f"== {set_dir.name}: {len(ids)} items, {minutes:.0f} min, "
          f"{sum(per[next(iter(per))][i][3] for i in ids)} reference words")
    base = next(iter(systems))
    rng = random.Random(0)
    groups = {}
    for i in ids:
        groups.setdefault(("group", refs[i]["group"]) if refs[i].get("group") is not None else ("item", i), []).append(i)
    groups = list(groups.values())
    if len(groups) < len(ids):
        print(f"   intervals over {len(groups)} groups" + (": too few to rely on" if len(groups) < 6 else ""))
    # Sums per group once, so that a resample adds up groups and not items.
    sums = {k: [(sum(sum(p[i][:3]) for i in g), sum(p[i][3] for i in g)) for g in groups] for k, p in per.items()}
    draws = [rng.choices(range(len(groups)), k=len(groups)) for _ in range(4000)]

    def drawn(k, draw):
        return sum(sums[k][g][0] for g in draw) / max(sum(sums[k][g][1] for g in draw), 1)

    for k in systems:
        line = f"   {k:28} WER {wer(k, ids):6.2%} (wrong {share(k, 0):.2%}, missing {share(k, 1):.2%}, extra {share(k, 2):.2%})"
        if k != base:
            diffs = sorted(drawn(k, d) - drawn(base, d) for d in draws)
            lo, hi = diffs[100], diffs[3899]
            better = sum(sum(per[k][i][:3]) < sum(per[base][i][:3]) for i in ids)
            worse = sum(sum(per[k][i][:3]) > sum(per[base][i][:3]) for i in ids)
            line += (f"   vs {base}: {wer(k, ids) - wer(base, ids):+.2%} [{lo:+.2%}, {hi:+.2%}], "
                     f"fewer errors on {better}, more on {worse}")
        print(line)


if __name__ == "__main__":
    main()
