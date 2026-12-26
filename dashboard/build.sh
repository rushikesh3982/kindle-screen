#!/bin/sh
# Builds the dashboard: build/dashboard for the Kindle and build/dashboard-mac for previews.
# The Kindle runs Linux 3.0, so this uses Go 1.23 (later versions need Linux 3.2 or newer);
# Go downloads that version by itself the first time.
set -e
cd "$(dirname "$0")"
export GOTOOLCHAIN=go1.23.12 CGO_ENABLED=0
# Public root certificates for HTTPS, built into the program (the Kindle's own store is old).
cp /etc/ssl/cert.pem cacerts.pem
mkdir -p build
GOOS=linux GOARCH=arm GOARM=7 go build -trimpath -ldflags "-s -w" -o build/dashboard .
go build -trimpath -o build/dashboard-mac .
ls -l build
