#!/usr/bin/env python3
"""Move hand-pinned versions to upstream's latest release.

`nix flake update` only moves inputs that track a branch. Anything pinned to a
release (a version string plus a fixed-output hash, or a tag in a flake URL)
stays put until someone notices, which is how Helium sat seven months behind.
This script bumps those pins in place; the workflow validates the result and
reverts the bumps if they break evaluation.

Policies:
  auto        always follow the latest release
  same-major  follow automatically within the current major version; a new
              major opens an issue instead, because it may need real changes
  manual      never bump; open an issue when a new release appears

Rolling downloads have no version: upstream replaces the file behind a fixed
URL, which invalidates the pinned hash. They are re-hashed on every run and are
never reverted, because the old content can no longer be downloaded. The same
goes for a pin whose upstream deletes old releases (moshi-hook's CDN 404s on
versions a few releases back): reverting its bump once the pinned release is
gone only trades the failure being retried for a download failure.
`--after-revert` re-applies just those two; revert-pin-bumps.sh runs it after
restoring the files a failed bump touched.

Writes one line per bumped pin to the file named by $BUMP_SUMMARY, and one line
per refreshed rolling download to $ROLLING_SUMMARY. With `--after-revert`, the
pins it re-applies go to $ROLLING_SUMMARY too, as changes that are never
reverted.
"""

from __future__ import annotations

import json
import os
import re
import subprocess
import sys
import urllib.error
import urllib.request
from dataclasses import dataclass, field
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]


@dataclass
class Source:
    """A fixed-output download whose hash follows the version."""

    marker: str  # unique substring of the `url = "...";` line in the file
    url: str  # concrete URL with {version} placeholder


@dataclass
class Pin:
    name: str
    policy: str
    latest: callable
    # file -> regex whose group 1 is the pinned version (first one is canonical)
    versions: dict[str, str]
    sources: dict[str, list[Source]] = field(default_factory=dict)


@dataclass
class Rolling:
    """A fixed-output download whose URL stays put while its content changes."""

    name: str
    path: str
    url: str  # exactly as written on the `url = "...";` line in the file


def github_latest(repo: str):
    def fetch() -> str:
        tag = subprocess.run(
            ["gh", "api", f"repos/{repo}/releases/latest", "--jq", ".tag_name"],
            check=True, capture_output=True, text=True,
        ).stdout.strip()
        return tag.removeprefix("v")
    return fetch


def github_latest_tag(repo: str):
    """For projects that push version tags without publishing GitHub releases."""
    def fetch() -> str:
        tags = subprocess.run(
            ["gh", "api", f"repos/{repo}/tags?per_page=100", "--jq", ".[].name"],
            check=True, capture_output=True, text=True,
        ).stdout.split()
        versions = [tag.removeprefix("v") for tag in tags if re.fullmatch(r"v?\d+(\.\d+)*", tag)]
        if not versions:
            raise RuntimeError(f"{repo} has no plain version tags")
        return max(versions, key=lambda v: [int(n) for n in v.split(".")])
    return fetch


def github_latest_prefixed(repo: str, prefix: str):
    """For monorepos whose releases/latest may belong to a different product."""
    def fetch() -> str:
        tags = subprocess.run(
            ["gh", "api", f"repos/{repo}/releases?per_page=100", "--jq",
             ".[] | select(.draft == false and .prerelease == false) | .tag_name"],
            check=True, capture_output=True, text=True,
        ).stdout.split()
        versions = [tag.removeprefix(prefix) for tag in tags if re.fullmatch(rf"{re.escape(prefix)}\d+(\.\d+)*", tag)]
        if not versions:
            raise RuntimeError(f"{repo} has no stable {prefix} releases")
        return max(versions, key=lambda v: [int(n) for n in v.split(".")])
    return fetch


def betterbird_latest() -> str:
    request = urllib.request.Request(
        "https://www.betterbird.eu/downloads/", headers={"User-Agent": "tomkoreny-home-ci"}
    )
    page = urllib.request.urlopen(request, timeout=60).read().decode()
    builds = set(re.findall(r"betterbird-(\d+\.\d+\.\d+esr-bb\d+)\.en-US\.linux-x86_64\.tar\.xz", page))
    if not builds:
        raise RuntimeError("no Betterbird Linux build found on the downloads page")
    return max(builds, key=lambda v: [int(n) for n in re.findall(r"\d+", v)])


def moshi_hook_latest() -> str:
    # moshi-hook has no public repository; its installer resolves this file.
    request = urllib.request.Request(
        "https://cdn.getmoshi.app/hook/latest/version.txt", headers={"User-Agent": "tomkoreny-home-ci"}
    )
    return urllib.request.urlopen(request, timeout=60).read().decode().strip().removeprefix("v")


def herdr_release_latest(product: str):
    """The Herdr app and herdr-core publish to their own release server."""
    def fetch() -> str:
        request = urllib.request.Request(
            f"https://releases.herdr.dev/{product}/latest.json", headers={"User-Agent": "tomkoreny-home-ci"}
        )
        return json.loads(urllib.request.urlopen(request, timeout=60).read())["version"]
    return fetch


def abkit_latest() -> str:
    # Downloads are filed under the build's id, so the pin carries it too. The
    # GitHub repository publishes no releases.
    request = urllib.request.Request(
        "https://build.stencil.so/api/products/abkit/latest/linux-x86_64?channel=stable",
        headers={"User-Agent": "tomkoreny-home-ci"},
    )
    build = json.loads(urllib.request.urlopen(request, timeout=60).read())["build"]
    return f"{build['id']}/abkit-{build['version']}"


def flake_tag(repo: str, prefix: str = "v") -> str:
    return rf'url = "github:{re.escape(repo)}/{prefix}([^"]+)"'


PINS = [
    Pin(
        "helium", "auto", github_latest("imputnet/helium-linux"),
        {"modules/home/helium/default.nix": r'^  version = "([^"]+)";'},
        {"modules/home/helium/default.nix": [Source(
            "helium-linux/releases/download",
            "https://github.com/imputnet/helium-linux/releases/download/{version}/helium-{version}-x86_64.AppImage",
        )]},
    ),
    # Patched at build time (modules/home/helium/default.nix): a new major may
    # move the service worker internals the managed-style import relies on.
    Pin(
        "stylus", "same-major", github_latest("openstyles/stylus"),
        {"modules/home/helium/default.nix": r'^  stylusVersion = "([^"]+)";'},
        {"modules/home/helium/default.nix": [Source(
            "openstyles/stylus/releases/download",
            "https://github.com/openstyles/stylus/releases/download/v{version}/stylus-chrome-mv3-v{version}-id.zip",
        )]},
    ),
    Pin(
        "betterbird", "same-major", betterbird_latest,
        {"modules/home/betterbird/package.nix": r'^  version = "([^"]+)";'},
        {"modules/home/betterbird/package.nix": [
            Source("LinuxArchive", "https://www.betterbird.eu/downloads/LinuxArchive/betterbird-{version}.en-US.linux-x86_64.tar.xz"),
            Source("MacDiskImage", "https://www.betterbird.eu/downloads/MacDiskImage/betterbird-{version}.en-US.mac-arm64.dmg"),
        ]},
    ),
    Pin(
        "orca-ide", "auto", github_latest("stablyai/orca"),
        {"homes/x86_64-linux/tom@nixos/orca.nix": r'^  version = "([^"]+)";'},
        {"homes/x86_64-linux/tom@nixos/orca.nix": [Source(
            "stablyai/orca/releases/download",
            "https://github.com/stablyai/orca/releases/download/v{version}/orca-linux.AppImage",
        )]},
    ),
    Pin(
        "komai", "auto", github_latest("etkecc/komai"),
        {"modules/home/komai/default.nix": r'^  version = "([^"]+)";',
         "flake.nix": flake_tag("etkecc/komai")},
        {"modules/home/komai/default.nix": [
            Source("macos-arm64.dmg", "https://github.com/etkecc/komai/releases/download/v{version}/komai-{version}-macos-arm64.dmg"),
        ]},
    ),
    # The Linux build also pins the hashes of upstream's Matrix SDK fork and of
    # LiveKit's libwebrtc (modules/home/tesseract/package.nix). A release that
    # moves either fails to evaluate or build, and the bump is reverted.
    Pin(
        "tesseract", "auto", github_latest("surakin/tesseract"),
        {"modules/home/tesseract/default.nix": r'^  version = "([^"]+)";',
         "flake.nix": flake_tag("surakin/tesseract")},
        {"modules/home/tesseract/default.nix": [
            Source("-arm64.dmg", "https://github.com/surakin/tesseract/releases/download/v{version}/Tesseract-{version}-arm64.dmg"),
        ]},
    ),
    # The Linux build recolours the cards in messages
    # (modules/home/penguin-mail/default.nix). A release that changes their
    # palette fails to build, and the bump is reverted.
    Pin(
        "penguin-mail", "auto", github_latest("c9dev/penguin-mail"),
        {"modules/home/penguin-mail/default.nix": r'^  version = "([^"]+)";',
         "flake.nix": flake_tag("c9dev/penguin-mail")},
        {"modules/home/penguin-mail/default.nix": [
            Source("-macos-arm64-unsigned.zip", "https://github.com/c9dev/penguin-mail/releases/download/v{version}/penguin-mail-{version}-macos-arm64-unsigned.zip"),
        ]},
    ),
    Pin(
        "mtplx", "same-major", github_latest("youssofal/MTPLX"),
        {"modules/home/mtplx/package.nix": r'^  version = "([^"]+)";'},
        {"modules/home/mtplx/package.nix": [Source(
            "MTPLX/releases/download",
            "https://github.com/youssofal/MTPLX/releases/download/v{version}/MTPLX-{version}.dmg",
        )]},
    ),
    Pin(
        "moshi-hook", "auto", moshi_hook_latest,
        {"modules/home/moshi-hook/package.nix": r'^  version = "([^"]+)";'},
        {"modules/home/moshi-hook/package.nix": [Source(
            "cdn.getmoshi.app/hook",
            "https://cdn.getmoshi.app/hook/v{version}/moshi-hook_Linux_x86_64.tar.gz",
        )]},
    ),
    Pin(
        "flectar-mail", "auto", github_latest("flectar/mail"),
        {"modules/home/flectar-mail/default.nix": r'^  version = "([^"]+)";'},
        {"modules/home/flectar-mail/default.nix": [Source(
            "flectar/mail/releases/download",
            "https://github.com/flectar/mail/releases/download/v{version}/flectar-mail-{version}-linux-x64.AppImage",
        )]},
    ),
    Pin(
        "tern", "auto", github_latest("stencil-hq/tern"),
        {"modules/home/tern/package.nix": r'^  version = "([^"]+)";'},
        {"modules/home/tern/package.nix": [
            Source("-linux-x86_64.tar.gz", "https://github.com/stencil-hq/tern/releases/download/v{version}/Tern-{version}-linux-x86_64.tar.gz"),
            Source("-macos-arm64.zip", "https://github.com/stencil-hq/tern/releases/download/v{version}/Tern-{version}-macos-arm64.zip"),
        ]},
    ),
    Pin(
        "abkit", "auto", abkit_latest,
        {"modules/home/tern/abkit.nix": r'^  release = "([^"]+)";'},
        {"modules/home/tern/abkit.nix": [
            Source("-linux-x64.tar.gz", "https://dl.stencil.so/builds/abkit/{version}-linux-x64.tar.gz"),
            Source("-darwin-arm64.tar.gz", "https://dl.stencil.so/builds/abkit/{version}-darwin-arm64.tar.gz"),
        ]},
    ),
    Pin(
        "ovnfs", "auto", github_latest("stencil-hq/ovnfs"),
        {"modules/home/tern/ovnfs.nix": r'^  version = "([^"]+)";'},
        {"modules/home/tern/ovnfs.nix": [
            Source("_linux_amd64.tar.gz", "https://github.com/stencil-hq/ovnfs/releases/download/v{version}/ovnfs_{version}_linux_amd64.tar.gz"),
            Source("_darwin_arm64.tar.gz", "https://github.com/stencil-hq/ovnfs/releases/download/v{version}/ovnfs_{version}_darwin_arm64.tar.gz"),
        ]},
    ),
    # The herdr-chat mod in chat.nix is pinned to a commit that was read, and
    # stays put; building it loads the mod in the bumped app (build-moving.sh).
    Pin(
        "herdr-app", "auto", herdr_release_latest("app"),
        {"modules/home/herdr-app/package.nix": r'^  version = "([^"]+)";'},
        {"modules/home/herdr-app/package.nix": [
            Source("herdr-app-linux-x86_64", "https://releases.herdr.dev/app/{version}/herdr-app-linux-x86_64.tar.gz"),
            Source("herdr-app-macos-aarch64", "https://releases.herdr.dev/app/{version}/herdr-app-macos-aarch64.tar.gz"),
        ]},
    ),
    Pin(
        "herdr-core", "auto", herdr_release_latest("core"),
        {"modules/home/herdr-app/core.nix": r'^  version = "([^"]+)";'},
        {"modules/home/herdr-app/core.nix": [
            Source("herdr-core-linux-x86_64", "https://releases.herdr.dev/core/{version}/herdr-core-linux-x86_64.tar.gz"),
            Source("herdr-core-macos-aarch64", "https://releases.herdr.dev/core/{version}/herdr-core-macos-aarch64.tar.gz"),
        ]},
    ),
    Pin("herdr", "auto", github_latest("herdrdev/herdr"), {"flake.nix": flake_tag("herdrdev/herdr")}),
    # Homebrew's CLI must stay at least as new as the hourly-updated taps.
    Pin("brew", "same-major", github_latest("Homebrew/brew"), {"flake.nix": flake_tag("Homebrew/brew", "")}),
    # Boot-critical Secure Boot tooling: always a human decision.
    Pin("lanzaboote", "manual", github_latest("nix-community/lanzaboote"), {"flake.nix": flake_tag("nix-community/lanzaboote")}),
    # The Mac's backup binary holds Full Disk Access, which macOS ties to its
    # exact bytes: a new version has to be granted again by hand.
    Pin(
        "restic-macos", "manual", github_latest("restic/restic"),
        {"modules/darwin/backup/default.nix": r'^  resticVersion = "([^"]+)";'},
    ),
    Pin(
        "jellyfin-mpv-shim", "same-major", github_latest("jellyfin/jellyfin-mpv-shim"),
        {
            "flake.nix": flake_tag("jellyfin/jellyfin-mpv-shim"),
            "homes/x86_64-linux/tom@nixos/default.nix": r'jellyfin-mpv-shim\.overridePythonAttrs \(old: \{\n    version = "([^"]+)";',
        },
    ),
    Pin(
        "jellyfin-apiclient-python", "same-major", github_latest_tag("jellyfin/jellyfin-apiclient-python"),
        {
            "flake.nix": flake_tag("jellyfin/jellyfin-apiclient-python"),
            "homes/x86_64-linux/tom@nixos/default.nix": r'jellyfin-apiclient-python\.overridePythonAttrs \(_: \{\n    version = "([^"]+)";',
        },
    ),
    Pin(
        "python-mpv-jsonipc", "same-major", github_latest("iwalton3/python-mpv-jsonipc"),
        {
            "flake.nix": flake_tag("iwalton3/python-mpv-jsonipc"),
            "homes/x86_64-linux/tom@nixos/default.nix": r'python-mpv-jsonipc\.overridePythonAttrs \(_: \{\n    version = "([^"]+)";',
        },
    ),
    Pin("default-shader-pack", "same-major", github_latest("iwalton3/default-shader-pack"), {"flake.nix": flake_tag("iwalton3/default-shader-pack")}),
]

# Catppuccin regenerates this export in place under a rolling release tag. The
# Helium module's generator rejects an export that lost a selected style, and
# build-moving.sh builds helium-browser, so a bad regeneration fails CI.
ROLLING = [
    Rolling(
        "catppuccin-userstyles-export", "modules/home/helium/default.nix",
        "https://github.com/catppuccin/userstyles/releases/download/all-userstyles-export/import.json",
    ),
]


def major(version: str) -> int:
    return int(re.match(r"\d+", version).group())


def prefetch(url: str) -> str:
    result = subprocess.run(
        ["nix", "store", "prefetch-file", "--json", url],
        check=True, capture_output=True, text=True,
    )
    return json.loads(result.stdout)["hash"]


def replace_version(text: str, pattern: str, new: str, path: str) -> str:
    match = re.search(pattern, text, re.MULTILINE)
    if not match:
        raise RuntimeError(f"{path}: pattern {pattern!r} no longer matches")
    return text[: match.start(1)] + new + text[match.end(1):]


def hash_pattern(marker: str) -> str:
    return rf'(url = "[^"\n]*{re.escape(marker)}[^"\n]*";\n\s*hash = ")([^"]+)(";)'


def replace_hash(text: str, marker: str, new_hash: str, path: str) -> str:
    updated, count = re.subn(hash_pattern(marker), lambda m: m.group(1) + new_hash + m.group(3), text)
    if count != 1:
        raise RuntimeError(f"{path}: expected one url/hash pair for {marker!r}, found {count}")
    return updated


def open_issue(title: str, body: str, supersedes: str | None = None) -> None:
    """File `title` once. `supersedes` is a title prefix: older open issues
    carrying it are closed, so a pin has one open issue however many releases
    upstream ships before someone bumps it."""
    listed = subprocess.run(
        ["gh", "issue", "list", "--state", "open", "--search", f'"{supersedes or title}" in:title',
         "--json", "number,title"],
        check=True, capture_output=True, text=True,
    ).stdout
    issues = json.loads(listed)
    if not any(issue["title"] == title for issue in issues):
        subprocess.run(["gh", "issue", "create", "--title", title, "--body", body], check=True)
    for issue in issues if supersedes else []:
        if issue["title"].startswith(supersedes) and issue["title"] != title:
            subprocess.run(
                ["gh", "issue", "close", str(issue["number"]), "--comment", f"Superseded by: {title}"],
                check=True,
            )


def current_version(pin: Pin) -> str:
    path, pattern = next(iter(pin.versions.items()))
    match = re.search(pattern, (ROOT / path).read_text(), re.MULTILINE)
    if not match:
        raise RuntimeError(f"{path}: pattern {pattern!r} no longer matches")
    return match.group(1)


def downloadable(url: str) -> bool:
    request = urllib.request.Request(url, method="HEAD", headers={"User-Agent": "tomkoreny-home-ci"})
    try:
        urllib.request.urlopen(request, timeout=60).close()
    except urllib.error.HTTPError as error:
        # Only a definite "gone" counts; outages and rate limits are raised so
        # a transient error never moves a pin the run just reverted.
        if error.code in (404, 410):
            return False
        raise
    return True


def bump(pin: Pin) -> str | None:
    current = current_version(pin)
    latest = pin.latest()
    if not re.match(r"\d", latest):
        raise RuntimeError(f"unexpected upstream version {latest!r}")
    if latest == current:
        return None
    if pin.policy == "manual" or (pin.policy == "same-major" and major(latest) != major(current)):
        open_issue(
            f"Update pinned {pin.name} to {latest}",
            f"`{pin.name}` is pinned to `{current}`; upstream's latest release is `{latest}`.\n\n"
            f"Its policy is `{pin.policy}`, so the scheduled update does not move it automatically. "
            f"Pinned in: {', '.join(f'`{path}`' for path in pin.versions)}.",
            supersedes=f"Update pinned {pin.name} to ",
        )
        return None

    edits: dict[str, str] = {}
    for path, pattern in pin.versions.items():
        edits[path] = replace_version(edits.get(path) or (ROOT / path).read_text(), pattern, latest, path)
    for path, sources in pin.sources.items():
        for source in sources:
            new_hash = prefetch(source.url.format(version=latest))
            edits[path] = replace_hash(edits.get(path) or (ROOT / path).read_text(), source.marker, new_hash, path)
    for path, text in edits.items():
        (ROOT / path).write_text(text)
    return f"{pin.name} {current} -> {latest}"


def refresh(download: Rolling) -> str | None:
    text = (ROOT / download.path).read_text()
    match = re.search(hash_pattern(download.url), text)
    if not match:
        raise RuntimeError(f"{download.path}: no url/hash pair for {download.url!r}")
    current = match.group(2)
    latest = prefetch(download.url)
    if latest == current:
        return None
    (ROOT / download.path).write_text(replace_hash(text, download.url, latest, download.path))
    return f"{download.name} {current} -> {latest}"


def rebump_if_gone(pin: Pin) -> str | None:
    """Re-apply a reverted bump whose old release upstream no longer serves."""
    current = current_version(pin)
    urls = [source.url.format(version=current) for sources in pin.sources.values() for source in sources]
    if all(downloadable(url) for url in urls):
        return None
    return bump(pin)


def check_all(items: list, check) -> list[str]:
    changed, failed = [], []
    for item in items:
        try:
            result = check(item)
        except Exception as error:  # one broken upstream must not block the rest
            print(f"::warning::{item.name}: {error}", file=sys.stderr)
            open_issue(
                f"Pin check failing for {item.name}",
                f"The scheduled update could not check or bump `{item.name}`:\n\n```\n{error}\n```",
            )
            failed.append(item.name)
            continue
        if result:
            print(result)
            changed.append(result)
    if failed:
        print(f"::warning::could not check: {', '.join(failed)}", file=sys.stderr)
    return changed


def write_summary(variable: str, lines: list[str]) -> None:
    summary = os.environ.get(variable)
    if summary:
        Path(summary).write_text("".join(f"{line}\n" for line in lines))


def main(args: list[str]) -> int:
    if args not in ([], ["--after-revert"]):
        print("usage: bump-pins.py [--after-revert]", file=sys.stderr)
        return 2
    if args:
        write_summary("ROLLING_SUMMARY", check_all(ROLLING, refresh) + check_all(PINS, rebump_if_gone))
    else:
        write_summary("BUMP_SUMMARY", check_all(PINS, bump))
        write_summary("ROLLING_SUMMARY", check_all(ROLLING, refresh))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
