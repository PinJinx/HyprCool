#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd -- "$SCRIPT_DIR/.." && pwd)"
THEME_SETTINGS="$ROOT_DIR/.themesettings"
DEFAULT_PALETTE="adaptive-dark"

if [[ -f "$SCRIPT_DIR/log.sh" ]]; then
  source "$SCRIPT_DIR/log.sh"
fi

tlog() {
  if declare -F hyprcool_log >/dev/null 2>&1; then
    hyprcool_log "theme-palette" "$*"
  fi
}

valid_palette() {
  case "${1:-}" in
    adaptive-dark|adaptive-light|wallpaper) return 0 ;;
    *) return 1 ;;
  esac
}

ensure_settings() {
  if [[ ! -f "$THEME_SETTINGS" ]]; then
    printf '{\n  "palette": "%s"\n}\n' "$DEFAULT_PALETTE" >"${THEME_SETTINGS}.tmp"
    mv "${THEME_SETTINGS}.tmp" "$THEME_SETTINGS"
  fi
}

read_palette() {
  ensure_settings
  local pal=""
  if command -v jq >/dev/null 2>&1; then
    pal="$(jq -r '.palette // empty' "$THEME_SETTINGS" 2>/dev/null || true)"
  else
    pal="$(sed -n 's/.*"palette"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$THEME_SETTINGS" | head -n1)"
  fi
  if valid_palette "$pal"; then
    printf '%s' "$pal"
  else
    printf '%s' "$DEFAULT_PALETTE"
  fi
}

write_palette() {
  local pal="$1"
  if ! valid_palette "$pal"; then
    echo "HyprCool: Invalid palette '$pal'" >&2
    return 1
  fi
  if command -v jq >/dev/null 2>&1 && [[ -f "$THEME_SETTINGS" ]]; then
    if jq --arg p "$pal" '.palette = $p' "$THEME_SETTINGS" >"${THEME_SETTINGS}.tmp" 2>/dev/null; then
      mv "${THEME_SETTINGS}.tmp" "$THEME_SETTINGS"
      return 0
    fi
    rm -f "${THEME_SETTINGS}.tmp"
  fi
  printf '{\n  "palette": "%s"\n}\n' "$pal" >"${THEME_SETTINGS}.tmp"
  mv "${THEME_SETTINGS}.tmp" "$THEME_SETTINGS"
}

next_palette() {
  case "$1" in
    adaptive-dark) printf '%s' "adaptive-light" ;;
    adaptive-light) printf '%s' "wallpaper" ;;
    wallpaper) printf '%s' "adaptive-dark" ;;
    *) printf '%s' "$DEFAULT_PALETTE" ;;
  esac
}

print_status_json() {
  local pal
  pal="$(read_palette)"
  local icon label
  case "$pal" in
    adaptive-dark)
      icon="󰖔"
      label="Adaptive Dark"
      ;;
    adaptive-light)
      icon="󰖨"
      label="Adaptive Light"
      ;;
    wallpaper)
      icon="󰏘"
      label="Wallpaper"
      ;;
  esac
  printf '{"text":"%s","tooltip":"Color Theme: %s\\nClick to switch","class":"%s"}\n' "$icon" "$label" "$pal"
}

apply_and_reload() {
  if [[ -x "$SCRIPT_DIR/wallpaper.sh" ]]; then
    "$SCRIPT_DIR/wallpaper.sh" || true
  fi
  pkill -SIGUSR2 -x waybar 2>/dev/null || true
  pkill -RTMIN+8 -x waybar 2>/dev/null || true
}

case "${1:-}" in
  --status)
    print_status_json
    ;;
  --get)
    read_palette
    printf '\n'
    ;;
  --set)
    target="${2:-}"
    if ! valid_palette "$target"; then
      echo "Usage: $0 --set <adaptive-dark|adaptive-light|wallpaper>" >&2
      exit 1
    fi
    write_palette "$target"
    tlog "Set palette: $target"
    apply_and_reload
    ;;
  --toggle|"")
    current="$(read_palette)"
    target="$(next_palette "$current")"
    write_palette "$target"
    tlog "Toggled palette: $current -> $target"
    apply_and_reload
    ;;
  *)
    echo "Usage: $0 [--status|--get|--toggle|--set <adaptive-dark|adaptive-light|wallpaper>]" >&2
    exit 1
    ;;
esac
