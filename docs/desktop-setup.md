# Desktop setup notes

Quick reference for the Hyprland desktop tweaks. Changes live in
`modules/home/hyprland/`, `modules/home/quickshell-bar/` (the bar, launcher,
and notifications), and `homes/x86_64-linux/tom@nixos/default.nix`.

> Pretty version: open `docs/reference.html` in a browser.

Widget reference:
[Quickshell bar, launcher, task, notification, and OSD widgets](widgets.md).

## Keyboard: splitkb Aurora Corne · Miryoku (QWERTY)

The primary keyboard is a **splitkb Aurora Corne** running **Miryoku** in QMK
firmware, **QWERTY** base (`MIRYOKU_ALPHAS=QWERTY`; Colemak-DH is on the Extra
layer). Keymap lives in `~/qmk_userspace/users/miryoku_553`. This shapes every
keybind decision:

- Modifiers are **home-row holds** — Super/GUI, Alt, Ctrl, Shift.
- Numbers and symbols live on **thumb-activated layers** (Num/Sym/Fun).
- Prefer **single-mod binds**, ideally `Super + <letter on the opposite hand>`.
- Chorded mods (`Super+Shift`) and the number row (workspace switching) are
  awkward to press and are candidates for a Miryoku-aware revision.

## Keybindings

| Keys                    | Action                                              |
| ----------------------- | --------------------------------------------------- |
| `Super + B`             | Launch Helium browser                               |
| `Super + H`             | Agents bar panel                                    |
| `Super + K`             | Calendar bar panel                                  |
| `Super + D`             | Proofread selection & rewrite with Czech diacritics |
| `Super + Shift + V`     | Clipboard history (cliphist in the Quickshell launcher) |
| `Super + Shift + M`     | Play a copied YouTube/Twitch link in mpv             |
| `Alt + Shift + M`       | Hand off the current browser video to mpv            |
| `Print`                 | Screenshot a region (saved + copied)                |
| `Super + Print`         | Screenshot a whole monitor (click to pick it)       |
| `Super + Shift + Print` | Screenshot a window (click to pick it)              |

Screenshots use **hyprshot** (→ `~/Pictures` + clipboard). Clipboard history
uses **cliphist**.

## Browser startup

Tom's Helium and Search reopen the windows and tabs left open at quit.
On macOS, use **Cmd+Q** while the windows are still open. Closing a tab
first removes it from the session. With nothing to restore, the browser
opens a new tab. **Caps+B** still opens a new window if Helium is running.

## YouTube in the browser

In Tom's Helium on macOS and NixOS and Search on macOS, use **−** and **+**
beside the playback time or press **<** and **>** to change speed in 0.25×
steps from 0.25× to 4×. Click the speed to return to 1×. On narrow players
the controls sit above the timeline.

Shorts are hidden from navigation, feeds and search. A direct Shorts link
opens the same video in the regular player.

After a rebuild, quit and reopen the browser. On macOS, use **Caps+B** to
start Helium, since a cold start from the Dock skips its extensions.

## YouTube and Twitch in mpv

Enabled for `tom@nixos` through `tomkoreny.web-playback.enable`. The launcher,
native-messaging host, and browser extension live in `modules/home/web-playback/`.
Apply the Home Manager configuration or your normal system rebuild, then fully
exit and relaunch Helium so its declaratively loaded extension is picked up.
There is no need to install a userscript or give the extension your cookies.

- **Browser:** use the player-corner **Play in mpv** button, the extension toolbar
  action, or **Alt + Shift + M**. YouTube's current position transfers; Twitch
  joins the live stream (VODs/clips open without a position transfer). The webpage
  pauses only after mpv reports playback, never just because a process started.
  If you navigate during startup, the reply cannot pause the replacement video.
- **Clipboard:** copy a supported link and press **Super + Shift + M**. YouTube
  timestamps such as `?t=2m` are preserved; playlist parameters are discarded.
  This entry point does not control or pause any browser tab.
- **Terminal:** `web-playback 'https://youtu.be/VIDEO_ID'`, optionally with
  `--start SECONDS`, or `web-playback --clipboard`.

YouTube uses the pinned yt-dlp (including its JavaScript runtime); Twitch uses
Streamlink. Both launch an independent mpv with normal MPRIS media controls and
the `WebPlayback` identity, separate from Jellyfin's queue and camera settings.
Closing the browser does not stop acknowledged playback. Failures are shown on
the page or as a desktop notification for clipboard/terminal launches.

This is guest playback: no account cookies, automatic redirects, watch-history
sync, or recommendation/queue transfer. Keep restricted content in the browser.
YouTube extractor restrictions can still prevent playback. Streamlink may pause
through Twitch ad breaks and may launch its explicitly pinned, isolated Chromium
for integrity checks; it never discovers or drives Helium.

The extension and native host are installed for **Helium only**. Chromium is used
only for isolated verification and Streamlink's integrity checks, not as the
viewing browser. macOS and Terka's profile are not enabled.
Boundary checks: `python3 -B modules/home/web-playback/test_playback.py`.

## Czech diacritics

### 1. Type directly — tap `V+M`, then the letter

A firmware **CZ layer** (`~/qmk_userspace/users/miryoku_553`, branch
`feat/czech-diacritics-layer`) puts every Czech accent on its own QWERTY letter
key via QMK Unicode. The **V+M combo toggles** it on/off; everything else falls
through to the base layer. All 15 letters: á č ď é ě í ň ó ř š ť ú ů ý ž
(u→ů, ú on j, ě on w). Works in GTK/Electron apps (Linux Unicode mode); capital
accents and terminals/Qt need `Super+D`. See `docs/reference.html`.

### 2. Whole phrases / fix-ups — `Super + D`

Highlight any text, press `Super + D`. The `diacritics-fix` script runs the
selection through the authenticated `claude` CLI to add diacritics + fix typos,
then types it back over the selection.

- Script: defined in `modules/home/hyprland/default.nix` (`writeShellScriptBin`).
- Requires the `claude` CLI to be logged in; uses your Claude subscription and
  takes a second or two (a "Proofreading…" notification shows while it runs).

## Text expansion (Espanso)

Tom's Linux session runs Espanso on Wayland. Snippets are declared in
`modules/home/espanso/default.nix`; edit them there and apply the configuration,
not the generated YAML under `~/.config/espanso/`.

| Trigger | Expansion |
| --- | --- |
| `;email` or `;@` | `tom@tomkoreny.com` |
| `;name` | `Tom Koreny` |
| `;web` | `https://tomkoreny.com` |
| `;date` | Current local date, `YYYY-MM-DD` |

For the initial installation, run `sudo nixos-rebuild switch --flake .#nixos`,
then log out completely and back in (or reboot) to pick up the new
`seat0-input` group. Espanso starts with the graphical session.
Check it with `systemctl --user status espanso`.

Permissions live in `modules/nixos/espanso/default.nix`. The unprivileged
daemon can read the event devices and write `/dev/uinput` through the
`seat0-input` group; it is not given the global `input` group or
`CAP_DAC_OVERRIDE`. This does grant other processes running as Tom raw input
access too. Terka's profile and macOS do not enable Espanso.

The keyboard layout is explicitly US, matching the QMK/Hyprland setup.
After connecting a new keyboard, run `systemctl --user restart espanso`;
Espanso's Wayland backend discovers devices at startup.

## macOS: AeroSpace tiling

`tomkoreny.aerospace.enable` (in `homes/aarch64-darwin/tom@macos`) runs
[AeroSpace](https://nikitabobko.github.io/AeroSpace/guide) from
`modules/home/aerospace/` as the launchd agent
`org.nix-community.home.aerospace` (log `~/Library/Logs/aerospace.log`), with
the Hyprland binds above mirrored. Super becomes a held **Caps Lock**:
Karabiner-Elements (Homebrew cask, rule in `~/.config/karabiner/karabiner.json`)
turns it into Ctrl+Alt+Cmd, which leaves Shift for the "move" variants.

| Keys                     | Action                                         |
| ------------------------ | ---------------------------------------------- |
| `Caps + 1…0`             | Workspace 1–10                                 |
| `Caps + Shift + 1…0`     | Move window to workspace 1–10                  |
| `Caps + S` / `+ Shift`   | Workspace S (Hyprland's special workspace) / move there |
| `Caps + arrows`          | Focus left/right/up/down                       |
| `Caps + Shift + arrows`  | Move window left/right/up/down                 |
| `Caps + Q` / `B` / `E`   | New Ghostty window / Helium window / Finder    |
| `Caps + C`               | Close window                                   |
| `Caps + F` / `V` / `J`   | Fullscreen / float toggle / split orientation  |
| `Caps + H` / `T` / `W`   | Agents / Notion tasks / work tasks bar panels  |
| `Caps + K`               | Calendar bar panel                             |
| `Caps + Shift + T`       | Capture a Notion task                          |
| `Caps + L`               | Sleep the displays                             |

Windows start directly under the bar. AeroSpace has no smart gaps, so outer
gaps are 0 everywhere: a lone window fills the screen below the bar, and
several windows keep only a 4 pt gap between each other.

The left end of the bar shows the main display's occupied or visible
workspaces (see [widgets.md](widgets.md#macos-bar)). First-run approvals are
macOS privacy state, so they are granted by hand once: Accessibility for
AeroSpace, and the driver extension plus Input Monitoring for Karabiner. The
nixpkgs AeroSpace build is ad-hoc signed, so its Accessibility grant has to be
renewed after AeroSpace updates. `system.defaults.spaces.spans-displays`
(Displays have separate Spaces off, as the AeroSpace guide recommends) takes
effect after a logout.

## Boot splash and quiet boot

`modules/nixos/boot-splash/` draws the homepage's TK mark on true black: the
face is the shared accent, the underprint is the brand's signal orange, and a
hairline under the mark tracks Plymouth's boot-progress estimate. On shutdown
the orange strike sweeps the hairline instead. The script is `tk.script`; the
mark is rendered from `tk-mark.svg` at build time.

The rest of the module keeps text off the screen. The kernel console log level
is 0, systemd prints only failures, and the `plymouth-quit` unit clears
Plymouth's status override before quitting, which used to leave "Finished
Terminate Plymouth Boot Screen" on the console. Plymouth starts on the
firmware framebuffer and moves to the NVIDIA driver when stage 2 loads it. On
the desktop host, greetd starts Hyprland through `systemd-cat`, so its startup
log goes to `journalctl -t hyprland` instead of the VT.

Do not load the NVIDIA driver in the initrd. Connector names come from a
counter shared by all GPUs, so NVIDIA registering before amdgpu turns
`DP-2`/`HDMI-A-2`/`DP-3` into `DP-1`/`HDMI-A-1`/`DP-2`, and the monitor, bar,
and wallpaper config refer to the old names. Hyprland opens the card through
the udev symlink `/dev/dri/nvidia-dgpu`, because `cardN` also follows load
order.

The kernel's "RDSEED32 is broken" line is hidden, not fixed. The Ryzen 9800X3D
runs BIOS microcode 0x0b404023. linux-firmware ships the fixed 0x0b404035, but
the kernel has no SHA-256 digest for it and will not load it. A board BIOS
update with the fixed microcode removes the notice and re-enables `RDSEED`.

Press `Esc` during boot to see Plymouth's text details. To debug the splash
itself, add `plymouth.debug` to the kernel command line once; the log lands in
`/var/log/plymouth-debug.log`.

## OMP model routing

`modules/home/agents/default.nix` configures Tom's OMP model roles on macOS
and NixOS. Fable 5.2 handles the default conversation at `xhigh` effort.
Opus 5.5 handles deep reasoning, planning, and the `good` vibe-mode workers
at `xhigh`. GPT-6.2 Astra at `xhigh` is the advisor, which reviews the main
agent's turns. GPT-6.2 Sol handles the `fast` workers, commit messages,
session titles, and memory helpers at `high` effort, and image analysis at
`xhigh`. No new token cap is configured.

Sol kept its effort levels in the move from 6.1 to 6.2. A small sample on
2026-11-19 (one session-title prompt and one commit-message prompt, three
runs per level) showed no clear latency benefit from lowering them. At `low`,
`medium`, and `high`, 6.2 Sol answered in 1.3 to 3.9 seconds, with 16 output
tokens for the title and 48 to 73 for the commit message at every level.
Memory helpers, `fast` worker runs, and image analysis were not measured.

The two model-kind roles have no thinking suffix. Lightweight judgments
(`judge`) use Astra; OMP's judgment backend asks for no reasoning and retains
its built-in 4096-token output cap. Image generation (`image`) uses GPT
Image 2 through the same Codex login as Sol and Astra.

The model-keyed quota fallback chains cross between the providers. Fable
falls back to Opus at `xhigh`, then to Astra at `xhigh`. Astra falls back to
Opus at `xhigh`. Opus falls back to Sol at `high` effort. Sol falls back to
Opus at `xhigh`. This also applies to workers, and OMP returns to the
preferred model after the provider cooldown expires.

## Gotcha: new files must be git-tracked

This is a flake on a git repo, so **Nix ignores untracked files**. After adding
a new module/file, `git add` it before `sw`, or the rebuild won't see it.
