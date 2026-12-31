#!/usr/bin/env bash
# Altare sandbox external auto-wake: health-check net3 + Pansou,
# if down -> Altare API power start -> run restore schedule -> verify.
# Required env: ALTARE_TOKEN, ALTARE_APP_NAME (or ALTARE_APP_ID)
# Optional env: TG_BOT_TOKEN, TG_CHAT_ID, HEALTH_URL, BOND_URL, API_BASE
set -u

API_BASE="${API_BASE:-https://console.altare.gg/api}"
HEALTH_URL="${HEALTH_URL:-https://net3.982694.xyz/vless-argo}"
BOND_URL="${BOND_URL:-https://982694.bond/}"
RESTORE_SCHEDULE_NAME="${RESTORE_SCHEDULE_NAME:-restore-now}"
WAIT_START="${WAIT_START:-45}"
VERIFY_TRIES="${VERIFY_TRIES:-12}"
VERIFY_SLEEP="${VERIFY_SLEEP:-15}"

log() { echo "[$(date -u '+%F %T UTC')] $*"; }

notify() {
  [ -n "${TG_BOT_TOKEN:-}" ] && [ -n "${TG_CHAT_ID:-}" ] || return 0
  curl -sS -m 15 -o /dev/null \
    "https://api.telegram.org/bot${TG_BOT_TOKEN}/sendMessage" \
    --data-urlencode "chat_id=${TG_CHAT_ID}" \
    --data-urlencode "text=$1" || true
}

http_code() { curl -k -sS -o /dev/null -w '%{http_code}' -m 15 "$1" 2>/dev/null || echo 000; }

healthy() {
  local n b
  n="$(http_code "$HEALTH_URL")"
  b="$(http_code "$BOND_URL")"
  log "health net3=$n bond=$b (want 400/200)"
  [ "$n" = "400" ] && [ "$b" = "200" ]
}

# 1) Health check with retries: one transient timeout must not trigger a wake.
for i in 1 2 3; do
  if healthy; then
    log "OK, nothing to do."
    exit 0
  fi
  [ "$i" -lt 3 ] && sleep 10
done
log "Unhealthy after 3 checks, waking sandbox..."

# 2) Altare API: find team + app.
[ -n "${ALTARE_TOKEN:-}" ] || { log "ERROR: ALTARE_TOKEN not set"; exit 1; }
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
[ -n "$TEAM" ] || { log "ERROR: cannot get team id (token invalid?)"; notify "Altare autowake: token invalid, cannot wake."; exit 1; }

APP="${ALTARE_APP_ID:-}"
if [ -z "$APP" ]; then
  [ -n "${ALTARE_APP_NAME:-}" ] || { log "ERROR: set ALTARE_APP_NAME or ALTARE_APP_ID"; exit 1; }
  APP="$(api_get "/tenants/$TEAM/servers" \
    | jq -r --arg n "$ALTARE_APP_NAME" '.items[] | select(.name==$n) | .id' | head -1)"
fi
[ -n "$APP" ] || { log "ERROR: app '${ALTARE_APP_NAME:-}' not found"; notify "Altare autowake: app not found."; exit 1; }
log "team/app resolved."

# 3) Power start (202 = queued on a full node, still fine).
CODE="$(curl -sS -m 20 -o /tmp/power.json -w '%{http_code}' -X POST \
  -H "$AUTH" -H 'Content-Type: application/json' \
  -d '{"signal":"start"}' \
  "$API_BASE/tenants/$TEAM/servers/$APP/power" || echo 000)"
log "power start -> HTTP $CODE $(cat /tmp/power.json 2>/dev/null | head -c 200)"
sleep "$WAIT_START"

# 4) Run the restore schedule (console command: crond + watchdog).
SID="$(api_get "/tenants/$TEAM/servers/$APP/schedules" \
  | jq -r --arg n "$RESTORE_SCHEDULE_NAME" '.items[] | select(.name==$n) | .id' | head -1)"
if [ -n "$SID" ]; then
  CODE="$(curl -sS -m 20 -o /dev/null -w '%{http_code}' -X POST \
    -H "$AUTH" -H 'Content-Type: application/json' -d '{}' \
    "$API_BASE/tenants/$TEAM/servers/$APP/schedules/$SID/run" || echo 000)"
  log "restore schedule run -> HTTP $CODE"
else
  log "WARN: schedule '$RESTORE_SCHEDULE_NAME' not found; run setup mode first."
fi

# 5) Verify recovery.
for i in $(seq 1 "$VERIFY_TRIES"); do
  sleep "$VERIFY_SLEEP"
  if healthy; then
    log "Recovered."
    notify "Altare sandbox was down and has been auto-woken. net3 + 982694.bond OK."
    exit 0
  fi
  log "verify $i/$VERIFY_TRIES not yet healthy"
done

log "ERROR: still unhealthy after wake attempt."
notify "Altare autowake FAILED: sandbox still down after power start + restore. Check panel."
exit 1
