#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"

export HYPCOOL_DIR="$SCRIPT_DIR"

if [[ -f "$SCRIPT_DIR/scripts/log.sh" ]]; then
  source "$SCRIPT_DIR/scripts/log.sh"
fi

is_pid_alive() {
  local pid="${1:-}"
  [[ -n "$pid" ]] || return 1
  kill -0 "$pid" 2>/dev/null || return 1
  local st
  st="$(ps -p "$pid" -o stat= 2>/dev/null || true)"
  [[ -n "$st" && "${st:0:1}" != "Z" ]]
}

log_event() {
  if declare -F hyprcool_log >/dev/null 2>&1; then
    hyprcool_log "launch" "$*"
  fi
}

find_layer_shell_lib() {
  local lib=""
  for candidate in /usr/lib/libgtk4-layer-shell.so /usr/lib/libgtk4-layer-shell.so.0 /usr/local/lib/libgtk4-layer-shell.so; do
    if [[ -e "$candidate" ]]; then
      lib="$candidate"
      break
    fi
  done
  if [[ -z "$lib" ]]; then
    lib="$(ldconfig -p | awk '/libgtk4-layer-shell.so/ && !found {found=1; path=$NF} END {if (path) print path}')"
  fi
  printf '%s' "$lib"
}

should_preload() {
  local name="$1"
  local def="$2"
  local cfg="$HYPCOOL_DIR/settings.json"
  if [[ -f "$cfg" ]] && command -v jq >/dev/null 2>&1; then
    local val
    val="$(jq -r --arg k "$name" 'if (.preload | type) == "object" and (.preload | has($k)) then (.preload[$k] | tostring) else "" end' "$cfg" 2>/dev/null || true)"
    if [[ "$val" == "true" || "$val" == "false" ]]; then
      printf '%s' "$val"
      return
    fi
  fi
  printf '%s' "$def"
}

resolve_system_component() {
  local name="$1"
  local state_file="$SCRIPT_DIR/.current-theme"
  local theme="default"
  if [[ -f "$state_file" ]]; then
    theme="$(tr -d '[:space:]' <"$state_file")"
  fi
  if [[ -n "$theme" && "$theme" =~ ^[a-zA-Z0-9_-]+$ && "$theme" != "default" ]]; then
    local themed="$SCRIPT_DIR/themes/$theme/system/$name/main.lua"
    if [[ -f "$themed" ]]; then
      printf '%s' "$themed"
      return
    fi
  fi
  printf '%s' "$SCRIPT_DIR/themes/default/system/$name/main.lua"
}

if [[ "${1:-}" == "--power" || "${1:-}" == "--wifi" || "${1:-}" == "--settings" || "${1:-}" == "--bluetooth" || "${1:-}" == "--display" || "${1:-}" == "--calendar" || "${1:-}" == "--appdrawer" || "${1:-}" == "--keybinds" || "${1:-}" == "--drawer" || "${1:-}" == "--wallpaper" || "${1:-}" == "--notify" || "${1:-}" == "--themeswitcher" ]]; then
  LIB="$(find_layer_shell_lib)"

  if [[ -z "$LIB" ]]; then
    echo "HyprCool: gtk4-layer-shell not found" >&2
    exit 1
  fi

  export LD_PRELOAD="$LIB${LD_PRELOAD:+:$LD_PRELOAD}"
  RUNTIME_DIR="${XDG_RUNTIME_DIR:-/tmp}"
  comp_name="${1#--}"
  comp_pid_file="$RUNTIME_DIR/hyprcool-${comp_name}.pid"
  is_resident=false
  extra_args=()

  case "$1" in
    --settings) target="$(resolve_system_component settings)"; is_resident="$(should_preload settings true)" ;;
    --wifi|--bluetooth|--display)
      comp_name="settings"
      comp_pid_file="$RUNTIME_DIR/hyprcool-settings.pid"
      target="$(resolve_system_component settings)"
      is_resident="$(should_preload settings true)"
      printf '%s\n' "${1#--}" >"$RUNTIME_DIR/hyprcool-settings-tab"
      extra_args=(--tab "${1#--}")
      ;;
    --calendar) target="$(resolve_system_component calendar)" ;;
    --appdrawer) target="$(resolve_system_component appdrawer)"; is_resident="$(should_preload appdrawer true)" ;;
    --keybinds) target="$(resolve_system_component keybinds)" ;;
    --power) target="$(resolve_system_component power-wheel)" ;;
    --drawer) target="$(resolve_system_component drawer)"; is_resident="$(should_preload drawer true)" ;;
    --wallpaper) target="$(resolve_system_component wallpaper)"; is_resident="$(should_preload wallpaper false)" ;;
    --notify) target="$(resolve_system_component notify)"; is_resident="$(should_preload notify true)" ;;
    --themeswitcher) target="$(resolve_system_component themeswitcher)" ;;
  esac

  if [[ "$is_resident" == true && "$comp_name" != "notify" ]]; then
    daemon_pid_file="$RUNTIME_DIR/hyprcool-daemon.pid"
    daemon_cmd_file="$RUNTIME_DIR/hyprcool-daemon.cmd"
    if [[ -f "$daemon_pid_file" ]]; then
      daemon_pid=""
      read -r daemon_pid <"$daemon_pid_file" || true
      if is_pid_alive "${daemon_pid:-}"; then
        cmd="toggle $comp_name"
        if [[ "$1" == "--wifi" || "$1" == "--bluetooth" || "$1" == "--display" ]]; then
          cmd="toggle settings ${1#--}"
        fi
        printf '%s\n' "$cmd" >"${daemon_cmd_file}.tmp" && mv "${daemon_cmd_file}.tmp" "$daemon_cmd_file"
        log_event "Daemon dispatch: $cmd (PID $daemon_pid)"
        kill -USR1 "$daemon_pid" 2>/dev/null || true
        exit 0
      fi
      rm -f "$daemon_pid_file"
    fi
  fi

  if [[ -f "$comp_pid_file" ]]; then
    old_pid=""
    read -r old_pid <"$comp_pid_file" || true
    if is_pid_alive "${old_pid:-}"; then
      log_event "Toggling $comp_name (PID $old_pid, resident=$is_resident)"
      if [[ "$is_resident" == true ]]; then
        kill -USR1 "$old_pid" 2>/dev/null || true
      else
        kill "$old_pid" 2>/dev/null || true
        rm -f "$comp_pid_file"
      fi
      exit 0
    fi
    rm -f "$comp_pid_file"
  fi

  if pgrep -f "$target" >/dev/null 2>&1; then
    if [[ "$is_resident" == true ]]; then
      pkill -USR1 -f "$target" 2>/dev/null || true
    else
      pkill -f "$target" 2>/dev/null || true
    fi
    exit 0
  fi

  echo "$$" >"$comp_pid_file"
  log_event "Starting $comp_name (resident=$is_resident)"
  if [[ "$is_resident" == false ]]; then
    exec lua "$target" --oneshot "${extra_args[@]}"
  fi
  exec lua "$target" "${extra_args[@]}"
fi

STATE_FILE="$SCRIPT_DIR/.current-theme"
THEMES_DIR="$SCRIPT_DIR/themes"
DEFAULT_THEME="cyberpunk"

if [[ -f "$STATE_FILE" ]]; then
  THEME="$(tr -d '[:space:]' <"$STATE_FILE")"
else
  THEME="$DEFAULT_THEME"
fi

if [[ ! "$THEME" =~ ^[a-zA-Z0-9_-]+$ ]]; then
  echo "HyprCool: Invalid theme name: $THEME" >&2
  exit 1
fi

THEME_DIR="$THEMES_DIR/$THEME/waybar"
CONFIG="$THEME_DIR/modules.json"
STYLE="$THEME_DIR/colors.css"

# Fallback
if [[ ! -d "$THEME_DIR" ]]; then
  echo "HyprCool: Theme '$THEME' does not exist. Using '$DEFAULT_THEME'." >&2

  THEME="$DEFAULT_THEME"
  THEME_DIR="$THEMES_DIR/$THEME/waybar"
  CONFIG="$THEME_DIR/modules.json"
  STYLE="$THEME_DIR/colors.css"
fi

# Validate files
if [[ ! -f "$CONFIG" || ! -f "$STYLE" ]]; then
  echo "HyprCool: Missing modules.json or colors.css in $THEME_DIR" >&2
  exit 1
fi

if ! command -v waybar >/dev/null 2>&1; then
  echo "HyprCool: Waybar is not installed." >&2
  exit 1
fi

RUNTIME_DIR="${XDG_RUNTIME_DIR:-/tmp}"

sync_components_json() {
  local theme="$1"
  local master_dir="$THEMES_DIR/default/components"
  local out_file="$SCRIPT_DIR/scripts/components.json"

  if [[ ! -d "$master_dir" ]] || ! command -v jq >/dev/null 2>&1; then
    return
  fi

  local json="{}"
  local dir name script rel
  for dir in "$master_dir"/*/; do
    [[ -d "$dir" ]] || continue
    name="$(basename "$dir")"
    if [[ "$theme" != "default" && -f "$THEMES_DIR/$theme/components/$name/main.lua" ]]; then
      script="$THEMES_DIR/$theme/components/$name/main.lua"
    elif [[ -f "$master_dir/$name/main.lua" ]]; then
      script="$master_dir/$name/main.lua"
    else
      continue
    fi
    rel="${script#"$SCRIPT_DIR/"}"
    json="$(jq --arg k "$name" --arg s "$rel" '. + {($k): {"enabled": true, "script": $s}}' <<<"$json")"
  done

  printf '%s\n' "$json" >"${out_file}.tmp" && mv "${out_file}.tmp" "$out_file"
}

if [[ "${1:-}" != "--waybar" ]]; then
  sync_components_json "$THEME"
fi

start_listener() {
  local name="$1"
  local script="$2"
  local pid_file="$3"

  if [[ ! -x "$script" ]]; then
    return
  fi

  if [[ -f "$pid_file" ]]; then
    local pid=""
    read -r pid <"$pid_file" || true

    if [[ -n "${pid:-}" ]] && kill -0 "$pid" 2>/dev/null; then
      pkill -P "$pid" 2>/dev/null || true
      kill "$pid" 2>/dev/null || true
    fi
    rm -f "$pid_file"
  fi

  "$script" >/dev/null 2>&1 </dev/null &
  echo "$!" >"$pid_file"
  echo "HyprCool: Started $name listener (PID $!)"
}

if [[ "${1:-}" != "--waybar" ]]; then
  start_listener "volume" "$SCRIPT_DIR/scripts/vol_listener.sh" "$RUNTIME_DIR/hyprcool-vol-listener.pid"
  start_listener "brightness" "$SCRIPT_DIR/scripts/brightness_listener.sh" "$RUNTIME_DIR/hyprcool-brightness-listener.pid"
  start_listener "trackpad" "$SCRIPT_DIR/scripts/trackpad_listener.sh" "$RUNTIME_DIR/hyprcool-trackpad-listener.pid"
  start_listener "airplane" "$SCRIPT_DIR/scripts/airplane_listener.sh" "$RUNTIME_DIR/hyprcool-airplane-listener.pid"
  start_listener "notifications" "$SCRIPT_DIR/scripts/notif_listener.sh" "$RUNTIME_DIR/hyprcool-notif-listener.pid"
fi

prewarm_component() {
  local name="$1"
  local target="$2"
  local pid_file="$RUNTIME_DIR/hyprcool-${name}.pid"
  local lib
  lib="$(find_layer_shell_lib)"
  if [[ -z "$lib" || ! -f "$target" ]]; then
    return
  fi

  if [[ -f "$pid_file" ]]; then
    local old_pid=""
    read -r old_pid <"$pid_file" || true
    if [[ -n "${old_pid:-}" ]] && kill -0 "$old_pid" 2>/dev/null; then
      kill "$old_pid" 2>/dev/null || true
    fi
    rm -f "$pid_file"
  fi
  pkill -f "$target" 2>/dev/null || true

  if command -v setsid >/dev/null 2>&1; then
    LD_PRELOAD="$lib${LD_PRELOAD:+:$LD_PRELOAD}" setsid -f lua "$target" --hidden >/dev/null 2>&1 </dev/null
    sleep 0.05
    local new_pid
    new_pid="$(pgrep -fn "$target" 2>/dev/null || true)"
    if [[ -n "$new_pid" ]]; then
      echo "$new_pid" >"$pid_file"
    fi
  else
    LD_PRELOAD="$lib${LD_PRELOAD:+:$LD_PRELOAD}" lua "$target" --hidden >/dev/null 2>&1 </dev/null &
    echo "$!" >"$pid_file"
  fi
}

start_daemon() {
  local daemon_script="$SCRIPT_DIR/scripts/hyprcool-daemon.lua"
  local daemon_pid_file="$RUNTIME_DIR/hyprcool-daemon.pid"
  local lib
  lib="$(find_layer_shell_lib)"
  if [[ -z "$lib" || ! -f "$daemon_script" ]]; then
    return
  fi

  # Stop any previous daemon or legacy standalone prewarmed panels
  if [[ -f "$daemon_pid_file" ]]; then
    local old_pid=""
    read -r old_pid <"$daemon_pid_file" || true
    if [[ -n "${old_pid:-}" ]] && kill -0 "$old_pid" 2>/dev/null; then
      kill "$old_pid" 2>/dev/null || true
    fi
    rm -f "$daemon_pid_file"
  fi
  pkill -f "$daemon_script" 2>/dev/null || true
  pkill -f "$SCRIPT_DIR/components/hyprcool-daemon.lua" 2>/dev/null || true
  for legacy in appdrawer drawer settings wifi wallpaper; do
    local lf="$RUNTIME_DIR/hyprcool-${legacy}.pid"
    if [[ -f "$lf" ]]; then
      local lpid=""
      read -r lpid <"$lf" || true
      if [[ -n "${lpid:-}" ]] && kill -0 "$lpid" 2>/dev/null; then
        kill "$lpid" 2>/dev/null || true
      fi
      rm -f "$lf"
    fi
    pkill -f "$SCRIPT_DIR/components/${legacy}.lua" 2>/dev/null || true
    pkill -f "$SCRIPT_DIR/themes/.*/system/${legacy}/main.lua" 2>/dev/null || true
  done

  if [[ "$(should_preload appdrawer true)" == true || "$(should_preload drawer true)" == true || "$(should_preload settings true)" == true || "$(should_preload wallpaper false)" == true ]]; then
    if command -v setsid >/dev/null 2>&1; then
      LD_PRELOAD="$lib${LD_PRELOAD:+:$LD_PRELOAD}" setsid -f lua "$daemon_script" >/dev/null 2>&1 </dev/null
    else
      LD_PRELOAD="$lib${LD_PRELOAD:+:$LD_PRELOAD}" lua "$daemon_script" >/dev/null 2>&1 </dev/null &
    fi
    sleep 0.05
    local new_dpid
    new_dpid="$(pgrep -fn "$daemon_script" 2>/dev/null || true)"
    if [[ -n "$new_dpid" ]]; then
      echo "$new_dpid" >"$daemon_pid_file"
      echo "HyprCool: Started shared daemon (PID $new_dpid)"
      log_event "Started shared daemon (PID $new_dpid)"
    fi
  fi
}

if [[ "${1:-}" != "--waybar" ]]; then
  start_daemon

  notify_script="$(resolve_system_component notify)"
  if [[ "$(should_preload notify true)" == true ]]; then
    prewarm_component "notify" "$notify_script"
  else
    pkill -f "$notify_script" 2>/dev/null || true
    rm -f "$RUNTIME_DIR/hyprcool-notify.pid"
  fi

  if [[ -x "$SCRIPT_DIR/scripts/wallpaper.sh" ]]; then
    "$SCRIPT_DIR/scripts/wallpaper.sh" || true
  fi
fi

echo "HyprCool: Launching Waybar theme '$THEME'"
log_event "Launching Waybar (theme=$THEME, mode=${1:-full})"

if pgrep -x waybar >/dev/null 2>&1; then
  pkill -x waybar 2>/dev/null || true
  for _ in {1..20}; do
    if ! pgrep -x waybar >/dev/null 2>&1; then
      break
    fi
    sleep 0.1
  done
  if pgrep -x waybar >/dev/null 2>&1; then
    pkill -9 -x waybar 2>/dev/null || true
    sleep 0.1
  fi
fi

if [[ "${1:-}" == "--waybar" ]]; then
  unset LD_PRELOAD
  if command -v setsid >/dev/null 2>&1; then
    setsid -f waybar --config "$CONFIG" --style "$STYLE" >/dev/null 2>&1 </dev/null
  else
    nohup waybar --config "$CONFIG" --style "$STYLE" >/dev/null 2>&1 </dev/null &
  fi
  exit 0
fi

unset LD_PRELOAD
exec waybar --config "$CONFIG" --style "$STYLE"
