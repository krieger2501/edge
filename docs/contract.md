# The edge contract

Every project behind the edge follows these rules. They are what lets several
independent repos share one server without knowing about each other. Rule IDs are
referenced by `bin/edge` messages and the templates in [`templates/project/`](../templates/project/).

**MUST** rules are enforced (`bin/edge check` for Compose, `bin/edge install-snippet`
for Caddy) or break other projects if ignored. **SHOULD** rules are warnings.

Throughout, `<name>` is the project's name in [`projects.tsv`](../projects.tsv):
lowercase letters, digits and `-`, 2–32 characters, starting with a letter. Staging
is its own project (`<name>-staging`).

## Compose (C)

| ID | Rule | Level |
|---|---|---|
| C1 | The Compose file sets `name: <name>`. The server directory is `/opt/<name>/`. Volume, network and container names derive from it, so two projects can both have a `postgres` service and a `pg_data` volume. | MUST |
| C2 | Every service the edge talks to joins the proxy network with an alias `<name>-<service>` (e.g. `tablo-web`). Never rely on the plain service name across the proxy network: Caddy sees every project's network, and a bare `web` would be ambiguous. | MUST |
| C3 | The project joins exactly one proxy network, `proxy-<name>`, declared as `external: true` (it is created by `bin/edge apply`). It never joins another project's `proxy-*` network. | MUST |
| C4 | No service publishes a port on a public interface. Admin tools may bind to loopback (`127.0.0.1:PORT:PORT`) and are used through an SSH tunnel. Use the project's loopback range, `20000 + 100 × index` and the nine ports after it (`bin/edge list` prints it; index 2 → `20200–20209`), so ports never collide. | MUST |
| C5 | Databases, caches and internal services live only on a project-internal network (`internal: true`), never on the proxy network. | SHOULD (warned) |
| C6 | No `privileged`, no `network_mode: host`, no `pid: host`, no Docker socket mount. Each of these gives the container control over the host and therefore over every other project. | MUST |
| C7 | Every service has a restart policy and a memory limit, and images are pinned (git SHA, version or digest; not `latest`). The server is shared: an unlimited container can starve all others. | SHOULD (warned) |
| C8 | An `internal: true` network has no route to the internet. A service that needs egress (SMTP, external APIs, web push, image pulls at runtime) joins the proxy network as well. | Note |
| C9 | If the app trusts a reverse proxy for client IPs (`X-Forwarded-For`), it trusts exactly one address: the edge on its network, printed by `bin/edge ip <name>` (`10.203.<index>.2`). Nothing else on the proxy network may send forwarded headers. | MUST |
| C10 | Every service sets `security_opt: [no-new-privileges:true]`, and everything except database images also `cap_drop: [ALL]`. An app that is taken over then cannot become root in its container. Add `read_only: true` with a `tmpfs` for `/tmp` where the app allows it. | SHOULD (warned) |

## Caddy snippet (E)

| ID | Rule | Level |
|---|---|---|
| E1 | The project ships one snippet file (usually `infra/prod/edge.caddy`) that contains only site blocks for its own hostnames. No global options block, no `import` of files outside `/etc/caddy/snippets/`. | MUST |
| E2 | Each hostname belongs to exactly one project (Caddy refuses duplicates). DNS points to the server (an A record, no AAAA, see [decisions](decisions.md#11-ipv4-only-2026-12-29)) before the snippet is first installed, or certificate issuance fails. | MUST |
| E3 | Snippets the project defines itself are named `(<name>-…)`. Names starting with `edge-` are reserved for [`snippets/common.caddy`](../snippets/common.caddy). | MUST |
| E4 | `reverse_proxy` targets only the project's own aliases: `<name>-<service>:<port>`. Ownership is by the longest registered name, so `tablo-staging-web` belongs to `tablo-staging`, not to `tablo`. | MUST (enforced) |
| E5 | No `file_server`/`root` in the edge. The edge container holds every project's TLS private keys; static files come from one of the project's containers. | MUST (enforced) |
| E6 | The snippet is versioned in the project repo and installed only through `bin/edge install-snippet <name> <file>` during deploy. Nobody edits `sites/` on the server by hand. | MUST |
| E7 | Every site block limits the size of requests: `request_body { max_size … }`, a little above the largest real upload. Apps usually read a request into memory, so a single huge one can otherwise crash them. | SHOULD (warned) |

Recommended inside every site block: `import edge-compress`, `import edge-headers`
and a project-specific `Content-Security-Policy`. Use `import edge-deny /readyz …` to
keep internal probes off the internet.

## Backups (B)

| ID | Rule | Level |
|---|---|---|
| B1 | The project provides an executable `/opt/<name>/bin/backup.sh`. `bin/edge backup` runs it nightly as root with one argument: an empty output directory. Until `/opt/<name>/compose.yaml` exists the project counts as not deployed and is skipped. | MUST |
| B2 | It writes everything a restore needs into that directory: logical database dumps (`pg_dump -Fc`), the server-side config (`compose.yaml`, `edge.caddy`, `.env`) and `env/`. It does not upload, encrypt or prune; the edge does that with restic, tagged `<name>`, using the retention in `projects.tsv`. | MUST |
| B3 | It exits non-zero on any error. An empty output directory also counts as a failure and alerts the backup monitor. | MUST |
| B4 | The restore procedure is documented in the project repo and has been tested once before real users arrive. | SHOULD |

## Deploy (D)

| ID | Rule | Level |
|---|---|---|
| D1 | Server layout: `/opt/<name>/` holds `compose.yaml`, `edge.caddy`, `.env` (image tags only), `env/*.env` (secrets, mode 600, never in git), `bin/deploy.sh`, `bin/backup.sh`. Owned by `deploy:deploy`. | MUST |
| D2 | CI deploys with its own SSH key whose `authorized_keys` line forces `command="/opt/<name>/bin/deploy.sh",restrict`. One key per project; a key can only ever run its own project's deploy. | MUST |
| D3 | `deploy.sh` order: `bin/edge check` → `docker compose pull` → migrations → `up -d --wait` → `bin/edge install-snippet` → health check; roll back on failure. Containers start before the snippet, so new upstreams exist when Caddy starts routing to them. | SHOULD |
| D4 | Memory limits of all projects together fit the host with headroom for the OS. `bin/edge status` shows the sum per project. | SHOULD |

## What the edge guarantees in return

- Ports 80/443 (TCP) and 443 (UDP), automatic TLS certificates and HTTP→HTTPS
  redirects for every hostname in the snippet.
- Zero-downtime snippet updates; an invalid snippet never replaces a working one.
- A fixed edge address per project (`10.203.<index>.2`) that does not change between
  restarts or reboots.
- Isolation: no project can resolve, reach or proxy to another project's containers.
- Nightly encrypted, off-site backups of whatever `backup.sh` produces, with
  per-project retention and a dead man's switch.
- A host alarm within about a minute when memory or disk runs low, or when any of the
  project's containers restarts or turns `unhealthy` (a Compose `healthcheck` makes
  the last one useful).
