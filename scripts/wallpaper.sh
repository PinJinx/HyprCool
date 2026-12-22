#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd -- "$SCRIPT_DIR/.." && pwd)"
WAL_CACHE_DIR="${XDG_CACHE_HOME:-$HOME/.cache}/wal"
WAL_JSON="$WAL_CACHE_DIR/colors.json"
OUT_CSS="$ROOT_DIR/wal-colors.css"
DEFAULT_THEME_CSS="$ROOT_DIR/themes/default/colors.css"
THEME_SETTINGS="$ROOT_DIR/.themesettings"
DEFAULT_PALETTE="adaptive-dark"
RUNTIME_DIR="${XDG_RUNTIME_DIR:-/tmp}"
HIDDEN_STATE="$RUNTIME_DIR/hyprcool-hidden-windows"

if [[ -f "$SCRIPT_DIR/log.sh" ]]; then
  source "$SCRIPT_DIR/log.sh"
fi

wlog() {
  if declare -F hyprcool_log >/dev/null 2>&1; then
    hyprcool_log "wallpaper" "$*"
  fi
}

hide_ui() {
  pkill -x waybar 2>/dev/null || true

  if command -v hyprctl >/dev/null 2>&1 && command -v jq >/dev/null 2>&1; then
    local active_ws
    active_ws="$(hyprctl activeworkspace -j 2>/dev/null | jq -r '.id // empty' 2>/dev/null || true)"
    if [[ -n "$active_ws" ]]; then
      local batch=""
      : >"${HIDDEN_STATE}.tmp"
      local addr
      while IFS= read -r addr; do
        if [[ -n "$addr" ]]; then
          printf '%s %s\n' "$addr" "$active_ws" >>"${HIDDEN_STATE}.tmp"
          batch+="dispatch movetoworkspacesilent special:hyprcool_hide,address:${addr} ; "
        fi
      done < <(hyprctl clients -j 2>/dev/null | jq -r --argjson ws "$active_ws" '.[] | select(.workspace.id == $ws and .mapped == true) | .address' 2>/dev/null || true)

      if [[ -s "${HIDDEN_STATE}.tmp" ]]; then
        mv "${HIDDEN_STATE}.tmp" "$HIDDEN_STATE"
        hyprctl --batch "$batch" >/dev/null 2>&1 || true
      else
        rm -f "${HIDDEN_STATE}.tmp" "$HIDDEN_STATE"
      fi
    fi
  fi
}

show_ui() {
  if [[ -f "$HIDDEN_STATE" ]] && command -v hyprctl >/dev/null 2>&1; then
    local batch=""
    local addr ws
    while read -r addr ws; do
      if [[ -n "$addr" && -n "$ws" ]]; then
        batch+="dispatch movetoworkspacesilent ${ws},address:${addr} ; "
      fi
    done <"$HIDDEN_STATE"
    rm -f "$HIDDEN_STATE"
    if [[ -n "$batch" ]]; then
      hyprctl --batch "$batch" >/dev/null 2>&1 || true
    fi
  fi

  if [[ -x "$ROOT_DIR/launch.sh" ]]; then
    "$ROOT_DIR/launch.sh" --waybar >/dev/null 2>&1 || true
  fi
}

valid_hex() {
  local val="${1:-}"
  local fallback="$2"
  val="${val#"${val%%[![:space:]]*}"}"
  val="${val%"${val##*[![:space:]]}"}"
  if [[ "$val" =~ ^#[0-9a-fA-F]{6}$ ]]; then
    printf '%s' "${val,,}"
  else
    printf '%s' "$fallback"
  fi
}

mix_hex() {
  local c1="${1#\#}"
  local c2="${2#\#}"
  local pct="$3" # 0..100 integer weight of c2
  local inv=$((100 - pct))

  local r1=$((16#${c1:0:2})) g1=$((16#${c1:2:2})) b1=$((16#${c1:4:2}))
  local r2=$((16#${c2:0:2})) g2=$((16#${c2:2:2})) b2=$((16#${c2:4:2}))

  local r=$(((r1 * inv + r2 * pct + 50) / 100))
  local g=$(((g1 * inv + g2 * pct + 50) / 100))
  local b=$(((b1 * inv + b2 * pct + 50) / 100))

  ((r < 0)) && r=0; ((r > 255)) && r=255
  ((g < 0)) && g=0; ((g > 255)) && g=255
  ((b < 0)) && b=0; ((b > 255)) && b=255

  printf '#%02x%02x%02x' "$r" "$g" "$b"
}

contrast_on() {
  local bg="${1#\#}"
  local dark="$2"
  local light="${3:-#ffffff}"
  local r=$((16#${bg:0:2})) g=$((16#${bg:2:2})) b=$((16#${bg:4:2}))
  # 0.299*r + 0.587*g + 0.114*b > 0.55*255 (= 140250 scaled by 1000)
  local luma=$((299 * r + 587 * g + 114 * b))
  if ((luma > 140250)); then
    printf '%s' "$dark"
  else
    printf '%s' "$light"
  fi
}

hex_luma() {
  local hex="${1#\#}"
  local r=$((16#${hex:0:2})) g=$((16#${hex:2:2})) b=$((16#${hex:4:2}))
  printf '%d' $((299 * r + 587 * g + 114 * b))
}

read_palette_mode() {
  if [[ ! -f "$THEME_SETTINGS" ]]; then
    printf '{\n  "palette": "%s"\n}\n' "$DEFAULT_PALETTE" >"${THEME_SETTINGS}.tmp"
    mv "${THEME_SETTINGS}.tmp" "$THEME_SETTINGS"
  fi
  local pal=""
  if command -v jq >/dev/null 2>&1; then
    pal="$(jq -r '.palette // empty' "$THEME_SETTINGS" 2>/dev/null || true)"
  else
    pal="$(sed -n 's/.*"palette"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$THEME_SETTINGS" | head -n1)"
  fi
  case "$pal" in
    adaptive-dark|adaptive-light|wallpaper) printf '%s' "$pal" ;;
    *) printf '%s' "$DEFAULT_PALETTE" ;;
  esac
}

apply_wallpaper() {
  local wp="$1"
  local sync_only="${2:-false}"
  if [[ ! -f "$wp" ]]; then
    echo "HyprCool wallpaper.sh: file not found: $wp" >&2
    return 1
  fi
  wp="$(readlink -f -- "$wp")"
  wlog "Applying wallpaper: $wp (sync_only=$sync_only)"

  if [[ "$sync_only" != true ]]; then
    if command -v hyprctl >/dev/null 2>&1 && pgrep -x hyprpaper >/dev/null 2>&1; then
      hyprctl hyprpaper preload "$wp" >/dev/null 2>&1 || true
      local applied_mon=false
      if command -v jq >/dev/null 2>&1; then
        local mon
        while IFS= read -r mon; do
          if [[ -n "$mon" ]]; then
            hyprctl hyprpaper wallpaper "${mon},${wp}" >/dev/null 2>&1 || true
            applied_mon=true
          fi
        done < <(hyprctl monitors -j 2>/dev/null | jq -r '.[].name // empty' 2>/dev/null || true)
      fi
      if [[ "$applied_mon" == false ]]; then
        hyprctl hyprpaper wallpaper ",$wp" >/dev/null 2>&1 || true
      fi
      hyprctl hyprpaper unload unused >/dev/null 2>&1 || true
    elif command -v swww >/dev/null 2>&1 && pgrep -x swww-daemon >/dev/null 2>&1; then
      swww img "$wp" --transition-type fade --transition-duration 0.4 >/dev/null 2>&1 || true
    fi

    local waypaper_ini="${XDG_CONFIG_HOME:-$HOME/.config}/waypaper/config.ini"
    if [[ -f "$waypaper_ini" ]]; then
      awk -v wp="$wp" '
        /^wallpaper[[:space:]]*=/ { print "wallpaper = " wp; next }
        { print }
      ' "$waypaper_ini" >"${waypaper_ini}.tmp" && mv "${waypaper_ini}.tmp" "$waypaper_ini"
    fi
  fi

  mkdir -p "$WAL_CACHE_DIR"
  if command -v wal >/dev/null 2>&1; then
    wal -i "$wp" -n -q >/dev/null 2>&1 || true
  elif command -v magick >/dev/null 2>&1; then
    extract_colors_magick "$wp"
  fi
}

extract_colors_magick() {
  local wp="$1"
  local -a hexes=()
  local line hex

  while IFS= read -r line; do
    if [[ "$line" =~ (#[0-9a-fA-F]{6}) ]]; then
      hex="${BASH_REMATCH[1],,}"
      hexes+=("$hex")
    fi
  done < <(magick "${wp}[0]" -resize 96x96! -colors 16 -unique-colors txt:- 2>/dev/null || true)

  if ((${#hexes[@]} == 0)); then
    return 0
  fi

  local darkest="${hexes[0]}"
  local lightest="${hexes[0]}"
  local vibrant="${hexes[0]}"
  local muted="${hexes[0]}"
  local min_luma=999999
  local max_luma=-1
  local max_sat=-1
  local best_mid_score=-1

  for hex in "${hexes[@]}"; do
    local h="${hex#\#}"
    local r=$((16#${h:0:2})) g=$((16#${h:2:2})) b=$((16#${h:4:2}))
    local luma=$((299 * r + 587 * g + 114 * b))
    local cmax=$r cmin=$r
    ((g > cmax)) && cmax=$g; ((b > cmax)) && cmax=$b
    ((g < cmin)) && cmin=$g; ((b < cmin)) && cmin=$b
    local sat=$((cmax - cmin))

    if ((luma < min_luma)); then
      min_luma=$luma
      darkest="$hex"
    fi
    if ((luma > max_luma)); then
      max_luma=$luma
      lightest="$hex"
    fi
    if ((sat > max_sat && luma > 45000 && luma < 225000)); then
      max_sat=$sat
      vibrant="$hex"
    fi
    if ((sat > best_mid_score && luma > 25000 && luma < 140000)); then
      best_mid_score=$sat
      muted="$hex"
    fi
  done

  # Ensure readable dark surface & bright primary/on_surface
  local surface
  surface="$(mix_hex "$darkest" "#141218" 35)"
  local on_surface
  on_surface="$(mix_hex "$lightest" "#e6e0e9" 45)"
  local primary="$vibrant"
  if ((max_sat < 25)); then
    primary="#d0bcff"
  fi
  local surface_container
  surface_container="$(mix_hex "$muted" "$surface" 35)"

  cat >"${WAL_JSON}.tmp" <<EOF
{
  "wallpaper": "$wp",
  "colors": {
    "color0": "$surface",
    "color1": "#f2b8b5",
    "color10": "$primary",
    "color13": "$surface_container",
    "color15": "$on_surface"
  }
}
EOF
  mv "${WAL_JSON}.tmp" "$WAL_JSON"
}

sync_wal_css() {
  local surface="#141218"
  local surface_container="#2b2930"
  local primary="#d0bcff"
  local on_surface="#e6e0e9"
  local error="#f2b8b5"

  if [[ -f "$WAL_JSON" ]] && command -v jq >/dev/null 2>&1; then
    local c0 c1 c10 c13 c15
    if read -r c0 c1 c10 c13 c15 < <(
      jq -r '[
        (.colors.color0 // ""),
        (.colors.color1 // ""),
        (.colors.color10 // ""),
        (.colors.color13 // ""),
        (.colors.color15 // "")
      ] | @tsv' "$WAL_JSON" 2>/dev/null
    ); then
      surface="$(valid_hex "$c0" "$surface")"
      error="$(valid_hex "$c1" "$error")"
      primary="$(valid_hex "$c10" "$primary")"
      surface_container="$(valid_hex "$c13" "$surface_container")"
      on_surface="$(valid_hex "$c15" "$on_surface")"
    fi
  fi

  local palette_mode
  palette_mode="$(read_palette_mode)"

  local surface_card surface_low surface_mid surface_high
  local on_primary primary_bright primary_container primary_container_hover on_primary_container
  local secondary secondary_container on_surface_variant selected_bg outline_variant
  local on_error error_container success success_container

  if [[ "$palette_mode" == "adaptive-dark" ]]; then
    surface="#1a1a1a"
    surface_card="#1a1a1a"
    surface_low="#242424"
    surface_mid="#2e2e2e"
    surface_high="#383838"

    if (($(hex_luma "$primary") < 115000)); then
      primary="$(mix_hex "$primary" "#ffffff" 35)"
    fi
    on_primary="$(contrast_on "$primary" "#1a1a1a" "#ffffff")"
    primary_bright="$(mix_hex "$primary" "#ffffff" 28)"
    primary_container="$(mix_hex "$surface_low" "$primary" 26)"
    primary_container_hover="$(mix_hex "$surface_low" "$primary" 36)"
    on_primary_container="$(mix_hex "$primary" "#ffffff" 42)"
    secondary="$(mix_hex "$primary" "#d4d4d4" 35)"
    secondary_container="$(mix_hex "$surface_low" "$secondary" 22)"
    on_surface="#f2f2f2"
    on_surface_variant="#a8a8a8"
    selected_bg="$(mix_hex "$surface_low" "$primary" 20)"
    outline_variant="#404040"
    if (($(hex_luma "$error") < 130000)); then
      error="#f2b8b5"
    fi
    on_error="#1a1a1a"
    error_container="#4a2c2e"
    success="#81c995"
    success_container="#263d2d"
  elif [[ "$palette_mode" == "adaptive-light" ]]; then
    surface="#f5f5f5"
    surface_card="#ffffff"
    surface_low="#efefef"
    surface_mid="#e4e4e4"
    surface_high="#d8d8d8"

    if (($(hex_luma "$primary") > 130000)); then
      primary="$(mix_hex "$primary" "#111111" 38)"
    fi
    on_primary="$(contrast_on "$primary" "#1a1a1a" "#ffffff")"
    primary_bright="$(mix_hex "$primary" "#000000" 16)"
    primary_container="$(mix_hex "#ffffff" "$primary" 18)"
    primary_container_hover="$(mix_hex "#ffffff" "$primary" 26)"
    on_primary_container="$(mix_hex "$primary" "#000000" 45)"
    secondary="$(mix_hex "$primary" "#555555" 35)"
    secondary_container="$(mix_hex "#ffffff" "$secondary" 16)"
    on_surface="#1a1a1a"
    on_surface_variant="#5c5c5c"
    selected_bg="$(mix_hex "$surface_low" "$primary" 16)"
    outline_variant="#d0d0d0"
    error="#b3261e"
    on_error="#ffffff"
    error_container="#f9dedc"
    success="#1e8e3e"
    success_container="#d7f2df"
  else
    surface_card="$(mix_hex "$surface" "#000000" 18)"
    surface_low="$(mix_hex "$surface" "$surface_container" 28)"
    surface_mid="$(mix_hex "$surface" "$surface_container" 52)"
    surface_high="$(mix_hex "$surface" "$surface_container" 76)"
    on_primary="$(contrast_on "$primary" "$surface")"
    primary_bright="$(mix_hex "$primary" "#ffffff" 30)"
    primary_container="$(mix_hex "$surface" "$primary" 24)"
    primary_container_hover="$(mix_hex "$surface" "$primary" 32)"
    on_primary_container="$(mix_hex "$primary" "#ffffff" 35)"
    secondary="$(mix_hex "$primary" "$on_surface" 35)"
    secondary_container="$(mix_hex "$surface" "$secondary" 20)"
    on_surface_variant="$(mix_hex "$on_surface" "$surface" 32)"
    selected_bg="$(mix_hex "$surface_low" "$primary" 18)"
    outline_variant="$(mix_hex "$surface_high" "$on_surface" 16)"
    on_error="$(contrast_on "$error" "$surface")"
    error_container="$(mix_hex "$surface" "$error" 26)"
    success="#a6e3a1"
    success_container="$(mix_hex "$surface" "$success" 22)"
  fi

  mkdir -p "$(dirname "$DEFAULT_THEME_CSS")"
  cat >"${DEFAULT_THEME_CSS}.tmp" <<EOF
/* Common Material 3 palette tokens for themes/default (mode: $palette_mode) */
@define-color m3_surface $surface;
@define-color m3_surface_card $surface_card;
@define-color m3_surface_low $surface_low;
@define-color m3_surface_mid $surface_mid;
@define-color m3_surface_high $surface_high;
@define-color m3_primary $primary;
@define-color m3_primary_bright $primary_bright;
@define-color m3_on_primary $on_primary;
@define-color m3_primary_container $primary_container;
@define-color m3_primary_container_hover $primary_container_hover;
@define-color m3_on_primary_container $on_primary_container;
@define-color m3_secondary $secondary;
@define-color m3_secondary_container $secondary_container;
@define-color m3_on_surface $on_surface;
@define-color m3_on_surface_variant $on_surface_variant;
@define-color m3_selected_bg $selected_bg;
@define-color m3_outline_variant $outline_variant;
@define-color m3_error $error;
@define-color m3_on_error $on_error;
@define-color m3_error_container $error_container;
@define-color m3_success $success;
@define-color m3_success_container $success_container;
EOF
  cp "${DEFAULT_THEME_CSS}.tmp" "${OUT_CSS}.tmp"
  mv "${DEFAULT_THEME_CSS}.tmp" "$DEFAULT_THEME_CSS"
  mv "${OUT_CSS}.tmp" "$OUT_CSS"
}

if [[ "${1:-}" == "--hide-ui" ]]; then
  hide_ui
  if [[ -n "${2:-}" ]]; then
    apply_wallpaper "$2" false
  fi
  sync_wal_css
elif [[ "${1:-}" == "--show-ui" ]]; then
  show_ui
elif [[ "${1:-}" == "--sync-only" ]] && [[ -n "${2:-}" ]]; then
  apply_wallpaper "$2" true
  sync_wal_css
elif (($# >= 1)) && [[ -n "${1:-}" ]]; then
  apply_wallpaper "$1" false
  sync_wal_css
else
  sync_wal_css
fi
