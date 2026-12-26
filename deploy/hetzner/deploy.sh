#!/usr/bin/env bash
# Releases the API in this working tree to the Hetzner server. Run from the repo root:
#   bash deploy/hetzner/deploy.sh
#
# Uploads the source (never env files) and builds on the server, held to one CPU at low priority
# and capped memory so the other apps there keep running normally. If the new release is not
# healthy, the previous one is started again (migrations stay applied).
# Old images and releases/ folders stay on the server: clear them out by hand now and then.
set -euo pipefail
SERVER=${SERVER:-root@5.222.7.137}
release=$(date -u +%Y%m%d%H%M%S)
tar -cz \
  --exclude=node_modules --exclude=dist --exclude='.env' --exclude='.env.*' --exclude=storage \
  --exclude=storage-test --exclude=generated --exclude=coverage --exclude='*.tsbuildinfo' \
  package.json pnpm-workspace.yaml pnpm-lock.yaml .npmrc .dockerignore packages/shared apps/api |
  ssh "$SERVER" "mkdir -p /opt/vicinity/releases/$release && tar -xz -C /opt/vicinity/releases/$release"
ssh "$SERVER" bash -s -- "$release" <<'REMOTE'
set -euo pipefail
cd /opt/vicinity
echo "Building $1"
docker build --cpuset-cpus 1 --cpu-shares 256 --memory 1800m --memory-swap 3g \
  -f "releases/$1/apps/api/Dockerfile" -t "vicinity-api:$1" "releases/$1" > "releases/$1/build.log" 2>&1 ||
  { tail -40 "releases/$1/build.log"; exit 1; }
previous=$(sed -n 's/^RELEASE=//p' .env 2>/dev/null || true)
if [ -n "$previous" ]; then ./backup.sh; fi
echo "RELEASE=$1" > .env
if docker compose up -d --wait --wait-timeout 240 api; then
  echo "Release $1 is healthy"
else
  docker compose logs --tail 40 api
  if [ -n "$previous" ]; then
    echo "RELEASE=$previous" > .env
    docker compose up -d api
    echo "Rolled back to $previous"
  fi
  exit 1
fi
REMOTE
