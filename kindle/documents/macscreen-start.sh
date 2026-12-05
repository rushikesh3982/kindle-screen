#!/bin/sh
# Name: Mac Screen - Start
# Author: Claude
PIDFILE=/tmp/macscreen-receiver.pid
if [ -f "$PIDFILE" ] && kill -0 "$(cat "$PIDFILE")" 2>/dev/null; then
  echo "Mac Screen is already running."
  exit 0
fi
# (Just after waking up, Wi-Fi may still be off: the receiver reconnects it.)
if [ "$(lipc-get-prop com.lab126.cmd wirelessEnable 2>/dev/null)" = "0" ]; then
  echo "Wi-Fi is off (Airplane Mode)."
  echo "Turn Airplane Mode off, then tap this again."
  exit 1
fi
start-stop-daemon -S -b -m -p "$PIDFILE" -x /bin/sh -- /mnt/us/macscreen/receiver.sh
echo "Starting Mac Screen..."
