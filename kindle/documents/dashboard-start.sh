#!/bin/sh
# Name: Dashboard
# Author: Claude
PIDFILE=/tmp/dashboard.pid
if [ -f /tmp/macscreen-receiver.pid ] && kill -0 "$(cat /tmp/macscreen-receiver.pid)" 2>/dev/null; then
  echo "Mac Screen is running. Press the power button to end it first."
  exit 1
fi
if [ -f "$PIDFILE" ] && kill -0 "$(cat "$PIDFILE")" 2>/dev/null; then
  echo "The dashboard is already showing."
  exit 0
fi
if [ ! -x /mnt/us/dashboard/dashboard ] || [ ! -f /mnt/us/dashboard/dashboard.conf ]; then
  echo "The dashboard isn't installed. Run dashboard/install.sh on the Mac with the Kindle plugged in."
  exit 1
fi
start-stop-daemon -S -b -m -p "$PIDFILE" -x /bin/sh -- /mnt/us/dashboard/dashboard.sh
echo "Starting the dashboard. Stand the Kindle on its side; press the power button to go back."
