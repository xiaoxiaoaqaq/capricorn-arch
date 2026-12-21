{ pkgs, kernelDir, version ? "6.19.5", modDirVersion ? "6.19.5-msm8996-capricorn", pname ? "linux" }:
let
  inherit (pkgs) lib stdenvNoCC;

  configfile = kernelDir + "/kernel.config";
  parsedConfig = lib.listToAttrs (lib.concatMap (
    line:
    let
      m = builtins.match "(CONFIG_[^=]+)=([ym])" line;
    in
    if m == null then [ ] else [ { name = builtins.elemAt m 0; value = builtins.elemAt m 1; } ]
  ) (lib.splitString "\n" (builtins.readFile configfile)));

  config = rec {
    isSet = attr: parsedConfig ? "CONFIG_${attr}";
    getValue = attr: if isSet attr then parsedConfig."CONFIG_${attr}" else null;
    isYes = attr: getValue attr == "y";
    isNo = attr: getValue attr == "n";
    isModule = attr: getValue attr == "m";
    isEnabled = attr: isModule attr || isYes attr;
    isDisabled = attr: !(isSet attr) || isNo attr;
  } // parsedConfig;

  baseVersion = lib.head (lib.splitString "-rc" version);

  makeKernel =
    { kernelPatches ? [ ], features ? { }, randstructSeed ? "" }:
    stdenvNoCC.mkDerivation {
      pname = "${pname}-capricorn";
      inherit version;

      outputs = [ "out" "modules" "dev" ];

      dontUnpack = true;
      dontConfigure = true;
      dontBuild = true;
      dontFixup = true;

      buildCommand = ''
        mkdir -p "$out" "$modules/lib/modules" "$modules/etc/depmod.d" "$dev"
        install -m 0644 ${kernelDir}/Image "$out/Image"
        cp -a ${kernelDir}/modules/lib/modules/${modDirVersion} "$modules/lib/modules/"
        install -m 0644 ${configfile} "$out/config"
      '';

      passthru = {
        inherit
          version
          modDirVersion
          configfile
          config
          kernelPatches
          features
          ;
        target = "Image";
        buildDTBs = false;
        isZen = false;
        isLTS = false;
        withRust = false;
        inherit baseVersion;
        kernelOlder = lib.versionOlder baseVersion;
        kernelAtLeast = lib.versionAtLeast baseVersion;
        stdenv = pkgs.stdenv;
        moduleBuildDependencies = [ ];
        commonMakeFlags = [ ];
        installTargetFor = _target: "install";
      };

      meta = {
        description = "Prebuilt Linux ${version} for Xiaomi Mi 5s (capricorn)";
        license = lib.licenses.gpl2Only;
        platforms = [ "aarch64-linux" ];
      };
    };
in
lib.makeOverridable makeKernel { }
