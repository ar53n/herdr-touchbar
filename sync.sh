#!/bin/sh
# Copies the mod into Herdr, which reloads it and rebuilds HerdrTouchBar.app if needed.
cd "$(dirname "$0")" && rsync -a --delete --exclude gpui-kit.d.ts --exclude herdr.d.ts --exclude jsconfig.json mods/touchbar/ "${HERDR_APP_HOME:-$HOME/.config/herdr-app}/mods/touchbar/"
