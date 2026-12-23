{ pkgs, lib, ... }:
{
  system.stateVersion = "26.11";

  networking.hostName = "capricorn";
  time.timeZone = "Asia/Shanghai";
  i18n.defaultLocale = "zh_CN.UTF-8";
  i18n.extraLocaleSettings.LANGUAGE = "zh_CN:zh";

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

  # The phone has only 2.7 GiB RAM; use a disk swapfile for builds.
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

  # mihomo binds DNS on 0.0.0.0:53. Stop systemd-resolved from owning port 53
  # and point the system resolver at mihomo; NetworkManager leaves
  # /etc/resolv.conf unmanaged when resolvconf is disabled.
  services.resolved.enable = false;
  networking.resolvconf.enable = false;
  environment.etc."resolv.conf".text = ''
    nameserver 127.0.0.1
  '';
  boot.kernel.sysctl."net.ipv4.ip_forward" = 1;

  # Nix downloads go through the local mihomo mixed proxy; otherwise fake-ip
  # DNS makes foreign caches and GitHub sources unreachable from nix-daemon.
  systemd.services.nix-daemon.environment = {
    http_proxy = "http://127.0.0.1:7890";
    https_proxy = "http://127.0.0.1:7890";
    no_proxy = "localhost,127.0.0.1,::1,192.168.10.0/24,172.16.42.0/24";
  };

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

  # Headless TTY-only system. The display-controller and panel modules stay
  # loaded so screen-off can blank the panel and control the backlight.
  boot.kernelModules = [ "msm" "panel-jdi-fhd-r63452" ];
  hardware.graphics.enable = false;
  powerManagement.enable = true;
  services.pipewire = {
    enable = true;
    alsa.enable = true;
    pulse.enable = true;
  };
  users.users.mobile = {
    isNormalUser = true;
    extraGroups = [ "wheel" "networkmanager" "video" "audio" "render" "input" ];
    shell = pkgs.zsh;
  };
  programs.zsh = {
    enable = true;
    shellAliases = {
      update = "sudo nixos-rebuild switch --flake /etc/nixos#capricorn";
      c = "clear";
      f = "fastfetch";
      cf = "clear;fastfetch";
    };
  };
  programs.zsh.ohMyZsh = {
    enable = true;
    plugins = [ "git" "git-repo" ];
  };

  # Turn off the panel, backlight and fbcon after boot, like the Arch setup.
  systemd.services.screen-off = {
    description = "Turn off display for headless use";
    wantedBy = [ "multi-user.target" ];
    after = [ "systemd-vconsole-setup.service" ];
    before = [ "multi-user.target" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      ExecStart = "${pkgs.runtimeShell} ${./screen-off.sh}";
    };
  };

  # linux-dash-zh web dashboard. The upstream source is cloned and patched
  # for NixOS paths under /srv/linux-dash-zh; no credentials or auth exist in
  # upstream, so it is only started on the trusted LAN on port 8080.
  systemd.services.linux-dash = {
    description = "linux-dash-zh server monitoring dashboard";
    wantedBy = [ "multi-user.target" ];
    after = [ "network-online.target" ];
    wants = [ "network-online.target" ];
    path = with pkgs; [
      nodejs-slim
      bash
      coreutils
      findutils
      gawk
      gnugrep
      gnused
      procps
      iproute2
      util-linux
      nettools
      iputils
      lm_sensors
      perl
      pciutils
      usbutils
      lsof
      systemd
      which
    ];
    environment = {
      LINUX_DASH_SERVER_PORT = "8080";
    };
    serviceConfig = {
      Type = "simple";
      ExecStart = "${pkgs.nodejs-slim}/bin/node /srv/linux-dash-zh/server/index.js";
      WorkingDirectory = "/srv/linux-dash-zh";
      DynamicUser = true;
      Restart = "on-failure";
      RestartSec = 5;
      ProtectSystem = "strict";
      ProtectHome = true;
      PrivateTmp = true;
      NoNewPrivileges = true;
      AmbientCapabilities = [ "CAP_NET_RAW" ];
      CapabilityBoundingSet = [ "CAP_NET_RAW" ];
    };
  };

  systemd.tmpfiles.rules = [
    "d /etc/mihomo 0700 root root -"
    "d /etc/mihomo/etc 0700 root root -"
    "d /etc/mihomo/rules 0700 root root -"
    "d /etc/mihomo/proxies 0700 root root -"
    "d /etc/mihomo/webroot 0700 root root -"
  ];

  # mihomo proxy service and legacy-iptables LAN gateway. The live
  # /etc/mihomo/config.yaml contains private subscriptions and credentials and
  # is copied to the device separately (root:root 0600), never from git.
  systemd.services.mihomo = {
    description = "mihomo Meta";
    documentation = [ "https://wiki.metacubex.one" ];
    wantedBy = [ "multi-user.target" ];
    after = [ "network-online.target" "nss-lookup.target" ];
    wants = [ "network-online.target" ];
    serviceConfig = {
      Type = "simple";
      ExecStart = "${pkgs.mihomo}/bin/mihomo -d /etc/mihomo";
      Restart = "on-failure";
      RestartSec = 5;
      LimitNOFILE = 1048576;
    };
  };

  systemd.services.mihomo-gateway = {
    description = "mihomo LAN gateway (forwarding, NAT, transparent TCP/DNS redirect)";
    documentation = [ "file:${./mihomo-gateway.sh}" ];
    wantedBy = [ "multi-user.target" ];
    after = [ "network-online.target" "mihomo.service" "NetworkManager.service" "iwd.service" ];
    wants = [ "network-online.target" ];
    requires = [ "mihomo.service" ];
    path = with pkgs; [ iptables-legacy kmod procps ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      ExecStart = "${pkgs.runtimeShell} ${./mihomo-gateway.sh} up";
      ExecStop = "${pkgs.runtimeShell} ${./mihomo-gateway.sh} down";
    };
  };

  # Re-apply the gateway rules when an interface appears or goes away, since
  # iwd recreates wlan0 on restart and NetworkManager may connect it later.
  networking.networkmanager.dispatcherScripts = [
    {
      type = "basic";
      source = pkgs.writeShellScript "50-mihomo-gateway" ''
        case "''${2:-}" in
          up|down|dhcp4-change|pre-down)
            ${pkgs.systemd}/bin/systemctl try-restart mihomo-gateway.service >/dev/null 2>&1 || true
            ;;
        esac
      '';
    }
  ];

  nix.settings = {
    experimental-features = [ "nix-command" "flakes" ];
    # Kernel 6.19.5 on capricorn has no Landlock; disable the sandbox so
    # on-device nix builds keep working.
    sandbox = false;
    # NixOS always appends cache.nixos.org; override it because mihomo's
    # fake-ip DNS makes that foreign cache unreachable directly and local
    # derivations would otherwise hang waiting for a dead substituter.
    substituters = lib.mkForce [
      "https://mirrors.tuna.tsinghua.edu.cn/nix-channels/store"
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
    # Proxy service and legacy iptables tools.
    mihomo
    iptables-legacy
  ];
}
