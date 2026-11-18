# Design decisions

Short records of why the edge looks the way it does. Change a decision by adding a
new entry that says which one it replaces.

## 1. One shared Caddy owns 80/443 (2026-11-15)

Several projects with their own Compose stacks share one VPS, and only one process can
bind 80/443. Each project's original plan had its own Caddy. A single edge container
terminates TLS for all hostnames; projects publish no ports. Rejected: one Caddy per
project on different ports (no shared 443), or a host-level Caddy/nginx (outside
Docker, no reproducible config, harder to back up).

## 2. One proxy network per project (2026-11-15)

A single shared `proxy` network would let any project's containers reach every other
project's web services and make service names ambiguous. Instead each project gets
`proxy-<name>`, and only the edge is attached to all of them. Projects cannot resolve
or reach each other's containers. Adding a project means one network and a ~1 s Caddy
restart, which is acceptable.

## 3. Snippet files, not Docker labels (2026-11-15)

Label-based routing (caddy-docker-proxy, Traefik) needs the Docker socket inside the
proxy, which is root on the host, in the container that faces the internet. Snippet
files keep the socket out of the edge, are reviewable in each project's repo, and are
validated before activation (`install-snippet`). They also make ownership checkable:
a snippet may only proxy to its own project's aliases.

## 4. Fixed addresses: `10.203.<index>.0/24`, edge at `.2` (2026-11-15)

Apps that trust forwarded headers need the exact proxy address (Cadence's
`TRUSTED_PROXY_IPS`), so the edge must have a stable IP per network. Each project
network has a fixed /24 from a registry index; Docker's dynamic allocation is limited
to `.128/25`, so `.2` is never handed to another container. `10.203.0.0/16` is outside
Docker's default pools, and `daemon.json` moves those pools to `172.20.0.0/14`
explicitly so the ranges can never overlap.

## 5. A registry file in git (2026-11-15)

`projects.tsv` is the single source of truth for which projects exist, their index
and their backup retention. Compose cannot loop, so `bin/edge render` generates
`compose.projects.yml` from it, and `.env` sets `COMPOSE_FILE` so a plain
`docker compose` sees both files. Both are committed; the server only pulls.

## 6. Backups orchestrated centrally, produced by projects (2026-11-15)

Every project needs the same restic, retention and alerting, but only the project
knows what a consistent dump of its data is. So projects provide `backup.sh <dir>`
and the edge does the rest: one restic repository, one tag and one retention per
project, one timer, one dead man's switch.

## 7. Honest limit: Docker group membership (2026-11-15)

`deploy` and the admin user are in the `docker` group, which is root-equivalent. The
edge protects projects from each other's **mistakes** and from a compromised
**container**; it does not protect against someone who can run arbitrary commands as
`deploy`. Forced-command keys (one per project) narrow what CI can do. Separating
mutually untrusted operators would need rootless Docker per user or separate VMs.

## 8. Host alarms as a script, not a metrics stack (2026-11-18)

The questions are few and fixed: is memory or disk running out, did a container
restart. node_exporter, cAdvisor and Prometheus would answer them with three more
containers and a few hundred MB of RAM on a small VPS. `edge health` answers them in
Bash every minute and reuses the dead man's switch we already have for backups; the
monitor emails on state changes, so there is no alert routing to run. If we ever need
graphs or history, a metrics stack can replace it without touching projects.
