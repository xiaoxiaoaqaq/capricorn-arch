{ pkgs, lib, ... }:
{
  system.stateVersion = "26.11";

  networking.hostName = "capricorn";
  time.timeZone = "Asia/Shanghai";
  i18n.defaultLocale = "zh_CN.UTF-8";
  i18n.extraLocaleSettings.LANGUAGE = "zh_CN:zh";

  # plasma-keyboard defaults to the system locale only when enabledLocales is
  # empty, which leaves no way to switch out of Pinyin. Enable both layouts.
  environment.etc."xdg/plasmakeyboardrc".text = ''
    [General]
    enabledLocales=en_US,zh_CN
  '';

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

  # The phone has only 2.7 GiB RAM; use a disk swapfile for Plasma and builds.
  swapDevices = [ { device = "/swapfile"; size = 4096; } ];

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

  # The postmarketOS initramfs checks /etc/os-release and /etc/fstab before
  # NixOS activation. NixOS normally makes these absolute symlinks through
  # /etc/static, which do not resolve from the initramfs root; keep relative
  # symlinks to the final store files so both environments can resolve them.
  system.activationScripts.pmosCompat = {
    deps = [ "etc" ];
    text = ''
      for f in os-release fstab; do
        path="/etc/$f"
        if [ -L "$path" ]; then
          target="$(readlink -f "$path")"
          case "$target" in
            /nix/store/*)
              rm -f "$path"
              ln -s "../''${target#/}" "$path"
              ;;
          esac
        fi
      done
    '';
  };

  # KDE Plasma Mobile graphical session.
  boot.kernelModules = [ "msm" "panel-jdi-fhd-r63452" ];
  # The volume-key daemon injects KEY_POWER through /dev/uinput.
  hardware.uinput.enable = true;
  hardware.graphics.enable = true;
  services.xserver.enable = true;
  services.desktopManager.plasma6.enable = true;
  services.orca.enable = false;
  # graphical-desktop.nix pulls in speech-dispatcher (and its uncached
  # espeak-ng/mbrola-voices voice data); nothing here needs TTS.
  services.speechd.enable = false;
  services.displayManager.sddm.enable = true;
  services.displayManager.sessionPackages = lib.mkForce [
    pkgs.kdePackages.plasma-workspace.sessions
    pkgs.kdePackages.plasma-mobile
  ];
  services.displayManager.defaultSession = "plasma-mobile";
  services.displayManager.autoLogin = {
    enable = true;
    user = "mobile";
  };
  powerManagement.enable = true;
  services.pipewire = {
    enable = true;
    alsa.enable = true;
    pulse.enable = true;
  };
  users.users.mobile = {
    isNormalUser = true;
    extraGroups = [ "wheel" "networkmanager" "video" "audio" "render" "input" ];
  };
  users.users.xxw = {
    isNormalUser = true;
    extraGroups = [ "wheel" ];
  };

  # plasma-mobile's input method setting hardcodes
  # /usr/share/applications/org.kde.plasma.keyboard.desktop. NixOS installs
  # applications under /run/current-system/sw/share, so link the keyboard
  # desktop entry at the path KWin expects to discover it.
  systemd.tmpfiles.rules = [
    "d /usr/share/applications 0755 root root -"
    "L+ /usr/share/applications/org.kde.plasma.keyboard.desktop - - - - ${pkgs.kdePackages.plasma-keyboard}/share/applications/org.kde.plasma.keyboard.desktop"
  ];

  # KWin ignores media/volume keys while the screen is off, and Plasma Mobile's
  # lockscreen does not map them to the power button. Proxy the volume keys
  # through uinput and turn them into KEY_POWER while the lockscreen greeter is
  # running, reusing KWin/PowerDevil's built-in power-key behavior.
  systemd.services.capricorn-volume-power = {
    description = "Use volume keys as power key while the screen is locked";
    wantedBy = [ "multi-user.target" ];
    after = [ "systemd-udevd.service" ];
    serviceConfig = {
      ExecStart = "${pkgs.python3Minimal}/bin/python3 ${./volume-power.py}";
      Restart = "always";
      RestartSec = 1;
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
    max-jobs = 1;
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
    # Plasma Mobile shell and core mobile applications.
    kdePackages.plasma-mobile
    # plasma-mobile's QML imports org.kde.bluezqt, which is not on the
    # default QML import path unless linked into the system environment.
    kdePackages.bluez-qt
    kdePackages.plasma-phonebook
    kdePackages.plasma-dialer
    kdePackages.plasma-settings
    kdePackages.plasma-pass
    kdePackages.qmlkonsole
    kdePackages.spacebar
    kdePackages.kclock
    kdePackages.kweather
  ];
}
