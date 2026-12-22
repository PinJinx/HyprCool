#!/usr/bin/env bash

# ==========================================
# HYPRCOOL - SINGLE RING-BUFFER LOGGER
# Writes to <root>/hyprcool.log and rolls back to top at MAX_LINES.
# ==========================================

_HYPCOOL_LOG_SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
_HYPCOOL_LOG_ROOT="$(cd -- "$_HYPCOOL_LOG_SCRIPT_DIR/.." && pwd)"
HYPCOOL_LOG_FILE="${HYPCOOL_LOG_FILE:-$_HYPCOOL_LOG_ROOT/hyprcool.log}"
HYPCOOL_LOG_MAX="${HYPCOOL_LOG_MAX:-200}"
_HYPCOOL_LOG_LOCK="${XDG_RUNTIME_DIR:-/tmp}/hyprcool-log.lock"
_HYPCOOL_PTR_MARKER=">>> ==================== [CURRENT LOG POINTER] ==================== <<<"

hyprcool_log() {
  local source="${1:-hyprcool}"
  shift || true
  local msg="$*"
  if [[ -z "$msg" ]]; then
    return 0
  fi

  local ts
  ts="$(date '+%Y-%m-%d %H:%M:%S')"
  local entry="[${ts}] [${source}] ${msg}"

  (
    flock -w 2 9 || exit 0
    local max="$HYPCOOL_LOG_MAX"
    local next_idx=1
    local -a body=()

    if [[ -f "$HYPCOOL_LOG_FILE" ]]; then
      local header=""
      IFS= read -r header <"$HYPCOOL_LOG_FILE" || true
      if [[ "$header" =~ NEXT=([0-9]+) ]]; then
        next_idx="${BASH_REMATCH[1]}"
      fi
      local i=0 line
      while IFS= read -r line; do
        body+=("$line")
        i=$((i + 1))
        if ((i >= max)); then
          break
        fi
      done < <(tail -n +2 "$HYPCOOL_LOG_FILE" 2>/dev/null || true)
    fi

    if ((next_idx < 1 || next_idx > max)); then
      next_idx=1
    fi

    # 0-based index in body[]
    local idx0=$((next_idx - 1))
    body[$idx0]="$entry"

    local ptr_idx=$(( (next_idx % max) + 1 ))
    local ptr_idx0=$((ptr_idx - 1))
    body[$ptr_idx0]="$_HYPCOOL_PTR_MARKER"

    local tmp="${HYPCOOL_LOG_FILE}.tmp.$$"
    {
      printf '# HYPRCOOL RING LOG | MAX=%d | NEXT=%d\n' "$max" "$ptr_idx"
      local count=${#body[@]}
      local k
      for ((k = 0; k < count; k++)); do
        printf '%s\n' "${body[$k]:-}"
      done
    } >"$tmp" && mv "$tmp" "$HYPCOOL_LOG_FILE"
  ) 9>"$_HYPCOOL_LOG_LOCK"
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  if (($# >= 2)); then
    src="$1"
    shift
    hyprcool_log "$src" "$*"
  elif (($# == 1)); then
    hyprcool_log "hyprcool" "$1"
  fi
fi
