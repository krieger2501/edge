#!/usr/bin/env bash
# Deploy script for a project behind the edge. Copy to your repo
# (e.g. infra/prod/bin/deploy.sh) and adapt the lines marked "ADAPT".
#
# It is the forced command of this project's CI deploy key on the server:
#   command="/opt/myapp/bin/deploy.sh",restrict ssh-ed25519 AAAA… ci-myapp
# CI calls it like this (the config tarball comes in on stdin):
#   tar -czf - -C infra/prod . | ssh deploy@server <git-sha>
# The tarball contains this script too, so the next deploy runs the new version.
set -euo pipefail

NAME="myapp"                                  # ADAPT: project name in projects.tsv
DIR="/opt/$NAME"
EDGE="/opt/edge/bin/edge"
HEALTH_URL="https://myapp.example.de/healthz" # ADAPT: public health endpoint

rollback() {
  echo "deploy failed, rolling back" >&2
  trap - ERR
  if [ -e .prev/compose.yaml ]; then
    cp -a .prev/. .
    docker compose up -d --remove-orphans || true
    if [ -f edge.caddy ]; then "$EDGE" install-snippet "$NAME" edge.caddy || true; fi
  fi
  exit 1
}

main() {
  local sha="${SSH_ORIGINAL_COMMAND:-${1:-}}" f
  [[ $sha =~ ^[0-9a-f]{7,40}$ ]] || { echo "usage: deploy.sh <git-sha> < config.tar.gz" >&2; exit 2; }

  cd "$DIR"
  exec 8>"$DIR/.deploy.lock"
  flock -n 8 || { echo "another deploy of $NAME is running" >&2; exit 1; }

  # 1. Keep the running release so a failure can roll back to it.
  rm -rf .prev && mkdir .prev
  for f in compose.yaml edge.caddy .env bin; do
    if [ -e "$f" ]; then cp -a "$f" .prev/; fi
  done
  trap rollback ERR

  # 2. Unpack the new config. Secrets in env/ are never part of the tarball.
  tar -xzf - --no-same-owner --exclude=./env --exclude=env
  printf 'IMAGE_TAG=%s\n' "$sha" >.env

  # 3. Refuse configs that break the edge contract, then roll out.
  "$EDGE" check "$NAME" -f compose.yaml
  docker compose pull --quiet
  # docker compose run --rm web node dist/migrate.js   # ADAPT: migrations (expand/contract)
  docker compose up -d --remove-orphans --wait
  "$EDGE" install-snippet "$NAME" edge.caddy
  curl -fsS --retry 10 --retry-delay 3 --retry-all-errors -o /dev/null "$HEALTH_URL"

  trap - ERR
  echo "deployed $NAME $sha"
}

# Everything runs inside main, so bash has parsed the whole file before the tarball
# replaces it on disk.
main "$@"
