# AGENTS.md

Instructions for coding agents working in this repository or onboarding another
repository onto it. Humans: start with [README.md](README.md).

## What this repo is

The shared Caddy edge, network registry, server baseline and backup orchestration
for one VPS. Projects are separate repositories; this repo never contains a
project's routes, images or secrets.

## Rules

1. **The contract is normative.** [docs/contract.md](docs/contract.md) defines what
   projects must do (C1–C10, E1–E7, B1–B4, D1–D4). If you change behaviour of
   `bin/edge`, update the contract and [docs/operations.md](docs/operations.md) in
   the same commit, and add an entry to [docs/decisions.md](docs/decisions.md) for
   any design change.
2. **Never hand-edit `compose.projects.yml`.** Change `projects.tsv` through
   `bin/edge project add|remove`, which re-renders it. Commit both.
3. **Never reuse or renumber an index.** Apps hard-code the edge address derived
   from it.
4. **No project sites in this repo.** `Caddyfile` holds global options only;
   `snippets/` holds reusable `edge-*` snippets only.
5. **Nothing here may require the Docker socket inside a container.**
6. **No secrets in git.** `.env`, `/etc/edge/*` and project `env/` files stay on the
   server; examples document every variable.
7. `bin/edge` is Bash with `set -euo pipefail` and must pass `shellcheck`.
   Keep it dependency-light: Bash, coreutils, awk, jq, docker, restic, curl.

## Onboarding another repository

Follow [docs/onboarding.md](docs/onboarding.md). In the project repository, create
`infra/prod/` from [templates/project/](templates/project/) and iterate until
`bin/edge check <name> -f infra/prod/compose.yaml` reports no `FAIL`. Do not add a
Caddy container or public ports to the project.

## Checks before committing

```sh
shellcheck bin/edge templates/project/bin/*.sh
bin/edge render && git diff --exit-code compose.projects.yml
for f in templates/project/env/*.env.example; do cp "$f" "${f%.example}"; done
IMAGE_TAG=x bin/edge check myapp -f templates/project/compose.yaml
```
