"""The speech and speaker models of a Mac with an Intel processor, for intel_engine.py. Plan (sherpa_onnx.json), all optional:

    {"text": "words to have heard",      spread evenly over each clip
     "levels": true,                     or the sound says it: a second at the volume n / 1000 is the word wn
     "segments": [[0, 0, 30], [1, 30, 60]]   who speaks when (one speaker by default)
     "missing": "import",                the package can't be loaded; "models": it can't read its models
     "error": 440, "dies": 440,          a clip with this pitch is an error, or ends the process
     "dies_once": true,                  the first clip ends the process
     "speakers_die": true,
     "hangs": "once",                    the first clip never ends; "always": none does; "speakers": those don't; "models": it never starts
     "sleep": 1}                         seconds each clip takes
"""
import os
import sys
import time
from types import SimpleNamespace

sys.path.insert(0, __file__.rsplit("/", 3)[0])
from fake import called, plan

P = plan("sherpa_onnx", {})
if P.get("missing") == "import":
    raise ImportError("no package for this Mac")


def load(*files):
    for f in files:
        if not os.path.exists(f):
            raise FileNotFoundError(f)
    if P.get("hangs") == "models":
        time.sleep(600)
    if P.get("missing") == "models":
        os._exit(255)   # as the library does with a file it can't read


def pitch(sound):
    return round(sum(a < 0 <= b for a, b in zip(sound, sound[1:])) / (len(sound) / 16000), -1)


class OfflineRecognizer:
    @classmethod
    def from_transducer(cls, encoder, decoder, joiner, tokens, **_):
        load(encoder, decoder, joiner, tokens)
        return cls()

    def create_stream(self):
        stream = SimpleNamespace(result=None)
        stream.accept_waveform = lambda rate, sound: setattr(stream, "sound", sound)
        return stream

    def decode_stream(self, stream):
        before, sound = called("sherpa_onnx"), stream.sound
        time.sleep(P.get("sleep", 0))
        if P.get("hangs") == "always" or P.get("hangs") == "once" and not before:
            time.sleep(600)
        if P.get("dies_once") and not before or P.get("dies") and pitch(sound) == P["dies"]:
            os._exit(139)
        if P.get("error") and pitch(sound) == P["error"]:
            raise RuntimeError("bad allocation")
        said = []
        if P.get("levels"):
            for i in range(0, len(sound), 1600):   # a word lies in the middle of its second
                word = round(sound[i] * 1000)
                if word and (not said or said[-1][0] != f"w{word}"):
                    said.append([f"w{word}", i / 16000])
        else:
            text = P.get("text", "Today we continue with the derivative of a function.").split()
            said = [[w, i * len(sound) / 16000 / len(text)] for i, w in enumerate(text)]
        stream.result = SimpleNamespace(tokens=[f" {w}" for w, _ in said], timestamps=[at for _, at in said],
                                        durations=[0.24] * len(said), ys_log_probs=[-0.05] * len(said))


def _config(*_, **given):
    return SimpleNamespace(**given, validate=lambda: True)


OfflineSpeakerDiarizationConfig = OfflineSpeakerSegmentationModelConfig = OfflineSpeakerSegmentationPyannoteModelConfig = _config
SpeakerEmbeddingExtractorConfig = FastClusteringConfig = _config


class OfflineSpeakerDiarization:
    def __init__(self, config):
        load(config.segmentation.pyannote.model, config.embedding.model)
        self.asked = config.clustering.num_clusters

    def process(self, sound, callback=None):
        sys.argv.append(f"clusters={self.asked}")
        called("sherpa_onnx-speakers")
        if P.get("hangs") == "speakers":
            time.sleep(600)
        if P.get("speakers_die"):
            os._exit(139)
        callback and callback(1, 2)
        found = [SimpleNamespace(speaker=s, start=a, end=b) for s, a, b in P.get("segments", [[0, 0, len(sound) / 16000]])]
        return SimpleNamespace(sort_by_start_time=lambda: found)
