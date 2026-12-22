{
  description = "Talos Linux base image for Azure with pre-loaded container images";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.11";

  outputs =
    { self, nixpkgs }:
    let
      system = "x86_64-linux";
      pkgs = import nixpkgs {
        inherit system;
        # Terraform's licence is not a free one; nothing else unfree is used.
        config.allowUnfreePredicate = pkg: nixpkgs.lib.getName pkg == "terraform";
      };
      inherit (pkgs) lib;

      # What goes into the image and the cluster. Terraform reads
      # versions.json too, so the versions stay in JSON.
      versions = lib.importJSON ./versions.json;
      userImages = import ./images.nix;
      testImages = import ./tests/images.nix;
      # Each name checked, and none listed twice (see nix/image.nix). `image`
      # is given this list, but its checking function does not use it.
      extensions = image.validateExtensions (import ./extensions.nix);
      addons = import ./nix/addons.nix { inherit versions; };

      # Written by `nix run .#lock`. Without it only that command works.
      lock =
        if builtins.pathExists ./nix/lock.json then
          lib.importJSON ./nix/lock.json
        else
          {
            sources = { };
            lists = {
              system = [ ];
              addons = [ ];
            };
            images = { };
            extensions = { };
          };

      sources = import ./nix/sources.nix {
        inherit
          pkgs
          lib
          versions
          lock
          ;
      };
      manifests = import ./nix/manifests.nix {
        inherit
          pkgs
          lib
          sources
          addons
          ;
      };
      image = imageFor "amd64";
      imageFor =
        arch:
        import ./nix/image.nix {
          inherit arch;
          inherit
            pkgs
            lib
            versions
            lock
            sources
            manifests
            userImages
            testImages
            extensions
            ;
        };

      # What `nix run .#lock` has to resolve. It depends on nothing the lock
      # pins, so it still evaluates when the lock is out of date.
      lockSpec = pkgs.writeText "lock-spec.json" (
        builtins.toJSON {
          sources = sources.spec;
          imager = sources.imagerSpec;
          talos = versions.talos;
          images = map image.validateRef (userImages ++ testImages);
          # Each Talos release lists the extension builds made for it in the
          # file image-digests of this image.
          extensions = {
            index = "ghcr.io/siderolabs/extensions:${versions.talos}";
            names = extensions;
          };
        }
      );

      # The files the scripts need at run time, and nothing else, so an
      # unrelated change does not rebuild them.
      scripts = lib.fileset.toSource {
        root = ./.;
        fileset = lib.fileset.unions [
          ./scripts
          ./versions.json
        ];
      };

      app = name: description: runtimeInputs: text: {
        type = "app";
        program = lib.getExe (pkgs.writeShellApplication { inherit name runtimeInputs text; });
        meta = { inherit description; };
      };
      atRoot = ''
        [[ -f flake.nix && -d modules/talos-single-node ]] ||
          { echo "run this from the repository root" >&2; exit 1; }
      '';
    in
    {
      # CI passes either null for plain Talos or a verified Zarf cache directory.
      lib.ci =
        arch: input:
        import ./nix/ci.nix {
          image = imageFor arch;
          inherit
            pkgs
            lib
            input
            ;
        };

      packages.${system} = {
        # The image to publish: result/azure-amd64.vhd, result/images.txt and
        # result/extensions.txt.
        default = self.packages.${system}.vhd;
        vhd = image.vhd "base" userImages;
        # The same image compressed, as the imager writes it.
        image = image.diskImage "base" userImages;
        # The test build: the list in tests/images.nix instead of images.nix.
        vhd-test = image.vhd "test" testImages;
        inherit manifests;
        image-lists = image.imageLists;
        # Every download of the two builds; see nix/image.nix.
        inherit (image) downloads;
        inherit (sources) talosctl;
      };

      apps.${system} = {
        # See nix/lock.sh.
        lock =
          app "lock"
            "Bring nix/lock.json in step with images.nix, extensions.nix, versions.json and nix/addons.nix"
            [
              pkgs.jq
              pkgs.crane
              pkgs.gnutar
              pkgs.gnused
              pkgs.findutils
              pkgs.util-linux
            ]
            ''
              export LOCK_SPEC=${lockSpec}
              export FETCH_IMAGE=${./nix/fetch-image.sh}
              export FETCH_ROOTFS=${./nix/fetch-rootfs.sh}
              export FETCH_EXTENSION=${./nix/fetch-extension.sh}
              bash ${./nix/lock.sh} "$@"
              talosctl=$(nix build .#talosctl --no-link --print-out-paths)
              export PATH=$talosctl/bin:$PATH
              exec bash ${./nix/lock-arm64.sh}
            '';

        render = app "render" "Write the rendered add-on manifests into the Terraform module" [ ] ''
          ${atRoot}
          install -m 644 ${manifests}/*.yaml modules/talos-single-node/manifests/
          echo "wrote modules/talos-single-node/manifests/" >&2
        '';

        # nix run .#publish -- [--dry-run] VERSION
        # Builds the image if needed, then publishes it. `az` and `azcopy`
        # come from the environment (the dev shell has both). See
        # scripts/publish.sh.
        publish =
          app "publish" "Build the image and publish it to the Azure Compute Gallery"
            [
              pkgs.jq
              pkgs.util-linux
            ]
            ''
              exec bash ${scripts}/scripts/publish.sh \
                --vhd ${self.packages.${system}.vhd}/azure-amd64.vhd "$@"
            '';

        # The Terraform checks, with terraform and again with tofu. They
        # download providers, so they cannot be part of `nix flake check`.
        test-tf =
          app "test-tf" "Run the Terraform checks with terraform and with tofu"
            [
              pkgs.terraform
              pkgs.opentofu
            ]
            ''
              ${atRoot}
              exec bash ${scripts}/scripts/test-tf.sh
            '';

        # nix run .#vm -- up | down | reset | destroy | status | env
        # The image as a cluster in a local QEMU VM. The script builds the
        # image itself, and only for a new node, so `down` never waits for a
        # build. See scripts/vm.sh and docs/local-vm-test.md.
        vm =
          app "vm" "Run the built image as a single-node cluster in a local QEMU VM"
            [
              sources.talosctl
              pkgs.qemu_kvm
              pkgs.cdrkit
              pkgs.kubectl
              pkgs.jq
            ]
            ''
              ${atRoot}
              export VM_FIRMWARE=${pkgs.OVMF.fd}/FV
              # The extensions a new node must have, by the names
              # `talosctl get extensions` gives them: without `siderolabs/`.
              export VM_EXTENSIONS=${
                lib.escapeShellArg (lib.concatMapStringsSep " " (lib.removePrefix "siderolabs/") extensions)
              }
              exec bash ${scripts}/scripts/vm.sh "$@"
            '';

        # nix run .#azure-test -- ip | up | status | env | destroy
        # A one-off test node in Azure made with `az` alone, from the image
        # uploaded into a managed disk. `az` comes from the environment, as
        # for publish. See scripts/azure-test.sh.
        azure-test =
          app "azure-test" "Run the built image as a one-off test node in Azure"
            [
              sources.talosctl
              pkgs.kubectl
              pkgs.jq
              pkgs.curl
              pkgs.openssh
              pkgs.azure-storage-azcopy
            ]
            ''
              ${atRoot}
              exec bash ${scripts}/scripts/azure-test.sh "$@"
            '';
      };

      checks.${system} = import ./nix/checks.nix {
        inherit
          pkgs
          lib
          versions
          lock
          sources
          manifests
          image
          userImages
          testImages
          ;
        vhdTest = self.packages.${system}.vhd-test;
      };

      devShells.${system}.default = pkgs.mkShell {
        packages = [
          sources.talosctl
          pkgs.kubernetes-helm
          pkgs.kustomize
          pkgs.crane
          pkgs.jq
          pkgs.zstd
          pkgs.qemu-utils
          pkgs.util-linux
          pkgs.e2fsprogs
          pkgs.gawk
          pkgs.opentofu
          pkgs.terraform
          pkgs.azure-cli
          pkgs.azure-storage-azcopy
          pkgs.go-task
          pkgs.cdrkit
          pkgs.nixfmt
        ];
      };

      formatter.${system} = pkgs.nixfmt;
    };
}
