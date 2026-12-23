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
