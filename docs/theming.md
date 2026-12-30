# Unified theming and accent color

The shared visual theme is Catppuccin Mocha with a true-black background and a
single custom accent color.

## Single source of truth

Change shared colors only in `lib/common/default.nix`:

```nix
stylix.background = "#000000";
stylix.accent = "#219fff";
stylix.accentLight = "#176fb3";
```

Use six-digit `#RRGGBB` values. New themed modules should import
`common.stylix.background` and `common.stylix.accent` instead of hard-coding
another background or accent. For a translucent accent,
`common.stylix.accentWithAlpha` puts an alpha byte in front of it: the
Quickshell bar and OSD (`"#"`, Qt's `#AARRGGBB`) take their accent tints and
borders from it. The macOS bar mixes its own in CSS.

The shared Stylix configuration maps the background to Base16 `base00` and the
accent to `base0D`, the blue and primary accent slot. This propagates them to
Stylix targets on NixOS, nix-darwin, and Home Manager.

Most surfaces are dark-only, so they need `background` and `accent` alone. A few
apps follow the system appearance and cannot be pinned to dark: those pair
Catppuccin Latte with `accentLight`, which is `accent` darkened 30%. The dark
accent only reaches 2.5:1 on Latte's background, below the 3:1 floor these
themes are built with, while `accentLight` reaches 4.7:1 at the same hue.

## Helium website themes

`modules/home/helium/default.nix` imports `common.stylix.accent` and uses it to
generate all browser theme artifacts:

- GitHub and YouTube use the official Catppuccin userstyles with the Catppuccin
  Mocha base replaced by the shared true-black background and their blue and
  accent replaced by the shared accent. YouTube's tab favicon is a red image
  CSS cannot recolor, so the patched Stylus (below) also ships
  `youtube-favicon.js`, which swaps it for the play button in the accent.
- Notion uses the community Catppuccin userstyle with its background, blue, and
  primary accent replaced by the shared values.
- `nextcloud.home.tomkoreny.com` uses the community `byted/catppuccin-nextcloud`
  CSS, scoped to that host and rewritten to use the shared background and accent.
  It targets the Nextcloud 32+ variable schema; the current instance is Nextcloud 34.
- Microsoft Teams (`teams.cloud.microsoft`, `teams.microsoft.com`) uses a style
  written in this repo, because no Catppuccin userstyle for the current Teams
  exists. Teams renders with Fluent UI v9, whose design tokens are CSS custom
  properties on the `.fui-FluentProvider` wrapper rather than `:root`, so the
  style overrides those tokens with `!important`. It ships both flavors, keyed on
  Teams' own `<html>` theme class (`theme-defaultV2` and `theme-darkV2`) instead
  of `prefers-color-scheme`, so the palette stays in step with the base theme
  Teams picked. Set **Settings -> Appearance -> Follow OS theme** in Teams once
  and it tracks the system appearance, which makes the style track it too.
- Dark Reader uses the shared background plus the shared accent for selections
  and scrollbars while acting as the fallback for other websites. It is disabled
  on Teams because the userstyle above handles it there, and on sites with
  native dark themes, because applying its dynamic engine a second time turns
  subtle separators into prominent blue borders.
- `unstyledDomains` in `modules/home/helium/default.nix` lists sites that render
  as served: `localhost`, `tomkoreny.com`, `i2ginfra.cz`, `xcarol.cz`, and all of
  their subdomains. Dark Reader and the global `Stylix Fonts` userstyle skip
  them. Site-specific userstyles still apply, so `nextcloud.home.tomkoreny.com`
  keeps its Catppuccin theme.

The generated GitHub and YouTube styles inline a pinned Catppuccin Less library.
Their upstream auto-update metadata is deliberately removed so an update cannot
replace the custom accent. Update the pinned inputs in Nix instead; see
[Applying a change](#applying-a-change) for how the result reaches Helium.

## Fonts

Font families have the same source of truth in `lib/common/default.nix` under
`common.stylix.fonts`. Helium consumes those values rather than duplicating font
names:

- Web content uses `SFProDisplay Nerd Font` through the generated `Stylix Fonts`
  userstyle.
- `pre`, `code`, `kbd`, and similar elements, including their children, use
  `JetBrainsMono Nerd Font Mono`. So do GitHub's diff cells, its file view lines
  and selection textarea, and the `.text-mono` and `.font-mono` utility classes.
  This rule outranks Dark Reader's font override, so source code stays fixed-width
  when both apply.
- Dark Reader uses the shared sans-serif font on fallback websites.
- The shared serif family is `NewYork Nerd Font`.

The Home Manager Stylix module is enabled on both Linux and macOS and enables
Ghostty's Home Manager module without installing a duplicate package. Ghostty
therefore uses `JetBrainsMono Nerd Font Mono`, the generated `stylix` terminal
palette, and the shared terminal font size. Stylix scales the macOS size by 4/3
to account for Ghostty's 72 DPI macOS baseline versus 96 DPI on Linux.

Tern draws its terminal and code in the shared monospace font and its interface
in the shared sans-serif one. `modules/home/tern/default.nix` merges those three
keys into Tern's own `settings.json` on every activation, so a family picked in
Tern reverts then. A running Tern takes a change with **Reload settings** in its
palette. Font sizes are not managed: they are set in Tern, in pixels.

Chromium does not expose a managed policy for default font families, and Stylix
has no Helium target. Browser chrome therefore continues to use the operating
system UI font (SF Pro on macOS); the generated style controls website content.
See [Applying a change](#applying-a-change) after changing any shared font.

The Linux profiles run on NixOS through either the system-integrated or standalone
Home Manager entry point. `modules/home/stylix/default.nix` explicitly enables
`stylix.targets.qt` and `fonts.fontconfig` for both paths. Upstream otherwise
infers these defaults from `nixosConfig`, which standalone evaluation lacks.
Keep these settings in the shared home module: relying on the system defaults
alone makes a standalone activation remove Qt, Kvantum, and fontconfig files.

## Ghostty

Ghostty follows the system appearance on its own. `modules/home/stylix/default.nix`
sets `theme = light:stylix-light,dark:stylix`, which Ghostty re-resolves live when
the OS appearance changes - no restart, no new window. Stylix generates the dark
half (`stylix`: Catppuccin Mocha on the shared true black); the light half
(`stylix-light`) is defined next to it and lands in
`~/.config/ghostty/themes/stylix-light` through `programs.ghostty.themes`.

The light palette is Catppuccin's own Latte terminal palette - the values it
ships as Ghostty's built-in `Catppuccin Latte` - with Latte blue replaced by
`common.stylix.accentLight` in the normal and bright slot, mirroring how Stylix
maps the shared accent onto base16 `base0D` on the dark side. ANSI 0 is Latte
`subtext1` rather than the background: base16 puts `base00` in that slot, which
only makes sense for a dark scheme.

Two Ghostty rules matter when editing this:

- **Colours must live in the theme files, never in `programs.ghostty.settings`.**
  Ghostty replays the top-level config over the loaded theme, so a top-level
  `background`, `foreground` or `cursor-color` would apply to *both* modes and
  make light mode black. The generated `~/.config/ghostty/config` deliberately
  carries only `background-opacity`, `command`, the fonts and `theme`.
- **Do not set `window-theme`.** With a split theme Ghostty rewrites the default
  `auto` to `system`, which hands the window chrome to the OS. Pinning it to
  `dark` is the one setting that visibly breaks light mode.
- **`settings.theme` needs `lib.mkForce`.** Stylix defines it at normal priority
  and the option coerces to a list, so a second definition concatenates rather
  than conflicting: two `theme =` lines, last one wins in Ghostty, no evaluation
  error. `programs.ghostty.themes` is a plain attrset and needs no override.
- **Home Manager writes only `~/.config/ghostty/config`**, on macOS as well as
  Linux. macOS additionally loads
  `~/Library/Application Support/com.mitchellh.ghostty/config` *after* it, so
  anything set there wins. That file is hand-maintained here (currently just a
  `keybind`); adding a `theme` to it would silently override this setup.
- Home Manager's `+validate-config` hook only runs when
  `programs.ghostty.package` is non-null. This repo installs Ghostty elsewhere
  and sets it to `null`, so validation is manual - see below.

Verify a change without touching the live config:

```bash
mkdir -p /tmp/gt/ghostty/themes
cp <generated>/ghostty/config /tmp/gt/ghostty/config
cp <generated theme files> /tmp/gt/ghostty/themes/
XDG_CONFIG_HOME=/tmp/gt ghostty +validate-config; echo "exit=$?"
XDG_CONFIG_HOME=/tmp/gt ghostty +show-config | grep -E '^(theme|background|foreground|window-theme) '
```

`+show-config` always resolves the **light** half, so check the dark one by
temporarily setting `theme = stylix` in the throwaway config. Note that on
macOS, `background-opacity` changes still need a full Ghostty restart, and with
`macos-titlebar-style = tabs` (not set here) 1.2.2 does not repaint the titlebar
on an appearance change.

## OMP and Herdr

Both run inside Ghostty, so both have to follow the same appearance or the
terminal ends up light with dark chrome painted on top.

**Herdr** ships Catppuccin in both flavors and can follow the host terminal.
`modules/home/session-management/default.nix` reconciles three keys into
`~/.config/herdr/config.toml`:

```toml
[theme]
auto_switch = true
dark_name = "catppuccin"
light_name = "catppuccin-latte"
```

That file is not a store symlink, because Herdr writes it itself - onboarding
sets `onboarding`, and `herdr config reset-keys` rewrites the whole file. The
activation step runs `herdr-theme.py`, which edits only those keys in place,
validates the result with `tomllib`, and writes only when something changed;
everything else in the file, including the hand-set `[ui]` values, is left
byte-identical. `herdr config check` accepts the result.

`[theme.custom]` is deliberately unused: its overrides sit on top of whichever
flavor is active, so a single shared-accent override would be wrong in one of
the two modes. Each flavor keeps its own Catppuccin blue.

**OMP** picks a theme slot from the terminal background (OSC 11, then
`COLORFGBG`, then a macOS fallback, then dark). `modules/home/agents/default.nix`
generates a theme for each slot into `~/.omp/agent/themes/`:
`catppuccin-mocha-stylix.json`, Mocha on `common.stylix.background` with
`common.stylix.accent`, and `catppuccin-latte-stylix.json`, Latte with
`common.stylix.accentLight`. Both come from one mapping of colours to OMP's
tokens. The `-stylix` suffix matters: built-in theme names take precedence over
custom files of the same name.

Two conventions in those themes:

- Tokens that must track the terminal (`text`, `toolTitle`, `mdCodeBlock`,
  `syntaxVariable`, `statusLineOutput`, the message-body colours) are set to
  `""`, which OMP renders as "terminal default", so they inherit the terminal's
  active foreground instead of pinning a second one.
- In the light theme, text-bearing colours are Latte hues darkened until they
  clear 4:1 on Latte's base, the same rule that produces `accentLight`. Upstream
  Latte's yellow, peach, sky and pink sit at 2.3-2.6:1, which is unreadable for
  code. Borders, background tints and comments keep the pure Latte values.

**Tern** follows OMP's `theme.dark` and `theme.light` until a theme is picked in
its own settings, so it wears the same two themes, and nothing is set for it.
Their `terminal` section is there for Tern: it holds the background, text, cursor
and 16 ANSI colours of Ghostty's `stylix` and `stylix-light`. Tern darkens the
light ones that have less than 3:1 contrast, so green and yellow look deeper
there than in Ghostty. A theme picked in Tern overrides all of this;
**Settings -> Appearance -> Follow omp** goes back.

Verify the OMP themes without touching the live agent directory:

```bash
mkdir -p /tmp/ompdir/themes
cp <generated>/catppuccin-latte-stylix.json /tmp/ompdir/themes/
printf 'theme:\n  dark: catppuccin-latte-stylix\n  light: catppuccin-latte-stylix\nsetupVersion: 1\n' \
  > /tmp/ompdir/config.yml
PI_CODING_AGENT_DIR=/tmp/ompdir omp gallery --tool read --state success --width 80 | cat -v
```

Forcing both slots to one theme sidesteps background detection; the ANSI codes in
the output are the check (`38;2;23;111;179` is the light accent,
`48;2;215;230;217` the light success tint, `48;2;23;32;23` the dark one). A theme
that fails validation makes OMP fall back to its built-in `dark`, which is easy
to mistake for "detection did not switch".

## Element

`modules/home/element/default.nix` generates two Element custom themes from the
official `catppuccin/element` themes at one pinned commit: **Catppuccin Mocha
(Stylix)**, which replaces Catppuccin's page canvas and blue with
`common.stylix.background` and `common.stylix.accent`, and **Catppuccin Latte
(Stylix)**, which keeps Latte's own surfaces and uses `common.stylix.accentLight`.
Both add the shared sans-serif and monospace fonts.

The generated `config.json` enables custom themes, ships both, and sets
`custom-Catppuccin Mocha (Stylix)` as Element's default. It is installed at:

- macOS: `~/Library/Application Support/Element/config.json`
- Linux: `~/.config/Element/config.json`

Element cannot follow the system appearance with custom themes. Its
`ThemeWatcher.themeBasedOnSystem()` returns only the built-in `light`, `dark` and
high-contrast ids, and turning on **Match system theme** additionally greys out
the theme picker. Leave that option **off** and pick the flavor in
**Settings -> Appearance**; a theme's `is_dark` flag only selects which base
stylesheet Element loads, it never participates in system matching.

There is no workaround. `generateCustomCompoundCSS()` does interpolate a
compound token's *value* into a stylesheet unescaped, so a value can close the
rule and append `@media (prefers-color-scheme: ...)` blocks that would switch the
palette. That was built and tested: the injected CSS is correct and applies
instantly when moved into an untitled `<style>`, but Element's own titled element
never enters the cascade (see the quirks below), so the media queries never take
effect. Nothing in `config.json` can drop that attribute.

Element's existing device or account theme selection also has higher precedence
than `default_theme`, so a profile that already chose a theme keeps it until it
selects one of the two above. Forcing it would require mutating Element's private
browser storage, which is intentionally avoided.

Two upstream quirks are worked around in the generator:

- A theme's `compound` block never reaches the page. Element renders it into a
  `<style title="custom-theme-compound">`, and a titled stylesheet only applies
  while it is the document's selected stylesheet set, which it is not: Element's
  own theme `<link>`s are titled and it switches them by toggling `disabled`.
  Measured on 1.12.26 - the element exists, `sheet.disabled === false`, its rules
  parse, none of them match `<body>`, and copying the same CSS into an *untitled*
  `<style>` applies instantly. So every `--cpd-*` override was silently dropped
  and the accent stayed Element green `#129a78`. The generator re-declares each
  token through `colors`, which Element writes as an inline style on `<body>`.
  The same defect makes a theme's `fonts.faces` inert; `fonts.general` and
  `fonts.monospace` work, because those go through the inline path.
- `catppuccin/element` derives Latte by substituting palette names into the Mocha
  structure, which leaves its numbered ramps running dark-to-light like a dark
  theme. Compound's light ramps run the other way, so the primary button came out
  as a near-white label on a near-white fill. The generator rebuilds the gray ramp
  from the Latte palette in Compound's direction and drops the hue ramps, whose
  semantic tokens stay Catppuccin either way.

Element X on iOS and Android has no theming surface at all: both ship a fixed
Compound palette and expose only a light/dark/system switch, so there is nothing
for this repo to configure.

## Penguin Mail

`modules/home/penguin-mail/default.nix` generates one of the app's theme files,
**Catppuccin Mocha (Stylix)**, on `common.stylix.background` with
`common.stylix.accent`. It lands in `~/.config/penguin-mail/themes` on Linux and
on macOS.

The app is dark-only on both. Stylix writes its dark colours to
`~/.config/gtk-4.0/gtk.css`, and in light mode they would land on the app's light
surfaces, light text on a light list.

The app rewrites its `settings.toml` itself, so activation merges only the colour
scheme, the dark theme and its accent switch into it. A different choice made in
**Preferences -> Appearance** reverts at the next activation, and a running app
keeps the old one until it is quit and opened again.

A theme sets seven colours. What it does not reach keeps the app's own colours:
avatars, flags and calendar events. The booking and sign-in code cards inside
messages have a hard-coded palette too. The Linux build points it at the theme;
the Mac runs upstream's prebuilt app, where those cards stay grey with orange
buttons.

## Lemmy

`lemmy.tomkoreny.com` is self-hosted, so it is themed on the server instead of
in the browser. The theme lives in the homelab repo at
`apps/services/lemmy/theme/`: SCSS sources, a pinned `build.sh`, and the
compiled `catppuccin.css` that Flux ships as a ConfigMap mounted at
`/app/extra_themes` in the `lemmy-ui` container.

Unlike the rest of this repo, that theme is not dark-only. lemmy-ui serves a
single stylesheet, so the theme carries both flavors and follows the visitor's
`prefers-color-scheme`: Catppuccin Latte in light mode, Catppuccin Mocha on the
shared true black in dark mode.

The theme is a full Bootstrap 5 compile, so it cannot import from this repo. It
duplicates exactly two values from `lib/common/default.nix`,
`stylix.background` and `stylix.accent`; the rest is the upstream Catppuccin
palette. Light mode uses the same accent hue darkened 30% (`#176fb3`), because
`#219fff` only reaches 2.5:1 on Latte's background. After changing either shared
color here, update `apps/services/lemmy/theme/_palette.catppuccin.scss` and
rerun `apps/services/lemmy/theme/build.sh` in that repo.

Because the instance serves the theme itself, `lemmy.tomkoreny.com` needs no
Stylus userstyle and is excluded from Dark Reader. The instance-wide default is
the admin setting `local_site.default_theme`; an account which explicitly picked
another theme keeps it until it selects **catppuccin** in its user settings.

## Microsoft Teams

Teams is themed in the browser only. The `Teams Catppuccin` userstyle above
covers `teams.cloud.microsoft` and `teams.microsoft.com`; the palette is written
in `modules/home/helium/default.nix` because no Catppuccin userstyle exists for
the current Teams.

The desktop app (`/Applications/Microsoft Teams.app`, cask `microsoft-teams`) is
not themeable. It is not Electron: it is a native host embedding Edge WebView2,
with no `app.asar` to patch, all resources code-sealed under a hardened runtime,
and no theme key in `defaults read com.microsoft.teams2` or in managed
preferences. Its `app_settings.json` does carry a `theme` integer, but the app
rewrites that file itself and the setting also roams server-side, so nix cannot
own it. Injecting CSS would need a persistent CDP client attached through
`WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS`, which is a daemon rather than
configuration and is not worth it for a work application.

So the desktop app keeps Microsoft's own Default or Dark theme. Setting
**Settings -> Appearance -> Follow OS theme** once is worthwhile anyway: that
preference roams to the web client too, and the userstyle keys off whichever base
theme Teams selects.

## Applying a change

After changing a shared color or font, apply the configuration with `sw` and
fully quit and reopen Helium. On macOS, use `Caps + B` to reopen it. Like
the login agent and the launcher on NixOS, this loads the **Tom OLED Black**
theme for the tab strip and toolbar. A Chromium theme cannot follow the system,
so `modules/home/helium/theme-switch/` turns it off within two seconds of a
change to light mode, where Helium's own look is white, and on again in dark
mode. A second, white theme does not work: of two, Chromium keeps the one in use
and deletes the other. Starting from the Dock or Raycast after quitting skips the
launcher, and Helium then has its own look in both modes.

## How the imports are automated

Neither extension takes settings from a browser policy: neither declares a
Chromium managed-storage schema, and neither listens for messages from other
extensions. Helium is therefore started through a launcher that handles each one
directly: `helium-browser` on Linux, and on macOS the `helium` login agent,
which runs `~/.local/share/helium/helium-launch` and execs the Homebrew app.

Stylus keeps styles in IndexedDB, which cannot practically be written from
outside the browser. `stylusManaged` in `modules/home/helium/default.nix`
instead takes the Stylus GitHub release (the `-id` build, which carries the Web
Store key and therefore the store ID and its existing data), bundles the
generated styles as `managed-styles.json`, and appends `stylus-managed-styles.js`
to its service worker. On every worker start that script imports the bundled
styles through Stylus's own `API.styles.importMany`, matching existing styles by
name like the Import button. It rewrites a style only when its source or
variable values differ, and it leaves the enabled state alone. Hand-made styles
are untouched. The launcher loads this copy with `--load-extension`. The build
fails if a Stylus release drops the store key or the service worker globals the
script relies on (`API` and `_busy`).

The store Stylus stays installed from its CRX as a fallback. It shares the ID,
so whenever Helium starts without the launcher, as with a cold Dock launch on
macOS after quitting, the store copy runs with the same styles; only the import
of newer generated styles waits for the next launcher start.

Dark Reader reads its settings as top-level keys of `chrome.storage.local`,
which Chromium stores in a LevelDB under each profile's
`Local Extension Settings/eimadpbcbfnmbkopoojfekhnkhdbieeh`. The launcher runs
`helium-seed-extensions` first, which writes every key of `darkReaderSettings`
there; on macOS each `darwin-rebuild switch` runs it too. Nix owns those keys:
changes made to them in Dark Reader's UI, including per-site toggles in
`disabledFor`, reset at the next launch. When Helium is already running, the
profile is locked, so seeding is skipped until the browser restarts.

The patched Stylus is pinned by `stylusVersion`. The scheduled `Update flake
inputs` workflow bumps it within the current major version through
`.github/scripts/bump-pins.py`, builds `helium-browser` (and with it the
patched Stylus), and reverts the bump with an issue if the build fails. The store
copies of the extensions update themselves from the Web Store.

The GitHub and YouTube styles come from Catppuccin's `all-userstyles-export`, a
release asset upstream regenerates in place, so its hash goes stale without any
version changing. The same workflow re-hashes it on every run, and the generator
fails the `helium-browser` build if the export no longer contains either style.
A bad regeneration therefore opens the workflow's failure issue instead of
silently dropping a theme.

## Bookmark and tab sync

For `tom`, Helium also installs Floccus, which syncs through Karakeep at
`https://karakeep.home.tomkoreny.com`. Two profiles are seeded the same way as
Dark Reader, by `helium-seed-extensions` before launch:

- `nix-karakeep-bookmarks` syncs the whole bookmark tree (Chromium root `0`, so
  the bookmarks bar and Other bookmarks) with the Karakeep list `Floccus`, both
  ways, every 15 minutes and after bookmark changes.
- `nix-karakeep-tabs` mirrors the open tabs with the list `FloccusTabs` every
  5 minutes, both ways: a tab opened on one host opens on the other, and a tab
  closed on one closes on the other after both have synced.

Both lists predate this setup and were reused. Every synced bookmark and tab is
an ordinary Karakeep bookmark, so Karakeep crawls and tags it.

The seeder merges only the managed fields into Floccus's `accounts` entry, so
Floccus's own sync state and profiles created in its UI survive a launch. The
exception is a UI profile syncing the same Karakeep list as a managed one: it
would sync the same data twice, so the seeder deletes it with its sync cache.
That retired the profile left over from the earlier hand-made setup, which had
been failing with Floccus's 79% deletion failsafe (E050) since February. The
seeder only touches `Default` and `Profile N` directories, never the guest or
system profile.
The Karakeep API key (the "Floccus (Helium, nixos2)" key in Karakeep's
settings) lives sops-encrypted in `secrets/karakeep.yaml` and is read from
`~/.config/sops-nix/secrets/karakeep-floccus-api-key` at launch, never stored
in Nix. Do not set a Floccus passphrase: it encrypts stored keys, and the
seeder then skips Floccus rather than overwrite them.

## Default search engine

For `tom`, Helium searches with SearXNG at `https://search.home.tomkoreny.com`
(homelab-services `apps/services/searxng`), with its autocompleter for
suggestions. A browser policy cannot do this: Chromium drops the
`DefaultSearchProvider*` policies on a Mac that is not MDM-managed, and on
NixOS `/etc/chromium/policies` would apply to every user. Each platform sets it
per profile instead:

- macOS: `helium-launch` loads `searxngExtension`, a search-only extension
  whose `chrome_settings_overrides.search_provider` is the default. Like the
  patched Stylus, it is absent when Helium starts without the launcher, as with
  a cold Dock launch after quitting; search then uses the engine chosen in
  Helium's settings until the next launcher start.
- Linux: Chromium exposes no extension search override there, but it does not
  integrity-check the default-search preference either, so
  `helium-seed-extensions` writes `default_search_provider_data.template_url_data`
  into every `Default` and `Profile N` `Preferences` file before launch. Nix
  owns it: an engine picked in settings reverts at the next launcher start.

Helium's own `!bang` shortcuts still resolve locally before a query reaches
SearXNG; turn off Helium's bangs in its settings to send them to SearXNG.

## Search on macOS

Search is installed alongside Helium in the Dock. Its horizontal tab bar uses
the compact height to leave more room for the page. It uses the same SearXNG
addresses, web fonts and site themes, with iCloud sync off. The system default
browser, Helium's keyboard shortcut and Handoff are not changed.

Search loads the generated site styles as local page scripts in regular tabs,
not private tabs. Restart Search after `sw` to reload them. Dark Reader and
Floccus must already be installed in Search; Nix does not grant extension
permissions. Run `sw` with Search closed to apply their settings.

On the first launch after setup, Floccus downloads both Karakeep lists into
Search. This replaces Search's local tabs and bookmarks; back them up first.
The `Bookmarks Bar` and `Other Bookmarks` folders both live under Search's
single bookmarks bar. File shared bookmarks inside these folders so Helium
can display them too. Once both pulls succeed, quit Search, run
`search-floccus` and reopen it to enable two-way sync. A closed shared tab
will then also close on the other browsers after they sync.

## mpv playback controls

`modules/home/mpv-ui/theme.nix` generates the shared uosc appearance: true black,
the Stylix blue accent, and the shared sans-serif font. Controls appear near the
pointer and hide away from it; neither a top title bar nor a permanent progress
line remains on the OLED. Non-seekable streams omit skip, speed and timeline
controls, even when their demuxer reports a growing duration.

The Linux home enables `tomkoreny.mpv-ui`. Standalone mpv and the camera launcher
bundle uosc (including its icon fonts and helper), and use `~/.config/mpv`.
Web handoff retains its isolated config directory and imports only the shared
UI config, input bindings and uosc options. Its MPRIS and aspect scripts remain
separate from the UI.
Browser-launched `WebPlayback` windows open on workspace 5 on the main OLED and
take focus. This assignment does not apply to other mpv windows.

The browser wrapper also bundles SponsorBlock Minimal for YouTube. It skips
sponsors, intro/intermission animations, unpaid/self-promotion, outros/endcards
and interaction reminders. Previews, greetings, tangents and non-music sections
are not selected. Press `b` to toggle skipping for the current video when segment
data is available. API queries use a four-character SHA-256 prefix rather than
the full video ID. Missing segments or failed lookups leave playback running.
This script is not installed in the standalone, Jellyfin or camera mpv wrappers.

Jellyfin uses the same theme in its own config directory. `osc_style = "none"`
disables Shim's original playback HUD and prevents it from enabling mpv's stock
OSC over uosc; it does not disable the separately loaded uosc script. The small
`jellyfin.lua` adapter hides uosc while the library browser or Jellyfin settings
menu owns the window. Its playback menu and previous/next controls use Shim's
existing media keys, not mpv's one-file playlist. HDR, NVDEC and the patched
Jellyfin MPRIS plugin are unchanged.

Apply both the home configuration and the NixOS camera launcher, then open new
players. Existing mpv processes retain their already-loaded scripts. Right-click
opens the themed menu; standalone/web playback also use Tab to toggle controls.

## Steam

The Steam client is themed through Millennium, a loader that injects CSS and
plugins into the client's own UI. `programs.steam.package` is
`pkgs.steamWithMillennium` in `systems/x86_64-linux/nixos/default.nix`, so the
loader is there for every user of that host. The look itself is per user.

The Linux home enables `tomkoreny.steam-theme`. `modules/home/steam-theme` takes
the Adwaita-for-Steam skin from the `adwaita-for-steam-src` flake input and adds
one color theme to it, **Catppuccin Mocha (Stylix)**: the skin's own Catppuccin
Mocha with the canvas surfaces on `common.stylix.background`, the accent and
Catppuccin's blue on `common.stylix.accent`, and the shared sans-serif and
monospace fonts. Cards, dialogs and popovers keep their Mocha values. Labels on
accent-filled buttons use Mocha's crust: the skin would pick white, which is
only 2.8:1 on the shared accent. The result is linked to
`~/.local/share/Steam/millennium/themes/adwaita-stylix`.

Millennium keeps its settings in `~/.config/millennium/config.json` and rewrites
that file itself, so it is not a store symlink. Activation merges only the theme
choice into it: the active theme, three of the skin's options (color theme,
accent color and font) and Millennium's own accent color. Nix owns those keys: a
different choice made in **Steam -> Millennium** reverts at the next activation.
The skin's other options, such as window controls and rounded corners, and all
plugin settings are left alone. Millennium writes the file again when Steam
exits, so a change to the owned keys made while Steam is running is lost and
lands with the following activation.

Limits:

- The Store, Community and profile tabs are web pages served by Valve. The skin
  does not style them, so they keep Valve's own colors inside the themed frame.
- The skin follows upstream's `master`, because upstream stopped tagging at
  v3.1. The theme build fails when upstream renames a variable the layer
  overrides, and `.github/scripts/build-moving.sh` builds the theme, so the
  scheduled update holds such a lock back instead of pushing it to the hosts.
- Going back to plain `pkgs.steam` leaves Millennium's bootstrap links behind:
  delete `libXtst.so.6` in `~/.local/share/Steam/ubuntu12_32` and `ubuntu12_64`.

Apply a change with `sw`, then restart Steam.
