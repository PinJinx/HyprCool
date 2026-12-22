#!/usr/bin/env bash
set -u

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(dirname "$SCRIPT_DIR")"

CONFIG="$SCRIPT_DIR/components.json"

RUNTIME_DIR="${XDG_RUNTIME_DIR:-/tmp}"
LISTENER_PID_FILE="$RUNTIME_DIR/hyprcool-trackpad-listener.pid"
OSD_PID_FILE="$RUNTIME_DIR/hyprcool-trackpad-osd.pid"
STATE_OVERRIDE_FILE="$RUNTIME_DIR/hyprcool-trackpad-disabled"

export HYPCOOL_DIR="$ROOT_DIR"

if [[ -f "$SCRIPT_DIR/log.sh" ]]; then
  source "$SCRIPT_DIR/log.sh"
fi

log() {
  if declare -F hyprcool_log >/dev/null 2>&1; then
    hyprcool_log "trackpad" "$*"
  fi
}

cleanup() {
  rm -f "$LISTENER_PID_FILE"
  log "Trackpad listener stopped"
}

trap cleanup EXIT INT TERM

echo "$$" >"$LISTENER_PID_FILE"

if ! command -v jq >/dev/null 2>&1; then
  log "ERROR: jq is not installed"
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

# Auto-detect Hyprland instance signature if not inherited
if [[ -z "${HYPRLAND_INSTANCE_SIGNATURE:-}" && -d "$RUNTIME_DIR/hypr" ]]; then
  HYPRLAND_INSTANCE_SIGNATURE="$(ls -t "$RUNTIME_DIR/hypr" 2>/dev/null | head -n1)"
  export HYPRLAND_INSTANCE_SIGNATURE
fi

TOUCHPAD_NAME=""
if command -v hyprctl >/dev/null 2>&1 && [[ -n "${HYPRLAND_INSTANCE_SIGNATURE:-}" ]]; then
  TOUCHPAD_NAME="$(hyprctl devices -j 2>/dev/null |
    jq -r '.mice[]? | select(.name | test("touchpad|trackpad|elan|synaptics"; "i")) | .name' | head -n1)"
  log "Detected Hyprland touchpad: ${TOUCHPAD_NAME:-none}"
fi

get_trackpad_component() {
  local enabled
  local relative_path
  local script_path

  enabled="$(jq -r '.trackpad.enabled // false' "$CONFIG" 2>/dev/null)"
  relative_path="$(jq -r '.trackpad.script // empty' "$CONFIG" 2>/dev/null)"

  if [[ "$enabled" != "true" || -z "$relative_path" ]]; then
    return 1
  fi

  script_path="$ROOT_DIR/$relative_path"
  if [[ ! -f "$script_path" ]]; then
    log "ERROR: Trackpad script does not exist: $script_path"
    return 1
  fi

  printf '%s\n' "$script_path"
}

get_state() {
  if grep -q "1" /sys/class/input/input*/inhibited 2>/dev/null; then
    echo "disabled"
    return
  fi

  if [[ -n "$TOUCHPAD_NAME" ]] && command -v hyprctl >/dev/null 2>&1; then
    local enabled_val
    enabled_val="$(hyprctl getoption "device[$TOUCHPAD_NAME]:enabled" -j 2>/dev/null | jq -r '.int // 1' 2>/dev/null)"
    if [[ "$enabled_val" == "0" ]]; then
      echo "disabled"
      return
    fi
  fi

  if [[ -f "$STATE_OVERRIDE_FILE" ]]; then
    local val
    val="$(<"$STATE_OVERRIDE_FILE")"
    if [[ "$val" == "1" || "$val" == "true" ]]; then
      echo "disabled"
      return
    fi
  fi

  echo "enabled"
}

launch_osd() {
  local state="$1"
  local script_path
  local current_pid

  script_path="$(get_trackpad_component)" || return

  if [[ -f "$OSD_PID_FILE" ]]; then
    read -r current_pid <"$OSD_PID_FILE" || true
    if [[ -n "${current_pid:-}" ]] && kill -0 "$current_pid" 2>/dev/null; then
      kill "$current_pid" 2>/dev/null || true
    fi
    rm -f "$OSD_PID_FILE"
  fi

  log "Launching Trackpad OSD ($state): $script_path"

  (
    export LD_PRELOAD="$LAYER_SHELL_LIB${LD_PRELOAD:+:$LD_PRELOAD}"
    export HYPCOOL_DIR="$ROOT_DIR"
    cd "$ROOT_DIR" || exit 1
    lua "$script_path" "$state"
    rm -f "$OSD_PID_FILE"
  ) >/dev/null 2>&1 </dev/null &

  echo "$!" >"$OSD_PID_FILE"
}

log "Trackpad listener started"
LAST_STATE="$(get_state)"

while true; do
  sleep 0.25
  CURRENT_STATE="$(get_state)"
  if [[ "$CURRENT_STATE" != "$LAST_STATE" ]]; then
    LAST_STATE="$CURRENT_STATE"
    launch_osd "$CURRENT_STATE"
  fi
done
