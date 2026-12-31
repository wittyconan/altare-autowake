#!/bin/sh
# Altare sandbox state monitor: heartbeat + shutdown/pause/freeze accounting.
# Heartbeat every 15s; on (re)start compares last heartbeat to classify the gap:
#   boot_id/hostname changed -> whole-machine stop/rebuild
#   same boot, wall clock jumped >> uptime -> pause/hibernate freeze
# Events appended to /var/log/altare-state/events.log (Beijing time).
DIR=/var/log/altare-state
mkdir -p "$DIR"
HB="$DIR/heartbeat"
EV="$DIR/events.log"
fmt() { TZ='CST-8' date -d "@$1" '+%F %T' 2>/dev/null || TZ='CST-8' date -r "$1" '+%F %T'; }
boot_id() { cat /proc/sys/kernel/random/boot_id 2>/dev/null || echo unknown; }
up_s() { cut -d. -f1 /proc/uptime; }

if [ -f "$HB" ]; then
  read P_EPOCH P_UP P_BOOT P_HOST < "$HB"
  NOW=$(date +%s); UP=$(up_s); BOOT=$(boot_id); HOST=$(hostname)
  GAP=$((NOW - P_EPOCH))
  if [ "$BOOT" != "$P_BOOT" ] || [ "$HOST" != "$P_HOST" ]; then
    TYPE="whole-machine-stop/rebuild"
  elif [ "$GAP" -gt 45 ]; then
    TYPE="pause/hibernate-freeze"
  else
    TYPE="monitor-restart-no-outage"
  fi
  if [ "$GAP" -gt 45 ] || [ "$BOOT" != "$P_BOOT" ]; then
    echo "[$(fmt $NOW) CST] resume type=$TYPE last_heartbeat=$(fmt $P_EPOCH) resumed=$(fmt $NOW) gap=${GAP}s old_host=$P_HOST new_host=$HOST old_uptime=${P_UP}s new_uptime=${UP}s" >> "$EV"
  fi
fi

P_EPOCH=$(date +%s); P_UP=$(up_s)
while true; do
  NOW=$(date +%s); UP=$(up_s)
  WALL_D=$((NOW - P_EPOCH)); UP_D=$((UP - P_UP))
  if [ "$WALL_D" -gt 45 ] && [ $((WALL_D - UP_D)) -gt 30 ]; then
    echo "[$(fmt $NOW) CST] freeze type=pause/hibernate duration~$((WALL_D - UP_D))s frozen_after=$(fmt $P_EPOCH) resumed=$(fmt $NOW) host=$(hostname)" >> "$EV"
  fi
  echo "$NOW $UP $(boot_id) $(hostname)" > "$HB.tmp" && mv "$HB.tmp" "$HB"
  P_EPOCH=$NOW; P_UP=$UP
  sleep 15
done
