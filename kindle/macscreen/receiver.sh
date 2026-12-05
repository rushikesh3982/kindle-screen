#!/bin/sh
# Mac Screen receiver: asks the Mac for screen updates and draws them with FBInk.
# Ends (and gives the Kindle its normal screen back) when:
#   - the Mac says so ("Disconnect Kindle" / app quit),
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
    lipc-set-prop com.lab126.powerd preventScreenSaver 1
    lipc-set-prop com.lab126.pillow disableEnablePillow disable 2>/dev/null
    killall -STOP $PAUSE 2>/dev/null
}

resume_ui() {
    killall -CONT $PAUSE 2>/dev/null
    lipc-set-prop com.lab126.pillow disableEnablePillow enable 2>/dev/null
    lipc-set-prop com.lab126.powerd preventScreenSaver 0
    $FB -q -c -f
    lipc-set-prop com.lab126.appmgrd start app://com.lab126.booklet.home 2>/dev/null
}

# --- Wi-Fi ----------------------------------------------------------------
# Up to three short lines (about 40 characters each) in a white band across the middle of the
# screen. Always all five rows, so a shorter message fully replaces a longer one.
show_msg() {
    $FB -q -pmM -S 3 -y -2 " "
    $FB -q -pmM -S 3 -y -1 "${1:- }"
    $FB -q -pmM -S 3 -y 0 "${2:- }"
    $FB -q -pmM -S 3 -y 1 "${3:- }"
    $FB -q -pmM -S 3 -y 2 " "
}

wifi_up() { [ "$(lipc-get-prop com.lab126.wifid cmState 2>/dev/null)" = "CONNECTED" ]; }

# After the Kindle wakes up, its Wi-Fi only reconnects once something asks for it
# (normally the Kindle's own interface, which we pause). Ask, then wait up to $1 seconds.
ensure_wifi() {
    wifi_up && return 0
    lipc-set-prop com.lab126.cmd ensureConnection wifi 2>/dev/null
    n=0
    while [ "$n" -lt "$1" ]; do
        sleep 1
        cancelled
        wifi_up && return 0
        n=$((n + 1))
    done
    return 1
}

# One line about the network, for the log when the Mac can't be reached (no token in it).
net_state() {
    echo "wifi=$(lipc-get-prop com.lab126.wifid cmState 2>/dev/null)" \
         "ip=$(ifconfig wlan0 2>/dev/null | sed -n 's/.*inet addr:\([0-9.]*\).*/\1/p')" \
         "router=$(route -n 2>/dev/null | awk '$1 == "0.0.0.0" { print $2; exit }')" \
         "mac-arp=$(awk -v ip="${MAC%:*}" '$1 == ip { print $3 "/" $4 }' /proc/net/arp)" \
         "curl: $(curl -sS --connect-timeout 2 -m 3 -o /dev/null "http://$MAC/ping" 2>&1 | head -c 100)"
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

# Last known address, then devices the Kindle has talked to recently. Gentle on purpose: an
# earlier version also fired connections at the whole network at once whenever the Mac didn't
# answer straight away (as happens just after waking), and after that the Kindle couldn't reach
# the Mac for minutes.
discover() {
    is_mac "${MAC%:*}" && return 0
    for ip in $(awk 'NR > 1 && $3 == "0x2" { print $1 }' /proc/net/arp); do
        [ "$ip" = "${MAC%:*}" ] && continue
        is_mac "$ip" && { save_mac "$ip"; return 0; }
    done
    return 1
}

# Only for when the Mac's address has changed: try every address on the network, slowly,
# a few at a time (about a minute or two).
sweep() {
    base=$(ifconfig wlan0 2>/dev/null | sed -n 's/.*inet addr:\([0-9]*\.[0-9]*\.[0-9]*\)\.[0-9]*.*/\1/p')
    [ -n "$base" ] || return 1
    log "looking for the Mac on the whole network"
    rm -f "$TMP/found"
    i=1
    while [ "$i" -le 254 ]; do
        pids=""
        for j in 1 2 3 4; do
            [ "$i" -le 254 ] || break
            ( is_mac "$base.$i" && echo "$base.$i" > "$TMP/found" ) &
            pids="$pids $!"
            i=$((i + 1))
        done
        wait $pids
        [ -s "$TMP/found" ] && break
        [ -f "$PIDFILE" ] || return 1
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

# From now on the power button ends Mac Screen (instead of putting the Kindle to sleep).
# goingToScreenSaver as well, in case the Kindle does go to sleep some other way.
lipc-set-prop com.lab126.powerd preventScreenSaver 1
( wait_power_press; log "power button"; rm -f "$PIDFILE"; pkill -P $$ curl ) &
POWER_WATCHER=$!
( lipc-wait-event com.lab126.powerd goingToScreenSaver >/dev/null 2>&1 && rm -f "$PIDFILE" && pkill -P $$ curl ) &
SLEEP_WATCHER=$!
cancelled() { [ -f "$PIDFILE" ] || finish "stop requested"; }

# Wi-Fi first, while the Kindle's own interface still runs (just woken up, it may be off).
if ! wifi_up; then
    show_msg "Connecting to Wi-Fi..."
    if ! ensure_wifi 60; then
        show_msg "No Wi-Fi." "Check Airplane Mode, then try again."
        sleep 4
        finish "no Wi-Fi"
    fi
    log "Wi-Fi connected"
fi

# Reach the Mac before taking over the screen. Just after waking up, the Kindle can say Wi-Fi
# is connected while nothing gets through for minutes; its own interface (paused in screen
# mode) is what normally gets Wi-Fi going again, so keep it running until the Mac answers.
show_msg "Looking for your Mac..."
since=$(date +%s)
next_log=0
swept=0
shown=""
until discover; do
    cancelled
    waited=$(( $(date +%s) - since ))
    if [ "$waited" -ge "$next_log" ]; then
        log "Mac not reachable yet (${waited}s): $(net_state)"
        next_log=$((next_log + 60))
        lipc-set-prop com.lab126.cmd ensureConnection wifi 2>/dev/null
    fi
    # If the Mac answers a ping, it's on the network and it's the app that isn't running
    # (quit from its menu): say so, and keep waiting so that opening it is enough.
    # (The Kindle's curl doesn't say why it couldn't connect, hence the ping.)
    present=0
    ping -c 1 -W 1 "${MAC%:*}" >/dev/null 2>&1 && present=1
    if [ "$present" = 1 ]; then
        set -- "Kindle Screen isn't running on your Mac." "Open it there, and this Kindle" "connects by itself."
    elif [ "$waited" -ge 10 ]; then
        set -- "Still looking for your Mac..." "Is it awake? Touch its keyboard" "or trackpad to wake it."
    else
        set -- "Looking for your Mac..."
    fi
    if [ "$*" != "$shown" ]; then
        shown=$*
        log "showing: $*"
    fi
    # Drawn again every round: the Kindle's own screen is still running at this point and
    # draws over it. (No full clear: that blanks the Library until the Kindle redraws it.)
    show_msg "$@"
    # Only search the whole network if the Mac isn't at its usual address.
    if [ "$waited" -ge 90 ] && [ "$swept" = 0 ] && [ "$present" = 0 ]; then
        swept=1
        sweep && break
    fi
    if [ "$waited" -ge 300 ]; then
        if [ "$present" = 1 ]; then
            show_msg "Kindle Screen isn't running on your Mac." "Open it, then tap Start again."
        else
            show_msg "Can't reach your Mac." "Is it awake and on the same Wi-Fi?"
        fi
        sleep 5
        finish "Mac not found"
    fi
    sleep 2
done
[ "$next_log" -gt 0 ] && log "Mac reachable after $(( $(date +%s) - since ))s"
cancelled

pause_ui

$FB -q -c -f
# The Mac adds its Kindle display only while its own screen is on and unlocked.
show_msg "Waiting for your Mac..." "If it's locked, unlock it."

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
        [ "$fails" -eq 1 ] && log "can't reach Mac (curl $rc, http $code): $(net_state)"
        [ "$fails" -eq 4 ] && $FB -q -y -2 -pm "Can't reach your Mac. Is it awake?"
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
