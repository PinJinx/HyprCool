#!/usr/bin/env bash
set -u

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(dirname "$SCRIPT_DIR")"

CONFIG="$SCRIPT_DIR/components.json"

RUNTIME_DIR="${XDG_RUNTIME_DIR:-/tmp}"
LISTENER_PID_FILE="$RUNTIME_DIR/hyprcool-vol-listener.pid"
OSD_PID_FILE="$RUNTIME_DIR/hyprcool-volume-osd.pid"

export HYPCOOL_DIR="$ROOT_DIR"

if [[ -f "$SCRIPT_DIR/log.sh" ]]; then
  source "$SCRIPT_DIR/log.sh"
fi

log() {
  if declare -F hyprcool_log >/dev/null 2>&1; then
    hyprcool_log "volume" "$*"
  fi
}

cleanup() {
  rm -f "$LISTENER_PID_FILE"
  log "Volume listener stopped"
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

if ! command -v pactl >/dev/null 2>&1; then
  log "ERROR: pactl is not installed"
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

# ==========================================
# READ COMPONENT CONFIGURATION
# ==========================================

get_volume_component() {
  local enabled
  local relative_path
  local volume_script

  enabled="$(jq -r '.volume.enabled // false' "$CONFIG" 2>/dev/null)"
  relative_path="$(jq -r '.volume.script // empty' "$CONFIG" 2>/dev/null)"

  if [[ "$enabled" != "true" || -z "$relative_path" ]]; then
    return 1
  fi

  volume_script="$ROOT_DIR/$relative_path"

  if [[ ! -f "$volume_script" ]]; then
    log "ERROR: Volume script does not exist: $volume_script"
    return 1
  fi

  printf '%s\n' "$volume_script"
}

# ==========================================
# VOLUME STATE
# ==========================================

get_state() {
  {
    pactl get-sink-volume @DEFAULT_SINK@ 2>/dev/null
    pactl get-sink-mute @DEFAULT_SINK@ 2>/dev/null
  }
}

# ==========================================
# LAUNCH OSD
# ==========================================

launch_osd() {
  local volume_script
  local current_pid

  volume_script="$(get_volume_component)" || return

  # Check for an existing OSD
  if [[ -f "$OSD_PID_FILE" ]]; then
    read -r current_pid <"$OSD_PID_FILE" || true

    if [[ -n "${current_pid:-}" ]] && kill -0 "$current_pid" 2>/dev/null; then
      pkill -USR1 -P "$current_pid" 2>/dev/null || kill -USR1 "$current_pid" 2>/dev/null || true
      return
    fi

    rm -f "$OSD_PID_FILE"
  fi

  log "Launching OSD: $volume_script"

  (
    export LD_PRELOAD="$LAYER_SHELL_LIB${LD_PRELOAD:+:$LD_PRELOAD}"
    export HYPCOOL_DIR="$ROOT_DIR"

    cd "$ROOT_DIR" || exit 1

    lua "$volume_script"

    status=$?
    log "OSD exited with status $status"
    rm -f "$OSD_PID_FILE"
  ) >/dev/null 2>&1 </dev/null &

  echo "$!" >"$OSD_PID_FILE"
}

log "Volume listener started"
log "HyprCool root: $ROOT_DIR"

while true; do

  LAST_STATE="$(get_state)"

  if [[ -z "$LAST_STATE" ]]; then
    log "WARNING: Unable to read volume state"
  fi

  while IFS= read -r event; do

    case "$event" in
    *"on sink #"* | *"on server #"*)

      CURRENT_STATE="$(get_state)"

      if [[ -n "$CURRENT_STATE" && "$CURRENT_STATE" != "$LAST_STATE" ]]; then
        LAST_STATE="$CURRENT_STATE"
        launch_osd
      fi
      ;;
    esac

  done < <(pactl subscribe 2>/dev/null)

  log "PulseAudio subscription ended; reconnecting"
  sleep 1

done
