#!/bin/bash
# Налаштовує автозапуск Paloma під час входу в macOS через LaunchAgents (launchd).
#
#   scripts/macos-autostart.sh install    # встановити залежності, зібрати проєкт і ввімкнути автозапуск
#   scripts/macos-autostart.sh uninstall  # вимкнути автозапуск і видалити LaunchAgents
#   scripts/macos-autostart.sh restart    # перезапустити (наприклад, після git pull + install)
#   scripts/macos-autostart.sh status     # показати стан сервісів
#
# Створюються два агенти:
#   com.paloma.server — Express-сервер (node server/dist/server/src/index.js), робоча тека server/
#   com.paloma.client — зібраний клієнт через `vite preview` на CLIENT_PORT, з проксі /api на сервер
# Логи: ~/Library/Logs/Paloma/{server,client}.log
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
AGENTS_DIR="$HOME/Library/LaunchAgents"
LOG_DIR="$HOME/Library/Logs/Paloma"
DOMAIN="gui/$(id -u)"
SERVER_LABEL="com.paloma.server"
CLIENT_LABEL="com.paloma.client"
SERVER_ENTRY="$ROOT_DIR/server/dist/server/src/index.js"
VITE_BIN="$ROOT_DIR/client/node_modules/vite/bin/vite.js"

die() { echo "Помилка: $*" >&2; exit 1; }

[[ "$(uname -s)" == "Darwin" ]] || die "скрипт працює лише на macOS."

# Читає змінну з .env (без виконання файлу); друкує значення або порожній рядок.
env_value() {
  local key="$1" file="$ROOT_DIR/.env"
  [[ -f "$file" ]] || return 0
  sed -n "s/^[[:space:]]*${key}[[:space:]]*=[[:space:]]*//p" "$file" | tail -n 1 | sed -e 's/[[:space:]]*$//' -e 's/^"\(.*\)"$/\1/' -e "s/^'\(.*\)'$/\1/"
}

xml_escape() {
  local s="$1"
  s="${s//&/&amp;}"; s="${s//</&lt;}"; s="${s//>/&gt;}"
  printf '%s' "$s"
}

# write_plist <label> <workdir> <log> <arg>...
write_plist() {
  local label="$1" workdir="$2" log="$3"; shift 3
  local plist="$AGENTS_DIR/$label.plist" args="" arg
  for arg in "$@"; do args+="    <string>$(xml_escape "$arg")</string>"$'\n'; done
  cat > "$plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>$label</string>
  <key>ProgramArguments</key>
  <array>
$args  </array>
  <key>WorkingDirectory</key>
  <string>$(xml_escape "$workdir")</string>
  <key>EnvironmentVariables</key>
  <dict>
    <key>PATH</key>
    <string>$(xml_escape "$NODE_DIR"):/usr/local/bin:/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin</string>
    <key>NODE_ENV</key>
    <string>production</string>
  </dict>
  <key>RunAtLoad</key>
  <true/>
  <key>KeepAlive</key>
  <dict>
    <key>SuccessfulExit</key>
    <false/>
  </dict>
  <key>ThrottleInterval</key>
  <integer>10</integer>
  <key>ProcessType</key>
  <string>Background</string>
  <key>StandardOutPath</key>
  <string>$(xml_escape "$log")</string>
  <key>StandardErrorPath</key>
  <string>$(xml_escape "$log")</string>
</dict>
</plist>
EOF
  plutil -lint "$plist" >/dev/null || die "некоректний plist: $plist"
}

unload() {
  local label
  for label in "$SERVER_LABEL" "$CLIENT_LABEL"; do
    launchctl bootout "$DOMAIN/$label" 2>/dev/null || true
  done
}

load() {
  local label
  for label in "$SERVER_LABEL" "$CLIENT_LABEL"; do
    launchctl bootstrap "$DOMAIN" "$AGENTS_DIR/$label.plist"
  done
}

cmd_install() {
  NODE_BIN="$(command -v node)" || die "node не знайдено в PATH."
  NODE_DIR="$(dirname "$NODE_BIN")"
  echo "Node: $NODE_BIN ($("$NODE_BIN" --version))"

  if [[ ! -f "$ROOT_DIR/.env" ]]; then
    cp "$ROOT_DIR/.env.example" "$ROOT_DIR/.env"
    echo "Створено .env з .env.example — вкажіть у ньому PALOMA_PHOTOS_DIRS і запустіть '$0 restart'."
  fi

  echo "Встановлення залежностей…"
  (cd "$ROOT_DIR" && npm install && npm --prefix server install && npm --prefix client install)
  echo "Збирання…"
  (cd "$ROOT_DIR" && npm run build)
  [[ -f "$SERVER_ENTRY" ]] || die "не знайдено зібраний сервер: $SERVER_ENTRY"
  [[ -f "$VITE_BIN" ]] || die "не знайдено vite: $VITE_BIN"

  local client_port server_port
  client_port="$(env_value CLIENT_PORT)"; client_port="${client_port:-3000}"
  server_port="$(env_value PORT)"; server_port="${server_port:-3001}"

  mkdir -p "$AGENTS_DIR" "$LOG_DIR"
  unload
  write_plist "$SERVER_LABEL" "$ROOT_DIR/server" "$LOG_DIR/server.log" \
    "$NODE_BIN" "$SERVER_ENTRY"
  write_plist "$CLIENT_LABEL" "$ROOT_DIR/client" "$LOG_DIR/client.log" \
    "$NODE_BIN" "$VITE_BIN" preview --port "$client_port" --strictPort
  load

  echo
  echo "Автозапуск увімкнено. Paloma: http://localhost:$client_port (API на порту $server_port)"
  echo "Логи: $LOG_DIR"
}

cmd_uninstall() {
  unload
  rm -f "$AGENTS_DIR/$SERVER_LABEL.plist" "$AGENTS_DIR/$CLIENT_LABEL.plist"
  echo "Автозапуск Paloma вимкнено."
}

cmd_restart() {
  local label
  for label in "$SERVER_LABEL" "$CLIENT_LABEL"; do
    [[ -f "$AGENTS_DIR/$label.plist" ]] || die "автозапуск не встановлено, спершу виконайте '$0 install'."
    launchctl kickstart -k "$DOMAIN/$label"
  done
  echo "Paloma перезапущено."
}

cmd_status() {
  local label
  for label in "$SERVER_LABEL" "$CLIENT_LABEL"; do
    if launchctl print "$DOMAIN/$label" >/dev/null 2>&1; then
      launchctl print "$DOMAIN/$label" | awk -v l="$label" '/^\tstate =|^\tpid =|last exit code/ { gsub(/^\t+/, ""); printf "%s: %s\n", l, $0 }'
    else
      echo "$label: не встановлено"
    fi
  done
}

case "${1:-}" in
  install) cmd_install ;;
  uninstall) cmd_uninstall ;;
  restart) cmd_restart ;;
  status) cmd_status ;;
  *) sed -n '2,7p' "$0" | sed 's/^# \{0,1\}//'; exit 1 ;;
esac
