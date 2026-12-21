# The disk image: one download per container image, merged into the Talos
# image cache, and one per system extension, all handed to the Talos imager.
{
  pkgs,
  arch,
  lib,
  versions,
  lock,
  sources,
  manifests,
  userImages,
  testImages,
  extensions,
}:
let
  # A fully qualified image reference: a registry host, then a tag, a digest,
  # or both (`repo:tag@sha256:...`). The image cache looks images up this way.
  refPattern = "[a-z0-9.-]+\\.[a-z]{2,}(:[0-9]+)?/[^:@]+(:[^:@/]+(@sha256:[a-f0-9]{64})?|@sha256:[a-f0-9]{64})";

  # An official extension as Sidero Labs names it: `siderolabs/<name>`, with
  # no registry, tag or digest (the lock finds those).
  extensionPattern = "siderolabs/[a-z0-9]+([._-][a-z0-9]+)*";

  # Registry credentials for private images, if the machine provides them:
  # a Docker config.json in this directory, made visible to builds with the
  # Nix setting `extra-sandbox-paths`. See the README.
  registryAuth = "/etc/nix/talos-azure-base/registry-auth";

  hashFor = entry: if arch == "arm64" then entry.arm64Hash or (throw relock) else entry.hash;
  relock = "run `nix run .#lock` and commit the result";
in
rec {
  validateRef =
    ref:
    if builtins.match refPattern ref == null then
      throw "image reference needs a registry and a tag or digest: [${ref}]"
    else
      ref;

  validateExtension =
    name:
    if builtins.match extensionPattern name == null then
      throw "extension name must be siderolabs/<name>, as Sidero Labs writes it: [${name}]"
    else
      name;

  # The list of extensions.nix, each name checked. A name listed twice is
  # refused: the lock keys extensions by name, so it could never be in step.
  validateExtensions =
    names:
    let
      twice = lib.unique (lib.filter (name: lib.count (n: n == name) names > 1) names);
    in
    if twice != [ ] then
      throw "extensions.nix lists ${lib.concatMapStringsSep ", " (n: "[${n}]") twice} more than once"
    else
      map validateExtension names;

  # The Talos Kubernetes system images (minus flannel and kube-proxy, which
  # Cilium replaces) and every image the add-on manifests name. They are only
  # known once talosctl and the manifests are built, so `nix run .#lock`
  # copies them into the lock, and `nix flake check` compares the two.
  imageLists =
    pkgs.runCommand "talos-image-lists"
      {
        nativeBuildInputs = [ sources.talosctl ];
      }
      ''
        export HOME=$TMPDIR
        mkdir $out
        talosctl images k8s-bundle --k8s-version ${versions.kubernetes} \
          | grep -vE '/(flannel|kube-proxy):' | sort -u >$out/system.txt
        grep -hE '^\s*-?\s*image:' ${manifests}/*.yaml \
          | sed -E 's/.*image:\s*"?([^"]+)"?\s*$/\1/' | sort -u >$out/addons.txt
        test -s $out/system.txt
        test -s $out/addons.txt
      '';

  # imageList USER: every image to pre-load for the user list USER, sorted
  # and unique.
  imageList =
    user:
    lib.unique (
      lib.sort lib.lessThan (map validateRef (user ++ lock.lists.system ++ lock.lists.addons))
    );

  # One image, in the layout of the Talos image cache. Fixed-output: Nix
  # downloads it once and reuses it for as long as the lock entry stands.
  # talosctl writes the layout, so a download belongs to one Talos version:
  # the version is in its name, and the lock entry must be for it.
  imageCacheFor =
    ref:
    let
      entry = lock.images.${ref} or (throw "image [${ref}] is not in nix/lock.json; ${relock}");
      pullRef = if lib.hasInfix "@sha256:" ref then ref else "${ref}@${entry.digest}";
    in
    if (entry.talos or "none") != versions.talos then
      throw "image [${ref}] was locked with talosctl ${entry.talos or "none"}, versions.json has ${versions.talos}; ${relock}"
    else
      pkgs.runCommand (lib.strings.sanitizeDerivationName "image-${ref}-talos-${versions.talos}")
        {
          outputHashMode = "recursive";
          outputHashAlgo = "sha256";
          outputHash = hashFor entry;
          nativeBuildInputs = [
            sources.talosctl
            pkgs.jq
          ];
          SSL_CERT_FILE = "${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt";
          impureEnvVars = lib.fetchers.proxyImpureEnvVars;
        }
        ''
          export HOME=$TMPDIR
          auth=${registryAuth}/config.json
          if [ -r $auth ]; then
            if ! jq -e '((.credsStore // "") == "") and ((.credHelpers // {}) | length == 0)' $auth >/dev/null; then
              echo "$auth uses a credential helper (credsStore or credHelpers), or is not valid JSON." >&2
              echo "The build sandbox cannot run credential helpers: it needs plain \"auths\" entries." >&2
              exit 1
            fi
            export DOCKER_CONFIG=${registryAuth}
          fi
          bash ${./fetch-image.sh} ${lib.escapeShellArg pullRef} $out ${arch}
        '';

  # One system extension, as an OCI image layout the imager reads from a
  # local path. Fixed-output, pinned by the digest in the lock. The lock found
  # the extension in the list Sidero Labs publishes for one Talos version, so
  # its entry must be for this one. `ref` is the image it was downloaded from.
  extensionFor =
    name:
    let
      entry =
        lock.extensions.${validateExtension name}
        or (throw "extension [${name}] is not in nix/lock.json; ${relock}");
      ref = "${entry.image}@${entry.digest}";
    in
    if (entry.talos or "none") != versions.talos then
      throw "extension [${name}] was locked for Talos ${entry.talos or "none"}, versions.json has ${versions.talos}; ${relock}"
    else
      pkgs.runCommand (lib.strings.sanitizeDerivationName "extension-${entry.image}")
        {
          outputHashMode = "recursive";
          outputHashAlgo = "sha256";
          outputHash = hashFor entry;
          nativeBuildInputs = [ pkgs.crane ];
          SSL_CERT_FILE = "${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt";
          impureEnvVars = lib.fetchers.proxyImpureEnvVars;
          passthru = { inherit ref; };
        }
        ''
          export HOME=$TMPDIR
          bash ${./fetch-extension.sh} ${lib.escapeShellArg ref} $out ${arch}
        '';

  # The per-image caches merged and wrapped the way `talosctl images
  # cache-create` writes its "oci" layout, which is what the imager reads: an
  # OCI image whose single gzip layer is the merged tree.
  imageCache = name: refs: mergeCaches name (map imageCacheFor refs);
  mergeCaches =
    name: caches:
    pkgs.runCommand "talos-${name}-image-cache.oci"
      {
        nativeBuildInputs = [
          pkgs.jq
          pkgs.pigz
        ];
        inherit caches;
      }
      ''
        # A tree of links, so no image is copied before it is packed. Images
        # share layers; the first copy of a file wins.
        mkdir flat
        for cache in $caches; do
          cp -rs --no-clobber --no-preserve=mode $cache/. flat/
        done

        blobs=$out/blobs/sha256
        mkdir -p $blobs
        # put FILE: move FILE into the layout, print its digest.
        put() {
          local digest
          digest=$(sha256sum "$1" | cut -d' ' -f1)
          mv "$1" $blobs/$digest
          echo sha256:$digest
        }

        # --hard-dereference: a store that links identical files together
        # (auto-optimise-store) must not turn them into link entries.
        tar -C flat --dereference --hard-dereference --sort=name --owner=0 --group=0 --numeric-owner \
          --mtime=@0 --mode=u+rwX,go+rX,go-w -c blob manifests \
          | pigz -1 --no-name >$blobs/layer
        diff_id=sha256:$(pigz -dc $blobs/layer | sha256sum | cut -d' ' -f1)
        layer_size=$(stat -c %s $blobs/layer)
        layer=$(put $blobs/layer)

        jq -cn --arg diff_id "$diff_id" '{
          architecture: "", created: "1970-01-01T00:00:00Z",
          history: [{created: "0001-01-01T00:00:00Z"}], os: "",
          rootfs: {type: "layers", diff_ids: [$diff_id]}, config: {}
        }' >config.json
        config_size=$(stat -c %s config.json)
        config=$(put config.json)

        jq -cn --arg config "$config" --argjson config_size "$config_size" \
          --arg layer "$layer" --argjson layer_size "$layer_size" '{
          schemaVersion: 2, mediaType: "application/vnd.oci.image.manifest.v1+json",
          config: {mediaType: "application/vnd.oci.image.config.v1+json", size: $config_size, digest: $config},
          layers: [{mediaType: "application/vnd.oci.image.layer.v1.tar+gzip", size: $layer_size, digest: $layer}]
        }' >manifest.json
        manifest_size=$(stat -c %s manifest.json)
        manifest=$(put manifest.json)

        jq -n --arg manifest "$manifest" --argjson manifest_size "$manifest_size" '{
          schemaVersion: 2, mediaType: "application/vnd.oci.image.index.v1+json",
          manifests: [{
            mediaType: "application/vnd.oci.image.manifest.v1+json", size: $manifest_size, digest: $manifest,
            platform: {architecture: "${arch}", os: "linux"},
            artifactType: "application/vnd.oci.image.config.v1+json"
          }]
        }' >$out/index.json
        echo '{"imageLayoutVersion": "1.0.0"}' >$out/oci-layout
      '';

  # Each extension, and where the imager finds it.
  imagerExtensions = map (ext: {
    drv = extensionFor ext;
    path = "/extensions/${baseNameOf ext}";
  }) extensions;

  # The profile the imager builds the disk image from. It is a copy of the
  # `azure` profile that the Talos v1.14.7 imager printed after "profile
  # ready:" for `imager azure --arch amd64`. Only `version` and the
  # installer-base tag follow versions.json, so after a Talos bump it must be
  # compared with the new imager's again. The `profile` check
  # (`profileInStep`) does that, and fails on any difference except in the
  # fields that are ours on purpose:
  # - input.imageCache: the image cache, as a local file.
  # - input.systemExtensions: the extensions, as local files. The imager only
  #   takes local extensions from a profile, which it reads from stdin; JSON
  #   is YAML too.
  # diskSize is not copied as printed. The imager adds room for its boot
  # partitions to a profile's diskSize before printing it (8 GiB is printed as
  # 11736711168), so the printed value would make the disk about 3 GiB larger.
  # The check compares both profiles as printed, so it covers diskSize too.
  imagerProfile = {
    inherit arch;
    platform = "azure";
    secureboot = false;
    name = "Talos";
    version = versions.talos;
    input = {
      kernel.path = "/usr/install/${arch}/vmlinuz";
      initramfs.path = "/usr/install/${arch}/initramfs.xz";
      sdStub.path = "/usr/install/${arch}/systemd-stub.efi";
      sdBoot.path = "/usr/install/${arch}/systemd-boot.efi";
      baseInstaller.imageRef = "ghcr.io/siderolabs/installer-base:${versions.talos}";
      imageCache.ociPath = "/image-cache.oci";
      systemExtensions = map (ext: {
        imageRef = ext.drv.ref;
        ociPath = ext.path;
      }) imagerExtensions;
    };
    output = {
      kind = "image";
      imageOptions = {
        diskSize = 8 * 1024 * 1024 * 1024;
        diskFormat = "vhd";
        diskFormatOptions = "subformat=fixed,force_size";
        bootloader = if arch == "arm64" then "sd-boot" else "dual-boot";
      };
      outFormat = ".zst";
    };
  };

  # The compressed disk image, as the imager writes it, and the lists of the
  # images in its cache and of its extensions. The imager runs from its own
  # root filesystem inside a bubblewrap container: no root, no network, no
  # Docker.
  diskImage =
    name: user:
    let
      refs = imageList user;
      rootfs = sources.imagerRootfs;
      exts = imagerExtensions;
    in
    pkgs.runCommand "talos-azure-${name}-${versions.image_version}"
      {
        nativeBuildInputs = [ pkgs.bubblewrap ];
        images = lib.concatLines refs;
        extensions = lib.concatLines (map (ext: ext.drv.ref) exts);
        profile = builtins.toJSON imagerProfile;
        passAsFile = [
          "images"
          "extensions"
          "profile"
        ];
      }
      ''
        mkdir -p $out work
        bwrap --die-with-parent --clearenv \
          --ro-bind ${rootfs}/usr /usr --ro-bind ${rootfs}/etc /etc \
          --symlink usr/bin /bin --symlink usr/bin /sbin \
          --symlink usr/lib /lib --symlink usr/lib /lib64 \
          --dev /dev --proc /proc --bind $PWD/work /tmp --bind $out /out \
          --ro-bind ${imageCache name refs} /image-cache.oci \
          ${lib.concatMapStrings (ext: "--ro-bind ${ext.drv} ${ext.path} ") exts}\
          --setenv PATH /usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
          --setenv HOME /tmp --setenv TMPDIR /tmp --setenv VERSION ${versions.talos} \
          --chdir / \
          /usr/bin/imager - <$profilePath
        test -s $out/azure-amd64.vhd.zst
        cp $imagesPath $out/images.txt
        cp $extensionsPath $out/extensions.txt
      '';

  # nix/lock.json lists the system and add-on images that talosctl and the
  # manifests name today, and locks the images of the two builds and the
  # extensions of extensions.nix for this Talos version, and nothing else.
  # The lists in the lock are what a build uses, so a lock left behind by a
  # version bump must stop it.
  lockInStep =
    let
      wanted = lib.unique (lib.sort lib.lessThan (imageList userImages ++ imageList testImages));
    in
    pkgs.runCommand "talos-azure-base-lock-in-step"
      {
        nativeBuildInputs = [ pkgs.jq ];
        locked = builtins.toJSON {
          inherit (lock) lists;
          images = lib.attrNames lock.images;
          arm64 = builtins.all (entry: entry ? arm64Hash) (
            map (ref: lock.images.${ref} or { }) (imageList [ ]) ++ lib.attrValues lock.extensions
          );
          extensions = lock.extensions or { };
        };
        wanted = lib.concatLines wanted;
        wantedExtensions = lib.concatLines extensions;
        passAsFile = [
          "locked"
          "wanted"
          "wantedExtensions"
        ];
      }
      ''
        stale() {
          echo "nix/lock.json is out of date ($1): run \`nix run .#lock\` and commit" >&2
          exit 1
        }
        jq -e '.arm64' $lockedPath >/dev/null || stale "ARM64 images or extensions"
        diff <(jq -r '.lists.system[]' $lockedPath) ${imageLists}/system.txt || stale "system images"
        diff <(jq -r '.lists.addons[]' $lockedPath) ${imageLists}/addons.txt || stale "add-on images"
        diff <(jq -r '.images[]' $lockedPath | sort) <(sort $wantedPath) || stale "locked images"
        diff <(jq -r '.extensions | keys[]' $lockedPath | sort) <(sort $wantedExtensionsPath) ||
          stale "extensions"
        jq -e --arg talos ${versions.talos} 'all(.extensions[]; .talos == $talos)' $lockedPath >/dev/null ||
          stale "extensions locked for another Talos version"
        touch $out
      '';

  # The manifests committed in the Terraform module are what nix/addons.nix
  # renders to, so the module deploys exactly the add-on images in the cache.
  manifestsInStep = pkgs.runCommand "talos-azure-base-manifests-in-step" { } ''
    if ! diff -ru ${../modules/talos-single-node/manifests} ${manifests}; then
      echo "modules/talos-single-node/manifests/ is out of date: run \`nix run .#render\` and commit" >&2
      exit 1
    fi
    touch $out
  '';

  # `imagerProfile` is still the imager's own `azure` profile, apart from the
  # fields that are ours on purpose. The imager prints the profile it has
  # resolved before it reads any input, so with /usr/install, which holds the
  # inputs, hidden, it stops right after printing, in well under a second.
  # Both profiles are compared as the imager prints them.
  profileInStep =
    pkgs.runCommand "talos-azure-base-profile-in-step"
      {
        nativeBuildInputs = [
          pkgs.bubblewrap
          pkgs.yq-go
        ];
        profile = builtins.toJSON imagerProfile;
        passAsFile = [ "profile" ];
      }
      ''
        # printed NAME ARG...: the profile the imager prints for ARG..., less
        # the fields that are ours on purpose, into NAME.yaml.
        printed() {
          local name=$1
          shift
          bwrap --die-with-parent --clearenv \
            --ro-bind ${sources.imagerRootfs}/usr /usr --ro-bind ${sources.imagerRootfs}/etc /etc \
            --tmpfs /usr/install \
            --symlink usr/bin /bin --symlink usr/bin /sbin \
            --symlink usr/lib /lib --symlink usr/lib /lib64 \
            --dev /dev --proc /proc --tmpfs /tmp \
            --setenv PATH /usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
            --setenv HOME /tmp --setenv TMPDIR /tmp \
            --chdir / \
            /usr/bin/imager "$@" >$name.log 2>&1 || true
          # The profile is YAML: top-level keys, then indented lines. The
          # imager's next message ends it.
          awk '/^profile ready:$/ { on = 1; next }
            on && /^([A-Za-z]+:| )/ { print; next }
            on { exit }' $name.log >$name.printed
          if [ ! -s $name.printed ]; then
            echo "the imager printed no profile for [$*]:" >&2
            cat $name.log >&2
            exit 1
          fi
          yq 'del(.input.imageCache, .input.systemExtensions)' $name.printed >$name.yaml
        }
        printed imager azure --arch amd64
        printed ours - <$profilePath
        if ! diff -u imager.yaml ours.yaml >&2; then
          echo "nix/image.nix: imagerProfile is no longer the Talos ${versions.talos} imager's own azure profile" >&2
          echo "(- the imager's, + ours, both as the imager prints them; diskSize includes its boot partitions)." >&2
          echo "Bring imagerProfile in step, or, if a difference is meant, add the field to those this check leaves out." >&2
          exit 1
        fi
        touch $out
      '';

  # The VHD Azure takes: decompressed (sparse on disk) and checked, both its
  # format and that its image cache holds exactly what was downloaded. It is
  # only built from a lock and committed manifests that are in step.
  vhd =
    name: user:
    let
      image = diskImage name user;
      caches = map imageCacheFor (imageList user);
    in
    pkgs.runCommand "talos-azure-${name}-vhd-${versions.image_version}"
      {
        nativeBuildInputs = [
          pkgs.zstd
          pkgs.jq
          pkgs.util-linux
          pkgs.e2fsprogs
        ];
        inherit caches;
        inStep = [
          lockInStep
          manifestsInStep
        ];
      }
      ''
        mkdir $out
        zstd -d -q --sparse ${image}/azure-amd64.vhd.zst -o $out/azure-amd64.vhd
        cache=$(bash ${../scripts/check-vhd.sh} $out/azure-amd64.vhd)
        files=$(bash ${../scripts/check-image-cache.sh} $out/azure-amd64.vhd $caches)
        cp ${image}/images.txt $out/images.txt
        cp ${image}/extensions.txt $out/extensions.txt
        virtual=$((($(stat -c %s $out/azure-amd64.vhd) - 512) / 1048576))
        echo "virtual size $virtual MiB, IMAGECACHE $((cache / 1048576)) MiB:" \
          "$(wc -l <$out/images.txt) images, $files files"
      '';

  # Everything the two builds download, in one place. `nix run .#lock` links
  # it from _out/downloads, which keeps `nix store gc` from deleting it.
  downloads = pkgs.linkFarm "talos-azure-base-downloads" (
    [
      {
        name = "imager-rootfs";
        path = sources.imagerRootfs;
      }
    ]
    ++ map (ref: {
      name = lib.strings.sanitizeDerivationName ref;
      path = imageCacheFor ref;
    }) (lib.unique (imageList userImages ++ imageList testImages))
    ++ map (ext: {
      name = lib.strings.sanitizeDerivationName "extension-${ext}";
      path = extensionFor ext;
    }) extensions
  );
}
