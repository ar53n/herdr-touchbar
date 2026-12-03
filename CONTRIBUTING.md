# Contributing

Thank you for contributing to **Herdr Touch Bar**.

## Local setup

1. Clone this repository on a macOS machine with a Touch Bar and Xcode Command Line Tools (`xcode-select --install`).
2. Copy the mod into Herdr with `./sync.sh` (respects `HERDR_APP_HOME`, defaulting to `~/.config/herdr-app`).
3. Add the floating block to a personal layout in `~/.config/herdr-app/layouts/`:

```json
{ "id": "touchbar", "content": { "mod": "touchbar" }, "edge": "bottom", "align": "start" }
```

Herdr hot-reloads the mod whenever files under `~/.config/herdr-app/mods/touchbar/` change, and `helper/start.sh` automatically recompiles `HerdrTouchBar.app` when `TouchBar.swift` is newer than the binary.

## Guidelines

- **Stay inside Herdr's mod API:** do not patch Herdr's shipped mods or read/write outside `<appHome>/data/touchbar/` and `<appHome>/mods/touchbar/`.
- **Keep settings in sync:** every setting must match across `mods/touchbar/mod.schema.json`, `mods/touchbar/mod.json`, and `DEFAULTS` in `mods/touchbar/main.js`.
- **Guard side effects with `checking()`:** `init()` and `close()` must return immediately when `checking()` is true or `window()?.platform !== "macos"`.
- **Guard private macOS Touch Bar APIs:** every `DFRFoundation` symbol and hidden `NSTouchBar` selector must stay behind `dlsym` / `responds(to:)` so future macOS updates degrade silently instead of crashing.
- **No external dependencies:** plain JavaScript (Herdr runtime), AppKit/Swift (`swiftc`), and POSIX `/bin/sh`.
- **Rebuild the prebuilt binary after Swift changes:** run `./mods/touchbar/helper/build.sh` so `mods/touchbar/bin/HerdrTouchBar` and `HerdrTouchBar.sha256` stay in sync with `TouchBar.swift`.
- **Update docs when behavior changes:** keep [RECIPE.md](RECIPE.md) and [README.md](README.md) accurate (and update `preview.png` without exposing private project names or tickets).

## Checks before opening a PR

Run these locally:

```sh
./mods/touchbar/helper/build.sh
swiftc -typecheck mods/touchbar/helper/TouchBar.swift
sh -n mods/touchbar/helper/start.sh
sh -n mods/touchbar/helper/build.sh
sh -n sync.sh
python3 -m json.tool mods/touchbar/mod.json >/dev/null
python3 -m json.tool mods/touchbar/mod.schema.json >/dev/null
herdr-app check "${HERDR_APP_HOME:-$HOME/.config/herdr-app}/mods/touchbar"
```

Verify on a real Touch Bar that a single `HerdrTouchBar` process is running, `~/.config/herdr-app/data/touchbar/helper.log` has no unexpected errors, the last line of `data/touchbar/mod.log` says `exit 0`, and `herdr-app status` reports `"errors": []`.
