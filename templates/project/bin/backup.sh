#!/usr/bin/env bash
# Backup hook for a project behind the edge. Copy to your repo
# (e.g. infra/prod/bin/backup.sh) and adapt it; deploy.sh ships it to /opt/<name>/bin/.
#
# Contract (docs/contract.md, B1–B4):
#   - `bin/edge backup` runs this nightly as root:  backup.sh <output-dir>
#   - Write everything a restore needs into <output-dir>, then exit 0.
#   - Do not upload, encrypt or prune: the edge does that with restic,
#     tagged with the project name and using its retention from projects.tsv.
#   - Exit non-zero on any error; the edge reports it to the backup monitor.
set -euo pipefail

out="${1:?usage: backup.sh <output-dir>}"
cd /opt/myapp # ADAPT

# Consistent logical dump of each database (custom format, restore with pg_restore).
docker compose exec -T postgres pg_dump -U postgres -Fc myapp >"$out/myapp.dump" # ADAPT

# Server-side configuration and secrets needed to rebuild the deployment.
cp -a compose.yaml edge.caddy .env "$out/"
cp -a env "$out/env"

# Sanity check: an empty dump is a failed backup.
[ -s "$out/myapp.dump" ]
