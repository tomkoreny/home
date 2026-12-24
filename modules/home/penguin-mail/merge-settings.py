"""Merge repo-owned keys into a TOML file that an app writes itself.

usage: merge-settings.py FILE JSON

JSON holds the owned top-level keys, and the owned keys of a table under its
name. Everything else in FILE stays as it is. A damaged file is left alone with
a warning, so it cannot stop the Home Manager activation.
"""

import json
import os
import sys
from pathlib import Path

import tomlkit
from tomlkit.exceptions import TOMLKitError

path = Path(sys.argv[1])
owned = json.loads(sys.argv[2])


def leave_alone(reason: object) -> None:
    print(f"merge-settings: {path} left as it is: {reason}", file=sys.stderr)
    sys.exit(0)


try:
    text = path.read_text(encoding="utf-8")
    mode = path.stat().st_mode & 0o777
except FileNotFoundError:
    text = ""
    mode = 0o600
except UnicodeDecodeError as error:
    leave_alone(error)

try:
    document = tomlkit.parse(text)
except TOMLKitError as error:
    leave_alone(error)

for key, value in owned.items():
    if not isinstance(value, dict):
        document[key] = value
        continue
    table = document.setdefault(key, tomlkit.table())
    if not isinstance(table, dict):
        leave_alone(f"{key} is not a table")
    table.update(value)

updated = tomlkit.dumps(document)
if updated != text:
    # The app makes this folder private too.
    path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    temporary = path.with_name(f".{path.name}.tmp")
    temporary.write_text(updated, encoding="utf-8")
    os.chmod(temporary, mode)
    os.replace(temporary, path)
