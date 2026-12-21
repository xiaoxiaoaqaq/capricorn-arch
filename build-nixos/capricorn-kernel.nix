{ pkgs, lib, ... }:
let
  kernelDir = /root/nix-build/kernel;
  customKernel = import ./kernel.nix { inherit pkgs kernelDir; };
in
{
  nixpkgs.overlays = [
    (final: prev: {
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

  boot.kernelPackages = lib.mkForce (pkgs.linuxPackagesFor customKernel);
}
