#!/usr/bin/env bash
# Altare sandbox external auto-wake via official altr CLI
# (console.altare.gg API is Cloudflare-challenged from GitHub runners;
#  altr is the official CI path).
# Required env: ALTARE_TOKEN, ALTARE_APP_NAME
# Optional env: TG_BOT_TOKEN, TG_CHAT_ID, HEALTH_URL, BOND_URL
set -u

HEALTH_URL="${HEALTH_URL:-https://net3.982694.xyz/vless-argo}"
BOND_URL="${BOND_URL:-https://982694.bond/}"
RESTORE_CMD="${RESTORE_CMD:-sh -c 'pgrep -f crond >/dev/null 2>&1 || crond -b -l 8; /usr/local/bin/altare-watchdog.sh'}"
WAIT_START="${WAIT_START:-45}"
VERIFY_TRIES="${VERIFY_TRIES:-18}"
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

for i in 1 2 3; do
  if healthy; then
    log "OK, nothing to do."
    exit 0
  fi
  [ "$i" -lt 3 ] && sleep 10
done
log "Unhealthy after 3 checks, waking sandbox..."

[ -n "${ALTARE_TOKEN:-}" ] || { log "ERROR: ALTARE_TOKEN not set"; exit 1; }
[ -n "${ALTARE_APP_NAME:-}" ] || { log "ERROR: ALTARE_APP_NAME not set"; exit 1; }
command -v altr >/dev/null 2>&1 || { log "ERROR: altr CLI not installed"; exit 1; }

log "altr server start $ALTARE_APP_NAME"
timeout 90 altr server start "$ALTARE_APP_NAME" || log "WARN: altr start returned non-zero (may already be running/queued)"
sleep "$WAIT_START"

log "altr server cmd (restore)"
timeout 60 altr server cmd "$ALTARE_APP_NAME" "$RESTORE_CMD" \
  || log "WARN: altr cmd failed (scope?); native schedule restore will cover within its interval"

for i in $(seq 1 "$VERIFY_TRIES"); do
  sleep "$VERIFY_SLEEP"
  if healthy; then
    log "Recovered."
    notify "Altare sandbox was down and has been auto-woken. net3 + 982694.bond OK."
    exit 0
  fi
  # Keep nudging restore while waiting (idempotent).
  if [ $((i % 4)) -eq 0 ]; then
    timeout 60 altr server cmd "$ALTARE_APP_NAME" "$RESTORE_CMD" || true
  fi
  log "verify $i/$VERIFY_TRIES not yet healthy"
done

log "ERROR: still unhealthy after wake attempt."
notify "Altare autowake FAILED: sandbox still down after altr start + restore. Check panel."
exit 1
