#!/usr/bin/env bash
set -euo pipefail

BASE_URL="${BASE_URL:-http://localhost:3000}"
MAX_WAIT_SEC="${MAX_WAIT_SEC:-120}"

echo "============================================================"
echo " TaskFlow Full-Stack E2E Smoke Test"
echo " Target: ${BASE_URL}"
echo "============================================================"

# 1. Wait for Frontend BFF & all 6 backend microservices to report UP
echo "[1/6] Waiting for all 6 backend services + frontend to be UP..."
deadline=$((SECONDS + MAX_WAIT_SEC))
health_json=""
while true; do
  if health_json=$(curl -fsS "${BASE_URL}/api/health" 2>/dev/null); then
    all_up=$(echo "${health_json}" | jq -r '
      .frontend == "UP" and
      (.services | length == 6) and
      (.services | all(.status == "UP"))
    ' 2>/dev/null || echo "false")
    if [ "${all_up}" = "true" ]; then
      echo "All services UP:"
      echo "${health_json}" | jq -c '.services[] | {id, status, latencyMs, database, redis}'
      break
    fi
  fi

  if [ "${SECONDS}" -ge "${deadline}" ]; then
    echo "ERROR: Timed out waiting for /api/health to report all services UP."
    echo "Last response: ${health_json:-<none>}"
    exit 1
  fi
  sleep 3
done

# Verify PostgreSQL and Redis backing connections
auth_db=$(echo "${health_json}" | jq -r '.services[] | select(.id=="auth") | .database')
analytics_redis=$(echo "${health_json}" | jq -r '.services[] | select(.id=="analytics") | .redis')
scheduler_redis=$(echo "${health_json}" | jq -r '.services[] | select(.id=="scheduler") | .redis')
notif_redis=$(echo "${health_json}" | jq -r '.services[] | select(.id=="notification") | .redis')

[ "${auth_db}" = "CONNECTED" ] || { echo "ERROR: auth-service database=${auth_db} (expected CONNECTED)"; exit 1; }
[ "${analytics_redis}" = "CONNECTED" ] || { echo "ERROR: analytics-service redis=${analytics_redis} (expected CONNECTED)"; exit 1; }
[ "${scheduler_redis}" = "CONNECTED" ] || { echo "ERROR: scheduler-service redis=${scheduler_redis} (expected CONNECTED)"; exit 1; }
[ "${notif_redis}" = "CONNECTED" ] || { echo "ERROR: notification-service redis=${notif_redis} (expected CONNECTED)"; exit 1; }
echo "  -> PostgreSQL (authdb) & Redis connections verified."

# 2. Auth Service (PostgreSQL authdb): seeded login + register + /me JWT verification
echo "[2/6] Testing Auth Service (PostgreSQL authdb + JWT)..."
seeded_login=$(curl -fsS -X POST "${BASE_URL}/api/auth/login" \
  -H "Content-Type: application/json" \
  -d '{"email":"admin@taskflow.dev","password":"admin123"}')
seeded_token=$(echo "${seeded_login}" | jq -r '.token // empty')
[ -n "${seeded_token}" ] || { echo "ERROR: Seeded admin login failed: ${seeded_login}"; exit 1; }

test_email="smoke-$(date +%s)@taskflow.dev"
reg_resp=$(curl -fsS -X POST "${BASE_URL}/api/auth/register" \
  -H "Content-Type: application/json" \
  -d "{\"email\":\"${test_email}\",\"password\":\"smoke1234\",\"name\":\"CI Smoke\"}")
reg_token=$(echo "${reg_resp}" | jq -r '.token // empty')
[ -n "${reg_token}" ] || { echo "ERROR: User registration failed: ${reg_resp}"; exit 1; }

me_resp=$(curl -fsS "${BASE_URL}/api/auth/me" -H "Authorization: Bearer ${reg_token}")
me_email=$(echo "${me_resp}" | jq -r '.user.email // empty')
[ "${me_email}" = "${test_email}" ] || { echo "ERROR: /api/auth/me mismatch: ${me_resp}"; exit 1; }
echo "  -> Auth register, login & JWT /me verified."

# 3. Task Service CRUD (Java Spring Boot -> PostgreSQL taskflowdb)
echo "[3/6] Testing Task Service CRUD (PostgreSQL taskflowdb)..."
create_resp=$(curl -fsS -X POST "${BASE_URL}/api/tasks" \
  -H "Content-Type: application/json" \
  -d '{"title":"CI Smoke Task","description":"End-to-end PR gate check","status":"TODO"}')
task_id=$(echo "${create_resp}" | jq -r '.id // empty')
[ -n "${task_id}" ] || { echo "ERROR: Task creation failed: ${create_resp}"; exit 1; }

list_resp=$(curl -fsS "${BASE_URL}/api/tasks")
echo "${list_resp}" | jq -e --argjson id "${task_id}" 'any(.[]; .id == $id)' >/dev/null \
  || { echo "ERROR: Created task ${task_id} not found in GET /api/tasks"; exit 1; }

update_resp=$(curl -fsS -X PUT "${BASE_URL}/api/tasks/${task_id}" \
  -H "Content-Type: application/json" \
  -d '{"title":"CI Smoke Task Updated","description":"Verified","status":"DONE"}')
updated_status=$(echo "${update_resp}" | jq -r '.status // empty')
[ "${updated_status}" = "DONE" ] || { echo "ERROR: Task update failed: ${update_resp}"; exit 1; }

curl -fsS -X DELETE "${BASE_URL}/api/tasks/${task_id}" >/dev/null
echo "  -> Task CRUD (POST -> GET -> PUT -> DELETE) verified."

# 4. Analytics Service + Redis TTL Cache
echo "[4/6] Testing Analytics Service + Redis Cache..."
a1=$(curl -fsS "${BASE_URL}/api/analytics?refresh=true")
src1=$(echo "${a1}" | jq -r '.cacheSource // empty')
[ "${src1}" = "LIVE_COMPUTE" ] || { echo "ERROR: Expected LIVE_COMPUTE, got: ${a1}"; exit 1; }

a2=$(curl -fsS "${BASE_URL}/api/analytics")
src2=$(echo "${a2}" | jq -r '.cacheSource // empty')
[ "${src2}" = "REDIS_HIT" ] || { echo "ERROR: Expected REDIS_HIT, got: ${a2}"; exit 1; }
echo "  -> Analytics cache verified (LIVE_COMPUTE -> REDIS_HIT)."

# 5. Scheduler -> Redis Pub/Sub -> Go Notification Service
echo "[5/6] Testing Scheduler -> Redis Pub/Sub -> Go Notification Service..."
trig_resp=$(curl -fsS -X POST "${BASE_URL}/api/scheduler/trigger")
echo "${trig_resp}" | jq -e '.jobName == "pending-task-digest"' >/dev/null \
  || { echo "ERROR: Scheduler trigger failed: ${trig_resp}"; exit 1; }

notif_ok="false"
for _ in $(seq 1 10); do
  notif_resp=$(curl -fsS "${BASE_URL}/api/notifications")
  if echo "${notif_resp}" | jq -e '.count >= 1' >/dev/null 2>&1; then
    notif_ok="true"
    break
  fi
  sleep 1
done
[ "${notif_ok}" = "true" ] || { echo "ERROR: Notification feed empty after scheduler trigger"; exit 1; }
echo "  -> Scheduler + Redis Pub/Sub + Go Notification verified."

# 6. Rust Audit Logs Service (/data/audit.jsonl)
echo "[6/6] Testing Rust Audit Logs Service..."
audit_post=$(curl -fsS -X POST "${BASE_URL}/api/audit" \
  -H "Content-Type: application/json" \
  -d '{"actor":"ci-smoke-gate","action":"SMOKE_TEST_PASSED","resource":"main","details":"All checks green"}')
echo "${audit_post}" | jq -e '.action == "SMOKE_TEST_PASSED"' >/dev/null \
  || { echo "ERROR: Audit POST failed: ${audit_post}"; exit 1; }

audit_list=$(curl -fsS "${BASE_URL}/api/audit")
echo "${audit_list}" | jq -e '.count >= 1' >/dev/null \
  || { echo "ERROR: Audit list empty: ${audit_list}"; exit 1; }
echo "  -> Rust Audit Service verified."

echo "============================================================"
echo " ALL FULL-STACK E2E SMOKE TESTS PASSED!"
echo "============================================================"
