#!/usr/bin/env python3
"""Keeps the string catalogs in step with the code. Build the app first, then:

  Tools/strings.py <derived data>            adds new texts to the catalogs and lists what is not translated
  Tools/strings.py <derived data> --check    changes nothing; fails when a text is new, no longer used or not translated
"""
import json, shutil, subprocess, sys, tempfile
from pathlib import Path

ios = Path(__file__).resolve().parent.parent
# The widgets look texts up in a bundle of their own.
groups = [(("Messengera", "MessengeraNotifications"), ("Messengera/Resources/Localizable.xcstrings", "Messengera/Resources/AppShortcuts.xcstrings", "Shared/Shared.xcstrings")),
          (("MessengeraWidgets",), ("MessengeraWidgets/Localizable.xcstrings",))]
manual = ios / "Messengera/Resources/InfoPlist.xcstrings"
check = "--check" in sys.argv
folders = [a for a in sys.argv[1:] if not a.startswith("--")]
if len(folders) != 1: sys.exit(__doc__)

# Only what the compiler took from files that still exist: a build folder also keeps the texts of deleted ones.
def texts(targets):
    # The project has a folder of that kind too, and it holds those of all targets.
    found = [f for f in Path(folders[0]).rglob("*.stringsdata") if next(p.stem for p in f.parents if p.suffix == ".build") in targets]
    return [f for f in found if Path(json.loads(f.read_text())["source"]).exists()] or sys.exit("No texts found. Is this the derived data of a build?")


def strings(p): return json.loads(p.read_text())["strings"]


def values(unit):
    """Every text of a language: one, one for each plural form, or the phrases of a shortcut."""
    if "stringUnit" in unit: return [unit["stringUnit"]]
    if "stringSet" in unit: return [unit["stringSet"]]
    return [v for kind in unit.get("variations", {}).values() for form in kind.values() for v in values(form)]


problems = []
for targets, paths in groups:
    catalogs, found = [ios / p for p in paths], texts(targets)
    with tempfile.TemporaryDirectory() as t:
        copies = [Path(t) / c.name for c in catalogs]
        for c, copy in zip(catalogs, copies): shutil.copy(c, copy)
        subprocess.run(["xcrun", "xcstringstool", "sync", *map(str, copies), *(a for f in found for a in ("--stringsdata", str(f)))], check=True)
        for c, copy in zip(catalogs, copies):
            old, new = strings(c), strings(copy)
            problems += [f"{c.relative_to(ios)}: not in the catalog: {k!r}" for k in new.keys() - old.keys()] if check else []
            # What is translated is marked as stale, the rest is dropped.
            problems += [f"{c.relative_to(ios)}: no longer used: {k!r}" for k in old if k not in new or new[k].get("extractionState") == "stale"]
            if not check: shutil.copy(copy, c)

for c in [*(ios / p for _, paths in groups for p in paths), manual]:
    for k, s in strings(c).items():
        if s.get("shouldTranslate") is False: continue
        tr = values(s.get("localizations", {}).get("tr", {}))
        if not tr or any(v["state"] != "translated" or not (v.get("value") or v.get("values")) for v in tr): problems.append(f"{c.relative_to(ios)}: no Turkish: {k!r}")

print("\n".join(sorted(problems)) or "Every text is in use and translated.")
sys.exit(bool(problems))
