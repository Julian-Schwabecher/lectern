"""Classes in another language: what the models are asked for, what is left out, and what happens when a class's language changes."""
from __future__ import annotations

import json
import re
from pathlib import Path

from bed import Box, case, expect, load_json, same, tone
from suites import remote
from suites.fastpass import CALC, cohere_ready, drop, go, heard, lecture, models_here, say, spoken, tree
from suites.nightly import COHERE, NIGHT, night
from suites.ui import click_through, library, passed

FRENCH = "@language: fr\nintégrale\n"
SETS = load_json(Path(__file__).resolve().parents[3] / "engine/models.json")["languages"]
PARAKEET, QWEN = SETS["parakeet"], SETS["qwen"]
REC = "2026-11-04 14.10 Analyse"
SAID = "Bonjour à tous. Est-ce que x squared existe ? Oui, bien sûr."
NOTE = "- Language: French\n"


def asked(box: Box) -> list[str]:
    """The language of each time the speech model was started."""
    return [args[args.index("--language") + 1] for args in heard(box, "cohere-transcribe")]


def reason(box: Box) -> str:
    said = (box.caches / "meeting-transcriber.status").read_text().splitlines()
    return next((line[8:] for line in said if line.startswith("blocked ")), "")


def ultra_here(box: Box) -> None:
    """Files with the names of Parakeet Ultra. Without them the pipeline would download them."""
    box.put_fluid_model("parakeet-ultra", ("Preprocessor", "Encoder", "Decoder", "JointDecisionv3"), ("parakeet_vocab.json",))


@case("language", "draft-in-french")
def in_french(box: Box):
    "A class with a language gets its draft in it. The JSON and the page say so, every speaker stays, and no formula is made of the words. An English class is as it always was."
    cohere_ready(box)
    box.plan("fluidaudiocli", {"text": "The limit of x squared.", "in": {"fr": {"text": SAID, "segments": [["1", 0, 8], ["2", 8, 9], ["1", 9, 24]]}}})
    drop(box, f"{REC}.m4a", 24)
    drop(box, "2026-11-04 10.10 Calculus.m4a")
    go(box, fast="cohere-nano", accurate="cohere2", classes={"Analyse": FRENCH, "Calculus": CALC})
    same(asked(box), ["en", "fr"], "what the model was asked for")
    data, english = lecture(box, f"Analyse/{REC}"), lecture(box, "Calculus/2026-11-04 10.10 Calculus")
    same((data["language"], data["status"], "math_version" in data, "all_turns" in data), ("fr", "draft", False, False), "the French JSON")
    same(spoken(data), SAID, "the text")
    expect(NOTE in (box.transcripts / f"Analyse/{REC}.md").read_text(), "the page doesn't say the language")
    same(("language" in english, "math_version" in english), (False, True), "the English JSON")
    expect("Language" not in (box.transcripts / "Calculus/2026-11-04 10.10 Calculus.md").read_text(), "the English page has a line more")
    same([entry.get("language") for entry in load_json(box.transcripts / "index.json")["lectures"]], ["fr", None], "the catalogue")


@case("language", "draft-in-japanese")
def in_japanese(box: Box):
    "Japanese has no spaces: the text has none between its letters, each letter has its time, and English words in it stay whole."
    cohere_ready(box)
    box.plan("fluidaudiocli", {"text": "今日はdeep learningです。次へ。", "words": [["今日", 0, 1], ["は", 1, 1.5], ["de", 1.5, 1.7], ["ep", 1.7, 2],
                                                                    ["learning", 2, 3], ["です", 3, 3.4], ["。", 3.4, 3.5], ["次", 4, 4.5], ["へ。", 4.5, 5]]})
    drop(box, f"{REC}.m4a", 6)
    go(box, fast="cohere-nano", accurate="cohere2", classes={"Analyse": "@language: Japanese\n深層学習: deep learning\n次: 次へ\n"})
    data = lecture(box, f"Analyse/{REC}")
    same(spoken(data), "今日は深層学習です。次。", "the text, with the word list's own spelling")
    same([w["text"] for w in data["turns"][0]["words"]], ["今", "日", "は", "深", "層", "学", "習", "で", "す。", "次。"], "the words")
    same([w["start"] for w in data["turns"][0]["words"]][:3], [0, 0.5, 1], "their times")
    same((box.transcripts / f"Analyse/{REC}.srt").read_text().splitlines()[2], "Speaker 1: 今日は深層学習です。", "the subtitle")


@case("language", "parakeet")
def parakeet(box: Box):
    "Parakeet is told the language too, and gets no list of words to listen for, because the model that does that is English. The list's own corrections still apply."
    models_here(box)
    ultra_here(box)
    box.plan("fluidaudiocli", {"text": "Сегодня пределы и интеграл."})
    drop(box, f"{REC}.m4a", 4)
    go(box, fast="ultra", accurate="qwen17-8bit", classes={"Analyse": "@language: ru\nпредел: пределы\n"})
    (args,) = heard(box, "transcribe")
    same((args[args.index("--language") + 1], "--custom-vocab" in args), ("ru", False), "the options")
    same(spoken(lecture(box, f"Analyse/{REC}")), "Сегодня предел и интеграл.", "the text")


@case("language", "model-does-not-know-it")
def unknown(box: Box):
    "A recording whose language the draft model does not know waits in the Inbox, and the app says why. The others are transcribed, and it follows as soon as a model knows it."
    cohere_ready(box)
    models_here(box)
    box.plan("fluidaudiocli", {"text": SAID})
    drop(box, f"{REC}.m4a")
    drop(box, "2026-11-04 10.10 Calculus.m4a")
    classes = {"Analyse": FRENCH, "Calculus": CALC}
    go(box, fast="v2", classes=classes)
    same([f for f in tree(box) if f.endswith((".m4a", ".md"))],
         [f"Inbox/{REC}.m4a", "Processed/Calculus/2026-11-04 10.10 Calculus.m4a", "Transcripts/Calculus/2026-11-04 10.10 Calculus.md"], "the Meetings folder")
    expect(re.fullmatch(r".+ does not know French, so recordings of Analyse wait in the Inbox\. Choose another draft model in Settings → Models\.", reason(box)), reason(box))
    go(box, fast="cohere-nano", classes=classes)
    same((lecture(box, f"Analyse/{REC}")["language"], reason(box)), ("fr", ""), "with a model that knows it")


@case("language", "class-known-by-its-words")
def by_words(box: Box):
    "A recording without a class is heard in English. When its words belong to a class in another language it is heard again in that one, and a run that was stopped in between does not start over."
    cohere_ready(box)
    words = [f"terme{i}" for i in range(12)]
    box.plan("fluidaudiocli", {"text": " ".join(words), "in": {"fr": {"text": SAID}}})
    drop(box, "2026-11-04 14.10 Meeting.m4a")
    classes = {"Analyse": "@language: fr\n" + "\n".join(words), "Calculus": CALC}
    box.plan("fluidaudiocli", {"text": " ".join(words), "in": {"fr": {"text": SAID, "fail": {"cohere-transcribe": "stopped", "process": "stopped"}}}})
    go(box, fast="cohere-nano", classes=classes, ok=None)
    same(asked(box)[:2], ["en", "fr"], "the first run")
    failed = box.meetings / "Failed/2026-11-04 14.10 Meeting.m4a"
    if failed.exists():
        failed.rename(box.inbox / failed.name)
    before = len(asked(box))
    box.plan("fluidaudiocli", {"text": " ".join(words), "in": {"fr": {"text": SAID}}})
    go(box, fast="cohere-nano", classes=classes)
    expect(set(asked(box)[before:]) <= {"en", "fr"} and asked(box)[-1] == "fr", f"the second run asked for {asked(box)[before:]}")
    (data,) = [load_json(f) for f in (box.transcripts / "Analyse").glob("*.json")]
    same((data["language"], spoken(data)), ("fr", SAID), "the lecture")


@case("language", "every-class-is-french")
def all_french(box: Box):
    "Where every class is in one language, a recording without a class is heard in it as well, once."
    cohere_ready(box)
    box.plan("fluidaudiocli", {"text": SAID})
    drop(box, "2026-11-04 14.10 Meeting.m4a")
    go(box, fast="cohere-nano", classes={"Analyse": FRENCH, "Chimie": "@language: fr\n"})
    same(asked(box), ["fr"], "what the model was asked for")
    (data,) = [load_json(f) for f in box.transcripts.glob("2026*.json")]
    same((data["class"], data["language"]), (None, "fr"), "the lecture")


@case("language", "class-changes-language")
def changes(box: Box):
    "A draft in the old language is made again in the new one, with its name and its old files kept. A finished transcript stays, until --in-language is asked for its class."
    cohere_ready(box)
    box.plan("fluidaudiocli", {"text": "Bone jaw a two.", "in": {"fr": {"text": SAID}}})
    first, second = f"{REC}.m4a", "2026-11-05 14.10 Analyse.m4a"
    drop(box, first)
    go(box, fast="cohere-nano", accurate="cohere2", classes={"Analyse": "intégrale\n"})
    night(box)
    drop(box, second)
    go(box, fast="cohere-nano", accurate="cohere2", classes={"Analyse": "intégrale\n"})
    finished, waiting = (box.transcripts / f"Analyse/{Path(name).stem}.json" for name in (first, second))
    same((load_json(finished)["status"], load_json(waiting)["status"]), ("accurate", "draft"), "before")
    old, stays = waiting.read_bytes(), finished.read_bytes()

    box.write("meetings/Vocab/Analyse.txt", FRENCH)
    said = night(box).stdout
    expect("it was heard in English, and Analyse is in French now" in said, said)
    same(waiting.read_bytes() == old, True, "the accurate pass left the draft alone")
    go(box, fast="cohere-nano", accurate="cohere2", classes={"Analyse": FRENCH})
    data = load_json(waiting)
    same((data["language"], data["status"], spoken(data), data["id"]), ("fr", "draft", SAID, json.loads(old)["id"]), "the draft")
    same((box.meetings / f"Replaced/language/Analyse/{waiting.name}").read_bytes() == old, True, "the old draft is kept")
    same(finished.read_bytes() == stays, True, "the finished one stays")

    dry = box.pipeline("--in-language", "analyse", "--dry-run", env=NIGHT).stdout
    expect("1 lecture(s) of Analyse would be heard again in French" in dry and finished.read_bytes() == stays, dry)
    box.pipeline("--in-language", "analyse", env=NIGHT)
    data = load_json(finished)
    same((data["language"], data["status"], spoken(data)), ("fr", "draft", SAID), "the finished one, asked for")
    box.plan("venv-python", {})
    night(box)
    same([(load_json(j)["language"], load_json(j)["status"]) for j in (finished, waiting)], [("fr", "accurate")] * 2, "after the night")


def old_and_new(box: Box, finish: bool = False) -> Path:
    """A French lecture, as a draft or finished. From now on the model would write something else."""
    cohere_ready(box)
    box.plan("fluidaudiocli", {"text": "Bone jaw a two.", "in": {"fr": {"text": SAID}}})
    drop(box, f"{REC}.m4a")
    go(box, fast="cohere-nano", accurate="cohere2", classes={"Analyse": FRENCH, "Calculus": CALC})
    if finish:
        night(box)
    j = box.transcripts / f"Analyse/{REC}.json"
    same((load_json(j)["language"], load_json(j)["status"]), ("fr", "accurate" if finish else "draft"), "before")
    return j


@case("language", "closed-list-keeps-the-draft")
def closed_draft(box: Box):
    "While a word list is there but can't be read, nobody takes its class for English: a French draft stays, and the accurate pass finishes it in French."
    j = old_and_new(box)
    before, times = j.read_bytes(), len(asked(box))
    words = box.meetings / "Vocab/Analyse.txt"
    words.chmod(0)
    try:
        go(box, fast="cohere-nano", accurate="cohere2", classes={})
        same((j.read_bytes() == before, len(asked(box)) - times, (box.meetings / "Replaced").exists()), (True, 0, False), "the draft is as it was, times heard, anything replaced")
        night(box)
        same((load_json(j)["language"], load_json(j)["status"]), ("fr", "accurate"), "after the night")
    finally:
        words.chmod(0o644)


@case("language", "closed-list-holds-a-recording")
def closed_recording(box: Box):
    "A new recording of a class whose word list can't be read waits in the Inbox and the app says why. Other classes go on, also one without a language or without a list. It follows when the list can be read."
    cohere_ready(box)
    box.plan("fluidaudiocli", {"text": "Bone jaw a two.", "in": {"fr": {"text": SAID}}})
    drop(box, f"{REC}.m4a")
    drop(box, "2026-11-04 10.10 Calculus.m4a")
    drop(box, "New class/2026-11-04 12.10 Talk.m4a")
    classes = {"Analyse": FRENCH, "Calculus": CALC}
    for name, text in classes.items():
        box.write(f"meetings/Vocab/{name}.txt", text)
    words = box.meetings / "Vocab/Analyse.txt"
    words.chmod(0)
    try:
        go(box, fast="cohere-nano", classes={})
        same(asked(box), ["en", "en"], "what the model was asked for")
        same([f for f in tree(box) if f.endswith(".m4a")],
             [f"Inbox/{REC}.m4a", "Processed/Calculus/2026-11-04 10.10 Calculus.m4a", "Processed/New class/2026-11-04 12.10 Talk.m4a"], "the recordings")
        same(reason(box), "The word list Vocab/Analyse.txt can't be read just now, and it says which language Analyse is in. Until it can, recordings wait in the Inbox.", "what the app says")
    finally:
        words.chmod(0o644)
    go(box, fast="cohere-nano", classes={})
    same((lecture(box, f"Analyse/{REC}")["language"], reason(box)), ("fr", ""), "with the list back")


@case("language", "closed-list-without-a-class")
def closed_unsorted(box: Box):
    "A recording without a class waits for a closed list only where that list can change its language: not when another class is in English."
    cohere_ready(box)
    box.plan("fluidaudiocli", {"text": "Bone jaw a two.", "in": {"fr": {"text": SAID}}})
    drop(box, "2026-11-04 14.10 Meeting.m4a")
    words = box.write("meetings/Vocab/Analyse.txt", FRENCH)
    words.chmod(0)
    try:
        go(box, fast="cohere-nano", classes={})
        same(asked(box), [], "with no other class")
        go(box, fast="cohere-nano", classes={"Calculus": CALC})
        same(asked(box), ["en"], "beside an English class")
    finally:
        words.chmod(0o644)


@case("language", "closed-list-stops-in-language")
def closed_asked(box: Box):
    "--in-language stops with a message while the class's word list can't be read, and touches nothing. So does its dry run."
    j = old_and_new(box, finish=True)
    before, times = tree(box), len(asked(box))
    text, words = j.read_bytes(), box.meetings / "Vocab/Analyse.txt"
    words.chmod(0)
    try:
        for more in ([], ["--dry-run"]):
            done = box.pipeline("--in-language", "analyse", *more, env=NIGHT, ok=None)
            same((done.returncode, "nothing was heard again. The word list Vocab/Analyse.txt can't be read just now" in done.stdout + done.stderr), (1, True), f"--in-language {more}")
        same((tree(box) == before, j.read_bytes() == text, len(asked(box)) - times), (True, True, 0), "nothing changed, and times heard")
    finally:
        words.chmod(0o644)


@case("language", "accurate-in-french")
def accurate(box: Box):
    "The accurate model is asked for the draft's language, and the finished lecture keeps it. For an English one it is told nothing new."
    cohere_ready(box)
    box.plan("fluidaudiocli", {"text": "The limit.", "in": {"fr": {"text": SAID}}})
    drop(box, f"{REC}.m4a")
    drop(box, "2026-11-04 10.10 Calculus.m4a")
    go(box, fast="cohere-nano", accurate="cohere2", classes={"Analyse": FRENCH, "Calculus": CALC})
    night(box)
    given = [json.loads(c["stdin"]) if isinstance(c.get("stdin"), str) else c.get("stdin") for c in box.calls("venv-python") if "accurate_worker.py" in " ".join(c["argv"])]
    same(sorted(g.get("language", "-") for g in given), ["-", "fr"], "segments.json")
    data = lecture(box, f"Analyse/{REC}")
    same((data["language"], data["status"], data["model"], "all_turns" in data, "math_version" in data), ("fr", "accurate", COHERE, False, False), "the JSON")
    same("words a minute" in data["quality"]["why"], False, "the rating goes by what the model could read alone")
    expect(NOTE in (box.transcripts / f"Analyse/{REC}.md").read_text(), "the page doesn't say the language")


@case("language", "accurate-model-does-not-know-it")
def accurate_unknown(box: Box):
    "When only the draft model knows the language the draft is the transcript, and nothing waits. With another accurate model it is done after all."
    models_here(box)
    ultra_here(box)
    cohere_ready(box)
    box.plan("fluidaudiocli", {"text": "Сегодня пределы."})
    drop(box, f"{REC}.m4a")
    classes = {"Analyse": "@language: ru\n"}
    go(box, fast="ultra", accurate="cohere2", classes=classes)
    data = lecture(box, f"Analyse/{REC}")
    same((data["status"], data["ready"]), ("draft-only", True), "the JSON")
    expect("Cohere Transcribe 2.0 does not know Russian, so this is the transcript" in (box.transcripts / f"Analyse/{REC}.md").read_text(), "the page")
    expect("\ndraft " not in (box.caches / "meeting-transcriber.status").read_text(), "it counts as waiting")
    night(box)
    same(lecture(box, f"Analyse/{REC}")["status"], "draft-only", "after a night")
    box.json("work/models.json", {"fast": "ultra", "accurate": "qwen17-8bit"})
    night(box)
    same((lecture(box, f"Analyse/{REC}")["status"], lecture(box, f"Analyse/{REC}")["language"]), ("accurate", "ru"), "with a model that knows it")


@case("language", "on-the-gpu-host")
def on_the_host(box: Box):
    "The host gets the language with the job. A job from before the class changed its language is thrown away."
    ultra_here(box)
    remote.draft(box)
    box.write("meetings/Vocab/Calculus.txt", "@match: Calc\n@language: fr\n")
    box.pipeline(env={**remote.ENV})   # the draft again, in French: v2 does not know it
    remote.night(box)
    same(len(remote.folders(box)), 0, "an English draft of a French class is not sent")
    box.json("work/models.json", {"fast": "ultra", "accurate": "cohere2"})
    box.pipeline(env={**remote.ENV})
    remote.night(box)
    job, = remote.folders(box)
    same(load_json(job / "segments.json")["language"], "fr", "segments.json")
    box.write("meetings/Vocab/Calculus.txt", "@match: Calc\n@language: de\n")
    box.pipeline(env={**remote.ENV})
    remote.gpu(box)
    remote.night(box)
    data = load_json(next((box.transcripts / "Calculus").glob("*.json")))
    same((data["language"], data["status"]), ("de", "draft"), "the French result is not used")


@case("language", "edit-in-japanese")
def edit(box: Box):
    "A corrected Japanese paragraph keeps the times of its other letters."
    cohere_ready(box)
    box.plan("fluidaudiocli", {"text": "今日は雨です。", "words": [["今日", 0, 1], ["は", 1, 2], ["雨", 2, 3], ["です。", 3, 4]]})
    drop(box, f"{REC}.m4a", 5)
    go(box, fast="cohere-nano", classes={"Analyse": "@language: ja\n"})
    j = box.transcripts / f"Analyse/{REC}.json"
    t = load_json(j)["turns"][0]
    change = {"do": "text", "turn": 0, "seen": {"start": t["start"], "end": t["end"], "speaker": t["speaker"], "text": t["text"]}, "text": "今日は雪です。"}
    answer = box.pipeline("--edit", j, stdin=json.dumps(change)).stdout.splitlines()[-1]
    same(json.loads(answer)["ok"], True, answer)
    words = load_json(j)["turns"][0]["words"]
    same([(w["text"], round(w["start"], 1)) for w in words], [("今", 0), ("日", .5), ("は", 1), ("雪", 2), ("で", 3), ("す。", 3.3)], "the words")


@case("language", "app-reads-the-same")
def in_the_app(box: Box):
    "The app reads and writes the word list's line as the pipeline does, takes a Japanese paragraph apart the same way, and offers only what both models know."
    out = box.out / "languages.txt"
    box.app("--selftest-languages", out)
    said = dict(line.split(": ", 1) for line in out.read_text().splitlines())
    same([said[f"code {c}"] for c in ("fr", "FR-ca", " French ", "zh_Hans")], ["fr", "fr", "fr", "zh"], "the codes")
    same(said["french"], "# Calculus.|@language: fr|@match: Calc||limit|", "a word list set to French")
    same((said["read"], said["english again"]), ("fr en ja", "true"), "read again, and set back to English")
    expect("@language: de" in said["changed"] and "fr" not in said["changed"], said["changed"])
    words = box.python("import languages\nwith languages.spoken('ja'):\n    out(languages.split('[unclear] 今日は、deep learning の API」を。A'))")
    same(said["japanese"].split("|"), words, "the words of a Japanese paragraph")
    same(said["cohere-nano + cohere2"].split()[0], "14", "the default pair")
    same((said["v2 + cohere2"], said["ultra + qwen17-8bit"].split()[0]), ("1 en", str(len(set(PARAKEET) & set(QWEN)))), "other pairs")


@case("language", "chosen-in-the-app")
def chosen(box: Box):
    "The Dictionary page offers what both models know, writes the choice into the word list, says what is left out, and warns when a model does not know the language."
    library(box)
    list_, steps = box.meetings / "Vocab/Calculus.txt", ["page Dictionary", "chosen Language = English", "choose Language = French", "sees keeping just the questions", "snapshot french"]
    passed(click_through(box, {"french": steps})["french"])
    same(list_.read_text(), "@language: fr\n@match: Calc, MATH101, Calculus\nderivative\n", "the word list")
    list_.write_text("@language: ru\nderivative\n")
    passed(click_through(box, {"russian": ["page Dictionary", "chosen Language = Russian", "sees does not know Russian", "snapshot russian", "choose Language = English"]})["russian"])
    same(list_.read_text(), "derivative\n", "set back to English")
