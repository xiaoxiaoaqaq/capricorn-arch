{ pkgs, lib, ... }:
{
  system.stateVersion = "26.11";

  networking.hostName = "capricorn";
  time.timeZone = "Asia/Shanghai";

  # The pmOS 6.2.0 initramfs on the untouched boot partition mounts the inner
  # root partition and switch_roots to /sbin/init, so stage 2 runs directly.
  boot.initrd.enable = false;
  boot.loader.grub.enable = false;
  boot.loader.systemd-boot.enable = false;
  hardware.deviceTree.enable = false;

  fileSystems."/" = {
    device = "/dev/disk/by-uuid/8eff3199-53fb-4625-93b4-4db4a54b893f";
    fsType = "ext4";
    options = [ "defaults" ];
  };
  fileSystems."/boot" = {
    device = "/dev/disk/by-uuid/a427c803-5e72-40b8-8915-f956d0c0220a";
    fsType = "ext2";
    options = [ "nodev" "nosuid" "noexec" ];
  };

  # linux-firmware already contains the ath10k WCN3990 and Adreno a630 blobs.
  # Compression is disabled so the phone does not have to zstd-recompress the
  # whole firmware collection; the 6.19.5 kernel loads uncompressed files.
  hardware.firmware = [ pkgs.linux-firmware ];
  hardware.firmwareCompression = "none";
  # The kernel rejects the regulatory.db from wireless-regdb; leave it out.
  hardware.wirelessRegulatoryDatabase = lib.mkForce false;

  networking.useDHCP = false;
  networking.useNetworkd = true;
  networking.networkmanager.enable = true;
  networking.networkmanager.wifi.backend = "iwd";
  networking.networkmanager.unmanaged = [
    "interface-name:usb0"
    "interface-name:dummy0"
  ];
  networking.wireless.iwd.enable = true;
  networking.firewall.enable = false;

  systemd.network.wait-online.enable = false;
  systemd.network.links."10-usb0" = {
    matchConfig.OriginalName = "usb0";
    linkConfig.Name = "usb0";
  };
  systemd.network.networks."20-usb0" = {
    matchConfig.Name = "usb0";
    networkConfig.ConfigureWithoutCarrier = true;
    addresses = [ { Address = "172.16.42.1/24"; } ];
  };

  services.openssh = {
    enable = true;
    settings = {
      PermitRootLogin = "yes";
      PasswordAuthentication = true;
      KbdInteractiveAuthentication = false;
    };
  };

  nix.settings = {
    experimental-features = [ "nix-command" "flakes" ];
    # Kernel 6.19.5 on capricorn has no Landlock; disable the sandbox so
    # on-device nix builds keep working.
    sandbox = false;
    substituters = [
      "https://mirrors.tuna.tsinghua.edu.cn/nix-channels/store"
      "https://cache.nixos.org/"
    ];
    max-jobs = 2;
    cores = 4;
  };

  documentation.enable = false;

  environment.systemPackages = with pkgs; [
    vim
    git
    curl
    wget
    htop
    tmux
    iproute2
    kmod
    usbutils
    pciutils
  ];
}
