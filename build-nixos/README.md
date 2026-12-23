# Headless NixOS for Xiaomi Mi 5s (`capricorn`)

This directory contains the headless NixOS userland that currently runs on
the phone, built around the existing postmarketOS boot chain on the untouched
`boot` partition. It replaces only the `userdata` partition, like the earlier
Arch setup in `build-arch/`: the inner GPT keeps `pmOS_boot` / `pmOS_root`,
and the root filesystem uses the same ext4 UUID so the existing initramfs can
mount it.

The live system is a headless TTY-only NixOS 26.11 install with
`screen-off.service`, the mihomo proxy/gateway, DeepSeek Harness web UI
(`dsh-web`, port 3080, with the mutable-profile QQ Bot plugin) and the
unauthenticated LAN-only linux-dash-zh dashboard on port 8080. The Arch
sing-box fallback, static WiFi profile and IPv6 DNS policy are not migrated;
WiFi profiles remain device-only.

## Design

- `boot.initrd.enable = false`. The pmOS initramfs still boots the prebuilt
  `6.19.5-msm8996-capricorn` kernel, mounts the inner `pmOS_root` partition and
  `switch_root`s to `/sbin/init`. The rootfs therefore only carries
  `/sbin/init -> /nix/var/nix/profiles/system/init`; NixOS stage 2 mounts the
  special filesystems, runs activation and starts systemd.
- `kernel.nix` packages the prebuilt kernel `Image`, matching module tree and
  kernel config as a NixOS kernel derivation. `aggregate-modules.nix` replaces
  `aggregateModules` because the prebuilt Arch module tree has no Nix-style
  `modules.cer`; it only collects the modules and runs `depmod`.
- `configuration.nix` enables OpenSSH, networkd with the `usb0` NCM gadget on
  `172.16.42.1/24`, NetworkManager with the iwd backend (WiFi profiles remain
  device-only), and includes `linux-firmware` uncompressed. Firmware
  recompression is disabled (`firmwareCompression = "none"`) and the rejected
  `regulatory.db` is omitted. It runs as a headless TTY-only system: no X11,
  Wayland, display manager or desktop environment is enabled, `hardware.graphics`
  is off, and the console `getty` on `tty1` is the only interactive login.
  The `msm` and panel modules stay loaded only so the panel and backlight
  sysfs nodes exist. `screen-off.service` runs `screen-off.sh` after
  `systemd-vconsole-setup.service` and before `multi-user.target`, unbinding
  fbcon and turning the backlight and framebuffer blanking off like the Arch
  setup. PipeWire remains enabled for audio and a 4 GiB `/swapfile` is added
  because the phone only has 2.7 GiB RAM. The system locale is Simplified
  Chinese (`zh_CN.UTF-8`).
- `mihomo` runs as `mihomo.service` with `-d /etc/mihomo`, and
  `mihomo-gateway.service` applies legacy-iptables LAN rules via
  `mihomo-gateway.sh` for `usb0` and any `wlan*` interface (re-applied by a
  NetworkManager dispatcher hook when interfaces come up or go away).
  `/etc/mihomo/config.yaml` is a device-only file copied from the
  workstation (`root:root` mode `0600`), never stored in the repository. Its
  DNS listener on `0.0.0.0:53` owns port 53: `systemd-resolved` is disabled,
  NetworkManager leaves `/etc/resolv.conf` unmanaged, and
  `/etc/resolv.conf` points at `127.0.0.1`. Because the config's fake-ip DNS
  shadows foreign names and makes `cache.nixos.org` unreachable directly,
  `nix.settings.substituters` is forced to the TUNA mirror, and
  `nix-daemon` uses the local mihomo mixed proxy for downloads.
- `linux-dash.service` runs the Chinese linux-dash-zh Node server from
  `/srv/linux-dash-zh` as a `DynamicUser` using `pkgs.nodejs-slim`, bound on
  port 8080 (`LINUX_DASH_SERVER_PORT`) and reachable at
  `http://<device-wifi-ip>:8080/`. Upstream has no authentication and its shell
  modules assume FHS paths (`/bin/bash`, `/usr/bin/awk`, ...), so the device
  clone is patched in place to use `/usr/bin/env` shebangs and PATH commands,
  and dependencies are installed under `/srv/linux-dash-zh/node_modules`.
  The service configuration lives in `configuration.nix`; the application
  source and `node_modules` stay device-only. Because the dashboard is
  unauthenticated, treat port 8080 as LAN-only.
- A `pmosCompat` activation script keeps `/etc/os-release` and `/etc/fstab` as
  relative symlinks into `/nix/store`; the pmOS initramfs reads them before
  NixOS activation and cannot resolve absolute `/etc/static` links.
- `capricorn-kernel.nix` is the self-contained module used by the on-device
  `/etc/nixos/` configuration. It wraps `kernel.nix` / `aggregate-modules.nix`
  and accepts an optional `kernelDir` module argument (default
  `/root/nix-build/kernel`) so a flake can pass the staged kernel as a path
  input.
- Credentials and WiFi profiles are not committed. A local, untracked NixOS
  module passed through `extraModules` can set the root password hash or SSH
  authorized keys for a test image. After first boot, join WiFi with `nmcli`
  over the USB network (the live profile is device-only).

## On-device `/etc/nixos` configuration

The phone runs its configuration from `/etc/nixos/configuration.nix`:

```
/etc/nixos/configuration.nix    # imports ./capricorn-kernel.nix + optional /root/nixos-local.nix
/etc/nixos/capricorn-kernel.nix # overlay + boot.kernelPackages
/etc/nixos/kernel.nix
/etc/nixos/aggregate-modules.nix
```

`configuration.nix` prepends the environment-specific imports:

```nix
{ pkgs, lib, ... }:
{
  imports = [
    ./capricorn-kernel.nix
  ] ++ lib.optional (builtins.pathExists ./nixos-local.nix) ./nixos-local.nix;
  ...
}
```

A device-local `flake.nix` can avoid `NIX_PATH` by using
`nixpkgs.url = "path:/root/nixos-src/nixpkgs"` and
`kernel = { url = "path:/root/nix-build/kernel"; flake = false; }`, passing
`specialArgs = { kernelDir = kernel; }` to `nixpkgs.lib.nixosSystem`, and
including `./configuration.nix`. Then
`nixos-rebuild switch --flake /etc/nixos#capricorn` works in pure evaluation
mode. Run it with `http_proxy`/`https_proxy` exported to
`http://127.0.0.1:7890` (and local/LAN hosts in `no_proxy`) because flake
evaluation fetches an input from GitHub and direct foreign access fails under
fake-ip DNS. Keep `flake.nix`, `flake.lock`, `dsh.nix`, `home.nix` and
`nixos-local.nix` device-local since their paths, inputs and credentials are
machine-specific.

A device-local `/etc/nixos/dsh.nix` can also enable the DeepSeek Harness
`dsh-web` service. The pinned deepseek-harness module's default package
composition calls the web preset with an unexpected `profiles` argument;
passing `specialArgs.dshWebPackage = deepseek-harness.legacyPackages.aarch64-linux.presets.web`
avoids the broken composition and uses the prebuilt preset package from the
deepseek-harness input's package set. To install runtime plugins and persist
plugin settings, replace only the profile definition with
`dshWebPackage.withProfiles { web = { bundles = b: with b; [ web-app ]; mode = "mutable"; }; };`
instead of pointing straight at the preset. The package environment needs
`HOME = "/var/lib/dsh/home"` and the local mihomo proxy variables so pnpm can
install plugins under the service's `DynamicUser` `StateDirectory`; the proxy
is required because direct foreign access fails under fake-ip DNS.
The device-local config also sets `listenAddress =
"<device-wifi-ip>"` (dsh rejects wildcard `0.0.0.0`), `openFirewall = true`,
`trustedHosts` for the LAN/IPv4/USB names, and
`--public-url http://<device-wifi-ip>:3080/` so other LAN devices can reach the
web UI with the token URL logged by `journalctl -u dsh-web`.

With a mutable profile, install plugins through a transient unit so the
command runs as the same `DynamicUser` ownership mapping as `dsh-web` (the
host cannot access `/var/lib/dsh/home` directly):

```sh
systemd-run --unit=dsh-plugin-install --wait --pipe --collect \
  -p DynamicUser=yes -p StateDirectory="dsh/home dsh/workspace" \
  -p ProtectSystem=strict -p ProtectHome=true \
  -p ReadWritePaths="/var/lib/dsh/home /var/lib/dsh/workspace" \
  --setenv=PATH=/run/current-system/sw/bin:/run/wrappers/bin \
  --setenv=HOME=/var/lib/dsh/home --setenv=DSH_HOME=/var/lib/dsh/home \
  --setenv=http_proxy=http://127.0.0.1:7890 \
  --setenv=https_proxy=http://127.0.0.1:7890 \
  -- /run/current-system/sw/bin/dsh plugin --profile nix-web \
  add @tencent-connect/dsh-qqbot@0.5.6
```

The plugin and its profile entries are stored under
`/var/lib/dsh/home/profiles/nix-web` and survive service restarts. QQ Bot
credentials are entered through the plugin's QR/manual binding flow (logged
by `journalctl -u dsh-web`) or written to the profile's `cordis.patch.yml`;
they remain device-only and must not be copied into the repository.

The rest matches `build-nixos/configuration.nix`; the tracked copy leaves the
imports out so `default.nix` can pass `kernelDir` and `extraModules` on the
host. On the phone, rebuild and activate with:

```sh
cd /root
NIX_PATH="nixpkgs=/root/nixos-src/nixpkgs:nixos-config=/etc/nixos/configuration.nix" \
  nixos-rebuild build
nix-env -p /nix/var/nix/profiles/system --set /root/result
/nix/var/nix/profiles/system/bin/switch-to-configuration switch
```

Do not run `nixos-rebuild switch` directly over the only SSH link; build first
and run the switch in the background so a restart of `sshd` cannot cut the
switch short. Local credentials live only in `/etc/nixos/nixos-local.nix`
(mode `0600`, untracked; `/root/nixos-local.nix` is kept as a symlink for
convenience) and are imported when present. They are never committed to the
repository.

## Building on the phone

The build was performed natively on the running aarch64 phone (Nix 2.36.1,
`aarch64-linux`), with nixpkgs unpacked at `/root/nixos-src/nixpkgs` and the
target kernel staged at `/root/nix-build/kernel`:

```
/root/nix-build/kernel/Image
/root/nix-build/kernel/kernel.config
/root/nix-build/kernel/modules/lib/modules/6.19.5-msm8996-capricorn
```

Build the system closure:

```sh
# On the phone, /root/nixos-config is a copy of this directory.
nix-build -I nixpkgs=/root/nixos-src/nixpkgs /root/nixos-config \
  --arg kernelDir /root/nix-build/kernel \
  -A config.system.build.toplevel -o /root/nixos-result
```

For local SSH access, create an untracked module, for example
`/root/nixos-local.nix`:

```nix
{ ... }:
{
  users.users.root.initialHashedPassword = "<SHA-512 crypt hash>";
  # or users.users.root.openssh.authorizedKeys.keys = [ "ssh-ed25519 ..." ];
}
```

and pass it at build time (never add it to the repository):

```sh
nix-build -I nixpkgs=/root/nixos-src/nixpkgs /root/nixos-config \
  --arg kernelDir /root/nix-build/kernel \
  --arg extraModules '[ /root/nixos-local.nix ]' \
  -A config.system.build.toplevel -o /root/nixos-result
```

Populate a chroot store with the closure and add the minimal rootfs bootstrap:

```sh
ROOT=/root/nixos-root
rm -rf "$ROOT" && mkdir -p "$ROOT"
nix copy --no-check-sigs --to "$ROOT" /root/nixos-result

SYS=$(basename "$(readlink -f /root/nixos-result)")
mkdir -p "$ROOT"/{boot,sbin,etc,root,tmp,var/tmp,proc,sys,dev,run,mnt,nix/var/nix/profiles}
chmod 1777 "$ROOT/tmp" "$ROOT/var/tmp"
chmod 700 "$ROOT/root"
nix-env --store "$ROOT" -p "$ROOT/nix/var/nix/profiles/system" \
  --set "/nix/store/$SYS"
ln -sfn /nix/var/nix/profiles/system/init "$ROOT/sbin/init"
touch "$ROOT/etc/NIXOS"

# The pmOS initramfs refuses to switch_root without /etc/os-release, and
# NixOS activation has not populated /etc yet at that point.
cat > "$ROOT/etc/os-release" <<'EOF'
NAME=NixOS
ID=nixos
PRETTY_NAME="NixOS 26.11 (Xantusia)"
EOF

# Present before activation so the initramfs does not try to discover and
# mount /boot itself; systemd will mount it from this fstab after activation.
cat > "$ROOT/etc/fstab" <<'EOF'
UUID=8eff3199-53fb-4625-93b4-4db4a54b893f / ext4 defaults 0 0
UUID=a427c803-5e72-40b8-8915-f956d0c0220a /boot ext2 nodev,nosuid,noexec 0 0
EOF
```

Transfer the rootfs to the host (for example as a `zstd`-compressed tar),
then create an 8 GiB ext4 image and assemble the sparse userdata image. Make
sure the boot-partition image actually contains the ext2 filesystem at offset
0 (check `blkid` reports UUID `a427c803-5e72-40b8-8915-f956d0c0220a`); a
`bootpart.bin` with leading zero bytes will not be found by the initramfs:

```sh
truncate -s 8G nixos-rootfs.img
fakeroot mke2fs -F -t ext4 -L pmOS_root \
  -U 8eff3199-53fb-4625-93b4-4db4a54b893f \
  -d nixos-root nixos-rootfs.img

blkid build-arch/bootpart-clean.img   # expect UUID=a427c803-...

python3 build-arch/assemble-userdata.py \
  --bootpart build-arch/bootpart-clean.img \
  --rootfs  nixos-rootfs.img \
  --raw     nixos-userdata.raw \
  --sparse  nixos-userdata.img
```

The sparse image caps zero runs at 64 MiB and uses DONT_CARE after the 8 GiB
`pmOS_root` partition, so it is about 3 GiB on disk while preserving the
existing first-boot partition-grow/resize2fs path.

## Verification status and limitations

Verified on hardware:

- The userdata image was flashed via fastboot and booted into NixOS 26.11
  (`26.11.3145.278fc0985ac9`) on the existing `6.19.5-msm8996-capricorn`
  kernel and pmOS initramfs.
- `/dev/loop0p2` is mounted at `/` (ext4) and `/dev/loop0p1` at `/boot`
  (ext2); `/sbin/init` resolves to the NixOS system profile and activation
  populated `/etc`.
- `sshd`, `systemd-networkd`, `NetworkManager` and `iwd` are active and
  enabled, with zero failed systemd units.
- USB NCM networking comes up as `usb0` with `172.16.42.1/24`; password SSH
  as root works with the build-time injected credential.
- The child GPT has `pmOS_boot` at LBA 2048 (480 MiB) and `pmOS_root` at LBA
  124928 (8 GiB), with valid primary and backup GPT headers.
- The system runs from `/etc/nixos/configuration.nix` (including
  `capricorn-kernel.nix`) as a headless TTY-only boot: `display-manager`,
  SDDM, Plasma Mobile, X11/Wayland and the volume-key daemon are removed,
  `getty@tty1.service` is active, and no graphical session processes run.
  The phone has a device-only WiFi profile, so SSH also works over WiFi.
- `screen-off.service` succeeds at boot and sets the backlight to `0`,
  framebuffer blank to `4`, and unbinds the fbcon vtconsole (`vtcon*/bind`
  for the frame buffer device goes to `0`) so console output cannot wake the
  panel.
- `mihomo` (`1.19.34`) passes `mihomo -t -d /etc/mihomo` with the
  device-only config copied from the workstation. `mihomo.service` and
  `mihomo-gateway.service` are active; listeners exist on ports 53 (TCP+UDP),
  7890, 9797 and 9090; `/etc/resolv.conf` is `nameserver 127.0.0.1`; and the
  `MIHOMO_GW_*` nat chains cover both `usb0` and `wlan0`. DNS on port 53
  answers (`www.baidu.com` returns CN addresses, `www.google.com` returns a
  fake-ip address) and the mixed proxy on `:7890` returns HTTP 200 for
  `http://www.baidu.com`. Proxy dial timeouts for foreign nodes depend on the
  upstream subscription in the device-local config.
- `dsh-web.service` is active on `<device-wifi-ip>:3080` (reachable at
  `http://<device-wifi-ip>:3080/` with the token URL from `journalctl -u
  dsh-web`) using the device-local `dsh.nix`/flake workaround above, together
  with `mihomo` and the other services; there are no failed units.
- `linux-dash.service` is active and enabled, listening on `*:8080`; `GET
  http://<device-wifi-ip>:8080/` returns the dashboard and `/server/?module=...`
  statistics endpoints execute under the service's `DynamicUser` with the
  NixOS-patched shell modules.

Not yet ported from Arch:

- The existing Arch sing-box fallback, static WiFi profile and IPv6 DNS
  policy are not yet in the NixOS configuration.
- NTP/time sync has not been configured yet. The build is done natively on
  the phone with `max-jobs = 1` and a 4 GiB swapfile.

Keep images, kernel binaries, local credential modules and generated
checksums out of git.
