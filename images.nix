# Container images baked into the base image.
# Write each reference exactly as the workload does, with registry and tag.
# After changing this list, run `nix run .#lock` and commit nix/lock.json too.
#
# The images of the opendefence-cloud Zarf package v2026.12.5
# (github.com/pvarki/opendefence-platform releases; the image list is in
# the zarf.yaml of its offline package), in its order, by component.
[
  # infra-phase1
  "ghcr.io/cloudnative-pg/cloudnative-pg:1.30.2"
  "ghcr.io/external-secrets/external-secrets:v2.15.0"
  "ghcr.io/grafana/grafana-operator:v5.22.2"
  "ghcr.io/stakater/reloader:v1.4.25"
  "quay.io/jetstack/cert-manager-cainjector:v1.21.3"
  "quay.io/jetstack/cert-manager-controller:v1.21.3"
  "quay.io/jetstack/cert-manager-webhook:v1.21.3"
  "quay.io/prometheus-operator/prometheus-operator:v0.91.0"
  "quay.io/jetstack/cert-manager-acmesolver:v1.21.3"
  "quay.io/prometheus-operator/prometheus-config-reloader:v0.91.0"
  # infra-phase2
  "quay.io/jetstack/trust-manager:v0.20.2"
  "quay.io/jetstack/trust-pkg-debian-bookworm:20230311-deb12u1.2"
  # infra-phase3
  "cr.l5d.io/linkerd/controller:stable-2.14.10"
  "cr.l5d.io/linkerd/policy-controller:stable-2.14.10"
  "cr.l5d.io/linkerd/proxy-init:v2.2.3"
  "cr.l5d.io/linkerd/proxy:stable-2.14.10"
  # monitoring
  "cr.l5d.io/linkerd/extension-init:v0.1.0"
  "cr.l5d.io/linkerd/metrics-api:stable-2.14.10"
  "cr.l5d.io/linkerd/tap:stable-2.14.10"
  "cr.l5d.io/linkerd/web:stable-2.14.10"
  "docker.io/grafana/loki-canary:3.7.2"
  "docker.io/grafana/loki:3.7.2"
  "docker.io/kiwigrid/k8s-sidecar:2.7.3"
  "docker.io/nginxinc/nginx-unprivileged:1.31-alpine"
  "ghcr.io/jkroepke/access-log-exporter:0.3.13"
  "docker.io/grafana/alloy:v1.21.2"
  "quay.io/prometheus/node-exporter:v1.12.1"
  "registry.k8s.io/kube-state-metrics/kube-state-metrics:v2.19.1"
  "docker.io/grafana/grafana:12.4.16"
  "quay.io/prometheus/alertmanager:v0.35.1"
  "quay.io/prometheus/prometheus:v3.11.3"
  # opendefence
  "docker.io/adorsys/keycloak-config-cli:6.5.1-24"
  "docker.io/library/traefik:v3.7.19"
  "ghcr.io/pvarki/keycloak-server:24.0.7-261205"
  "ghcr.io/pvarki/openldap-server:2.5.15-261206"
  "ghcr.io/pvarki/rasenmaeher-api:1.23.2-261206@sha256:f049bca622d57fd7299709f8693c6f45fd3c45f01ba535f8b10a27f3b1fcb0f7"
  "ghcr.io/pvarki/rasenmaeher-default-ui:2.8.0-261210"
  "ghcr.io/pvarki/traefik-plugin:1.0.1-261009"
  "ghcr.io/cloudnative-pg/postgresql:18.7-standard-trixie"
  "ghcr.io/pvarki/rasenmaeher-fdf-ui:2.8.0-261210"
  # opendefence-apps
  "docker.io/bluenviron/mediamtx:1.22.1"
  "docker.io/library/busybox:1.38.0"
  "ghcr.io/element-hq/lk-jwt-service:0.9.0"
  "ghcr.io/pvarki/battlelog-api:1.1.2-261205"
  "ghcr.io/pvarki/cryptpad-integration:2.1.0-261211"
  "ghcr.io/pvarki/cryptpad-server:2026.10.0-261211"
  "ghcr.io/pvarki/mas-server:1.0.1-261205"
  "ghcr.io/pvarki/matrix-integration:1.5.1-261205"
  "ghcr.io/pvarki/mediamtx-integration:1.7.3-261205"
  "ghcr.io/pvarki/mumble-integration:1.1.0-261125"
  "ghcr.io/pvarki/synapse-server:1.2.1-261027"
  "ghcr.io/pvarki/tak-integration:1.20.0-261206@sha256:063d728887f7b0833237f32e72ec2273e6a0c87168fa8f11051f4b9ac2d33faf"
  "ghcr.io/pvarki/tak-server:5.9.24-261206"
  "ghcr.io/pvarki/voice-gateway-server:1.0.1-261028"
  "docker.io/livekit/livekit-server:v1.13.11"
  "docker.io/mumblevoip/mumble-server:v1.5.939"
  "docker.io/nginxinc/nginx-unprivileged:1.31.7-alpine-slim"
  "ghcr.io/cloudnative-pg/postgis:15.20-3.7.0-standard-trixie"
  "ghcr.io/cloudnative-pg/postgis:18.7-3.7.0-standard-trixie"
]
