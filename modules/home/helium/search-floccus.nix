# Helium's two Floccus profiles (Karakeep bookmarks and tabs) for Floccus in
# Search (com.officecommun.search, macOS).
#
# Search installs Floccus from the Web Store and keeps its chrome.storage.local
# in WebKit's own SQLite store, one row per key, each value as the JSON that
# storage.local.set was given. As in Helium, the profiles are written there
# while the browser is closed, rather than through Floccus's Import/Export,
# which would need a file holding the API key in plain text.
#
# Search starts out with tabs and bookmarks of its own, so the profiles do
# not begin with two-way sync, whose first run merges both sides into
# Karakeep. Each first does one read-only pull ("slave": Karakeep's version
# replaces Search's), queued with Floccus's own `scheduled` flag and with
# every automatic trigger off, so nothing else runs. Only once every profile
# has pulled without error does a later run with Search closed switch them to
# Nix's settings (two-way, automatic); until then a profile whose pull failed
# is queued again, and the others wait. Changing a profile's strategy in
# Floccus's options promotes that one by hand.
{
  pkgs,
  floccusAccountsFile,
  floccusKeyPath,
  floccusExtensionId,
}:
let
  searchFloccus =
    pkgs.writers.writePython3Bin "search-floccus"
      {
        flakeIgnore = [ "E501" ];
      }
      ''
        import json
        import re
        import sqlite3
        import subprocess
        import sys
        from pathlib import Path

        managed = json.loads(Path("${floccusAccountsFile}").read_text())
        key_path = Path("${floccusKeyPath}")
        installed = Path.home() / "Library/Application Support/Search/Extensions/${floccusExtensionId}"
        store = Path.home() / "Library/WebKit/com.officecommun.search/WebExtensions/Default/${floccusExtensionId}"

        # Until every profile has pulled once: that pull, and nothing else.
        first_pull = {"strategy": "slave", "enabled": False, "syncIntervalEnabled": False, "syncOnStartupEnabled": False}
        # Search has only one writable bar, unlike Chromium's absolute root.
        # Use the bar as the sync folder so both of Helium's top-level folders
        # are created beneath it, including Other Bookmarks.
        for fields in managed.values():
            if fields["localRoot"] == "0":
                fields["localRoot"] = "1"


        def say(message):
            print(f"search-floccus: {message}", file=sys.stderr)


        def search_running():
            try:
                found = subprocess.run(["/usr/bin/pgrep", "-qf", r"Search\.app/Contents/MacOS/Search( |$)"])
            except OSError:
                return True
            return found.returncode != 1


        def decode(raw):
            # Floccus keeps some entries as JSON strings inside the JSON value.
            value = json.loads(raw)
            while isinstance(value, str):
                value = json.loads(value)
            return value


        def get(db, key):
            row = db.execute("SELECT value FROM extension_storage WHERE key = ?", (key,)).fetchone()
            return decode(row[0]) if row else None


        def target(data):
            return (data.get("type"), str(data.get("url", "")).rstrip("/"), data.get("serverFolder"))


        def label(account_id, data):
            return data.get("label") or account_id


        def pulled(data):
            return bool(data.get("lastSync") and not data.get("error") and not data.get("syncing"))


        def why_waiting(data):
            if pulled(data):
                return "pulled; two-way sync waits for the others"
            code = re.match(r"E\d{3}", str(data.get("error") or ""))
            if code:
                return f"pull failed ({code.group(0)}); pulling again at the next start"
            return "pulls from Karakeep (read-only) at the next start"


        def seed(db, api_key):
            version = db.execute("PRAGMA user_version").fetchone()[0]
            table = db.execute("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'extension_storage'").fetchone()
            if version not in (1, 2) or not table:
                say("unexpected WebKit storage schema; Floccus left as it is")
                return False
            if get(db, "accountsLocked"):
                # A Floccus passphrase encrypts stored passwords; a plain key
                # written over that would break every profile.
                say("Floccus accounts are passphrase-locked; Floccus left as it is")
                return False
            accounts = get(db, "accounts") or {}
            targets = {target(m) for m in managed.values()}
            others = [label(i, d) for i, d in accounts.items() if i not in managed and target(d) in targets]
            if others:
                say(f"Floccus already has {', '.join(others)} for these Karakeep lists; remove it in Floccus's options to have Nix manage them. Floccus left as it is")
                return False
            for i, fields in managed.items():
                if i in accounts and (target(accounts[i]), accounts[i].get("localRoot")) != (target(fields), fields["localRoot"]):
                    say(f"{i} already points to a different folder or server; Floccus left as it is")
                    return False

            waiting = [i for i in managed if i not in accounts or accounts[i].get("strategy") == first_pull["strategy"]]
            done = all(i in accounts and pulled(accounts[i]) for i in managed)
            updated = dict(accounts)
            for account_id, fields in managed.items():
                # Floccus's own state (lastSync, rootPath, errors) stays; Nix
                # owns the managed fields.
                data = {**accounts.get(account_id, {}), **fields, "password": api_key}
                if account_id in waiting and not done:
                    data.update(first_pull)
                    if account_id not in accounts or not pulled(accounts[account_id]):
                        # A sync cut short leaves `syncing` set, which Floccus
                        # clears at start along with `scheduled`.
                        data.update(scheduled=True, syncing=False)
                updated[account_id] = data

            if waiting and done:
                say(f"first pulls done; two-way sync on for {', '.join(label(i, managed[i]) for i in waiting)}")
            elif waiting:
                for account_id in waiting:
                    say(f"{label(account_id, managed[account_id])}: {why_waiting(accounts.get(account_id, {}))}")
            if updated == accounts:
                return False
            db.execute(
                "INSERT OR REPLACE INTO extension_storage (key, value) VALUES ('accounts', ?)",
                (json.dumps(json.dumps(updated, separators=(",", ":"))),),
            )
            return True


        db_path = store / "LocalStorage.db"
        if not (installed / "manifest.json").is_file():
            say("install Floccus in Search before setting up sync")
            sys.exit(0)
        if not db_path.is_file():
            say("Floccus in Search has kept nothing yet; start Search once, quit it, and run search-floccus")
            sys.exit(0)
        # WebKit holds the store while Search runs, and Floccus would write
        # its own copy of the accounts over these.
        if search_running():
            say("Search is running; Floccus left as it is until a run with Search closed")
            sys.exit(0)
        try:
            api_key = key_path.read_text().strip()
        except OSError as error:
            say(f"Karakeep API key unavailable ({error.strerror}); Floccus left as it is")
            sys.exit(0)

        db = sqlite3.connect(f"{db_path.as_uri()}?mode=rw", uri=True, timeout=0, isolation_level=None)
        try:
            db.execute("BEGIN IMMEDIATE")
            if seed(db, api_key):
                db.execute("COMMIT")
        except (sqlite3.Error, ValueError) as error:
            say(f"Floccus storage unreadable or busy ({type(error).__name__}); Floccus left as it is")
        finally:
            db.close()
      '';
in
searchFloccus
