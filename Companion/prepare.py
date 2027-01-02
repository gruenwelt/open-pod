"""Incremental, local-only karaoke preparation for a user's music folder."""
import argparse
import functools
import hashlib
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import time
import unicodedata

import numpy as np

FORMATS = {".mp3", ".flac", ".m4a", ".aac", ".ogg", ".opus", ".wav", ".aiff", ".alac"}
RECIPE = "htdemucs-aac-v2"


def key(relative):
    return hashlib.sha256(unicodedata.normalize("NFC", relative).encode()).hexdigest()


def stamp(source):
    stat = source.stat()
    return [stat.st_size, stat.st_mtime_ns, RECIPE]


@functools.lru_cache(maxsize=1)
def model():
    import torch
    from demucs.pretrained import get_model
    torch.set_num_threads(min(torch.get_num_threads(), 4))
    return get_model("htdemucs").cpu().eval()


def separate(source, device="cpu"):
    import torch
    from demucs.apply import apply_model
    from demucs.audio import AudioFile
    net = model()
    wave = AudioFile(source).read(streams=0, samplerate=net.samplerate, channels=net.audio_channels)
    mono = wave.mean(0)
    scale = mono.std().clamp(min=1e-6)
    with torch.inference_mode():
        parts = apply_model(net, ((wave - mono.mean()) / scale)[None],
                            device=device, shifts=0, split=True, overlap=0.25)[0]
        voice = parts[net.sources.index("vocals")] * scale
        backing = wave - voice
        peak = max(1.0, voice.abs().max().item(), backing.abs().max().item())
        return (backing / peak).numpy(), (voice / peak).numpy(), net.samplerate


def reference(voice, rate):
    """One estimated lead pitch per 100 ms. Silence and uncertain windows are zero."""
    signal = voice.mean(axis=0)
    step = int(rate / 10)
    down = max(1, rate // 11025)
    hz = rate / down
    result = []
    for pos in range(0, len(signal), step):
        samples = signal[pos:pos + step]
        x = samples[:len(samples)//down*down].reshape(-1, down).mean(axis=1)
        if len(x) < hz / 20 or np.sqrt(np.mean(x*x)) < 0.008:
            result.append(0)
            continue
        x -= x.mean()
        corr = np.correlate(x, x, mode="full")[len(x)-1:]
        peaks = [i for i in range(int(hz / 1000), int(hz / 70))
                 if corr[i-1] < corr[i] >= corr[i+1] and corr[i] > 0.62*corr[0]]
        if not peaks:
            result.append(0)
            continue
        best = max(corr[i] for i in peaks)
        lag = next(i for i in peaks if corr[i] > best*0.9)
        result.append(round(hz / lag, 2))
    return result


def encode(data, rate, dest):
    subprocess.run(["ffmpeg", "-v", "error", "-f", "f32le", "-ar", str(rate),
                    "-ac", "2", "-i", "pipe:0", "-c:a", "aac", "-b:a", "192k",
                    "-movflags", "+faststart", str(dest)],
                   input=data.T.astype("<f4").tobytes(), check=True)


def lookup(source):
    raw = subprocess.check_output(["ffprobe", "-v", "error", "-show_entries",
                                   "format_tags=title:stream_tags=title", "-of", "json", str(source)])
    info = json.loads(raw)
    for entry in [info.get("format", {}), *info.get("streams", [])]:
        for tag, title in entry.get("tags", {}).items():
            if tag.lower() == "title" and title.strip():
                return key(f"{source.stat().st_size}/{title.strip().lower()}")
    return key(f"{source.stat().st_size}/{source.stem.strip().lower()}")


def catalog(root, sources, out):
    # Navidrome can synthesize paths. Match unique tagged titles and sizes,
    # including unprepared files when checking for ambiguous names.
    aliases = {}
    for source in sources:
        name = key(source.relative_to(root).as_posix())
        try:
            index = out / (name + ".json")
            version = stamp(source)
            meta = json.loads(index.read_text()) if index.exists() else {}
            ready = meta.get("id") == key(source.relative_to(root).as_posix() + json.dumps(version))
            alias = meta["lookup"] if ready else lookup(source)
            aliases[alias] = name if ready and alias not in aliases else None
        except (ValueError, KeyError, AttributeError, OSError, subprocess.SubprocessError):
            continue
    path = out / "catalog.json"
    data = json.dumps({k: v for k, v in aliases.items() if v}, sort_keys=True)
    if not path.exists() or path.read_text() != data:
        with tempfile.TemporaryDirectory(dir=out) as temp:
            item = Path(temp) / path.name
            item.write_text(data)
            item.replace(path)


def prepare(source, relative, out, device="cpu"):
    index = out / (key(relative) + ".json")
    version = stamp(source)
    identifier = key(relative + json.dumps(version))
    targets = [out / (identifier + suffix) for suffix in ("-music.m4a", "-voice.m4a")]
    if index.exists() and all(p.is_file() and p.stat().st_size for p in targets):
        try:
            if json.loads(index.read_text()).get("id") == identifier:
                return False
        except (ValueError, AttributeError):
            pass
    backing, voice, rate = separate(source, device)
    meta = {"id": identifier, "lookup": lookup(source), "duration": voice.shape[1]/rate,
            "pitch": reference(voice, rate), "sourceBytes": version[0]}
    with tempfile.TemporaryDirectory(dir=out) as temp:
        for data, target in zip((backing, voice), targets):
            encode(data, rate, Path(temp) / target.name)
        if stamp(source) != version:
            raise RuntimeError("Source changed during processing")
        for target in targets:
            (Path(temp) / target.name).replace(target)
        record = Path(temp) / index.name
        record.write_text(json.dumps(meta, allow_nan=False))
        record.replace(index)
    return True


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("music", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--device", choices=("cpu", "mps"), default="cpu",
                        help="Use mps for a supported Apple GPU, or cpu for portability")
    parser.add_argument("--watch", type=int, default=0, metavar="SECONDS")
    parser.add_argument("--limit", type=int, default=0, help="Maximum new tracks per pass")
    args = parser.parse_args()
    root, out = args.music.resolve(), args.output.resolve()
    if not root.is_dir() or out.is_relative_to(root) or root.is_relative_to(out):
        parser.error("Use separate, non-overlapping music and output folders")
    if args.watch < 0 or args.limit < 0:
        parser.error("Intervals and limits must be nonnegative")
    if args.device == "mps":
        import torch
        if not torch.backends.mps.is_available():
            parser.error("Apple GPU acceleration is unavailable. Use --device cpu.")
    out.mkdir(parents=True, exist_ok=True)
    while True:
        made = errors = skipped = 0
        sources = [p for p in sorted(root.rglob("*"))
                   if p.suffix.lower() in FORMATS and p.is_file() and not p.is_symlink()]
        for source in sources:
            relative = source.relative_to(root).as_posix()
            try:
                if prepare(source, relative, out, args.device):
                    made += 1
                    print("Ready", relative, flush=True)
                else:
                    skipped += 1
            except Exception as exc:
                errors += 1
                print("Failed", relative, exc, file=sys.stderr, flush=True)
            if args.limit and made >= args.limit:
                break
        catalog(root, sources, out)
        print(f"{made} prepared, {skipped} unchanged, {errors} failed", flush=True)
        if not args.watch:
            return int(errors > 0)
        time.sleep(max(args.watch, 30))


if __name__ == "__main__":
    sys.exit(main())
