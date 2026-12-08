# The disk image: one download per container image, merged into the Talos
# image cache and handed to the Talos imager.
{
  pkgs,
  lib,
  versions,
  lock,
  sources,
  manifests,
}:
let
  # A fully qualified image reference: a registry host, then a tag, a digest,
  # or both (`repo:tag@sha256:...`). The image cache looks images up this way.
  refPattern = "[a-z0-9.-]+\\.[a-z]{2,}(:[0-9]+)?/[^:@]+(:[^:@/]+(@sha256:[a-f0-9]{64})?|@sha256:[a-f0-9]{64})";

  # Registry credentials for private images, if the machine provides them:
  # a Docker config.json in this directory, made visible to builds with the
  # Nix setting `extra-sandbox-paths`. See the README.
  registryAuth = "/etc/nix/talos-azure-base/registry-auth";
in
rec {
  validateRef =
    ref:
    if builtins.match refPattern ref == null then
      throw "image reference needs a registry and a tag or digest: [${ref}]"
    else
      ref;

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
  imageCacheFor =
    ref:
    let
      entry =
        lock.images.${ref}
          or (throw "image [${ref}] is not in nix/lock.json; run `nix run .#lock` and commit the result");
      pullRef = if lib.hasInfix "@sha256:" ref then ref else "${ref}@${entry.digest}";
    in
    pkgs.runCommand (lib.strings.sanitizeDerivationName "image-${ref}")
      {
        outputHashMode = "recursive";
        outputHashAlgo = "sha256";
        outputHash = entry.hash;
        nativeBuildInputs = [ sources.talosctl ];
        SSL_CERT_FILE = "${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt";
        impureEnvVars = lib.fetchers.proxyImpureEnvVars;
      }
      ''
        export HOME=$TMPDIR
        if [ -r ${registryAuth}/config.json ]; then
          export DOCKER_CONFIG=${registryAuth}
        fi
        bash ${./fetch-image.sh} ${lib.escapeShellArg pullRef} $out
      '';

  # The per-image caches merged and wrapped the way `talosctl images
  # cache-create` writes its "oci" layout, which is what the imager reads: an
  # OCI image whose single gzip layer is the merged tree.
  imageCache =
    name: refs:
    pkgs.runCommand "talos-${name}-image-cache.oci"
      {
        nativeBuildInputs = [
          pkgs.jq
          pkgs.pigz
        ];
        caches = map imageCacheFor refs;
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

        tar -C flat --dereference --sort=name --owner=0 --group=0 --numeric-owner \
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
            platform: {architecture: "amd64", os: "linux"},
            artifactType: "application/vnd.oci.image.config.v1+json"
          }]
        }' >$out/index.json
        echo '{"imageLayoutVersion": "1.0.0"}' >$out/oci-layout
      '';

  # The compressed disk image, as the imager writes it, and the list of the
  # images in its cache. The imager runs from its own root filesystem inside
  # a bubblewrap container: no root, no network, no Docker.
  diskImage =
    name: user:
    let
      refs = imageList user;
      rootfs = sources.imagerRootfs;
    in
    pkgs.runCommand "talos-azure-${name}-${versions.image_version}"
      {
        nativeBuildInputs = [ pkgs.bubblewrap ];
        images = lib.concatLines refs;
        passAsFile = [ "images" ];
      }
      ''
        mkdir -p $out work
        bwrap --die-with-parent --clearenv \
          --ro-bind ${rootfs}/usr /usr --ro-bind ${rootfs}/etc /etc \
          --symlink usr/bin /bin --symlink usr/bin /sbin \
          --symlink usr/lib /lib --symlink usr/lib /lib64 \
          --dev /dev --proc /proc --bind $PWD/work /tmp --bind $out /out \
          --ro-bind ${imageCache name refs} /image-cache.oci \
          --setenv PATH /usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
          --setenv HOME /tmp --setenv TMPDIR /tmp --setenv VERSION ${versions.talos} \
          --chdir / \
          /usr/bin/imager azure --arch amd64 --image-cache /image-cache.oci
        test -s $out/azure-amd64.vhd.zst
        cp $imagesPath $out/images.txt
      '';

  # The VHD Azure takes: decompressed (sparse on disk) and checked, both its
  # format and that its image cache holds exactly what was downloaded.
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
      }
      ''
        mkdir $out
        zstd -d -q --sparse ${image}/azure-amd64.vhd.zst -o $out/azure-amd64.vhd
        cache=$(bash ${../scripts/check-vhd.sh} $out/azure-amd64.vhd)
        files=$(bash ${../scripts/check-image-cache.sh} $out/azure-amd64.vhd $caches)
        cp ${image}/images.txt $out/images.txt
        virtual=$((($(stat -c %s $out/azure-amd64.vhd) - 512) / 1048576))
        echo "virtual size $virtual MiB, IMAGECACHE $((cache / 1048576)) MiB:" \
          "$(wc -l <$out/images.txt) images, $files files"
      '';
}
