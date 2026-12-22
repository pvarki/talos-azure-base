# Prepare the profile and inputs for the pinned imager running in Docker.
{
  pkgs,
  lib,
  image,
  input,
}:
let
  cached = input != null;
  workloads = lib.importJSON (input + "/images.json");
  refs = image.imageList workloads;
  caches = (map image.imageCacheFor (lib.subtractLists workloads refs)) ++ [
    (builtins.path {
      name = "zarf-cache";
      path = input + "/cache";
    })
  ];
  azure = image.imagerProfile;
  profile =
    azure
    // lib.optionalAttrs (!cached) {
      input = builtins.removeAttrs azure.input [ "imageCache" ];
    };
  raw = profile // {
    output = profile.output // {
      outFormat = "raw";
    };
  };
  tools = with pkgs; [
    bash
    coreutils
    diffutils
    e2fsprogs
    findutils
    gnused
    jq
    util-linux
  ];
in
pkgs.writeShellScript "talos-ci" ''
  set -euo pipefail
  export PATH=${lib.makeBinPath tools}:$PATH
  if [[ "$1" == prepare ]]; then
    test -f ${image.lockInStep}
    test -f ${image.manifestsInStep}
    cp ${pkgs.writeText "azure.json" (builtins.toJSON profile)} /inputs/azure.json
    cp ${pkgs.writeText "raw.json" (builtins.toJSON raw)} /inputs/raw.json
    ${lib.optionalString cached ''
      cp -R ${image.mergeCaches "zarf" caches} /inputs/image-cache.oci
    ''}
    mkdir /inputs/extensions
    ${lib.concatMapStringsSep "\n" (
      ext: "cp -R ${ext.drv} /inputs${ext.path}"
    ) image.imagerExtensions}
  else
    [[ "$1" == check ]]
    vhd=/out/azure-${profile.arch}.vhd
    ${
      if cached then
        ''
          cache=$(bash ${../scripts/check-vhd.sh} "$vhd")
          files=$(bash ${../scripts/check-image-cache.sh} "$vhd" ${lib.concatStringsSep " " (map toString caches)})
          echo "IMAGECACHE $cache bytes, $files files, ${toString (builtins.length refs)} images"
        ''
      else
        ''
          bash ${../scripts/check-vhd.sh} --plain "$vhd"
          echo "Plain Talos VHD without IMAGECACHE"
        ''
    }
  fi
''
