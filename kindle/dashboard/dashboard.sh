#!/bin/sh
# Kindle dashboard: pauses the Kindle's own interface and runs the dashboard program until the
# power button is pressed (or the battery runs low), then gives the Kindle its normal screen back.
# Pauses and restores the interface exactly like Mac Screen's receiver.
DIR=/mnt/us/dashboard
FB=/var/local/kmc/bin/fbink
PIDFILE=/tmp/dashboard.pid
LOG=$DIR/dashboard.log
PAUSE="cvm KPPMainApp JunoStatusBarDriver"

log() { echo "$(date '+%Y-%m-%d %H:%M:%S') sh: $*" >> "$LOG"; }

# While the screen saver is prevented, the power manager ignores the button and announces
# nothing, so read the key itself (16-byte input events; power pressed = type 1, code 116, value 1).
POWER_DEV=/dev/input/$(awk '/^N:/ { n = tolower($0) } /^H:/ && n ~ /onkey|power|pwrkey/ { for (i = 1; i <= NF; i++) if ($i ~ /^event/) { print $i; exit } }' /proc/bus/input/devices)
[ -c "$POWER_DEV" ] || POWER_DEV=/dev/input/event0

wait_power_press() {
    while :; do
        ev=$(dd if="$POWER_DEV" bs=16 count=1 2>/dev/null | hexdump -v -e '16/1 "%02x"')
        case "$ev" in
            *0100740001000000) return 0 ;;
            "") sleep 1 ;;
        esac
    done
}

finish() {
    [ -n "$PROG" ] && kill "$PROG" 2>/dev/null
    [ -n "$WATCHER" ] && { pkill -P "$WATCHER" 2>/dev/null; kill "$WATCHER" 2>/dev/null; }
    pkill -f "dd if=$POWER_DEV" 2>/dev/null
    killall -CONT $PAUSE 2>/dev/null
    lipc-set-prop com.lab126.pillow disableEnablePillow enable 2>/dev/null
    lipc-set-prop com.lab126.powerd preventScreenSaver 0
    # The dashboard may have turned the front light fully off: put back the Kindle's level.
    [ -n "$LIGHT" ] && [ -n "$LIGHT_WAS" ] && echo "$LIGHT_WAS" > "$LIGHT/brightness"
    $FB -q -c -f
    lipc-set-prop com.lab126.appmgrd start app://com.lab126.booklet.home 2>/dev/null
    rm -f "$PIDFILE"
    log "stopped ($1)"
    exit 0
}
trap 'finish signal' TERM INT HUP

echo $$ > "$PIDFILE"
# Remember the front light's level; finish puts it back (the Kindle doesn't by itself).
LIGHT=$(ls -d /sys/class/backlight/* 2>/dev/null | head -n 1)
[ -n "$LIGHT" ] && LIGHT_WAS=$(cat "$LIGHT/brightness" 2>/dev/null)
log "start (front light level ${LIGHT_WAS:-unknown})"
lipc-set-prop com.lab126.powerd preventScreenSaver 1
( wait_power_press; rm -f "$PIDFILE" ) &
WATCHER=$!
sleep 1                         # let the Library finish reacting to the tap
lipc-set-prop com.lab126.pillow disableEnablePillow disable 2>/dev/null
killall -STOP $PAUSE 2>/dev/null

cd "$DIR"
./dashboard run -conf dashboard.conf &
PROG=$!

while [ -f "$PIDFILE" ] && kill -0 "$PROG" 2>/dev/null; do
    sleep 1
done
if [ -f "$PIDFILE" ]; then
    wait "$PROG"
    code=$?
    PROG=
    case $code in
        3) finish "battery low" ;;
        2) finish "settings or fonts could not be read: see dashboard.log" ;;
        *) finish "program ended ($code)" ;;
    esac
fi
finish "power button"
