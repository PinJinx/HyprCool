#!/usr/bin/env bash
set -u

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(dirname "$SCRIPT_DIR")"

CONFIG="$SCRIPT_DIR/components.json"

RUNTIME_DIR="${XDG_RUNTIME_DIR:-/tmp}"
LISTENER_PID_FILE="$RUNTIME_DIR/hyprcool-airplane-listener.pid"
OSD_PID_FILE="$RUNTIME_DIR/hyprcool-airplane-osd.pid"

export HYPCOOL_DIR="$ROOT_DIR"

if [[ -f "$SCRIPT_DIR/log.sh" ]]; then
  source "$SCRIPT_DIR/log.sh"
fi

log() {
  if declare -F hyprcool_log >/dev/null 2>&1; then
    hyprcool_log "airplane" "$*"
  fi
}

cleanup() {
  rm -f "$LISTENER_PID_FILE"
  log "Airplane listener stopped"
}

trap cleanup EXIT INT TERM

echo "$$" >"$LISTENER_PID_FILE"

if ! command -v jq >/dev/null 2>&1; then
  log "ERROR: jq is not installed"
  exit 1
fi

if ! command -v rfkill >/dev/null 2>&1; then
  log "ERROR: rfkill is not installed"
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

get_airplane_component() {
  local enabled
  local relative_path
  local script_path

  enabled="$(jq -r '.airplane.enabled // false' "$CONFIG" 2>/dev/null)"
  relative_path="$(jq -r '.airplane.script // empty' "$CONFIG" 2>/dev/null)"

  if [[ "$enabled" != "true" || -z "$relative_path" ]]; then
    return 1
  fi

  script_path="$ROOT_DIR/$relative_path"
  if [[ ! -f "$script_path" ]]; then
    log "ERROR: Airplane script does not exist: $script_path"
    return 1
  fi

  printf '%s\n' "$script_path"
}

get_state() {
  local has_dev=false
  local all_blocked=true

  while read -r dev_type soft; do
    if [[ "$dev_type" == "wlan" || "$dev_type" == "bluetooth" ]]; then
      has_dev=true
      if [[ "$soft" != "blocked" ]]; then
        all_blocked=false
      fi
    fi
  done < <(rfkill -n -o TYPE,SOFT 2>/dev/null)

  if [[ "$has_dev" == true && "$all_blocked" == true ]]; then
    echo "on"
  else
    echo "off"
  fi
}

launch_osd() {
  local state="$1"
  local script_path
  local current_pid

  script_path="$(get_airplane_component)" || return

  if [[ -f "$OSD_PID_FILE" ]]; then
    read -r current_pid <"$OSD_PID_FILE" || true
    if [[ -n "${current_pid:-}" ]] && kill -0 "$current_pid" 2>/dev/null; then
      kill "$current_pid" 2>/dev/null || true
    fi
    rm -f "$OSD_PID_FILE"
  fi

  log "Launching Airplane OSD ($state): $script_path"

  (
    export LD_PRELOAD="$LAYER_SHELL_LIB${LD_PRELOAD:+:$LD_PRELOAD}"
    export HYPCOOL_DIR="$ROOT_DIR"
    cd "$ROOT_DIR" || exit 1
    lua "$script_path" "$state"
    rm -f "$OSD_PID_FILE"
  ) >/dev/null 2>&1 </dev/null &

  echo "$!" >"$OSD_PID_FILE"
}

log "Airplane listener started"
LAST_STATE="$(get_state)"

while true; do
  while IFS= read -r _; do
    CURRENT_STATE="$(get_state)"
    if [[ "$CURRENT_STATE" != "$LAST_STATE" ]]; then
      LAST_STATE="$CURRENT_STATE"
      launch_osd "$CURRENT_STATE"
    fi
  done < <(rfkill event 2>/dev/null)

  log "rfkill event stream ended; retrying"
  sleep 1
done
