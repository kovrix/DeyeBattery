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
# Подпись каждый раз новая, на 7 дней от запуска, поэтому обновлять можно заранее, не дожидаясь,
# пока она истечёт. Пока на Маке лежит действующий профиль подписи, Xcode берёт его снова, и срок
# не сдвигается. Поэтому перед сборкой скрипт убирает прежние профили этого приложения, и Xcode
# получает у Apple новые. Если сборка не удалась, прежние профили возвращаются на место.
#
# Часы отвечают не всегда. Если Мак их не видит, скрипт подсказывает перезагрузить их и ждёт
# до 15 минут (другое время: WATCH_WAIT_MINUTES=5 scripts/renew.sh watch).
#
# Если устройств несколько, задайте нужные явно: PHONE_UDID=... WATCH_UDID=... scripts/renew.sh

set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT" || exit 1
PROJECT="DeyeBattery.xcodeproj"
DERIVED="$ROOT/build/renew" # отдельная папка, чтобы не мешать сборкам из Xcode
PROFILES="$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles"
ASIDE="$DERIVED/old-profiles" # сюда на время сборки уходят прежние профили
FAILED=0
REFRESHED=" " # для каких частей (phone, watch) в этом запуске уже взяли новую подпись
WATCH_WAIT_MINUTES="${WATCH_WAIT_MINUTES:-15}" # сколько ждать часы, которые не отвечают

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
# Bundle ID, для которого выпущен профиль: application-identifier без Team ID.
profile_bundle_id() {
  local appid
  appid="$(security cms -D -i "$1" 2>/dev/null |
    plutil -extract Entitlements.application-identifier raw -o - - 2>/dev/null)" || return 1
  printf '%s' "${appid#*.}"
}

# Префикс идентификаторов, как в сборке: из Local.xcconfig, иначе из Config.xcconfig.
bundle_prefix() {
  local file value=""
  for file in Local.xcconfig Config.xcconfig; do
    [ -f "$file" ] || continue
    value="$(sed -n 's/^[[:space:]]*BUNDLE_ID_PREFIX[[:space:]]*=[[:space:]]*\([^[:space:]]*\).*/\1/p' "$file" | tail -n 1)"
    [ -n "$value" ] && break
  done
  printf '%s' "${value:-com.example}"
}
PREFIX="$(bundle_prefix)"

# Есть ли на Маке профиль для bundle ID $1.
has_profile() {
  local file
  for file in "$PROFILES"/*.mobileprovision; do
    [ -e "$file" ] || continue
    [ "$(profile_bundle_id "$file")" = "$1" ] && return 0
  done
  return 1
}

# Убирает прежние профили частей $@ (phone, watch), чтобы Xcode получил у Apple новые на 7 дней.
# Часть, для которой в этом запуске подпись уже обновлена, повторно не трогает.
refresh_signing() {
  local kind file bid wanted ids=""
  for kind in "$@"; do
    case "$REFRESHED" in *" $kind "*) continue ;; esac
    REFRESHED="$REFRESHED$kind "
    case "$kind" in
      phone) ids="$ids $PREFIX.DeyeBattery $PREFIX.DeyeBattery.Widget" ;;
      watch) ids="$ids $PREFIX.DeyeBattery.watchkitapp $PREFIX.DeyeBattery.watchkitapp.Widget" ;;
    esac
  done
  [ -n "$ids" ] || return 0
  say "  беру новую подпись на 7 дней…"
  mkdir -p "$ASIDE"
  for file in "$PROFILES"/*.mobileprovision; do
    [ -e "$file" ] || continue
    bid="$(profile_bundle_id "$file")" || continue
    for wanted in $ids; do
      if [ "$bid" = "$wanted" ]; then
        mv "$file" "$ASIDE/"
        break
      fi
    done
  done
}

# Сборка не удалась: возвращает прежние профили тем частям, у которых новых нет.
restore_profiles() {
  local file
  for file in "$ASIDE"/*.mobileprovision; do
    [ -e "$file" ] || continue
    has_profile "$(profile_bundle_id "$file")" || mv "$file" "$PROFILES/"
  done
  rm -rf "$ASIDE"
  REFRESHED=" "
}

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

# Удаётся ли открыть соединение с устройством $1 (UDID). Часы могут значиться в списке устройств и при этом
# не отвечать, поэтому пробуем подключиться.
device_connected() {
  local json rc
  json="$(mktemp -t renew)"
  xcrun devicectl device info details --device "$1" --timeout 30 --json-output "$json" --quiet >/dev/null 2>&1
  /usr/bin/python3 - "$json" <<'PY'
import json, sys
try:
    state = json.load(open(sys.argv[1]))["result"]["connectionProperties"]["tunnelState"]
except Exception:
    sys.exit(1)
sys.exit(0 if state == "connected" else 1)
PY
  rc=$?
  rm -f "$json"
  return "$rc"
}

# Ждёт часы $1 (UDID) до WATCH_WAIT_MINUTES минут и подсказывает, что сделать.
wait_for_watch() {
  local deadline
  say "  проверяю связь с часами…"
  device_connected "$1" && return 0
  warn "  Мак не видит часы. Надёжнее всего перезагрузить их: держите боковую кнопку, выключите,
  включите снова и введите код. iPhone держите рядом."
  say "  жду до $WATCH_WAIT_MINUTES мин, прервать: Ctrl-C…"
  deadline=$(($(date +%s) + WATCH_WAIT_MINUTES * 60))
  while [ "$(date +%s)" -lt "$deadline" ]; do
    sleep 10
    if device_connected "$1"; then
      say "  часы на связи."
      return 0
    fi
  done
  return 1
}

# $1 — схема, $2 — UDID устройства.
build_app() {
  local log="$DERIVED/xcodebuild-$1.log"
  mkdir -p "$DERIVED"
  say "  собираю схему $1 (в первый раз дольше)…"
  # Часы подключаются через iPhone и иногда просыпаются дольше 30 секунд, которые xcodebuild ждёт по умолчанию.
  if ! xcodebuild -project "$PROJECT" -scheme "$1" -configuration Debug \
    -destination "id=$2" -destination-timeout 180 -derivedDataPath "$DERIVED" \
    -allowProvisioningUpdates build >"$log" 2>&1; then
    tail -n 25 "$log"
    if grep -q "Timed out waiting for all destinations" "$log"; then
      warn "  Устройство не отозвалось. Разбудите его (на часах поднимите руку и разблокируйте, iPhone рядом
  и разблокирован) и повторите команду."
    fi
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
# $4 — схема, $5 — папка продуктов, $6 — имя .app, $7 — чью подпись обновить (phone и/или watch)
renew_one() {
  step "$1"
  if ! pick_device "$2" "$3"; then
    # Спящие или перезагружающиеся часы бывают «unavailable»: их дождёмся ниже.
    if [ "$2" != appleWatch ] || [ -z "$DEVICE_UDID" ]; then
      fail "  устройство не найдено: подключите и разблокируйте $1, потом повторите."
      return
    fi
  fi
  say "  устройство: $DEVICE_NAME"
  # Часы ждём до того, как убирать прежние профили: если прервать ожидание, всё остаётся как было.
  if [ "$2" = appleWatch ] && ! wait_for_watch "$DEVICE_UDID"; then
    fail "  часы так и не отозвались. На них осталась прежняя подпись, даже если в списке ниже дата новее:
  там профили с этого Мака. Перезагрузите часы и повторите: scripts/renew.sh watch"
    return
  fi
  refresh_signing $7
  if ! build_app "$4" "$DEVICE_UDID"; then
    restore_profiles
    fail "  сборка не удалась, прежняя подпись осталась. Журнал: $DERIVED/xcodebuild-$4.log"
    return
  fi
  rm -rf "$ASIDE"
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
# Приложение iPhone несёт внутри себя приложение для часов. При полном обновлении новая подпись
# для часов выпускается уже при сборке для iPhone, и сроки у обоих устройств совпадают.
phone_parts=phone
[ "$mode" = all ] && phone_parts="phone watch"
if [ "$mode" = all ] || [ "$mode" = phone ]; then
  renew_one "iPhone" iPhone "${PHONE_UDID:-}" DeyeBattery Debug-iphoneos DeyeBattery.app "$phone_parts"
fi
if [ "$mode" = all ] || [ "$mode" = watch ]; then
  renew_one "Apple Watch" appleWatch "${WATCH_UDID:-}" DeyeBatteryWatch Debug-watchos DeyeBatteryWatch.app watch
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
