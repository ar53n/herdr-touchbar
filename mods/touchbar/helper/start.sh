#!/bin/sh
# Собирает HerdrTouchBar.app (если исходник новее) и перезапускает его.
# $1 исходник TouchBar.swift, $2 папка данных мода, $3 файл состояния, $4 метка копии мода.
# Хелпер запускается, только если в файле owner всё ещё метка этой копии: копия, закрытая
# во время сборки, стирает его, и тогда хелпер не останется без хозяина.
src="$1"
data="$2"
state="$3"
token="$4"
app="$data/HerdrTouchBar.app"
bin="$app/Contents/MacOS/HerdrTouchBar"
log="$data/helper.log"
herdr=$(command -v herdr-app || echo "$HOME/.local/bin/herdr-app")
hc=$(command -v hc || echo "$HOME/.local/bin/hc")
status=0

if [ ! -x "$herdr" ]; then
  echo "herdr-app не найден: нажатия на агентов не будут работать" >&2
  status=1
fi
if [ ! -x "$hc" ]; then
  echo "hc не найден: быстрые ответы не будут работать" >&2
  status=1
fi

mkdir -p "$app/Contents/MacOS"
if [ ! -x "$bin" ] || [ "$src" -nt "$bin" ]; then
  cat >"$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>dev.herdr.touchbar</string>
  <key>CFBundleName</key><string>HerdrTouchBar</string>
  <key>CFBundleExecutable</key><string>HerdrTouchBar</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>LSUIElement</key><true/>
  <key>LSMinimumSystemVersion</key><string>12.0</string>
</dict>
</plist>
PLIST
  if swiftc -O -o "$bin.tmp" "$src" -framework AppKit; then
    mv -f "$bin.tmp" "$bin"
    codesign -s - -f "$app" >/dev/null 2>&1 || true
  else
    rm -f "$bin.tmp"
    # Сборка упала: запускаем прежний бинарник, если он есть.
    [ -x "$bin" ] || exit 1
    echo "сборка не удалась, запущен прежний хелпер" >&2
    status=1
  fi
fi

[ "$(cat "$data/owner" 2>/dev/null)" = "$token" ] || exit "$status"

# Ждём выхода старого хелпера: иначе при выходе он снимет кнопку Control Strip у нового.
pkill -f "$bin" 2>/dev/null || true
i=0
while pgrep -f "$bin" >/dev/null && [ "$i" -lt 30 ]; do
  sleep 0.1
  i=$((i + 1))
done
pkill -9 -f "$bin" 2>/dev/null || true

open -g -n --stdout "$log" --stderr "$log" "$app" --args "$state" "$herdr" "$hc"
exit "$status"
