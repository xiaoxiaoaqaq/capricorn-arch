{ lib, stdenvNoCC, kmod, modules, name ? "kernel-modules" }:
stdenvNoCC.mkDerivation {
  inherit name;

  dontUnpack = true;
  dontConfigure = true;
  dontBuild = true;
  dontFixup = true;

  buildCommand = ''
    set -e
    shopt -s extglob

    mkdir -p "$out/lib/modules" "$out/etc/depmod.d"

    ${lib.concatMapStringsSep "\n" (p: ''
      if [ -d "${p}/lib/modules" ]; then
        cp -a "${p}/lib/modules/." "$out/lib/modules/"
      fi
      if [ -d "${p}/etc/depmod.d" ]; then
        cp -a "${p}/etc/depmod.d/." "$out/etc/depmod.d/"
      fi
    '') modules}

    if [ -z "$(ls -A "$out/lib/modules")" ]; then
      echo "No modules found."
      exit 0
    fi

    kernelVersion=$(cd "$out/lib/modules" && ls -d *)
    if [ "$(echo "$kernelVersion" | wc -w)" != "1" ]; then
      echo "inconsistent kernel versions: $kernelVersion"
      exit 1
    fi

    echo "kernel version is $kernelVersion"

    chmod -R u+w "$out/lib/modules" "$out/etc"
    rm -f "$out/lib/modules/$kernelVersion"/modules.!(builtin*|order*|cer)
    ${kmod}/bin/depmod -b "$out" -C "$out/etc/depmod.d" -a "$kernelVersion"
  '';
}
