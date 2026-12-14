# The cluster add-ons: what helm and kustomize render the manifests in
# modules/talos-single-node/manifests/ from. Versions come from versions.json.
# After changing this file, run `nix run .#lock` and `nix run .#render`.
{ versions }:
let
  # A kustomize patch, written as the object it merges in.
  patch = object: { patch = builtins.toJSON object; };
in
{
  # Helm values for the Cilium chart.
  cilium.values = {
    # From the Talos Cilium guide:
    ipam.mode = "kubernetes";
    kubeProxyReplacement = true;
    k8sServiceHost = "localhost";
    k8sServicePort = 7445;
    securityContext.capabilities = {
      ciliumAgent = [
        "CHOWN"
        "KILL"
        "NET_ADMIN"
        "NET_RAW"
        "IPC_LOCK"
        "SYS_ADMIN"
        "SYS_RESOURCE"
        "DAC_OVERRIDE"
        "FOWNER"
        "SETGID"
        "SETUID"
      ];
      cleanCiliumState = [
        "NET_ADMIN"
        "SYS_ADMIN"
        "SYS_RESOURCE"
      ];
    };
    cgroup = {
      autoMount.enabled = false;
      hostRoot = "/sys/fs/cgroup";
    };
    # Services without a loadBalancerClass get the node's address (k3s-like).
    nodeIPAM.enabled = true;
    defaultLBServiceIPAM = "nodeipam";
    # Linkerd's CNI plugin adds itself to Cilium's CNI config. With the default
    # (true) Cilium takes over /etc/cni/net.d and drops that entry:
    # https://linkerd.io/2-edge/features/cni/
    cni.exclusive = false;
    # With kube-proxy replacement, socket load balancing in pods hands the
    # Linkerd proxy pod IPs instead of Service IPs. That bypasses Linkerd's
    # Service-based load balancing and request routing (mTLS still works):
    # https://linkerd.io/2-edge/reference/cluster-configuration/
    socketLB.hostNamespaceOnly = true;
    # Hubble off, so the rendered manifest holds no generated certificates.
    hubble.enabled = false;
    # One node: a second operator replica could never schedule (pod anti-affinity).
    operator.replicas = 1;
  };

  # local-path-provisioner, configured as in the Talos local storage guide:
  # https://docs.siderolabs.com/kubernetes-guides/csi/local-storage.md
  # These patches go on top of upstream's deploy/ manifests.
  localPathProvisioner.patches = [
    (patch {
      kind = "ConfigMap";
      apiVersion = "v1";
      metadata = {
        name = "local-path-config";
        namespace = "local-path-storage";
      };
      data."config.json" = ''
        {
                "nodePathMap":[
                {
                        "node":"DEFAULT_PATH_FOR_NON_LISTED_NODES",
                        "paths":["/var/mnt/local-path-provisioner"]
                }
                ]
        }'';
    })
    (patch {
      apiVersion = "storage.k8s.io/v1";
      kind = "StorageClass";
      metadata = {
        name = "local-path";
        annotations."storageclass.kubernetes.io/is-default-class" = "true";
      };
    })
    (patch {
      apiVersion = "v1";
      kind = "Namespace";
      metadata = {
        name = "local-path-storage";
        labels."pod-security.kubernetes.io/enforce" = "privileged";
      };
    })
    # Upstream's helper pod image has no tag. Pin it so the image cache can
    # serve it. This replaces upstream's whole helperPod.yaml, not just the
    # image: whenever local_path_provisioner is bumped in versions.json,
    # re-sync it with upstream's helperPod.yaml (in its deploy/ manifests) at
    # the new tag.
    (patch {
      kind = "ConfigMap";
      apiVersion = "v1";
      metadata = {
        name = "local-path-config";
        namespace = "local-path-storage";
      };
      data."helperPod.yaml" = ''
        apiVersion: v1
        kind: Pod
        metadata:
          name: helper-pod
        spec:
          priorityClassName: system-node-critical
          tolerations:
            - key: node.kubernetes.io/disk-pressure
              operator: Exists
              effect: NoSchedule
          containers:
          - name: helper-pod
            image: docker.io/library/busybox:${versions.busybox}
            imagePullPolicy: IfNotPresent'';
    })
  ];

  # metrics-server with verified kubelet TLS, as in the Talos guide (Option 2):
  # https://docs.siderolabs.com/kubernetes-guides/monitoring-and-observability/deploy-metrics-server.md
  # The kubelet must request serving certificates; the machine config turns
  # that on. kubelet-serving-cert-approver signs off the kubelets' CSRs.
  # Both upstream manifests are used as they are.
  metricsServer.patches = [ ];

  # The RuntimeClass for the Kata Containers extension in the image
  # (extensions.nix), whose containerd runtime handler is `kata`: each pod
  # runs in its own lightweight VM (Cloud Hypervisor). The VM's own memory is
  # charged outside the pod's cgroup, so the scheduler only reserves it
  # through `overhead`: about 170 MiB per idle pod was measured on a node
  # (2026-12-12), plus a margin. The CPU figure is Sidero's suggestion. A pod opts in with
  # `runtimeClassName: kata`; every other pod keeps the default runtime.
  # Remove it if Kata ever leaves extensions.nix: pods asking for it would
  # then fail to start.
  runtimeClassKata = {
    apiVersion = "node.k8s.io/v1";
    kind = "RuntimeClass";
    metadata.name = "kata";
    handler = "kata";
    overhead.podFixed = {
      memory = "200Mi";
      cpu = "250m";
    };
  };
}
