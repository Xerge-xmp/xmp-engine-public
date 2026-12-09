#!/bin/bash
# Launch the harness smbd DETACHED (survives the launching wsl.exe session) and report the port.
ROOT="$HOME/smb-harness"
CONF="$ROOT/smb.conf"
pkill -u "$(whoami)" -f "smbd.*smb-harness" 2>/dev/null || true
sleep 1
setsid smbd -F -s "$CONF" -l "$ROOT" --debug-stdout --no-process-group \
    > "$ROOT/detached.log" 2>&1 < /dev/null &
disown
sleep 5
if ss -ltn | grep -q 4455; then
    echo "HARNESS-4455-UP"
    ss -ltn | grep 4455
else
    echo "HARNESS-DOWN — log tail:"
    tail -12 "$ROOT/detached.log" 2>/dev/null
fi
