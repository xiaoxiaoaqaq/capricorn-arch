# Headless Arch Linux ARM on the Xiaomi Mi 5s (`capricorn`)

A reproducible, no-GUI Arch Linux ARM installation for the Xiaomi Mi 5s,
built on top of the postmarketOS 6.2.0 kernel that already runs on the phone.
The device boots straight to `multi-user.target` and is reachable over SSH on
the USB gadget network — no display, no keyboard, no Android.

The scripts here assemble an Android-sparse `userdata` image from an Arch
Linux ARM aarch64 rootfs, configure it for headless use, and provide an
optional sing-box local proxy and LAN gateway. Only the `userdata` partition is written,
so the original `boot` partition stays intact and rolling back is trivial.

If you are an automated agent or a new contributor, read
[`AGENTS.md`](AGENTS.md) first: it lists the build commands, the rules for
what must never be committed, and the platform quirks that are not bugs.

## Features

- **Boots unattended to SSH.** `sshd` and a USB NCM gadget come up at boot;
  the host gets `172.16.42.2` and the phone answers on `172.16.42.1`.
- **Panel off, power key ignored.** `screen-off.service` unbinds fbcon and
  blanks the framebuffer; `logind` is told to ignore the power key. A long
  (~10 s) press still powers the phone off in hardware.
- **WiFi via NetworkManager + iwd.** DHCP or a static address, with
  `autoconnect` and priority per profile. Interface naming and driver quirks
  are documented in [`images/arch-headless/README.md`](images/arch-headless/README.md).
- **sing-box proxy service and LAN gateway (optional).** `sing-box.service`
  runs sing-box as the unprivileged `sing-box` user with
  `/etc/sing-box/config.json`. The tracked config is a direct-only template;
  real upstreams and credentials stay on the device. The mixed proxy listens
  on `127.0.0.1:7080`, the API/dashboard listens on `0.0.0.0:9090` (protected
  by an on-device secret), and `sing-box-gateway.service` redirects LAN
  TCP/DNS into sing-box using `iptables-legacy`.
- **No full-upgrade surprises.** The image pins the working package set and
  avoids replacing OpenSSH underneath a live SSH session.

## Repository layout

```
build-arch/
  assemble-userdata.py   # build the child-GPT userdata image (sparse output)
  configure-rootfs.sh    # users, sshd, fstab, usb0 networkd unit, mirror
  sparse_tools.py        # helpers used by assemble-userdata.py
  rootfs/                # local rootfs working copy (mostly untracked)
    etc/...              # overrides: NM, iwd, sing-box, logind
    usr/local/sbin/...   # sing-box-gateway.sh, legacy mihomo-gateway.sh, screen-off.sh
images/arch-headless/
  README.md              # detailed build/flash/network notes
  flash-userdata.sh      # checksum + fastboot flash helper
```

Disk images, the extracted rootfs, downloaded tarballs and the compiled
upstream sources (`build-mihomo/`, `build-yay/`, `pmaports-capricorn/`) are
**not** committed — they are several GiB and are rebuilt locally. See
`.gitignore`. Only the small, hand-written configuration files under
`build-arch/rootfs` are tracked.

## Quick start

Prerequisites: `python3`, `bsdtar`/`libarchive`, `e2fsprogs`, `android-tools`
(fastboot), and a host with the fastboot USB rules.

```sh
cd build-arch
curl -LO https://mirrors.bfsu.edu.cn/archlinuxarm/os/ArchLinuxARM-aarch64-latest.tar.gz
mkdir -p rootfs
bsdtar -xpf ArchLinuxARM-aarch64-latest.tar.gz -C rootfs

./configure-rootfs.sh rootfs '<your-password>'
# ... install packages / overlay configs, then create rootfs.img ...
python3 assemble-userdata.py \
    --bootpart bootpart.bin \
    --rootfs  rootfs.img \
    --raw     userdata.raw \
    --sparse  userdata.img
```

The exact package list, the `rootfs.img` creation step and the boot-partition
extraction are described in
[`images/arch-headless/README.md`](images/arch-headless/README.md).

## Flashing

```sh
cd images/arch-headless
./flash-userdata.sh        # verifies userdata.img.sha256, then fastboot flash userdata
```

Put the phone in fastboot first (`adb reboot bootloader`, or power + volume
down). Only `userdata` is written; `boot` is untouched. To restore the
previous Android/postmarketOS install, flash the original `userdata` image
back.

## Networking

- USB: the pmOS initramfs and `systemd-networkd` both provide the gadget
  network; the phone is `172.16.42.1/24`.
- WiFi: NetworkManager uses iwd as its backend. Profiles are stored on the
  device only — this repository intentionally contains **no SSIDs or PSKs**.
- Static addressing, gateway and DNS are configured per NetworkManager
  profile; a `/24` example is shown in the detailed notes.

### sing-box service

`sing-box.service` (enabled) runs
`sing-box -D /var/lib/sing-box -c /etc/sing-box/config.json run` as
`sing-box:sing-box`. The live config exposes the mixed proxy on
`127.0.0.1:7080` and the sing-box API/dashboard on `0.0.0.0:9090`; upstream
nodes, subscriptions, the API secret and private DNS choices live only on
the device. Remote rule-set files under `/etc/sing-box/rules` are owned by
`sing-box` so they can be refreshed at runtime.

The dashboard is the upstream
[SagerNet/sing-box-dashboard](https://github.com/SagerNet/sing-box-dashboard),
downloaded into `/var/lib/sing-box/dashboard` and served at
`http://<device>:9090/dashboard/`. The tracked `config.json` is a direct-only
template with a placeholder API secret; `sing-box-gateway.service` (enabled)
applies the same legacy-iptables LAN rules as the old gateway:
`sing-box-gateway.sh up` enables forwarding, redirects LAN DNS to port `1053`
and other TCP to the `redirect` inbound on port `9797`, and masquerades out
`wlan0`. The old `mihomo.service` and `mihomo-gateway.service` units are
removed and no mihomo process starts at boot; the legacy
`mihomo-gateway.sh` script and `/etc/mihomo` files remain only for manual
rollback/reference.

## Hardware notes

This unit's WiFi is degraded: 2.4 GHz receive returns no BSS at all, while
5 GHz works but only at short range. The `regulatory.db` shipped in the
firmware package is rejected by the 6.2 kernel, and `ath10k` cannot match
`board-2.bin` (`subsystem 0000:0000`), so it falls back to the world regdomain
and `board_file api 1`. All of this, plus the boot/cmdline details, is in
[`images/arch-headless/README.md`](images/arch-headless/README.md).

## Credentials

Nothing secret is committed:

- the login password is passed to `configure-rootfs.sh` at build time;
- WiFi profiles, SSIDs and PSKs stay on the device;
- the tracked `sing-box` config is a direct-only template with a placeholder
  API secret;
- real sing-box upstreams, API secrets and credentials stay on the device;
- the legacy `mihomo` template ships with an empty proxy list;
- images and the extracted rootfs are ignored by Git.

Treat any image you build as sensitive: it contains an SSH host key and a
password hash until you change them.
