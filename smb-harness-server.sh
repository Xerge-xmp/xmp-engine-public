#!/bin/bash
# SMB acceptance-harness server: a ROOTLESS smbd serving one share with a test media file, on a
# high port (no sudo). Pairs with MpvTestActivity (--es url smb://HOST:PORT/testshare/<file>) to
# prove the fork mpv's libsmb2-backed smb:// handler opens + demuxes a real SMB2/3 stream.
#
# Usage:  bash smb-harness-server.sh            # sets up + runs smbd in foreground (Ctrl-C stops)
#         bash smb-harness-server.sh --stop      # stop a running harness smbd
set -e
ROOT="$HOME/smb-harness"
SHARE="$ROOT/share"
CONF="$ROOT/smb.conf"
PORT=4455
USER_NAME="${XMP_SMB_USER:-xmptest}"
PASS="${XMP_SMB_PASS:?set XMP_SMB_PASS (the test share password)}"

if [ "${1:-}" = "--stop" ]; then
    pkill -f "smbd.*$CONF" 2>/dev/null && echo "harness smbd stopped" || echo "no harness smbd running"
    exit 0
fi

mkdir -p "$SHARE" "$ROOT/lock" "$ROOT/state" "$ROOT/cache" "$ROOT/run" "$ROOT/private" "$ROOT/ncalrpc"

# A tiny real media file to open. Prefer an existing sample; else generate a 3s test clip with ffmpeg.
if [ ! -f "$SHARE/test.mkv" ]; then
    if command -v ffmpeg >/dev/null 2>&1; then
        ffmpeg -y -f lavfi -i testsrc=duration=3:size=320x240:rate=15 \
               -f lavfi -i sine=frequency=440:duration=3 \
               -c:v libx264 -preset ultrafast -c:a aac -shortest "$SHARE/test.mkv" >/dev/null 2>&1 \
            && echo "generated test.mkv" || echo "WARN: could not generate test.mkv"
    else
        echo "WARN: no ffmpeg and no test.mkv — put a media file at $SHARE/test.mkv"
    fi
fi

# Rootless smbd: user-owned dirs, high port, guest OK + a real user for the auth path.
cat > "$CONF" <<EOF
[global]
   workgroup = WORKGROUP
   server min protocol = SMB2
   smb ports = $PORT
   private dir = $ROOT/private
   lock directory = $ROOT/lock
   state directory = $ROOT/state
   cache directory = $ROOT/cache
   pid directory = $ROOT/run
   logging = file
   log file = $ROOT/smbd.log
   max log size = 1000
   ncalrpc dir = $ROOT/ncalrpc
   rpc server port = 0
   include system krb5 conf = no
   passdb backend = tdbsam:$ROOT/private/passdb.tdb
   security = user
   map to guest = Bad User
   guest account = $(whoami)

[testshare]
   path = $SHARE
   read only = yes
   guest ok = yes
   browseable = yes
EOF

# Create the SMB user (idempotent) via rootless pdbedit against our own passdb — smbpasswd has no
# -c/config option in this build, but pdbedit takes -s. Guest access works regardless, so a failure
# here is non-fatal (the guest URL still proves the smb:// path).
if ! pdbedit -L -s "$CONF" 2>/dev/null | grep -q "^$USER_NAME:"; then
    printf '%s\n%s\n' "$PASS" "$PASS" | pdbedit -s "$CONF" -a -u "$USER_NAME" -t 2>/dev/null \
        && echo "created SMB user $USER_NAME" || echo "WARN: user add failed (guest still works)"
fi

echo "=== SMB harness ready ==="
echo "  share : //<host>:$PORT/testshare  (file: test.mkv)"
echo "  guest : smb://<host>:$PORT/testshare/test.mkv"
echo "  auth  : smb://$USER_NAME:$PASS@<host>:$PORT/testshare/test.mkv"
echo "  from emulator, <host> = 10.0.2.2"
echo "  serving (Ctrl-C to stop)..."
exec smbd -F -s "$CONF" -l "$ROOT" --debug-stdout --no-process-group
