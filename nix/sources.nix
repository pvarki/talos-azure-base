# Everything the build downloads apart from the container images: the Talos
# tools and the upstream add-on sources. Versions come from versions.json,
# hashes from nix/lock.json (written by `nix run .#lock`).
{
  pkgs,
  lib,
  versions,
  lock,
}:
let
  # Where each source comes from. `nix run .#lock` reads this table too.
  spec = {
    talosctl = {
      version = versions.talos;
      url = "https://github.com/siderolabs/talos/releases/download/${versions.talos}/talosctl-linux-amd64";
    };
    cilium_chart = {
      version = versions.cilium;
      url = "https://helm.cilium.io/cilium-${versions.cilium}.tgz";
    };
    local_path_provisioner = {
      version = versions.local_path_provisioner;
      url = "https://github.com/rancher/local-path-provisioner/archive/refs/tags/${versions.local_path_provisioner}.tar.gz";
      unpack = true;
    };
    metrics_server = {
      version = versions.metrics_server;
      url = "https://github.com/kubernetes-sigs/metrics-server/releases/download/${versions.metrics_server}/components.yaml";
    };
    kubelet_serving_cert_approver = {
      version = versions.kubelet_serving_cert_approver;
      url = "https://raw.githubusercontent.com/alex1989hu/kubelet-serving-cert-approver/${versions.kubelet_serving_cert_approver}/deploy/standalone-install.yaml";
    };
  };
  imagerSpec = {
    version = versions.talos;
    image = "ghcr.io/siderolabs/imager";
  };

  # locked NAME VERSION: the lock entry of NAME, which must be for VERSION.
  locked =
    name: version:
    let
      entry = lock.sources.${name} or (throw "${name} is not in nix/lock.json; run `nix run .#lock`");
    in
    if entry.version != version then
      throw "nix/lock.json has ${name} ${entry.version}, versions.json has ${version}; run `nix run .#lock`"
    else
      entry;

  fetch =
    name:
    let
      s = spec.${name};
      fetcher = if s.unpack or false then pkgs.fetchzip else pkgs.fetchurl;
    in
    fetcher {
      inherit (s) url;
      inherit (locked name s.version) hash;
    };

  imager = locked "imager" imagerSpec.version;
in
{
  inherit spec imagerSpec;

  talosctl = pkgs.runCommand "talosctl-${versions.talos}" { } ''
    install -Dm755 ${fetch "talosctl"} $out/bin/talosctl
  '';

  # The root filesystem of the Talos imager container image: the imager, the
  # tools it calls, and the kernel and initramfs it puts on the disk.
  imagerRootfs =
    pkgs.runCommand "talos-imager-rootfs-${versions.talos}"
      {
        outputHashMode = "recursive";
        outputHashAlgo = "sha256";
        outputHash = imager.hash;
        nativeBuildInputs = [ pkgs.crane ];
        SSL_CERT_FILE = "${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt";
        impureEnvVars = lib.fetchers.proxyImpureEnvVars;
      }
      ''
        export HOME=$TMPDIR
        bash ${./fetch-rootfs.sh} ${imagerSpec.image}@${imager.digest} $out
      '';

  ciliumChart = fetch "cilium_chart";
  localPathProvisioner = fetch "local_path_provisioner";
  metricsServer = fetch "metrics_server";
  kubeletServingCertApprover = fetch "kubelet_serving_cert_approver";
}
