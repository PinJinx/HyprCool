#!/usr/bin/env bash
set -u

RUNTIME_DIR="${XDG_RUNTIME_DIR:-/tmp}"
PID_FILE="$RUNTIME_DIR/hyprcool-notif-listener.pid"
OUT_FILE="$RUNTIME_DIR/hyprcool-notifications.json"

cleanup() {
  rm -f "$PID_FILE"
}

trap cleanup EXIT INT TERM
echo "$$" >"$PID_FILE"

if ! command -v dbus-monitor >/dev/null 2>&1 || ! command -v python3 >/dev/null 2>&1; then
  exit 1
fi

exec python3 -u - "$OUT_FILE" <<'PY'
import json
import os
import re
import subprocess
import sys
import time

out_path = sys.argv[1]
max_items = 50


def load_items():
    if not os.path.isfile(out_path):
        return []
    try:
        with open(out_path, "r", encoding="utf-8") as f:
            data = json.load(f)
            return data if isinstance(data, list) else []
    except Exception:
        return []


def save_items(items):
    tmp = out_path + ".tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(items[:max_items], f, ensure_ascii=False)
    os.replace(tmp, out_path)


items = load_items()
if not os.path.isfile(out_path):
    save_items(items)

import shutil
dbus_cmd = ["stdbuf", "-oL"] if shutil.which("stdbuf") else []
proc = subprocess.Popen(
    dbus_cmd + [
        "dbus-monitor",
        "--session",
        "interface='org.freedesktop.Notifications',member='Notify'",
        "interface='org.freedesktop.Notifications',member='NotificationClosed'",
        "interface='org.erikreider.swaync.cc',member='CloseAllNotifications'",
    ],
    stdout=subprocess.PIPE,
    stderr=subprocess.DEVNULL,
    text=True,
    bufsize=1,
)

state = None
top_strings = []
uints = []
in_multiline = False
multiline_buf = []
container_depth = 0


def unescape_dbus_str(s):
    return s.replace('\\"', '"').replace("\\n", " ").replace("\\r", "").replace("\\t", " ").strip()


def flush_event():
    global state, top_strings, uints, items, in_multiline, multiline_buf, container_depth
    if in_multiline:
        top_strings.append(unescape_dbus_str(" ".join(multiline_buf)))
        in_multiline = False
        multiline_buf = []

    if state == "Notify" and len(top_strings) >= 4:
        app_name = top_strings[0] or "System"
        summary = top_strings[2] or ""
        body = top_strings[3] or ""
        replaces_id = uints[0] if uints else 0
        if summary or body:
            nid = replaces_id if replaces_id > 0 else int(time.time() * 1000)
            if replaces_id > 0:
                items = [it for it in items if it.get("id") != replaces_id]
            items.insert(
                0,
                {
                    "id": nid,
                    "app": app_name,
                    "summary": summary,
                    "body": body,
                    "time": time.strftime("%H:%M"),
                },
            )
            save_items(items)
    elif state == "NotificationClosed" and uints:
        closed_id = uints[0]
        new_items = [it for it in items if it.get("id") != closed_id]
        if len(new_items) != len(items):
            items = new_items
            save_items(items)
    elif state == "CloseAll":
        items = []
        save_items(items)

    state = None
    top_strings = []
    uints = []
    container_depth = 0


str_full_re = re.compile(r'^\s+string "(.*)"\s*$')
str_start_re = re.compile(r'^\s+string "(.*)$')
uint_re = re.compile(r'^\s+uint32 (\d+)\s*$')

for raw_line in proc.stdout:
    line = raw_line.rstrip("\r\n")

    if not in_multiline and (line.startswith("method call") or line.startswith("signal")):
        flush_event()
        if "member=Notify" in line:
            state = "Notify"
        elif "member=NotificationClosed" in line:
            state = "NotificationClosed"
        elif "member=CloseAllNotifications" in line:
            state = "CloseAll"
            flush_event()
        continue

    if state not in ("Notify", "NotificationClosed"):
        continue

    if in_multiline:
        if line.endswith('"') and not line.endswith('\\"'):
            multiline_buf.append(line[:-1])
            top_strings.append(unescape_dbus_str(" ".join(multiline_buf)))
            in_multiline = False
            multiline_buf = []
        else:
            multiline_buf.append(line)
        continue

    stripped = line.lstrip()
    if stripped.startswith("array [") or stripped.startswith("dict entry("):
        if not stripped.endswith("]") and not stripped.endswith(")"):
            container_depth += 1
        continue
    if stripped in ("]", ")"):
        if container_depth > 0:
            container_depth -= 1
        continue

    if container_depth == 0:
        m_full = str_full_re.match(line)
        if m_full:
            top_strings.append(unescape_dbus_str(m_full.group(1)))
            continue
        m_start = str_start_re.match(line)
        if m_start:
            in_multiline = True
            multiline_buf = [m_start.group(1)]
            continue
        m_u = uint_re.match(line)
        if m_u:
            uints.append(int(m_u.group(1)))
PY
