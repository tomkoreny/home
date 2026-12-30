<!-- markdownlint-disable MD013 -->

# Desktop widgets

The desktop shell is split into three Quickshell configurations:

- `tom-bar` provides the multi-monitor bar, launcher, timers, Notion tasks,
  work tasks, and notifications.
- `tom-osd` provides volume and brightness indicators, the media popup, and the
  session menu.
- `tom-sky` draws the [wallpaper](#wallpaper).

All are Linux-only Home Manager modules. The data helpers behind the timers,
Notion tasks, and work tasks live in `modules/home/bar-backends/` and are
shared with the macOS bar (see [macOS bar](#macos-bar)). Shared colours and
fonts come from `lib/common/default.nix`; see [theming.md](theming.md) before
adding another hard-coded visual convention.

## Quick reference

| Surface | Open or use it | Main implementation |
| --- | --- | --- |
| Application launcher | `Super + R` | `Launcher.qml`, `LauncherData.qml` |
| AI launcher | `Super + A` or `? question` | `Launcher.qml`, `LauncherData.qml` |
| Agents | `Super + H` or click π in the bar | `BarPanel.qml`, `AgentService.qml`, `bar-backends/panels.py` |
| Calendar, weather, and past notifications | `Super + K` or click the centre of the bar | `BarPanel.qml`, `NotificationHistory.qml`, `bar-backends/calendar-evolution.py`, `bar-backends/weather.py` |
| Herdr panes | `h query` in the launcher | `Launcher.qml`, `LauncherData.qml` |
| Cameras | `Super + U` or `cam query` | `Launcher.qml`, `LauncherData.qml` |
| Clipboard history | `Super + Shift + V` or `clip query` | `Launcher.qml`, `LauncherData.qml` |
| Bar panels | Click the agents, timers, AI limits, tasks, or a warning in the bar | `BarPanel.qml`, `bar-backends/panels.py` |
| Timer creation | Click the timer in the bar or enter `timer 20m pasta` | `BarPanel.qml`, `TimerService.qml`, `timer-backend.py` |
| Notion task manager | `Super + T` | `TodoManager.qml`, `notion-todos.py` |
| Direct task capture | `Super + Shift + T` | `TodoManager.qml`, `notion-todos.py` |
| Work task manager | `Super + W` | `WorkTaskManager.qml`, `WorkTaskService.qml`, `work-tasks.py`, `mantis_tasks.py` |
| Notification centre | `Super + N` or click the centre of the bar | `CentreIsland.qml`, `NotificationHistory.qml`, `Notifications.qml` |
| Sound popover | Click the volume in the bar | `VolumePopup.qml` |
| Arctis headset settings | Click the headset battery icons in the bar | `HeadsetSettingsPopup.qml`, `HeadsetService.qml`, `arctis.py` |
| Session menu | `Super + Escape` or click the power icon | `modules/home/quickshell-osd/shell.qml` |
| Volume OSD | Audio volume and mute keys | `modules/home/quickshell-osd/` |
| Brightness OSD | Monitor brightness keys | `modules/home/quickshell-osd/` |
| Media popup | Track or playback-state change | `modules/home/quickshell-osd/shell.qml` |

The shortcuts are declared in
`modules/home/hyprland/config/hyprland/main.lua`. Home Manager explicitly
refreshes the camera, clipboard, and task bindings in the running compositor
because reloading that Lua configuration otherwise retains the old callbacks.

## Bar

`modules/home/quickshell-bar/shell.qml` creates one 36-pixel top bar on every
connector listed in `tomkoreny.quickshell-bar.outputs`.

### Workspace island

Every configured output gets a workspace island on the left. It shows only the
positive-numbered Hyprland workspaces assigned to that monitor, each with the
logos of the programs on it. A dot on a logo means unread messages there. Click a
workspace to activate it.

When a workspace contains exactly one window, the bar uses a black background
and removes the capsules. With zero or multiple windows, the bar remains
transparent around frosted glass capsules. The glass is Hyprland's blur, which
`main.lua` turns on for the bar's layers only and off for every window.

### Centre

The middle of `primaryOutput` shows the date and time. While the Arctis base
answers, its OLED shows both and only a small bell stays here. An appointment
about to start takes the place of the date. A new notification grows out of this
capsule (see [Notifications](#notifications)). Click it to open the calendar
panel, or an announced appointment to join its call, where a right click still
opens the panel. Middle-click to toggle seconds; hover for the full date.

### Primary status island

Only `primaryOutput` gets the right-hand status capsules; while a video fills
that screen they move to a side one. Levels and activity are drawn as small
shapes and task counts as numbers. Opening an item's panel shows its exact
numbers, and `qs -c tom-bar ipc call panel numbers` keeps all of them on until it
is called again. When the row would run into the centre, warnings shrink to their
sign first, and then the tray folds behind a button.

The items are ordered as follows:

| Widget | Display | Interaction |
| --- | --- | --- |
| Connection | `Offline`, `Slow`, or `VPN down` after three bad samples in a row; hidden otherwise | Click for the latency and the state of each VPN, which is read from the local routes and does not show whether the peer answers. |
| Homelab | A warning while a critical alert fires; hidden otherwise | Click for every firing alert; one opens in Grafana. |
| NixOS upgrade | Red `upgrade` when the last hourly auto-upgrade failed, or `no upgrade` when none has finished for 24 hours or no status record exists three hours after boot; hidden otherwise | Click to open its panel, which leads to the `nixos-upgrade.service` journal; hover for the first Nix error, the revision the run was for, and the time of the last successful upgrade. |
| Desktop backup | Red `backup` when the last nightly restic backup failed, or `no backup` when none has finished for 50 hours; hidden otherwise | Click to open its panel, which leads to the `restic-backups-desktop.service` journal; hover for the first error and the time of the last successful backup. |
| Herdr | A dot for each working and each blocked agent across the Herdr TUI, the Herdr app, and Tern | Lights up for five seconds when an agent finishes while nobody is looking at it. Click to open the agents panel; hover for how many are in each state. |
| Timers | A ring and the remaining time of the next timer; hidden without one, when `timer 20m pasta` in the launcher still adds one | Click to open the timers panel. |
| AI limits | What is left of the OpenAI Codex and Claude limits as a level each, with a notch for how much of the period is left; one the provider does not report is left out | Click to open the limits panel, whose refresh button invalidates OMP usage; hover for every reported limit and exact reset time. |
| Notion tasks | Today count and, when non-zero, overdue count | Click to open the tasks panel; hover for freshness or cache errors. |
| Work tasks | Briefcase and actionable assigned count; hidden at zero | Click to open the work tasks panel; hover for provider and freshness. |
| System | A graph of the processor and a level for the memory | Click for both in numbers and for the graphics card. |
| Playing | Cover and progress of what is playing; hidden otherwise | Click to pause or go on; middle-click to skip; hover for the title and artist. |
| Audio | PipeWire default-sink volume and mute state, then the Arctis headset battery while the headset is on and the spare battery charging in its base | Click the volume to open the sound popover; middle-click to toggle mute; click a battery to open the Arctis settings; hover for the volume and both batteries. |
| In use | An orange dot while a program uses the microphone or the screen is shared; hidden otherwise | Hover for which program; click to open the sound popover. |
| System tray | Quickshell system-tray items | Left click activates, middle click performs secondary activation, and right click opens the nested menu. |
| Session | Power glyph | Click to open the session menu. |

Everything that moves on its own follows the slow clock in `Pulse.qml`. An
ordinary QML animation that never ends redraws the bar at the screen's own rate,
and each redraw makes Hyprland compose that screen again, which costs more than
the bar.

Herdr and Tern are sampled every two seconds by one `bar-panels watch`, which
`AgentService.qml` keeps running. Tern's count includes agents on other machines
its windows show. With every Tern window closed, only this machine's agents
count, and one waiting for an answer counts as idle.

AI limits and the compact Notion task list refresh every five minutes; clicking
either widget refreshes it immediately.
The Notion background refresh is intentionally the small `widget` query: Tom's
incomplete tasks due within a week. The count and the desktop panel use those due
today or earlier. Unassigned and All tasks are fetched only when those manager
tabs open.

The upgrade and backup widgets each read a status file that the unit's stop hook
rewrites after every run: `/var/lib/nixos-upgrade-status/status.json` (see
`systems/x86_64-linux/nixos/default.nix`) and `/var/lib/desktop-backup/status.json`
(see `modules/nixos/desktop-backup`). The files are checked once a minute. A new
failure streak also sends one critical desktop notification; later failures of
the same streak stay quiet.

The upgrade record also names the commit the run was for as `revision`: the
full SHA of `main` the run resolved, or `null` when the run stopped before it
resolved one. The tooltip and the failure notification show its first seven
characters, or `revision unknown` for `null`; a record written before the field
existed shows no revision. A missing or unreadable upgrade record stays hidden
for three hours after boot, then shows `no upgrade` with the same weight as a
stale record and, like it, without a notification. The backup widget still
hides a missing record.

### Panels

The agents, timers, AI limits, Notion tasks, work tasks, clock, and warnings each open
a panel under their bar item. A second click, a click elsewhere, or `Escape`
closes it, and a click on another item opens that one instead. The same panels
open on macOS: `bar-backends/panels.py` describes what each shows and carries
out its commands, and `BarPanel.qml` here and `mac-bar/page/sheet.js` there draw
that description with the same sizes. Change the two together.

| Panel | Shows | Actions |
| --- | --- | --- |
| agents | agents of the Herdr TUI, the Herdr app, and Tern in one list: waiting for you, working, finished but not seen yet, idle. One that waits or has finished shows its last message (Tern only), the others their folder. Terminals without an agent are listed only while a search matches them | click or `Enter` opens it where it runs: a TUI pane with `herdr-view` in Ghostty, the others in their app, which comes forward |
| timers | each timer with its remaining time | the field (`20m pasta`) or a preset adds one; buttons pause, resume, and cancel |
| AI limits | every limit of every account with what is left and when it resets | refresh runs `omp usage invalidate` |
| Notion tasks | overdue tasks, today's, those of the next seven days, and those completed today from this machine | the field adds a task (see [Capture](#capture) for its tokens); the checkbox completes or reopens; the title opens Notion |
| work tasks | actionable tasks with their status | the title opens the issue; refresh |
| clock | a month, with a dot under each day that has events, and the events of the next two weeks; on Linux also the weather and past notifications | a day lists its own events, and picking it again or the month's name goes back; an event with a video call opens the call |
| upgrade, backup | age, revision, first error line, and last success of the unit | runs the unit again, or opens its log |

The search in the agents panel ignores case and diacritics. `Down` and `Up`, or
`Ctrl + N` and `Ctrl + P`, move through the rows and `Enter` opens the
highlighted one. In the calendar the arrow keys move from day to day, `Page Up`
and `Page Down` turn the month, and `Home` goes back to today.

#### Calendar events

No account is configured for the bar: it shows the calendars that are ticked in
Evolution on Linux and in the Calendar app on the Mac. Untick one there to keep
it out. An event that several calendars carry is listed once, and cancelled ones
are left out. A `bar-calendar` collector writes the events, from the start of last
month to six months after this one, to `~/.cache/bar-backends/calendar.json`:

- On Linux `bar-calendar.timer` runs `calendar-evolution.py` every 15 minutes. It
  asks Evolution's data server to refresh first and names the accounts that could
  not be reached in the panel.
- On the Mac the launchd agent `org.nix-community.home.bar-calendar`
  (`calendar-macos.m`) keeps running and writes whenever a calendar changes. macOS
  asks once whether Bar Calendar may read the calendars; the answer is under
  System Settings, Privacy & Security, Calendars. It asks again when the program
  itself changes, which is why it is separate from `mac-bar`. Its log is
  `~/Library/Logs/bar-calendar.log`.

#### Weather

On Linux `bar-weather.timer` runs `weather.py` every 15 minutes, which writes the
weather in Prague from [Open-Meteo](https://open-meteo.com/) to
`~/.cache/bar-backends/weather.json` for the calendar panel and the wallpaper.
Its licence, CC BY 4.0, asks for a link where the data is shown; the panel has it.

#### Data

On Linux the task panels are read from the caches of `TodoService.qml` and
`WorkTaskService.qml`, which stay the only ones to ask Notion and the work
provider; opening a panel makes them refresh. `bar-panels <panel>` prints a
panel's description, and `qs -c tom-bar ipc call panel toggle <panel>` opens one
(`herdr` is the agents').

## Launcher

The launcher opens on the currently focused monitor. Without a mode prefix it
searches desktop applications and launches the selected desktop entry through
`uwsm app`.

### Modes

| Prefix | Mode | Example | Enter action |
| --- | --- | --- | --- |
| none | Applications | `ghostty` | Launch the selected application. |
| `=` | Calculator | `= 18 / 3` | Copy the `qalc` result. |
| `u` + space | Unit conversion | `u 10 km to mi` | Copy the `qalc` result. |
| `?` | AI | `? explain zfs snapshots` | Submit the question; after the answer arrives, copy it. |
| `timer` + space | Timer | `timer 20m pasta` | Create the timer and close the launcher. |
| `clip` + space | Clipboard | `clip invoice` | Copy the selected cliphist entry. Image entries load thumbnails lazily. |
| `h` + space | Herdr panes | `h nixos` | Open the selected pane. `Shift + Enter` takes over the pane. |
| `cam` + space | Cameras | `cam door` | Open one Protect stream; the first result opens an automatically arranged grid. |

Direct shortcuts lock the launcher to their respective mode, so the user does
not need to type the prefix.

### Keyboard behavior

- `Down` or `Ctrl + N`: next result.
- `Up` or `Ctrl + P`: previous result.
- `Enter`: activate, submit, or copy the current result.
- `Ctrl + Enter`: keep calculator, conversion, or AI output open after copying.
- `Shift + Enter`: resume a completed AI answer in OMP, or take over the selected
  Herdr pane.
- `Escape`: cancel an active AI request first; otherwise close the launcher.

AI in the launcher is deliberately one-shot. It does not expose tools or a
multi-turn chat UI; `Shift + Enter` hands the stored session to OMP when more
work is needed.

## Timers

Click the timer glyph in the bar to open the timers panel. Enter a duration
followed by an optional name, or use the `5m`, `10m`, `25m`, and `1h` presets.
The panel captures keyboard focus so typing stays in the timer field. Press
`Enter` to create the timer or `Escape` to close the panel and release focus.
Accepted duration units are days, hours, minutes, and seconds and may be
combined:

```text
45s tea
20m pasta
1h 30m deep work
```

Timers cannot exceed seven days. Each row can be paused, resumed, or cancelled.
When a timer expires, the service sends a persistent critical notification and
plays the configured sound.

Timer state is written atomically to
`~/.local/state/quickshell-bar/timers.json`. It is guarded by a file lock and is
bound to the current boot ID, so stale timers do not resume after a reboot.

## Notion tasks

The Notion database is authoritative. There is no offline write queue: writes
are optimistic in the UI, but a failed request restores the previous task and
shows the error.

### Compact Today panel

The persistent panel below the top-right bar shows up to eight tasks assigned to
Tom and due today or earlier. An unchecked box completes immediately. The task
title opens the Notion page, the refresh button bypasses the five-minute wait,
and Undo is available for eight seconds after a completion.

If Notion is unavailable after a successful prior fetch, the panel keeps the
scoped cache visible and marks it stale.

### Focused manager

`Super + T` opens the manager on the focused monitor. The task count in the bar
opens the smaller [panel](#panels).

- **My tasks** groups open tasks into Overdue, Today, Upcoming, and Inbox.
- **Unassigned** shows incomplete tasks with no assignee and offers **Assign to
  me**.
- **All** shows every incomplete task. Tasks assigned to somebody else are
  read-only and identify their assignee.
- Search filters the currently loaded view locally.

Click an owned task row to edit its title, due date, priority, or three-state
Notion status. The status pill cycles status; the checkbox always completes the
task directly. The external-link action opens the page in Notion.

Completed today is a local journal of tasks completed through Quickshell. Expand
it to inspect a completed task and use its checked box to reopen it with the
status it had before completion. It is not a general query of everything marked
Done in Notion.

### Capture

`Super + Shift + T` focuses capture directly. New tasks default to Tom,
`Not started`, no due date, and no priority. Explicit tokens can be included
anywhere in the input:

| Token | Meaning |
| --- | --- |
| `@today` | Due today. |
| `@tomorrow` | Due tomorrow. |
| `@mon` through `@sun` | Due on the next occurrence, including today. |
| `@YYYY-MM-DD` | Exact due date. |
| `!high`, `!medium`, `!low` | Priority. |

Example:

```text
Send renewal quote @tomorrow !high
```

- `Enter`: create and close.
- `Ctrl + Enter`: create and keep capture open.
- `Tab`: parse the tokens into explicit due-date and priority controls before
  creation.
- `Escape`: close without creating.

### Notion data and local state

The helper discovers the database's title, due, assignee, priority, and status
properties instead of hard-coding their display names. The SOPS secret defined
by `modules/home/quickshell-bar/default.nix` supplies the API token and database
ID; do not put either value in QML or documentation.

Caches and local state:

```text
~/.cache/quickshell-bar/notion-todos.json
~/.cache/quickshell-bar/notion-todos-mine.json
~/.cache/quickshell-bar/notion-todos-unassigned.json
~/.cache/quickshell-bar/notion-todos-all.json
~/.local/state/quickshell-bar/notion-completed.json
```

The four query caches are separate so a broad manager result cannot replace the
small desktop-widget result. Any successful mutation invalidates all four.

## Work tasks

Work tasks are independent of personal Notion tasks. One configured provider is
active at a time; Polaris uses the MantisBT adapter. There is no creation,
assignment editing, commenting, or inline detail view.

`Super + W` opens the manager on the focused monitor; the primary bar's
briefcase opens the smaller [panel](#panels). The shortcut remains available when the count is zero and the bar
indicator is hidden.

- Rows show title and status only. The title opens the provider's canonical URL.
- The status pill opens the provider's permitted workflow actions, not a generic
  completion checkbox. Resolved tasks leave the actionable list.
- Search matches titles and adapter keywords, including issue IDs and projects.
- The provider status filter survives close/reopen within the running session.
- Ordering uses adapter rank, then most recently updated first. Mantis ranks
  sticky issues first, then higher priority, then status.
- Arrow keys select a row; Enter opens it; Tab from the selected row focuses its
  status pill. Escape closes the action menu before closing the manager.

### Freshness and writes

The manager loads its cache immediately, refreshes when opened, and polls every
five minutes. Refresh is also available manually. Failed refreshes preserve the
last successful snapshot, display an error, and disable status writes. There is
no offline write queue.

Status changes are optimistic, serialized, and rolled back on failure. Before a
write, the Mantis adapter rechecks the account, assignment, current status,
project permissions, and configured workflow. The status-only PATCH uses the
fresh issue ETag with `If-Match`; conflicts are not silently retried.

The adapter requires workflow and permission metadata rather than guessing.
It conservatively enforces both generic status-update permission and per-status
thresholds, including the stricter REST restriction present in MantisBT 2.28.4.
Lower-access accounts on older releases may therefore have fewer offered
actions than that older REST endpoint itself accepts.

### Assignment notifications and storage

The first successful sync establishes a silent baseline. Later successful
polls notify only when an issue enters the actionable-assigned set, including
reassignment after an observed departure. Changes away and back between polls
cannot be detected. Other updates do not notify.

Assignment notifications use the existing notification server and DND policy.
They show the assignment event and task title, with an Open action for the
canonical URL.

`work-tasks.py` owns the provider-neutral snapshot and assignment baseline;
`mantis_tasks.py` owns Mantis REST, workflow, and access checks. Cache and baseline
are committed together atomically under:

```text
~/.local/state/quickshell-bar/work-tasks/<provider-config-hash>/state.json
```

The directory is private (`0700`) and the state file is `0600`. State is scoped
to provider configuration and the notification baseline resets silently when
the authenticated account changes.

Enable the widget through `tomkoreny.bar-backends.workTasks` (shared by the
Linux and macOS bars):

```nix
tomkoreny.bar-backends.workTasks = {
  enable = true;
  provider = "mantisbt";
  baseUrl = "https://polaris.i2ginfra.cz";
  label = "Polaris";
  sopsFile = ../../../secrets/polaris/work-tasks.json;
};
```

The encrypted JSON's `token` key becomes a raw, mode-`0400` SOPS secret. Neither
the token nor issue data is placed in QML or the generated Nix-store config.
The installed `work-tasks cache` command is network-free; `work-tasks list`
refreshes the cache and advances the notification baseline. Do not use `list`
as passive inspection while the bar is running: it consumes assignment events.

## Sound popover

Click the volume in the bar to open the sound popover. Middle-click the volume
to toggle mute without opening it.

- **Output** has a mute button, a volume slider, and the output devices.
  Clicking a device makes it the default sink.
- **Input** has the same controls for the default source. The line under the
  slider names the applications recording from it, or says it is not in use.
- **Apps** lists each application playing audio, with its own mute button and
  slider. The section is hidden when nothing is playing.
- **More settings** closes the popover and opens `pavucontrol`.

Drag or click a slider to set a level from 0 to 100 percent, or scroll over it
to move two percent at a time. Quickshell does not treat
`Audio/Source/Virtual` nodes as audio devices, so virtual microphones such as
noise-suppression filters do not appear in the input list.

## Arctis Pro Wireless

The bar talks to the SteelSeries Arctis Pro Wireless base station over its
vendor HID interface, USB `1038:1290`. `arctis.py` is the only process that
opens the device; `HeadsetService.qml` runs it as `arctis watch`. The
`services.udev.packages = [ pkgs.headsetcontrol ]` line in
`systems/x86_64-linux/nixos/default.nix` gives the logged-in user access to it.

The command bytes come from
[Chameth's reverse-engineering notes](https://chameth.com/reverse-engineering-arctis-pro-wireless-headset/),
each checked against the base's own menu. The base answers queries but cannot
report its settings, and it does not tell the PC when its volume knob turns.

### Batteries and power

The helper asks whether the headset is on every two seconds and reads both
batteries every minute. Batteries use the base's own four-bar scale. The bar
shows the headset battery while the headset is on and the spare battery while
one is charging in the base. A spare reading of zero also means the slot is
empty, so it is not shown.

`tomkoreny.quickshell-bar.headsetFallbackSink` names the sink that becomes the
default while the headset is off; on this host it is the VX2705 HDMI output.
Switching off moves the default there, and switching on moves it back. Each
move happens only while the sink it leaves is still the default, so an output
picked by hand is left alone.

### OLED clock

The helper keeps the time, with the day and date under it, on the base's
128x40 OLED. The block moves to a new spot every minute to spread burn-in, and
it stays one pixel clear of the edge. A track change from the active MPRIS
player replaces it for six seconds with the title and artist. Notifications
are not shown there.

### Settings popover

Click a headset battery icon to change the base's settings:

| Setting | Command | Values |
| --- | --- | --- |
| Equalizer preset | `0x2E` | 0 Balanced, 1 Immersion, 2 Performance, 3 Entertainment, 4 Music, 5 Voice, 6 Profile 1 |
| Sidetone | `0x39` | 0 to 9; the base menu shows about `value * 10 / 9` |
| Mic mute LED | `0x3E` | 0 to 10, in tenths of full brightness |
| Auto-off | `0x3C` | 0 for never, otherwise 10-minute steps up to 120 minutes |
| Volume limiter | `0x27` | 0 off, 1 on |
| OLED brightness | `0x85` | 0 to 10 |
| Screen mode | `0x89` | 0 dim, 1 off, 2 screensaver |

Each change applies at once. Changes stay unsaved on the base until the helper
sends the save command, `0x09`, 1.5 seconds after the last change. HeadsetControl
uses `0x90` for this model, which does not persist anything on this firmware.
If the base is unplugged before that save, it drops the change, and the popover
says so.

Because the base cannot report its settings, the popover shows the values last
sent from this PC, kept in `~/.local/state/arctis/settings.json`. Changes made
in the base's own menu do not appear in the popover. There is no known command
for the base's screen timeout.

Run the helper's regression test with Pillow available:

```bash
nix shell --impure --expr 'with import <nixpkgs> {}; python3.withPackages (p: [ p.pillow ])' \
  -c python3 modules/home/quickshell-bar/test_arctis.py
```

## Notifications

Quickshell is the notification server while the bar module is enabled; with the
module disabled, this configuration runs no notification server.

A notification grows out of the centre of the bar on the primary output and stays
for seven seconds. Hover pauses that timeout. Critical ones remain until
dismissed.

The notification centre is the part of the calendar panel beside the month. It
retains up to 50 entries in memory. Opening it marks all entries read. It
provides:

- the notification's default action by clicking its card;
- per-card dismissal;
- **Clear all**;
- **DND**, which suppresses normal notifications but still allows critical ones;
- `Escape` or a click outside the panel to close.

The badge in the centre is the unread count, not the total retained history
count.

## Wallpaper

`modules/home/sky-wallpaper/` draws one landscape across the three monitors as
the Quickshell process `tom-sky`, run by `quickshell-sky.service`.
`tomkoreny.sky-wallpaper.outputs` says which part goes on which connector. The
light follows the real height of the sun over Prague, and clouds, rain, snow, fog,
storms, and wind follow the [weather](#weather).

Petals, rain, and snow move only on an empty workspace, and nothing is drawn on a
monitor that one window fills or that is off. hyprpaper stays behind it with the
still picture for when it is not running.

```bash
qs -c tom-sky ipc call sky status
qs -c tom-sky ipc call sky preview rain 1320   # rain at 22:00
qs -c tom-sky ipc call sky live                # back to the real sky
qs -c tom-sky ipc call sky setReducedMotion true
```

## OSD and session overlays

`modules/home/quickshell-osd/` is a separate Quickshell process named `tom-osd`.
It is pinned to `tomkoreny.quickshell-osd.output`.

### Volume and brightness

The media keys call the `desktop-osd` controller:

- volume changes the PipeWire default sink by five percent and displays the
  resulting value or mute state;
- brightness changes VCP code 10 on the monitor selected by
  `monitorSerial`, verifies the DDC write, and displays the resulting percentage;
- concurrent DDC brightness writes are serialized with a runtime lock.

The microphone-mute key controls the PipeWire default source directly and does
not currently show an OSD.

### Media popup

Track and playback-state changes show a three-second popup with album art,
title, artist, player identity, progress, duration, and play/pause state. Player
selection prefers an active Jellyfin MPV Shim instance, then a playing player,
then a player with track metadata, then the first MPRIS player.

Media-key routing follows the same intent: use Jellyfin MPV Shim while it is
Playing or Paused; otherwise ignore that shim and target another player.

### Session menu

The full-screen session overlay offers Sleep, Reboot, Windows, and Shutdown.
Sleep runs immediately. Reboot, Windows, and Shutdown require a second
confirmation step. Windows runs `systemctl reboot --boot-loader-entry=auto-windows`:
one boot into systemd-boot's Windows entry, after which the default is NixOS
again. Arrow-key focus navigation, Enter, mouse activation, outside click, and
Escape are all supported.

## macOS bar

`modules/home/mac-bar/` is the bar on macOS. Quickshell needs Wayland layer-shell
and Hyprland IPC, so the look is drawn again there and the data side is shared:
the same `notion-todos`, `work-tasks`, `quickshell-timer`, and `bar-panels`
helpers from `modules/home/bar-backends/`, plus `herdr api snapshot`,
herdr-core's socket for the Herdr app's agents, and `omp usage --json`.
`tomkoreny.mac-bar.enable = true` in `homes/aarch64-darwin/tom@macos` turns it on;
it enables `tomkoreny.bar-backends` itself and reads
`tomkoreny.bar-backends.workTasks` for the work provider.

The launchd agent `org.nix-community.home.mac-bar` runs one program,
`mac-bar.m`. It owns three windows, and passes messages
between its web pages and `feed.py`, which keeps running and prints a line when
something has changed. `page/strip.html` is the bar, `page/sheet.html` is what
opens from it, and `page/sky.html` is the wallpaper. Its log is
`~/Library/Logs/mac-bar.log`. The bar follows light and dark mode; the notch and
what grows out of it stay black.

The glass of the capsules is in `sky.html`, because the frosted materials of
macOS hide nearly all of the wallpaper. It blurs what is behind a capsule and
makes it only as light or dark as the bar's text needs, measured under each one.

Clicking an agent on another machine opens the `tern://omp` link that Tern's
"Copy link to chat" makes, because `tern focus` takes only the blocks of its own
machine. `tern ctl state` says what that machine is called in the link.

The wallpaper is the [Linux one](#wallpaper) on the main display, with the same
pictures and shaders, under the icons on the desktop. It is drawn once for each
change of the sun or the weather. Petals, rain, and snow move only on an empty
workspace, and not in Low Power Mode. Until it is drawn, and on other displays,
macOS shows its own.

On the left are the AeroSpace workspaces of the main display (occupied or visible
ones; click to switch; hidden when AeroSpace is off, see
[desktop-setup.md](desktop-setup.md#macos-aerospace-tiling)) with the logos of
their programs, and a dot on one whose Dock icon has a badge. The date and time
stand on both sides of the notch and are black like it. An appointment takes the
place of the date from ten minutes before it. When the focused workspace has
exactly one tiled window, the bar turns solid black and the capsules go, like
`singleWindowMode` on Linux; it then extends one point over the window's top edge
to hide the thin grey line. Without a notch the bar is 36 points high and the
date and time are one more capsule.

On the right are the warnings, agents, timers, AI limits, Notion tasks, work
tasks, and the battery, which is yellow in Low Power Mode and red when low. A
click opens the item's panel under it, one of the [panels](#panels) of the Linux
bar, with these differences:

- The upgrade item appears only when the last auto-upgrade run failed
  (`upgrade`), or none has finished for 24 hours or no status record exists two
  hours after boot (`no upgrade`); without a record its panel points at the log.
  The log is `~/Library/Logs/auto-upgrade.log`, opened in `less` in Ghostty.
- The backup item appears only when the last backup run failed or left files out
  (`backup`) or none has finished for a week, or yet (`no backup`). Its log is
  `/var/log/mac-backup.log`.
- The backup cannot be run again from its panel, as that takes root on the Mac.

`mac-bar toggle <widget>` opens a panel from a key or a shell, and
`mac-bar refresh <widget>` has one gathered again, as AeroSpace does with `spaces`.
The docstring of `panels.py` lists the fields of a panel.

The bar's own notifications grow out of the notch: a finished agent, one that
waits for an answer, a timer that is over, a newly assigned work issue, and the
first failure of an auto-upgrade or backup streak. macOS lets no program read the
notifications of others, so those stay in its own Notification Centre. A click on
the date or time opens the calendar with the weather and past notifications.

The upgrade item reads `~/.local/state/auto-upgrade/status.json`, which the
`org.nixos.auto-upgrade` agent (`modules/darwin/auto-upgrade`) writes after
every finished run in the same shape as the NixOS recorder, including the
`revision` field. The agent takes it from the `At revision <sha>` line that
`scripts/update-home.sh` prints once its pull has succeeded; a run that failed
before that, the pull included, records `null`. Runs it skips are not
recorded: no checkout, a checkout with local changes, or no route to GitHub
after about two minutes of retrying, which is what a wake from sleep looks like
before the network is back. A checkout left dirty or a Mac kept offline
therefore shows up as `no upgrade` after a day, or two hours after boot when
no record has ever been written; that panel points at the log, where skipped
runs leave their reason. The agent is scheduled at minutes
0 and 30 of each hour with `StartCalendarInterval`. On this macOS 27 host,
`StartInterval` agents stayed at `pended nondemand spawn = interval` without
running; a side-by-side calendar-scheduled probe ran three times. The agent
starts the script as `/nix/var/nix/profiles/system/sw/bin/darwin-auto-upgrade`
rather than by store path, so its plist does not change when the script does
and a switch it runs no longer reloads, and kills, the agent mid-activation.
Not ported: the task manager and editing views, work status transitions, and
the launcher.

The module sets the native menu bar to auto-hide (`_HIHideMenuBar`), turns on
its background (`SLSMenuBarUseBlurredAppearance`, System Settings' "Show menu
bar background") so the revealed bar covers ours instead of drawing its text over
it. macOS only reads those defaults at login, so the `applyMenuBarHiding`
activation step applies them live: it
posts `AppleInterfaceMenuBarHidingChangedNotification` and calls SkyLight's
`SLSSetMenuBarUseBlurredAppearance`. The native menu bar, Control Center, and
app menus slide in when the mouse touches the top edge.

The pages are plain files, so most of a change can be looked at in any WebKit
browser without a Mac: `tomkoreny.mac-bar.pages` builds them on Linux too, and a
page only needs a `webkit.messageHandlers.bar` that plays the program's part.

## Configuration

The active host config enables the modules in
`homes/x86_64-linux/tom@nixos/default.nix`. A generic configuration is:

```nix
tomkoreny.quickshell-bar = {
  enable = true;
  outputs = [ "DP-1" "DP-2" ];
  primaryOutput = "DP-2";
  headsetFallbackSink = "alsa_output.pci-0000_01_00.1.hdmi-stereo";
};

tomkoreny.quickshell-osd = {
  enable = true;
  output = "DP-2";
  monitorSerial = "MONITOR-SERIAL";
};
```

`primaryOutput` must be present in `outputs`; both modules reject empty required
values during evaluation. New QML files must be added to the corresponding
`xdg.configFile` set and git-tracked before evaluating the flake.

## IPC and operations

Useful direct calls:

```bash
qs -c tom-bar ipc call launcher toggle
qs -c tom-bar ipc call launcher ai
qs -c tom-bar ipc call launcher clipboard
qs -c tom-bar ipc call launcher herdr
qs -c tom-bar ipc call launcher cameras
qs -c tom-bar ipc call panel toggle timers
qs -c tom-bar ipc call volume popup
qs -c tom-bar ipc call headset settings
qs -c tom-bar ipc call todos toggle
qs -c tom-bar ipc call todos capture
qs -c tom-bar ipc call workTasks toggle
qs -c tom-bar ipc call notifications toggle
qs -c tom-osd ipc call media reveal
qs -c tom-osd ipc call session reveal
```

Service control and logs:

```bash
systemctl --user restart quickshell-bar.service quickshell-osd.service
systemctl --user status quickshell-bar.service quickshell-osd.service
qs -c tom-bar log -n -t 200
qs -c tom-osd log -n -t 200
```

Safe repository checks after a widget change:

```bash
nix build '.#homeConfigurations."tom@nixos".activationPackage'
nix flake check
```

For an actual UI change, also activate the Home Manager generation, restart the
relevant service, and exercise the changed surface. A successful Nix evaluation
does not prove QML interaction, monitor placement, focus, or compositor input.

## Source map

| File | Responsibility |
| --- | --- |
| `modules/home/bar-backends/panels.py` | Contents and commands of the bar panels on both platforms (`bar-panels`). |
| `modules/home/bar-backends/default.nix` | Shared `tomkoreny.bar-backends` options, SOPS secrets, and the `quickshell-timer`, `notion-todos`, `work-tasks`, and `bar-panels` helper packages, and the calendar collectors' schedules. |
| `modules/home/bar-backends/calendar-evolution.py` | Events of Evolution's calendars for the clock panel (`bar-calendar`, Linux). |
| `modules/home/bar-backends/calendar-macos.m` | Events of the Mac's calendars for the clock panel (`bar-calendar`, macOS). |
| `modules/home/quickshell-bar/AgentService.qml` | Agents of both Herdrs and Tern, from `bar-panels watch`. |
| `modules/home/quickshell-bar/default.nix` | Home Manager options, substitutions, installed QML, and `quickshell-bar.service`. |
| `modules/home/quickshell-bar/shell.qml` | Services, component wiring, and `tom-bar` IPC. |
| `modules/home/quickshell-bar/DesktopBar.qml` | The bar's window: which capsules it shows, their order, and how they fold. |
| `modules/home/quickshell-bar/CentreIsland.qml` | Date, time, and the next appointment, and the notifications that grow out of them. |
| `modules/home/quickshell-bar/WorkspaceStrip.qml` | Workspaces with program logos and unread dots. |
| `modules/home/quickshell-bar/Look.qml` | The bar's colours, by whether it is light behind it. |
| `modules/home/quickshell-bar/Pulse.qml` | The slow clock for everything that moves on its own. |
| `modules/home/bar-backends/weather.py` | Weather for the calendar panel and the wallpaper (`bar-weather`, Linux). |
| `modules/home/sky-wallpaper/` | The wallpaper: scenes, shaders, and `quickshell-sky.service`. |
| `modules/home/quickshell-bar/Launcher.qml` | Launcher presentation, mode selection, ranking, keyboard behavior, calculator/converter UI. |
| `modules/home/quickshell-bar/LauncherData.qml` | Clipboard, Herdr, camera, and AI provider processes. |
| `modules/home/quickshell-bar/TimerService.qml` | Timer queue, ticking, expiry notification, and sound. |
| `modules/home/quickshell-bar/BarPanel.qml` | The panels under the bar items, drawn from what `panels.py` describes. |
| `modules/home/quickshell-bar/VolumePopup.qml` | Sound popover: volume, mute, device choice, recording apps, and per-app volume. |
| `modules/home/quickshell-bar/HeadsetService.qml` | Runs `arctis.py`; exposes headset state, batteries, and last-set settings. |
| `modules/home/quickshell-bar/HeadsetAudioSwitch.qml` | Moves the default sink with the headset's power switch. |
| `modules/home/quickshell-bar/HeadsetDisplayFeed.qml` | Sends track changes to the base's OLED. |
| `modules/home/quickshell-bar/HeadsetSettingsPopup.qml` | Arctis base settings popover. |
| `modules/home/quickshell-bar/arctis.py` | Arctis base HID bridge: status, batteries, OLED drawing, and settings with delayed save. |
| `modules/home/bar-backends/timer-backend.py` | Locked, atomic timer state and duration parsing. |
| `modules/home/quickshell-bar/TodoService.qml` | Compact-widget data, five-minute refresh, optimistic completion, and undo. |
| `modules/home/quickshell-bar/TodoPanel.qml` | Persistent Today/Overdue panel. |
| `modules/home/quickshell-bar/TodoManager.qml` | Focused task views, capture, editing, assignment, completion, and reopen UI. |
| `modules/home/bar-backends/notion-todos.py` | Notion schema discovery, queries, mutations, caches, and completion journal. |
| `modules/home/quickshell-bar/WorkTaskService.qml` | Independent work cache, refresh, optimistic status changes, and assignment notifications. |
| `modules/home/quickshell-bar/WorkTaskManager.qml` | Focused work manager, local search, status filter, and workflow action menus. |
| `modules/home/bar-backends/work-tasks.py` | Provider-neutral CLI, atomic snapshot/baseline, and serialized refreshes/writes. |
| `modules/home/bar-backends/mantis_tasks.py` | Mantis REST identity, pagination, workflow/access metadata, ranking, and guarded status-only PATCH. |
| `modules/home/quickshell-bar/Notifications.qml` | Notification server, history, and DND. |
| `modules/home/quickshell-bar/NotificationHistory.qml` | The notification centre in the calendar panel. |
| `modules/home/quickshell-bar/NotificationCard.qml` | One notification with its actions, in the centre and in the history. |
| `modules/home/quickshell-osd/default.nix` | OSD options, `desktop-osd`, and `quickshell-osd.service`. |
| `modules/home/quickshell-osd/shell.qml` | Volume, brightness, media, and session overlays plus `tom-osd` IPC. |
| `modules/home/mac-bar/default.nix` | macOS `tomkoreny.mac-bar` module: the pages and their icons, the program, the feed, the launchd agent, menu bar auto-hide. |
| `modules/home/mac-bar/mac-bar.m` | The program: windows, keyboard, app icons, and what makes the feed look again. |
| `modules/home/mac-bar/feed.py` | Everything the macOS bar shows: schedules, state of each item, panels, notifications. |
| `modules/home/mac-bar/page/strip.js` | The bar itself: workspaces, date and time, capsules. |
| `modules/home/mac-bar/page/sheet.js` | What opens: panels, notifications, and the calendar that grows out of the notch. |
| `modules/home/mac-bar/page/sky.js` | The wallpaper on macOS, drawn with the scenes and shaders of `modules/home/sky-wallpaper/`. |
