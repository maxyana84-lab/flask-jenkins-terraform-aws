#!/bin/bash
# Runs ON THE APP HOST. Jenkins streams it over SSH:
#
#   ssh deploy@APP_HOST bash -s -- deploy <image> <color> <port> <version> < deploy/remote_deploy.sh
#   ssh deploy@APP_HOST bash -s -- stop <color>                          < deploy/remote_deploy.sh
#
# deploy: pull the image, (re)start container "app-<color>" on <port>, and
#         wait until its /health reports <version>. Exits non-zero (and
#         removes the broken container) if it never gets healthy.
# stop:   stop container "app-<color>" (kept on disk for a quick rollback).
set -euo pipefail

CONTAINER_PORT=8000
HEALTH_TIMEOUT=60 # seconds

usage() {
  echo "usage: $0 deploy <image> <color> <port> <version> | stop <color>" >&2
  exit 2
}

check_color() {
  case "$1" in
    blue|green) ;;
    *) echo "color must be blue or green, got '$1'" >&2; exit 2 ;;
  esac
}

health_version() {
  curl -fsS --max-time 2 "http://127.0.0.1:$1/health" 2>/dev/null \
    | python3 -c 'import json,sys; print(json.load(sys.stdin).get("version",""))' 2>/dev/null \
    || true
}

deploy() {
  local image=$1 color=$2 port=$3 version=$4
  local name="app-$color"
  check_color "$color"

  echo ">> Pulling $image"
  docker pull "$image"

  echo ">> Starting $name on port $port"
  docker rm -f "$name" >/dev/null 2>&1 || true
  docker run -d \
    --name "$name" \
    --restart unless-stopped \
    --label "app.color=$color" \
    --label "app.version=$version" \
    -p "$port:$CONTAINER_PORT" \
    "$image" >/dev/null

  echo ">> Waiting for $name to report version $version"
  local deadline=$((SECONDS + HEALTH_TIMEOUT)) current=""
  while [ $SECONDS -lt $deadline ]; do
    current=$(health_version "$port")
    if [ "$current" = "$version" ]; then
      echo ">> $name is healthy (version $current)"
      return 0
    fi
    sleep 2
  done

  echo "!! $name did not become healthy within ${HEALTH_TIMEOUT}s (last version: '${current}')" >&2
  docker logs --tail 50 "$name" >&2 || true
  docker rm -f "$name" >/dev/null 2>&1 || true
  return 1
}

stop() {
  local color=$1
  check_color "$color"
  if docker ps -q --filter "name=^app-$color$" | grep -q .; then
    echo ">> Stopping app-$color"
    docker stop "app-$color" >/dev/null
  else
    echo ">> app-$color is not running, nothing to stop"
  fi
  # Keep the disk tidy: drop images no container uses any more.
  docker image prune -af --filter "until=24h" >/dev/null || true
}

case "${1:-}" in
  deploy) [ $# -eq 5 ] || usage; deploy "$2" "$3" "$4" "$5" ;;
  stop)   [ $# -eq 2 ] || usage; stop "$2" ;;
  *)      usage ;;
esac
