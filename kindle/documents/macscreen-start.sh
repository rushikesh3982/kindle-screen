#!/bin/sh
# Name: Mac Screen - Start
# Author: Claude
PIDFILE=/tmp/macscreen-receiver.pid
if [ -f "$PIDFILE" ] && kill -0 "$(cat "$PIDFILE")" 2>/dev/null; then
  echo "Mac Screen is already running."
  exit 0
fi
if ! ifconfig wlan0 2>/dev/null | grep -q 'inet addr'; then
  echo "Wi-Fi is not connected."
  echo "Connect to Wi-Fi, then tap this again."
  exit 1
fi
start-stop-daemon -S -b -m -p "$PIDFILE" -x /bin/sh -- /mnt/us/macscreen/receiver.sh
echo "Starting Mac Screen..."
