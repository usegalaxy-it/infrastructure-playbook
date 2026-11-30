# Monitoring: Telegraf, InfluxDB, Grafana

This document describes the usegalaxy.it stats stack, how it is organised
in the repo and what is needed to move it from dev (CINECA, OpenStack) to prod
(CNR, Proxmox).

## Architecture

```
 Monitored VMs                 InfluxDB                     Grafana
 (Galaxy, DB, HTCondor, ...)   (dev: private, prod: VPN)    (public)

 Telegraf ── HTTPS :8086 ───▶  influxdb:1.8 (Docker)  ◀── HTTPS :8086 ──  Grafana
   system metrics              "galaxy" database, ...                    + local PostgreSQL
   Galaxy statsd                                                          + nginx (443)
```

- **Telegraf** runs on every monitored VM and writes to the InfluxDB `galaxy`
  database every 10 s. Each point carries a `host` tag with the inventory host
  name: this is how machines are told apart in Grafana.
- **InfluxDB 1.8** runs in a Docker container, with its data on a dedicated disk
  mounted on `/data`. It is reachable only from the internal network (dev) or
  through the VPN (prod, like RabbitMQ): its TLS certificate is signed by the
  **internal CA**.
- **Grafana** runs as a system package (`grafana-server` service), listens only on
  `127.0.0.1:3000` and sits behind nginx. Its database (users, dashboards,
  alerts) is a local PostgreSQL on the same VM.

## Playbooks and files

| File | What it does |
|---|---|
| `trust_ca.yml` | Creates the internal CA on the machine running Ansible (if missing) and installs it in the trust store of every host. Restarts Telegraf where it is already running. |
| `trust_internal_ca.yml` | Task file included by the other playbooks: the same thing on a single host. Works on RHEL and on Debian/Ubuntu. |
| `roles_dev/internal_tls/` | Role that signs a service certificate with the internal CA. `tasks/ca.yml` only creates the CA. |
| `influxdb.yml` | InfluxDB VM: data disk, Docker, nginx, InfluxDB container, Telegraf, hardening. |
| `telegraf.yml` | Telegraf on the monitored VMs. The `hosts` line decides which ones. |
| `grafana.yml` | Grafana VM: PostgreSQL, nginx, Grafana, hardening. |

The playbooks are **the same for dev and prod**. Everything that changes lives
in the inventory (`inventories/<env>/`) and in the secrets.

## Where the variables live

| What | File |
|---|---|
| Internal CA path and secrets file | `inventories/<env>/group_vars/all/vars.yml` (`internal_ca_dir`, `internal_ca_cn`, `stats_secrets_file`) |
| Monitoring secrets | `secret_group_vars/stats-<env>.yml` (vault; `stats-main.yml` in prod) |
| InfluxDB | `inventories/<env>/group_vars/influxdb.yml` |
| Grafana | `inventories/<env>/group_vars/grafana.yml` |
| Common Telegraf configuration (output, system plugins) | `group_vars/all/all.yml` |
| Extra Telegraf plugins for a group | `telegraf_plugins_extra` in that group's `group_vars` (e.g. statsd in `usegalaxy_it.yml`) |

Secrets file layout:

```yaml
influxdb:
  url: <InfluxDB IP or name, without port>
  admin:   { username: admin,    password: ... }
  grafana: { username: grafana,  password: ... }
  node:    { username: telegraf, password: ... }

grafana_secrets:
  admin_user: admin
  admin_password: ...
  secret_key: ...        # openssl rand -hex 32
  db_password: ...
  # only if GitHub login is used:
  # github_client_id: ...
  # github_client_secret: ...
```

`influxdb.url` must be written **without a port**: the InfluxDB role also uses it
as the `-host` of the `influx` client. The `:8086` port is added in the Telegraf
and Grafana datasource configuration.

### Differences between dev and prod

| | dev | prod |
|---|---|---|
| InfluxDB network | private network | public IP, reachable only through the VPN (like RabbitMQ) |
| InfluxDB certificate | `internal_tls` | `internal_tls` |
| Grafana certificate | `internal_tls` | `usegalaxy-eu.certbot` |
| Grafana access | control node proxy, port 3443 | public IP and name |
| Anonymous (read-only) access | on | on |
| InfluxDB data disk (`influxdb_data_device`) | `/dev/vdb` | to be checked with `lsblk` (on Proxmox with VirtIO SCSI it is `/dev/sdb`) |

## Internal CA

The CA is needed for services that are **not reachable from the internet**
(private network or VPN only), and therefore cannot get a Let's Encrypt
certificate through HTTP validation: InfluxDB today, and in dev also RabbitMQ and
Grafana.

- `ca.key` and `ca.crt` live in `internal_ca_dir`, on the machine running Ansible
  (in dev the control node, in prod the prod Jenkins node).
- It is created **automatically** the first time `trust_ca.yml`,
  `prepare_node_dev.yml` or a playbook using `internal_tls` runs.
- **One CA per environment**: the dev CA must not be used in prod.
- `ca.key` is a secret: keep it out of the repo, with `0600` permissions, and back
  it up.
- Who must trust the CA: every VM running Telegraf and the Grafana VM. The system
  trust store adds to the public CAs, so the same clients keep accepting Let's
  Encrypt certificates.
- Clients running inside a container do not see the host trust store: if they
  must talk to an internal service, the CA has to be mounted into the container.
- When a certificate changes, `internal_tls` reloads nginx and restarts the
  containers listed in `internal_tls_restart_containers` (e.g. `influxdb_server`).

## Deployment order

### dev

1. `prepare_node_dev.yml --limit <new VMs>` (also installs the CA)
2. `influxdb.yml`
3. `telegraf.yml`
4. `grafana.yml`
5. `proxy.yml`, to expose Grafana on port 3443 of the control node

### prod

> **Do not run `prepare_node_dev.yml` in prod.** It is meant for the dev cloud VMs
> (`galaxy` user remap, autofs): on CNR it would cause damage.

1. `trust_ca.yml -i inventories/prod`
2. `influxdb.yml -i inventories/prod`
3. `telegraf.yml -i inventories/prod`
4. `grafana.yml -i inventories/prod`

`influxdb.yml` and `grafana.yml` install the dependencies they need by themselves,
and `telegraf.yml` installs the CA in its pre_tasks.

## Grafana access in dev

The Grafana VM has no public IP. The control node stream proxy forwards port
3443 to port 443 of the VM (`inventories/dev/group_vars/proxy.yml`):

```yaml
  - name: grafana
    listen: 3443
    backend_group: grafana
    backend_port: 443
```

The URL is `https://<galaxy_public_hostname>:3443/`. The port is opened by the
`grafana-dev` security group, attached to the control node. To close it, detach
the group:

```bash
openstack server remove security group galaxy_gaia.control grafana-dev
```

The certificate is signed by the internal CA: browsers warn about it until
`ca.crt` is imported as a trusted authority. With only a browser exception,
Grafana may fail to load some of its JavaScript files (`ChunkLoadError`):
import the CA instead.

## Anonymous access

With `grafana_anonymous_enabled: true` (dev and prod) visitors without a login
see the dashboards with the Viewer role. Two things in the playbooks make this
work and keep it safe:

- **Organization name.** Anonymous visitors land in the organization named in
  `grafana_ini['auth.anonymous'].org_name` (`UseGalaxy.it`). A new Grafana only
  has `Main Org.` (id 1), and with no organization of that name anonymous access
  fails. The `post_tasks` of `grafana.yml` rename organization 1 through the API,
  only when the name differs.
- **Read-only InfluxDB user.** Viewers can query every datasource, not only what
  the panels show, and the datasources use the `influxdb.grafana` user. The
  `usegalaxy_eu.influxdbserver` role grants it ALL on every run; the `post_tasks`
  of `influxdb.yml` revoke WRITE right after, so Grafana can only read. Check
  with `SHOW GRANTS FOR <grafana user>` (expected: `READ` on all five databases).

Viewers also see the Alerting pages: put alert rules in a folder without the
Viewer permission.

## Checks

Telegraf on the VMs:

```bash
ansible <groups> -b -m shell -a "systemctl is-active telegraf"
ansible <groups> -b -m shell -a "journalctl -u telegraf --since '5 min ago' --no-pager | grep ' E! ' || echo OK"
```

Data in InfluxDB (from the client inside the container):

```
USE galaxy
SHOW TAG VALUES FROM cpu WITH KEY = "host"
SELECT last(usage_idle) FROM cpu WHERE time > now() - 2m GROUP BY host
```

Grafana:

```bash
ansible grafana -b -m shell -a "systemctl is-active grafana-server nginx postgresql-18"
ansible grafana -b -m shell -a "curl -sk -o /dev/null -w '%{http_code}\n' https://127.0.0.1/login"
```

In Grafana: *Connections → Data sources → Galaxy → Save & test*.

## Grafana datasources

They are defined in `grafana_datasources` and written by the role to a
provisioning file: they cannot be edited from the UI. Each one points to an
InfluxDB database:

| Datasource | Database | Content |
|---|---|---|
| Galaxy | `galaxy` | VM system metrics and Galaxy statsd |
| InfluxDB - internal | `_internal` | InfluxDB's own statistics |
| Galaxy Historical | `galaxy_stats` | Galaxy statistics (to be enabled) |
| GRT Tool Usage | `grt` | tool usage (to be enabled) |
| Notifications | `notifications` | notifications (to be enabled) |

The `uid`s are fixed: dashboards exported as JSON use them to find the
datasource, and they must stay the same between dev and prod.

## Galaxy metrics

- **Page timings (statsd)**: enabled. Galaxy sends timings to `127.0.0.1:8125`
  (`statsd_*` in `gxconfig.yml`), and Telegraf receives them with the `statsd`
  plugin defined in `inventories/<env>/group_vars/usegalaxy_it.yml`. The InfluxDB
  measurement is called `galaxy_page_timings.`, with a trailing dot: with
  `statsd_influxdb: true` the page path goes into a tag and the name is just
  prefix + separator. In queries it must be written in double quotes
  (`FROM "galaxy_page_timings."`). The useful fields are `mean`, `90_percentile`
  and `count`.
- **Jobs, queues, users (`galaxy_stats`)**, **tool usage (`grt`)**,
  **notifications (`notifications`)**: still to decide which to enable. The Galaxy
  playbook has `usegalaxy-eu.galaxy-slurp` commented out, with its variables
  already set.

## Pre-prod checklist

- [ ] InfluxDB VM with a public IP reachable only through the VPN, with a 100 GB data disk
- [ ] Grafana VM with a public IP, DNS record, ports 80 and 443 open
- [ ] `[influxdb]` and `[grafana]` groups in `inventories/prod/inventory`
- [ ] `internal_ca_dir`, `internal_ca_cn`, `stats_secrets_file` in `inventories/prod/group_vars/all/vars.yml`
- [ ] Prod secrets file (vault), with `influxdb.url` = the address the VMs use to reach InfluxDB through the VPN
- [ ] Prod `influxdb_data_device` checked with `lsblk`
- [ ] If `influxdb.url` is a name, add it to the InfluxDB `internal_tls_sans`
- [ ] Grafana public name in `inventories/prod/group_vars/grafana.yml`
- [ ] Grafana login method decided (Keycloak, GitHub or local users)
- [ ] Groups to monitor in the `hosts` line of `telegraf.yml`
- [ ] Backup of the prod `ca.key` and of the Grafana PostgreSQL
- [x] Dashboards saved as JSON in the repo (`files/grafana/dashboards/`): Node Detail and InfluxDB, from [usegalaxy-eu/grafana-dashboards](https://github.com/usegalaxy-eu/grafana-dashboards); more to choose
- [ ] After the first prod run of `influxdb.yml`: `SHOW GRANTS FOR <grafana user>` gives `READ` only
- [ ] Jenkins prod job installs the collections from `requirements.yaml` (`grafana.grafana` >= 6.2.0, needed for `grafana_dashboards_dir`)
