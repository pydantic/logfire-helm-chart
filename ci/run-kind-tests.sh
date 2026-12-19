#!/usr/bin/env bash
set +x
set -euo pipefail
umask 077

repo_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
namespace=${LOGFIRE_TEST_NAMESPACE:-logfire-restricted}
release=lf

dev_postgres_args=()
if [[ "${LOGFIRE_TEST_FRESH_INSTALL:-}" != true ]]; then
  dev_postgres_args=(--set dev.postgres.enabled=false)
fi

for command in kubectl helm curl uv python3; do
  if ! command -v "$command" >/dev/null 2>&1; then
    echo "Required command is missing: $command" >&2
    exit 1
  fi
done

context=$(kubectl config current-context)
case "$context" in
  kind-*) ;;
  *) echo "Refusing to run upgrade tests outside Kind: $context" >&2; exit 1 ;;
esac
if [[ ! "$namespace" =~ ^[a-z0-9]([-a-z0-9]*[a-z0-9])?$ ]] || [[ ${#namespace} -gt 63 ]]; then
  echo "LOGFIRE_TEST_NAMESPACE must be a valid namespace name" >&2
  exit 1
fi
kubectl --context "$context" get namespace "$namespace" >/dev/null

values=(-f "$repo_root/charts/logfire/ci/ci-values.yaml")
if [[ -n "${LOGFIRE_TEST_VALUES:-}" ]]; then
  if [[ ! -f "$LOGFIRE_TEST_VALUES" ]]; then
    echo "LOGFIRE_TEST_VALUES must name a values file" >&2
    exit 1
  fi
  values+=(-f "$LOGFIRE_TEST_VALUES")
fi

tmp_dir=$(mktemp -d "${TMPDIR:-/tmp}/logfire-kind-tests.XXXXXX")
state_file="$tmp_dir/upgrade-state.json"
forward_pids=()
restore_combined=false
restore_stashed_anchor=false

stop_forwards() {
  local pid
  for pid in ${forward_pids[@]+"${forward_pids[@]}"}; do
    kill "$pid" 2>/dev/null || true
    wait "$pid" 2>/dev/null || true
  done
  forward_pids=()
}

upgrade_current() {
  local split=$1
  local values_mode=${2:---reset-values}
  helm upgrade "$release" "$repo_root/charts/logfire" \
    --kube-context "$context" --namespace "$namespace" \
    "$values_mode" "${values[@]}" \
    "${dev_postgres_args[@]+"${dev_postgres_args[@]}"}" \
    --set "logfire-ff-query-worker.enabled=$split" \
    --wait --wait-for-jobs --timeout 10m
}

cleanup() {
  local status=$?
  trap - EXIT INT TERM
  set +e
  stop_forwards
  if [[ "$restore_stashed_anchor" == true && -n "${pg_pod:-}" ]]; then
    kubectl --context "$context" --namespace "$namespace" exec "$pg_pod" -- \
      psql -U postgres -d crud -c \
      "INSERT INTO migrations.migrations SELECT * FROM migrations._ci_stashed_anchor ON CONFLICT DO NOTHING; DROP TABLE IF EXISTS migrations._ci_stashed_anchor;" >/dev/null 2>&1 || true
  fi
  if [[ "$restore_combined" == true ]]; then
    echo "Restoring combined query mode after the interrupted split-worker test"
    upgrade_current false
    if [[ $? -ne 0 ]]; then
      echo "Failed to restore combined query mode" >&2
      status=1
    fi
  fi
  unset META_FRONTEND_TOKEN
  rm -rf "$tmp_dir"
  exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

baseline_chart=${LOGFIRE_TEST_BASELINE_CHART:-}
if [[ "${LOGFIRE_TEST_FRESH_INSTALL:-}" == true ]]; then
  baseline_chart="$repo_root/charts/logfire"
elif [[ -n "$baseline_chart" ]]; then
  if [[ ! -f "$baseline_chart" || "$baseline_chart" != *.tgz ]]; then
    echo "LOGFIRE_TEST_BASELINE_CHART must name a local chart archive" >&2
    exit 1
  fi
else
  helm repo add pydantic https://charts.pydantic.dev/ --force-update
  helm repo update pydantic
  helm pull pydantic/logfire --version 0.16.6 --destination "$tmp_dir"
  baseline_chart="$tmp_dir/logfire-0.16.6.tgz"
fi
baseline_version=$(helm show chart "$baseline_chart" | awk '/^version:/ { gsub(/"/, "", $2); print $2; exit }')
if [[ "$baseline_version" != 0.16.5 && "$baseline_version" != 0.16.6 && "${LOGFIRE_TEST_FRESH_INSTALL:-}" != true ]]; then
  echo "The baseline archive must contain chart version 0.16.5 or 0.16.6 (got $baseline_version)" >&2
  exit 1
fi

start_forward() {
  local service=$1
  local remote_port=$2
  local log_file
  log_file=$(mktemp "$tmp_dir/$service-port-forward.XXXXXX")
  local pid deadline port
  kubectl --context "$context" --namespace "$namespace" \
    port-forward --address 127.0.0.1 "svc/$service" ":$remote_port" >"$log_file" 2>&1 &
  pid=$!
  forward_pids+=("$pid")
  deadline=$((SECONDS + 600))
  while (( SECONDS < deadline )); do
    if ! kill -0 "$pid" 2>/dev/null; then
      cat "$log_file" >&2
      echo "Port-forward exited for $service" >&2
      return 1
    fi
    port=$(sed -nE 's/^Forwarding from 127\.0\.0\.1:([0-9]+).*$/\1/p' "$log_file" | head -n 1)
    if [[ -n "$port" ]]; then
      forwarded_port=$port
      return 0
    fi
    sleep 2
  done
  echo "Timed out waiting for the $service port-forward" >&2
  return 1
}

restart_forwards() {
  stop_forwards
  unset LOGFIRE_GRPC_ENDPOINT
  start_forward logfire-service 8080
  export LOGFIRE_BASE_URL="http://127.0.0.1:$forwarded_port"
  if kubectl --context "$context" --namespace "$namespace" \
    get service logfire-service -o jsonpath='{.spec.ports[*].port}' | tr ' ' '\n' | grep -qx '8444'; then
    start_forward logfire-service 8444
    export LOGFIRE_GRPC_ENDPOINT="127.0.0.1:$forwarded_port"
  fi
  start_forward logfire-maildev 1080
  export MAILDEV_BASE_URL="http://127.0.0.1:$forwarded_port"
  curl --fail --silent --show-error --output /dev/null \
    --connect-timeout 2 --max-time 5 --retry 300 --retry-delay 2 \
    --retry-max-time 600 --retry-all-errors "$LOGFIRE_BASE_URL/ui-api/platform-config/"
  curl --fail --silent --show-error --output /dev/null \
    --connect-timeout 2 --max-time 5 --retry 300 --retry-delay 2 \
    --retry-max-time 600 --retry-all-errors "$MAILDEV_BASE_URL/api/email"
}

export LOGFIRE_TEST_NAMESPACE="$namespace"
export LOGFIRE_TEST_KUBE_CONTEXT="$context"
META_FRONTEND_TOKEN=$(kubectl --context "$context" --namespace "$namespace" \
  get secret logfire-tokens -o jsonpath='{.data.logfire-meta-frontend-token}' \
  | python3 -c 'import base64, sys; sys.stdout.write(base64.b64decode(sys.stdin.buffer.read()).decode())')
if [[ -z "$META_FRONTEND_TOKEN" ]]; then
  echo "The prepared logfire-tokens secret has no frontend token" >&2
  exit 1
fi
export META_FRONTEND_TOKEN

run_integration_suite() {
  # Run isolated per-project tests in parallel across 4 workers; keep test_replays.py
  # and test_sso.py sequential because they restart/upgrade workloads in the namespace.
  # test_haproxy_edge.py needs no cluster and runs in the fast lint-and-unit job.
  uv run --directory "$repo_root/tests/integration" pytest -n 4 --dist loadfile -v --tb=short \
    --ignore=test_replays.py --ignore=test_sso.py --ignore=test_haproxy_edge.py
  uv run --directory "$repo_root/tests/integration" pytest -v --tb=short test_replays.py test_sso.py
}

if [[ "${LOGFIRE_TEST_FRESH_INSTALL:-}" == true ]]; then
  echo "Installing the current chart in $context/$namespace (fresh mesh install)"
  helm upgrade --install "$release" "$baseline_chart" \
    --kube-context "$context" --namespace "$namespace" \
    --reset-values "${values[@]}" --set logfire-ff-query-worker.enabled=false \
    --wait --wait-for-jobs --timeout 10m
  restart_forwards
  run_integration_suite
  echo "Kind mesh integration tests passed"
  exit 0
fi

# Run the upgrade lane against standalone external Postgres (`dev.postgres.enabled=false`) so
# `logfire-upgrade-check` (weight -5) and the pre-upgrade migration hooks (weight 0) execute.
echo "Starting standalone Postgres for the upgrade lane"
helm template "$release-pg" "$repo_root/charts/logfire" --namespace "$namespace" \
  "${values[@]}" --show-only templates/dev-postgres.yaml \
  | kubectl --context "$context" --namespace "$namespace" apply -f -
kubectl --context "$context" --namespace "$namespace" rollout status deployment/logfire-postgres --timeout=5m

echo "Installing the $baseline_version baseline in $context/$namespace"
# 0.16.x still uses top-level `existingSecret`, `dev.deploy*`, `rustfs`/`maildev`,
# `admin.existingSecret`, and requires `enabled: true` on each existingSecret block.
helm upgrade --install "$release" "$baseline_chart" \
  --kube-context "$context" --namespace "$namespace" \
  --reset-values "${values[@]}" --set logfire-ff-query-worker.enabled=false \
  --set dev.deployPostgres=false \
  --set dev.deployRustfs=true --set rustfs.persistence.enabled=true \
  --set rustfs.persistence.storageClassName=standard --set rustfs.persistence.size=2Gi \
  --set dev.deployMaildev=true --set maildev.hostname=maildev.example.com \
  --set existingSecret.enabled=true --set existingSecret.name=logfire-tokens \
  --set admin.existingSecret.enabled=true --set admin.existingSecret.name=logfire-admin \
  --set postgres.existingSecret.enabled=true \
  --set aiGateway.existingSecret.enabled=true \
  --wait --wait-for-jobs --timeout 10m
restart_forwards
uv run --directory "$repo_root/tests/integration" python upgrade_probe.py seed "$state_file"

echo "Verifying pre-upgrade check blocks an upgrade when a required stop anchor is missing without disrupting pods"
pg_pod=$(kubectl --context "$context" --namespace "$namespace" \
  get pods -l app.kubernetes.io/component=logfire-postgres -o jsonpath='{.items[0].metadata.name}')
backend_uid_before=$(kubectl --context "$context" --namespace "$namespace" \
  get pods -l app.kubernetes.io/component=logfire-backend -o jsonpath='{.items[0].metadata.uid}')
kubectl --context "$context" --namespace "$namespace" exec "$pg_pod" -- \
  psql -U postgres -d crud -v ON_ERROR_STOP=1 -c \
  "DROP TABLE IF EXISTS migrations._ci_stashed_anchor; CREATE TABLE migrations._ci_stashed_anchor AS SELECT * FROM migrations.migrations WHERE name = 'add_alert_routes'; DELETE FROM migrations.migrations WHERE name = 'add_alert_routes';"
restore_stashed_anchor=true
if upgrade_current false --reset-values; then
  echo "Expected logfire-upgrade-check to block upgrade when 0.15.4 anchor is missing" >&2
  exit 1
fi
check_logs=$(kubectl --context "$context" --namespace "$namespace" logs job/logfire-upgrade-check 2>&1 || true)
if [[ "$check_logs" != *"0.15.4"* ]]; then
  echo "Expected logfire-upgrade-check logs to name required stop 0.15.4, got:" >&2
  echo "$check_logs" >&2
  exit 1
fi
backend_uid_after=$(kubectl --context "$context" --namespace "$namespace" \
  get pods -l app.kubernetes.io/component=logfire-backend -o jsonpath='{.items[0].metadata.uid}')
if [[ "$backend_uid_before" != "$backend_uid_after" ]]; then
  echo "Blocked upgrade unexpectedly rolled logfire-backend ($backend_uid_before -> $backend_uid_after)" >&2
  exit 1
fi
uv run --directory "$repo_root/tests/integration" python upgrade_probe.py check "$state_file"
kubectl --context "$context" --namespace "$namespace" exec "$pg_pod" -- \
  psql -U postgres -d crud -v ON_ERROR_STOP=1 -c \
  "INSERT INTO migrations.migrations SELECT * FROM migrations._ci_stashed_anchor; DROP TABLE migrations._ci_stashed_anchor;"
restore_stashed_anchor=false

echo "Upgrading to the current chart with 0.17 values in combined query mode"
stop_forwards
upgrade_current false --reset-values
restart_forwards
uv run --directory "$repo_root/tests/integration" python upgrade_probe.py check "$state_file"
run_integration_suite

echo "Testing the optional split query worker"
stop_forwards
restore_combined=true
upgrade_current true
restart_forwards
uv run --directory "$repo_root/tests/integration" python upgrade_probe.py check "$state_file"
uv run --directory "$repo_root/tests/integration" pytest -n 4 --dist loadfile -v --tb=short \
  test_query.py test_release_contracts.py test_features.py test_mcp.py -k "query or sql_format"

echo "Restoring combined query mode"
stop_forwards
upgrade_current false
restore_combined=false
restart_forwards
uv run --directory "$repo_root/tests/integration" python upgrade_probe.py check "$state_file"
uv run --directory "$repo_root/tests/integration" pytest -v -s --tb=short \
  test_mcp.py::test_mcp_authenticated_query
echo "Kind upgrade and integration tests passed"
