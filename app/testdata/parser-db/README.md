# Schedule parser testing database

This folder holds sample schedules and the classes Lectern should keep from each one.

`catalog.json` lists every case: the source file, the date to parse from, the vocab set, and the expected class keys. `sources/` holds the schedules. `vocab/` holds the class lists those cases need.

Run it after building the app:

```
python3 app/testdata/parser-db/run.py
```

The runner writes each parser result under `results/` and prints pass, fail, or record. A case marked record has no expected list yet; its parser output is still saved.

Rules used for the expected lists: keep lectures, keep tutorials only when that class asks for them, and leave out labs, practicals, workshops, seminars, exams, and office hours.
