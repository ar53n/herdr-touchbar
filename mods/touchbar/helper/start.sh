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
owner="$data/owner"
lock="$data/lock"
herdr=$(command -v herdr-app || echo "$HOME/.local/bin/herdr-app")
hc=$(command -v hc || echo "$HOME/.local/bin/hc")
status=0

is_owner() {
  [ "$(cat "$owner" 2>/dev/null)" = "$token" ]
}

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

# Синхронизируем остановку и запуск общим lock-каталогом, чтобы параллельные start.sh
# не убивали и не запускали хелпер поверх друг друга.
locked=0
cleanup() {
  [ "$locked" -eq 1 ] && rm -rf "$lock"
}
trap cleanup EXIT INT TERM HUP

tries=0
while ! mkdir "$lock" 2>/dev/null; do
  is_owner || exit "$status"
  holder=$(cat "$lock/pid" 2>/dev/null)
  if [ -n "$holder" ] && ! kill -0 "$holder" 2>/dev/null; then
    rm -rf "$lock"
    continue
  fi
  if [ -z "$holder" ] && [ "$tries" -ge 20 ]; then
    rm -rf "$lock"
    continue
  fi
  [ "$tries" -lt 60 ] || { echo "не удалось дождаться lock для запуска хелпера" >&2; exit 1; }
  sleep 0.1
  tries=$((tries + 1))
done
locked=1
printf %s "$$" >"$lock/pid"

is_owner || exit "$status"

# Ждём выхода старого хелпера: иначе при выходе он снимет кнопку Control Strip у нового.
# На каждом шаге перепроверяем owner, чтобы не убить хелпер новой копии и не запуститься после close().
pkill -f "$bin" 2>/dev/null || true
i=0
while pgrep -f "$bin" >/dev/null && [ "$i" -lt 30 ]; do
  is_owner || exit "$status"
  sleep 0.1
  i=$((i + 1))
done

is_owner || exit "$status"
if pgrep -f "$bin" >/dev/null; then
  pkill -9 -f "$bin" 2>/dev/null || true
  j=0
  while pgrep -f "$bin" >/dev/null && [ "$j" -lt 5 ]; do
    is_owner || exit "$status"
    sleep 0.1
    j=$((j + 1))
  done
fi

is_owner || exit "$status"
if ! open -g -n --stdout "$log" --stderr "$log" "$app" --args "$state" "$herdr" "$hc"; then
  status=1
fi

# Если мод закрылся или сменил хозяина во время open, сразу останавливаем запущенную копию.
if ! is_owner; then
  pkill -f "$bin" 2>/dev/null || true
fi

exit "$status"
