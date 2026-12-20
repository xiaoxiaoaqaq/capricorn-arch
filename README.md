# Headless Arch Linux ARM on the Xiaomi Mi 5s (`capricorn`)

A reproducible, no-GUI Arch Linux ARM (`aarch64`) installation for the Xiaomi
Mi 5s (`capricorn`). It lives entirely in the `userdata` partition on top of
the postmarketOS boot chain already in the phone's `boot` partition, boots
straight to `multi-user.target`, and is reachable over SSH on the USB gadget
network or WiFi. There is no display manager, desktop or Android.

The live device currently runs the mainline `6.19.5-msm8996-capricorn` test
kernel (the verified postmarketOS `6.2.0` image remains available for
rollback) and the official Arch `sing-box` package (`1.14.9`). Only
`userdata` is written; the `boot` and `recovery` partitions are left alone, so
rolling back is a matter of flashing the original `userdata` image.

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
- **sing-box proxy and LAN gateway (optional).**
  - `sing-box.service` runs the official `sing-box` binary as the unprivileged
    `sing-box` user with `/etc/sing-box/config.json`. The tracked config is a
    direct-only template; real upstreams, subscriptions and credentials stay
    on the device.
  - The mixed proxy listens on `127.0.0.1:7080`, a `redirect` inbound on
    `0.0.0.0:9797`, a DNS inbound on `0.0.0.0:1053` (plus dual-stack
    `::`:53), a `tun` inbound (`sb-tun`, `auto_route`) for IPv4 UDP, and the
    API/dashboard on `0.0.0.0:9090` (protected by an on-device secret). The
    live DNS rules return empty `AAAA` answers only for proxied/foreign names,
    so CN/direct sites keep IPv6 while proxied destinations stay on IPv4.
  - The SagerNet dashboard is served at `http://<device>:9090/dashboard/` from
    files downloaded into `/var/lib/sing-box/dashboard`.
  - `sing-box-gateway.service` applies `iptables-legacy` rules (this kernel
    lacks the nft modules needed for nftables) that redirect LAN DNS and TCP
    into sing-box and masquerade traffic out `wlan0`. Remaining IPv4 UDP
    (games, VoIP, QUIC, etc.) is captured by the TUN inbound and proxied
    through the same routing rules. X's image hosts (`pbs`/`abs`/`ton.twimg.com`)
    resolve to Fastly `151.101.88.159`, which does not answer QUIC; LAN
    UDP/443 to that IP is redirected to an unused local UDP port so the kernel
    returns ICMP port-unreachable and the app falls back to TCP immediately.
    ICMP and IPv6 UDP stay direct. LAN clients can keep IPv6 enabled, but must
    use the phone for DNS (its IPv4 or fixed IPv6 address, not the router's
    IPv6 RDNSS); otherwise IPv6 DNS to the router returns poisoned Google/X
    answers and bypasses the phone, and direct IPv6 traffic is not proxied.
    Keep router IPv6 working for CN/direct sites while proxied names resolve
    to IPv4 and use the phone's proxy.
  - The old `mihomo` service is disabled/removed; its script and empty config
    template remain only for manual rollback.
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
    etc/sing-box/config.json     direct-only sing-box template
    etc/mihomo/config.yaml       legacy empty mihomo template
    etc/systemd/...              sing-box, gateway, screen-off, logind units
    etc/network/...              USB gadget networkd config
    usr/local/sbin/...           gateway and screen-off scripts
images/arch-headless/
  README.md                      detailed build, boot, network and quirks notes
  flash-userdata.sh              checksum + fastboot helper
```

Disk images, the extracted ALARM rootfs, downloaded tarballs and compiled
upstream sources (`build-mihomo/`, `build-yay/`, `pmaports-capricorn/`) are
ignored because the working tree is many GiB; see `.gitignore`.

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
  pins a static private IPv4 address, a WiFi IPv6 `ipv6.token` suffix `::52`
  (global address `<ISP-prefix>::52`, plus a MAC-derived fixed link-local),
  and SLAAC from the router's RA. The `/64` prefix is delegated by the
  ISP/router and can change, so only the suffix is fixed; fixing the prefix
  needs router/ISP settings.
- **Hardware state on this unit:** 2.4 GHz receive is dead; 5 GHz receive is
  weak but usable; certain firmware/regdomain details are kernel-specific.
  See the hardware notes in
  [`images/arch-headless/README.md`](images/arch-headless/README.md).

### sing-box and LAN gateway

`sing-box.service` runs:

```
sing-box -D /var/lib/sing-box -c /etc/sing-box/config.json run
```

as `sing-box:sing-box`. The live config exposes the mixed proxy on
`127.0.0.1:7080`, a `redirect` inbound on `0.0.0.0:9797`, `direct` DNS
inbounds on `0.0.0.0:1053` (`dns-in`) and dual-stack `::`:53 (`dns-local`),
and a `services` API on `0.0.0.0:9090` with a generated secret and dashboard
enabled. `/etc/systemd/resolved.conf.d/10-no-stub.conf` disables the
systemd-resolved stub listener so sing-box can bind port 53 on both families;
`/etc/resolv.conf` still points at `127.0.0.1`, so local lookups use
sing-box. The live DNS rules answer `AAAA` empty only for proxied/foreign
names while preserving CN/direct `AAAA`; IPv6 remains enabled on the phone
and LAN. Remote rule-set files under `/etc/sing-box/rules` are owned by
`sing-box` so they can be updated at runtime.

`sing-box-gateway.service` runs `/usr/local/sbin/sing-box-gateway.sh up` at
boot using `iptables-legacy`: it enables forwarding, redirects LAN DNS
(UDP/TCP 53) to port `1053`, redirects other TCP to the `redirect` inbound on
`9797`, redirects LAN UDP/443 to Fastly `151.101.88.159` (X's `pbs`/`abs`/
`ton.twimg.com` image hosts, which do not answer QUIC) to an unused local UDP
port so clients get ICMP port-unreachable and fall back to TCP, and
masquerades out `wlan0`. It discovers the WiFi and USB subnets from the kernel
routing table instead of hard-coding them.

The `tun` inbound (`sb-tun`, address `172.19.0.1/30`, `auto_route: true`,
`stack: mixed`) captures the remaining IPv4 UDP traffic (other than DNS and
UDP/443 to that IP), including QUIC to other hosts, so it follows the same
route rules as TCP; private ranges are excluded from the TUN routes so LAN
traffic stays local. UDP over the VLESS outbound uses `packet_encoding: xudp`.
ICMP is not proxied. The TUN inbound relies on `/dev/net/tun` and the
`CAP_NET_ADMIN` capability already present in `sing-box.service`;
`auto_redirect` would need nftables and is not enabled.

UDP/443 to `151.101.88.159` is rejected on purpose: the transparent UDP proxy
cannot relay an upstream ICMP port-unreachable for hosts that do not serve
QUIC, so the X app would otherwise blackhole image requests until timeout.
QUIC to other hosts is allowed through the TUN (verified with Cloudflare,
Google and `video.twimg.com`). The kernel has no `ipt_REJECT` target;
redirecting that traffic to an unused local port (`65534`) makes the kernel
send ICMP port-unreachable itself.

The tracking template `/etc/sing-box/config.json` is direct-only with a
placeholder API secret; do not copy it over a live device config. The detailed
notes explain the fork-to-upstream migration (`dns.servers[].type: "group"`,
`initial_path`, `match_only`) and the `pacman` `.pacsave` behavior on upgrades.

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
- the legacy `mihomo` template has an empty proxy list;
- images and the extracted rootfs are ignored by Git.

Treat any image you build as sensitive: it contains an SSH host key and a
password hash until you change them.
