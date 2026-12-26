#!/usr/bin/env python3
"""Every text the compiler found in the app is in the catalog, in Portuguese too: strings-check.py <build folder>"""
import json, pathlib, sys

catalog = json.loads(pathlib.Path("App/Localizable.xcstrings").read_text())["strings"]
used = set()
for file in pathlib.Path(sys.argv[1]).rglob("*.stringsdata"):
    if "SteadyApp" in str(file) and pathlib.Path(json.loads(file.read_text())["source"]).exists():
        used |= {s["key"] for table in json.loads(file.read_text())["tables"].values() for s in table}
missing = sorted(k for k in used if "pt-BR" not in catalog.get(k, {}).get("localizations", {}))
unused = sorted(catalog.keys() - used)
for key in missing: print(f"strings-check: no Portuguese for {key!r}", file=sys.stderr)
for key in unused: print(f"strings-check: no longer used: {key!r}", file=sys.stderr)
sys.exit(not used or bool(missing or unused))
