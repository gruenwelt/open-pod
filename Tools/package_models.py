"""Build reproducible, uncompressed model ZIPs and the public update catalog.

Usage: python3 Tools/package_models.py MDX.mlpackage Wav2Vec2CTC.mlmodelc OUT [TURBO QWEN]
The publisher reviews upstream revisions, weights and licenses before release.
Only listed files are packaged. Never add a user library or credentials.
"""
from pathlib import Path
import hashlib
import json
import shutil
import sys
import zipfile


def digest(path):
    h = hashlib.sha256()
    with path.open('rb') as f:
        for block in iter(lambda: f.read(1024 * 1024), b''):
            h.update(block)
    return h.hexdigest()


def build(out, source, name, revision, upstream, folder, files, attribution, license_name):
    zipname = f"{name}-v{revision}.zip"
    target = out / zipname
    notice = attribution + "\n" + upstream + "\n\n" + (app / license_name).read_text()
    (out / license_name).write_text(notice)
    entries = []
    with zipfile.ZipFile(target, "x", allowZip64=False) as archive:
        for path in files:
            local = (source / path).resolve(strict=True)
            local.relative_to(source.resolve())
            entry = zipfile.ZipInfo(folder + "/" + path)
            with archive.open(entry, "w") as dest, local.open("rb") as src:
                shutil.copyfileobj(src, dest, length=1024 * 1024)
            # Stored ZIP entries are contiguous byte ranges. Clients only copy
            # approved model paths and never extract arbitrary archive names.
            offset = entry.header_offset + 30 + len(entry.filename.encode("ascii"))
            entries.append(dict(path=path, offset=offset, size=entry.file_size, sha256=digest(local)))
        archive.writestr(zipfile.ZipInfo("LICENSE.txt"), notice.encode())
    with zipfile.ZipFile(target) as archive:
        assert archive.testzip() is None
    with target.open("rb") as archive:
        for f in entries:
            archive.seek(f["offset"])
            assert hashlib.sha256(archive.read(f["size"])).hexdigest() == f["sha256"]
    return dict(version=revision, size=target.stat().st_size, sha256=digest(target),
                upstream=upstream.split("/resolve/")[1].split("/")[0], files=entries)


def optional_models(turbo, qwen, out):
    # Explicit file allowlists keep unrelated files out of the model archives.
    common = ["analytics/coremldata.bin", "coremldata.bin", "model.mil", "weights/weight.bin"]
    tfiles = [f"{m}.mlmodelc/{part}" for m in ["AudioEncoder","MelSpectrogram","TextDecoder"]
              for part in common + ["metadata.json"]]
    tfiles += ["config.json","generation_config.json","special_tokens_map.json","tokenizer.json","tokenizer_config.json"]
    qfiles = [f"{m}.mlmodelc/{part}" for m in ["audio_encoder","text_decoder_ane_v1"] for part in common]
    qfiles += ["audio_encoder.mlmodelc/metadata.json","config.json","embed_tokens.fp16.bin","merges.txt","tokenizer_config.json","vocab.json"]
    return dict(
        turbo=build(out,turbo,"whisper-turbo",1,
            "https://huggingface.co/argmaxinc/whisperkit-coreml/resolve/0f63a7800b00dd0226abd051b906c246e1907482/openai_whisper-large-v3-v20240930_626MB/",
            "Turbo",tfiles,"Whisper Large v3 Turbo by OpenAI. Core ML conversion by Argmax. Tokenizer from openai/whisper-large-v3-turbo at 41f01f3fe87f28c78e2fbf8b568835947dd65ed9.","Turbo-LICENSE.txt"),
        qwen=build(out,qwen,"qwen-alignment",1,
            "https://huggingface.co/aufklarer/Qwen3-ForcedAligner-0.6B-CoreML-INT8/resolve/a9d6ec64612e3d764cd0addfac0749e43b72dc07/",
            "Qwen",qfiles,"Qwen3 ForcedAligner 0.6B by Qwen. INT8 Core ML conversion by aufklarer.","Qwen-LICENSE.txt"))


if __name__ == "__main__":
    app = Path(__file__).resolve().parents[1] / "OpenPod"
    mdx, wav, out = map(Path, sys.argv[1:4])
    out.mkdir(parents=True, exist_ok=True)
    if any(out.iterdir()):
        raise ValueError("Choose an empty output directory")
    vocals = build(out, mdx, "vocal-removal", 1,
        "https://huggingface.co/gyoom/UVR-MDX-CoreML/resolve/aa27ab16896fdb298cdb73cceb76c950e7580c00/UVR-MDX-NET-Inst_HQ_3.mlpackage/",
        "UVR-MDX-NET-Inst_HQ_3.mlpackage",
        ["Manifest.json", "Data/com.apple.CoreML/model.mlmodel", "Data/com.apple.CoreML/weights/weight.bin"],
        "UVR-MDX-Net Inst HQ 3 by Kimberley Jensen. Core ML conversion by Gyoom.",
        "MDX-LICENSE.txt")
    timing = build(out, wav, "word-timing", 1,
        "https://huggingface.co/ssmall256/wav2vec2-base-960h-ctc-coreml/resolve/f4ec5a12ab136a151aea44b97de4bb320a899943/Wav2Vec2CTC.mlmodelc/",
        "Wav2Vec2CTC.mlmodelc",
        ["analytics/coremldata.bin", "coremldata.bin", "metadata.json", "model.mil", "weights/weight.bin"],
        "wav2vec 2.0 Base 960h (fairseq / torchaudio). Core ML conversion by ssmall256 for SwiftHeardLyrics.",
        "Wav2Vec2-LICENSE.txt")
    catalog = dict(schema=1, models=dict(vocals=vocals, timing=timing))
    if len(sys.argv) == 6:
        catalog["models"].update(optional_models(Path(sys.argv[4]), Path(sys.argv[5]), out))
    (out / "karaoke-models.json").write_text(json.dumps(catalog, indent=2) + "\n")
    sums = "".join(f"{digest(p)}  {p.name}\n" for p in sorted(out.iterdir()))
    (out / "SHA256SUMS.txt").write_text(sums)
    print(sums)
