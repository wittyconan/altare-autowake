#!/usr/bin/env bash
# Altare sandbox external auto-wake, GitHub-standalone, minimal resource.
# Normal mode: one health check; only on failure confirm x3 then altr start.
# Adaptive mode: if state/history.csv shows >=2 real outages in the current
# UTC hour (+-1h) within 30 days, watch closely for ~12 min (check/60s,
# wake on first confirmed failure) instead of waiting for the next cron.
# Restore command runs via Altare native Schedule autowake-native (every 5m);
# altr server cmd is Unauthorized even with servers:console scope.
# Events are appended to state/history.csv; workflow commits it when changed.
set -u

HEALTH_URL="${HEALTH_URL:-https://net3.982694.xyz/vless-argo}"
BOND_URL="${BOND_URL:-https://982694.bond/}"
HISTORY="${HISTORY:-state/history.csv}"
ALTR_SHA256="0e49491a01d6d9295ddb545b0396b02ae513f99174a65d536a64558b681818b4"

log() { echo "[$(date -u '+%F %T UTC')] $*"; }
http_code() { curl -k -sS -o /dev/null -w '%{http_code}' -m 12 "$1" 2>/dev/null || echo 000; }
healthy() {
  local n b; n="$(http_code "$HEALTH_URL")"; b="$(http_code "$BOND_URL")"
  log "health net3=$n bond=$b (want 400/200)"
  [ "$n" = "400" ] && [ "$b" = "200" ]
}
record() { # event detail
  mkdir -p "$(dirname "$HISTORY")"
  [ -f "$HISTORY" ] || echo "epoch,event,detail" > "$HISTORY"
  echo "$(date +%s),$1,$2" >> "$HISTORY"
}
notify() {
  [ -n "${TG_BOT_TOKEN:-}" ] && [ -n "${TG_CHAT_ID:-}" ] || return 0
  curl -sS -m 12 -o /dev/null "https://api.telegram.org/bot${TG_BOT_TOKEN}/sendMessage" \
    --data-urlencode "chat_id=${TG_CHAT_ID}" --data-urlencode "text=$1" || true
}
ensure_altr() {
  command -v altr >/dev/null 2>&1 && return 0
  if [ -x bin/altr ]; then export PATH="$PWD/bin:$PATH"; return 0; fi
  # Sparse checkout path: fetch vendored binary only when actually needed.
  mkdir -p bin
  curl -fsSL -m 60 -o bin/altr \
    "https://raw.githubusercontent.com/${GITHUB_REPOSITORY:-wittyconan/altare-autowake}/main/bin/altr" || return 1
  echo "$ALTR_SHA256  bin/altr" | sha256sum -c - >/dev/null || return 1
  chmod +x bin/altr; export PATH="$PWD/bin:$PATH"
}
wake_and_verify() {
  local down_since="$1"
  [ -n "${ALTARE_TOKEN:-}" ] && [ -n "${ALTARE_APP_NAME:-}" ] || { log "ERROR: token/app not set"; return 1; }
  ensure_altr || { log "ERROR: altr unavailable"; record wake-failed altr-unavailable; return 1; }
  log "altr server start $ALTARE_APP_NAME"
  timeout 90 altr server start "$ALTARE_APP_NAME" || log "WARN: start non-zero (queued/already running?)"
  local i
  for i in $(seq 1 24); do
    sleep 15
    if healthy; then
      log "Recovered."
      record recovered "down_detected_epoch=$down_since"
      notify "Altare sandbox was down and has been auto-woken. net3 + 982694.bond OK."
      return 0
    fi
    # Native schedule restores services; nudge start again midway.
    [ "$i" = "8" ] && timeout 90 altr server start "$ALTARE_APP_NAME" || true
    log "verify $i/24 not yet healthy"
  done
  log "ERROR: still unhealthy after wake attempt."
  record wake-failed still-unhealthy
  notify "Altare autowake FAILED: sandbox still down after altr start. Check panel."
  return 1
}
confirm_down() { # 2 more checks, 10s apart
  sleep 10; healthy && return 1
  sleep 10; healthy && return 1
  return 0
}

# --- adaptive risk window from history ---
RISKY=0
if [ -f "$HISTORY" ]; then
  NOW=$(date +%s); HOUR=$(date -u +%H); HOUR=$((10#$HOUR))
  COUNT=$(awk -F, -v now="$NOW" -v h="$HOUR" '
    $2=="down" && now-$1 < 2592000 {
      eh = int(($1 % 86400) / 3600); d = eh - h; if (d<0) d=-d; if (d>12) d=24-d
      if (d<=1) c++
    } END { print c+0 }' "$HISTORY")
  log "adaptive: $COUNT past outages near UTC hour $HOUR (30d)"
  [ "$COUNT" -ge 2 ] && RISKY=1
fi

if [ "$RISKY" = "1" ] && [ "${FORCE_NORMAL:-0}" != "1" ]; then
  log "adaptive intensive watch ~12min (check/60s)"
  for i in $(seq 1 12); do
    if healthy; then [ "$i" -lt 12 ] && sleep 60; continue; fi
    DOWN_SINCE=$(date +%s)
    if confirm_down; then
      record down "adaptive-watch"
      wake_and_verify "$DOWN_SINCE"; exit $?
    fi
  done
  log "OK through risky window."
  exit 0
fi

if healthy; then log "OK, nothing to do."; exit 0; fi
DOWN_SINCE=$(date +%s)
if ! confirm_down; then log "Transient blip, healthy again."; exit 0; fi
record down "normal-check"
wake_and_verify "$DOWN_SINCE"
