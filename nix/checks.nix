# `nix flake check`: everything that can be checked without Azure and without
# downloading Terraform providers (`nix run .#test-tf` covers those).
{
  pkgs,
  lib,
  versions,
  lock,
  sources,
  manifests,
  image,
  userImages,
  testImages,
  vhdTest,
}:
let
  committedManifests = ../modules/talos-single-node/manifests;

  # What the bash tests read.
  testSource = lib.fileset.toSource {
    root = ../.;
    fileset = lib.fileset.unions [
      ../scripts
      ../tests
      ../versions.json
      ../modules/talos-single-node/patches
      ../modules/talos-single-node/manifests
    ];
  };

  # Evaluation-time expectations. `fails` is true if evaluating the value
  # stops with an error.
  fails = value: !(builtins.tryEval (builtins.deepSeq value value)).success;
  digest = lib.concatStrings (lib.genList (_: "a") 64);
  expectations = {
    "a tag is accepted" = !fails (image.validateRef "docker.io/library/nginx:1.29-alpine");
    "a registry port is accepted" = !fails (image.validateRef "registry.example.com:5000/app/web:1.0");
    "a digest is accepted" = !fails (image.validateRef "ghcr.io/example/app@sha256:${digest}");
    "a tag with a digest is accepted" =
      !fails (image.validateRef "quay.io/example/app:v1@sha256:${digest}");
    "no registry is rejected" = fails (image.validateRef "nginx:1.29");
    "a bare name with a tag is rejected" = fails (image.validateRef "busybox:1.37");
    "no tag is rejected" = fails (image.validateRef "docker.io/library/nginx");
    "a short digest is rejected" = fails (image.validateRef "docker.io/library/busybox@sha256:abc");
    "an image missing from the lock stops the build" =
      fails (image.imageCacheFor "registry.example.com/not/locked:1.0").drvPath;
    "images.nix validates" = !fails (image.imageList userImages);
    "every image of the real build is locked" = lib.all (ref: lock.images ? ${ref}) (
      image.imageList userImages
    );
    "every image of the test build is locked" = lib.all (ref: lock.images ? ${ref}) (
      image.imageList testImages
    );
  };
  failed = lib.attrNames (lib.filterAttrs (_: ok: !ok) expectations);

  wanted = lib.unique (
    lib.sort lib.lessThan (image.imageList userImages ++ image.imageList testImages)
  );
in
{
  # The bash tests of the scripts, the committed manifests and the machine
  # config patches.
  tests =
    pkgs.runCommand "talos-azure-base-tests"
      {
        nativeBuildInputs = [
          sources.talosctl
          pkgs.jq
          pkgs.qemu-utils
          pkgs.util-linux
          pkgs.e2fsprogs
          pkgs.gawk
          pkgs.diffutils
        ];
      }
      ''
        cp -r ${testSource} source
        chmod -R u+w source
        cd source
        patchShebangs scripts tests
        export HOME=$TMPDIR
        bash tests/run.sh
        touch $out
      '';

  # The manifests committed in the Terraform module are what nix/addons.nix
  # renders to.
  manifests = pkgs.runCommand "talos-azure-base-manifests-in-step" { } ''
    if ! diff -ru ${committedManifests} ${manifests}; then
      echo "modules/talos-single-node/manifests/ is out of date: run \`nix run .#render\` and commit" >&2
      exit 1
    fi
    touch $out
  '';

  # nix/lock.json lists the system and add-on images talosctl and the
  # manifests name, and locks the images of the two builds and nothing else.
  lock =
    pkgs.runCommand "talos-azure-base-lock-in-step"
      {
        nativeBuildInputs = [ pkgs.jq ];
        locked = builtins.toJSON {
          inherit (lock) lists;
          images = lib.attrNames lock.images;
        };
        inherit wanted;
        passAsFile = [ "locked" ];
      }
      ''
        stale() {
          echo "nix/lock.json is out of date ($1): run \`nix run .#lock\` and commit" >&2
          exit 1
        }
        diff <(jq -r '.lists.system[]' $lockedPath) ${image.imageLists}/system.txt || stale "system images"
        diff <(jq -r '.lists.addons[]' $lockedPath) ${image.imageLists}/addons.txt || stale "add-on images"
        diff <(jq -r '.images[]' $lockedPath | sort) <(printf '%s\n' $wanted | sort) || stale "locked images"
        touch $out
      '';

  # The image reference rules, and that both image lists are fully locked.
  image-refs =
    assert lib.assertMsg (
      failed == [ ]
    ) "image reference checks failed: ${lib.concatStringsSep "; " failed}";
    pkgs.runCommand "talos-azure-base-image-refs" { } "touch $out";

  # A whole image, built from tests/images.nix and checked.
  vhd-test = vhdTest;

  format =
    pkgs.runCommand "talos-azure-base-format"
      {
        nativeBuildInputs = [ pkgs.nixfmt ];
      }
      ''
        nixfmt --check ${../flake.nix} ${../images.nix} ${../tests/images.nix} ${./.}/*.nix
        touch $out
      '';
}
