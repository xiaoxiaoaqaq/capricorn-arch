# AGENTS.md

Guidance for automated agents and human contributors working on this
repository. Read this before changing anything.

## What this project is

Headless Linux builds for the Xiaomi Mi 5s (`capricorn`, `aarch64`) that run
on top of the postmarketOS boot chain already present in the phone's `boot`
partition and live entirely in the `userdata` partition. Two builds share the
same inner GPT layout:

- **Live NixOS build** (`build-nixos/`): headless TTY-only NixOS 26.11 on the
  mainline `6.19.5-msm8996-capricorn` kernel, with `screen-off`, mihomo proxy
  and LAN gateway, DeepSeek Harness web UI (`dsh-web`, port 3080, token URL
  in the journal, QQ Bot plugin in a mutable profile), and the
  unauthenticated LAN-only linux-dash-zh dashboard (`linux-dash`, port 8080).
  Configuration is managed from a device-local `/etc/nixos` flake.
- **Earlier Arch Linux ARM build** (`build-arch/` and
  `images/arch-headless/`): Android-sparse `userdata` image built from an
  extracted ALARM rootfs, boots to `multi-user.target`, SSH on the USB gadget
  network at `172.16.42.1`, NetworkManager + iwd for WiFi, mihomo local proxy
  and LAN gateway (the sing-box services remain installed but are disabled).
  Retained as the reference/rollback setup.

Both builds use an inner GPT with 4096-byte sectors, `pmOS_boot` at LBA 2048
and `pmOS_root` at LBA 124928 (8 GiB), grown to the end of userdata on first
boot.

The repository only tracks small scripts and hand-written configuration.
Disk images, the extracted rootfs, downloaded tarballs, local NixOS
flake/credential files and compiled upstream sources are **ignored** (see
`.gitignore`) because the working tree is ~18 GiB.

## Hard rules

1. **Never commit credentials or identifying network data.** No login
   passwords or password hashes, no SSIDs, no WiFi PSKs, no
   `*.nmconnection` files, no SSH host keys, no tokens, no subscription URLs,
   no personal home paths (`/home/<user>`). `.gitignore` already excludes the
   places where these live; do not weaken it.
2. **Never commit binaries or images.** No `*.img`, `*.raw`, `*.bin`,
   `*.tar.gz`, firmware, compiled `mihomo`/`yay`, or `pmaports-*`. Verify with
   `git status --short` and `git ls-files` before committing.
3. **Do not run a full `pacman -Syu` on a live Arch device.** It replaces
   OpenSSH and can cut the only remote access path. Targeted installs only.
   On the live NixOS system use `nixos-rebuild` and avoid cutting the only
   SSH session.
4. **Do not touch the `boot` partition or `recovery`** when the task is about
   either userland. `boot.img` is the rollback baseline.
5. **Do not publish built images.** They contain an SSH host key and a
   password hash.

## Repository layout

```
README.md                     project overview (public-facing)
AGENTS.md                     this file
build-arch/
  assemble-userdata.py        builds the sparse userdata image
  configure-rootfs.sh         users, sshd, fstab, usb0 networkd unit, mirror
  sparse_tools.py             image helpers
  rootfs/                     full local rootfs, almost entirely ignored
    etc/NetworkManager/...    tracked overrides (NM + iwd backend)
    etc/mihomo/config.yaml    minimal mihomo template (empty proxies)
    etc/sing-box/config.json  direct-only sing-box template (disabled fallback)
    etc/systemd/...           mihomo, sing-box, gateway and screen-off units
    etc/sysctl.d/...          mihomo ip_forward
    usr/local/sbin/...        mihomo gateway, sing-box gateway, screen-off scripts
images/arch-headless/
  README.md                   detailed build/flash/network notes
  flash-userdata.sh           checksum + fastboot helper
build-nixos/
  README.md                   NixOS notes, on-device flake setup and verification
  default.nix                 overlay for prebuilt kernel/module aggregation
  configuration.nix           headless NixOS userland (services, mihomo, dsh)
  capricorn-kernel.nix        kernel module wrapper for the on-device flake
  kernel.nix                  prebuilt 6.19.5-msm8996-capricorn kernel wrapper
  aggregate-modules.nix       depmod-only module aggregation
  mihomo-gateway.sh           legacy-iptables LAN gateway for NixOS
  screen-off.sh               backlight/fbcon screen-off script for NixOS
```

### Tracked-vs-ignored gotcha

`build-arch/rootfs/` is ignored as a whole, but a curated set of files inside
it is tracked. Git keeps tracked files even when their directory is ignored.
When **adding** a new file under `build-arch/rootfs/`, use:

```sh
git add -f build-arch/rootfs/etc/systemd/system/foo.service
```

Editing already-tracked files works normally (`git add <path>`).

## Build and flash

Prerequisites on the host: `python3`, `bsdtar`/`libarchive`, `e2fsprogs`,
`android-tools` (`fastboot`). The host is x86_64; everything targets aarch64.

```sh
cd build-arch

# 1. extract the rootfs (only needed once)
mkdir -p rootfs
bsdtar -xpf ArchLinuxARM-aarch64-latest.tar.gz -C rootfs

# 2. configure it (password is a build-time argument, never commit it)
./configure-rootfs.sh rootfs '<password>'

# 3. build an ext4 image from the rootfs directory
rm -f rootfs.img
truncate -s 8G rootfs.img
mkfs.ext4 -F -L pmOS_root -U 8eff3199-53fb-4625-93b4-4db4a54b893f \
  -d rootfs rootfs.img

# 4. assemble the sparse userdata image (needs the pmOS boot partition)
python3 assemble-userdata.py \
  --bootpart bootpart.bin \
  --rootfs  rootfs.img \
  --raw     userdata.raw \
  --sparse  userdata.img
```

Flashing writes **only** `userdata`:

```sh
cd images/arch-headless
./flash-userdata.sh        # verifies userdata.img.sha256, prompts, flashes
```

Flashing takes roughly 20 minutes; the sparse image caps zero runs at 64 MiB
because the bootloader overflows on multi-GiB chunks.

## NixOS live device

The live device runs NixOS from a device-local `/etc/nixos` flake. Keep
`flake.nix`, `flake.lock`, `dsh.nix`, `home.nix` and `nixos-local.nix`
device-local: they contain machine-specific paths, inputs or credentials.
Tracked copies of the service configuration live in
`build-nixos/configuration.nix` and `build-nixos/README.md`; mirror device
changes back there.

Rebuild with the local mihomo proxy exported so flake evaluation can fetch
its GitHub input, and run the switch in the background over the only SSH
link:

```sh
export http_proxy=http://127.0.0.1:7890 https_proxy=http://127.0.0.1:7890
export no_proxy=localhost,127.0.0.1,::1,<LAN subnets>
nixos-rebuild switch --flake /etc/nixos#capricorn
```

Device-local service notes:

- `dsh-web.service` runs DeepSeek Harness on port 3080 with the token URL in
  `journalctl -u dsh-web`; its mutable profile and
  `@tencent-connect/dsh-qqbot` plugin live under `/var/lib/dsh/home`.
- `linux-dash.service` runs `/srv/linux-dash-zh/server/index.js` on port 8080
  as a `DynamicUser`. The upstream dashboard has no authentication, so keep
  it LAN-only; the source clone and `node_modules` stay device-only.
- `mihomo.service`/`mihomo-gateway.service` use the device-only
  `/etc/mihomo/config.yaml` (`0600`) and `build-nixos/mihomo-gateway.sh`.
- `screen-off.service` blanks the panel after boot.

Never copy tracked config templates over the live `/etc/mihomo/config.yaml`
or `/etc/sing-box/config.json`; live mihomo config is private and must not be
committed.

## Working on a live device

For the Arch system, the fast iteration loop is to edit the running device
over SSH and copy the change back into `build-arch/rootfs`, rather than
rebuilding and reflashing. For the live NixOS system, edit/watch over SSH and
mirror tracked changes into `build-nixos/`.

```sh
# USB gadget network; use an SSH key, never a stored password
ssh root@172.16.42.1

# deploy a unit file
scp build-arch/rootfs/etc/systemd/system/mihomo.service root@172.16.42.1:/etc/systemd/system/
ssh root@172.16.42.1 'systemctl daemon-reload && systemctl restart mihomo'

# deploy the tracked gateway script
scp build-arch/rootfs/usr/local/sbin/mihomo-gateway.sh root@172.16.42.1:/usr/local/sbin/
```

Never copy the tracked `etc/mihomo/config.yaml` template over the live
`/etc/mihomo/config.yaml`: the live file contains private subscriptions,
providers and credentials. Likewise never copy the tracked
`etc/sing-box/config.json` template over the live file (kept as disabled
fallback). Test a live mihomo config change with
`/usr/local/bin/mihomo -t -d /etc/mihomo` before restarting. After editing
units: `systemctl daemon-reload`. After editing the gateway rules:
`mihomo-gateway.sh down && mihomo-gateway.sh up` (the `sing-box-gateway.sh`
fallback must not run at the same time). Always mirror the final state back
into the repository, and keep file modes correct (`0600` for live mihomo
config and anything with credentials, `0640` for `root:sing-box` config,
`0644` for ordinary config, `0755` for scripts).

There is no automated test suite. Verification is manual and on-device.

## Platform constraints (do not "fix" these)

- Kernel `6.2.0-msm8996-capricorn` lacks `nft_redir`, `nft_dnat` and
  `xt_TPROXY`. The gateway therefore uses `iptables-legacy` with
  `xt_REDIRECT` / `xt_MASQUERADE`. Do not rewrite it for nftables.
- pacman 7's sandbox needs Landlock, which this kernel does not build.
  `/etc/pacman.conf` must keep `DisableSandboxFilesystem` and
  `DisableSandboxSyscalls`.
- The bootstrapped rootfs uses `SigLevel = Never` and has no initialised
  GPG keyring.
- `ath10k` on this device reports `subsystem 0000:0000`, so `board-2.bin`
  cannot be matched and it falls back to `board_file api 1`. Swapping board
  files does nothing.
- The `regulatory.db` from the firmware package is rejected by this kernel
  ("malformed or signature is missing/invalid"); it falls back to the built-in
  world regdomain. Replacing it with an older signed DB breaks scanning —
  leave the stock file alone.
- This unit's 2.4 GHz receive is dead and 5 GHz is weak but usable. Do not
  assume dual-band connectivity.

## WiFi and network quirks

- NetworkManager uses iwd as the backend (`/etc/NetworkManager/conf.d/20-iwd.conf`).
  The netdev only exists while iwd is running; stopping iwd/NM makes `wlan0`
  disappear. **Never stop iwd or NetworkManager to run a raw `iw scan`** — use
  `iwctl station <if> scan` / `get-networks`, or create a temporary interface:
  `iw phy <phy> interface add wlscan type managed`.
- The interface name may be `wlan0` or `wlan1` depending on PCIe enumeration
  order; always resolve it via `ls /sys/class/net | grep '^wlan'`.
- `iw dev <if> scan freq <n>` returns cached results and is unreliable; run a
  full scan and check the `last seen` field.
- `txpower 0.00 dBm` is normal for this driver; setting it does not work and is
  not a bug to chase.
- Keep WiFi credentials on the device only. Never bake
  `/etc/NetworkManager/system-connections` into the rootfs or the repo.
- LAN clients reach the device through the router; USB and WiFi are separate
  paths. The WiFi subnet is configured only on the device; the gateway scripts
  discover the interface IPv4 subnet from the kernel routing table.
- The live WiFi profile uses `ipv6.method auto` with
  `ipv6.addr-gen-mode eui64` and a fixed `ipv6.token` suffix (kept on the
  device), so its global address keeps that suffix while the `/64` prefix
  comes from the router/ISP RA and can change. Its link-local address is
  MAC-derived and fixed. Pinning the global prefix itself would require
  router/ISP configuration. LAN clients can keep IPv6 enabled, but their DNS
  must reach the phone rather than the router's IPv6 RDNSS, otherwise the
  router's poisoned Google/X answers bypass the proxy.

## Proxy services (mihomo active, sing-box disabled)

- In the live NixOS build, `mihomo.service` runs the nixpkgs mihomo package
  with `-d /etc/mihomo` and `mihomo-gateway.service` runs
  `build-nixos/mihomo-gateway.sh up`. The Arch build runs
  `/usr/local/bin/mihomo -d /etc/mihomo` (Mihomo Meta v1.19.35) and
  `/usr/local/sbin/mihomo-gateway.sh up`. Both are enabled and active. On
  Arch, `sing-box.service` and `sing-box-gateway.service` are disabled and
  stopped so their ports and iptables chains do not conflict.
- Live `/etc/mihomo/config.yaml` is `root:root` mode `0600` and contains the
  private subscription/providers; the tracked template is a direct-only stub
  with empty `proxies`/`proxy-groups` and `MATCH,DIRECT`. The live config has
  `tun.enable: false` and listens on mixed proxy `0.0.0.0:7890`, transparent
  `redir-port` `0.0.0.0:9797`, DNS on dual-stack `:53` (TCP+UDP), and the
  API/UI on `0.0.0.0:9090` with an on-device secret. With TUN off, non-DNS LAN
  UDP is NATed directly rather than proxied. `/etc/resolv.conf` points at
  `127.0.0.1`, and `/etc/systemd/resolved.conf.d/10-no-stub.conf` disables the
  systemd-resolved stub listener so mihomo can bind port 53.
- `mihomo-gateway.sh` uses `iptables-legacy` (the kernel lacks nftables/nft
  redir modules): it sets `ip_forward`, redirects LAN UDP/TCP 53 to mihomo on
  `53`, redirects other LAN TCP to `9797`, and masquerades out `wlan0` for
  both the WiFi and USB gadget subnets. Its chains are `MIHOMO_GW_PREROUTING`
  and `MIHOMO_GW_POSTROUTING`; the stopped sing-box gateway's `SINGBOX_GW_*`
  chains are absent.
- Live mihomo DNS uses `enhanced-mode: fake-ip` with `ipv6: false`, so all
  `AAAA` answers are currently empty while mihomo is active (unlike the
  selective `AAAA` rules in the disabled sing-box fallback). The live
  subscription provider (cached on the device under `/etc/mihomo/proxies/`)
  currently returns only a quota-exhausted placeholder node; proxied foreign
  traffic fails until the subscription is reset/updated on the device, while
  direct/CN traffic and local DNS work. Provider/rule-set pulls also log EOF
  errors while the upstream proxy node is unusable.
- The disabled sing-box fallback remains installed with its previous config
  and scripts for rollback; never run both gateway scripts at once. The
  following notes describe that fallback:

- `sing-box.service` runs the official Arch `sing-box` package (1.14.9) as
  `/usr/bin/sing-box -D /var/lib/sing-box -c /etc/sing-box/config.json run`
  under `sing-box:sing-box`.
- The fork was replaced with upstream 1.14.9. Upstream rejects the fork-only
  `dns.servers[].type: "group"`, uses `initial_path` instead of `path` on
  remote `route.rule_set`, and dropped `match_only` on route rules.
- `pacman` upgrades of `sing-box` replace `/etc/sing-box/config.json` with the
  packaged example and leave the live config as `config.json.pacsave`; after
  every upgrade, convert and restore the saved file as `root:sing-box 0640`
  and restart the service.
- Live `/etc/sing-box/config.json` must be `root:sing-box` mode `0640`;
  `/etc/sing-box/rules` must be owned by `sing-box` so remote rule sets can
  update. The mixed proxy listens on `127.0.0.1:7080`; the live config also
  has a `redirect` inbound on `0.0.0.0:9797`, `direct` DNS inbounds on
  `0.0.0.0:1053` (`dns-in`) and `::`/53 (`dns-local`, dual-stack), a `tun`
  inbound (`sb-tun`, `172.19.0.1/30`, `auto_route`, `stack: mixed`,
  `dns_mode: disabled`, private IPv4 ranges in `route_exclude_address`),
  route rule `inbound: ["dns-in", "dns-local"] -> hijack-dns`, and a
  `services` entry `type: api` listening on `0.0.0.0:9090` with an on-device
  secret and `dashboard.enabled: true`. `dns-local` can bind dual-stack port
  53 only because `/etc/systemd/resolved.conf.d/10-no-stub.conf` disables
  systemd-resolved's stub listener; `/etc/resolv.conf` still points at
  `127.0.0.1`, so local lookups go through sing-box. The live DNS rules answer
  `AAAA` with an empty predefined `NOERROR` reply only for proxied/foreign
  names (`clash_mode Proxy`, rule-set `proxy`, AI/Google/GitHub/YouTube/
  Telegram/Netflix/Spotify, and `geosite/geolocation-!cn`); CN/direct names
  keep real `AAAA` answers so IPv6 remains usable for direct traffic.
  Proxied destinations use IPv4 because this kernel has no IPv6 NAT and the
  phone is not the LAN clients' IPv6 gateway. The SagerNet/sing-box-dashboard
  files are served at
  `http://<device>:9090/dashboard/` and stored in `/var/lib/sing-box/dashboard`;
  the live config downloads them with the `rule-download` HTTP client (detour
  `Proxy`).
- The tracked `config.json` is a direct-only template with a placeholder API
  secret. Real upstreams, subscriptions, API secrets and credentials live only
  on the device.
- `sing-box-gateway.service` runs `/usr/local/sbin/sing-box-gateway.sh up` as
  root and uses `iptables-legacy`: it sets `ip_forward`, redirects LAN DNS
  (UDP/TCP 53) to `1053`, redirects other LAN TCP to `9797`, redirects LAN
  UDP/443 to Fastly `151.101.88.159` (X's `pbs`/`abs`/`ton.twimg.com` image
  hosts, which do not answer QUIC) to unused local UDP port `65534` so the
  kernel returns ICMP port-unreachable and clients fall back to TCP
  immediately, and masquerades out `wlan0` for both the WiFi and USB gadget
  subnets. Remaining IPv4 UDP (other than DNS and UDP/443 to that IP) is
  captured by the `tun` inbound via `auto_route` and follows the same route
  rules as TCP; this includes QUIC to other hosts. VLESS uses
  `packet_encoding: xudp`. ICMP and IPv6 UDP are not proxied. The phone is
  only the clients' IPv4 gateway: router-advertised IPv6 DNS (RDNSS) still
  reaches the router and returns poisoned Google/X answers, and direct IPv6
  traffic bypasses the proxy. Clients can keep IPv6 enabled for CN/direct
  traffic, but must use the phone for DNS (its IPv4 address, or its fixed
  link-local/global IPv6 address) instead of the router's RDNSS; flush stale
  client DNS caches afterwards. The selective `AAAA` rules in sing-box keep
  proxied names on the IPv4 proxy path while preserving CN/direct IPv6. If
  the router cannot advertise the phone as IPv6 DNS, set client DNS manually
  or disable only LAN IPv6 DNS/RDNSS rather than all IPv6. `auto_redirect`
  must stay off because it requires nftables (`CONFIG_TUN=y` and the unit's
  existing `CAP_NET_ADMIN` are enough for the TUN inbound). The kernel has no
  `ipt_REJECT` target; the `REDIRECT` to `65534` is the substitute for
  rejecting UDP/443 to that IP, because the TUN proxy cannot relay upstream
  ICMP port-unreachable for hosts that do not serve QUIC (which blackholes X
  app image requests).
- On this network `1.1.1.1:443` is unreachable directly: `dns-direct` uses
  AliDNS `223.5.5.5:53`, while Cloudflare DoH at `1.1.1.1` is routed through
  the `Proxy` outbound for `dns-proxy`. Keep `Ads_AWAvenue` out of DNS
  `reject` rules (its source rule contains `ip_cidr` and triggers the 1.14
  legacy address-filter warning); route rules still reject it.
- The old `mihomo.service` and `mihomo-gateway.service` units are now active
  again; the `sing-box` units/scripts/config above are disabled fallback.
  Never run both gateway scripts at once; the chains are named `SINGBOX_GW_*`
  and `MIHOMO_GW_*` respectively.

## Coding conventions

- Device scripts: POSIX `sh`, `set -eu`, no bashisms. Build scripts: `bash`
  with `set -euo pipefail`. Python: stdlib only, `argparse`, no dependencies.
- Keep files ASCII except where the existing content is not.
- Prefer small, focused edits; preserve the existing comment style and
  ordering in systemd units and configs.
- Sanity checks before committing:
  ```sh
  sh -n build-arch/rootfs/usr/local/sbin/*.sh
  bash -n build-arch/configure-rootfs.sh images/arch-headless/flash-userdata.sh
  python3 -m py_compile build-arch/assemble-userdata.py build-arch/sparse_tools.py
  git status --short
  ```
- Commit messages: short imperative subject, blank line, why-focused body.

## Definition of done

- The change is reflected both on the live device and in the tracked files
  (`build-nixos/` for the live NixOS system, `build-arch/rootfs/` for Arch).
- `git status --short` shows only intended changes, no images or secrets.
- `git grep` for `psk`, `PreSharedKey`, passwords, SSIDs, tokens and
  `/home/` finds nothing new.
- Network/gateway changes are verified on-device (`iw dev ... link`,
  `ip -4 addr`, `ip route`, a ping to the gateway and to the internet).
