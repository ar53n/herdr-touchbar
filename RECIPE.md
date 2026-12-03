# Touch Bar

Live Herdr agents, one-tap quick replies for blocked prompts, a long-press action menu, and contextual Herdr actions on the macOS MacBook Touch Bar. The mod draws nothing in Herdr's window; instead it installs and runs a tiny native macOS helper (prebuilt universal binary included, with automatic local `swiftc` fallback) that puts a status button in the Control Strip and presents an agent strip across the main Touch Bar whenever Herdr is active.

![Touch Bar](preview.png)

## What you see

Nothing in Herdr's window — the mod renders an empty container inside a floating block that takes no space. Everything appears on the MacBook Touch Bar (30pt tall):

- **Control Strip button (right side, always present while Herdr runs):** an SF Symbol (`sparkles` when agents exist, `terminal` when none) next to a count. When any agent is blocked, the button is system red with the number of blocked agents; else when any agent is done, system green with the number of done agents; otherwise neutral with the total agent count (no number when zero).
- **Main Touch Bar strip (left to right, 6pt spacing between sections):**
  1. **Quick-reply group (far left, only when an agent is blocked and no long-press menu is open):** the target agent's short name (up to 12 characters with `…`, followed by `:`, 13pt medium white at 75% alpha), 6pt gap, three pinned buttons separated by 4pt — green **Yes**, red **No**, and neutral **Enter** — followed by an 8pt gap and a 1×20pt translucent white vertical divider (`alpha 0.25`).
  2. **Scrollable center strip:** horizontal scroll view without visible scrollbars, 6pt spacing between items. Normally holds one button per agent: 18×18pt program SVG icon (tinted to text color when its program uses a monochrome glyph, otherwise full color; falls back to a status SF Symbol) to the left of a short label cut to `max_label` characters (default 22) with `…`. Duplicate labels get a space and their tab number appended. The focused agent's label is bold system font; others are regular.
  3. **Herdr actions group (far right, only when Herdr is frontmost, agents exist, and no long-press menu is open):** a 1×20pt vertical divider, 8pt gap, and either a single square-grid toggle button (`square.grid.2x2`, default `toggle` mode) or three icon-only buttons (`plus.rectangle.on.rectangle`, `rectangle.split.2x1`, `command` in `always` mode).
- **Empty state / Herdr actions mode:** when no agents are shown and Herdr is frontmost (or when the user taps the grid toggle button), the center strip shows full-labeled buttons: **New Tab**, **Split**, and **Palette** — plus a leading **Agents (N)** button (tinted by the most urgent agent status) when toggled from a non-empty list. If Herdr is not frontmost or actions are turned off, the empty state shows a secondary-colored **No agents** label.
- **Long-press agent menu:** replaces the center strip (and hides the side groups) with a left chevron back button, the agent's label in secondary color, **Pin** / **Unpin**, **New Tab**, and red **Close** (turning into **Confirm Close?** after the first tap).

## How it behaves

- **Statuses and colors:**
  - `blocked` — system red button (`exclamationmark.bubble.fill` fallback symbol). Highest urgency.
  - `done` — system green button (`checkmark.circle.fill` fallback).
  - `working` — system blue button (`ellipsis.circle` fallback).
  - `idle` — default dark button (`moon.zzz` fallback).
- **Filtering and ordering:** sub-agents (terminals with a parent) are omitted unless explicitly pinned. When `hide_idle` is true, `idle` agents are excluded. Pinned agents always come first in their stable order so buttons do not jump around when statuses change; unpinned agents sort by urgency (`blocked > done > working > idle`), then original order. When `max_buttons > 0`, the list is truncated to that count after sorting.
- **Labels:** taken from pane name, else manual tab name, else agent title — stripped of leading non-alphanumeric spinner/status glyphs and leading `N · ` prefixes (such as `auto-title` tab numbers) — truncated by Unicode grapheme clusters (`Intl.Segmenter`, fallback to code points) so emoji are never split mid-surrogate, falling back to space name, program name, or terminal address.
- **Tapping an agent:** focuses that agent in Herdr and activates Herdr's window. In `tap` display mode, collapses the strip afterward.
- **Long-pressing an agent (0.45s direct touch):** opens the inline action menu without firing a normal tap.
  - **Pin / Unpin:** toggles pin state on the terminal and closes the menu.
  - **New Tab:** opens a new tab in the agent's space and working directory (or gives a pane-less pinned sub-agent its own tab), activates Herdr, and closes the menu.
  - **Close:** first tap asks **Confirm Close?**; second tap ends the agent's terminal and closes the menu.
  - Back button, losing Herdr focus, or the agent disappearing exits the menu cleanly.
- **Tapping quick replies (`Yes`, `No`, `Enter`):** bound to the exact agent address displayed next to the buttons (focused agent if `blocked`, else first `blocked`) and verified to still be `blocked` before sending. Sends keystrokes directly to its terminal **without activating Herdr or switching windows**: **Yes** sends `y` then `enter`, **No** sends `esc`, **Enter** sends `enter`.
- **Tapping the Control Strip button:** in `tap` mode, opens the main strip. In `herdr` and `always` modes, exits Herdr actions mode if active, ensures the strip is presented, and if any `blocked` (else `done`) agent exists, focuses it and activates Herdr.
- **Display modes (`show`):** `herdr` (default) expands the strip automatically while Herdr is frontmost and minimizes it when switching to other apps; `always` keeps the strip open across all apps; `tap` only opens it from the Control Strip.
- **Settings (all editable in `mod.json` or Mod Settings):** `show` (`herdr` | `always` | `tap`, default `herdr`), `actions` (`toggle` | `always` | `empty` | `off`, default `toggle`), `max_label` (integer 4–60, default 22), `show_icons` (boolean, default `true`), `hide_idle` (boolean, default `false`), `max_buttons` (integer 0–50, default `0` = unlimited). Saving `mod.json` reloads the mod and applies changes.
- **Lifecycle:** does nothing on non-macOS platforms or during `herdr-app check`. Polls state every 500ms and writes only when the serialized JSON changes. The helper exits automatically when Herdr quits, on `SIGTERM`/`SIGINT`/`SIGHUP`, or when the mod closes.

## Built from

Built and tested against Herdr 0.1.18 on Apple Silicon macOS with Touch Bar (`MacBookPro17,1`).

- `mods/touchbar/mod.json` (`place: "none"`, `$schema: "./mod.schema.json"`, `settings` block) and `mods/touchbar/mod.schema.json` (JSON Schema with `x-labels` and bounds so `better-config` / Mod Settings renders native controls; `"x-control": "select"` on `show` and `actions` asks for a dropdown, since their long labels crowd buttons, and is ignored by Better Config versions without it).
- `mods/touchbar/main.js`: uses `View` and `div` from `gpui-kit` and `agents`, `appHome`, `checking`, `exec`, `panes`, `readTextFile`, `spaces`, `terminals`, `window`, `writeTextFile` from `herdr`. Writes state atomically via `writeTextFile(path, text, expected)` to `<appHome>/data/touchbar/state.json` and coordinates helper ownership via `<appHome>/data/touchbar/owner`.
- `mods/touchbar/helper/build.sh`: compiles `TouchBar.swift` for `arm64-apple-macos13` and `x86_64-apple-macos13`, joins them with `lipo -create`, ad-hoc signs with `codesign -s - -f -i dev.herdr.touchbar`, and writes `mods/touchbar/bin/HerdrTouchBar` and `mods/touchbar/bin/HerdrTouchBar.sha256` (the SHA-256 of `TouchBar.swift`).
- `mods/touchbar/helper/start.sh`: creates `<appHome>/data/touchbar/HerdrTouchBar.app` (bundle `dev.herdr.touchbar`, `LSUIElement: true`, `LSMinimumSystemVersion: 13.0`). Compares `shasum -a 256` of `TouchBar.swift` against `data/touchbar/helper.sha256` and `bin/HerdrTouchBar.sha256`: copies the prebuilt universal binary when the hash matches and it has no `com.apple.quarantine` xattr, otherwise compiles locally with `swiftc -O ... -framework AppKit` (only if `xcode-select -p` succeeds), signs ad hoc, verifies the owner token under `data/touchbar/lock`, stops any previous helper and waits up to 3s before launching via `open -g -n --stdout <log> --stderr <log> <app> --args <state> <herdr-app> <hc>`.
- `mods/touchbar/helper/TouchBar.swift`: AppKit `.accessory` app watching `<appHome>/data/touchbar/` with `DispatchSourceFileSystemObject` (`O_EVTONLY`, `[.write, .rename]`). Uses private `DFRFoundation` (`DFRElementSetControlStripPresenceForIdentifier`, `DFRSystemModalShowsCloseBoxWhenFrontMost`) and hidden `NSTouchBarItem` / `NSTouchBar` selectors (`addSystemTrayItem:`, `removeSystemTrayItem:`, `presentSystemModalTouchBar:systemTrayItemIdentifier:`, `minimizeSystemModalTouchBar:`, `dismissSystemModalTouchBar:`).
- Commands invoked:
  - `herdr-app do agent.focus '{"terminal":"..."}'`
  - `herdr-app do terminal.pin '{"terminal":"...","pinned":true|false}'`
  - `herdr-app do terminal.keep '{"terminal":"...","place":"tab"}'`
  - `herdr-app do terminal.kill '{"terminal":"..."}'`
  - `herdr-app do tab.new` (with optional `{"space":"...","folder":"..."}`)
  - `herdr-app do pane.split '{"direction":"right"}'`
  - `herdr-app do app.palette`
  - `hc keys <address> y enter` / `esc` / `enter`
- Art: reuses Herdr's own program SVGs at `<appHome>/<agent.program.icon>` (cached in memory at 18×18pt, `isTemplate = agent.tint`) and macOS SF Symbols.
- Layout installation: add an empty root `floating` block to a personal layout file (shipped layouts are read-only):
  ```json
  { "id": "touchbar", "content": { "mod": "touchbar" }, "edge": "bottom", "align": "start" }
  ```

## Watch out

- **Private Touch Bar APIs:** permanent Control Strip buttons and system-modal strips only work through `DFRFoundation` and hidden `NSTouchBar` selectors. Every call must be guarded with `dlsym` / `responds(to:)` so future macOS changes degrade silently instead of crashing. On newer macOS, `presentSystemModalTouchBar` still shows a circular `✕` dismiss button on the far left even when `DFRSystemModalShowsCloseBoxWhenFrontMost(false)` is called.
- **Control Strip restart race & orphan protection:** killing the old helper and calling `open -n` immediately races: the exiting helper's `quit()` calls `DFRElementSetControlStripPresenceForIdentifier(..., false)` and `removeSystemTrayItem:`, which strips the newly launched helper's button. Meanwhile `swiftc` can take several seconds, during which the mod may close or reload. `main.js` writes `data/touchbar/owner` atomically (`tmp` + `mv`); `start.sh` synchronizes stop-and-launch under an atomic `data/touchbar/lock` directory (with stale-PID recovery and `trap` cleanup), re-checks `owner` before every wait/kill/open step and once more right after `open`, propagates `open` failures into its exit code, and `close()` stays well within Herdr's 250ms cleanup window by removing `owner` and signaling `pkill` immediately.
- **UTF-16 truncation breaking JSON:** JavaScript `String.prototype.slice()` cuts UTF-16 code units and can leave a lone high surrogate (`\ud83d`) when an emoji sits on the `max_label` boundary. Swift's `JSONDecoder` rejects lone surrogates (`NSCocoaErrorDomain Code=3840`), which would freeze the entire strip on the previous state. Truncate by grapheme clusters (`Intl.Segmenter`) or code points (`[...s]`).
- **Quick-reply misrouting:** never recompute `blockedTarget()` lazily on tap or rely on a shared mutable target field; bind `target.address` directly to each quick-reply button (`button.identifier`), show the recipient's name beside **Yes / No / Enter**, and verify `sender.identifier` is still `blocked` before running `hc keys`.
- **Failed rebuild fallback:** if `swiftc` fails, `start.sh` should keep and run the previous compiled binary (if present) rather than leaving the Touch Bar blank.
- **Atomic file watching:** `writeTextFile` replaces `state.json` via rename, so watching the file descriptor stops firing after the first write. Watch the parent directory with `O_EVTONLY` and `[.write, .rename]`.
- **Sparse GUI `PATH`:** Herdr runs as a macOS GUI app, so `command -v herdr-app` and `command -v hc` may miss user binaries. `start.sh` falls back to `$HOME/.local/bin/herdr-app` and `$HOME/.local/bin/hc` and logs stderr to `data/touchbar/helper.log`; child `Process` stdout is redirected to `/dev/null` while stderr goes to the log.
- **Safe quick-reply «No»:** send `esc`, not `n enter`. Interactive TUI pickers (Claude Code, Codex, Pi, Antigravity) often ignore `n`, which would make a trailing `enter` confirm option 1 ("Yes") by accident.
- **Touch Bar AppKit quirks:** `NSPressGestureRecognizer` on Touch Bar buttons requires `allowedTouchTypes = [.direct]`, and `tapAgent` must guard `menuAddress == nil` so finger-up doesn't fire after `.began`. Placing `NSScrollView` inside a horizontal `NSStackView` requires pinning `scroll.heightAnchor == root.heightAnchor` and `.defaultLow` horizontal hugging/compression so it fills 30pt height without crushing fixed side boxes.
- **Prebuilt universal binary, quarantine & Xcode stub:** comparing file mtimes (`-nt`) breaks after copying/cloning; compare SHA-256 of `TouchBar.swift` against `bin/HerdrTouchBar.sha256` and `data/touchbar/helper.sha256`. On recent Xcode CLT, `x86_64` links cleanly from `-target x86_64-apple-macos13` (older targets fail due to arm64-only Swift compatibility archives), and `lipo` invalidates per-slice signatures so the universal binary must be re-signed afterward. On macOS without CLT, `/usr/bin/swiftc` still exists as a stub that pops up an install dialog — always gate `swiftc` behind `xcode-select -p >/dev/null 2>&1`. Never strip `com.apple.quarantine` from a browser-downloaded binary; skip it and fall back to local compilation or report actionable instructions.
- **Checking guard & assumptions:** `init()` must return immediately when `checking()` is true. On app start mods are created before the OS window, so `window()` is still `null` in `init()`: don't treat that as "not macOS", or the helper only starts after the mod reloads. Poll every 500 ms until `window()?.platform` is known, then start on macOS and stay idle elsewhere. `close()` does nothing unless this copy started. Each start appends the `start.sh` exit code, the wait for the window and any error to `data/touchbar/mod.log`, since mods' `console` output is shown nowhere. Requires macOS 13+ with a Touch Bar and `herdr-app` + `hc` installed; Xcode Command Line Tools (`swiftc`) are only needed when building from modified source or without the prebuilt binary.

## Done when

- `swiftc -typecheck mods/touchbar/helper/TouchBar.swift`, `sh -n mods/touchbar/helper/start.sh`, `sh -n mods/touchbar/helper/build.sh`, and `herdr-app check mods/touchbar` all exit 0, and `mods/touchbar/bin/HerdrTouchBar.sha256` matches `shasum -a 256 mods/touchbar/helper/TouchBar.swift`.
- Opening Herdr installs `data/touchbar/HerdrTouchBar.app` (from `bin/HerdrTouchBar` without invoking `swiftc` when hashes match), runs a single `HerdrTouchBar` process, writes `data/touchbar/state.json` with `show`, `actions`, `show_icons`, and `agents`, and leaves `herdr-app status` with `"errors": []`.
- Switching into Herdr expands the Touch Bar strip with agent buttons (program SVG icons, status colors, bold focused agent, pinned agents first); switching away minimizes it in `herdr` mode.
- Tapping an agent focuses it; tapping the Control Strip button jumps to the first `blocked`, else first `done` agent and ensures the strip is visible.
- When an agent becomes `blocked`, **Yes / No / Enter** appear on the left with the target agent's name and send `y enter` / `esc` / `enter` via `hc keys` without switching windows.
- Long-pressing an agent opens the inline menu (**Pin** / **Unpin**, **New Tab**, **Close** with confirmation).
- Tapping the right-side `⊞` button (or having no agents while Herdr is focused) displays **New Tab**, **Split**, and **Palette**, and changing settings in `mod.json` or Mod Settings reloads the mod and updates the Touch Bar.
- Quitting Herdr or removing the mod cleanly terminates `HerdrTouchBar` and removes its Control Strip button.
