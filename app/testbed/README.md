# Lectern test bed

The bed launches the worktree app in a temp sandbox and records every case.

```
app/build.sh --build-only
app/testbed.sh --list
app/testbed.sh
app/testbed.sh parser
app/testbed.sh --failed
```

Default suites: `selftest`, `parser`, `lectures`, `pipeline`, `ui`, `flow`.

Optional suites: `transcribe`, `hardware`.

Each case gets its own Meetings folder, work dir, caches, agents, and a stub watchdog. Parser cases share `app/testbed/ocr-cache/` so a later import of the same timetable photo can reuse the recognized boxes. The UI suite shares one of those sandboxes and runs every UI case in a single Lectern process, so the window starts once. Each UI case still writes its own pass/fail result and step timings. `LECTERN_TEST_LID=open` keeps a closed laptop lid from stopping fixture recordings. The installed Lectern and the real Meetings folder are left alone.

Results land in `app/testbed/results/`.
