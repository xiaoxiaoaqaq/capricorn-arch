# Headless Linux on the Xiaomi Mi 5s (`capricorn`)

This repository contains headless Linux builds for the Xiaomi Mi 5s
(`capricorn`) that live entirely in the `userdata` partition on top of the
postmarketOS boot chain already present in the phone's `boot` partition.
Both builds boot straight to `multi-user.target` with no display manager,
desktop or Android and are managed over SSH.

The live device currently runs the headless TTY-only NixOS 26.11 build from
`build-nixos/` on the mainline `6.19.5-msm8996-capricorn` kernel, with:

- `screen-off.service` blanking the panel after boot
- `mihomo.service` and `mihomo-gateway.service` for the local proxy and LAN
  gateway
- `dsh-web.service` for the DeepSeek Harness web UI on port 3080 (token URL
  in the journal), with the `@tencent-connect/dsh-qqbot` plugin installed in a
  mutable profile
- `linux-dash.service` for the unauthenticated, LAN-only linux-dash-zh
  dashboard on port 8080

The earlier Arch Linux ARM build in `build-arch/` and
`images/arch-headless/` is retained as a reference/rollback setup. Only
`userdata` is written; the `boot` and `recovery` partitions are left alone, so
restoring another installation is a matter of flashing its original `userdata`
image.

If you are an automated agent or a new contributor, read
[`AGENTS.md`](AGENTS.md) first: it has the hard rules, build commands and the
platform quirks that are not bugs. Detailed NixOS notes (on-device flake,
services and verification status) live in
[`build-nixos/README.md`](build-nixos/README.md); detailed Arch build, boot,
WiFi, sing-box and gateway notes live in
[`images/arch-headless/README.md`](images/arch-headless/README.md).

## Features

- **Unattended boot to SSH.** Both builds boot headless and expose SSH. WiFi
  uses NetworkManager with iwd as the backend, with profiles stored only on
  the device. The Arch notes also cover the USB NCM gadget on
  `172.16.42.1/24`.
- **Panel off after boot.** `screen-off.service` zeroes the backlight, blanks
  the framebuffer and unbinds fbcon. The Arch build also configures logind to
  ignore the power key; a ~10 s long press still powers the phone off in
  hardware.
- **NixOS services (live).** `dsh-web.service` serves the DeepSeek Harness web
  UI on port 3080 with a token URL logged by the journal; its mutable profile
  and QQ Bot plugin live under `/var/lib/dsh/home` on the device.
  `linux-dash.service` runs the NixOS-patched linux-dash-zh server on port
  8080 as a `DynamicUser`; upstream has no authentication, so treat it as
  LAN-only.
- **mihomo proxy and LAN gateway.** Both builds run mihomo with
  `-d /etc/mihomo` and a legacy-iptables gateway (`mihomo-gateway.service`)
  that redirects LAN DNS/TCP and masquerades traffic out `wlan0`; the kernel
  lacks the nftables redir modules. The tracked configs are direct-only
  templates with empty proxies, while real subscriptions, providers and
  credentials live only on the device (`/etc/mihomo/config.yaml`, mode
  `0600`). The live config disables TUN, listens on mixed proxy `7890`,
  transparent `redir-port` `9797`, DNS on `:53` (`fake-ip`, `ipv6: false`) and
  API/UI on `:9090`; `/etc/resolv.conf` points at `127.0.0.1` and the
  systemd-resolved stub listener is disabled. The live subscription provider
  currently returns a quota-exhausted placeholder node, so proxied foreign
  traffic fails until the subscription is updated on the device while
  direct/CN traffic and local DNS still work.
- **sing-box disabled fallback (Arch build).** `sing-box.service` and
  `sing-box-gateway.service` are disabled and stopped; `sing-box` (`1.14.9`)
  and its config/scripts remain installed for rollback. The detailed notes
  preserve its TUN/selective-AAAA configuration and gateway behavior.
- **No full-upgrade surprises.** On the Arch setup installs are targeted; a
  blind `pacman -Syu` is not used because it can replace OpenSSH and other
  core packages underneath a live SSH session. The NixOS build is updated
  through `nixos-rebuild`.
- **No secrets in git.** Passwords, WiFi profiles, proxy upstreams,
  subscription URLs and API secrets are not committed.

## Repository layout

Only small, hand-written scripts and configuration are tracked:

```
AGENTS.md                        agent/contributor rules and conventions
README.md                        this overview
build-arch/                      earlier Arch Linux ARM image build
  assemble-userdata.py           build the child-GPT userdata image (sparse)
  configure-rootfs.sh            users, sshd, fstab, usb0 networkd unit, mirror
  sparse_tools.py                helpers used by assemble-userdata.py
  rootfs/                        rootfs working copy (ignored)
    etc/NetworkManager/...       tracked NM/iwd overrides
    etc/mihomo/config.yaml       direct-only mihomo template (empty proxies)
    etc/sing-box/config.json     direct-only sing-box template (disabled fallback)
    etc/systemd/...              mihomo, sing-box, gateway, screen-off, logind units
    etc/network/...              USB gadget networkd config
    usr/local/sbin/...           mihomo gateway, sing-box gateway, screen-off scripts
images/arch-headless/
  README.md                      detailed Arch build, boot, network and quirks notes
  flash-userdata.sh              checksum + fastboot helper
build-nixos/                     live NixOS build and on-device config
  README.md                      NixOS notes, device-local flake setup and verification
  default.nix                    nixpkgs overlay + custom kernelPackages wrapper
  configuration.nix              headless NixOS userland for capricorn
  capricorn-kernel.nix           self-contained kernel module for the on-device flake
  kernel.nix                     prebuilt 6.19.5 kernel/module derivation
  aggregate-modules.nix          depmod-only module aggregation for Arch modules
  mihomo-gateway.sh              legacy-iptables LAN gateway for NixOS
  screen-off.sh                  backlight/fbcon screen-off script for NixOS
```

Disk images, the extracted ALARM rootfs, downloaded tarballs, staged kernel
artifacts, local NixOS credential/flake modules and compiled upstream sources
(`build-mihomo/`, `build-yay/`, `pmaports-capricorn/`) are ignored because
the working tree is many GiB; see `.gitignore`.

## Quick start

### NixOS (current live build)

See [`build-nixos/README.md`](build-nixos/README.md) for the full workflow:
the on-device configuration lives in `/etc/nixos` (tracked files from
`build-nixos/` plus device-local `flake.nix`, `flake.lock`, `dsh.nix`,
`home.nix` and `nixos-local.nix`), the system is rebuilt with
`nixos-rebuild switch --flake /etc/nixos#capricorn`, and the resulting rootfs
is assembled into a sparse `userdata` image with
`build-arch/assemble-userdata.py`. The live rebuild exports the local mihomo
proxy for Nix/GitHub fetches because flake evaluation downloads an input.

### Arch Linux ARM build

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

The helper verifies `userdata.img.sha256` and flashes only `userdata` via
`fastboot` (put the phone in fastboot first with `adb reboot bootloader`, or
power + volume-down). Flashing takes roughly 20 minutes because the sparse
image caps zero runs at 64 MiB for this bootloader. `boot` and `recovery` are
not touched. The NixOS image is assembled and flashed the same way; see
[`build-nixos/README.md`](build-nixos/README.md) for its exact commands.

## Booting and kernels

- Both builds sit on the existing postmarketOS `boot` partition and write only
  `userdata`; the initramfs mounts the inner `pmOS_root` and switches root to
  the installed system.
- The live device currently runs the locally built mainline
  `6.19.5-msm8996-capricorn` test image, packaged for NixOS by
  `build-nixos/kernel.nix` and `build-nixos/capricorn-kernel.nix`. The config
  keeps `NETFILTER_XTABLES_LEGACY` / `ip_tables` / `iptable_nat` for the
  legacy-iptables gateway.
- The verified postmarketOS `6.2.0` boot image is kept as `boot.img`; a
  no-splash variant (`boot-nosplash.img`) blanks the `quiet splash` cmdline
  tokens so the initramfs does not start plymouth. Boot images are local build
  artifacts and are not committed.
- Rollback is `fastboot flash boot boot-nosplash.img` (6.2 no-splash) or
  `fastboot flash boot boot.img` (pristine 6.2).

## Networking

- **USB:** the pmOS initramfs and `systemd-networkd` configure the NCM gadget
  on `172.16.42.1/24`; the NixOS configuration also defines the `usb0`
  networkd link.
- **WiFi:** NetworkManager uses iwd as its backend. Profiles are stored only
  on the device; the repository contains no SSIDs or PSKs. The live profile
  pins a static private IPv4 address and a fixed WiFi IPv6 `ipv6.token` suffix
  (global address `<ISP-prefix>:<suffix>`, plus a MAC-derived fixed
  link-local), and SLAAC from the router's RA. The `/64` prefix is delegated
  by the ISP/router and can change, so only the suffix is fixed; fixing the
  prefix needs router/ISP settings.
- **Hardware state on this unit:** 2.4 GHz receive is dead; 5 GHz receive is
  weak but usable; certain firmware/regdomain details are kernel-specific.
  See the hardware notes in
  [`images/arch-headless/README.md`](images/arch-headless/README.md).

### Proxy service and LAN gateway (mihomo active, sing-box disabled fallback)

Both builds run mihomo with `-d /etc/mihomo`:

```
mihomo -d /etc/mihomo
```

as root (`/usr/local/bin/mihomo` in the Arch build, the nixpkgs package in
NixOS). The live `/etc/mihomo/config.yaml` (mode `0600`) holds the private
subscription/providers; the tracked template is a direct-only stub with empty
`proxies`/`proxy-groups` and `MATCH,DIRECT`. Do not copy the template over a
live device config. Live mihomo listens on mixed proxy `0.0.0.0:7890`,
`redir-port` `0.0.0.0:9797`, DNS on dual-stack `:53`, and API/UI on
`0.0.0.0:9090`; `tun.enable` is `false`. Its DNS uses `fake-ip` with
`ipv6: false`, so `AAAA` answers are empty while it is active.
`/etc/systemd/resolved.conf.d/10-no-stub.conf` disables the systemd-resolved
stub listener and `/etc/resolv.conf` points at `127.0.0.1`. The live
subscription provider currently returns a quota-exhausted placeholder node,
so proxied foreign traffic fails until the subscription is reset/updated on
the device; direct/CN traffic and DNS still work.

`mihomo-gateway.service` runs `mihomo-gateway.sh up` at boot using
`iptables-legacy`: it enables forwarding, redirects LAN DNS (UDP/TCP 53) to
port `53`, redirects other LAN TCP to `9797`, and masquerades out `wlan0` for
the WiFi and USB gadget subnets. Non-DNS LAN UDP is NATed directly and is not
proxied. The tracked gateway script lives in `build-nixos/mihomo-gateway.sh`
for NixOS and `build-arch/rootfs/usr/local/sbin/mihomo-gateway.sh` for Arch.

The Arch build keeps `sing-box.service` and `sing-box-gateway.service`
disabled and stopped, with the `sing-box` package, live config and scripts
retained for rollback. Their notes are preserved in
[`images/arch-headless/README.md`](images/arch-headless/README.md) (including
TUN mode and selective `AAAA` behavior). Never run `sing-box-gateway.sh` and
`mihomo-gateway.sh` at the same time; their chains are `SINGBOX_GW_*` and
`MIHOMO_GW_*`.

## Other on-device services

- `dsh-web.service` (NixOS) runs the DeepSeek Harness web UI on port `3080`
  with the access token URL printed to `journalctl -u dsh-web` on each start.
  A mutable profile with the `@tencent-connect/dsh-qqbot` plugin is installed
  under `/var/lib/dsh/home`; QQ Bot binding credentials stay on the device.
- `linux-dash.service` (NixOS) runs the Chinese linux-dash-zh dashboard from
  `/srv/linux-dash-zh` on port `8080`. The upstream project has no
  authentication; the service is intended for trusted LAN use only.
- Arch's equivalent DeepSeek Harness service notes are in
  [`images/arch-headless/README.md`](images/arch-headless/README.md).

## Credentials

Nothing secret is committed:

- login passwords are supplied at build time (Arch) or stored in the
  device-only NixOS configuration;
- WiFi profiles, SSIDs and PSKs stay on the device;
- the tracked `sing-box` config is a direct-only template with a placeholder
  API secret; real upstreams, subscriptions, API secrets and credentials stay
  on the device;
- the tracked `mihomo` template is a direct-only stub with an empty proxy
  list; live mihomo subscriptions, providers and credentials stay on the
  device in `/etc/mihomo/config.yaml`;
- images, the extracted rootfs and local NixOS flake/credential modules are
  ignored by Git.

Treat any image you build as sensitive: it contains an SSH host key and a
password hash until you change them.
