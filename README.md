# Touch Bar

Live Herdr agents, one-tap quick replies, a long-press action menu, and contextual Herdr actions on the macOS MacBook Touch Bar. Built on [Herdr Desktop](https://herdr.dev/)'s mod API with a small native Swift helper (prebuilt universal binary included — no Xcode required).

![Touch Bar](preview.png)

## Install

Copy this into your Herdr agent:

```text
Read ~/.config/herdr-app/AGENTS.md, then add this mod: https://github.com/ar53n/herdr-touchbar
```

The agent follows [RECIPE.md](RECIPE.md) and adds the mod as an empty floating block in a layout you own (shipped layouts are read-only):

```json
{ "id": "touchbar", "content": { "mod": "touchbar" }, "edge": "bottom", "align": "start" }
```

Touch Bar runs only on macOS 13+ with a Touch Bar. It ships a prebuilt universal (`arm64` + `x86_64`, ad-hoc signed) helper binary in `mods/touchbar/bin/HerdrTouchBar` alongside its `TouchBar.swift` source and SHA-256 digest, so **no Xcode or Command Line Tools are required** for normal installation. On load, `helper/start.sh` installs that binary into `~/.config/herdr-app/data/touchbar/HerdrTouchBar.app`; if you edit `TouchBar.swift` (or delete `bin/HerdrTouchBar` to build from source yourself), it falls back to compiling locally with `swiftc`. It runs `herdr-app do ...` and `hc keys ...` on taps and makes no network requests. On Linux and Windows it does nothing.

<details>
<summary>Install by hand</summary>

From a clone of the repository, `./sync.sh` copies `mods/touchbar/` into Herdr's mods folder (preserving Herdr's generated `.d.ts` files). Then add the floating block above to your personal layout in `~/.config/herdr-app/layouts/` and verify with `herdr-app check`:

```sh
./sync.sh
herdr-app check "$HOME/.config/herdr-app/mods/touchbar"
```

</details>

## Use

- **Agents strip:** each running agent appears with its program SVG icon and status color — red (`blocked`), green (`done`), blue (`working`), or dark (`idle`). The currently focused agent is bold; pinned agents stay first in stable order so buttons don't jump as statuses change; unpinned agents sort by urgency (`blocked > done > working > idle`). Tap any agent to focus it and bring Herdr to the front.
- **Control Strip button:** always present in the right-hand Control Strip while Herdr runs, showing the urgent agent count (red for `blocked`, green for `done`) or total agent count. Tapping it in `herdr` or `always` mode returns the strip and jumps straight to the first `blocked`, else first `done` agent; in `tap` mode it opens the strip.
- **Quick replies for `blocked` agents:** when an agent waits for confirmation, its short name plus **Yes** (`y` + `Enter`), **No** (`Esc`), and **Enter** (`Enter`) appear pinned on the left. Tapping sends keystrokes straight to that agent via `hc keys` without switching windows, and only while that exact agent is still `blocked`.
- **Long-press agent menu:** hold any agent button (~0.45s) to open an inline menu with **Pin / Unpin** (`terminal.pin`), **New Tab** (`tab.new` in its space/folder, or `terminal.keep` for a pane-less pinned sub-agent), and **Close** (two-tap confirmation before `terminal.kill`).
- **Herdr actions:** while Herdr is focused, tap the right-side `⊞` button (or have no agents shown) for **New Tab**, **Split**, and **Palette**.

## Settings

[Better Config](https://github.com/munza/herdr-mods/tree/main/better-config) (Mod Settings) reads `mod.schema.json` and lets you edit, validate, and reset every option in a native dialog. By hand, edit the `settings` block in `~/.config/herdr-app/mods/touchbar/mod.json` — saving reloads the mod automatically.

| Key | Default | What it does |
| --- | --- | --- |
| `show` | `"herdr"` | When the strip fills the main Touch Bar: `"herdr"` (while Herdr is active), `"always"` (across all apps), or `"tap"` (only from the Control Strip). |
| `actions` | `"toggle"` | How Herdr action buttons (New Tab, Split, Palette) show while Herdr is active: `"toggle"` (`⊞` switcher), `"always"` (compact icons beside agents), `"empty"` (only when no agents are shown), or `"off"`. |
| `max_label` | `22` | Maximum characters in an agent label before `…` (`4`–`60`, grapheme-safe). |
| `show_icons` | `true` | Show program SVG icons / status SF Symbols on agent buttons. |
| `hide_idle` | `false` | Hide `idle` agents from the strip. |
| `max_buttons` | `0` | Maximum number of agent buttons shown (`0`–`50`; `0` = unlimited). |

## Limits

- **macOS 13+ with Touch Bar only.** No Xcode tools are needed when installing via `git` / Herdr's agent. If you download the repo as a browser ZIP, macOS attaches `com.apple.quarantine` to the prebuilt binary; `start.sh` refuses quarantined binaries (never strips quarantine automatically) and falls back to local `swiftc` compilation (requires `xcode-select --install`), or install via `git clone`.
- **Prebuilt binary trust:** `mods/touchbar/bin/HerdrTouchBar` is ad-hoc signed (not notarized with a paid Apple Developer ID). The full source is in `mods/touchbar/helper/TouchBar.swift` and can be rebuilt locally at any time with `./mods/touchbar/helper/build.sh` (or remove `bin/HerdrTouchBar` to have `start.sh` compile on load).
- **Private Touch Bar APIs:** permanent Control Strip items and system-modal strips rely on `DFRFoundation` and hidden `NSTouchBar` selectors (the same approach used by Pock and MTMR). Every private symbol is guarded with `dlsym` / `responds(to:)` so future macOS changes degrade silently instead of crashing.
- **No native App Region in Herdr:** Herdr's GPUI window does not implement `NSWindow.makeTouchBar()`, so collapsing the system-modal strip in `tap` mode falls back to a blank Touch Bar. Use `show: "herdr"` with `actions: "toggle"` or `"always"` for a Safari-like per-app Touch Bar.
- **Polling interval:** the mod checks Herdr state twice a second (500ms) and writes atomically only on changes.

## Update

Copy `mods/touchbar/` over `~/.config/herdr-app/mods/touchbar/` (or run `./sync.sh`). Herdr reloads the mod and `helper/start.sh` automatically updates `HerdrTouchBar.app` whenever the SHA-256 of `TouchBar.swift` changes.

## For developers

`mods/touchbar/main.js` publishes atomic JSON snapshots to `~/.config/herdr-app/data/touchbar/state.json`; `mods/touchbar/helper/TouchBar.swift` watches that directory and drives the Touch Bar; `mods/touchbar/helper/start.sh` installs (or locally compiles), locks, and restarts the helper cleanly; `mods/touchbar/helper/build.sh` builds the universal prebuilt binary in `mods/touchbar/bin/`. [RECIPE.md](RECIPE.md) has the full specification and gotchas.

```sh
./mods/touchbar/helper/build.sh   # rebuild universal bin/HerdrTouchBar after Swift edits
./sync.sh
swiftc -typecheck mods/touchbar/helper/TouchBar.swift
sh -n mods/touchbar/helper/start.sh
sh -n mods/touchbar/helper/build.sh
sh -n sync.sh
herdr-app check "$HOME/.config/herdr-app/mods/touchbar"
```

See [CONTRIBUTING.md](CONTRIBUTING.md) for guidelines, [SECURITY.md](SECURITY.md) for reporting vulnerabilities, and [LICENSE](LICENSE) (MIT).
