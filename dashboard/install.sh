#!/bin/sh
# Copies the dashboard onto a jailbroken Kindle plugged into this Mac by USB.
#   Usage: dashboard/install.sh            (Kindle mounted at /Volumes/Kindle)
set -e
cd "$(dirname "$0")"
KINDLE=${KINDLE:-/Volumes/Kindle}
if [ ! -d "$KINDLE/documents" ]; then
  echo "No Kindle found at $KINDLE. Plug it into this Mac by USB and try again."
  exit 1
fi
if [ ! -f dashboard.conf ]; then
  echo "Copy dashboard.conf.example to dashboard.conf and set your city first."
  exit 1
fi
[ -x build/dashboard ] || ./build.sh
mkdir -p "$KINDLE/dashboard/fonts"
cp build/dashboard dashboard.conf ../kindle/dashboard/dashboard.sh "$KINDLE/dashboard/"
cp fonts/OFL.txt "$KINDLE/dashboard/fonts/"
cp ../kindle/documents/dashboard-start.sh "$KINDLE/documents/"
sync
echo "Installed. Eject the Kindle, unplug it (or put it on a wall charger), then tap \"Dashboard\" in its Library."
