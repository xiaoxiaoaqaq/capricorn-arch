# Arch Linux ARM (headless) for Xiaomi Mi 5s (`capricorn`)

Built from an Arch Linux ARM `aarch64` rootfs on top of the postmarketOS
boot chain already present in the phone's `boot` partition. The install lives
entirely in the `userdata` partition and boots to `multi-user.target` with no
GUI.

The live device currently runs:

- mainline `6.19.5-msm8996-capricorn` (locally built test kernel, flashed as
  `boot-6.19.5-nosplash.img`)
- the verified postmarketOS `6.2.0` kernel image kept as rollback
- official Arch `sing-box` `1.14.9`
- NetworkManager + iwd for WiFi and the `sing-box-gateway` legacy-iptables
  LAN gateway

All tracked configuration is sanitised; real WiFi profiles, proxy upstreams,
subscriptions, API secrets and credentials live only on the device.

## Image layout (inner GPT, 4096-byte sectors)

| part | start LBA | initial size | content |
|------|-----------|--------------|---------|
| p1 `pmOS_boot` | 2048 | 480 MiB | ext4, UUID `a427c803-5e72-40b8-8915-f956d0c0220a` |
| p2 `pmOS_root` | 124928 | 8 GiB | ext4, UUID `8eff3199-53fb-4625-93b4-4db4a54b893f` |

The image only carries 8 GiB of real data. On first boot the pmOS initramfs
grows p2 to the end of `userdata` (`parted resizepart 2 100%`) and runs
`resize2fs`, so `/` ends up at about 53.3 GiB (verified on the live device:
54G root with ~44G free).

The sparse image marks the space after p2 as `DONT_CARE` and caps every zero
run at 64 MiB. The Xiaomi bootloader writes `DONT_CARE` as zeros anyway, so
flashing takes roughly 20 minutes; larger chunks (e.g. 49 GiB) crash it due
to a 32-bit overflow.

## Build

Host prerequisites: `python3`, `bsdtar`/`libarchive`, `e2fsprogs`,
`android-tools` (`fastboot`), and fastboot udev rules.

```sh
cd build-arch
curl -LO https://mirrors.bfsu.edu.cn/archlinuxarm/os/ArchLinuxARM-aarch64-latest.tar.gz
mkdir -p rootfs
bsdtar -xpf ArchLinuxARM-aarch64-latest.tar.gz -C rootfs

./configure-rootfs.sh rootfs '<password>'

# Install the required packages and overlay the tracked rootfs files
# (NetworkManager/iwd, sing-box, gateway, screen-off, logind, usb0,
# resolved no-stub drop-in), then build the root filesystem image:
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

`assemble-userdata.py` builds the Android-sparse `userdata` image with the
child GPT shown above. `bootpart.bin` is the existing `pmOS_boot` partition
extracted from the phone's current `userdata`.

`configure-rootfs.sh` sets up users, sshd, fstab, the `usb0` networkd unit and
the pacman mirror and never embeds credentials in git.

Files under `build-arch/rootfs/` that are tracked can be added with
`git add -f <path>` (the directory is ignored, tracked files stay tracked).
The tracked `/etc/systemd/resolved.conf.d/10-no-stub.conf` disables the
systemd-resolved DNS stub so sing-box can bind port 53 on both IPv4 and IPv6
(`dns-local` listens on `::`); `/etc/resolv.conf` still points at
`127.0.0.1`, which is served by sing-box.

## Flash

```sh
cd images/arch-headless
./flash-userdata.sh
```

The script verifies `userdata.img.sha256` and flashes only `userdata` with
`fastboot`. The phone must be in fastboot first (`adb reboot bootloader`, or
power + volume-down). Flashing takes about 20 minutes.

`userdata.img` in this directory is the initial SSH-only baseline image
(sshd + systemd-networkd). The live device additionally has NetworkManager +
iwd (WiFi), sing-box, the dashboard, the gateway and the headless units; those
configs are tracked under `build-arch/rootfs/`, so re-run
`assemble-userdata.py` if you want them baked into a fresh image.

## Login / SSH

- users `alarm` and `root`; the password is chosen when the rootfs is
  configured (`configure-rootfs.sh <rootfs> <password>`) and is never stored
  in this repository
- SSH on port 22, password auth and root login enabled
- host keys are pre-generated in the image
- SSH is reachable over the USB gadget address and, when WiFi is associated,
  over the device's WiFi address

## Boot / kernels

Available boot images (local build artifacts, not tracked):

- `boot.img`: original verified `6.2.0-msm8996-capricorn` image (kernel, DTB,
  pmOS initramfs, cmdline with `quiet splash`); keep as the rollback baseline.
- `boot-nosplash.img`: byte-identical to `boot.img` except the first 11 bytes
  of the cmdline are blanked (`quiet splash` -> spaces), so the pmOS
  initramfs does not start plymouth and the phone boots to a text console.
- `boot-6.19.5-nosplash.img`: locally built mainline test image
  (`6.19.5-msm8996-capricorn`, clang/LLD, same pmOS initramfs and no-splash
  cmdline). Its 394 modules are installed in
  `/usr/lib/modules/6.19.5-msm8996-capricorn`; the config enables
  `NETFILTER_XTABLES_LEGACY` plus `ip_tables`/`iptable_nat` for the
  legacy-iptables gateway.

The live device currently boots `boot-6.19.5-nosplash.img`. Flash only the
`boot` partition:

```sh
fastboot flash boot boot-6.19.5-nosplash.img   # mainline 6.19.5 test kernel
fastboot flash boot boot-nosplash.img          # rollback to 6.2 no-splash
fastboot flash boot boot.img                   # pristine 6.2 baseline
```

Never touch the `recovery` partition or rebuild the inner userdata GPT as
part of a kernel update.

Network interfaces:

- `systemd-networkd` brings up `usb0` as `172.16.42.1/24`.
- The pmOS initramfs already creates the NCM gadget and runs a DHCP server on
  `172.16.42.1`; the host normally gets `172.16.42.2`.

If the host does not get an address:
`sudo ip addr add 172.16.42.2/24 dev <usb-iface>` then
`ssh alarm@172.16.42.1`.

## Headless display / power key

The phone is used purely over SSH, so the panel is switched off and the power
key no longer shuts the system down:

- `screen-off.service` (enabled, runs before `multi-user.target`): unbinds
  fbcon, sets backlight brightness to 0 and blanks the framebuffer
  (`FB_BLANK_POWERDOWN`). The script is `/usr/local/sbin/screen-off.sh` and
  can be re-run any time.
- `/etc/systemd/logind.conf.d/10-headless.conf` sets `HandlePowerKey=ignore`
  (and the long-press/suspend variants). A short power press does nothing; a
  ~10 s long press still force-powers-off in hardware, and `poweroff` over
  SSH works normally.
- There is no local display/keyboard: the USB port is in gadget mode, so log
  in over SSH instead.

## DeepSeek Harness web UI

The AUR `dsh` package is the unrelated "distributed shell". The DeepSeek
Harness CLI is also named `dsh` and is packaged as `dsh-bin`
(`@deepseek-ai/dsh` from npm, here `0.3.0-rc.1`); the distributed shell was
removed so the two do not collide.

`/etc/systemd/system/deepseek-harness.service` runs as `alarm`:

```
dsh web --no-open --host <device-wifi-ip> --port 3080
```

`--host` must be one concrete local address (wildcards are rejected), so it is
pinned to the static WiFi address. `Restart=always` lets it retry until WiFi
and the address are ready at boot. Browse from the LAN at the tokenised URL
printed at startup:

```
journalctl -u deepseek-harness -b | grep token=
# http://<device-wifi-ip>:3080/?token=<...>
```

The token changes on every restart; the browser gets a session cookie after
the first visit. Harness state and credentials live in `~alarm/.dsh`
(`.credentials.yaml` is mode 600). Model API keys are configured through the
web UI.

## sing-box proxy service

The official Arch `sing-box` package (`1.14.9-1`) is installed and enabled as
`/etc/systemd/system/sing-box.service`:

```
sing-box -D /var/lib/sing-box -c /etc/sing-box/config.json run
```

The unit runs as the unprivileged `sing-box` user with `StateDirectory=sing-box`
and write access only to `/var/lib/sing-box` and `/etc/sing-box/rules`.
`/etc/sing-box/config.json` is `root:sing-box` mode `640`; `/etc/sing-box/rules`
must stay owned by `sing-box` because remote rule-set updates rewrite files
there. The mixed proxy listens on `127.0.0.1:7080`.

The live config originally targeted the `sing-box-ref1nd-bin` fork and needed
these fixes before the service would run:

- config was `alarm:alarm 640`, unreadable by the `sing-box` service user;
  `/var/lib/sing-box` was also owned by `alarm`
- the DNS group used Cloudflare DoH at `1.1.1.1:443`, which is unreachable
  directly on this WiFi network. `dns-direct` now uses AliDNS
  (`223.5.5.5:53`), while `cloudflare` DoH is routed through the `Proxy`
  outbound and is used by `dns-proxy`
- `Ads_AWAvenue` was removed from the DNS `reject` rule because that source
  rule contains `ip_cidr` and triggered the sing-box 1.14 legacy address
  filter deprecation; `Ads_AWAvenue` is still rejected by the route rules

Replacing the fork with the official 1.14.9 package also required config
conversion:

- `dns.servers[].type: "group"` is fork-only and rejected upstream; the
  `dns-proxy` and `dns-direct` groups were flattened into concrete `https`
  (Cloudflare DoH, detour `Proxy`) and `udp` (AliDNS) servers
- remote `route.rule_set[].path` was renamed to `initial_path`
- the fork-only `match_only` field on the `action: resolve` route rule was
  dropped

`pacman` upgrades of `sing-box` replace `/etc/sing-box/config.json` with the
packaged example and move the live private config aside as
`/etc/sing-box/config.json.pacsave`; after any upgrade, convert the saved file
for the new version, reinstate it as `root:sing-box 0640`, and restart the
service.

Verified through `http://127.0.0.1:7080`: `www.gstatic.com/generate_204`
returns 204, `github.com` returns 200, and `www.baidu.com` returns 200 via
direct. The real upstream node/subscription and any credentials live only in
`/etc/sing-box/config.json` on the device; the tracked template is
direct-only. The live config also has a `redirect` inbound on `0.0.0.0:9797`,
a `direct` (DNS) inbound on `0.0.0.0:1053` (plus `dns-local` on dual-stack
`::`:53), a `tun` inbound (`sb-tun`) on `172.19.0.1/30`, and a route
rule `inbound: ["dns-in", "dns-local"] -> hijack-dns`.
`/etc/systemd/resolved.conf.d/10-no-stub.conf` turns off the
systemd-resolved stub listener so `dns-local` can bind `::`:53 without a
conflict; `/etc/resolv.conf` still resolves through `127.0.0.1` into
sing-box. The live DNS rules return an empty predefined `NOERROR` reply for
`AAAA` only on proxied/foreign paths (`clash_mode Proxy`, rule-set `proxy`,
AI/Google/GitHub/YouTube/Telegram/Netflix/Spotify, and
`geosite/geolocation-!cn`); CN/direct names keep their real `AAAA` answers
so IPv6 stays enabled for direct traffic while proxied destinations use
IPv4. The TUN inbound runs with `auto_route: true`,
`stack: mixed`, and excludes private IPv4 ranges via
`route_exclude_address`; `dns_mode` is `disabled` because DNS is handled by
the existing rules. Verified on the live device: `sing-box check` passes, the
listeners and `sb-tun` are up, DNS on `1053` resolves (selective empty `AAAA`),
and startup/shutdown is clean with no warnings.

With `auto_route`, sing-box installs policy rules in the 9000 range and a
route table (`2022`) whose entries bypass the private ranges. Local host
traffic and LAN forwarded IPv4 traffic therefore enter the TUN unless
excluded; the VLESS outbound carries UDP using `packet_encoding: xudp`. ICMP
is not proxied (neither `strict_route` nor `auto_redirect` is enabled).
`auto_redirect` is intentionally not used because it requires nftables, which
this kernel lacks.

### Web UI / dashboard

The live config enables sing-box's API service with the SagerNet dashboard:

- listener: `0.0.0.0:9090` (plain HTTP)
- dashboard: `http://<device-wifi-ip>:9090/dashboard/`
- authentication: the `services[].secret` value in `/etc/sing-box/config.json`
  (generated on the device, never committed)
- dashboard files: `/var/lib/sing-box/dashboard`, downloaded from
  `https://github.com/SagerNet/sing-box-dashboard/archive/refs/heads/gh-pages.zip`
  through the `rule-download` HTTP client (detour `Proxy`) and refreshed daily

Verified from the LAN host: `/dashboard/` returns 200 with the dashboard
assets, authenticated API access succeeds with the live secret, and
unauthenticated API access is rejected. The tracked config uses a placeholder
secret and no private upstreams; do not deploy it unchanged.

## LAN gateway

`sing-box-gateway.service` (enabled) runs
`/usr/local/sbin/sing-box-gateway.sh up` at boot and uses `iptables-legacy`
because this kernel lacks nft `redir`/`dnat` and `xt_TPROXY`:

- redirects LAN DNS (UDP/TCP 53) to sing-box's `1053` listener
- redirects other LAN TCP to sing-box's `redirect` inbound on `9797`
- redirects LAN UDP/443 to Fastly `151.101.88.159` (X image hosts
  `pbs`/`abs`/`ton.twimg.com`, which do not answer QUIC) to unused local UDP
  port `65534`, so the kernel answers with ICMP port-unreachable and the app
  falls back to TCP immediately
- masquerades LAN traffic out `wlan0`

It discovers the IPv4 subnet of `wlan0` and `usb0` from each interface's
kernel route instead of hard-coding them. Verified from a LAN host: UDP DNS
to the phone's WiFi address on port 53 returns answers, HTTP/HTTPS goes
through `redirect-in` and the configured proxy outbound for proxied domains
while Chinese domains use `direct`; another LAN client is also seen arriving
through `redirect-in`. The service applies 14 `SINGBOX_GW_*` rules.

Clients must use the phone for DNS—either its static IPv4 address or its
fixed IPv6 address (the MAC-derived link-local address, or `<ISP-prefix>::52`)
—and keep using it as their IPv4 gateway. The phone is only the clients'
IPv4 gateway: IPv6 DNS queries sent to the router's RDNSS and direct IPv6
connections still go to the router, bypassing the phone, and the router's
IPv6 DNS poisons Google/X answers. Clients may keep IPv6 enabled for
CN/direct traffic; the live sing-box rules return empty `AAAA` only for
proxied/foreign names, so those use the proxied IPv4 path. If the router can
advertise a custom IPv6 DNS server, point it at the phone's link-local
address; otherwise set client DNS manually or disable only LAN IPv6
DNS/RDNSS (not IPv6 itself). Flush client DNS caches after switching.

IPv4 UDP that is not DNS or UDP/443 to `151.101.88.159` bypasses the iptables
redirect and enters the `tun-in` inbound through `auto_route` instead, so it
follows the same route rules as TCP (for example, UDP is seen as
`inbound/tun[tun-in] inbound packet connection` followed by
`outbound/vless ... outbound packet connection`; the VLESS outbound has
`packet_encoding: xudp`). QUIC (UDP/443) to other hosts works through the TUN
and VLESS: verified from the LAN host with IPv4 `curl --http3-only` to
`cloudflare-quic.com` (200), `www.google.com` (204) and `video.twimg.com`
(400), and NTP UDP/123 to `162.159.200.1` returns a reply.

LAN UDP/443 to `151.101.88.159` is rejected by redirecting it to an unused
local port: the kernel returns ICMP port-unreachable immediately (verified
with `curl --http3-only`, which fails in ~13 ms), forcing X image requests to
fall back to TCP. This matters because the TUN UDP proxy cannot relay an
upstream ICMP port-unreachable for hosts that do not serve QUIC, which
otherwise blackholes the X app until timeout. `ipt_REJECT` is not available in
this kernel. LAN UDP to private ranges stays direct via
`route_exclude_address`, DNS is hijacked to the DNS module, and ICMP is NATed
directly. IPv6 UDP is not proxied. Verified from the LAN host: UDP DNS to
`8.8.8.8:53` and the phone address work, and UDP/443 to `151.101.88.159`
returns ICMP unreachable immediately.

Apply/remove manually with:

```
sing-box-gateway.sh up
sing-box-gateway.sh down
iptables-legacy -t nat -L -n -v
```

`mihomo.service` and `mihomo-gateway.service` were removed from
`/etc/systemd/system` and disabled, and no mihomo process starts at boot.
The legacy `/usr/local/sbin/mihomo-gateway.sh` and `/etc/mihomo` files remain
only for manual rollback/reference; do not run both gateway scripts at once.
The chains are named `SINGBOX_GW_*` and `MIHOMO_GW_*` respectively.

## WiFi

NetworkManager drives the radio through iwd; `iwd` hands the netdev over to
NM, so `wlan0` only exists while `iwd` is running (stopping it removes the
interface entirely on this device). The interface name may be `wlan0` or
`wlan1` depending on PCIe enumeration order; resolve it with
`ls /sys/class/net | grep '^wlan'`.

The live connection is a 5 GHz AP; profile name and static IPv4 address are
local to the device with `autoconnect yes`. IPv6 uses SLAAC with
`ipv6.addr-gen-mode=eui64` and a fixed `ipv6.token` suffix `::52`, so the
global address is `<ISP-prefix>::52` while the `/64` prefix from the
router/ISP RA can change. The MAC-derived link-local address is also fixed.
Pinning the global prefix requires router/ISP configuration, not the phone.
All other WiFi
profiles have `autoconnect no` so they cannot steal the radio. SSIDs and PSKs
are kept out of the image on purpose: the live
`/etc/NetworkManager/system-connections` is not copied into
`build-arch/rootfs`, so a freshly flashed image has no saved WiFi credentials.

Hardware state found on this unit:

- **2.4 GHz receive is dead.** Even an AP on ch 6 sitting next to the phone is
  not received, while another phone at the same spot sees the 2.4 GHz APs at
  about -49 dBm. `iw scan` / iwd return 0 BSS on 2.4 GHz.
- **5 GHz receive works but is weak.** -72 to -90 dBm next to the AP; only
  usable for an AP in the same room. TX power reads `0.00 dBm`, which is
  normal for this driver.
- `regulatory.db` from the firmware package was rejected by the 6.2 kernel
  (`loaded regulatory.db is malformed or signature is missing/invalid`), so
  it fell back to the built-in world regdomain; replacing it with an older
  signed DB broke scanning, so leave the stock file in place. On the 6.19.5
  kernel dmesg no longer shows the rejection.
- `ath10k` reports `subsystem 0000:0000`, so `board-2.bin` cannot be matched;
  it falls back to `board_file api 1`. Swapping board files has no effect.

To switch networks, use `nmcli connection up <profile>`; to scan, use
`iwctl station <if> scan` / `get-networks`. Do **not** stop iwd or
NetworkManager to run a raw `iw scan`, and do not use `iw dev <if> scan freq`
(cached results are unreliable; run a full scan and check `last seen`).

## Package notes and platform quirks

- No desktop and no display manager; default target is `multi-user.target`,
  with `sshd.service`, `systemd-networkd.service`, NetworkManager/iwd,
  `screen-off.service`, sing-box and its gateway enabled. No failed units on
  the live device.
- The Arch rootfs does not install plymouth, which is why the boot image uses
  the no-splash cmdline and boots directly to tty1 / getty.
- Both the `6.2.0-msm8996-capricorn` baseline and the
  `6.19.5-msm8996-capricorn` test kernel reach multi-user and accept SSH. The
  6.19.5 boot shows a non-fatal `enable_irq`/`wled_ovp_work` warning; there is
  no panic or oops.
- WiFi/Bluetooth/venus firmware is absent from the base image (ath10k /
  remoteproc warnings). On the live device the ath10k firmware was added and
  WiFi works over 5 GHz only; see the WiFi section.
- Package upgrades on the live device are targeted. A blind full
  `pacman -Syu` is avoided because it can replace OpenSSH and other core
  packages underneath the only remote access path. OpenSSH is currently
  `10.6p2` with OpenSSL 4.1.1 and works; `openssl` 4.x and `openssl-3` were
  installed together earlier so existing binaries kept their expected
  libraries.
- pacman 7's sandbox needs Landlock, which neither the 6.2 pmOS kernel nor the
  6.19.5 test kernel enables (`CONFIG_SECURITY_LANDLOCK` is unset).
  `/etc/pacman.conf` therefore sets `DisableSandboxFilesystem` and
  `DisableSandboxSyscalls`; otherwise every package install fails with
  "restricting filesystem access failed".
- The GPG keyring was never initialised (the rootfs was bootstrapped with
  `SigLevel = Never`), so `/etc/pacman.conf` keeps `SigLevel = Never`.
- `yay` is built locally from source on the x86_64 host with
  `CGO_ENABLED=0 GOOS=linux GOARCH=arm64 go build` and installed as
  `/usr/local/bin/yay`; v12 uses purego/dyalpm and `dlopen`s `libalpm.so.16`
  at runtime, so no cross toolchain is needed. The source zip came from
  `goproxy.cn` (GitHub clones time out here). `base-devel`, `git`, `fakeroot`
  and `sudo` are installed and `/etc/sudoers.d/10-wheel` allows the `wheel`
  group; run AUR commands as `alarm`, not root (`su - alarm` then
  `yay -S <pkg>`).
- `ath10k` board/firmware quirks and the regulatory database are described in
  the WiFi section and should not be "fixed" by swapping files.
