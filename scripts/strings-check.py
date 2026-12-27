#!/usr/bin/env python3
"""Every text the compiler found in the app is in the catalog, in Portuguese too: strings-check.py <build folder>"""
import json, pathlib, sys

catalog = json.loads(pathlib.Path("App/Localizable.xcstrings").read_text())["strings"]
# The last build of each source file: an older Release build may lie next to a Debug one.
last = {}
for file in sorted(pathlib.Path(sys.argv[1]).rglob("*.stringsdata"), key=lambda f: f.stat().st_mtime):
    data = json.loads(file.read_text())
    if "SteadyApp" in str(file) and pathlib.Path(data["source"]).exists():
        last[data["source"]] = {s["key"] for table in data["tables"].values() for s in table}
used = set().union(*last.values())
missing = sorted(k for k in used if "pt-BR" not in catalog.get(k, {}).get("localizations", {}))
unused = sorted(catalog.keys() - used)
for key in missing: print(f"strings-check: no Portuguese for {key!r}", file=sys.stderr)
for key in unused: print(f"strings-check: no longer used: {key!r}", file=sys.stderr)
sys.exit(not used or bool(missing or unused))
