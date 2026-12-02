# Security Policy

## Scope

This mod runs local commands on macOS (`sh`, `swiftc`, `codesign`, `open`, `herdr-app`, and `hc`) and reads/writes state files under `~/.config/herdr-app/data/touchbar/`. It makes no network requests.

Security-sensitive areas include:

- Shell invocation and argument quoting in `mods/touchbar/main.js` and `mods/touchbar/helper/start.sh`
- Process execution and terminal input (`herdr-app do ...` and `hc keys ...`) in `mods/touchbar/helper/TouchBar.swift`
- File ownership, locking, and symlink handling in `~/.config/herdr-app/data/touchbar/`

## Reporting a vulnerability

Please **do not** open a public GitHub issue for security vulnerabilities.

Instead, report them via [GitHub Security Advisories](https://github.com/ar53n/herdr-touchbar/security/advisories/new) with:

- A description of the issue and affected file(s)
- Minimal reproduction steps
- Your macOS and Herdr versions

Reports will be acknowledged and addressed as promptly as possible.
