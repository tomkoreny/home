# Helium's site appearance for Search (com.officecommun.search, macOS), built
# from the same artifacts: the patched Stylus's managed-styles.json and
# YouTube favicon script, and the Dark Reader settings.
#
# The styles become Search's own page scripts rather than a Stylus loaded from
# a folder. Search gives an unpacked extension an ID from the folder's real
# path and copies it in once; Reload copies again only from that recorded
# path. A link into the Nix store therefore gets a new ID on every rebuild
# that changes the styles, and never picks up the new ones. The Scripts folder
# is read afresh at every launch, so a rebuild reaches Search on its next
# start. Search lists that folder without following a link to it, and skips a
# script whose real path is outside it, so the scripts are copied in rather
# than linked. Only files carrying `scriptPrefix` are managed; scripts of your
# own beside them are left alone.
#
# Search runs the folder only with Settings › Browsing › Pages › Run your own
# page scripts on (the `sites.scripts` default).
{
  pkgs,
  stylusManaged,
  darkReaderSettingsFile,
  darkReaderExtensionId,
}:
let
  scriptPrefix = "nix-helium-style-";
  scripts = pkgs.runCommand "search-site-styles" { nativeBuildInputs = [ pkgs.nodejs ]; } ''
    # The node module lessc itself runs, which is the less Stylus bundles.
    less_bin=$(readlink -f ${pkgs.lessc}/bin/lessc)
    node ${./search-styles.mjs} "$(dirname "$less_bin")/../lib/less-node/index.js" \
      ${stylusManaged}/managed-styles.json ${stylusManaged}/youtube-favicon.js \
      ${scriptPrefix} "$out"
  '';

  # Dark Reader keeps its settings as top-level keys of chrome.storage.local,
  # which WebKit stores per extension in an SQLite table. The managed keys are
  # written as Helium's launcher writes them; every other key, and the
  # extension's state and permissions beside it, are left alone. A running
  # Search holds that store and would not see the change, so the seed waits
  # for a switch while it is closed. Nothing is created for an extension
  # WebKit has not set up yet.
  apply = pkgs.writers.writePython3 "search-site-appearance" { flakeIgnore = [ "E501" ]; } ''
    import json
    import os
    import sqlite3
    import subprocess
    import sys
    from pathlib import Path

    home = Path.home()
    folder = home / "Library/Application Support/Search/Scripts"
    generated = {path.name: path for path in Path("${scripts}").glob("*.js")}

    folder.mkdir(parents=True, exist_ok=True)
    for old in folder.glob("${scriptPrefix}*.js"):
        if old.name not in generated:
            old.unlink()
    for name, source in generated.items():
        target = folder / name
        data = source.read_bytes()
        if not target.is_symlink() and target.is_file() and target.read_bytes() == data:
            continue
        # Hidden while written, as Search skips hidden files; then swapped in.
        staged = folder / f".{name}.tmp"
        staged.write_bytes(data)
        staged.chmod(0o444)
        os.replace(staged, target)

    store = home / "Library/WebKit/com.officecommun.search/WebExtensions/Default/${darkReaderExtensionId}/LocalStorage.db"
    settings = json.loads(Path("${darkReaderSettingsFile}").read_text())

    running = subprocess.run(
        ["/usr/bin/pgrep", "-f", r"/Search\.app/Contents/MacOS/Search( |$)"],
        stdout=subprocess.DEVNULL,
    ).returncode == 0
    if running:
        print("search: Search is running; Dark Reader settings are seeded at the next switch while it is closed", file=sys.stderr)
        sys.exit(0)
    if not store.is_file():
        print(f"search: no Dark Reader storage at {store}; not seeding", file=sys.stderr)
        sys.exit(0)

    db = sqlite3.connect(f"{store.as_uri()}?mode=rw", uri=True)
    try:
        with db:
            for key, value in settings.items():
                db.execute(
                    "INSERT INTO extension_storage (key, value) VALUES (?, ?) "
                    "ON CONFLICT (key) DO UPDATE SET value = excluded.value WHERE value != excluded.value",
                    (key, json.dumps(value, separators=(",", ":"))),
                )
    finally:
        db.close()
  '';
in
apply
