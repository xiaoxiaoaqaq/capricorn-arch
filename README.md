# Headless Arch Linux ARM on the Xiaomi Mi 5s (`capricorn`)

A reproducible, no-GUI Arch Linux ARM (`aarch64`) installation for the Xiaomi
Mi 5s (`capricorn`). It lives entirely in the `userdata` partition on top of
the postmarketOS boot chain already in the phone's `boot` partition, boots
straight to `multi-user.target`, and is reachable over SSH on the USB gadget
network or WiFi. There is no display manager, desktop or Android.

The live device currently runs the mainline `6.19.5-msm8996-capricorn` test
kernel (the verified postmarketOS `6.2.0` image remains available for
rollback) with Mihomo Meta (`v1.19.35`) as the active proxy; the official
Arch `sing-box` package (`1.14.9`) remains installed but its services are
disabled. Only `userdata` is written; the `boot` and `recovery` partitions
are left alone, so rolling back is a matter of flashing the original
`userdata` image.

If you are an automated agent or a new contributor, read
[`AGENTS.md`](AGENTS.md) first: it has the hard rules, build commands and the
platform quirks that are not bugs. Detailed build, boot, WiFi, sing-box and
gateway notes live in
[`images/arch-headless/README.md`](images/arch-headless/README.md).

## Features

- **Unattended boot to SSH.** `sshd` and the USB NCM gadget come up at boot;
  the host gets `172.16.42.2` and the phone answers on `172.16.42.1`.
- **Panel off, power key ignored.** `screen-off.service` unbinds fbcon and
  blanks the framebuffer; logind is configured to ignore the power key. A
  ~10 s long press still powers the phone off in hardware.
- **WiFi via NetworkManager + iwd.** Supports DHCP or a static address, with
  `autoconnect` control per profile. Interface and driver quirks are
  documented in the detailed notes.
- **mihomo proxy and LAN gateway (optional).**
  - `mihomo.service` runs `/usr/local/bin/mihomo -d /etc/mihomo` at boot.
    The tracked config is a direct-only template; real subscriptions,
    providers, upstreams and credentials stay on the device.
  - The live config exposes the mixed proxy on `0.0.0.0:7890`, a transparent
    `redir-port` on `0.0.0.0:9797`, DNS on dual-stack `:53` (TCP+UDP), and
    the API/UI on `0.0.0.0:9090` with an on-device secret. TUN is disabled.
    `/etc/systemd/resolved.conf.d/10-no-stub.conf` disables the
    systemd-resolved stub listener so mihomo can bind port 53;
    `/etc/resolv.conf` points at `127.0.0.1`.
  - Live mihomo DNS uses `fake-ip` with `ipv6: false`, so `AAAA` answers are
    currently empty while mihomo is active. The live subscription provider
    currently returns a quota-exhausted placeholder node, so direct/CN traffic
    works while proxied foreign traffic fails until the subscription is
    reset/updated on the device.
  - `mihomo-gateway.service` applies `iptables-legacy` rules (this kernel
    lacks the nft modules needed for nftables) that redirect LAN DNS (UDP/TCP
    53) to mihomo's port 53, redirect other LAN TCP to the `redir-port` on
    `9797`, and masquerade traffic out `wlan0` for both the WiFi and USB
    gadget subnets. Non-DNS LAN UDP is NATed directly and is not proxied.
- **sing-box disabled fallback.** `sing-box.service` and
  `sing-box-gateway.service` are disabled and stopped; `sing-box` (`1.14.9`)
  and its config/scripts remain installed for rollback. The detailed notes
  preserve its TUN/selective-AAAA configuration and gateway behavior.
- **No full-upgrade surprises.** Installs on the live device are targeted;
  a blind `pacman -Syu` is not used because it can replace OpenSSH and other
  core packages underneath a live SSH session.
- **No secrets in git.** Passwords, WiFi profiles, proxy upstreams,
  subscription URLs and API secrets are not committed.

## Repository layout

Only small, hand-written scripts and configuration are tracked:

```
AGENTS.md                        agent/contributor rules and conventions
README.md                        this overview
build-arch/
  assemble-userdata.py           build the child-GPT userdata image (sparse)
  configure-rootfs.sh            users, sshd, fstab, usb0 networkd unit, mirror
  sparse_tools.py                helpers used by assemble-userdata.py
  rootfs/                        rootfs working copy (ignored)
    etc/NetworkManager/...       tracked NM/iwd overrides
    etc/sing-box/config.json     direct-only sing-box template (disabled fallback)
    etc/mihomo/config.yaml       direct-only mihomo template (empty proxies)
    etc/systemd/...              mihomo, sing-box, gateway, screen-off, logind units
    etc/network/...              USB gadget networkd config
    usr/local/sbin/...           mihomo gateway, sing-box gateway, screen-off scripts
images/arch-headless/
  README.md                      detailed build, boot, network and quirks notes
  flash-userdata.sh              checksum + fastboot helper
build-nixos/
  README.md                      experimental NixOS bring-up notes and steps
  default.nix                    nixpkgs overlay + custom kernelPackages wrapper
  configuration.nix              headless NixOS userland for capricorn
  kernel.nix                     prebuilt 6.19.5 kernel/module derivation
  aggregate-modules.nix          depmod-only module aggregation for Arch modules
```

Disk images, the extracted ALARM rootfs, downloaded tarballs, staged kernel
artifacts, local NixOS credential modules and compiled upstream sources
(`build-mihomo/`, `build-yay/`, `pmaports-capricorn/`) are ignored because
the working tree is many GiB; see `.gitignore`.

## Quick start

Host prerequisites: `python3`, `bsdtar`/`libarchive`, `e2fsprogs`,
`android-tools` (`fastboot`), and the udev rules for fastboot access.

```sh
cd build-arch
curl -LO https://mirrors.bfsu.edu.cn/archlinuxarm/os/ArchLinuxARM-aarch64-latest.tar.gz
mkdir -p rootfs
bsdtar -xpf ArchLinuxARM-aarch64-latest.tar.gz -C rootfs

./configure-rootfs.sh rootfs '<your-password>'

# Install the needed packages and overlay the tracked rootfs configuration
# (see images/arch-headless/README.md), then create the root filesystem:
rm -f rootfs.img
truncate -s 8G rootfs.img
mkfs.ext4 -F -L pmOS_root -U 8eff3199-53fb-4625-93b4-4db4a54b893f \
  -d rootfs rootfs.img

python3 assemble-userdata.py \
  --bootpart bootpart.bin \
  --rootfs  rootfs.img \
  --raw     userdata.raw \
  --sparse  userdata.img
```

`bootpart.bin` is the phone's existing `pmOS_boot` partition extracted from
`userdata`. The detailed notes cover the package set, static WiFi profile
layout and kernel modules.

## Flashing

```sh
cd images/arch-headless
./flash-userdata.sh
```

The script verifies `userdata.img.sha256`, then flashes only `userdata` via
`fastboot` (put the phone in fastboot first with `adb reboot bootloader`, or
power + volume-down). Flashing takes roughly 20 minutes because the sparse
image caps zero runs at 64 MiB for this bootloader. `boot` and `recovery` are
not touched. To restore another installation, flash its original `userdata`
image instead.

## Booting and kernels

- The verified postmarketOS `6.2.0` boot image is kept as `boot.img`; a
  no-splash variant (`boot-nosplash.img`) blanks the `quiet splash` cmdline
  tokens so the initramfs does not start plymouth.
- The live device currently runs the locally built mainline
  `6.19.5-msm8996-capricorn` test image (`boot-6.19.5-nosplash.img`, same
  pmOS initramfs and cmdline treatment). Its 394 modules are installed under
  `/usr/lib/modules/6.19.5-msm8996-capricorn`, and the config keeps
  `NETFILTER_XTABLES_LEGACY` / `ip_tables` / `iptable_nat` for the gateway.
- Rollback is `fastboot flash boot boot-nosplash.img` (6.2 no-splash) or
  `fastboot flash boot boot.img` (pristine 6.2). Boot images are local build
  artifacts and are not committed.

## Networking

- **USB:** the pmOS initramfs and `systemd-networkd` provide the NCM gadget on
  `172.16.42.1/24`.
- **WiFi:** NetworkManager uses iwd as its backend. Profiles are stored only
  on the device; the repository contains no SSIDs or PSKs. The live profile
  pins a static private IPv4 address and a fixed WiFi IPv6 `ipv6.token`
  suffix (global address `<ISP-prefix>:<suffix>`, plus a MAC-derived fixed
  link-local), and SLAAC from the router's RA. The `/64` prefix is delegated by the
  ISP/router and can change, so only the suffix is fixed; fixing the prefix
  needs router/ISP settings.
- **Hardware state on this unit:** 2.4 GHz receive is dead; 5 GHz receive is
  weak but usable; certain firmware/regdomain details are kernel-specific.
  See the hardware notes in
  [`images/arch-headless/README.md`](images/arch-headless/README.md).

### Proxy service and LAN gateway (mihomo active, sing-box disabled)

`mihomo.service` runs:

```
/usr/local/bin/mihomo -d /etc/mihomo
```

as root. The live `/etc/mihomo/config.yaml` (mode `0600`) holds the private
subscription/providers; the tracked template is a direct-only stub with empty
`proxies`/`proxy-groups` and `MATCH,DIRECT`. Do not copy the template over a
live device config. Live mihomo listens on mixed proxy `0.0.0.0:7890`,
`redir-port` `0.0.0.0:9797`, DNS on dual-stack `:53`, and API/UI on
`0.0.0.0:9090`; `tun.enable` is `false`. Its DNS uses `fake-ip` with
`ipv6: false`, so `AAAA` answers are empty while it is active.
`/etc/systemd/resolved.conf.d/10-no-stub.conf` disables the
systemd-resolved stub listener and `/etc/resolv.conf` points at `127.0.0.1`.
The live subscription provider currently returns a quota-exhausted
placeholder node, so proxied foreign traffic fails until the subscription is
reset/updated on the device; direct/CN traffic and DNS still work.

`mihomo-gateway.service` runs `/usr/local/sbin/mihomo-gateway.sh up` at boot
using `iptables-legacy`: it enables forwarding, redirects LAN DNS (UDP/TCP 53)
to port `53`, redirects other LAN TCP to `9797`, and masquerades out `wlan0`
for the WiFi and USB gadget subnets. Non-DNS LAN UDP is NATed directly and is
not proxied.

`sing-box.service` and `sing-box-gateway.service` are disabled and stopped,
with the `sing-box` package, live config and scripts retained for rollback.
Their notes are preserved in
[`images/arch-headless/README.md`](images/arch-headless/README.md) (including
TUN mode and selective `AAAA` behavior). Never run `sing-box-gateway.sh` and
`mihomo-gateway.sh` at the same time; their chains are `SINGBOX_GW_*` and
`MIHOMO_GW_*`.

## Other on-device services

- `deepseek-harness.service` runs the DeepSeek Harness web UI as `alarm` on
  the device WiFi address (port `3080`), restarting until WiFi is ready. The
  access token is printed to the journal on each start; see the detailed
  notes.

## Credentials

Nothing secret is committed:

- the login password is passed to `configure-rootfs.sh` at build time;
- WiFi profiles, SSIDs and PSKs stay on the device;
- the tracked `sing-box` config is a direct-only template with a placeholder
  API secret;
- real sing-box upstreams, subscriptions, API secrets and credentials stay on
  the device;
- the tracked `mihomo` template is a direct-only stub with an empty proxy
  list; live mihomo subscriptions, providers and credentials stay on the
  device;
- the disabled `sing-box` template has an empty/placeholder API secret;
- images and the extracted rootfs are ignored by Git.

Treat any image you build as sensitive: it contains an SSH host key and a
password hash until you change them.
