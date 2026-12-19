# Arch Linux ARM (headless) for Xiaomi Mi 5s — capricorn

Built from Arch Linux ARM aarch64 rootfs on top of the existing
postmarketOS 6.2.0 kernel/initramfs in `boot.img`. An optional mainline
6.19.5 test kernel is described below; `boot-nosplash.img` remains the
rollback baseline.

## Image layout (inner GPT, 4096-byte sectors)

| part | start LBA | initial size | content |
|------|-----------|--------------|---------|
| p1 `pmOS_boot` | 2048 | 480 MiB | ext4, UUID `a427c803-5e72-40b8-8915-f956d0c0220a` |
| p2 `pmOS_root` | 124928 | 8 GiB | ext4, UUID `8eff3199-53fb-4625-93b4-4db4a54b893f` |

The image only carries 8 GiB of real data.  On first boot the pmOS initramfs
grows p2 to the end of `userdata` (`parted resizepart 2 100%`) and runs
`resize2fs`, so `/` ends up at ~53.3 GiB (verified).

The sparse image marks the free space after p2 as `DONT_CARE` and caps every
zero run at 64 MiB.  The Xiaomi bootloader writes `DONT_CARE` as zeros anyway,
so flashing takes ~20 minutes; larger chunks (49 GiB) crash it due to a 32-bit
overflow.

## Login

- users `alarm` and `root`; the password is chosen when the rootfs is
  configured (`configure-rootfs.sh <rootfs> <password>`) and is never stored
  in this repository
- SSH on port 22, password auth + root login enabled
- host keys are pre-generated in the image

## Boot / network

- `boot.img` is the verified 6.2.0 image (kernel/DTB/initramfs, cmdline with
  `quiet splash`); keep it as the rollback baseline.
- `boot-nosplash.img` is byte-identical except the first 11 bytes of the
  cmdline are blanked (`quiet splash` -> spaces), so the pmOS initramfs never
  starts plymouth and the phone boots straight into a text console on tty1.
  This is the image currently written to the `boot` partition:

  ```
  adb reboot bootloader        # or power+vol-down
  fastboot flash boot boot-nosplash.img
  ```

  Restore the animated boot with `fastboot flash boot boot.img`.
- `boot-6.19.5-nosplash.img` is a locally built mainline test image
  (`6.19.5-msm8996-capricorn`, clang/LLD, same pmOS initramfs and cmdline).
  On the live device its 394 modules are installed in
  `/usr/lib/modules/6.19.5-msm8996-capricorn`; the config enables
  `NETFILTER_XTABLES_LEGACY` plus `ip_tables`/`iptable_nat` so the existing
  legacy-iptables gateway keeps working. Keep `boot-nosplash.img` for
  rollback and flash only `boot`:

  ```
  fastboot flash boot boot-6.19.5-nosplash.img
  fastboot flash boot boot-nosplash.img   # rollback to 6.2
  ```

  The image and the 6.19.5 module tree are local build artifacts and are not
  tracked by git.
- `systemd-networkd` brings up `usb0` as `172.16.42.1/24`.
- The pmOS initramfs already creates the NCM gadget and runs a DHCP server on
  `172.16.42.1`; the host normally gets `172.16.42.2`.

If the host does not get an address:
`sudo ip addr add 172.16.42.2/24 dev <usb-iface>` then `ssh alarm@172.16.42.1`.

## Headless display / power key

The phone is used purely over USB/SSH, so the panel is switched off and the
power key no longer shuts the system down:

- `screen-off.service` (enabled, runs before `multi-user.target`):
  unbinds fbcon, sets backlight brightness to 0 and blanks the framebuffer
  (`FB_BLANK_POWERDOWN`). The script is `/usr/local/sbin/screen-off.sh` and
  can be re-run any time.
- `/etc/systemd/logind.conf.d/10-headless.conf` sets
  `HandlePowerKey=ignore` (and the long-press/suspend variants). A short
  power press does nothing; a ~10 s long press still force-powers-off in
  hardware, and `poweroff` over SSH works normally.
- The local TTY has no keyboard (the USB port is in gadget mode), so log in
  over SSH instead.

## DeepSeek Harness web UI

The AUR `dsh` package is the unrelated "distributed shell"; the DeepSeek
Harness CLI is also named `dsh` and is packaged as `dsh-bin`
(`@deepseek-ai/dsh` from npm, here `0.3.0-rc.1`). The distributed shell was
removed so the two do not collide.

`/etc/systemd/system/deepseek-harness.service` runs as `alarm`:

```
dsh web --no-open --host <device-wifi-ip> --port 3080
```

`--host` must be one concrete local address (wildcards are rejected), so it is
pinned to the static WiFi IP. `Restart=always` lets it retry until WiFi/address
is ready at boot. Browse from the LAN at the tokenised URL printed at startup:

```
journalctl -u deepseek-harness -b | grep token=
# http://<device-wifi-ip>:3080/?token=<...>
```

The token changes on every restart; the browser gets a session cookie after
the first visit. Harness state/credentials live in `~alarm/.dsh`
(`.credentials.yaml` is mode 600). Model API keys are configured through the
web UI.

## sing-box proxy service

The official Arch `sing-box` package (1.14.9) is installed and enabled as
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
returns 204, `github.com` 200, and `www.baidu.com` 200 via direct. The real
upstream node/subscription and any credentials live only in
`/etc/sing-box/config.json` on the device; the tracked template is
direct-only. The live config also has a `redirect` inbound on `0.0.0.0:9797`,
a `direct` (DNS) inbound on `0.0.0.0:1053`, and a route rule
`inbound: ["dns-in"] -> hijack-dns`.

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
assets, `sing-box api status` succeeds with the live secret, and unauthenticated
API access is rejected. The tracked config uses a placeholder secret and no
private upstreams; do not deploy it unchanged.

### LAN gateway

`sing-box-gateway.service` (enabled) runs
`/usr/local/sbin/sing-box-gateway.sh up` at boot and uses `iptables-legacy`
because this kernel lacks nft `redir`/`dnat`:

- redirects LAN DNS (UDP/TCP 53) to sing-box's `1053` listener
- redirects other LAN TCP to sing-box's `redirect` inbound on `9797`
- masquerades LAN traffic out `wlan0`

It discovers the IPv4 subnet of `wlan0` and `usb0` from each interface's
kernel route. Verified from a LAN host: UDP DNS to the phone's WiFi address
on port 53 returns answers, and HTTP/HTTPS goes through `redirect-in` and the
configured proxy outbound for proxied domains while Chinese domains use
`direct`; another LAN client is also seen arriving through `redirect-in`. Only TCP
is transparently proxied; UDP/QUIC and ICMP are NATed directly. Apply/remove
manually with:

```
sing-box-gateway.sh up
sing-box-gateway.sh down
iptables-legacy -t nat -L -n -v
```

`mihomo.service` and `mihomo-gateway.service` were removed from
`/etc/systemd/system` and disabled, and no mihomo process starts at boot.
The legacy `/usr/local/sbin/mihomo-gateway.sh` and `/etc/mihomo` files remain
only for manual rollback/reference; do not run both gateway scripts at once.

## WiFi

NetworkManager drives the radio through iwd; `iwd` hands the netdev over to NM,
so `wlan0` only exists while `iwd` is running (stopping it removes the
interface entirely on this device). Interface name may be `wlan0` or `wlan1`
depending on PCIe enumeration order.

Current connection: a 5 GHz home AP, profile name and static IPv4 address are
local to the device, `autoconnect yes`. IPv6 uses SLAAC with
`ipv6.addr-gen-mode=eui64` and a fixed `ipv6.token` suffix, so the global
address keeps that suffix when the provider prefix changes. It survives
reboot. All other WiFi profiles have `autoconnect no` so they cannot
steal the radio. SSIDs and PSKs are kept out of the image on purpose: the live
`/etc/NetworkManager/system-connections` is not copied into
`build-arch/rootfs`, so a freshly flashed image has no saved WiFi credentials.

Hardware state found on this unit:

- **2.4 GHz receive is dead.** Even an AP on ch 6 sitting next to the phone is
  not received, while another phone at the same spot sees the 2.4 GHz APs at
  about -49 dBm. `iw scan` / iwd return 0 BSS on 2.4 GHz.
- **5 GHz receive works but is weak.** -72 ~ -90 dBm next to the AP; only
  usable for an AP in the same room. TX power reads `0.00 dBm`, which is normal
  for this driver.
- `regulatory.db` from the firmware package is rejected by this 6.2 kernel
  (`loaded regulatory.db is malformed or signature is missing/invalid`), so it
  falls back to the built-in world regdomain. Replacing it with an older
  signed DB makes scanning fail, so leave the stock file in place.
- `ath10k` reports `subsystem 0000:0000`, so `board-2.bin` cannot be matched;
  it falls back to `board_file api 1`. Swapping board files has no effect.

To switch networks, use `nmcli connection up <profile>`; to scan, use
`iwctl station wlan0 scan` / `get-networks` (do **not** stop iwd/NM to scan).

## Flash

```
# phone in fastboot
./flash-userdata.sh
```

Only `userdata` is written. To restore Nura, flash
`../nura-v26.06-6.2.0-userdata/userdata.img` instead.

`userdata.img` is the initial SSH-only baseline (sshd + systemd-networkd).
The live device additionally has NetworkManager + iwd (WiFi), sing-box and
the screen-off/power-key config. Those files now
live in `../../build-arch/rootfs`, but the archived image has not been
rebuilt; re-run `assemble-userdata.py` if you want them baked in.

## Package notes

- No desktop, no display manager; default target is `multi-user.target`,
  `sshd.service` and `systemd-networkd.service` are enabled.
- Boot goes directly to tty1 / getty (see `boot-nosplash.img`); plymouth is
  not installed in the Arch rootfs, which is why the initramfs splash would
  otherwise spin forever under the old cmdline.
- Verified on device: the `6.2.0-msm8996-capricorn` baseline and the
  `6.19.5-msm8996-capricorn` mainline test kernel both reach multi-user,
  accept SSH on `172.16.42.1:22` with root/alarm login, and bring up the
  WiFi/gateway stack. The 6.19.5 boot shows a non-fatal
  `enable_irq`/`wled_ovp_work` warning; there is no panic or oops.
- WiFi/Bluetooth/venus firmware is absent from the image
  (ath10k/remoteproc warnings in the journal). On the live device the ath10k
  firmware was added and WiFi works over 5 GHz only; see the WiFi section.
- `linux-aarch64` package files come from the ALARM repo but are not the
  running kernel. The 6.2.0 baseline modules remain in
  `/usr/lib/modules/6.2.0-msm8996-capricorn`; the optional 6.19.5 test tree is
  in `/usr/lib/modules/6.19.5-msm8996-capricorn`.
- The toolchain install pulled `openssl 4.1.1-1` (libcrypto/libssl `.so.4`)
  together with `openssl-3 3.5.10-1` (`.so.3`), so existing binaries including
  `sshd` 10.4p1 keep working. Verified with a throw-away `sshd -p 2222` using
  the new libraries. A blind full-upgrade is still not recommended: it would
  swap OpenSSH to 10.6p2 and may move other core packages.
- `yay` 12.6.0 (aarch64) is built on the x86_64 host with
  `CGO_ENABLED=0 GOOS=linux GOARCH=arm64 go build`; v12 uses purego/dyalpm and
  `dlopen`s `libalpm.so.16` at runtime, so no cross toolchain is needed.
  Source zip comes from `goproxy.cn` (GitHub clones time out here).
  `base-devel git fakeroot sudo` are installed and
  `/etc/sudoers.d/10-wheel` allows the `wheel` group; run AUR commands as
  `alarm` (not root): `su - alarm` then `yay -S <pkg>`.
- pacman 7.1 sandbox needs Landlock, but the 6.2 pmOS kernel is built with
  `CONFIG_SECURITY_LANDLOCK` unset. `/etc/pacman.conf` therefore enables
  `DisableSandboxFilesystem` and `DisableSandboxSyscalls`; otherwise every
  install fails with "restricting filesystem access failed".
- The GPG keyring was never initialised (the rootfs was bootstrapped with
  `SigLevel = Never`), so `/etc/pacman.conf` keeps `SigLevel = Never`.
  Re-initialising would need `pacman-key --init` plus the
  `archlinuxarm-keyring` package.
