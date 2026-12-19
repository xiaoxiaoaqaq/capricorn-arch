#!/usr/bin/env bash
# Flash the headless Arch Linux userdata image to a Xiaomi Mi 5s (capricorn).
# Only userdata is written; boot (6.2.0 kernel + pmOS initramfs) is untouched.
set -euo pipefail
cd "$(dirname "$0")"

IMG=userdata.img
SHA=userdata.img.sha256
SERIAL="${SERIAL:-}"

echo "[*] verifying image checksum"
sha256sum -c "$SHA"

echo "[*] waiting for fastboot device"
if [ -z "$SERIAL" ]; then
  for _ in $(seq 1 60); do
    SERIAL=$(fastboot devices | awk 'NR==1{print $1}')
    [ -n "$SERIAL" ] && break
    sleep 2
  done
fi
if [ -z "$SERIAL" ]; then
  echo "no fastboot device found" >&2
  exit 1
fi
echo "[*] device: $SERIAL"

fastboot -s "$SERIAL" getvar product 2>&1 | head -2 || true
read -r -p "Flash userdata to $SERIAL? [y/N] " ans
[ "$ans" = y ] || [ "$ans" = Y ] || exit 1

echo "[*] flashing userdata (this takes a while)"
fastboot -s "$SERIAL" flash userdata "$IMG"
echo "[*] done. Rebooting..."
fastboot -s "$SERIAL" reboot
