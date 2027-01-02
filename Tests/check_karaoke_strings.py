"""Check SwiftUI labels and localized strings on the Mac that builds the app."""

import json
from pathlib import Path
import re
import subprocess
import sys


APP = Path(__file__).resolve().parents[1] / "OpenPod"
LABEL = re.compile(
    r'\b(?:Text|Button|Label|Section|Toggle|Picker|navigationTitle|'
    r'ContentUnavailableView|accessibilityLabel|TextField|LabeledContent)'
    r'\(\s*"([^"\\\n]+)"'
)
FORMAT = re.compile(r'%(?:\d+\$)?(?:\.?\d+)?(?:lld|ld|d|@|f|u|s)')


def load(path):
    data = subprocess.check_output(["plutil", "-convert", "json", "-o", "-", str(path)])
    return json.loads(data)


def main():
    english = load(APP / "en.lproj/Localizable.strings")
    issues = []
    # Matching language tables alone misses a label left out of every table.
    # This covers literal first arguments, not interpolated or computed keys.
    for path in sorted(APP.rglob("*.swift")):
        if not (path.name.startswith("Karaoke") or path.parent.name == "KaraokeInference"):
            continue
        for key in LABEL.findall(path.read_text()):
            if any(c.isalpha() for c in key) and key not in english:
                issues.append(f"{path.name} missing English key {key!r}")
    tables = sorted(APP.glob("*.lproj/Localizable.strings"))
    for path in tables:
        lang = path.parent.stem
        translations = load(path)
        for key in sorted(english.keys() ^ translations.keys()):
            issues.append(f"{lang} has a different key set at {key!r}")
        for key, value in translations.items():
            if not value.strip():
                issues.append(f"{lang} empty value for {key!r}")
            if key in english and sorted(FORMAT.findall(value)) != sorted(FORMAT.findall(english[key])):
                issues.append(f"{lang} format mismatch for {key!r}")
    if issues:
        print("\n".join(issues), file=sys.stderr)
        return 1
    print(f"Checked karaoke labels, {len(tables)} languages and {len(english)} keys.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
