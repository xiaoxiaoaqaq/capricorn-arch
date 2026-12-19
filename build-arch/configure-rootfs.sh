#!/usr/bin/env bash
# Configure the extracted Arch Linux ARM rootfs for headless SSH use.
set -euo pipefail
ROOT="${1:-$(cd "$(dirname "$0")" && pwd)/rootfs}"
PASS="${2:-changeme}"
if [ "$PASS" = changeme ]; then
  echo "[!] using the default password; pass a real one as the second argument" >&2
fi

ROOT_UUID=8eff3199-53fb-4625-93b4-4db4a54b893f
BOOT_UUID=a427c803-5e72-40b8-8915-f956d0c0220a

echo "[*] hostname"
echo capricorn >"$ROOT/etc/hostname"
cat >"$ROOT/etc/hosts" <<'EOF'
127.0.0.1 localhost
::1 localhost
127.0.1.1 capricorn.localdomain capricorn
EOF

echo "[*] machine-id"
chmod u+w "$ROOT/etc/machine-id" 2>/dev/null || true
openssl rand -hex 16 >"$ROOT/etc/machine-id"
chmod 444 "$ROOT/etc/machine-id"

echo "[*] fstab"
cat >"$ROOT/etc/fstab" <<EOF
UUID=$ROOT_UUID / ext4 defaults 0 0
UUID=$BOOT_UUID /boot ext2 nodev,nosuid,noexec 0 0
EOF

echo "[*] sshd privilege-separation user"
if ! grep -q '^sshd:' "$ROOT/etc/passwd"; then
  echo 'sshd:x:74:74:Privilege-separated SSH:/usr/share/empty.sshd:/usr/bin/nologin' >>"$ROOT/etc/passwd"
fi
if ! grep -q '^sshd:' "$ROOT/etc/group"; then
  echo 'sshd:x:74:' >>"$ROOT/etc/group"
fi
if ! grep -q '^sshd:' "$ROOT/etc/shadow"; then
  echo 'sshd:!*:20670:0:99999:7:::' >>"$ROOT/etc/shadow"
fi
if ! grep -q '^sshd:' "$ROOT/etc/gshadow"; then
  echo 'sshd:!::' >>"$ROOT/etc/gshadow"
fi
mkdir -p "$ROOT/usr/share/empty.sshd"
chmod 755 "$ROOT/usr/share/empty.sshd"

echo "[*] passwords"
hash=$(openssl passwd -6 "$PASS")
ROOT_HASH="$hash" python3 - "$ROOT" <<'PY'
import os, sys
root = sys.argv[1]
new = os.environ["ROOT_HASH"]
lines = []
for line in open(os.path.join(root, "etc/shadow"), encoding="utf-8"):
    name = line.split(":", 1)[0]
    if name in ("root", "alarm"):
        parts = line.split(":")
        parts[1] = new
        line = ":".join(parts)
    lines.append(line)
open(os.path.join(root, "etc/shadow"), "w", encoding="utf-8").write("".join(lines))
PY
chmod 600 "$ROOT/etc/shadow"

echo "[*] enable sshd"
mkdir -p "$ROOT/etc/systemd/system/multi-user.target.wants"
rm -f "$ROOT/etc/systemd/system/multi-user.target.wants/dropbear.service"
ln -sf /usr/lib/systemd/system/sshd.service \
  "$ROOT/etc/systemd/system/multi-user.target.wants/sshd.service"

echo "[*] usb0 networkd config"
mkdir -p "$ROOT/etc/systemd/network"
cat >"$ROOT/etc/systemd/network/10-usb0.link" <<'EOF'
[Match]
OriginalName=usb0

[Link]
Name=usb0
EOF
cat >"$ROOT/etc/systemd/network/20-usb0.network" <<'EOF'
[Match]
Name=usb0

[Network]
Address=172.16.42.1/24
ConfigureWithoutCarrier=yes
EOF
ln -sf /usr/lib/systemd/system/systemd-networkd.service \
  "$ROOT/etc/systemd/system/multi-user.target.wants/systemd-networkd.service"

echo "[*] pacman mirror"
cat >"$ROOT/etc/pacman.d/mirrorlist" <<'EOF'
Server = https://mirrors.bfsu.edu.cn/archlinuxarm/$arch/$repo
EOF

echo "[*] login info"
grep -E '^(root|alarm):' "$ROOT/etc/passwd"
ls -l "$ROOT/etc/systemd/system/multi-user.target.wants/"
