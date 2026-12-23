{ pkgs, lib, kernelDir ? /root/nix-build/kernel, ... }:
let
  customKernel = import ./kernel.nix { inherit pkgs kernelDir; };
in
{
  nixpkgs.overlays = [
    (final: prev: {
      aggregateModules = modules: prev.callPackage ./aggregate-modules.nix { inherit modules; };
    })
  ];

  boot.kernelPackages = lib.mkForce (pkgs.linuxPackagesFor customKernel);
}
