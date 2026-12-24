"""Merge repo-owned keys into a TOML file that an app writes itself.

usage: merge-settings.py FILE JSON

JSON holds the owned top-level keys, and the owned keys of a table under its
name. Everything else in FILE stays as it is, and a file that is not valid TOML
is left alone.
"""

import json
import os
import sys
from pathlib import Path

import tomlkit
from tomlkit.exceptions import TOMLKitError

path = Path(sys.argv[1])
owned = json.loads(sys.argv[2])

try:
    text = path.read_text()
    mode = path.stat().st_mode & 0o777
except FileNotFoundError:
    text = ""
    mode = 0o600

try:
    document = tomlkit.parse(text)
except TOMLKitError as error:
    print(f"merge-settings: can't read {path} as TOML; left as it is: {error}", file=sys.stderr)
    sys.exit(0)

for key, value in owned.items():
    if isinstance(value, dict):
        document.setdefault(key, tomlkit.table()).update(value)
    else:
        document[key] = value

updated = tomlkit.dumps(document)
if updated != text:
    # The app makes this folder private too.
    path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    temporary = path.with_name(f".{path.name}.tmp")
    temporary.write_text(updated)
    os.chmod(temporary, mode)
    os.replace(temporary, path)
