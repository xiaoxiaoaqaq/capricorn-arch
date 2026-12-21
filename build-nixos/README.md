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
  `regulatory.db` is omitted.
- Credentials and WiFi profiles are not committed. A local, untracked NixOS
  module passed through `extraModules` can set the root password hash or SSH
  authorized keys for a test image. After first boot, join WiFi with `nmcli`
  over the USB network.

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
mkdir -p "$ROOT"/{sbin,etc,root,tmp,var/tmp,proc,sys,dev,run,mnt,nix/var/nix/profiles}
chmod 1777 "$ROOT/tmp" "$ROOT/var/tmp"
chmod 700 "$ROOT/root"
nix-env --store "$ROOT" -p "$ROOT/nix/var/nix/profiles/system" \
  --set "/nix/store/$SYS"
ln -sfn /nix/var/nix/profiles/system/init "$ROOT/sbin/init"
touch "$ROOT/etc/NIXOS"
```

Transfer the rootfs to the host (for example as a `zstd`-compressed tar),
then create an 8 GiB ext4 image and assemble the sparse userdata image:

```sh
truncate -s 8G nixos-rootfs.img
fakeroot mke2fs -F -t ext4 -L pmOS_root \
  -U 8eff3199-53fb-4625-93b4-4db4a54b893f \
  -d nixos-root nixos-rootfs.img

python3 build-arch/assemble-userdata.py \
  --bootpart build-arch/bootpart.bin \
  --rootfs  nixos-rootfs.img \
  --raw     nixos-userdata.raw \
  --sparse  nixos-userdata.img
```

The sparse image caps zero runs at 64 MiB and uses DONT_CARE after the 8 GiB
`pmOS_root` partition, so it is about 3 GiB on disk while preserving the
existing first-boot partition-grow/resize2fs path.

## Verification status and limitations

Verified without flashing:

- NixOS evaluation and toplevel build on the phone completed.
- The generated ext4 image has UUID `8eff3199-53fb-4625-93b4-4db4a54b893f`,
  label `pmOS_root`, root-owned store paths and the expected
  `/sbin/init`/profile symlinks.
- The child GPT has `pmOS_boot` at LBA 2048 (480 MiB) and `pmOS_root` at LBA
  124928 (8 GiB), with valid primary and backup GPT headers.
- A locally injected root password hash is present in the generated
  `users-groups.json`; it is not stored in this repository.

Not yet verified on hardware:

- The phone still runs Arch; flashing `userdata` has not been tested.
- The existing Arch mihomo/sing-box services, static WiFi profile, IPv6 DNS
  policy and panel-off units are not yet ported to NixOS.
- A first boot must be observed over USB or console before the image can be
  considered a replacement for the Arch userdata image.

Keep images, kernel binaries, local credential modules and generated
checksums out of git.
