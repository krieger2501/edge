# Onboarding a project

This takes a new service from "runs locally with Docker Compose" to "live behind the
edge with TLS, isolation and nightly backups". The rules behind each step are in
[contract.md](contract.md); the files to start from are in
[`templates/project/`](../templates/project/).

The running example is a project called `myapp` at `myapp.example.de`.

## What you get, what you provide

| The edge provides | The project provides |
|---|---|
| Ports 80/443, TLS certificates, HTTP→HTTPS | A Compose file with `name: myapp` and no public ports |
| A private network `proxy-myapp` with a fixed edge address | Aliases `myapp-<service>` for everything the edge talks to |
| Zero-downtime installation of the project's Caddy snippet | `edge.caddy` with site blocks for its own hostnames |
| Nightly encrypted off-site backups, retention, alerting | `bin/backup.sh` that writes dumps into a directory |
| `bin/edge check`, a contract linter for the Compose file | `bin/deploy.sh` that calls `check` and `install-snippet` |
| Alarms on low memory or disk and on container restarts | Optional: Compose `healthcheck`s, which add `unhealthy` alarms |

## 0. Choose the name

The name is used everywhere: `projects.tsv`, Compose `name:`, `/opt/<name>/`, the
network `proxy-<name>`, aliases `<name>-<service>`, restic tag `<name>`. Pick it once.
Staging gets its own name (`myapp-staging`) and goes through the same steps; it gets
its own network, snippet, directory and backups.

## 1. Register it (edge repo)

```sh
bin/edge project add myapp 7/4/3      # backups: keep 7 daily, 4 weekly, 3 monthly
git add projects.tsv compose.projects.yml && git commit -m "Onboard myapp" && git push
```

The output shows the project's subnet, the **edge address** (`10.203.<index>.2`) and
its loopback port range. `bin/edge list` prints them again later.

## 2. Prepare the project repo

Copy the templates into the project, conventionally `infra/prod/`:

```
infra/prod/
  compose.yaml     ← templates/project/compose.yaml
  edge.caddy       ← templates/project/edge.caddy
  bin/deploy.sh    ← templates/project/bin/deploy.sh
  bin/backup.sh    ← templates/project/bin/backup.sh
  env/*.env.example ← templates/project/env/ (documents every secret; real files only on the server)
```

Then adapt them, replacing `myapp` everywhere:

1. **compose.yaml**: real images and services. Each service the edge proxies to gets
   `networks: { proxy: { aliases: [myapp-<service>] } }` (C2). Databases stay on
   `internal` (C5). Services that need the internet also join `proxy` (C8). Set
   memory limits (C7). Admin UIs bind to `127.0.0.1:<loopback port>` only (C4).
2. **edge.caddy**: one site block per hostname. Route paths to your aliases, limit the
   request size (E7), add your CSP, and hide internal probes with `import edge-deny /readyz`.
3. **Trusted proxy (C9)**: wherever the app trusts forwarded headers
   (`TRUSTED_PROXY_IPS`, `trust proxy`, `--forwarded-allow-ips`…), set exactly the
   edge address from step 1.
4. **deploy.sh**: set `NAME` and `HEALTH_URL`, add the migration command.
5. **backup.sh**: one `pg_dump -Fc` per database, plus anything else a restore needs
   (uploaded files, exported state). Document the restore in the project repo (B4).

Check the Compose file against the contract (needs a checkout of this repo):

```sh
IMAGE_TAG=dummy /path/to/edge/bin/edge check myapp -f infra/prod/compose.yaml
```

`FAIL` lines must be fixed. `WARN` lines should be, or have a reason.

## 3. Prepare the server

```sh
# a) DNS: A record (no AAAA) for myapp.example.de → server. Wait until it resolves (E2).

# b) Edge: pick up the registration.
cd /opt/edge && git pull && bin/edge apply

# c) Project directory and secrets (D1)
sudo install -d -o deploy -g deploy -m 0750 /opt/myapp /opt/myapp/env
sudo -u deploy install -m 0600 /dev/null /opt/myapp/env/web.env   # then fill it in
sudoedit /opt/myapp/env/web.env

# d) CI deploy key (D2): one line in ~deploy/.ssh/authorized_keys
command="/opt/myapp/bin/deploy.sh",restrict ssh-ed25519 AAAA… ci-myapp

# e) Registry access for image pulls (once per registry, as deploy):
sudo -u deploy docker login ghcr.io -u <user>    # read-only fine-grained token
```

## 4. First deploy

The forced command needs `deploy.sh` to exist, so the first config upload is manual.
After that, CI deploys and every tarball updates `deploy.sh` itself.

```sh
# from the project repo, with your admin user:
tar -czf - -C infra/prod . | ssh kevin@server 'sudo -u deploy tar -xzf - -C /opt/myapp'
# then let CI deploy a SHA, or run it by hand:
tar -czf - -C infra/prod . | ssh kevin@server 'sudo -u deploy /opt/myapp/bin/deploy.sh <sha>'
```

In CI (GitHub Actions), the deploy step is:

```sh
tar -czf - -C infra/prod . | ssh -i deploy_key deploy@server "$GITHUB_SHA"
```

## 5. Verify

- [ ] `bin/edge status` shows network `ok`, snippet `ok` and the expected containers
      and memory.
- [ ] `https://myapp.example.de` has a valid certificate and the expected headers
      (`curl -sI`).
- [ ] From outside, only 22/80/443 are open: `nmap -Pn -p- <server>`.
- [ ] `sudo /opt/edge/bin/edge backup myapp` (with `/etc/edge/backup.env` loaded, see
      [operations](operations.md#backups)) succeeds, and a restore of the dump into a
      scratch container works.
- [ ] An uptime monitor watches the public health URL.

## Offboarding

1. Final backup: `bin/edge backup myapp`.
2. Stop it: `cd /opt/myapp && docker compose down` (keeps volumes).
3. Edge repo: `bin/edge project remove myapp`, commit, push; on the server
   `git pull && bin/edge apply`. This disables `sites/myapp.caddy` (moved to
   `sites/.disabled/`) and removes `proxy-myapp`.
4. Remove the deploy key line, the DNS records and the registry token.
5. When you are sure: `docker compose down -v` (deletes volumes), `sudo rm -rf
   /opt/myapp`, and eventually `restic forget --tag myapp --prune`.

Indexes are never reused: a removed project's addresses stay unassigned.

## Prompt for a coding agent

```text
Onboard this repository's production setup onto the shared edge described in the
edge repo (README.md, docs/contract.md, docs/onboarding.md, templates/project/).
The project name is <name>; the edge address from `bin/edge list` is <ip>.
Create infra/prod/{compose.yaml, edge.caddy, bin/deploy.sh, bin/backup.sh} from the
templates, follow every MUST rule in docs/contract.md, and run
`bin/edge check <name> -f infra/prod/compose.yaml` until it reports no FAIL.
Do not add a Caddy service or any public port to this repository.
```
