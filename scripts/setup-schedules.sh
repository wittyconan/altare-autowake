#!/usr/bin/env bash
# One-time setup: create two Altare schedules on the sandbox.
#   autowake-native: every NATIVE_MINUTE (default */5 test phase), power start + restore
#   restore-now    : never-matching cron, run on demand by autowake.sh
# Required env: ALTARE_TOKEN, ALTARE_APP_NAME (or ALTARE_APP_ID)
# Optional env: API_BASE, RESTORE_CMD
set -eu

API_BASE="${API_BASE:-https://console.altare.gg/api}"
RESTORE_CMD="${RESTORE_CMD:-sh -c 'pgrep -f crond >/dev/null 2>&1 || crond -b -l 8; /usr/local/bin/altare-watchdog.sh'}"

[ -n "${ALTARE_TOKEN:-}" ] || { echo "ERROR: ALTARE_TOKEN not set"; exit 1; }
AUTH="Authorization: Bearer ${ALTARE_TOKEN}"

api_get() { # path -> body on stdout; debug to stderr on failure
  local out code
  out="$(curl -sS -m 30 -w '\n%{http_code}' -H "$AUTH" "$API_BASE$1" 2>/dev/null || echo 'CURL_FAIL
000')"
  code="$(echo "$out" | tail -1)"
  out="$(echo "$out" | sed '$d')"
  if [ "$code" != "200" ]; then
    echo "API GET $1 -> HTTP $code body: $(echo "$out" | head -c 300)" >&2
  fi
  echo "$out"
}

TEAM="$(api_get /api-tokens/self | jq -r '.team.id // empty')"
[ -n "$TEAM" ] || { echo "ERROR: cannot get team id (token invalid?)"; exit 1; }

APP="${ALTARE_APP_ID:-}"
if [ -z "$APP" ]; then
  [ -n "${ALTARE_APP_NAME:-}" ] || { echo "ERROR: set ALTARE_APP_NAME or ALTARE_APP_ID"; exit 1; }
  APP="$(api_get "/tenants/$TEAM/servers" \
    | jq -r --arg n "$ALTARE_APP_NAME" '.items[] | select(.name==$n) | .id' | head -1)"
fi
[ -n "$APP" ] || { echo "ERROR: app '${ALTARE_APP_NAME:-}' not found. Apps visible to token:"; \
  api_get "/tenants/$TEAM/servers" | jq -r '.items[].name'; exit 1; }
echo "team/app resolved."

BASE="$API_BASE/tenants/$TEAM/servers/$APP"
EXISTING="$(api_get "/tenants/$TEAM/servers/$APP/schedules")"

make_schedule() { # name minute hour dom month dow
  local name="$1" id
  id="$(echo "$EXISTING" | jq -r --arg n "$name" '.items[] | select(.name==$n) | .id' | head -1)"
  if [ -n "$id" ]; then
    jq -n --arg name "$name" --arg minute "$2" --arg hour "$3" \
          --arg day_of_month "$4" --arg month "$5" --arg day_of_week "$6" \
          '{name:$name,minute:$minute,hour:$hour,day_of_month:$day_of_month,month:$month,day_of_week:$day_of_week,is_active:true}' \
      | curl -sS -m 20 -o /dev/null -w "schedule '$name' exists (id=$id), cron updated HTTP %{http_code}\n" \
          -X PATCH -H "$AUTH" -H 'Content-Type: application/json' -d @- "$BASE/schedules/$id" >&2
    echo "$id"; return
  fi
  id="$(jq -n --arg name "$name" --arg minute "$2" --arg hour "$3" \
        --arg day_of_month "$4" --arg month "$5" --arg day_of_week "$6" \
        '{name:$name,minute:$minute,hour:$hour,day_of_month:$day_of_month,month:$month,day_of_week:$day_of_week,is_active:true}' \
    | curl -sS -m 20 -X POST -H "$AUTH" -H 'Content-Type: application/json' -d @- "$BASE/schedules" \
    | jq -r '.id // empty')"
  [ -n "$id" ] || { echo "ERROR: create schedule '$name' failed"; exit 1; }
  echo "created schedule '$name' (id=$id)" >&2
  echo "$id"
}

add_task() { # schedule_id action payload offset
  jq -n --arg action "$2" --arg payload "$3" --argjson time_offset "$4" \
    '{action:$action,payload:$payload,time_offset:$time_offset}' \
  | curl -sS -m 20 -o /tmp/task.json -w 'task %{http_code}\n' -X POST \
      -H "$AUTH" -H 'Content-Type: application/json' -d @- \
      "$BASE/schedules/$1/tasks"
  head -c 200 /tmp/task.json; echo
}

# Native layer: platform-side schedule, fires even without any external runner.
SID1="$(make_schedule 'autowake-native' "${NATIVE_MINUTE:-*/5}" '*' '*' '*' '*')"
TASKS1="$(echo "$EXISTING" | jq --arg n 'autowake-native' '[.items[] | select(.name==$n) | .tasks[]] | length')"
if [ "${TASKS1:-0}" = "0" ]; then
  add_task "$SID1" power start 0
  add_task "$SID1" command "$RESTORE_CMD" 60
else
  echo "autowake-native already has $TASKS1 task(s), not adding duplicates"
fi

# On-demand restore used by the GitHub Actions checker.
SID2="$(make_schedule 'restore-now' '0' '0' '31' '2' '*')"
TASKS2="$(echo "$EXISTING" | jq --arg n 'restore-now' '[.items[] | select(.name==$n) | .tasks[]] | length')"
if [ "${TASKS2:-0}" = "0" ]; then
  add_task "$SID2" command "$RESTORE_CMD" 0
else
  echo "restore-now already has $TASKS2 task(s), not adding duplicates"
fi

echo "=== schedules now ==="
api_get "/tenants/$TEAM/servers/$APP/schedules" \
  | jq -r '.items[] | "\(.id) \(.name) active=\(.isActive) next=\(.nextRunAt) tasks=\([.tasks[] | .action + ":" + .payload] | join(" | "))"'
echo "SETUP DONE"
