"""Transcripts as other apps write them. Each sample has the layout of a real export, with invented names and words."""
from __future__ import annotations

import json
import os
import re
import stat
import unicodedata
import zipfile
from pathlib import Path

from bed import PIPELINE, RUN, Box, case, expect, load_json, same, tone
from suites.fastpass import models_here

SETTINGS = {"NOTES": "0", "CLASSIFIER": "rules", "SETTLE_SECONDS": "0", "TZ": "America/Toronto"}
READ = """
import import_transfer as it
said = {}
for path in sorted(Path(sys.argv[1]).rglob("*")):
    if path.is_file():
        words = it.read_words(path)
        rows = [f"{'-' if s.start is None else f'{s.start:g}'} {s.speaker or '?'}: {s.text}" for s in it.with_times(words.said)]
        said[path.relative_to(sys.argv[1]).as_posix()] = [words.kind, *rows] if words.kind else rows
out(said)
"""


def files(box: Box, content: dict, folder: str = "export") -> Path:
    """An export: text or bytes in a file, a sound for None, a Word file for .docx."""
    for name, text in content.items():
        path = box.root / folder / name
        path.parent.mkdir(parents=True, exist_ok=True)
        if text is None:
            tone(path, 3)
        elif path.suffix == ".docx":
            box.python("import import_transfer as it\nit.write_minimal_docx(Path(sys.argv[1]), sys.argv[2])", path, text)
        else:
            path.write_bytes(text if isinstance(text, bytes) else text.encode())
    return box.root / folder


def cues(*rows: tuple, head: str = "WEBVTT\n\n", comma: str = ".", ids=lambda n: "") -> str:
    """Subtitles: (start, end, lines), numbered or named by `ids`."""
    clock = lambda s: f"{s // 3600:02d}:{s // 60 % 60:02d}:{s % 60:02d}{comma}000"   # noqa: E731
    return head + "".join(f"{ids(n)}{clock(a)} --> {clock(b)}\n{text}\n\n" for n, (a, b, text) in enumerate(rows, 1))


number = "{}\n".format
teams_id = "0f1e2d3c-4b5a-6978-8796-a5b4c3d2e1f0/{}-0\n".format
SPOKEN = ["1 Jane Doe: Okay, welcome.", "12 Ben Li: At 10:30 we meet.", "3609 Jane Doe: That is all."]
UNNAMED = [re.sub(r" .+?:", " ?:", row, count=1) for row in SPOKEN]
TIMES = ((1, 4), (12, 16), (3609, 3612))
SAID = ("Okay, welcome.", "At 10:30 we meet.", "That is all.")
WHO = ("Jane Doe", "Ben Li", "Jane Doe")
CHAT = ["chat"]

FORMATS = {
    "zoom": {
        # The cloud recording's transcript and its captions, the captions saved on the computer (new and old), and the chat.
        "GMT20260925-181000_Recording.transcript.vtt": (cues(*((*t, f"{w}: {s}") for t, w, s in zip(TIMES, WHO, SAID)), ids=number), SPOKEN),
        "GMT20260925-181000_Recording.cc.vtt": (cues(*((*t, s) for t, s in zip(TIMES, SAID))), UNNAMED),
        "meeting_saved_closed_caption.txt": ("[Jane Doe] 14:02:11\nWelcome.\nToday: limits.\n\n[jane (she/her), eng.] 14:02:20\nHi.\n\n[山田太郎] 15:02:11\nBye.\n",
                                             ["0 Jane Doe: Welcome. Today: limits.", "9 jane (she/her), eng.: Hi.", "3600 山田太郎: Bye."]),
        "closed_caption.txt": ("14:00:01 Welcome\n14:00:09 to calculus\n", ["0 ?: Welcome", "8 ?: to calculus"]),
        "past midnight/meeting_saved_closed_caption.txt": ("[Jane Doe] 23:59:50\nBefore.\n\n[Ben Li] 00:00:10\nAfter.\n", ["0 Jane Doe: Before.", "20 Ben Li: After."]),
        "meeting_saved_chat.txt": ("14:02:11\t From Jane Doe : Here is the link\n14:03:11\t From Ben Li : Thanks\n", "chat"),
        "meeting_saved_new_chat.txt": ("2026-09-25 14:02:11 From Jane Doe to Everyone:\n\tHere is the link\n2026-09-25 14:03:11 From Ben Li to Everyone:\n\tThanks\n", "chat"),
        "GMT20260925-181000_RecordingnewChat.txt": ("00:02:11\tJane Doe:\tHere is the link\n00:03:11\tBen Li:\tThanks\n", "chat")},
    "teams": {
        "named.vtt": (cues(*((*t, f"<v {w}>{s}</v>") for t, w, s in zip(TIMES, WHO, SAID)), ids=teams_id), SPOKEN),
        "two at once.vtt": (cues((1, 4, "<v Jane Doe>Okay,\nwelcome.</v>"), (3, 5, "<v Ben Li>Hi.</v>\n<v Jane Doe>x < 3 &amp; more.</v>"), ids=teams_id),
                            ["1 Jane Doe: Okay, welcome.", "3 Ben Li: Hi.", "3 Jane Doe: x < 3 & more."]),
        # Someone who does not want to be named, and the ids that some tenants write.
        "nobody.vtt": (cues((1, 4, "<v >Okay.</v>"), (5, 6, "<v Ben Li>Yes.</v>")), ["1 Unknown Speaker: Okay.", "5 Ben Li: Yes."]),
        "Statics week 3-20260925_141000-Meeting Transcript.docx": (
            "Statics week 3-20260925_141000-Meeting Transcript\nSeptember 25, 2026, 6:10PM\n1h 5m 2s\n\u2028Jane Doe started transcription\n"
            "\u2028Jane Doe   0:03\u2028Okay, welcome.\u2028Today: trusses.\n\u2028Li, Ben   0:08\u2028Hi.\n\u2028Jane Doe   1:02:09\u2028That is all.\n"
            "\u2028Jane Doe stopped transcription\n", ["3 Jane Doe: Okay, welcome. Today: trusses.", "8 Li, Ben: Hi.", "3729 Jane Doe: That is all."]),
        "in Markdown.md": ("**Statics-20260925_141000-Meeting Recording**\n\nSep 25, 2026, 6:10PM\n\n54m 42s\n\n**Jane Doe **started transcription\n\n"
                           "**Jane Doe   **0:03\nOkay, welcome.\n\n### A chapter\n**Ben Li   **0:08\nHi.\n", ["3 Jane Doe: Okay, welcome.", "8 Ben Li: Hi."]),
        "from the window.txt": ("Jane Doe 0 minutes 4 seconds\nOkay, welcome.\nBen Li 1 minute 12 seconds\nHi.\nJane Doe 1 hour 0 minutes 9 seconds\nThat is all.\n",
                                ["4 Jane Doe: Okay, welcome.", "72 Ben Li: Hi.", "3609 Jane Doe: That is all."]),
        # Until 2023: no zeros before a number, so .90 is 90 thousandths.
        "old.docx": ("0:0:0.0 --> 0:0:1.250\u2028Jane Doe\u2028Hello all.\n0:0:2.90 --> 0:0:4.480\u2028Jane Doe\u2028We start.\n0:0:5.0 --> 0:0:6.0\u2028Ben Li\u2028Yes.\n",
                     ["0 Jane Doe: Hello all.", "2.09 Jane Doe: We start.", "5 Ben Li: Yes."])},
    "otter": {
        "Calc_otter_ai.txt": ("Calc\nFri, Sep 25, 2026 2:10PM • 50:12\n\nSUMMARY KEYWORDS\nchain rule, limit\n\nSPEAKERS\nJane Doe, Speaker 2\n\n"
                              "Jane Doe  00:01\nOkay, welcome.\n\nIt is about limits.\n\nSpeaker 2  00:12\nAt 10:30 we meet.\n\nTranscribed by https://otter.ai\n",
                              ["1 Jane Doe: Okay, welcome.", "3 Jane Doe: It is about limits.", "12 Speaker 2: At 10:30 we meet."]),
        "free.txt": ("Unknown Speaker  0:06  \nokay\n\nUnknown Speaker  2:14  \nquestions\n\nJane Doe  2:20  \nGo ahead.\n",
                     ["6 Unknown Speaker: okay", "134 Unknown Speaker: questions", "140 Jane Doe: Go ahead."]),
        "without names.txt": ("0:15  \n2:30\n\n1:03:36\nAll right.\n", ["15 ?: 2:30", "3816 ?: All right."]),
        "without times.txt": ("Speaker 1  \nSo the aim today\n\nUnknown Speaker  \non monitors, because that was the last topic.\n\nJane Doe  \nAnd what about the test?\n\n"
                              "Transcribed by https://otter.ai\n",
                              ["- Speaker 1: So the aim today", "- Unknown Speaker: on monitors, because that was the last topic.", "- Jane Doe: And what about the test?"]),
        "clock.txt": ("Jane Doe  12:45:15  \nGood afternoon.\n\nSpeaker 1  12:45:52  \nThank you.\n", ["0 Jane Doe: Good afternoon.", "37 Speaker 1: Thank you."]),
        "named.srt": (cues(*((*t, f"{w}: {s}") for t, w, s in zip(TIMES, WHO, SAID)), head="", comma=",", ids=number), SPOKEN),
        "summary.txt": ("Limits were the topic.\nGenerated by https://otter.ai\n", "summary")},
    "meet": {
        "Statics - 2026_09_25 14_10 EDT - Transcript.txt": (
            "Attendees\nJane Doe, Ben Li\n\nTranscript\n\n00:00:00\n\nJane Doe: Hello all.\nBen Li: Hi.\n\n00:05:00\n\nJane Doe: Five minutes later we go on.\n",
            ["0 Jane Doe: Hello all.", "2 Ben Li: Hi.", "300 Jane Doe: Five minutes later we go on."]),
        # Accounts have their names in small letters too.
        "Joints - 2026_09_25 14_10 EDT - Transcript.txt": (
            "Attendees\njane doe, ben li, iPhone\n\nTranscript\n\n00:00:00\n\njane doe: Welcome.\n\n00:05:00\n\njane doe: It is in tension.\nben li: Is that on the exam?\njane doe: It is.\n\n"
            "00:10:00\n\njane doe: Now the joints.\niPhone: Once more?\n\n00:15:00\n\njane doe: That is all.\n",
            ["0 jane doe: Welcome.", "300 jane doe: It is in tension.", "304 ben li: Is that on the exam?", "309 jane doe: It is.", "600 jane doe: Now the joints.", "603 iPhone: Once more?", "900 jane doe: That is all."]),
        "small.txt": ("00:00:03\njane: Hello all.\n\n00:00:09\nben: Hi.\n\n00:00:15\njane: We start.\n", ["3 jane: Hello all.", "9 ben: Hi.", "15 jane: We start."]),
        "captions.sbv": ("0:00:01.000,0:00:04.000\nOkay, welcome.\n\n0:00:12.000,0:00:16.000\nAt 10:30 we meet.\n\n1:00:09.000,1:00:12.000\nThat is all.\n", UNNAMED)},
    "subtitles": {
        "marks.srt": ("\ufeff" + cues((1, 3, "<i>Welcome</i> to\ncalculus."), (4, 6, "42"), head="", comma=",", ids=number).replace("\n", "\r\n"),
                      ["1 ?: Welcome to calculus.", "4 ?: 42"]),
        "notes.vtt": ("WEBVTT - made by a tool\nKind: captions\n\nSTYLE\n::cue { color: red }\n\nNOTE nobody said this\n\nintro\n00:01.000 --> 00:03.000 align:start position:0%\n"
                      "- Welcome.\n\nNOTE\nnor this\n\n00:04.000 --> 00:06.000\nNOTE this was said.\n", ["1 ?: - Welcome.", "4 ?: NOTE this was said."]),
        # YouTube shows each line twice, once alone and once above the next.
        "rolling.vtt": ("WEBVTT\n\n00:00:01.000 --> 00:00:03.000 align:start position:0%\n \nwelcome<00:00:01.500><c> to</c><00:00:02.000><c> calculus</c>\n\n"
                        "00:00:03.000 --> 00:00:03.010 align:start position:0%\nwelcome to calculus\n \n\n"
                        "00:00:03.010 --> 00:00:05.000 align:start position:0%\nwelcome to calculus\nlimits<00:00:04.000><c> next</c>\n\n"
                        "00:00:05.000 --> 00:00:07.000 align:start position:0%\nlimits next\nand<00:00:06.000><c> then</c>\n",
                        ["1 ?: welcome to calculus", "3.01 ?: limits next", "5 ?: and then"]),
        "srt in a.txt": (cues((1, 3, "Welcome."), head="", comma=",", ids=number), ["1 ?: Welcome."]),
        "named.vtt": (cues((1, 3, "Speaker 1: Theorem: every bounded set has a sup."), (4, 6, "Speaker 2: Why?")),
                       ["1 Speaker 1: Theorem: every bounded set has a sup.", "4 Speaker 2: Why?"])},
    "whisper": {
        "printed.txt": ("\n[00:00:00.000 --> 00:00:04.400]   Good morning everyone, today we look at\n[00:00:04.400 --> 00:00:07.000]   vectors.\n",
                        ["0 ?: Good morning everyone, today we look at", "4.4 ?: vectors."]),
        "whisperx.txt": ("[SPEAKER_00]: Good morning everyone.\n[SPEAKER_01]: Can you repeat that?\n", ["- SPEAKER_00: Good morning everyone.", "- SPEAKER_01: Can you repeat that?"]),
        "whisper.json": (json.dumps({"text": " Okay, welcome.", "segments": [{"id": 0, "start": 1.0, "end": 4.0, "text": " Okay, welcome."}], "language": "en"}), ["1 ?: Okay, welcome."]),
        "whisper.cpp.json": (json.dumps({"transcription": [{"timestamps": {"from": "00:00:01,000", "to": "00:00:04,000"}, "offsets": {"from": 1000, "to": 4000}, "text": " Okay, welcome."}]}),
                             ["1 ?: Okay, welcome."])},
    "other-apps": {
        "rev.txt": ("Speaker 1 (00:03):\nHello there.\n\nJane (00:09):\nHi. Theorem 3: yes.\n\n(00:32)\nMore on loads.\n\nSpeaker 1 (01:00:09):\nBye\n",
                    ["3 Speaker 1: Hello there.", "9 Jane: Hi. Theorem 3: yes.", "32 Jane: More on loads.", "3609 Speaker 1: Bye"]),
        "happy scribe.txt": ("[00:00:03.10] - Speaker 1\nHello all.\n\n[00:00:09.10] - Jane Doe\nHi.\n", ["3.1 Speaker 1: Hello all.", "9.1 Jane Doe: Hi."]),
        "fathom.txt": ("Statics - September 25\nVIEW RECORDING - 42 mins (No highlights)\n\n---\n\n0:03 - Jane Doe\n  Hello all.\n\n0:09 - Ben Li\n  Hi.\n\n1:09 - Jane Doe\n  Loads.\n",
                       ["3 Jane Doe: Hello all.", "9 Ben Li: Hi.", "69 Jane Doe: Loads."]),
        "name time text.txt": ("Jane Doe\n0:03\nHello all.\n\nBen Li\n0:09\nHi there.\n\nJane Doe\n0:12\nLoads.\n", ["3 Jane Doe: Hello all.", "9 Ben Li: Hi there.", "12 Jane Doe: Loads."]),
        "youtube.txt": ("0:00\nhello and welcome\n0:04\nto the lecture\n0:09\non limits\n", ["0 ?: hello and welcome", "4 ?: to the lecture", "9 ?: on limits"]),
        "noscribe.txt": ("Lecture 3\n\nS01: [00:00:12] Good morning, today we look at vectors.\n\nS00: [00:00:36] Yes.\n", ["12 S01: Good morning, today we look at vectors.", "36 S00: Yes."]),
        "fireflies.json": (json.dumps({"title": "x", "sentences": [{"speaker_name": "Jane Doe", "text": "Okay, welcome.", "start_time": 1.0, "end_time": 4.0},
                                                                    {"speaker_name": None, "text": "Yes.", "start_time": 5.0, "end_time": 6.0}]}), ["1 Jane Doe: Okay, welcome.", "5 ?: Yes."]),
        "fireflies.csv": ('sentence,startTime,endTime,speaker_id,speaker_name\n"Okay, welcome.",00:01,00:04,0,Jane Doe\nYes.,00:05,00:06,1,Ben Li\n', ["1 Jane Doe: Okay, welcome.", "5 Ben Li: Yes."]),
        "assemblyai.json": (json.dumps({"text": "Okay, welcome.", "utterances": [{"speaker": "A", "text": "Okay, welcome.", "start": 1000, "end": 4000}]}), ["1 Speaker A: Okay, welcome."]),
        "deepgram.json": (json.dumps({"results": {"channels": [{"alternatives": [{"transcript": "okay welcome", "words": [
            {"word": "okay", "start": 1.0, "end": 1.5, "speaker": 0, "punctuated_word": "Okay,"}, {"word": "welcome", "start": 1.5, "end": 2.0, "speaker": 0, "punctuated_word": "welcome."}]}]}]}}),
            ["1 Speaker 0: Okay, welcome."])},
    # Nothing here says who spoke or when, so nothing is guessed.
    "plain-text": {
        "notes.txt": ("Limits\n\nNewton: F = ma\n\nTheorem 3: every bounded set has a sup.\nProof: see p. 3.\n\nWe meet at 10:30.\nLeibniz: dy/dx\n",
                      ["- ?: Limits", "- ?: Newton: F = ma", "- ?: Theorem 3: every bounded set has a sup. Proof: see p. 3.", "- ?: We meet at 10:30. Leibniz: dy/dx"]),
        "plan.txt": ("Week plan\nLecture  10:30\nTutorial  12:00\nLab  14:00\n", ["- ?: Week plan Lecture 10:30 Tutorial 12:00 Lab 14:00"]),
        "wrapped.txt": ("We looked at every word of the talk and at the whole of the\ntranscript\nand then we went home.\n",
                        ["- ?: We looked at every word of the talk and at the whole of the transcript and then we went home."]),
        "answer.txt": ("So the answer is: five. We meet at 10:30 and then\n(10:45) we go on.\n", ["- ?: So the answer is: five. We meet at 10:30 and then (10:45) we go on."]),
        "marks.csv": ("Name,Mark\nJane,5\n", []), "settings.json": ('{"theme": "dark"}', []), "quiz.json": ('{"items": [{"question": "2+2?", "alternatives": ["3", "4"]}]}', []),
        # The same letters as an app's own lines, headings and marks, and said or written by someone.
        "whisper.txt": ("so the current in the coil is\ngenerated by the changing flux through it\nand the ship was\npowered by steam until the war\nin the nucleus the polymerase\n"
                        "started transcription of the gene\nwhich is\nunknown\nto the\naudience\nand the repressor stopped transcription\nthat is all for today\n",
                        ["- ?: so the current in the coil is generated by the changing flux through it and the ship was powered by steam until the war in the nucleus the polymerase "
                         "started transcription of the gene which is unknown to the audience and the repressor stopped transcription that is all for today"]),
        "problem.txt": ("Known: v = 3 m/s\nUnknown: the distance d\nEquation: d = v t\n\nHost: the wheat plant.\n\nChain Rule: a product of slopes.\n",
                        ["- ?: Known: v = 3 m/s Unknown: the distance d Equation: d = v t", "- ?: Host: the wheat plant.", "- ?: Chain Rule: a product of slopes."]),
        "paper.txt": ("OBJECTIVES\nExplain entropy in plain words.\nState the second law.\n\nMETHOD\nWe boil water.\n\nKEYWORDS\nentropy, heat\n\nRESULTS\nTwo grams.\n",
                      ["- ?: OBJECTIVES Explain entropy in plain words. State the second law.", "- ?: METHOD We boil water.", "- ?: KEYWORDS entropy, heat", "- ?: RESULTS Two grams."]),
        "diary.txt": ("Ask about question 3\nBring the calculator\n\n3 November 2026\n\nToday: limits.\n\n4 November 2026\n\nContinuity.\n",
                      ["- ?: Ask about question 3 Bring the calculator", "- ?: 3 November 2026", "- ?: Today: limits.", "- ?: 4 November 2026", "- ?: Continuity."]),
        "powers.txt": ("area = pi * r**2 and volume = pi * r**2 * h\n**Note** that x**2 + y**2 = 1\n", ["- ?: area = pi * r**2 and volume = pi * r**2 * h Note that x**2 + y**2 = 1"]),
        "recap.txt": ("Trusses are made of straight members.\n\nQuick recap\n\nEach joint is in balance.\n",
                      ["- ?: Trusses are made of straight members.", "- ?: Quick recap", "- ?: Each joint is in balance."]),
        "biology.txt": ("Lecture 4\n\nReplication\nHelicase opens the double helix.\n\nTranscription\nRNA polymerase makes mRNA from the template strand.\n\nTranslation\nThe ribosome builds a protein.\n",
                        ["- ?: Lecture 4", "- ?: Replication Helicase opens the double helix.", "- ?: Transcription RNA polymerase makes mRNA from the template strand.", "- ?: Translation The ribosome builds a protein."]),
        "clock.txt": ("10:02 AM\nGood morning all.\n\n10:05 AM\nWe go on.\n\n10:09 AM\nWe are done.\n",
                      ["- ?: 10:02 AM Good morning all.", "- ?: 10:05 AM We go on.", "- ?: 10:09 AM We are done."])},
    # Names as people write their own: every label of a file is a name when nearly every line has one, or when they come back.
    "names": {
        "zoom.vtt": (cues(*((n * 5, n * 5 + 4, f"{who}: Hello.") for n, who in enumerate(("jane doe", "A. Tanaka", "Law Wing Yan", "iPhone", "Meeting Room 4B", "So Takeda", "Jane | Host [TA]", "Voss Jr.", "14165550100"))), ids=number),
                     ["0 jane doe: Hello.", "5 A. Tanaka: Hello.", "10 Law Wing Yan: Hello.", "15 iPhone: Hello.", "20 Meeting Room 4B: Hello.", "25 So Takeda: Hello.", "30 Jane | Host [TA]: Hello.", "35 Voss Jr.: Hello.", "40 14165550100: Hello."]),
        "otter.txt": ("Ben Li  0:01\nWelcome.\n\nA. Tanaka  0:04\nHello.\n\njane doe  0:07\nHi.\n\nHarold Voss Jr.  0:09\nGood.\n", ["1 Ben Li: Welcome.", "4 A. Tanaka: Hello.", "7 jane doe: Hi.", "9 Harold Voss Jr.: Good."]),
        "small letters.txt": ("jane: good morning\nben: hello\njane: we start\nben: yes\n", ["- jane: good morning", "- ben: hello", "- jane: we start", "- ben: yes"]),
        "no space.txt": ("JANE: Good morning.\nBen: 4 to 1.\nJANE:Right.\nBen:3 is enough.\n", ["- JANE: Good morning.", "- Ben: 4 to 1.", "- JANE: Right.", "- Ben: 3 is enough."]),
        "list.txt": ("- Jane Doe: Good morning.\n- Ben Li: Hello.\n- Jane Doe: We start.\nNote: goggles on.\n", ["- Jane Doe: Good morning.", "- Ben Li: Hello.", "- Jane Doe: We start. Note: goggles on."]),
        "one space.txt": ("Jane Doe 00:00:03\nGood morning all.\n\nSpeaker 1 00:00:12\nHello.\n\nJane Doe 01:01:20\nWe are done.\n", ["3 Jane Doe: Good morning all.", "12 Speaker 1: Hello.", "3680 Jane Doe: We are done."]),
        "one line.txt": ("Speaker 1 00:00:03 Good morning all.\nSpeaker 2 00:00:12 Hello.\nSpeaker 1 01:01:20 We are done.\n", ["3 Speaker 1: Good morning all.", "12 Speaker 2: Hello.", "3680 Speaker 1: We are done."]),
        # Captions that name who speaks only where that changes, and sentences with a colon that name nobody.
        "a change.srt": (cues(*((n, n + 1, {1: "JANE DOE: Welcome.", 40: "STUDENT: On the exam?", 41: "JANE DOE: Yes."}.get(n, "Limits.")) for n in range(1, 80)), head="", comma=",", ids=number),
                         [f"{n} {'STUDENT' if n == 40 else 'JANE DOE'}: { {1: 'Welcome.', 40: 'On the exam?', 41: 'Yes.'}.get(n, 'Limits.')}" for n in range(1, 80)]),
        # "Option A:" comes twice around a question, and is nobody.
        "two options.srt": (cues(*((n, n + 1, {1: "PROFESSOR: Welcome.", 12: "Option A: it falls.", 40: "AUDIENCE: Why?", 41: "PROFESSOR: Look.", 60: "Option A: who is for it?"}.get(n, "Limits.")) for n in range(1, 80)), head="", comma=",", ids=number),
                            [f"{n} {'AUDIENCE' if n == 40 else 'PROFESSOR'}: { {1: 'Welcome.', 12: 'Option A: it falls.', 40: 'Why?', 41: 'Look.', 60: 'Option A: who is for it?'}.get(n, 'Limits.')}" for n in range(1, 80)]),
        # A guest who comes back after the questions.
        "a guest.vtt": (cues(*((n, n + 1, {1: "HOST: Welcome.", 5: "RUTH VOSS: Thank you.", 60: "AUDIENCE: Does it scale?", 62: "RUTH VOSS: It does."}.get(n, "Limits.")) for n in range(1, 80))),
                        [f"{n} {'HOST' if n < 5 else 'AUDIENCE' if n in (60, 61) else 'RUTH VOSS'}: { {1: 'Welcome.', 5: 'Thank you.', 60: 'Does it scale?', 62: 'It does.'}.get(n, 'Limits.')}" for n in range(1, 80)]),
        "a new voice.srt": (cues((1, 3, ">> PROFESSOR: Trees."), (4, 6, "They branch."), (7, 9, ">> Is that on the test?"), (10, 12, ">> PROFESSOR: Yes."), head="", comma=",", ids=number),
                            ["1 PROFESSOR: Trees.", "4 PROFESSOR: They branch.", "7 Unknown Speaker: >> Is that on the test?", "10 PROFESSOR: Yes."]),
        "one sentence.srt": (cues((1, 3, "Know them."), (4, 6, "Audience: who are you writing for?"), (7, 9, "Decide first."), head="", comma=",", ids=number),
                             ["1 ?: Know them.", "4 ?: Audience: who are you writing for?", "7 ?: Decide first."]),
        # A colon in a sentence under a time names nobody.
        "times above.txt": ("Statics week 3\n\n[00:00:00]\nWelcome back to statics everyone.\n\n[00:00:20]\nwhat we want to know is this: does the beam hold?\n\n[00:00:40]\nand the answer is easy: it does.\n",
                            ["0 ?: Welcome back to statics everyone.", "20 ?: what we want to know is this: does the beam hold?", "40 ?: and the answer is easy: it does."]),
        "own lines.txt": ("Speaker 1:\nGood morning.\n\nSpeaker 2:\nOne question: is this on the exam?\n\nSpeaker 1:\nThe first thing to know is: yes, it is.\n",
                          ["- Speaker 1: Good morning.", "- Speaker 2: One question: is this on the exam?", "- Speaker 1: The first thing to know is: yes, it is."]),
        "Talk_transcript.txt": ("Jane Doe: Welcome.\nBen Li: Hello.\n", ["- Jane Doe: Welcome.", "- Ben Li: Hello."]),
        "Talk.txt": ("Jane Doe: Welcome.\nBen Li: Hello.\n", ["- ?: Jane Doe: Welcome. Ben Li: Hello."]),
        "file.json": (json.dumps({"name": "Week 3.mp3", "segments": [{"start": 0, "end": 2, "text": "Welcome all."}, {"start": 2, "end": 4, "text": "Limits.", "name": "Jane"}]}), ["0 ?: Welcome all.", "2 Jane: Limits."])},
    # The words before the first time, and times that are missing or wrong.
    "times": {
        "each minute.txt": ("Jane Doe: Welcome everyone.\n\n[00:01:00] Jane Doe: Today we look at limits.\n\n[00:02:00] Ben Li: Is this on the exam?\n",
                            ["0 Jane Doe: Welcome everyone.", "60 Jane Doe: Today we look at limits.", "120 Ben Li: Is this on the exam?"]),
        "each ten seconds.txt": ("so today we talk about limits\n[00:00:10] and about series\n[00:00:20] and we end there\n", ["0 ?: so today we talk about limits", "10 ?: and about series", "20 ?: and we end there"]),
        "日本語.txt": ("田中: おはようございます。\n\n[00:01:00] 田中: 今日は極限です。\n\n[00:02:00] 佐藤: はい。\n", ["0 田中: おはようございます。", "60 田中: 今日は極限です。", "120 佐藤: はい。"]),
        "shift-jis.txt": ("田中  0:03\nおはようございます。\n\n佐藤  0:09\nはい。\n".encode("cp932"), ["3 田中: おはようございます。", "9 佐藤: はい。"]),
        "after a rule.txt": ("Good morning all, and thank you for coming.\n\n---\n\n[00:00:20] We go on.\n[00:01:20] We are done.\n",
                             ["0 ?: Good morning all, and thank you for coming.", "20 ?: We go on.", "80 ?: We are done."]),
        "inside.txt": ("Jane Doe: Limits come first. [00:01:00] Then come series. [00:02:00] That is all.\nJane Doe: Bye.\n",
                       ["0 Jane Doe: Limits come first.", "60 Jane Doe: Then come series.", "120 Jane Doe: That is all.", "121.5 Jane Doe: Bye."]),
        "last words.txt": ("[00:00:00.000 --> 00:00:04.400]   The enzyme binds.\n[00:00:04.400 --> 00:00:07.000]   and that is the end of transcription\n", ["0 ?: The enzyme binds.", "4.4 ?: and that is the end of transcription"]),
        "marks.txt": ("Jane Doe: Three rules.\n#1 is never run.\nBen Li: And?\nJane Doe: None.\n", ["- Jane Doe: Three rules. #1 is never run.", "- Ben Li: And?", "- Jane Doe: None."]),
        "two lectures.txt": ("Lecture 1\n\nTranscript\n\nJane Doe: Limits first.\nBen Li: Why?\nJane Doe: You will see.\n\nLecture 2\n\nTranscript\n\nJane Doe: Series next.\nBen Li: How many?\n",
                             ["- Jane Doe: Limits first.", "- Ben Li: Why?", "- Jane Doe: You will see.", "- Jane Doe: Lecture 2", "- Jane Doe: Transcript", "- Jane Doe: Series next.", "- Ben Li: How many?"]),
        "together.vtt": ("WEBVTT\n\n00:00:01.000 --> 00:00:03.000\nWelcome.\n00:00:03.000 --> 00:00:05.000\nLimits.\n00:00:05.000 --> 00:00:07.000\nBye.\n", ["1 ?: Welcome.", "3 ?: Limits.", "5 ?: Bye."]),
        "tags.srt": (cues((1, 3, "We write #include <vector> here."), (4, 6, "A <video> tag."), head="", comma=",", ids=number), ["1 ?: We write #include <vector> here.", "4 ?: A <video> tag."]),
        "too early.srt": (cues((595, 598, "One."), (480, 601, "Two."), (602, 605, "Three."), (606, 609, "Four."), head="", comma=",", ids=number), ["595 ?: One.", "595 ?: Two.", "602 ?: Three.", "606 ?: Four."]),
        "too late.srt": (cues((1, 3, "One."), (6000, 6003, "Two."), (8, 9, "Three."), (12, 14, "Four."), head="", comma=",", ids=number), ["1 ?: One.", "1 ?: Two.", "8 ?: Three.", "12 ?: Four."]),
        "two recordings.srt": (cues((1, 3, "One."), (600, 603, "Two."), (1, 3, "Again."), (5, 9, "And on."), head="", comma=",", ids=number), ["1 ?: One.", "600 ?: Two.", "604 ?: Again.", "608 ?: And on."]),
        "am.txt": ("14:00:01 Am I audible\n14:00:05 okay good morning\n14:00:09 am I sharing the screen\n", ["0 ?: Am I audible", "4 ?: okay good morning", "8 ?: am I sharing the screen"]),
        "no empty line.txt": ("Calc\nFri, Sep 25, 2026 2:10PM • 50:12\n\nSUMMARY KEYWORDS\nlimit, rule\n\nSPEAKERS\nJane Doe, Ben Li\nJane Doe  00:01\nOkay, welcome.\n\nBen Li  00:12\nHi.\n",
                              ["1 Jane Doe: Okay, welcome.", "12 Ben Li: Hi."]),
        "日本語.json": (json.dumps({"segments": [{"start": n * 14.0, "end": n * 14.0 + 13, "text": "今日は極限について話します。まず定義から始めます。"} for n in range(3)]}), [f"{n} ?: 今日は極限について話します。まず定義から始めます。" for n in (0, 14, 28)]),
        "starts only.json": (json.dumps([{"speaker": "Jane Doe", "text": "Good morning.", "start": "00:00:01"}, {"speaker": "Ben Li", "text": "Hello.", "start": "00:01:09"}]), ["1 Jane Doe: Good morning.", "69 Ben Li: Hello."]),
        "columns.csv": ('"Speaker Name","Start Time","End Time","Text"\n"Jane Doe",00:00:01,00:00:04,"Hello, all."\n', ["1 Jane Doe: Hello, all."]),
        "excel.csv": ("Speaker;Start;End;Text\nJane Doe;00:00:01;00:00:03;Hello all.\nBen Li;00:00:04;00:00:06;Hi.\n", ["1 Jane Doe: Hello all.", "4 Ben Li: Hi."])}}
for app, samples in FORMATS.items():
    @case("imports", f"reads-{app}", args=(samples,))
    def reads(box: Box, samples):
        "Each layout gives what was said, by whom and when. What a file does not say stays open."
        got = box.python(READ, files(box, {name: text for name, (text, _) in samples.items()}), env=SETTINGS)
        same({n: rows[:1] if rows and rows[0] in ("chat", "summary") else rows for n, rows in got.items()},
             {n: [want] if isinstance(want, str) else want for n, (_, want) in sorted(samples.items())}, "speakers, times and words")


NAMES = {   # the file's name -> its lecture's, in Toronto's time
    "GMT20260925-181000_Recording": "2026-09-25 14.10", "GMT20260925-181000_Recording Statics": "2026-09-25 14.10 Statics", "GMT20260925-181000_Statics-Le_1920x1080": "2026-09-25 14.10 Statics-Le",
    "GMT20260925-181000_Recording_gallery_1280x720": "2026-09-25 14.10", "GMT20260925-181000_RecordingnewChat": "2026-09-25 14.10", "Rec_20260925_141000_Linear Algebra": "Rec_20260925_141000_Linear Algebra",
    **{f"GMT20260925-181000_Recording{end}": "2026-09-25 14.10" for end in (".cutfile.20260926143022123_1920x1080", ".cutfile.20260926143022123.transcript", "_otter_ai", "_descript", ".m4a", ".en", ".transcript 2", " copy", " (1)", " (1)_otter_ai", " (1).m4a", " notes")},
    "GMT20260925-181000_Recording Week 3.en": "2026-09-25 14.10 Week 3", "GMT20260925-181000_Recording_1920x1080": "2026-09-25 14.10", "GMT20261215-191000_Recording.cc": "2026-12-15 14.10",
    "Statics-20260925_141000-Meeting Recording": "2026-09-25 14.10 Statics", "Statics-20260925_181000UTC-Meeting Recording": "2026-09-25 14.10 Statics",
    "Statics (2026-09-25 14_10 GMT-4) - Transcript": "2026-09-25 14.10 Statics", "Statics - 2026_09_25 14_10 EDT - Recording": "2026-09-25 14.10 Statics",
    "Statics - 2026_09_25 23_40 GMT+05_30 - Recording": "2026-09-25 14.10 Statics", "2026-09-25 14.10.33 Statics": "2026-09-25 14.10 Statics",
    "2026-09-25 14.10 Statics": "2026-09-25 14.10 Statics", "Lecture 3 - Limits": "Lecture 3 - Limits", "GMT20269925-181000_Recording": "GMT20269925-181000_Recording"}
DATES = {   # the first lines of a transcript -> its day, and its time when that is sure
    "Calc\nFri, Sep 25, 2026 2:10PM • 50:12\n": "2026-09-25 14:10", "September 25, 2026 at 2:10 PM": "2026-09-25 14:10", "25 September 2026": "2026-09-25",
    "2026-09-25 14:10": "2026-09-25 14:10", "2026-09-25T18:10:00Z": "2026-09-25 14:10", "September 25, 2026, 6:10PM\n1h 5m": "2026-09-25", "September 26, 2026, 12:10AM\n1h 5m": "2026-09-25",
    "Sep 25, 2026 • 50:12": "2026-09-25",
    "We met in September.": None, "Read chapter 9, 25 pages, by 2026.": None}


@case("imports", "names-and-dates")
def names(box: Box):
    "The names Zoom, Teams and Google Meet give a recording say when it began, in this Mac's time. A Word file of Teams has Greenwich time, and gives the day."
    code = """
import import_transfer as it
names, dates = json.loads(sys.argv[1])
def date(text):
    when = it.parse_date(text)
    return when and f"{when:%Y-%m-%d %H:%M}"[:16 if it.has_time(when) else 10]
out([{n: it.tidy_stem(n) for n in names}, {t: date(t) for t in dates}])
"""
    same(box.python(code, json.dumps([list(NAMES), list(DATES)]), env=SETTINGS), [NAMES, DATES], "names and dates")


def preview(box: Box, *paths) -> dict:
    return json.loads(box.pipeline("--preview-import", *paths, env=SETTINGS).stdout)


def bring(box: Box, *paths, pairings: dict | None = None, **env) -> dict:
    extra = ["--pairings", box.json("pairings.json", pairings)] if pairings else []
    return json.loads(box.pipeline("--import-inbox", *extra, *paths, env={**SETTINGS, **env}).stdout)


def rows(plan: dict) -> list[tuple]:
    base = lambda p: p and Path(p).name   # noqa: E731
    return [(x["title"], x["start"] or x["date"], base(x["audio"]), base(x["transcript"])) for x in plan["lectures"]]


CAPTIONS = "[Jane Doe] {}\nWelcome to {}.\n"
FOLDERS = {
    # On the computer: a folder for each meeting, and in each the same file names. The room's sound comes with one for each person.
    "zoom-on-the-computer": ({
        "2026-09-25 14.10.33 Statics/audio1234567890.m4a": None, "2026-09-25 14.10.33 Statics/video1234567890.mp4": b"x", "2026-09-25 14.10.33 Statics/recording.conf": "{}",
        "2026-09-25 14.10.33 Statics/meeting_saved_closed_caption.txt": CAPTIONS.format("14:10:40", "statics"),
        "2026-09-25 14.10.33 Statics/meeting_saved_chat.txt": "14:12:11\t From Jane Doe : Here is the link\n",
        "2026-09-25 14.10.33 Statics/Audio Record/audioJaneDoe11234567890.m4a": None,
        "2026-10-02 14.10.05 Statics/audio_only.m4a": None, "2026-10-02 14.10.05 Statics/closed_caption.txt": "14:10:11 Welcome back\n",
        "2026-10-09 14.10.05 Statics/double_click_to_convert_01.zoom": b"x"},
        [("Statics", "2026-09-25 14.10", "audio1234567890.m4a", "meeting_saved_closed_caption.txt"), ("Statics", "2026-10-02 14.10", "audio_only.m4a", "closed_caption.txt")],
        ["audioJaneDoe11234567890.m4a", "double_click_to_convert_01.zoom"]),
    "zoom-from-the-cloud": ({
        **{f"GMT20260925-181000_Recording{e}": t for e, t in {".m4a": None, "_1920x1080.mp4": b"x", ".transcript.vtt": "WEBVTT\n\n1\n00:00:01.000 --> 00:00:03.000\nJane Doe: Welcome.\n",
                                                              ".cc.vtt": "WEBVTT\n\n00:00:01.000 --> 00:00:03.000\nWelcome.\n", "newChat.txt": "00:02:11\tJane Doe:\tHello\n"}.items()},
        "GMT20261002-181500_Recording.m4a": None, "GMT20261002-181500_Recording.transcript.vtt": "WEBVTT\n\n1\n00:00:01.000 --> 00:00:03.000\nJane Doe: Again.\n"},
        [("export", "2026-09-25 14.10", "GMT20260925-181000_Recording.m4a", "GMT20260925-181000_Recording.transcript.vtt"),
         ("export", "2026-10-02 14.15", "GMT20261002-181500_Recording.m4a", "GMT20261002-181500_Recording.transcript.vtt")], []),
    # The same lecture each week: the recording has the start in its name, and the transcript need not.
    "teams": ({
        "Statics-20260925_141000-Meeting Recording.mp4": b"x", "Statics.vtt": "WEBVTT\n\n00:00:01.000 --> 00:00:03.000\n<v Jane Doe>Welcome.</v>\n", "Statics.docx": "Statics\nSeptember 25, 2026, 6:10PM\nJane Doe   0:01\u2028Welcome.",
        "Dynamics-20260926_100000-Meeting Recording.mp4": b"x", "Dynamics-20261003_100000-Meeting Recording.mp4": b"x"},
        [("Statics", "2026-09-25 14.10", "Statics-20260925_141000-Meeting Recording.mp4", "Statics.vtt"),
         ("Dynamics", "2026-09-26 10.00", "Dynamics-20260926_100000-Meeting Recording.mp4", None), ("Dynamics", "2026-10-03 10.00", "Dynamics-20261003_100000-Meeting Recording.mp4", None)], []),
    "meet": ({
        "Statics - 2026_09_25 14_10 EDT - Recording.mp4": b"x", "Statics - 2026_09_25 14_08 EDT - Notes by Gemini.docx": "Statics\n\nTranscript\n\n00:00:00\n\nJane Doe: Welcome.\nBen Li: Hi.",
        "Statics - 2026_09_25 14_10 EDT - Chat.txt": "Jane Doe: Hello"},
        [("Statics", "2026-09-25 14.10", "Statics - 2026_09_25 14_10 EDT - Recording.mp4", "Statics - 2026_09_25 14_08 EDT - Notes by Gemini.docx")], [])}
for name, (content, want, left) in FOLDERS.items():
    @case("imports", f"folder-{name}", args=(content, want, left))
    def folders(box: Box, content, want, left):
        "Each meeting of an app's folder is one lecture with its own recording, the best of its transcripts, and the time it began."
        plan = preview(box, files(box, content))
        same((rows(plan), sorted(u["name"] for u in plan["unmatched"])), (want, left), "the lectures, and what is left out")


SAY = "WEBVTT\n\n00:00:01.000 --> 00:00:03.000\nJane Doe: {}\n".format
TALK = "Jane Doe: {}.\nBen Li: Why?\nJane Doe: You will see.\n".format
PAIRS = {   # files -> (title, start or date, recording, transcript), and what is left out
    "names-that-end-in-a-number": ({f"audio{n}.{e}": t for n in "12" for e, t in (("m4a", None), ("srt", SAY(f"Number {n}")))},
                                   [("audio1", None, "audio1.m4a", "audio1.srt"), ("audio2", None, "audio2.m4a", "audio2.srt")], []),
    "zoom-stopped-and-started": ({f"2026-09-25 14.10.33 Statics/audio{n}234567890.{e}": t for n in "12" for e, t in (("m4a", None), ("vtt", SAY(f"Number {n}")))},
                                 [("Statics", "2026-09-25 14.10", "audio1234567890.m4a", "audio1234567890.vtt"), ("Statics (2)", "2026-09-25 14.10", "audio2234567890.m4a", "audio2234567890.vtt")], []),
    "zoom-captions-and-a-chat": ({"2026-09-25 14.10.33 Statics/audio_only.m4a": None, "2026-09-25 14.10.33 Statics/zoom_0.mp4": b"x", "2026-09-25 14.10.33 Statics/closed_caption.txt": "14:10:40 Welcome\n",
                                  "2026-09-25 14.10.33 Statics/meeting_saved_closed_caption.txt": "[Jane Doe] 14:10:40\nWelcome.\n", "2026-09-25 14.10.33 Statics/chat.txt": "14:12:11\t From Jane Doe : Hello\n"},
                                 [("Statics", "2026-09-25 14.10", "audio_only.m4a", "meeting_saved_closed_caption.txt")], []),
    "zoom-with-a-course-in-front": ({"Calc GMT20260925-181000_Recording.m4a": None, "Calc GMT20260925-181000_Recording.transcript.vtt": SAY("Welcome.")},
                                    [("Calc", "2026-09-25 14.10", "Calc GMT20260925-181000_Recording.m4a", "Calc GMT20260925-181000_Recording.transcript.vtt")], []),
    # Two files that are left over do not belong together for that.
    "another-lecture": ({"Lecture 1.m4a": None, "Lecture 1.srt": SAY("One."), "Lecture 2.m4a": None, "Lecture 3.srt": SAY("Three.")},
                        [("Lecture 1", None, "Lecture 1.m4a", "Lecture 1.srt"), ("Lecture 2", None, "Lecture 2.m4a", None), ("Lecture 3", None, None, "Lecture 3.srt")], []),
    "another-number": ({"Week 3.m4a": None, "Week 4.docx": "Welcome."}, [("Week 3", None, "Week 3.m4a", None), ("Week 4", None, None, "Week 4.docx")], []),
    "a-readme": ({"Calc.m4a": None, "Calc.srt": SAY("One."), "Physics.m4a": None, "readme.txt": "Read me first."},
                 [("Calc", None, "Calc.m4a", "Calc.srt"), ("Physics", None, "Physics.m4a", None)], ["readme.txt"]),
    "a-syllabus": ({"Statics.m4a": None, "Course syllabus.txt": "Statics\nSeptember 3, 2026\nWeek 1: units."}, [("Statics", None, "Statics.m4a", None)], ["Course syllabus.txt"]),
    # The same lecture each week: a transcript of another day, or of another copy, is another lecture's.
    "another-week": ({"Statics-20260925_141000-Meeting Recording.mp4": b"x", "Statics.docx": "Statics\nOctober 2, 2026, 6:10PM\n1h 5m\nJane Doe   0:01\u2028Welcome."},
                     [("Statics", "2026-09-25 14.10", "Statics-20260925_141000-Meeting Recording.mp4", None), ("Statics", "2026-10-02", None, "Statics.docx")], []),
    "an-evening-class": ({"Statics-20260925_201000-Meeting Recording.mp4": b"x", "Dynamics.m4a": None, "Statics.docx": "Statics\nSeptember 26, 2026, 12:10AM\n1h 5m\nJane Doe   0:01\u2028Welcome."},
                         [("Dynamics", None, "Dynamics.m4a", None), ("Statics", "2026-09-25 20.10", "Statics-20260925_201000-Meeting Recording.mp4", "Statics.docx")], []),
    "the-evening-after": ({"Statics-20260926_201000-Meeting Recording.mp4": b"x", "Statics.docx": "Statics\nSeptember 26, 2026, 12:10AM\n1h 5m\nJane Doe   0:01\u2028Welcome."},
                          [("Statics", "2026-09-25", None, "Statics.docx"), ("Statics", "2026-09-26 20.10", "Statics-20260926_201000-Meeting Recording.mp4", None)], []),
    "zoom-another-week-without-sound": ({"Statics/GMT20260925-181000_Recording.m4a": None, "Statics/GMT20260925-181000_Recording.transcript.vtt": SAY("One."), "Statics/GMT20261002-181500_Recording.transcript.vtt": SAY("Two words.")},
                                        [("Statics", "2026-09-25 14.10", "GMT20260925-181000_Recording.m4a", "GMT20260925-181000_Recording.transcript.vtt"),
                                         ("Statics", "2026-10-02 14.15", None, "GMT20261002-181500_Recording.transcript.vtt")], []),
    "zoom-with-a-course-on-the-sound": ({f"{lead}GMT2026{day}-181000_Recording{e}": t for day in ("0925", "1002") for lead, e, t in (("Statics ", ".m4a", None), ("", ".transcript.vtt", SAY(day)))},
                                        [("Statics", f"2026-{day} 14.10", f"Statics GMT2026{d}-181000_Recording.m4a", f"GMT2026{d}-181000_Recording.transcript.vtt") for day, d in (("09-25", "0925"), ("10-02", "1002"))], []),
    "zoom-and-own-notes": ({"2026-09-25 14.10.33 Statics/audio_only.m4a": None, "2026-09-25 14.10.33 Statics/closed_caption.txt": "14:10:40 Welcome\n", "2026-09-25 14.10.33 Statics/Statics notes.docx": "Bring the model."},
                           [("Statics", "2026-09-25 14.10", "audio_only.m4a", "closed_caption.txt")], []),
    # Another course's notes are no summary of the only recording in Downloads.
    "notes-of-other-courses": ({"Week 3 Statics.m4a": None, "Week 3 Statics.srt": SAY("One."), "Bio notes.txt": "October 3, 2026\nCells divide.", "Chem notes.txt": "Acids."},
                               [("Chem", None, None, "Chem notes.txt"), ("Week 3 Statics", None, "Week 3 Statics.m4a", "Week 3 Statics.srt"), ("Bio", "2026-10-03", None, "Bio notes.txt")], []),
    # Notes without another course's name are this lecture's, and never a second transcript that keeps the first away.
    "just-notes": ({"Statics Week 3/New Recording 5.m4a": None, "Statics Week 3/transcript.txt": TALK("One"), "Statics Week 3/my notes.txt": "Bring the model."},
                   [("New Recording 5", None, "New Recording 5.m4a", "transcript.txt")], []),
    "tutorial-notes": ({"Statics/New Recording 5.m4a": None, "Statics/transcript.txt": TALK("One"), "Statics/Tutorial notes.docx": "Bring the model."},
                       [("New Recording 5", None, "New Recording 5.m4a", "transcript.txt"), ("Tutorial", None, None, "Tutorial notes.docx")], []),
    # A recording cut in two, beside the whole one. The Finder's "Recording 2" alone is a copy.
    "zoom-in-two-parts": ({f"Statics/GMT20260925-181000_Recording{end}": t for end, t in ((".m4a", None), (" 1.m4a", None), (" 2.m4a", None), (".transcript.vtt", SAY("One.")), (" 2_otter_ai.txt", TALK("Two")))},
                          [("1", "2026-09-25 14.10", "GMT20260925-181000_Recording 1.m4a", None), ("2", "2026-09-25 14.10", "GMT20260925-181000_Recording 2.m4a", "GMT20260925-181000_Recording 2_otter_ai.txt"),
                           ("Statics", "2026-09-25 14.10", "GMT20260925-181000_Recording.m4a", "GMT20260925-181000_Recording.transcript.vtt")], []),
    "zoom-and-a-copy": ({f"Statics/GMT20260925-181000_Recording{end}": t for end, t in ((".m4a", None), (" 2.m4a", None), (".transcript.vtt", SAY("One.")))},
                        [("Statics", "2026-09-25 14.10", "GMT20260925-181000_Recording 2.m4a", "GMT20260925-181000_Recording.transcript.vtt")], ["GMT20260925-181000_Recording.m4a"]),
    # Whatever other apps put behind Zoom's name, it is the same meeting.
    **{f"zoom-and-{app}": ({f"Statics/GMT20260925-181000_Recording{end}": t for end, t in ends.items()},
                           [("Statics", "2026-09-25 14.10", f"GMT20260925-181000_Recording{list(ends)[0]}", f"GMT20260925-181000_Recording{list(ends)[1]}")], [])
       for app, ends in {"trimmed": {".cutfile.20260926143022123_1920x1080.mp4": b"x", ".cutfile.20260926143022123.transcript.vtt": SAY("One.")},
                         "two-languages": {".mp4": b"x", ".en.vtt": SAY("One word more."), ".fr.vtt": SAY("Un.")},
                         "otter-and-whisper": {".m4a": None, ".m4a.srt": SAY("One."), "_otter_ai.txt": "Jane Doe  0:01\nWelcome to all.\n"}}.items()},
    "two-formats-of-one-sound": ({"Statics/Recording.m4a": None, "Statics/Recording.mp3": None, "Statics/Recording.srt": SAY("One.")}, [("Statics", None, "Recording.m4a", "Recording.srt")], []),
    "panopto": ({f"Statics L0{n}_default{e}": t for n in "56" for e, t in ((".mp4", b"x"), ("_Captions_English (United States).txt", "Welcome."))},
                [(f"Statics L0{n}_default", None, f"Statics L0{n}_default.mp4", f"Statics L0{n}_default_Captions_English (United States).txt") for n in "56"], []),
    "a-folder-named-by-google": ({"drive-download-20260926T010000Z-001/GMT20260925-181000_Recording.transcript.vtt": SAY("One.")}, [("Recording", "2026-09-25 14.10", None, "GMT20260925-181000_Recording.transcript.vtt")], []),
    "another-copy": ({"Calc_otter_ai.mp3": None, "Calc_otter_ai (1).mp3": None, "Calc_transcript (1).txt": "Calc\nFri, Oct 2, 2026 2:10PM • 50:12\n\nJane Doe  0:01\nTwo.\n",
                      "Calc_transcript (2).txt": "Calc\nFri, Oct 9, 2026 2:10PM • 50:12\n\nJane Doe  0:01\nThree.\n"},
                     [("Calc", None, "Calc_otter_ai.mp3", None), ("Calc (1)", "2026-10-02", "Calc_otter_ai (1).mp3", "Calc_transcript (1).txt"), ("Calc (2)", "2026-10-09", None, "Calc_transcript (2).txt")], []),
    "within-one-minute": ({f"Statics-20260925_1410{s}-Meeting Recording.{e}": t for s in ("00", "42") for e, t in (("mp4", b"x"), ("vtt", SAY(s)))},
                          [("Statics", "2026-09-25 14.10", f"Statics-20260925_1410{s}-Meeting Recording.mp4", f"Statics-20260925_1410{s}-Meeting Recording.vtt") for s in ("00", "42")], []),
    "endings-that-are-names": ({f"{n}.{e}": t for n in ("jane.do", "Fireside chat", "Coffee_chat", "Week 3.wav") for e, t in (("m4a", None), ("txt", "Good evening."))},
                               [(n, None, f"{n}.m4a", f"{n}.txt") for n in ("Coffee_chat", "Fireside chat", "jane.do", "Week 3.wav")], []),
    "written-together": ({f"{n}{e}": t for n in ("Calc", "Phys") for e, t in (("Audio.m4a", None), ("Transcript.txt", "Welcome."))},
                         [("Calc", None, "CalcAudio.m4a", "CalcTranscript.txt"), ("Phys", None, "PhysAudio.m4a", "PhysTranscript.txt")], []),
    "accents-in-two-ways": ({f"{unicodedata.normalize(form, n)}{e}": t for n in ("Économie", "Géométrie") for form, e, t in (("NFC", ".m4a", None), ("NFD", "_transcript.txt", "Bonjour."))},
                            [(n, None, f"{n}.m4a", unicodedata.normalize("NFD", f"{n}_transcript.txt")) for n in ("Géométrie", "Économie")], []),
    "a-video-of-something-else": ({"Recording.m4a": None, "video.mp4": b"x", "Calc.m4a": None, "Calc.mp3": None, "Calc_otter_ai.mp3": None},
                                  [("Calc", None, "Calc.m4a", None), ("export", None, "Recording.m4a", None), ("export (2)", None, "video.mp4", None)], ["Calc_otter_ai.mp3"])}
for name, (content, want, left) in PAIRS.items():
    @case("imports", f"pairs-{name}", args=(content, want, left))
    def pairs(box: Box, content, want, left):
        "A recording gets the transcript with its name, or of its day, and never another lecture's. What belongs to none is shown."
        plan = preview(box, files(box, content))
        same((rows(plan), sorted(u["name"] for u in plan["unmatched"])), (want, left), "the lectures, and what is left out")


def companions(box: Box) -> dict[str, list[str]]:
    """The texts the transcription finds for each recording in the Inbox."""
    code = "import import_transfer as it\nout({p.name: sorted(c.name for c in it.find_companions(p)) for p in Path(sys.argv[1]).iterdir() if it.is_audio(p)})"
    return box.python(code, box.inbox, env=SETTINGS)


@case("imports", "beside-the-one-chosen")
def beside(box: Box):
    "Of the files beside a recording that was chosen, only those with its name are its own, also when it is alone with one other text."
    folder = files(box, {"Week 3 Statics.m4a": None, "Rent.txt": "Paid\nNovember 3, 2026\n\nThank you."})
    same(rows(preview(box, folder / "Week 3 Statics.m4a")), [("Week 3 Statics", None, "Week 3 Statics.m4a", None)], "the recording alone")
    same(rows(preview(box, folder / "Week 3 Statics.m4a", folder / "Rent.txt")), [("Week 3 Statics", "2026-11-03", "Week 3 Statics.m4a", "Rent.txt")], "both chosen")
    folder = files(box, {"GMT20260925-181000_Recording.m4a": None, "GMT20261002-181500_Recording.transcript.vtt": SAY("Another week."), "transcript.txt": TALK("Another")}, "Downloads")
    same([row[3] for row in rows(preview(box, folder / "GMT20260925-181000_Recording.m4a")) if row[2]], [None], "Zoom's recording, chosen without what lies beside it")


@case("imports", "found-again-in-the-inbox")
def found_again(box: Box):
    "Every transcript that lands in the Inbox beside its recording is found there by the transcription, whatever the two are called."
    exports = {"Desktop": {"Recording.m4a": None, "Recording.srt": SAY("One.")}, "Downloads": {"audio_only.m4a": None, "closed_caption.txt": "14:10:40 Welcome\n"},
               "Audio": {"audio_only.m4a": None, "audio_transcript.vtt": SAY("One.")}, "Two": {"Statics-20260925_141000-Meeting Recording (1).mp4": b"x", "Statics.vtt": SAY("One.")},
               "Three": {"Calc.m4a": None, "Calc.srt": SAY("One."), "Calc.txt": "One.", "Calc_transcript.txt": "One.", "Calc_summary.txt": "About one."}}
    for name, content in exports.items():
        files(box, content, name)
        same([bool(x["transcript"]) for x in bring(box, box.root / name)["landed"]], [True], name)
    # Again, while the first is still there: each copy keeps its own.
    files(box, {"Calc GMT20260925-181000_Recording.m4a": None, "Calc GMT20260925-181000_Recording.transcript.vtt": SAY("One.")}, "Four")
    same([len(bring(box, box.root / "Four")["landed"]) for _ in range(2)], [1, 1], "imported twice")
    # The transcript was downloaded twice, and all of it is imported again.
    files(box, {"Statics GMT20261030-181000_Recording.m4a": None, "Statics GMT20261030-181000_Recording.transcript (1).vtt": SAY("One.")}, "Five")
    same([len(bring(box, box.root / "Five")["landed"]) for _ in range(2)], [1, 1], "imported twice, with another number on the transcript")
    # The same for a copy of Panopto's two files.
    files(box, {f"Statics L05_default{n}{e}": t for n in ("", " (1)") for e, t in ((".mp4", b"x"),)} | {f"Statics L05_default_Captions_English (United States){n}.txt": "Welcome." for n in ("", " (1)")}, "Six")
    same([len(bring(box, box.root / "Six")["landed"]) for _ in range(2)], [2, 2], "imported twice, with a copy")
    # Zoom's recording was downloaded twice and its transcript once.
    for name in ("Statics GMT20261002-181000_Recording", "GMT20261009-181000_Joints"):
        files(box, {f"{name} (1).m4a": None, f"{name}.transcript.vtt": SAY("One.")}, name)
        same([bool(x["transcript"]) for x in bring(box, box.root / name)["landed"]], [True], name)
    files(box, {**{f"GMT20261023-181000_Recording{n}{end}": t for n in ("", " (1)", " (2)") for end, t in ((".m4a", None), ("_otter_ai.txt" if n != " (2)" else ".m4a.srt", SAY(f"One{n}.")))},
                "GMT20261016-181000_Recording (1).m4a": None, "GMT20261016-181000_Recording.transcript.vtt": SAY("One."), "jane.m4a": None, "jane.de.m4a": None, "jane.de.txt": "Guten Tag.", "jane.txt": "Good day."}, "meetings/Inbox")
    found = companions(box)
    same(sorted(c for own in found.values() for c in own), [f for f in box.files(box.inbox) if not f.endswith((".m4a", ".mp4", ".ready"))], "texts that are found, and texts in the Inbox")
    same(min(map(len, found.values())), 1, "texts of the recording that has the fewest")
    same([found[f"GMT20261023-181000_Recording{n}.m4a"] for n in ("", " (1)", " (2)")], [[f"GMT20261023-181000_Recording{end}"] for end in ("_otter_ai.txt", " (1)_otter_ai.txt", " (2).m4a.srt")], "whose is whose")


VOCAB = "limit\nderivative\nintegral\nchain rule\n"


def catalog(box: Box) -> list[str]:
    """The lectures, without the topic that their words can add to the name."""
    return sorted(re.sub(r" – .*(?=\.md$)", "", p.relative_to(box.transcripts).as_posix()) for p in box.transcripts.rglob("*.md"))


@case("imports", "zoom-becomes-lectures")
def zoom_lectures(box: Box):
    "Two Zoom meetings of a course, one of them only captions, become its lectures with their own day and time. The captions say who spoke when, and nothing stays in the Inbox."
    box.json("work/models.json", {"fast": "v2", "accurate": "off"})
    box.write("meetings/Vocab/Statics.txt", VOCAB)
    folder = files(box, {"2026-09-25 14.10.33 Statics/audio1234567890.m4a": None, "2026-09-25 14.10.33 Statics/meeting_saved_closed_caption.txt": CAPTIONS.format("14:10:40", "statics"),
                         "2026-10-02 15.55.05 Statics/meeting_saved_closed_caption.txt": CAPTIONS.format("14:12:00", "week two") + "\n[Ben Li] 14:12:30\nWhy?\n"})
    bring(box, folder)
    box.pipeline(env=SETTINGS)
    same((catalog(box), box.files(box.inbox)), (["Statics/2026-09-25 14.10 Statics.md", "Statics/2026-10-02 14.12 Statics.md"], []), "lectures, and the Inbox")
    turns = load_json(box.transcripts / "Statics/2026-10-02 14.12 Statics.json")["turns"]
    same([(t["start"], t["speaker"], t["text"]) for t in turns], [(0, "Jane Doe", "Welcome to week two."), (30, "Ben Li", "Why?")], "who spoke when")


@case("imports", "zoom-file-in-the-inbox")
def zoom_inbox(box: Box):
    "A cloud recording put into the Inbox by hand is named after when it began on this Mac's clock, not after Zoom's London time."
    box.json("work/models.json", {"fast": "v2", "accurate": "off"})
    box.write("meetings/Vocab/Statics.txt", VOCAB)
    files(box, {"Statics/GMT20260925-181000_Recording.m4a": None, "Statics/GMT20260925-181000_Recording.transcript.vtt": cues((1, 3, "Jane Doe: Welcome."), ids=number)}, "meetings/Inbox")
    box.pipeline(env=SETTINGS)
    same((catalog(box), box.files(box.inbox)), (["Statics/2026-09-25 14.10 Statics.md"], []), "lectures, and the Inbox")


@case("imports", "one-number-for-a-set")
def one_number(box: Box):
    "When only one of a lecture's file names is taken in the Inbox, all of them get the same number, so they still belong together."
    box.write("meetings/Inbox/Calc_transcript.txt", "Jane Doe: Something else.")
    folder = files(box, {"Calc_otter_ai.mp3": None, "Calc_transcript.txt": "Speaker 1  0:01\nLimits.\n", "Calc_summary.txt": "About limits."})
    bring(box, folder)
    same(box.files(box.inbox), sorted(["Calc_transcript.txt", "Calc_otter_ai (2).mp3", "Calc_otter_ai (2).mp3.ready", "Calc_transcript (2).txt", "Calc_summary (2).txt"]), "the Inbox")


def packed(box: Box, folder: Path, name: str = "export.zip") -> Path:
    with zipfile.ZipFile(box.root / name, "w") as z:
        for file in box.files(folder):
            z.write(folder / file, file)
    return box.root / name


@case("imports", "pair-inside-a-zip")
def pair_zip(box: Box):
    "A transcript picked by hand in the preview of a zip is the one imported, although the zip is unpacked again for the import."
    zipped = packed(box, files(box, {"Monday.m4a": None, "Tuesday.m4a": None, "first talk.txt": "Jane Doe: Limits.", "second talk.txt": "Ben Li: Series."}))
    plan = preview(box, zipped)
    same([r[3] for r in rows(plan)], [None, None], "transcripts before one is picked")
    other = next(u["path"] for u in plan["unmatched"] if u["name"] == "second talk.txt")
    report = bring(box, zipped, pairings={"lectures": [{**plan["lectures"][0], "transcript": other}]})
    same([(x["title"], Path(x["transcript"]).read_text() if x["transcript"] else None) for x in report["landed"]], [("Monday", "Ben Li: Series."), ("Tuesday", None)], "what landed")


@case("imports", "zip-by-hand")
def zip_by_hand(box: Box):
    "A zip named on the command line becomes lectures whose recordings are kept, not left in the temporary folder it was unpacked in."
    box.json("work/models.json", {"fast": "v2", "accurate": "off"})
    zipped = packed(box, files(box, {"Monday.m4a": None, "Tuesday.m4a": None, "Talk.srt": cues((1, 3, "Welcome."), head="", comma=",", ids=number)}))
    box.pipeline(zipped, env=SETTINGS)
    same((catalog(box), box.files(box.inbox), box.files(box.meetings / "Processed")), (["Monday.md", "Talk.md", "Tuesday.md"], [], ["Monday.m4a", "Talk.srt", "Tuesday.m4a"]), "lectures, the Inbox, and the originals")
    expect((box.meetings / load_json(box.transcripts / "Monday.json")["audio"]).is_file(), "the recording is not where its transcript says")


@case("imports", "damaged-zip")
def damaged_zip(box: Box):
    "Of a zip with one damaged file the rest is imported, and a zip that cannot be opened is named with the reason."
    zipped = packed(box, files(box, {"Monday.m4a": None, "Tuesday.txt": "Jane Doe: " + "Limits and series. " * 200}))
    raw = bytearray(zipped.read_bytes())
    with zipfile.ZipFile(zipped) as z:
        at = z.getinfo("Tuesday.txt").header_offset
    raw[at + 60:at + 90] = b"\0" * 30
    zipped.write_bytes(raw)
    report = bring(box, zipped, box.write("broken.zip", "not a zip"))
    same([x["title"] for x in report["landed"]], ["Monday"], "what landed")
    same(report["skipped"], [{"title": "export.zip", "why": "could not be opened: it is damaged, so Tuesday.txt could not be read"},
                             {"title": "broken.zip", "why": "could not be opened: it is damaged or not a zip"}], "what did not")


# ---------------------------------------------------------------- imports that fail


def waiting(box: Box, name: str, text: str, **more) -> Path:
    """A transcript without sound that waits in the Inbox."""
    file = box.write(f"meetings/Inbox/{name}.vtt", text)
    return box.json(f"meetings/Inbox/{name}.lectern-import.json", {"title": name, "source": "auto", "transcript": str(file), "summary": None, "extras": [], **more})


@case("imports", "failed")
def failed(box: Box):
    "Imports that fail go to Failed with a notification that says why, once each. What else waits is done, the run ends, and the accurate pass is woken."
    waiting(box, "Empty", "WEBVTT\n")
    waiting(box, "Gone", "WEBVTT\n").with_name("Gone.vtt").unlink()
    box.write("meetings/Inbox/Cut off.lectern-import.json", '{"title": ')
    waiting(box, "Good", cues((1, 3, "Welcome.")))
    done = box.pipeline(env=SETTINGS, timeout=20)
    same((catalog(box), box.files(box.inbox), box.files(box.meetings / "Failed")),
         (["Good.md"], [], [*(f"{name}.lectern-import.json" for name in ("Cut off", "Empty")), "Empty.vtt", "Gone.lectern-import.json"]), "lectures, the Inbox, and Failed")
    same([c["argv"][1] for c in box.calls("osascript")],
         [f'display notification "{name}: {why}" with title "Lecture import failed"' for name, why in (
             ("Cut off", "what Lectern noted for this import cannot be read"), ("Empty", "no words in Empty.vtt"), ("Gone", "Gone.vtt is not there any more"))]
         + ['display notification "Good" with title "Lecture imported"'], "notifications")
    same((done.stdout.count("FAILED"), (box.caches / "meeting-transcriber.status").exists()), (3, True), "failures in the log, and the status file")
    expect(any("kickstart" in c["argv"] for c in box.calls("launchctl")), "the accurate pass was not woken")


@case("imports", "failed-and-kept-there")
def failed_stays(box: Box):
    "A failed import that cannot even be moved to Failed is tried once in a run, not every second."
    waiting(box, "Empty", "WEBVTT\n")
    (box.meetings / "Failed").rmdir() if (box.meetings / "Failed").is_dir() else None
    box.write("meetings/Failed", "a file where the folder should be")
    done = box.pipeline(env=SETTINGS, timeout=20)
    same(done.stdout.count("FAILED text import"), 1, "tries")


@case("imports", "failed-report")
def failed_report(box: Box):
    "What could not be imported is in the report with the reason, and not among what was."
    report = bring(box, files(box, {"Empty.vtt": "WEBVTT\n", "Good.vtt": cues((1, 3, "Welcome."))}))
    same(([x["title"] for x in report["landed"]], report["failed"]), (["Good"], [{"title": "Empty", "why": "no words in Empty.vtt", "moved": True}]), "landed and failed")


@case("imports", "one-that-cannot-be-read")
def locked(box: Box):
    "A file that may not be read is named, and costs neither the rest of the export nor the recording it belongs to."
    folder = files(box, {"Monday.m4a": None, "Monday.srt": SAY("One."), "Talk.srt": SAY("Two."), "Tuesday.m4a": None})
    (folder / "Talk.srt").chmod(0), (folder / "Monday.srt").chmod(0)
    plan = preview(box, folder)
    same((rows(plan), [(u["name"], u["why"]) for u in plan["unmatched"]]),
         ([("Monday", None, "Monday.m4a", None), ("Tuesday", None, "Tuesday.m4a", None)], [(n, "it cannot be read: Permission denied") for n in ("Monday.srt", "Talk.srt")]), "the preview")
    same([x["title"] for x in bring(box, folder)["landed"]], ["Monday", "Tuesday"], "what landed")


@case("imports", "inbox-that-cannot-be-written")
def full_inbox(box: Box):
    "Where a lecture cannot be copied into the Inbox, the report says so, and no half of it stays there."
    folder = files(box, {"Monday.m4a": None, "Monday.srt": SAY("One.")})
    box.inbox.mkdir(parents=True, exist_ok=True)
    box.inbox.chmod(0o555)
    try:
        report = bring(box, folder)
    finally:
        box.inbox.chmod(0o755)
    same((report["landed"], report["failed"], box.files(box.inbox)), ([], [{"title": "Monday", "why": "could not be copied into the Inbox: Permission denied"}], []), "landed, failed, and the Inbox")


@case("imports", "inbox-on-a-disk-that-is-gone")
def no_inbox(box: Box):
    "When the Meetings folder can't be made, because its disk is not there, the report says so."
    folder = files(box, {"Monday.m4a": None})
    (box.root / "disk").mkdir(mode=0o555)
    report = bring(box, folder, MEETINGS_DIR=str(box.root / "disk/Meetings"))
    same((report["landed"], report["failed"]), ([], [{"title": "Monday", "why": "could not be copied into the Inbox: Permission denied"}]), "landed, and failed")


@case("imports", "long-names")
def long_names(box: Box):
    "A file whose name is nearly as long as macOS allows is imported under a shorter one, with its transcript."
    one, two = "Statics" + " and more" * 26, "Dynamics" + " and more" * 26   # 241 letters
    report = bring(box, files(box, {f"{one}.m4a": None, f"{one}.srt": SAY("One."), f"{two}.srt": SAY("Two.")}))
    same((len(report["landed"]), report["failed"]), (2, []), "how many landed, and failed")
    same(companions(box), {Path(row["audio"]).name: [Path(row["transcript"]).name] for row in report["landed"] if row["audio"]}, "what is found beside the recording")


@case("imports", "slides-are-no-transcript")
def own_slides(box: Box):
    "The deck Lectern keeps beside a recording is not taken for its transcript, also when Zoom named the recording."
    stem = "GMT20260925-181000_Recording"
    box.write(f"meetings/Inbox/{stem}.m4a", "x")
    for kind in ("slides", "slot", "marks", "capture"):
        box.json(f"meetings/Inbox/{stem}.{kind}.json", {})
    box.write(f"meetings/Inbox/{stem}.transcript.vtt", SAY("One."))
    same(companions(box), {f"{stem}.m4a": [f"{stem}.transcript.vtt"]}, "what is found beside the recording")


@case("imports", "locked-zip")
def locked_zip(box: Box):
    "A zip with a password is named with that reason."
    zipped = packed(box, files(box, {"Talk.srt": SAY("One.")}))
    raw = bytearray(zipped.read_bytes())
    raw[raw.index(b"PK\x03\x04") + 6] |= 1
    raw[raw.index(b"PK\x01\x02") + 8] |= 1
    zipped.write_bytes(raw)
    same(bring(box, zipped)["skipped"], [{"title": "export.zip", "why": "could not be opened: it is locked with a password"}], "what was skipped")


@case("imports", "failed-recording-with-its-transcript")
def failed_recording(box: Box):
    "When a recording fails, its transcript goes to Failed with it under the same number, so both can be put back together."
    box.write("meetings/Failed/Monday.m4a", "an older one")
    bring(box, files(box, {"Monday.m4a": b"not a sound", "Monday.srt": SAY("One.")}))
    box.pipeline(env=SETTINGS)
    same((box.files(box.inbox), box.files(box.meetings / "Failed")), ([], ["Monday (2).m4a", "Monday (2).m4a.ready", "Monday (2).srt", "Monday.m4a"]), "the Inbox, and Failed")


@case("imports", "put-back-without-its-transcript")
def put_back_alone(box: Box):
    "Its transcript follows a failed recording that is put back in the Inbox alone. The files of another import that failed stay in Failed."
    box.json("work/models.json", {"fast": "v2", "accurate": "off"})
    models_here(box)
    box.plan("fluidaudiocli", {"fail": {"transcribe": "out of memory"}})
    bring(box, files(box, {"Monday.m4a": None, "Monday.srt": SAY("One.")}))
    box.pipeline(env=SETTINGS)
    failed = box.meetings / "Failed"
    other = [box.write(f"meetings/Failed/{name}", "Of another import.") for name in ("Monday_transcript.txt", "Monday_summary (2).txt")]
    note = box.json("meetings/Failed/Monday.lectern-import.json", {"title": "Monday", "transcript": str(box.inbox / other[0].name), "summary": str(box.inbox / "Monday_summary.txt")})
    box.plan("fluidaudiocli", {"text": "Limits first."})
    (failed / "Monday.m4a").rename(box.inbox / "Monday.m4a")
    box.pipeline(env=SETTINGS)
    same((catalog(box), box.files(box.inbox), box.files(failed)), (["Monday.md"], [], sorted(f.name for f in (*other, note))), "lectures, the Inbox, and Failed")
    expect("One." in (box.transcripts / "Monday.import.txt").read_text(), "the lecture came without the other app's words")


@case("imports", "failed-recordings-with-one-title")
def one_title(box: Box):
    "Two recordings with one title fail, each with its transcript. Put back alone, each gets its own, and another recording with that title gets neither."
    box.json("work/models.json", {"fast": "v2", "accurate": "off"})
    models_here(box)
    box.plan("fluidaudiocli", {"fail": {"transcribe": "out of memory"}})
    for sound, said in (("Monday.wav", "One."), ("Monday.m4a", "Two.")):
        bring(box, files(box, {sound: None, "Monday.srt": SAY(said)}, folder=said))
        box.json(f"meetings/Inbox/{Path(sound).stem}.marks.json", {"marks": [{"t": 1, "label": said}]})
        box.pipeline(env=SETTINGS)
    failed = box.meetings / "Failed"
    before = box.files(failed)
    same([sum(f.endswith(end) for f in before) for end in (".wav", ".m4a", ".srt", ".marks.json")], [1, 1, 2, 2], f"in Failed: {before}")
    box.plan("fluidaudiocli", {"text": "Limits first."})
    tone(box.inbox / "Monday.mp3", 3)
    box.pipeline(env=SETTINGS)
    same((catalog(box), box.files(box.transcripts, )), (["Monday.md"], ["Monday.json", "Monday.md", "Monday.srt", "index.json"]), "a third recording with that title")
    same(box.files(failed), before, "Failed after it")
    for end, said in ((".m4a", "Two."), (".wav", "One.")):
        sound, = failed.glob(f"*{end}")
        sound.rename(box.inbox / sound.name)
        old = set(box.transcripts.glob("*.import.txt"))
        box.pipeline(env=SETTINGS)
        new, = set(box.transcripts.glob("*.import.txt")) - old
        expect(said in new.read_text(), f"{sound.name} came back with {new.read_text()}")
    same(box.files(failed), [], "Failed at the end")


@case("imports", "failed-beside-an-older-transcript")
def beside_older(box: Box):
    "A recording from Zoom fails with its captions while the captions of another copy of it are in Failed. Put back alone it gets its own."
    zoom, failed = "GMT20260925-181000_Recording", box.meetings / "Failed"
    box.json("work/models.json", {"fast": "v2", "accurate": "off"})
    models_here(box)
    box.plan("fluidaudiocli", {"fail": {"transcribe": "out of memory"}})
    box.write(f"meetings/Failed/{zoom}.transcript.vtt", SAY("Of the older copy."))
    box.json(f"meetings/Failed/{zoom}.lectern-import.json", {"title": None, "transcript": str(box.inbox / f"{zoom}.transcript.vtt"), "summary": None})
    before = box.files(failed)
    tone(box.inbox / f"{zoom}.m4a", 3)
    box.write(f"meetings/Inbox/{zoom}.transcript.vtt", SAY("Its own."))
    box.pipeline(env=SETTINGS)
    same(len(box.files(failed)), 4, f"files in Failed: {box.files(failed)}")
    box.plan("fluidaudiocli", {"text": "Limits first."})
    sound, = failed.glob("*.m4a")
    sound.rename(box.inbox / sound.name)
    box.pipeline(env=SETTINGS)
    same((len(catalog(box)), box.files(failed)), (1, before), "lectures, and what stays in Failed")
    words, = box.transcripts.glob("*.import.txt")
    expect("Its own." in words.read_text(), words.read_text())


@case("imports", "app-quit-meanwhile")
def app_quit(box: Box):
    "Lectern is quit while an import runs, so that nobody reads what it says any more. The import goes on, and nothing fails."
    export = files(box, {f"Talk {n}.srt": SAY(f"Talk {n}.") for n in (1, 2, 3)})
    box.python("""import transcribe_meetings as t
unread, said = os.pipe()
os.close(unread)
os.dup2(said, 1), os.dup2(said, 2)
sys.argv[0] = "transcribe_meetings.py"
t.main()""", "--import-inbox", export, env=SETTINGS, ok=None)
    same((catalog(box), box.files(box.inbox), box.files(box.meetings / "Failed")), (["Talk 1.md", "Talk 2.md", "Talk 3.md"], [], []), "lectures, the Inbox, and Failed")


@case("imports", "one-name-in-two-folders")
def one_name(box: Box):
    "Transcripts with one name and different endings, each in its folder, are all made into lectures."
    report = bring(box, files(box, {"Week 1/Talk.srt": SAY("One."), "Week 2/Talk.vtt": SAY("Two.")}))
    same((len(report["landed"]), len(box.files(box.inbox)), len(catalog(box))), (2, 0, 2), "how many landed, files left in the Inbox, and lectures")


@case("imports", "a-date-in-the-transcripts-name")
def date_in_name(box: Box):
    "The day that only the transcript's name says is kept when it is named after its recording."
    report = bring(box, files(box, {"Recording.m4a": None, "Statics 2026-09-25.docx": "Welcome."}))
    same([Path(row["audio"]).name[:10] for row in report["landed"]], ["2026-09-25"], "how the recording's name begins")


@case("imports", "locked-in-the-finder")
def locked_file(box: Box):
    "A file that is locked in the Finder is imported like any other, and its copy in the Inbox is not locked."
    box.json("work/models.json", {"fast": "v2", "accurate": "off"})
    folder = files(box, {"A.m4a": None, "A.vtt": SAY("One."), "Talk.vtt": SAY("One.")})
    for file in folder.iterdir():
        os.chflags(file, stat.UF_IMMUTABLE)
    try:
        report = bring(box, folder)
        box.pipeline(env=SETTINGS)
    finally:
        for file in folder.iterdir():
            os.chflags(file, 0)
    same((report["failed"], box.files(box.inbox), catalog(box)), ([], [], ["A.md", "Talk.md"]), "failed, the Inbox, and the lectures")


@case("imports", "by-hand-with-its-transcript")
def by_hand(box: Box):
    "A recording and its transcript named in one command are one lecture, in either order, and one that cannot be copied does not stop the others."
    box.json("work/models.json", {"fast": "v2", "accurate": "off"})
    folder = files(box, {"Week 3.m4a": None, "Week 3.en.vtt": SAY("One."), "Week 4.m4a": None, "Week 4_transcript.vtt": SAY("Two.")})
    box.pipeline(folder / "Week 3.m4a", folder / "Week 3.en.vtt", folder / "Week 4_transcript.vtt", folder / "Week 4.m4a", env=SETTINGS)
    same((catalog(box), [c["argv"][-1] for c in box.calls("osascript") if "failed" in c["argv"][-1]]), (["Week 3.md", "Week 4.md"], []), "the lectures, and what failed")
    zoom = files(box, {f"2026-09-{day} 14.10.33 Statics/audio_only.m4a": None for day in (24, 25, 26)}, "Zoom")
    (zoom / "2026-09-25 14.10.33 Statics/audio_only.m4a").chmod(0)
    said = box.pipeline(zoom, env=SETTINGS).stdout
    same(catalog(box), ["2026-09-24 14.10 Statics.md", "2026-09-26 14.10 Statics.md", "Week 3.md", "Week 4.md"], "the lectures of the two others")
    expect("FAILED Statics: could not be copied into the Inbox: Permission denied" in said, said)


@case("imports", "one-picked-by-hand")
def picked(box: Box):
    "The transcript picked in the preview is the one that is used, also when the recording has others with its name; a lecture it was before is left out."
    folder = files(box, {"Calc.m4a": None, "Calc.srt": SAY("Old."), "Calc.vtt": SAY("Older."), "B/Calc.txt": TALK("Right"), "Talk.srt": SAY("Another.")})
    plan = preview(box, folder)
    row = next(x for x in plan["lectures"] if x["title"] == "Calc")
    code = "import import_transfer as it\n[p] = [p for p in Path(sys.argv[1]).iterdir() if it.is_audio(p)]\nout(it.read_companions(it.find_companions(p)).transcript)"
    for other, words, left in ((folder / "B/Calc.txt", TALK("Right"), ["Talk"]), (folder / "Talk.srt", "Jane Doe: Another.", []), (None, None, ["Talk"])):
        for file in box.inbox.iterdir():
            file.unlink()
        report = bring(box, folder, pairings={"lectures": [{"id": row["id"], "transcript": other and str(other)}]})
        same(box.python(code, box.inbox, env=SETTINGS), words, f"the words beside the recording, with {other and other.name}")
        same([x["title"] for x in report["landed"] + report["failed"] if x["title"] != "Calc"], left, "the other lectures")
    # A recording without a name of its own: the day of the transcript that was found goes with it, and the picked one's comes.
    dated = files(box, {"Statics/Recording.m4a": None, "Statics/Statics.docx": "Statics\nSeptember 18, 2026\nWelcome.", "Right/week 2.txt": "Statics\nSeptember 25, 2026\n\nToday: joints."}, "Dated")
    row = next(x for x in preview(box, dated)["lectures"] if x["audio"])
    for other, name in (("", "2026-09-18 Statics.m4a"), (dated / "Right/week 2.txt", "2026-09-25 Statics.m4a"), (None, "Statics.m4a")):
        for file in box.inbox.iterdir():
            file.unlink()
        bring(box, dated / "Statics", dated / "Right", pairings={"lectures": [{"id": row["id"]} if other == "" else {"id": row["id"], "transcript": other and str(other)}]})
        same([f for f in box.files(box.inbox) if f.endswith(".m4a")], [name], f"the recording, with {other or 'none' if other != '' else 'the one that was found'}")
    # A second transcript that is much shorter counts as the summary. It is not taken instead of the one that was picked.
    short = files(box, {"Limits.m4a": None, "Limits.vtt": SAY("Old. " * 40), "Limits.srt": SAY("Short."), "right words.txt": TALK("Right")}, "Short")
    row = next(x for x in preview(box, short)["lectures"] if x["title"] == "Limits")
    for file in box.inbox.iterdir():
        file.unlink()
    bring(box, short, pairings={"lectures": [{"id": row["id"], "transcript": str(short / "right words.txt")}]})
    same(box.python(code, box.inbox, env=SETTINGS), TALK("Right"), "the words beside the recording, with a short second transcript")


@case("imports", "picked-in-another-zip")
def picked_zip(box: Box):
    "A transcript picked from one of two zips is found again when the export is chosen in another order."
    zips = [packed(box, files(box, {f"{n}.m4a": None, f"{n} words.txt": TALK(n), "more.txt": "x"}, n), f"{n}.zip") for n in ("Limits", "Series")]
    plan = preview(box, zips[1])
    words = next(u["path"] for u in plan["unmatched"] if u["name"] == "Series words.txt")
    report = bring(box, *zips, pairings={"lectures": [{"id": plan["lectures"][0]["id"], "transcript": words}]})
    same([(x["title"], x["transcript"] and Path(x["transcript"]).read_text()) for x in report["landed"]], [("Limits", None), ("Series", TALK("Series"))], "what landed")


@case("imports", "long-paragraphs-and-no-name")
def shapes(box: Box):
    "Among named speakers one without a name is Unknown Speaker, and a paragraph of many minutes is divided, its words marked as placed by guess."
    long = "This sentence has exactly eight words in it. " * 120
    bring(box, files(box, {"Talk.vtt": cues((1, 4, "<v Jane Doe>Welcome.</v>"), (5, 6, "<v >Thanks.</v>")), "Essay_transcript.txt": f"Jane Doe: {long}\n\nBen Li: Why?\n"}))
    turns = load_json(box.transcripts / "Talk.json")["turns"]
    same([(t["speaker"], t["text"]) for t in turns], [("Jane Doe", "Welcome."), ("Unknown Speaker", "Thanks.")], "who spoke")
    turns = load_json(box.transcripts / "Essay.json")["turns"]
    same((" ".join(t["text"] for t in turns), {t["speaker"] for t in turns}), (f"{long}Why?", {"Jane Doe", "Ben Li"}), "all of the words")
    expect(len(turns) > 3 and all(w.get("guessed") for t in turns for w in t.get("words") or []), f"{len(turns)} paragraphs, or words that look heard")


@case("imports", "while-a-recording-is-made")
def same_name_meanwhile(box: Box):
    "A lecture that is imported while a recording of the same name is transcribed keeps its words: the recording's is saved under the next number."
    box.json("work/models.json", {"fast": "v2", "accurate": "off"})
    files(box, {"Talk.m4a": None}, "meetings/Inbox")
    code = """
import transcribe_meetings as t
found = t.assign_speakers
def meanwhile(*a, **k):
    (t.TRANSCRIPTS / "Talk.md").write_text("imported")
    return found(*a, **k)
t.assign_speakers = meanwhile
t.process_file(t.INBOX / "Talk.m4a")
out(sorted(p.name for p in t.TRANSCRIPTS.glob("*.md")))
"""
    same(box.python(code, env={**SETTINGS, "ASR_MODEL": "v2"}), ["Talk (2).md", "Talk.md"], "the lectures")
    same((box.transcripts / "Talk.md").read_text(), "imported", "the imported one")


@case("imports", "a-number-that-is-no-time")
def course_number(box: Box):
    "A course's number after the date in a name is not taken for a time of day."
    bring(box, files(box, {"2026-10-05 18.65 Statistics.srt": SAY("Hello.")}))
    same(catalog(box), ["2026-10-05 18.65 Statistics.md"], "the lecture")


@case("imports", "two-at-once")
def two_at_once(box: Box):
    "The app and its agent both look for waiting imports. One that the other has is left to it."
    job = waiting(box, "Talk", cues((1, 3, "Welcome.")))
    said = box.python("""
import fcntl, subprocess
held = open(sys.argv[1])
fcntl.flock(held, fcntl.LOCK_EX)
out(subprocess.run(sys.argv[2:], capture_output=True, text=True, timeout=20).returncode)
""", job, RUN.python, PIPELINE, env=SETTINGS)
    same((said, catalog(box), box.files(box.inbox)), (0, [], ["Talk.lectern-import.json", "Talk.vtt"]), "exit code, lectures, and the Inbox while the other has it")
    box.pipeline(env=SETTINGS)
    same((catalog(box), box.files(box.inbox)), (["Talk.md"], []), "lectures, and the Inbox afterwards")


@case("imports", "word-files-at-once")
def word_files_at_once(box: Box):
    "Several Word files are converted at the same time, each keeps its own words, and one that can't be read takes no other with it."
    export = files(box, {f"Week {n}.docx": "x" for n in range(6)} | {"notes.txt": "Week 1: nothing"})
    said = box.python("""
import threading, types
import import_transfer as it
running, together = [], threading.Event()
def convert(cmd, **_):   # goes on when a second one has been started meanwhile
    name = Path(cmd[-1]).stem
    running.append(name)
    if len(running) > 1:
        together.set()
    if not together.wait(20):
        raise SystemExit("one after the other")
    if name == "Week 3":
        raise PermissionError(13, "Permission denied")
    return types.SimpleNamespace(stdout=b"" if name == "Week 5" else f"Jane Doe: This is {name}.\\n\\nBen Li: Yes.\\n".encode())
it.subprocess = types.SimpleNamespace(run=convert)
paths = sorted(Path(sys.argv[1]).iterdir())
it._read_ahead(paths)
kept = sorted(Path(path).name for path, *_ in it._read)
def alone(cmd, **_):
    if "Week 3" in cmd[-1]:
        raise PermissionError(13, "Permission denied")
    return types.SimpleNamespace(stdout=b"")
it.subprocess = types.SimpleNamespace(run=alone)
plan = it.preview([Path(sys.argv[1])])
out([kept, [(x["title"], it.doc_text(Path(x["transcript"]))) for x in plan["lectures"]], [(x["name"], x.get("why")) for x in plan["unmatched"]]])
""", export)
    weeks = [0, 1, 2, 4]
    same(said, [[f"Week {n}.docx" for n in weeks], [[f"Week {n}", f"Jane Doe: This is Week {n}.\n\nBen Li: Yes.\n"] for n in weeks] + [["Week 5", ""]],
                [["Week 3.docx", "it cannot be read: Permission denied"], ["notes.txt", None]]], "what was read at once, the lectures, and the rest")


@case("imports", "many-to-pair")
def many_to_pair(box: Box):
    "The work for each lecture does not grow with their number: twice as many take about twice the work, in the preview and with a full Inbox."
    box.draft_model = False   # nothing is transcribed here
    said = box.python("""
import import_transfer as it
count = {}
def counted(name):
    was = getattr(it, name)
    def call(*a, **k):
        count[name] = count.get(name, 0) + 1
        return was(*a, **k)
    setattr(it, name, call)
counted("sort_out"), counted("split_title")
answer = []
for many in (30, 60):
    export, inbox = Path(sys.argv[1]) / f"export {many}", Path(sys.argv[1]) / f"Inbox {many}"
    export.mkdir(), inbox.mkdir()
    for n in range(many):   # Teams puts the start into the recording's name alone
        (export / f"Statics {n}-20260925_141000-Meeting Recording.mp4").write_bytes(b"x")
        (export / f"Statics {n}.vtt").write_text(f"WEBVTT\\n\\n00:00:01.000 --> 00:00:04.000\\n<v Jane Doe>This is {n}.</v>\\n")
        (inbox / f"Statics {n}-20260925_141000-Meeting Recording.mp4").write_bytes(b"another")
    count.clear()
    report = it.import_to_inbox([export], inbox)
    pairs = [(Path(x["audio"]).name, Path(x["transcript"]).read_text().split("This is ")[1].split(".")[0]) for x in report["landed"]]
    answer.append([dict(count), sorted(pairs) == sorted((f"Statics {n}-20260925_141000-Meeting Recording (2).mp4", str(n)) for n in range(many)), len(list(inbox.iterdir()))])
out(answer)
""", box.root)
    same([x[1:] for x in said], [[True, 30 + 3 * 30], [True, 60 + 3 * 60]], "each recording with its transcript under the next number, and the files in the Inbox")
    for what in ("sort_out", "split_title"):
        few, many = (x[0][what] for x in said)
        expect(many < 2.5 * few, f"{what} was called {few} times for 30 lectures and {many} times for 60")
