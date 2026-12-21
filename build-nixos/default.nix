{
  kernelDir,
  system ? "aarch64-linux",
  nixpkgs ? <nixpkgs>,
  configuration ? ./configuration.nix,
  # Out-of-tree modules (e.g. local root password hash or SSH keys) are passed
  # at build time and never committed; see README.md.
  extraModules ? [ ],
}:
let
  pkgs = import nixpkgs {
    inherit system;
    overlays = [
      (final: prev: {
        # nixpkgs expects Nix-built kernels to carry per-module kmodigest
        # certificates (modules.cer), which the prebuilt Arch module tree does
        # not have. Aggregate the modules with depmod only.
        aggregateModules = modules: prev.callPackage ./aggregate-modules.nix { inherit modules; };
        # plasma-mobile 6.8.4 is not in the aarch64 binary cache and its
        # build is very slow on the phone. Skip QML cachegen and Waydroid,
        # and compile with lighter flags.
        kdePackages = prev.kdePackages.overrideScope (kfinal: kprev: {
          plasma-mobile = kprev.plasma-mobile.overrideAttrs (old: {
            cmakeFlags = (old.cmakeFlags or [ ]) ++ [ "-DQT_QML_NO_CACHEGEN=ON" ];
            # qmllint on the installed tree spuriously fails on the
            # kscreenosd QML import.
            dontQmlLint = true;
            NIX_CFLAGS_COMPILE = (old.NIX_CFLAGS_COMPILE or "") + " -O1 -g0";
            separateDebugInfo = false;
            postPatch = (old.postPatch or "") + ''
              substituteInPlace components/CMakeLists.txt \
                --replace-fail "add_subdirectory(waydroidintegrationplugin)" ""
            '';
          });
        });
      })
    ];
  };

  customKernel = import ./kernel.nix { inherit pkgs kernelDir; };
  kernelPackages = pkgs.linuxPackagesFor customKernel;
in
import (nixpkgs + "/nixos") {
  inherit system;
  configuration = {
    imports = [ configuration ] ++ extraModules;
    nixpkgs.pkgs = pkgs;
    boot.kernelPackages = kernelPackages;
  };
}
