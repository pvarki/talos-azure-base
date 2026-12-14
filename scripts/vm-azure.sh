#!/usr/bin/env bash
# Usage: bash vm-azure.sh LOG
# Stands in for the two Azure servers a Talos node on the azure platform
# talks to, for the local test VM. QEMU starts it once per connection (see
# `boot` in vm.sh) with the connection on stdin and stdout: it answers one
# HTTP request and exits. Requests are noted in LOG.
#
# Without it a first boot waits three minutes: Talos holds the machine config
# back until the wire server (168.63.129.16) has answered or that long has
# passed, and it retries every failure. What Talos v1.14 does with the
# answers (internal/app/machined/pkg/runtime/v1alpha1/platform/azure):
#
#   GET /machine/?comp=goalstate                  wire server
#     An empty answer ends the wait: Talos logs that it could not report its
#     status and carries on. Nothing here is a real goal state, so there is
#     nothing to report to.
#   GET /metadata/instance/compute                metadata server
#     Only resourceId is required. No computerName, so no hostname is set.
#   GET /metadata/instance/network/interface
#     No interfaces: no external addresses and no IPv6.
#   GET /metadata/loadbalancer
#     404, which Talos takes as "no load balancer".
#
# With the metadata answered, Talos sets up the first network card as it does
# on Azure: DHCP and an MTU of 1400.
set -uo pipefail
log=$1
# stderr is the connection too; nothing but the answer may go there.
exec 2>>"$log"

IFS=' ' read -r -t 5 method target _ || exit 0
while IFS= read -r -t 5 header && [[ -n ${header%$'\r'} ]]; do :; done
path=${target%%\?*}

status="200 OK"
case "$method $path" in
  "GET /machine" | "GET /machine/")
    body= ;;
  "GET /metadata/instance/compute")
    body='{"resourceId":"/subscriptions/local/resourceGroups/local/providers/Microsoft.Compute/virtualMachines/vmtest"}' ;;
  "GET /metadata/instance/network/interface")
    body='[]' ;;
  *)
    status="404 Not Found"
    body= ;;
esac
echo "$(date +%T) $method $target -> ${status%% *}" >>"$log"
printf 'HTTP/1.1 %s\r\nContent-Type: application/json\r\nContent-Length: %d\r\nConnection: close\r\n\r\n%s' \
  "$status" "${#body}" "$body"
