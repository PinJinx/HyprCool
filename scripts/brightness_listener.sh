#!/usr/bin/env bash
set -u

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(dirname "$SCRIPT_DIR")"

CONFIG="$SCRIPT_DIR/components.json"

RUNTIME_DIR="${XDG_RUNTIME_DIR:-/tmp}"
LISTENER_PID_FILE="$RUNTIME_DIR/hyprcool-brightness-listener.pid"
OSD_PID_FILE="$RUNTIME_DIR/hyprcool-brightness-osd.pid"

export HYPCOOL_DIR="$ROOT_DIR"

if [[ -f "$SCRIPT_DIR/log.sh" ]]; then
  source "$SCRIPT_DIR/log.sh"
fi

log() {
  if declare -F hyprcool_log >/dev/null 2>&1; then
    hyprcool_log "brightness" "$*"
  fi
}

cleanup() {
  rm -f "$LISTENER_PID_FILE"
  log "Brightness listener stopped"
}

trap cleanup EXIT INT TERM

echo "$$" >"$LISTENER_PID_FILE"

# ==========================================
# DEPENDENCIES
# ==========================================

if ! command -v jq >/dev/null 2>&1; then
  log "ERROR: jq is not installed"
  exit 1
fi

if ! command -v brightnessctl >/dev/null 2>&1; then
  log "ERROR: brightnessctl is not installed"
  exit 1
fi

if [[ ! -f "$CONFIG" ]]; then
  log "ERROR: components.json not found: $CONFIG"
  exit 1
fi

LAYER_SHELL_LIB="$(ldconfig -p 2>/dev/null |
  awk '/libgtk4-layer-shell\.so/{print $NF; exit}')"

if [[ -z "$LAYER_SHELL_LIB" ]]; then
  log "ERROR: libgtk4-layer-shell.so not found"
  exit 1
fi

BACKLIGHT_DIR="$(find /sys/class/backlight -mindepth 1 -maxdepth 1 2>/dev/null | head -n1)"

if [[ -z "$BACKLIGHT_DIR" || ! -f "$BACKLIGHT_DIR/brightness" ]]; then
  log "ERROR: No backlight device found under /sys/class/backlight"
  exit 1
fi

BRIGHTNESS_FILE="$BACKLIGHT_DIR/brightness"
ACTUAL_FILE="$BACKLIGHT_DIR/actual_brightness"

# ==========================================
# READ COMPONENT CONFIGURATION
# ==========================================

get_brightness_component() {
  local enabled
  local relative_path
  local brightness_script

  enabled="$(jq -r '.brightness.enabled // false' "$CONFIG" 2>/dev/null)"
  relative_path="$(jq -r '.brightness.script // empty' "$CONFIG" 2>/dev/null)"

  if [[ "$enabled" != "true" || -z "$relative_path" ]]; then
    return 1
  fi

  brightness_script="$ROOT_DIR/$relative_path"

  if [[ ! -f "$brightness_script" ]]; then
    log "ERROR: Brightness script does not exist: $brightness_script"
    return 1
  fi

  printf '%s\n' "$brightness_script"
}

# ==========================================
# BRIGHTNESS STATE
# ==========================================

get_state() {
  brightnessctl -m 2>/dev/null | awk -F',' '{print $4}'
}

# ==========================================
# LAUNCH OSD
# ==========================================

launch_osd() {
  local brightness_script
  local current_pid

  brightness_script="$(get_brightness_component)" || return

  if [[ -f "$OSD_PID_FILE" ]]; then
    read -r current_pid <"$OSD_PID_FILE" || true

    if [[ -n "${current_pid:-}" ]] && kill -0 "$current_pid" 2>/dev/null; then
      pkill -USR1 -P "$current_pid" 2>/dev/null || kill -USR1 "$current_pid" 2>/dev/null || true
      return
    fi

    rm -f "$OSD_PID_FILE"
  fi

  log "Launching Brightness OSD: $brightness_script"

  (
    export LD_PRELOAD="$LAYER_SHELL_LIB${LD_PRELOAD:+:$LD_PRELOAD}"
    export HYPCOOL_DIR="$ROOT_DIR"

    cd "$ROOT_DIR" || exit 1

    lua "$brightness_script"

    status=$?
    log "Brightness OSD exited with status $status"
    rm -f "$OSD_PID_FILE"
  ) >/dev/null 2>&1 </dev/null &

  echo "$!" >"$OSD_PID_FILE"
}

log "Brightness listener started (watching $BACKLIGHT_DIR)"
log "HyprCool root: $ROOT_DIR"

LAST_STATE="$(get_state)"

if command -v inotifywait >/dev/null 2>&1; then
  WATCH_TARGET="$BRIGHTNESS_FILE"
  [[ -f "$ACTUAL_FILE" ]] && WATCH_TARGET="$ACTUAL_FILE"

  while true; do
    inotifywait -q -e modify,close_write "$WATCH_TARGET" "$BRIGHTNESS_FILE" >/dev/null 2>&1 || true
    CURRENT_STATE="$(get_state)"
    if [[ -n "$CURRENT_STATE" && "$CURRENT_STATE" != "$LAST_STATE" ]]; then
      LAST_STATE="$CURRENT_STATE"
      launch_osd
    fi
  done
else
  while true; do
    sleep 0.2
    CURRENT_STATE="$(get_state)"
    if [[ -n "$CURRENT_STATE" && "$CURRENT_STATE" != "$LAST_STATE" ]]; then
      LAST_STATE="$CURRENT_STATE"
      launch_osd
    fi
  done
fi
