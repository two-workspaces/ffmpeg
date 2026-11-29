#!/bin/sh
# Start script for the web UI on Railway.
set -u

log() { echo "[railway] $*"; }
notice() {
  log "$1"
  NOTICE_TITLE="FFmpeg Web can't start" NOTICE_TEXT="$1" exec node /app/railway-notice.mjs
}

case "${PORT:-}" in
  '' | *[!0-9]*)
    [ -n "${PORT:-}" ] && log "PORT '${PORT}' is not a number, using 3000"
    export PORT=3000
    ;;
esac
export NODE_ENV=production

case "${BACKEND_URL:-}" in
  http://* | https://*) ;;
  *) notice "BACKEND_URL is missing or is not an http address. Restore it on the FFmpeg Web service (the template points it at the FFmpeg service) and redeploy." ;;
esac

# The page adds the API token to every request, so without a password it would hand the
# API to anyone with the address.
if [ -z "$(printf %s "${WEB_PASSWORD:-}" | tr -d '[:space:]')" ]; then
  WEB_PASSWORD=$(head -c 24 /dev/urandom | od -An -tx1 | tr -d ' \n' | head -c 24)
  export WEB_PASSWORD
  log "WEB_PASSWORD is empty, so the page uses this generated password until you set one: $WEB_PASSWORD"
fi

exec node .output/server/index.mjs
