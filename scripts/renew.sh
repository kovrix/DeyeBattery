#!/bin/bash
# Обновляет подпись и ставит приложение на iPhone и Apple Watch одной командой.
#
# Бесплатный Apple ID подписывает приложение на 7 дней, потом оно перестаёт запускаться, пока его
# не пересоберут. Скрипт собирает приложение с подписью, ставит его на телефон и часы и запускает.
#
#   scripts/renew.sh          iPhone и часы
#   scripts/renew.sh phone    только iPhone
#   scripts/renew.sh watch    только часы
#   scripts/renew.sh status   срок подписи; ничего не собирает и не ставит
#
# Нужно: iPhone и часы подключены (кабель или сеть) и разблокированы; Xcode с вашим Apple ID.
# Xcode продлевает подпись только после того, как она истекла: пока срок идёт, он берёт прежнюю,
# поэтому запускать скрипт имеет смысл, когда подпись уже истекла (или вот-вот истечёт).
#
# Если устройств несколько, задайте нужные явно: PHONE_UDID=... WATCH_UDID=... scripts/renew.sh

set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT" || exit 1
PROJECT="DeyeBattery.xcodeproj"
DERIVED="$ROOT/build/renew" # отдельная папка, чтобы не мешать сборкам из Xcode
PROFILES="$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles"
FAILED=0

say() { printf '%s\n' "$*"; }
step() { printf '\n\033[1m%s\033[0m\n' "$*"; }
warn() { printf '\033[33m%s\033[0m\n' "$*"; }
fail() { printf '\033[31m%s\033[0m\n' "$*"; FAILED=1; }

# «2026-11-23T10:42:28Z» -> «23.11.2026 12:42 (ещё 6 дн)»
describe_expiry() {
  local iso="$1" epoch now left when
  epoch="$(date -j -u -f '%Y-%m-%dT%H:%M:%SZ' "$iso" '+%s' 2>/dev/null)" || { printf '%s' "$iso"; return; }
  now="$(date +%s)"
  left=$((epoch - now))
  when="$(date -r "$epoch" '+%d.%m.%Y %H:%M')"
  if [ "$left" -le 0 ]; then
    printf '%s (истекла)' "$when"
  elif [ "$left" -lt 86400 ]; then
    printf '%s (ещё %s ч)' "$when" "$((left / 3600))"
  else
    printf '%s (ещё %s дн)' "$when" "$((left / 86400))"
  fi
}

# Читают профиль подписи (файл .mobileprovision).
profile_expiry() { security cms -D -i "$1" 2>/dev/null | plutil -extract ExpirationDate raw -o - - 2>/dev/null; }
profile_name() { security cms -D -i "$1" 2>/dev/null | plutil -extract Name raw -o - - 2>/dev/null; }

show_status() {
  step "Срок подписи (профили на этом Маке)"
  local found=0 file name iso
  for file in "$PROFILES"/*.mobileprovision; do
    [ -e "$file" ] || continue
    name="$(profile_name "$file")"
    case "$name" in *DeyeBattery*) ;; *) continue ;; esac
    iso="$(profile_expiry "$file")"
    say "  ${name#iOS Team Provisioning Profile: }: $(describe_expiry "$iso")"
    found=1
  done
  [ "$found" = 1 ] || say "  профилей нет: подпись выпустится при первой сборке"
}

# Печатает «UDID, состояние, имя» через разделитель \x1f. $1 — iPhone или appleWatch.
find_device() {
  local json
  json="$(mktemp -t renew)"
  xcrun devicectl list devices --json-output "$json" --quiet >/dev/null 2>&1
  /usr/bin/python3 - "$json" "$1" <<'PY'
import json, sys
try:
    devices = json.load(open(sys.argv[1]))["result"]["devices"]
except Exception:
    sys.exit(0)
for d in devices:
    hw = d.get("hardwareProperties", {})
    if hw.get("reality") == "physical" and hw.get("deviceType") == sys.argv[2]:
        print("\x1f".join([hw.get("udid", ""),
                           d.get("connectionProperties", {}).get("tunnelState", ""),
                           d.get("deviceProperties", {}).get("name", "")]))
        break
PY
  rm -f "$json"
}

DEVICE_UDID=""
DEVICE_NAME=""
# $1 — iPhone или appleWatch, $2 — UDID из окружения (необязательно).
pick_device() {
  DEVICE_UDID=""
  DEVICE_NAME=""
  if [ -n "$2" ]; then
    DEVICE_UDID="$2"
    DEVICE_NAME="$2"
    return 0
  fi
  local line state=""
  line="$(find_device "$1")"
  [ -n "$line" ] || return 1
  IFS=$'\x1f' read -r DEVICE_UDID state DEVICE_NAME <<<"$line"
  [ -n "$DEVICE_UDID" ] && [ "$state" != "unavailable" ]
}

# $1 — схема, $2 — UDID устройства.
build_app() {
  local log="$DERIVED/xcodebuild-$1.log"
  mkdir -p "$DERIVED"
  say "  собираю схему $1 (в первый раз дольше)…"
  if ! xcodebuild -project "$PROJECT" -scheme "$1" -configuration Debug \
    -destination "id=$2" -derivedDataPath "$DERIVED" \
    -allowProvisioningUpdates build >"$log" 2>&1; then
    tail -n 25 "$log"
    return 1
  fi
}

# $1 — UDID устройства, $2 — путь к собранному .app
install_and_launch() {
  local app="$2" bundle
  bundle="$(plutil -extract CFBundleIdentifier raw -o - "$app/Info.plist" 2>/dev/null)"
  say "  ставлю на устройство (на часах это может занять пару минут)…"
  if ! xcrun devicectl device install app --device "$1" "$app" >"$DERIVED/install.log" 2>&1; then
    tail -n 15 "$DERIVED/install.log"
    return 1
  fi
  say "  запускаю…"
  xcrun devicectl device process launch --device "$1" --terminate-existing "$bundle" >"$DERIVED/launch.log" 2>&1 ||
    warn "  не удалось запустить: разблокируйте устройство и откройте приложение вручную.
  Если на экране «Недоверенный разработчик» (после обновления подписи так бывает):
  Настройки → Основные → VPN и управление устройством → разработчик → «Доверять»."
}

# $1 — название для людей, $2 — тип устройства, $3 — UDID из окружения,
# $4 — схема, $5 — папка продуктов, $6 — имя .app
renew_one() {
  step "$1"
  if ! pick_device "$2" "$3"; then
    fail "  устройство не найдено: подключите и разблокируйте $1, потом повторите."
    return
  fi
  say "  устройство: $DEVICE_NAME"
  if ! build_app "$4" "$DEVICE_UDID"; then
    fail "  сборка не удалась. Журнал: $DERIVED/xcodebuild-$4.log"
    return
  fi
  local app="$DERIVED/Build/Products/$5/$6"
  if [ ! -d "$app" ]; then
    fail "  не нашёл собранное приложение: $app"
    return
  fi
  say "  подпись действует до: $(describe_expiry "$(profile_expiry "$app/embedded.mobileprovision")")"
  if ! install_and_launch "$DEVICE_UDID" "$app"; then
    fail "  установка не удалась, подробности выше."
    return
  fi
  say "  готово"
}

mode="${1:-all}"
case "$mode" in
  status)
    show_status
    exit 0
    ;;
  all | phone | watch) ;;
  *)
    say "Использование: scripts/renew.sh [phone|watch|status]"
    exit 2
    ;;
esac

show_status
if [ "$mode" = all ] || [ "$mode" = phone ]; then
  renew_one "iPhone" iPhone "${PHONE_UDID:-}" DeyeBattery Debug-iphoneos DeyeBattery.app
fi
if [ "$mode" = all ] || [ "$mode" = watch ]; then
  renew_one "Apple Watch" appleWatch "${WATCH_UDID:-}" DeyeBatteryWatch Debug-watchos DeyeBatteryWatch.app
fi

step "Итог"
show_status
if [ "$FAILED" = 0 ]; then
  say ""
  say "Всё обновлено."
else
  say ""
  say "Что-то не получилось, см. сообщения выше."
  exit 1
fi
