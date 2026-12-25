"""Speech recognition on this server with open models, without a graphics card and without sending audio anywhere.

Two models share the work. Parakeet reads European languages about nine times faster than speech.
Qwen3-ASR, the model family of the Mac, reads Chinese and everything else at about the speed of speech.
"""
import os
from pathlib import Path
import re
import subprocess
import sys

from . import captions
from .captions import Failure

RATE = 16000
LONGEST = 10 * 3600
# Tried in several places, because an episode can open with an advertisement in another language.
_SAMPLES, _SAMPLE = (0.15, 0.5, 0.8), 20
_FORMATS = "mov,mp4,m4a,3gp,3g2,mj2,mp3,wav,flac,ogg,aac,matroska,webm,aiff"
_INPUT = ("-nostdin", "-v", "error", "-protocol_whitelist", "file,pipe", "-format_whitelist", _FORMATS)
QWEN, PARAKEET, VAD = "qwen3-asr-0.6b", "parakeet-tdt-0.6b-v3", "silero_vad.onnx"


def models():
    return Path(os.environ.get("SPARK_EPISODE_MODELS", ""))


def installed():
    folder = models()
    return bool(folder.name) and all((folder / name).exists() for name in (QWEN, PARAKEET, VAD))


def _recognizer(name):
    import sherpa_onnx
    folder, threads = models() / name, max(1, os.cpu_count() or 1)
    if name == QWEN:
        # A segment lasts 25 seconds at most. The limit only stops a model that repeats itself.
        return sherpa_onnx.OfflineRecognizer.from_qwen3_asr(
            conv_frontend=str(folder / "conv_frontend.onnx"), encoder=str(folder / "encoder.int8.onnx"),
            decoder=str(folder / "decoder.int8.onnx"), tokenizer=str(folder / "tokenizer"),
            num_threads=threads, max_new_tokens=400, max_total_len=1024)
    return sherpa_onnx.OfflineRecognizer.from_transducer(
        encoder=str(folder / "encoder.int8.onnx"), decoder=str(folder / "decoder.int8.onnx"),
        joiner=str(folder / "joiner.int8.onnx"), tokens=str(folder / "tokens.txt"),
        num_threads=threads, model_type="nemo_transducer")


def _segments(path, start=None, seconds=None):
    """Stretches of speech as (start, end, samples). The sound is decoded while it is read, so its length costs no memory."""
    import numpy
    import sherpa_onnx
    config = sherpa_onnx.VadModelConfig()
    config.silero_vad.model = str(models() / VAD)
    config.silero_vad.min_silence_duration = 0.4
    config.silero_vad.max_speech_duration = 25
    config.sample_rate = RATE
    detector = sherpa_onnx.VoiceActivityDetector(config, buffer_size_in_seconds=60)
    part = (*(("-ss", str(start)) if start else ()), "-i", str(path), *(("-t", str(seconds)) if seconds else ()))
    total, window = 0, 512

    def ready():
        while not detector.empty():
            speech = detector.front
            begin = speech.start / RATE
            yield begin, begin + len(speech.samples) / RATE, speech.samples
            detector.pop()

    with subprocess.Popen(["ffmpeg", *_INPUT, *part, "-vn", "-f", "s16le", "-ar", str(RATE), "-ac", "1", "-"],
                          stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL) as process:
        try:
            while data := process.stdout.read(window * 2):
                total += len(data) // 2
                if total > LONGEST * RATE:
                    raise Failure("audio_unavailable")
                samples = numpy.frombuffer(data[:len(data) // 2 * 2], numpy.int16).astype(numpy.float32) / 32768
                if len(samples) < window:
                    samples = numpy.pad(samples, (0, window - len(samples)))
                detector.accept_waveform(samples)
                yield from ready()
            if process.wait() or not total:
                raise Failure("audio_unavailable")
        finally:
            process.kill()
    detector.flush()
    yield from ready()
    yield total / RATE, None, None


def _read(recognizer, samples):
    stream = recognizer.create_stream()
    stream.accept_waveform(RATE, samples)
    recognizer.decode_stream(stream)
    return stream.result.text.strip()


def _duration(path):
    done = subprocess.run(["ffprobe", *_INPUT[1:], "-show_entries", "format=duration", "-of", "csv=p=0", str(path)],
                          stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=60)
    try:
        return max(0, float(done.stdout.strip()))
    except ValueError:
        return 0


# Everyday words of the languages that Parakeet knows. Latin letters alone say little: Indonesian and Turkish use them too.
_WORDS = {code: frozenset(words.split()) for code, words in {
    "en": "the and to of a in is it you that was for on are with this be have i we", "de": "der die und in das ist ich nicht es sie wir ein eine zu mit auf den auch",
    "fr": "le la les de et est un une que je vous pas il en des dans pour nous c'est", "es": "el la de que y en los es un una no por con se las para lo como",
    "it": "il di che e la è un per non una sono in si con ma mi le del", "pt": "o que de e não é um uma para com os eu você do da em se na",
    "nl": "de het een van en ik is dat niet je in op te zijn we voor met die", "pl": "i w nie się na to jest że z do jak co o ale tak",
    "sv": "och det att i en som är på jag inte för med vi har av den ett", "da": "og det at i en er som på jeg ikke for med vi har af der et",
    "fi": "ja on se että ei mä niin oli mutta ne kun joka ole olen me", "cs": "a je to se na v že ne jsem si ale tak jako by co",
    "sk": "a je to sa na v že nie som si ale tak ako by čo", "hu": "a az és hogy nem is egy van ez meg de ha csak volt",
    "ro": "și de la în nu că o să este un pe cu a am mai care", "hr": "i je da se u na to ne sam su za što ali kao od",
    "sl": "in je da se v na to ne sem so za ki pa kot bi", "et": "ja on ei see et ma ta oli kui ka siis aga me",
    "lv": "un ir es to ka nav bet ar uz tas kā mēs viņš par", "lt": "ir yra kad tai ne bet su aš į ar jis mes kaip",
    "mt": "u li ta il ma hija dan għal fil kien hu jien bħal", "ru": "и в не на я что он с это как а но мы все так у",
    "uk": "і в не на я що він з це як а але ми та у є", "bg": "и в не на да се е че за от си той ние това са",
    "el": "και το να η ο είναι που την με για του τα δεν στο θα", "id": "yang dan di ini itu kita ada untuk dengan tidak saya akan dari apa bisa",
    "tr": "bir ve bu da de için çok ne var ben o ama gibi daha sonra", "vi": "là và của có không một được cho người này tôi trong những",
    "tl": "ang ng sa na at mga ay ko ito hindi siya kung para niya", "sw": "na ya wa ni kwa katika hii hiyo kuwa za la lakini sana yake"}.items()}
_OTHERS = {"id", "tr", "vi", "tl", "sw"}
_OWN_LETTERS = {"ru", "uk", "bg", "el"}
# Parakeet picks a language for each stretch by itself, and now and then writes English with Cyrillic or Greek letters.
# A single Greek letter is a name in mathematics.
_FOREIGN = re.compile(r"[^\W\d_a-zA-Z\u00aa\u00ba\u00c0-\u024f\u0370-\u03ff\u1e00-\u1eff]")
# So many stretches, about 300 MB of sound, are kept for the second model at most.
_MOST_ODD = 200
_ASTRAY = re.compile(r"[\u0400-\u04ff]|[\u0370-\u03ff]{3}")


def european(text):
    """The language, if Parakeet surely knows it, and else "". In doubt the slower Qwen3-ASR reads the episode."""
    words = re.findall(r"[^\W\d_]+(?:'[^\W\d_]+)?", text.lower())
    if len(words) < 8:
        return ""
    share = {code: sum(word in known for word in words) / len(words) for code, known in _WORDS.items()}
    best = max(share, key=share.get)
    return best if best not in _OTHERS and share[best] >= 0.15 else ""


def _reread(recognizer, texts, odd, progress):
    """Put the reading of the other model where the first one wrote letters that the language does not have."""
    for count, (at, samples) in enumerate(odd):
        progress(f"正在复核，{count + 1} / {len(odd)} 段")
        text = _read(recognizer, samples)
        if any(map(str.isalnum, text)) and not _ASTRAY.search(text) and not _FOREIGN.search(text):
            texts[at] = text


def recognize(path, expected=0, progress=lambda words: None):
    """All words with the second at which each stretch starts: (lines, starts, seconds)."""
    if not installed():
        raise Failure("asr_missing")
    progress("正在判断语言")
    length = _duration(path)
    if length > LONGEST:
        raise Failure("audio_unavailable")
    recognizer = _recognizer(QWEN)
    sample = " ".join(_read(recognizer, samples) for place in (_SAMPLES if length > 120 else (0,))
                      for _, _, samples in _segments(path, length * place, _SAMPLE) if samples is not None)
    language = european(sample)
    if language:
        # Both at once would not fit into the memory of a small server.
        del recognizer
        recognizer = _recognizer(PARAKEET)
    lines, starts, last, shown, odd = [], [], 0, 0, []
    for start, end, samples in _segments(path):
        if samples is None:
            length = start
            break
        text = _read(recognizer, samples)
        if any(map(str.isalnum, text)):
            if language and language not in _OWN_LETTERS and _ASTRAY.search(text) and len(odd) < _MOST_ODD:
                import numpy
                odd.append((len(lines), numpy.asarray(samples, dtype=numpy.float32)))
            lines.append(text)
            starts.append(int(start))
            last = int(end)
        if start - shown >= 60:
            shown = start
            progress(f"正在转写，第 {int(start // 60)} / {int(max(length, start) // 60) + 1} 分钟")
    if not lines:
        raise Failure("no_speech")
    # Part of a download, or a model that fell silent, must not pass for the whole episode.
    if captions.incomplete(last, max(int(length), expected)):
        raise Failure("captions_incomplete")
    if odd:
        del recognizer
        try:
            _reread(_recognizer(QWEN), lines, odd, progress)
        except Exception:
            # The transcript is complete without the second reading.
            print("复核没有完成", file=sys.stderr)
    return lines, starts, int(length)
