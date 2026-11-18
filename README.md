# edge

The shared front door of Kevin's VPS: one Caddy that terminates TLS for every
project, a private network per project, and the server baseline and backup tooling
they all share. Projects live in their own repositories with their own Compose
stacks and never need to know about each other.

```mermaid
flowchart LR
    internet([Internet]) -- "80/443" --> caddy

    subgraph VPS["VPS · Ubuntu 24.04 · ufw + hoster firewall"]
      caddy["edge-caddy<br/>TLS, routing<br/>(this repo)"]
      subgraph pa["proxy-cadence · 10.203.1.0/24"]
        ca["cadence-web<br/>cadence-api"]
      end
      subgraph pb["proxy-tablo · 10.203.2.0/24"]
        tb["tablo-web<br/>tablo-convex"]
      end
      ca --- cint[("cadence internal:<br/>postgres, solver")]
      tb --- tint[("tablo internal:<br/>postgres")]
      timer[["edge-backup.timer<br/>restic → S3"]]
      health[["edge-health.timer<br/>memory, disk, restarts"]]
    end

    caddy --> ca
    caddy --> tb
```

Only the edge publishes ports. It sits on every project's network; projects sit only
on their own, so they cannot reach each other. Each project ships its routing as a
Caddy snippet that the edge validates before activating.

## Onboarding a new service

1. `bin/edge project add <name>`, commit, push.
2. In the project: copy [`templates/project/`](templates/project/) to `infra/prod/`,
   replace `myapp`, and run `bin/edge check <name> -f infra/prod/compose.yaml`.
3. On the server: DNS, `git pull && bin/edge apply`, `/opt/<name>/env/`, deploy key.
4. Deploy. `bin/edge status` and the checklist in the guide confirm it.

The full guide is [docs/onboarding.md](docs/onboarding.md), and the rules a project
must follow are in [docs/contract.md](docs/contract.md).

## Documentation

| Read | When |
|---|---|
| [docs/onboarding.md](docs/onboarding.md) | Adding (or removing) a project or a staging environment |
| [docs/contract.md](docs/contract.md) | Writing a project's Compose file, Caddy snippet, deploy or backup script |
| [docs/server-baseline.md](docs/server-baseline.md) | Setting up or re-verifying the server |
| [docs/operations.md](docs/operations.md) | Commands, logs, backups and restores, capacity, troubleshooting |
| [docs/decisions.md](docs/decisions.md) | Why it is built this way |

## Layout

```
compose.yml             the edge stack (Caddy only)
compose.projects.yml    GENERATED from projects.tsv: one network + fixed IP per project
projects.tsv            registry: name, index, backup retention
Caddyfile               global options; imports snippets/ and sites/
snippets/common.caddy   edge-headers, edge-compress, edge-deny for project snippets
sites/                  installed project snippets (not in git; owned by the projects)
staging/                scratch space for snippet validation (not in git)
bin/edge                the CLI: registry, apply, install-snippet, check, status, backup, health
host/                   config files for the server baseline (ssh, docker, apt, systemd…)
templates/project/      starting point for a new project's infra/prod/
```

## Registered projects

| Project | Index | Edge address | Repository |
|---|---|---|---|
| cadence | 1 | 10.203.1.2 | krieger2501/cadence |
| tablo | 2 | 10.203.2.2 | krieger2501/tablo |

`projects.tsv` is authoritative; `bin/edge list` prints the current state.
