# Server baseline (Ubuntu 24.04)

Do this once per server, by hand, before any project is deployed. Every config file
referenced here is in [`host/`](../host/), and every command from step 2 on runs
inside the edge checkout at `/opt/edge` (step 1 puts it there). Keep a **second SSH
session open** while changing SSH or firewall settings.

What the server looks like when you are done:

```
/opt/edge/              git clone of this repo (owned by your admin user)
  sites/ staging/       group deploy, writable by deploy (snippet installs)
  .env                  ACME_EMAIL, COMPOSE_FILE (not in git)
/opt/<project>/         one per project, owned by deploy, no git checkout:
                        compose.yaml, edge.caddy, .env, env/, bin/ (shipped by its deploys)
/etc/edge/              backup.env, restic.password (root only)
/var/backups/edge/      scratch space for the nightly backup
/home/<you>/            admin user: sudo + docker, your SSH key
/home/deploy/           CI user: docker, forced-command keys only
```

Re-check the [verification](#verification) list after OS upgrades.

## 1. Update, admin user and the edge checkout

As root (the only user after a fresh image):

```sh
apt update && apt full-upgrade -y
adduser kevin                                   # ADAPT: your admin user
usermod -aG sudo kevin
install -d -o kevin -g kevin -m 0700 /home/kevin/.ssh
install -o kevin -g kevin -m 0600 /root/.ssh/authorized_keys /home/kevin/.ssh/authorized_keys
reboot
```

From now on log in as the admin user (`ssh kevin@<server>`; update `User` in your
local `~/.ssh/config`). The server clock stays UTC (`timedatectl`).

Give the server read-only access to this repo with a **deploy key**, then clone it:

```sh
ssh-keygen -t ed25519 -f ~/.ssh/edge_repo -N "" -C "edge-repo@$(hostname)"
cat ~/.ssh/edge_repo.pub
# GitHub → krieger2501/edge → Settings → Deploy keys → Add (leave "write access" off)
printf 'Host github.com\n  IdentityFile ~/.ssh/edge_repo\n  IdentitiesOnly yes\n' >> ~/.ssh/config

sudo apt install -y git
sudo install -d -o "$USER" -g "$USER" -m 0755 /opt/edge
git clone git@github.com:krieger2501/edge.git /opt/edge
cd /opt/edge
```

## 2. SSH

```sh
sudo install -m 0644 host/ssh/01-hardening.conf /etc/ssh/sshd_config.d/01-hardening.conf
sudo sshd -t && sudo sshd -T | grep -Ei 'passwordauth|permitroot|kbdinteractive|allowusers'
sudo systemctl restart ssh
```

Adapt `AllowUsers` first. Log in from a new terminal before closing the old one.

## 3. Firewall: two layers

```sh
sudo ufw default deny incoming
sudo ufw default allow outgoing
sudo ufw allow OpenSSH
sudo ufw allow 80/tcp
sudo ufw allow 443/tcp
sudo ufw allow 443/udp
sudo ufw enable
```

Configure **the same allow-list in the hoster's firewall** (IONOS Cloud Panel →
Network → Firewall policies: 22, 80, 443 TCP and 443 UDP). It sits outside the VM, and
it is the layer that still protects you if a container publishes a port by mistake:
**Docker's published ports bypass ufw.**

## 4. Automatic security updates and brute-force protection

```sh
sudo apt install -y unattended-upgrades fail2ban
sudo dpkg-reconfigure -plow unattended-upgrades          # answer "Yes"
sudo install -m 0644 host/apt/52edge-unattended-upgrades /etc/apt/apt.conf.d/
sudo install -m 0644 host/fail2ban/sshd.local /etc/fail2ban/jail.d/sshd.local
sudo systemctl restart fail2ban
```

Reboots happen at 04:30 UTC, after the 03:15 backup.

## 5. Docker

Install Docker Engine and the Compose plugin from
[Docker's apt repository](https://docs.docker.com/engine/install/ubuntu/) (not the
`docker.io` Ubuntu package), then:

```sh
sudo install -m 0644 host/docker/daemon.json /etc/docker/daemon.json
sudo install -m 0644 host/sysctl/60-edge.conf /etc/sysctl.d/60-edge.conf
sudo sysctl --system && sudo systemctl restart docker
sudo usermod -aG docker "$USER"     # log out and in again
```

`daemon.json` sets log rotation (logs otherwise fill the disk), `live-restore`
(containers keep running while Docker restarts) and an explicit address pool for
networks Docker creates itself, so they never collide with the edge's `10.203.0.0/16`.

Membership in the `docker` group is equivalent to root: only your admin user and
`deploy` are members.

## 6. Swap

If the VPS has no swap (`swapon --show`), add a small safety net:

```sh
sudo fallocate -l 4G /swapfile && sudo chmod 600 /swapfile
sudo mkswap /swapfile && sudo swapon /swapfile
echo '/swapfile none swap sw 0 0' | sudo tee -a /etc/fstab
```

## 7. Deploy user

```sh
sudo adduser --disabled-password --gecos "" deploy
sudo usermod -aG docker deploy
sudo install -d -o deploy -g deploy -m 0700 /home/deploy/.ssh
sudo install -o deploy -g deploy -m 0600 /dev/null /home/deploy/.ssh/authorized_keys
```

`deploy` has no password and no interactive key: every line in its
`authorized_keys` is a CI key with a forced command for one project (contract D2).

## 8. The edge

The checkout exists since step 1. Configure and start it:

```sh
cd /opt/edge && git pull
cp .env.example .env && editor .env                       # ACME_EMAIL
sudo chgrp deploy sites staging && sudo chmod 2775 sites staging   # deploy installs snippets
bin/edge apply
```

`deploy` can write snippets into `sites/` and run `bin/edge`, but cannot change the
registry or the Compose files.

## 9. Backups

Create an S3-compatible bucket in an EU region (e.g. IONOS Object Storage) with a key
that can only access that bucket. Then:

```sh
sudo apt install -y restic
sudo install -d -m 0700 /etc/edge
sudo install -m 0600 host/edge/backup.env.example /etc/edge/backup.env && sudoedit /etc/edge/backup.env
openssl rand -base64 32 | sudo tee /etc/edge/restic.password >/dev/null && sudo chmod 600 /etc/edge/restic.password
sudo bash -c 'set -a; . /etc/edge/backup.env; restic init'
sudo install -m 0644 host/systemd/edge-backup.service host/systemd/edge-backup.timer /etc/systemd/system/
sudo systemctl daemon-reload && sudo systemctl enable --now edge-backup.timer
```

`EDGE_BACKUP_MAX_GIB` in `backup.env` caps the repository size, and with it the cost
([operations](operations.md#size-limit)). Also create an IONOS cost alert (Data
Center Designer → Management → Cost Alert) as an email warning for the whole contract.

**Store the restic password in your password manager too.** Without it the backups
are unreadable, and it is on the server you would be restoring.

## 10. Monitoring

- An external uptime monitor per public health URL.
- A dead man's switch for backups (`EDGE_BACKUP_PING_URL`, e.g. healthchecks.io):
  it alerts when the nightly ping stops or `/fail` is called.

## Verification

```sh
sudo sshd -T | grep -Ei 'passwordauth|permitroot'   # no / no
sudo ufw status verbose                              # 22, 80, 443 only
docker ps --format '{{.Names}}\t{{.Ports}}'          # only edge-caddy shows 0.0.0.0
systemctl list-timers edge-backup.timer
/opt/edge/bin/edge status
nmap -Pn -p- <server>                                # from outside: 22, 80, 443
```
