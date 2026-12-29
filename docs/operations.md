# Operations

Day-to-day work on the edge. Commands run from `/opt/edge` on the server unless they
say otherwise.

## Commands

| Command | Where | What it does |
|---|---|---|
| `bin/edge project add <name> [d/w/m]` | anywhere | Registers a project with the next free index and renders `compose.projects.yml`. Commit both files. |
| `bin/edge project remove <name>` | anywhere | Unregisters it. Commit, then `apply` on the server. |
| `bin/edge list` | anywhere | Index, subnet, edge address, loopback ports and retention per project. |
| `bin/edge ip <name>` | anywhere | The edge address on that project's network (for trusted-proxy settings). |
| `bin/edge check <name> [compose args]` | anywhere with Docker | Lints a Compose config against [contract.md](contract.md). Exit 1 on any FAIL. |
| `bin/edge render` | anywhere | Regenerates `compose.projects.yml` from `projects.tsv`. |
| `bin/edge apply` | server | Creates missing networks, starts or updates Caddy (`up -d --wait`), disables snippets of unregistered projects, reloads, removes unused networks. Idempotent. |
| `bin/edge install-snippet <name> <file>` | server, from `deploy.sh` | Parses the snippet alone, checks upstreams and `file_server` (E4/E5), swaps it in, validates the full config, reloads. Keeps the old snippet on any failure. `--force` skips E4/E5 checks (emergencies only). |
| `bin/edge validate` / `reload` | server | Validate or reload the full configuration. |
| `bin/edge status` | server | Caddy state, and per project: network, snippet, containers, memory used and allowed. Says how much is left for new projects. |
| `bin/edge backup [name…]` | server, as root | Runs backups (normally the systemd timer). `_edge` is the edge itself. |
| `bin/edge health` | server, as root | One run of the host alarm (normally every minute): memory, disk, container restarts. Exit 1 on any problem. |

Commands that change the edge (`apply`, `install-snippet`, `reload`) take a lock, so
two deploys installing snippets at the same time are serialised. `health` never waits
for it.

## How a change reaches the server

| Change | Flow |
|---|---|
| A project's routes or headers | Project repo `edge.caddy` → its deploy → `install-snippet`. The edge repo is not touched. |
| A new or removed project | Edge repo `bin/edge project add/remove` → commit → `git pull && bin/edge apply`. |
| Global Caddy config, shared snippets, Caddy version | Edge repo → commit → `git pull && bin/edge apply`. |

`apply` restarts Caddy only when its container config changed (new project network,
new image): a few seconds without connections for all sites, because open live streams
get three seconds to end (`grace_period`). Snippet installs and `reload` never restart
it, and live streams survive them.

## Logs

```sh
docker logs --since 1h edge-caddy          # TLS issuance, config errors, upstream failures
docker compose -f /opt/<name>/compose.yaml logs --since 1h <service>
```

The edge does not write access logs: request URLs can contain tokens and personal
data. A project that needs them adds a `log` directive to its own site block and
owns that decision.

## Updating Caddy

Dependabot opens a pull request when there is a new version, and CI tries the Caddyfile with
it. By hand: pin the image in `compose.yml` by digest (`caddy:2-alpine@sha256:…`), commit, then
`git pull && bin/edge apply`. Read the Caddy release notes first; snippets from every
project are parsed by the new version, so run `bin/edge validate` right after.

## Backups

The timer runs `bin/edge backup` nightly at 03:15 UTC. For each registered project it
calls `/opt/<name>/bin/backup.sh <dir>` (contract B1–B3), runs `restic backup --tag
<name>`, then `restic forget` with the project's retention. `_edge` backs up `.env`,
`projects.tsv`, the installed snippets and Caddy's `/data` (certificates and ACME
account). Finally `restic prune` and a ping to `EDGE_BACKUP_PING_URL` (`/fail` on any
error). The plain copies in `/var/backups/edge` are deleted right after the upload. On Sundays
`restic check` also downloads a tenth of the data and reports damage. A registered project that is not deployed yet (no
`/opt/<name>/compose.yaml`) is skipped; a deployed one without `backup.sh` counts as
a failure.

Run it by hand:

```sh
sudo bash -c 'set -a; . /etc/edge/backup.env; /opt/edge/bin/edge backup myapp'
sudo systemctl start edge-backup.service && journalctl -u edge-backup -n 50
```

Restore:

```sh
sudo bash -c 'set -a; . /etc/edge/backup.env
  restic snapshots --tag myapp
  restic restore latest --tag myapp --target /tmp/restore-myapp'
# then follow the project's own restore runbook (B4) with the files in
# /tmp/restore-myapp/var/backups/edge/myapp/
```

restic keeps its cache in `/var/cache/edge-restic` (`CacheDirectory=` in the unit).
Run by hand without the unit, it falls back to `~/.cache/restic` of the calling user.

### Size limit

Set `EDGE_BACKUP_MAX_GIB` in `/etc/edge/backup.env` to cap what the backups can cost.
Before each run, `edge backup` reads the repository size (`restic stats --mode
raw-data`); at or over the limit it backs up nothing, pings the monitor's `/fail` and
exits with an error, so you hear about it the same night. Existing snapshots stay
and stay restorable. To get going again, either raise the limit or shrink the
repository: lower the retention in `projects.tsv`, or drop a project's old snapshots
with `restic forget --tag <name> --keep-last 1 --prune`.

The cap is checked before a run, so one night can overshoot it by that night's new
data. Combine it with an IONOS cost alert (Data Center Designer → Management → Cost
Alert), which emails you about the whole contract but never stops anything.

## Host alarms

`edge-health.timer` runs `bin/edge health` every minute. It reports a problem when

- used memory (total minus `MemAvailable`) reaches `EDGE_HEALTH_MAX_MEM_PCT` (85),
- `/`, `/var/lib/docker` or the backup scratch directory reaches
  `EDGE_HEALTH_MAX_DISK_PCT` (80) on its filesystem,
- any container's restart count went up since the last run, or a container is stuck
  restarting or reports `unhealthy`.

Each run pings `EDGE_HEALTH_PING_URL` from `/etc/edge/health.env`, or `URL/fail`
with the list of problems as the body. The monitor emails once when the state changes
and once when it recovers, not every minute. A restart is a single event, so it
recovers on the next run; the email still names the container.

```sh
sudo bash -c 'set -a; . /etc/edge/health.env; /opt/edge/bin/edge health'   # one run by hand
journalctl -u edge-health -n 20 --no-pager                                  # recent runs
```

Test the memory alarm with `sudo apt install -y stress-ng && stress-ng --vm 1
--vm-bytes 90% --timeout 3m`; the alarm arrives within about a minute and clears
after the test. Restarts are recorded per container ID, so a deploy that recreates
containers does not count as a restart.

## Capacity

`bin/edge status` shows what every project uses and may use at most. A limit reserves nothing:
it only decides who gets killed if something goes wrong. So lowering a limit makes nothing
faster. Set it to about twice the highest real use, and keep the total below RAM minus about
1.5 GB for the OS and page cache. Swap is a safety net, not capacity. For Node, also set
`NODE_OPTIONS: --max-old-space-size` to about half of the limit, otherwise it may grow until the
kernel kills it. Admin-only containers (database
dashboards etc.) belong in a Compose profile and run only when needed.

## Troubleshooting

**502 from a site.** The upstream is not reachable from the edge. Check, in order:
the container runs (`docker ps`), it is on `proxy-<name>` with the alias the snippet
uses (`docker inspect <container> --format '{{json .NetworkSettings.Networks}}'`),
and it listens on `0.0.0.0` on that port, not only `127.0.0.1`. Test from the edge:
`docker exec edge-caddy wget -qO- http://<name>-web:3000/`.

**Certificate not issued.** DNS must point to the server and port 80 must be open in
both firewalls. `docker logs edge-caddy | grep -i acme` shows the reason. Let's
Encrypt rate-limits repeated failures, so fix the cause before retrying.

**Caddy does not start after a reboot or `apply`.** A file in `sites/` is invalid
(only possible if someone bypassed `install-snippet`). `docker logs edge-caddy` names
it; move it to `sites/.disabled/` and run `bin/edge apply`.

**`network proxy-<name> exists with subnet …`.** Someone created the network by hand
or the registry index changed. Stop the project, `docker network rm proxy-<name>`,
then `bin/edge apply` and start the project again.

**`bin/edge check` fails on a variable or env file.** `docker compose config` needs
every interpolated variable and every `env_file`. Pass variables like
`IMAGE_TAG=dummy bin/edge check …` or with `--env-file`; outside the server, create
the env files from their `.example` copies first.

**Port 80/443 already in use.** Another container or a host service (a distro nginx
or apache) holds it. Only `edge-caddy` may: `sudo ss -tlpn 'sport = :443'`.
