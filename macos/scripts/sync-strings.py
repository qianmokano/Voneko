#!/usr/bin/env python3
"""Keep macos/Voneko/Sources/Voneko/Resources/Localizable.xcstrings in step with
the Swift sources.

The script builds the package with the compiler's string extraction turned on
(.stringsdata files, one per source file) and merges the result into the
catalog with xcstringstool: new keys are added, removed ones marked stale.

  sync-strings.py            sync (dropping strings no longer in the sources), then list strings with no English yet
  sync-strings.py --check    same, but exit 1 if any are missing (CI)
  sync-strings.py --apply F  also fill English from JSON file F
                             ({"中文": "English"} or {"中文": {"one":…,"other":…}})
"""
import json
import pathlib
import re
import subprocess
import sys
import tempfile

ROOT = pathlib.Path(__file__).resolve().parent.parent / "Voneko"
CATALOG = ROOT / "Sources/Voneko/Resources/Localizable.xcstrings"
CJK = re.compile(r"[一-鿿]")


def stringsdata(out):
    """Build with extraction on. The native build system writes to `out`;
    Swift Build ignores the path and keeps them in its intermediates."""
    subprocess.run(
        ["swift", "build", "--product", "Voneko",
         "-Xswiftc", "-emit-localized-strings", "-Xswiftc", "-emit-localized-strings-path", "-Xswiftc", out],
        cwd=ROOT, check=True,
    )
    files = {}
    for p in [*pathlib.Path(out).glob("*.stringsdata"), *(ROOT / ".build").rglob("*.stringsdata")]:
        source = json.loads(p.read_text()).get("source", "")
        if f"{ROOT}/Sources/" in source:
            # Newest copy per source file wins.
            if source not in files or p.stat().st_mtime > files[source].stat().st_mtime:
                files[source] = p
    if not files:
        sys.exit("the build produced no .stringsdata")
    return list(files.values())


def unit(value):
    return {"stringUnit": {"state": "translated", "value": value}}


def apply(catalog, translations):
    for key, english in translations.items():
        entry = catalog["strings"].get(key)
        if entry is None:
            continue
        loc = entry.setdefault("localizations", {})
        if isinstance(english, dict):
            loc["en"] = {"variations": {"plural": {k: unit(v) for k, v in english.items()}}}
        else:
            loc["en"] = unit(english)


def main(argv):
    if not CATALOG.exists():
        CATALOG.write_text(json.dumps({"sourceLanguage": "zh-Hans", "strings": {}, "version": "1.0"}))
    with tempfile.TemporaryDirectory() as out:
        subprocess.run(
            ["xcrun", "xcstringstool", "sync", str(CATALOG), "--stringsdata", *map(str, stringsdata(out))],
            check=True,
        )
    catalog = json.loads(CATALOG.read_text())
    if "--apply" in argv:
        apply(catalog, json.loads(pathlib.Path(argv[argv.index("--apply") + 1]).read_text()))
    stale = [k for k, v in catalog["strings"].items() if v.get("extractionState") == "stale"]
    for key in stale:
        del catalog["strings"][key]
    catalog["strings"] = dict(sorted(catalog["strings"].items()))
    CATALOG.write_text(json.dumps(catalog, ensure_ascii=False, indent=2, sort_keys=True) + "\n")

    missing = [
        k for k, v in catalog["strings"].items()
        if CJK.search(k) and v.get("extractionState") != "stale" and "en" not in v.get("localizations", {})
    ]
    for key in missing:
        print(f"missing English: {key}")
    for key in stale:
        print(f"removed (no longer in the sources): {key}")
    print(f"{len(catalog['strings'])} strings, {len(missing)} without English")
    # In CI a removal means the committed catalog was out of date; the
    # workflow's git diff catches that.
    if "--check" in argv and missing:
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
