#!/bin/sh
# Copies the Kindle side of Kindle Screen onto a jailbroken Kindle plugged into this Mac by USB,
# and writes its two settings files (this Mac's address and the connection tokens).
# The tokens never go into git: they are read from this Mac.
#   Usage: kindle/install.sh            (Kindle mounted at /Volumes/Kindle)
#          KINDLE=/some/dir kindle/install.sh
set -e
cd "$(dirname "$0")"
KINDLE=${KINDLE:-/Volumes/Kindle}
APP_TOKEN="$HOME/Library/Application Support/KindleScreen/token"
DEV_TOKEN=../dev/token

if [ ! -d "$KINDLE/documents" ]; then
  echo "No Kindle found at $KINDLE. Plug it into this Mac by USB and try again."
  exit 1
fi
if [ ! -s "$APP_TOKEN" ]; then
  echo "Open the Kindle Screen app once first: it creates the connection token."
  exit 1
fi
if [ ! -s "$DEV_TOKEN" ]; then
  (umask 077; openssl rand -hex 12 > "$DEV_TOKEN")
fi

# This Mac's address on the network it reaches the internet through. The Kindle only uses it
# as a first guess: it finds the Mac by itself if the address changes.
IF=$(route -n get default 2>/dev/null | awk '/interface:/ { print $2 }')
IP=$(ipconfig getifaddr "${IF:-en0}" 2>/dev/null || true)
if [ -z "$IP" ]; then
  echo "This Mac isn't on a network. Connect it to the same Wi-Fi as the Kindle and try again."
  exit 1
fi

mkdir -p "$KINDLE/macscreen"
cp macscreen/receiver.sh macscreen/devlink.sh "$KINDLE/macscreen/"
cp documents/macscreen-start.sh documents/macscreen-devlink.sh "$KINDLE/documents/"
printf 'MAC=%s:8766\nTOKEN=%s\n' "$IP" "$(cat "$APP_TOKEN")" > "$KINDLE/macscreen/screen.conf"
printf 'MAC=%s:8765\nTOKEN=%s\n' "$IP" "$(cat "$DEV_TOKEN")" > "$KINDLE/macscreen/devlink.conf"
sync
echo "Installed on the Kindle (Mac at $IP)."
echo "Eject the Kindle, unplug it, then tap \"Mac Screen - Start\" in its Library."
