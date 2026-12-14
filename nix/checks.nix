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
  # What the bash tests read.
  testSource = lib.fileset.toSource {
    root = ../.;
    fileset = lib.fileset.unions [
      ../scripts
      ../tests
      ./lock.sh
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
    "every locked image is for this Talos version" = lib.all (
      entry: (entry.talos or "none") == versions.talos
    ) (lib.attrValues lock.images);
    "images.nix validates" = !fails (image.imageList userImages);
    "every image of the real build is locked" = lib.all (ref: lock.images ? ${ref}) (
      image.imageList userImages
    );
    "every image of the test build is locked" = lib.all (ref: lock.images ? ${ref}) (
      image.imageList testImages
    );
    "an extension name is accepted" = !fails (image.validateExtension "siderolabs/util-linux-tools");
    "an extension of another owner is rejected" = fails (image.validateExtension "example/tools");
    "an extension without its owner is rejected" = fails (image.validateExtension "util-linux-tools");
    "an extension with a registry is rejected" = fails (
      image.validateExtension "ghcr.io/siderolabs/util-linux-tools"
    );
    "an extension with a tag is rejected" = fails (
      image.validateExtension "siderolabs/util-linux-tools:2.42.2"
    );
    "an extension missing from the lock stops the build" =
      fails (image.extensionFor "siderolabs/not-locked").drvPath;
    "different extensions are accepted" =
      !fails (
        image.validateExtensions [
          "siderolabs/a"
          "siderolabs/b"
        ]
      );
    "an extension listed twice is rejected" = fails (
      image.validateExtensions [
        "siderolabs/a"
        "siderolabs/b"
        "siderolabs/a"
      ]
    );
    "a bad name in the list is rejected" = fails (image.validateExtensions [ "example/tools" ]);
    "extensions.nix validates" = !fails (image.validateExtensions (import ../extensions.nix));
  };
  failed = lib.attrNames (lib.filterAttrs (_: ok: !ok) expectations);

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
          pkgs.cdrkit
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

  # The committed manifests and nix/lock.json are in step with their
  # sources. The image build depends on both as well.
  manifests = image.manifestsInStep;
  lock = image.lockInStep;

  # The profile the image is built from is still the imager's own `azure`
  # profile, apart from what is ours on purpose; see `imagerProfile` in
  # nix/image.nix.
  profile = image.profileInStep;

  # The image reference and extension name rules, and that both image lists
  # are fully locked.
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
        nixfmt --check ${../flake.nix} ${../images.nix} ${../extensions.nix} ${../tests/images.nix} \
          ${./.}/*.nix
        touch $out
      '';
}
