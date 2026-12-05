#!/bin/sh
# Dev link: polls the Mac for commands, runs them, posts output back.
# Outgoing connections only. Stops after 2 hours, after 10 minutes without reaching the Mac's
# dev server (e.g. tapped by mistake), or when the pid file is removed.
. /mnt/us/macscreen/devlink.conf   # MAC=ip:8765  TOKEN=...  (written by kindle/install.sh)
LOG=/mnt/us/macscreen/devlink.log
PIDFILE=/tmp/macscreen-devlink.pid
END=$(( $(date +%s) + 7200 ))
last_ok=$(date +%s)
echo "$(date) devlink start (pid $$)" >> "$LOG"
lipc-set-prop com.lab126.powerd preventScreenSaver 1
while [ "$(date +%s)" -lt "$END" ] && [ -f "$PIDFILE" ]; do
  rm -f /tmp/devcmd.sh /tmp/devhdr
  code=$(curl -s -m 35 -o /tmp/devcmd.sh -D /tmp/devhdr -w '%{http_code}' "http://$MAC/cmd?t=$TOKEN")
  rc=$?
  if [ "$rc" -ne 0 ] || { [ "$code" != "200" ] && [ "$code" != "204" ]; }; then
    fails=$(( ${fails:-0} + 1 ))
    # log the 1st failure and then every ~60s
    if [ "$fails" -eq 1 ] || [ $(( fails % 20 )) -eq 0 ]; then
      echo "$(date) poll failed: curl exit $rc, http $code (failure #$fails)" >> "$LOG"
    fi
    if [ $(( $(date +%s) - last_ok )) -ge 600 ]; then
      echo "$(date) no dev server for 10 minutes, stopping" >> "$LOG"
      break
    fi
    sleep 3
    continue
  fi
  last_ok=$(date +%s)
  if [ "${fails:-0}" -gt 0 ]; then
    echo "$(date) connected after $fails failures" >> "$LOG"
    fails=0
  fi
  id=$(grep -i '^x-id:' /tmp/devhdr | cut -d' ' -f2 | tr -d '\r\n')
  [ -n "$id" ] || continue
  sh /tmp/devcmd.sh > /tmp/devout 2>&1
  echo "[exit $?]" >> /tmp/devout
  curl -s -m 30 -H 'Expect:' --data-binary @/tmp/devout "http://$MAC/result?t=$TOKEN&id=$id" > /dev/null
done
# Let the Kindle sleep again, unless Mac Screen is running (it needs the Kindle awake).
[ -f /tmp/macscreen-receiver.pid ] || lipc-set-prop com.lab126.powerd preventScreenSaver 0
echo "$(date) devlink stop" >> "$LOG"
rm -f "$PIDFILE"
