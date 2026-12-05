#!/bin/sh
# Mac Screen receiver: asks the Mac for screen updates and draws them with FBInk.
# Ends (and gives the Kindle its normal screen back) when:
#   - the Mac says so ("Return Kindle to Normal" / app quit),
#   - the Mac can't be found for about two minutes,
#   - the power button is pressed,
#   - its pid file is removed (e.g. from the dev link).
DIR=/mnt/us/macscreen
CONF=$DIR/screen.conf
. "$CONF"                       # MAC=ip:port (last known)  TOKEN=...
PORT=${MAC##*:}
FB=/var/local/kmc/bin/fbink
LOG=$DIR/receiver.log
PIDFILE=/tmp/macscreen-receiver.pid
TMP=/tmp/macscreen
# Kindle UI processes that would otherwise draw over the Mac's picture.
PAUSE="cvm KPPMainApp JunoStatusBarDriver"

mkdir -p "$TMP"
log() { echo "$(date '+%Y-%m-%d %H:%M:%S') $*" >> "$LOG"; }

pause_ui() {
    # Wi-Fi power saving delays replies from the Mac by up to ~0.5 s; off while we're a screen.
    iw dev wlan0 set power_save off 2>/dev/null
    lipc-set-prop com.lab126.powerd preventScreenSaver 1
    lipc-set-prop com.lab126.pillow disableEnablePillow disable 2>/dev/null
    killall -STOP $PAUSE 2>/dev/null
}

resume_ui() {
    iw dev wlan0 set power_save on 2>/dev/null
    killall -CONT $PAUSE 2>/dev/null
    lipc-set-prop com.lab126.pillow disableEnablePillow enable 2>/dev/null
    lipc-set-prop com.lab126.powerd preventScreenSaver 0
    $FB -q -c -f
    lipc-set-prop com.lab126.appmgrd start app://com.lab126.booklet.home 2>/dev/null
}

# --- Wi-Fi ----------------------------------------------------------------
wifi_up() { [ "$(lipc-get-prop com.lab126.wifid cmState 2>/dev/null)" = "CONNECTED" ]; }

# After the Kindle wakes up, its Wi-Fi only reconnects once something asks for it
# (normally the Kindle's own interface, which we pause). Ask, then wait up to $1 seconds.
ensure_wifi() {
    wifi_up && return 0
    lipc-set-prop com.lab126.cmd ensureConnection wifi 2>/dev/null
    n=0
    while [ "$n" -lt "$1" ]; do
        sleep 1
        wifi_up && return 0
        n=$((n + 1))
    done
    return 1
}

# --- Power button -----------------------------------------------------------
# While screen mode keeps the Kindle awake, its power manager ignores the button and
# announces nothing, so read the key itself. Each input event is 16 bytes: time (8),
# type (2), code (2), value (4); power pressed = type 1 (key), code 116, value 1.
POWER_DEV=/dev/input/$(awk '/^N:/ { n = tolower($0) } /^H:/ && n ~ /onkey|power|pwrkey/ { for (i = 1; i <= NF; i++) if ($i ~ /^event/) { print $i; exit } }' /proc/bus/input/devices)
[ -c "$POWER_DEV" ] || POWER_DEV=/dev/input/event0

wait_power_press() {
    while :; do
        ev=$(dd if="$POWER_DEV" bs=16 count=1 2>/dev/null | hexdump -v -e '16/1 "%02x"')
        case "$ev" in
            *0100740001000000) return 0 ;;
            "") sleep 1 ;;  # can't read the device: don't spin
        esac
    done
}

# --- Finding the Mac -------------------------------------------------------
# The Mac app answers "ok" on /ping only when given our token, so nothing else on
# the network can be mistaken for it.
is_mac() {
    [ "$(curl -s --connect-timeout 1 -m 2 "http://$1:$PORT/ping?t=$TOKEN" 2>/dev/null)" = "ok" ]
}

save_mac() {
    MAC="$1:$PORT"
    printf 'MAC=%s\nTOKEN=%s\n' "$MAC" "$TOKEN" > "$CONF.new" && mv "$CONF.new" "$CONF"
    log "found the Mac at $MAC"
}

# Last known address, then devices the Kindle has talked to recently, then the whole local network.
discover() {
    is_mac "${MAC%:*}" && return 0
    for ip in $(awk 'NR > 1 && $3 == "0x2" { print $1 }' /proc/net/arp); do
        is_mac "$ip" && { save_mac "$ip"; return 0; }
    done
    base=$(ifconfig wlan0 2>/dev/null | sed -n 's/.*inet addr:\([0-9]*\.[0-9]*\.[0-9]*\)\.[0-9]*.*/\1/p')
    [ -n "$base" ] || return 1
    rm -f "$TMP/found"
    i=1
    pids=""
    while [ "$i" -le 254 ]; do
        ( is_mac "$base.$i" && echo "$base.$i" > "$TMP/found" ) &
        pids="$pids $!"
        if [ $((i % 32)) -eq 0 ] || [ "$i" -eq 254 ]; then
            wait $pids
            pids=""
            [ -s "$TMP/found" ] && break
        fi
        i=$((i + 1))
    done
    [ -s "$TMP/found" ] || return 1
    save_mac "$(head -1 "$TMP/found")"
}

finish() {
    for w in $POWER_WATCHER $SLEEP_WATCHER; do
        pkill -P "$w" 2>/dev/null
        kill "$w" 2>/dev/null
    done
    pkill -f "dd if=$POWER_DEV" 2>/dev/null
    # Tell the Mac we're gone, so it removes the Kindle display now instead of in 25 s.
    case "$1" in
        "Mac asked"|"Mac not found"|"no Wi-Fi") ;;
        *) curl -s -m 2 -o /dev/null "http://$MAC/bye?t=$TOKEN&s=$SID" 2>/dev/null ;;
    esac
    resume_ui
    rm -f "$PIDFILE" "$TMP"/f.png
    log "stopped ($1)"
    exit 0
}
trap 'finish signal' TERM INT HUP

echo $$ > "$PIDFILE"
SID="$$-$(cut -d. -f1 /proc/uptime)"   # lets the Mac tell this run apart from earlier ones
log "start, Mac at $MAC"

# Wi-Fi first, while the Kindle's own interface still runs (just woken up, it may be off).
if ! wifi_up; then
    $FB -q -m -M -S 3 "Connecting to Wi-Fi..."
    if ! ensure_wifi 60; then
        $FB -q -c
        $FB -q -m -M -S 3 "No Wi-Fi. Check Airplane Mode, then try again."
        sleep 4
        finish "no Wi-Fi"
    fi
    log "Wi-Fi connected"
fi

pause_ui
# Power button -> give the Kindle back. (goingToScreenSaver as well, in case the Kindle
# does go to sleep some other way.)
( wait_power_press; log "power button"; rm -f "$PIDFILE"; pkill -P $$ curl ) &
POWER_WATCHER=$!
( lipc-wait-event com.lab126.powerd goingToScreenSaver >/dev/null 2>&1 && rm -f "$PIDFILE" && pkill -P $$ curl ) &
SLEEP_WATCHER=$!

$FB -q -c -f
$FB -q -m -M -S 3 "Looking for your Mac..."
discover || log "Mac not found yet"
$FB -q -c
$FB -q -m -M -S 3 "Waiting for your Mac..."

have=-1
fails=0
while [ -f "$PIDFILE" ]; do
    out=$(curl -s -m 30 -o "$TMP/f.png" \
        -w '%{http_code}|%header{x-seq}|%header{x-x}|%header{x-y}|%header{x-flash}|%header{x-cmd}|%header{x-wave}' \
        "http://$MAC/frame?t=$TOKEN&s=$SID&have=$have")
    rc=$?
    [ -f "$PIDFILE" ] || break
    old_ifs=$IFS; IFS='|'; set -- $out; IFS=$old_ifs
    code=$1
    if [ "$rc" -ne 0 ] || { [ "$code" != "200" ] && [ "$code" != "204" ]; }; then
        fails=$((fails + 1))
        [ "$fails" -eq 1 ] && log "can't reach Mac (curl $rc, http $code)"
        [ "$fails" -eq 4 ] && $FB -q -y -2 -m "Can't reach the Mac - looking for it..."
        [ "$fails" -ge 40 ] && finish "Mac not found"
        # Every ~30 s of failures, check Wi-Fi and look for the Mac again (its address may have changed).
        if [ $((fails % 10)) -eq 2 ]; then
            ensure_wifi 15
            discover && continue
        fi
        sleep 3
        continue
    fi
    [ "$fails" -gt 0 ] && log "reconnected"
    fails=0
    if [ "$code" = "200" ]; then
        if [ "$5" = "1" ]; then
            $FB -q -f -g file="$TMP/f.png",x="$3",y="$4" -W GC16
        else
            $FB -q -g file="$TMP/f.png",x="$3",y="$4" -W "${7:-GL16}"
        fi
        have=$2
    elif [ "$6" = "quit" ]; then
        finish "Mac asked"
    fi
done
finish "stop requested"
