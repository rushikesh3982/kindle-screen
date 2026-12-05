#!/bin/sh
# Name: Mac Screen - Dev Link
# Author: Claude
# Developer tool only. Tapped by mistake, it's harmless and stops by itself within 10 minutes.
PIDFILE=/tmp/macscreen-devlink.pid
DIAG=/mnt/us/macscreen/netcheck.txt
. /mnt/us/macscreen/devlink.conf
MACIP=${MAC%:*}

if [ -f "$PIDFILE" ] && kill -0 "$(cat "$PIDFILE")" 2>/dev/null; then
  echo "Dev link is already running (developer tool)."
else
  start-stop-daemon -S -b -m -p "$PIDFILE" -x /bin/sh -- /mnt/us/macscreen/devlink.sh
  sleep 1
  if [ -f "$PIDFILE" ] && kill -0 "$(cat "$PIDFILE")" 2>/dev/null; then
    echo "Dev link started."
  else
    echo "ERROR: the dev link did not start."
  fi
fi

if curl -s -m 5 -o /dev/null "http://$MAC/"; then
  echo "Connected to the Mac."
  exit 0
fi

# Not reachable: save network details for Claude.
{
  echo "== date"; date
  echo "== wifid cmState"; lipc-get-prop com.lab126.wifid cmState 2>&1
  echo "== wirelessEnable"; lipc-get-prop com.lab126.cmd wirelessEnable 2>&1
  echo "== wlan0"; ifconfig wlan0 2>&1
  echo "== routes"; route -n 2>&1
  echo "== arp"; cat /proc/net/arp 2>&1
  echo "== iptables filter"; iptables -L -n -v 2>&1
  echo "== ping router"; ping -c 2 -W 2 "$(route -n | awk '$1 == "0.0.0.0" { print $2; exit }')" 2>&1
  echo "== ping mac"; ping -c 2 -W 2 "$MACIP" 2>&1
  echo "== curl mac"; curl -v -m 5 -o /dev/null "http://$MAC/" 2>&1
  echo "== processes"; ps | grep -E 'devlink|curl' | grep -v grep
  echo "== devlink.log"; tail -20 /mnt/us/macscreen/devlink.log 2>&1
} > "$DIAG" 2>&1

echo "The Mac's dev server isn't answering."
echo "This is a developer tool: if you tapped it by mistake,"
echo "nothing to do. It stops by itself within 10 minutes."
