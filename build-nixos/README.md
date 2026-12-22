# Experimental NixOS image for Xiaomi Mi 5s (`capricorn`)

This directory builds a headless NixOS userland around the existing
postmarketOS boot chain on the phone's untouched `boot` partition. It follows
the Arch setup in `build-arch/`: only the `userdata` partition is replaced,
its inner GPT keeps `pmOS_boot` / `pmOS_root`, and the root filesystem uses
the same ext4 UUID so the existing initramfs can mount it.

The current build is an initial bring-up image, not a full replacement for
the Arch proxy/gateway setup. Mihomo/sing-box and the WiFi profiles are not
yet migrated.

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
  `regulatory.db` is omitted. It also enables the KDE Plasma Mobile session
  (Plasma 6 + SDDM on Wayland, autologin as `mobile`), loads the `msm` and
  panel modules, enables PipeWire, and adds a 4 GiB `/swapfile` because the
  phone only has 2.7 GiB RAM. `services.speechd.enable = false` avoids pulling
  the uncached `espeak-ng` / `mbrola-voices` voice data through
  `graphical-desktop.nix`. The system packages include `bluez-qt` because
  plasma-mobile's QML imports `org.kde.bluezqt`. A `systemd.tmpfiles` rule
  links the `plasma-keyboard` desktop entry at
  `/usr/share/applications/org.kde.plasma.keyboard.desktop` because
  plasma-mobile hardcodes that path for KWin's virtual keyboard, while NixOS
  installs applications under `/run/current-system/sw/share`. The system
  locale and KDE UI language are Simplified Chinese (`zh_CN.UTF-8`), while
  `/etc/xdg/plasmakeyboardrc` enables both `en_US` and `zh_CN` keyboard
  layouts so the on-screen keyboard's language key can switch between them.
- Volume keys act like the power key while the screen is locked. KWin's DPMS
  input filter ignores volume keys while the display is off, and Plasma
  Mobile's lockscreen has no volume-key power mapping. `volume-power.py`
  (`capricorn-volume-power.service`, with `hardware.uinput.enable = true`)
  grabs the `pm8941_resin` and `gpio-keys` evdev devices and re-emits their
  events through a uinput keyboard. While the kscreenlocker greeter
  (`.kscreenlocker_greet-wrapped` on NixOS) is running, volume presses are
  replaced by `KEY_POWER` taps, reusing KWin/PowerDevil's normal power-key
  behavior (turn the locked screen off, wake it when off, stay locked). When
  unlocked, events are forwarded unchanged so volume control still works.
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
- A `pmosCompat` activation script keeps `/etc/os-release` and `/etc/fstab` as
  relative symlinks into `/nix/store`; the pmOS initramfs reads them before
  NixOS activation and cannot resolve absolute `/etc/static` links.
- `capricorn-kernel.nix` is the self-contained module used by the on-device
  `/etc/nixos/` configuration. It wraps `kernel.nix` / `aggregate-modules.nix`
  and carries the same `plasma-mobile` overlay as `default.nix` (skip QML
  cachegen, Waydroid, debug info and qmllint; compile with `-O1 -g0`). It
  accepts an optional `kernelDir` module argument (default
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
mode. Keep `flake.nix`, `flake.lock`, `dsh.nix` and `nixos-local.nix`
device-local since their paths, inputs and credentials are machine-specific.

A device-local `/etc/nixos/dsh.nix` can also enable the DeepSeek Harness
`dsh-web` service. The pinned deepseek-harness module's default package
composition calls the web preset with an unexpected `profiles` argument;
passing `specialArgs.dshWebPackage = deepseek-harness.legacyPackages.aarch64-linux.presets.web`
and setting `services.dsh.package = dshWebPackage` avoids the broken
composition and uses the prebuilt preset package from the deepseek-harness
input's package set. The device-local config also sets `listenAddress =
"192.168.10.52"` (dsh rejects wildcard `0.0.0.0`), `openFirewall = true`,
`trustedHosts` for the LAN/IPv4/USB names, and
`--public-url http://192.168.10.52:3080/` so other LAN devices can reach the
web UI with the token URL logged by `journalctl -u dsh-web`.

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
  `capricorn-kernel.nix`) and boots into SDDM on Wayland with autologin into
  Plasma Mobile 6.8.4 as user `mobile`; `kwin_wayland`, `plasmashell`,
  `ksmserver` and the Plasma Mobile services stay running. The phone has a
  device-only WiFi profile, so SSH also works over WiFi.
- The volume-key daemon is active and grabs `pm8941_resin` (`KEY_VOLUMEDOWN`)
  and `gpio-keys` (`KEY_VOLUMEUP`, `KEY_HOME`). While locked, volume up turned
  the display off and volume down woke the locked display; after unlocking,
  volume down still changed the PipeWire sink volume without toggling the
  display.
- `mihomo` (`1.19.34`) passes `mihomo -t -d /etc/mihomo` with the
  device-only config copied from the workstation. `mihomo.service` and
  `mihomo-gateway.service` are active; listeners exist on ports 53 (TCP+UDP),
  7890, 9797 and 9090; `/etc/resolv.conf` is `nameserver 127.0.0.1`; and the
  `MIHOMO_GW_*` nat chains cover both `usb0` and `wlan0`. DNS on port 53
  answers (`www.baidu.com` returns CN addresses, `www.google.com` returns a
  fake-ip address) and the mixed proxy on `:7890` returns HTTP 200 for
  `http://www.baidu.com`. Proxy dial timeouts for foreign nodes depend on the
  upstream subscription in the device-local config.
- `dsh-web.service` is active on `192.168.10.52:3080` (reachable at
  `http://192.168.10.52:3080/` with the token URL from `journalctl -u
  dsh-web`) using the device-local `dsh.nix`/flake workaround above, together
  with `mihomo` and the other services; there are no failed units.

Not yet ported from Arch:

- The existing Arch sing-box fallback, static WiFi profile, IPv6 DNS policy
  and panel-off units are not yet in the NixOS configuration.
- NTP/time sync has not been configured yet. The build is done natively on
  the phone with `max-jobs = 1` and a 4 GiB swapfile; plasma-mobile 6.8.4 is
  not in the aarch64 binary cache and takes about an hour to compile there.

Keep images, kernel binaries, local credential modules and generated
checksums out of git.
