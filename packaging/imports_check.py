#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""Every top-level module of every distribution in <lib> imports with the running Python.

    /usr/bin/python3 -I packaging/imports_check.py <lib>

The command imports some native modules (zenoh, zmq, cbor2) only once it runs, so `check`
alone does not load them. Names come from each dist-info's top_level.txt, else its RECORD.
"""

import importlib
import pathlib
import sys

lib = pathlib.Path(sys.argv[1])
sys.path[:] = [str(lib)] + [p for p in sys.path if not p.endswith(("site-packages", "dist-packages"))]

names = set()
for info in lib.glob("*.dist-info"):
    top = info / "top_level.txt"
    if top.is_file():
        names.update(n for n in top.read_text(encoding="utf-8").split() if n)
        continue
    for line in (info / "RECORD").read_text(encoding="utf-8").splitlines():
        parts = line.split(",", 1)[0].split("/")
        if len(parts) > 1 and parts[0].isidentifier():
            names.add(parts[0])
        elif len(parts) == 1 and parts[0].endswith(".py") and parts[0][:-3].isidentifier():
            names.add(parts[0][:-3])

bad = []
for name in sorted(names):
    try:
        importlib.import_module(name)
    except Exception as e:  # noqa: BLE001 - every failure is reported, none is skipped
        bad.append(f"{name}: {type(e).__name__}: {e}")
if bad:
    print("imports_check: these do not import:\n  " + "\n  ".join(bad), file=sys.stderr)
    sys.exit(1)
print(f"imports_check: {len(names)} top-level modules import")
