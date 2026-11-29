#!/bin/sh
# Start script for the API and worker on Railway.
set -u

log() { echo "[railway] $*"; }
notice() {
  log "$1"
  NOTICE_TITLE="FFmpeg can't start" NOTICE_TEXT="$1" exec node /app/railway-notice.mjs
}
is_number() { case "$1" in '' | *[!0-9]*) return 1 ;; *) return 0 ;; esac; }

# A malformed PORT would leave the healthcheck with nothing to reach.
if ! is_number "${PORT:-}"; then
  [ -n "${PORT:-}" ] && log "PORT '${PORT}' is not a number, using 3000"
  export PORT=3000
fi
export NODE_ENV=production

# Memory this service may use, in MB; 0 when it can't be read. Measured on Railway on
# 2026-11-29: a replica runs either as a container, where the cgroup holds the limit, or as
# a small VM. A VM boots with about half its limit (a 1 GB service shows 470 MB of RAM, a
# 2 GB one 982 MB, a 0.5 GB one 726 MB) and is given more as it uses it; its cgroup holds
# the real limit on some boots and does not exist on others. So: the cgroup limit when
# there is one, otherwise the RAM in the machine, with anything under 900 MB counted as
# the smallest size because it can be either a 0.5 GB or a 1 GB service.
limit=$(cat /sys/fs/cgroup/memory.max 2>/dev/null || echo max)
if is_number "$limit"; then cg_mb=$((limit / 1048576)); else cg_mb=0; fi
total_kb=$(awk '/^MemTotal:/ {print $2}' /proc/meminfo 2>/dev/null)
if is_number "${total_kb:-}"; then total_mb=$((total_kb / 1024)); else total_mb=0; fi
if [ "$cg_mb" -gt 0 ] && { [ "$total_mb" -eq 0 ] || [ "$cg_mb" -le $((total_mb * 3)) ]; }; then mem_mb=$cg_mb
elif [ "$total_mb" -gt 0 ] && [ "$total_mb" -lt 900 ]; then mem_mb=476
else mem_mb=$total_mb; fi
cores=$(nproc 2>/dev/null || echo 2)

# Threads per FFmpeg job, from the memory limit (see ffmpeg-shim for why).
if ! is_number "${FFMPEG_THREADS:-}" || [ "${FFMPEG_THREADS}" -lt 1 ]; then
  [ -n "${FFMPEG_THREADS:-}" ] && log "FFMPEG_THREADS '${FFMPEG_THREADS}' is not a positive number, choosing it from the memory limit"
  if [ "$mem_mb" -eq 0 ]; then t=8
  elif [ "$mem_mb" -le 700 ]; then t=1
  elif [ "$mem_mb" -le 1500 ]; then t=2
  elif [ "$mem_mb" -le 3000 ]; then t=4
  elif [ "$mem_mb" -le 6000 ]; then t=8
  else t=16; fi
  [ "$t" -gt "$cores" ] && t=$cores
  export FFMPEG_THREADS=$t
fi

# Jobs at once. Upstream's default of 5 is too many for a small plan.
if ! is_number "${WORKER_CONCURRENCY:-}" || [ "${WORKER_CONCURRENCY}" -lt 1 ]; then
  [ -n "${WORKER_CONCURRENCY:-}" ] && log "WORKER_CONCURRENCY '${WORKER_CONCURRENCY}' is not a positive number, choosing it from the memory limit"
  if [ "$mem_mb" -ne 0 ] && [ "$mem_mb" -le 1500 ]; then export WORKER_CONCURRENCY=1; else export WORKER_CONCURRENCY=2; fi
fi

# Largest upload, in bytes. The API holds an upload in memory while its job runs, so the
# default follows the memory limit. railway-limit.mjs is what enforces it.
if ! is_number "${MAX_FILE_SIZE:-}" || [ "${MAX_FILE_SIZE}" -lt 1 ]; then
  [ -n "${MAX_FILE_SIZE:-}" ] && log "MAX_FILE_SIZE '${MAX_FILE_SIZE}' is not a number of bytes, choosing it from the memory limit"
  if [ "$mem_mb" -ne 0 ] && [ "$mem_mb" -le 700 ]; then export MAX_FILE_SIZE=33554432
  elif [ "$mem_mb" -ne 0 ] && [ "$mem_mb" -le 1500 ]; then export MAX_FILE_SIZE=67108864
  else export MAX_FILE_SIZE=104857600; fi
fi

case "${CACHE_ENABLED:-}" in
  true | false | 1 | 0 | yes | no | on | off) ;;
  *)
    [ -n "${CACHE_ENABLED:-}" ] && log "CACHE_ENABLED '${CACHE_ENABLED}' is not true or false, using false"
    export CACHE_ENABLED=false
    ;;
esac

# Empty S3 values would fail upstream's checks in stateless mode; drop them.
for v in S3_ENDPOINT S3_REGION S3_BUCKET S3_ACCESS_KEY_ID S3_SECRET_ACCESS_KEY S3_PUBLIC_URL S3_PATH_PREFIX CACHE_DIR TEMP_DIR; do
  eval "val=\${$v:-}"
  [ -z "$val" ] && unset "$v"
done

case "${STORAGE_MODE:-}" in
  '') export STORAGE_MODE=stateless ;;
  stateless) ;;
  s3)
    for v in S3_ENDPOINT S3_REGION S3_BUCKET S3_ACCESS_KEY_ID S3_SECRET_ACCESS_KEY S3_PUBLIC_URL; do
      eval "val=\${$v:-}"
      [ -z "$val" ] && notice "STORAGE_MODE is s3 but $v is empty. Fill in every S3_ variable on the FFmpeg service, or set STORAGE_MODE back to stateless, then redeploy."
    done
    ;;
  *) notice "STORAGE_MODE is '${STORAGE_MODE}'. Set it to stateless or s3 on the FFmpeg service and redeploy." ;;
esac

# The API hands the worker a path on this container's disk, so the two must share one queue
# that no other container reads: with a Redis service shared across a redeploy, the old
# container's worker took jobs whose files only the new one had. So Redis runs in here.
# REDIS_URL is only for someone who wants an outside Redis anyway.
redis_cmd=""
case "${REDIS_URL:-}" in
  '')
    export REDIS_URL=redis://127.0.0.1:6379
    redis_cmd="redis-server --bind 127.0.0.1 --port 6379 --save '' --appendonly no --dir /tmp"
    ;;
  redis://* | rediss://*) log "REDIS_URL is set, so the built-in Redis is not started" ;;
  *) notice "REDIS_URL is not a redis:// address. Empty it on the FFmpeg service to use the built-in Redis, then redeploy." ;;
esac

# Without a token anyone with the address could run conversions on this service.
if [ -z "${AUTH_TOKEN:-}" ]; then
  AUTH_TOKEN=$(head -c 48 /dev/urandom | od -An -tx1 | tr -d ' \n' | head -c 48)
  export AUTH_TOKEN
  log "AUTH_TOKEN is empty, so the API uses this generated token until you set one: $AUTH_TOKEN"
  log "The web UI reads the variable, not this token: set AUTH_TOKEN on the FFmpeg service to make the two match."
fi

log "sized for ${mem_mb} MB of memory (cgroup limit ${cg_mb}, machine ${total_mb}; 0 = unknown), ${cores} cores: FFMPEG_THREADS=${FFMPEG_THREADS}, WORKER_CONCURRENCY=${WORKER_CONCURRENCY}, MAX_FILE_SIZE=$((MAX_FILE_SIZE / 1048576)) MB"

# Upstream starts both processes with concurrently and no restarts, so a killed worker left
# the API accepting jobs that nothing ran. Each process here is restarted when it dies, and
# all of them stop on SIGTERM so a redeploy ends the old container cleanly.
flag=/tmp/railway-stopping
rm -f "$flag" /tmp/railway-*.pid
supervise() { # name, command
  while :; do
    sh -c "$2" &
    echo $! > "/tmp/railway-$1.pid"
    wait $!
    code=$?
    [ -f "$flag" ] && exit 0
    log "$1 stopped (status $code), starting it again in 3 s"
    sleep 3
    [ -f "$flag" ] && exit 0
  done
}
stop() {
  touch "$flag"
  for f in /tmp/railway-*.pid; do kill -TERM "$(cat "$f" 2>/dev/null)" 2>/dev/null; done
}
trap stop TERM INT

ready=":"
loops=""
if [ -n "$redis_cmd" ]; then
  # The API and the worker wait for the built-in Redis to answer before they start.
  ready="until redis-cli -h 127.0.0.1 ping >/dev/null 2>&1; do sleep 0.3; done"
  supervise redis "exec $redis_cmd" &
  loops="$loops $!"
fi
supervise server "$ready; exec node --import /app/railway-limit.mjs ./apps/server/dist/server.js" &
loops="$loops $!"
supervise worker "$ready; exec node ./apps/worker/dist/worker.js" &
loops="$loops $!"

# wait returns early when a signal arrives, so keep waiting until every loop has ended.
alive() { for l in $loops; do kill -0 "$l" 2>/dev/null && return 0; done; return 1; }
while alive; do
  wait
  [ -f "$flag" ] || sleep 1
done
exit 0
