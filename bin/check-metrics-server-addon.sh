#!/usr/bin/env bash
# Checks whether the EKS metrics-server add-on (`metrics-server` in `cluster_addons`) is ready, and what to do next.
#
# The add-on is ready when it serves the Kubernetes metrics API in place of the Helm release:
#   - EKS reports the add-on ACTIVE (checked only with --cluster)
#   - kube-system/metrics-server has all its replicas ready and listens on 4443, the port the node security
#     group opens to the cluster API
#   - the v1beta1.metrics.k8s.io APIService points at kube-system/metrics-server and is Available
#   - `kubectl top nodes` returns node metrics
#
# Then, from the rest of the cluster:
#   - add-on ready, Helm metrics-server release still present: set metrics_server.install: false in the agent
#     config, then remove the release if the agent leaves it behind
#   - add-on ready, no Helm release, every HPA reads its metrics: migration complete
#
# Read only. Needs kubectl and jq, and aws for the add-on status (skipped without --cluster).
#
# Usage: bin/check-metrics-server-addon.sh [--cluster NAME] [--region REGION] [--context KUBE_CONTEXT]
#
# Exits 0 when every check passes, 1 when any fails.

set -uo pipefail

CLUSTER=""
REGION="${AWS_REGION:-${AWS_DEFAULT_REGION:-}}"
KUBE_ARGS=()
EXPECTED_PORT=4443

usage() {
  # The header comment, up to the first non-comment line.
  awk 'NR == 1 { next } /^#/ { sub(/^# ?/, ""); print; next } { exit }' "$0"
  exit "${1:-0}"
}

while [ $# -gt 0 ]; do
  case "$1" in
    --cluster) CLUSTER="$2"; shift 2 ;;
    --region) REGION="$2"; shift 2 ;;
    --context) KUBE_ARGS=(--context "$2"); shift 2 ;;
    -h | --help) usage 0 ;;
    *) echo "Unknown argument: $1" >&2; usage 2 ;;
  esac
done

for bin in kubectl jq; do
  command -v "$bin" > /dev/null || { echo "Missing required command: $bin" >&2; exit 2; }
done

FAILED=0
pass() { printf 'PASS  %-34s %s\n' "$1" "$2"; }
fail() { printf 'FAIL  %-34s %s\n' "$1" "$2"; FAILED=1; }
skip() { printf 'SKIP  %-34s %s\n' "$1" "$2"; }
info() { printf 'INFO  %-34s %s\n' "$1" "$2"; }
k() { kubectl ${KUBE_ARGS[@]+"${KUBE_ARGS[@]}"} "$@"; }

echo "== Add-on"

# 1. Add-on status, from the EKS API.
if [ -z "$CLUSTER" ]; then
  skip "Add-on ACTIVE" "pass --cluster to check the add-on status in EKS"
elif ! command -v aws > /dev/null; then
  skip "Add-on ACTIVE" "aws CLI not found"
else
  region_args=()
  [ -n "$REGION" ] && region_args=(--region "$REGION")
  if addon=$(aws eks describe-addon --no-cli-pager ${region_args[@]+"${region_args[@]}"} \
    --cluster-name "$CLUSTER" --addon-name metrics-server --output json 2>&1); then
    status=$(jq -r '.addon.status' <<< "$addon")
    version=$(jq -r '.addon.addonVersion' <<< "$addon")
    if [ "$status" = "ACTIVE" ]; then
      pass "Add-on ACTIVE" "$version"
    else
      fail "Add-on ACTIVE" "status $status ($version): $(jq -c '.addon.health.issues' <<< "$addon")"
    fi
  else
    fail "Add-on ACTIVE" "$(tail -1 <<< "$addon")"
  fi
fi

# 2. The add-on's Deployment is fully ready and listens on the port the node security group opens.
if deploy=$(k -n kube-system get deploy metrics-server -o json 2>&1); then
  want=$(jq -r '.spec.replicas // 0' <<< "$deploy")
  ready=$(jq -r '.status.readyReplicas // 0' <<< "$deploy")
  image=$(jq -r '.spec.template.spec.containers[0].image' <<< "$deploy")
  if [ "$want" -gt 0 ] && [ "$ready" = "$want" ]; then
    pass "kube-system/metrics-server ready" "$ready/$want replicas, $image"
  else
    fail "kube-system/metrics-server ready" "$ready/$want replicas ready"
  fi
  port=$(jq -r '.spec.template.spec.containers[0].ports[0].containerPort' <<< "$deploy")
  if [ "$port" = "$EXPECTED_PORT" ]; then
    pass "Container port" "$port"
  else
    fail "Container port" "$port, expected $EXPECTED_PORT (the node security group only opens $EXPECTED_PORT)"
  fi
else
  fail "kube-system/metrics-server ready" "$(tail -1 <<< "$deploy") (is metrics-server in cluster_addons and applied?)"
fi

# 3. The metrics APIService is served by the add-on and passes its availability check.
if api=$(k get apiservice v1beta1.metrics.k8s.io -o json 2>&1); then
  svc=$(jq -r '"\(.spec.service.namespace)/\(.spec.service.name)"' <<< "$api")
  available=$(jq -r '[.status.conditions[]? | select(.type == "Available")][0] | "\(.status) \(.message // "")"' <<< "$api")
  if [ "$svc" = "kube-system/metrics-server" ]; then
    pass "APIService backed by the add-on" "$svc"
  else
    fail "APIService backed by the add-on" "$svc: the Helm release still owns v1beta1.metrics.k8s.io"
  fi
  if [ "${available%% *}" = "True" ]; then
    pass "APIService Available" "${available#* }"
  else
    fail "APIService Available" "$available"
  fi
else
  fail "APIService backed by the add-on" "$(tail -1 <<< "$api")"
fi

# 4. The metrics API answers.
if nodes=$(k top nodes --no-headers 2>&1); then
  pass "kubectl top nodes" "$(grep -c . <<< "$nodes") nodes reporting"
else
  fail "kubectl top nodes" "$(tail -1 <<< "$nodes")"
fi

ADDON_OK=$((1 - FAILED))

echo
echo "== Helm release and consumers"

# 5. Any metrics-server Deployment outside kube-system is the Helm release (metrics_server.install: true).
helm_deploys=""
if ! deploys=$(k get deploy -A -o json 2>&1); then
  fail "Helm release" "can't list Deployments: $(tail -1 <<< "$deploys")"
else
  helm_deploys=$(jq -r '.items[] | select(.metadata.name == "metrics-server" and .metadata.namespace != "kube-system")
    | .metadata.namespace' <<< "$deploys" | paste -sd, -)
  if [ -n "$helm_deploys" ]; then
    info "Helm release" "still installed in: $helm_deploys"
  else
    pass "Helm release" "no metrics-server Deployment outside kube-system"
  fi
fi

# 6. HPAs can read their metrics.
hpa_total=0
hpa_failing=""
if ! hpas=$(k get hpa -A -o json 2>&1); then
  fail "HPAs reading metrics" "can't list HPAs: $(tail -1 <<< "$hpas")"
  hpa_total=-1
else
  hpa_total=$(jq '.items | length' <<< "$hpas")
  hpa_failing=$(jq -r '.items[] | select(any(.status.conditions[]?; .type == "ScalingActive" and .status == "False"
    and (.reason | test("FailedGet.*Metric"))))
    | "\(.metadata.namespace)/\(.metadata.name)"' <<< "$hpas" | paste -sd, -)
fi
if [ "$hpa_total" -lt 0 ]; then
  :
elif [ -n "$hpa_failing" ]; then
  fail "HPAs reading metrics" "failing: $hpa_failing"
elif [ "$hpa_total" -eq 0 ]; then
  skip "HPAs reading metrics" "no HPAs in the cluster"
else
  pass "HPAs reading metrics" "$hpa_total HPAs"
fi

echo
if [ "$ADDON_OK" -ne 1 ]; then
  echo "Add-on not ready (see FAIL above). Fix it before setting metrics_server.install: false."
elif [ -n "$helm_deploys" ]; then
  echo "Add-on ready: it serves the metrics API. Next: set metrics_server.install: false in the agent config,"
  echo "then remove the Helm metrics-server release ($helm_deploys) if the agent leaves it behind."
elif [ "$FAILED" -eq 0 ] && [ "$hpa_total" -eq 0 ]; then
  echo "Add-on ready. No Helm release and no HPAs found: if Domino isn't installed yet, install it with"
  echo "metrics_server.install: false, then run this again to check the HPAs."
elif [ "$FAILED" -ne 0 ]; then
  echo "Add-on ready and the Helm release is gone, but some HPAs can't read metrics (see FAIL above)."
else
  echo "Migration complete: the add-on is ready, the Helm release is gone, and every HPA reads its metrics."
fi

exit "$FAILED"
