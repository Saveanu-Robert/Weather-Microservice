#!/usr/bin/env bash
# Renders the Helm chart in every supported mode and checks the guard rails.
# Needs only helm (no cluster). Run from the repository root:  bash scripts/test-helm.sh
set -u
CHART=helm/weatherspring
KEY="--set secrets.weatherApiKey=test-key"
PG="-f $CHART/values-production.yaml --set database.postgresql.url=jdbc:postgresql://db:5432/weatherspring --set secrets.database.username=app --set secrets.database.password=secret"
pass=0; fail=0
ok()  { echo "  ✓ $1"; pass=$((pass+1)); }
bad() { echo "  ✗ $1"; fail=$((fail+1)); }

render() { helm template t "$CHART" $KEY "$@" 2>&1; }
expect_ok() {   # name, grep-pattern that must appear, grep-pattern that must NOT appear, args...
  local name=$1 must=$2 mustnot=$3; shift 3
  local out; out=$(render "$@"); local rc=$?
  if [ $rc -ne 0 ]; then bad "$name: did not render: $(echo "$out" | tail -1)"; return; fi
  if [ -n "$must" ] && ! echo "$out" | grep -qE -- "$must"; then bad "$name: missing /$must/"; return; fi
  if [ -n "$mustnot" ] && echo "$out" | grep -qE -- "$mustnot"; then bad "$name: unexpected /$mustnot/"; return; fi
  ok "$name"
}
expect_fail() { # name, expected error text, args...
  local name=$1 msg=$2; shift 2
  local out; out=$(render "$@"); local rc=$?
  if [ $rc -ne 0 ] && echo "$out" | grep -q -- "$msg"; then ok "$name"; else bad "$name: expected failure '$msg'"; fi
}

echo "helm lint"
helm lint "$CHART" $KEY >/dev/null && ok "lint, H2 defaults" || bad "lint, H2 defaults"
helm lint "$CHART" $KEY $PG >/dev/null && ok "lint, PostgreSQL" || bad "lint, PostgreSQL"
helm lint "$CHART" $KEY -f $CHART/values-minikube-windows.yaml >/dev/null && ok "lint, Minikube" || bad "lint, Minikube"

echo "H2 mode (default)"
expect_ok "one replica"                 "replicas: 1"                       "kind: HorizontalPodAutoscaler"
expect_ok "Recreate strategy"           "type: Recreate"                    "maxSurge"
expect_ok "H2 datasource + PVC"         "jdbc:h2:file:/data/weatherdb"      "kind: PodDisruptionBudget"
expect_ok "PVC rendered"                "kind: PersistentVolumeClaim"       ""
expect_ok "H2 Flyway scripts"           "locations: classpath:db/migration$" "migration-postgresql"
expect_ok "Minikube values"             "type: Recreate"                    "kind: HorizontalPodAutoscaler"  -f $CHART/values-minikube-windows.yaml

echo "PostgreSQL mode (values-production.yaml)"
expect_ok "HPA 2-5"                     "minReplicas: 2"                    "kind: PersistentVolumeClaim"  $PG
expect_ok "RollingUpdate"               "maxSurge: 1"                       "type: Recreate"               $PG
expect_ok "PDB"                         "kind: PodDisruptionBudget"         ""                             $PG
expect_ok "PostgreSQL datasource"       "driver-class-name: org.postgresql.Driver" "jdbc:h2"               $PG
expect_ok "PostgreSQL Flyway scripts"   "classpath:db/migration-postgresql" ""                             $PG
expect_ok "PostgreSQL dialect"          "PostgreSQLDialect"                 "H2Dialect"                    $PG
expect_ok "egress to 5432"              "port: 5432"                        ""                             $PG

echo "Guard rails"
expect_fail "H2 + 2 replicas"           "supports replicaCount=1 only"      --set replicaCount=2
expect_fail "H2 + autoscaling"          "cannot autoscale"                  --set autoscaling.enabled=true
expect_fail "H2 + RollingUpdate"        "needs strategy.type=Recreate"      --set strategy.type=RollingUpdate
expect_fail "PostgreSQL without URL"    "needs database.postgresql.url"     -f $CHART/values-production.yaml --set secrets.database.password=x
expect_fail "PostgreSQL without password" "needs secrets.database.password" -f $CHART/values-production.yaml --set database.postgresql.url=jdbc:postgresql://db/w
expect_fail "unknown database type"     "must be h2 or postgresql"          --set database.type=mysql

echo; echo "$pass passed, $fail failed"
[ $fail -eq 0 ]
