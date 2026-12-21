# Stats stack: Telegraf, InfluxDB, Grafana

This document describes the usegalaxy.it stats stack, how it is organised
in the repo and what is needed to move it from dev (CINECA, OpenStack) to prod
(CNR, Proxmox).

## Architecture

```
 VMs with Telegraf             InfluxDB                     Grafana
 (inventory group "telegraf")  (dev: private, prod: VPN)    (public)

 Telegraf ── HTTPS :8086 ───▶  influxdb:1.8 (Docker)  ◀── HTTPS :8086 ──  Grafana
   performance metrics ──────▶   "galaxy" database         public org   (anonymous viewers)
   service state, checks ────▶   "status" database         internal org (GitHub login, alerts)
```

- **Telegraf** runs on every VM of the `telegraf` inventory group and writes to
  InfluxDB every 10 s, to two databases:
  - `galaxy`: performance metrics (CPU, memory, disks, ...) and Galaxy statsd.
    Public: anonymous viewers can read them.
  - `status`: service state (up/down). Internal: only the internal Grafana org
    can read it.
  Each point carries a `host` tag with the **OS hostname** of the VM (e.g.
  `usegalaxy-it-influxdb`), which can differ from the inventory name.
- **InfluxDB 1.8** runs in a Docker container, with its data on a dedicated disk
  mounted on `/data`. It is reachable only from the internal network (dev) or
  through the VPN (prod, like RabbitMQ): its TLS certificate is signed by the
  **internal CA**.
- **Grafana** runs as a system package (`grafana-server` service), listens only on
  `127.0.0.1:3000` and sits behind nginx. Its database (users, dashboards,
  alerts) is a local PostgreSQL on the same VM. It has two organizations: the
  public one for anonymous viewers and the internal one for service state and
  alerts (see [Grafana organizations](#grafana-organizations)).

## Playbooks and files

| File | What it does |
|---|---|
| `trust_ca.yml` | Writes the internal CA from the vault to the machine running Ansible and installs it in the trust store of every host. Restarts Telegraf where it is already running. |
| `trust_internal_ca.yml` | Task file included by the other playbooks: the same thing on a single host. Works on RHEL and on Debian/Ubuntu. |
| `roles_dev/internal_tls/` | Role that signs a service certificate with the internal CA. `tasks/ca.yml` only prepares the CA (from the vault, or a new one to bootstrap an environment). |
| `influxdb.yml` | InfluxDB VM: data disk, Docker, nginx, InfluxDB container, hardening. Its `post_tasks` set the permissions of the Grafana InfluxDB users. |
| `telegraf.yml` | Telegraf on the VMs of the `telegraf` inventory group. |
| `grafana.yml` | Grafana VM: PostgreSQL, nginx, Grafana, hardening. Its `post_tasks` run `roles_dev/grafana_orgs`. |
| `roles_dev/grafana_orgs/` | Grafana organizations: renames org 1 to the public org name, creates the internal org, provisions its datasources and dashboards. |
| `files/grafana/dashboards/` | Dashboards of the public org (provisioned by the `grafana.grafana` role). |
| `files/grafana/dashboards-internal/` | Dashboards of the internal org (provisioned by `grafana_orgs`). |

The playbooks are **the same for dev and prod**. Everything that changes lives
in the inventory (`inventories/<env>/`) and in the secrets.

## Where the variables live

| What | File |
|---|---|
| Internal CA path and secrets file | `inventories/<env>/group_vars/all/vars.yml` (`internal_ca_dir`, `internal_ca_cn`, `internal_ca_vault_required`, `stats_secrets_file`) |
| Internal CA (certificate and key) | `inventories/<env>/group_vars/all/internal_ca.yml` (vault: `internal_ca_cert`, `internal_ca_key`) |
| Stats secrets | `secret_group_vars/stats-<env>.yml` (vault; `stats-main.yml` in prod) |
| InfluxDB (users, databases) | `inventories/<env>/group_vars/influxdb.yml` |
| Grafana (config, orgs, datasources, GitHub login) | `inventories/<env>/group_vars/grafana.yml` |
| Common Telegraf configuration (outputs, plugins, service checks) | `group_vars/all/telegraf.yml` |
| VMs with Telegraf | `telegraf` group in `inventories/<env>/inventory` |
| Groups that only report service state | `telegraf_plugins_default` in that group's `group_vars` (see [Service state](#service-state-status-database)) |
| Service checks | internal services: `telegraf_service_checks`, run from the Galaxy VM (`telegraf_plugins_extra` in `usegalaxy_it.yml`); Galaxy over HTTP: `telegraf_galaxy_http_check`, run from the Grafana VM (`grafana.yml`) |
| Other extra Telegraf plugins for a group | `telegraf_plugins_extra` in that group's `group_vars` (e.g. statsd in `usegalaxy_it.yml`) |

`group_vars/all/` next to the playbooks wins over `inventories/<env>/group_vars/all/`,
but loses to group files (`inventories/<env>/group_vars/<group>.yml`). To change a
common Telegraf value for one environment, use a group file.

Secrets file layout:

```yaml
influxdb:
  url: <InfluxDB IP or name, without port>
  admin:            { username: admin,            password: ... }
  grafana:          { username: grafana,          password: ... }   # public Grafana org
  grafana_internal: { username: grafana_internal, password: ... }   # internal Grafana org
  node:             { username: telegraf,         password: ... }   # Telegraf (writes)

grafana_secrets:
  admin_user: admin
  admin_password: ...
  secret_key: ...             # openssl rand -hex 32
  db_password: ...
  github_client_id: ...       # GitHub OAuth app (see "GitHub login")
  github_client_secret: ...
  github_admins:              # prod: GitHub logins that are Grafana Admin
    - <login>
```

Generate passwords with `openssl rand -hex 24`: only letters and digits, as they
end up in shell commands.

`influxdb.url` must be written **without a port**: the InfluxDB role also uses it
as the `-host` of the `influx` client. The `:8086` port is added in the Telegraf
and Grafana datasource configuration.

### Differences between dev and prod

| | dev | prod |
|---|---|---|
| InfluxDB network | private network | one VM on both private networks: 10.10.9.24 and 10.10.10.26 (HTCondor VMs, `telegraf_influxdb_host`) |
| InfluxDB certificate | `internal_tls` | `internal_tls` |
| Grafana certificate | `internal_tls` | `internal_tls`; the public certificate is on the reverse proxy |
| Grafana access | control node proxy, port 3443 | reverse proxy 10.10.9.26 (public IP) → Grafana VM 10.10.9.23, port 443 |
| Anonymous (read-only) access | on | on |
| GitHub login roles | every member of the org is Admin | `github_admins` are Admin, the others Editor |
| Service checks only in this environment | none | Keycloak (to be added) |
| InfluxDB data disk (`influxdb_data_device`) | `/dev/vdb` | to be checked with `lsblk` (on Proxmox with VirtIO SCSI it is `/dev/sdb`) |

## Internal CA

The CA is needed for services that are **not reachable from the internet**
(private network or VPN only), and therefore cannot get a Let's Encrypt
certificate through HTTP validation: InfluxDB today, and in dev also RabbitMQ and
Grafana.

- `ca.key` and `ca.crt` are in the vault, in
  `inventories/<env>/group_vars/all/internal_ca.yml` (`internal_ca_key`,
  `internal_ca_cert`): the vault is also their backup. Every run of `trust_ca.yml`,
  `prepare_node_dev.yml` or a playbook using `internal_tls` writes them to
  `internal_ca_dir`, on the machine running Ansible (the control node, or Jenkins).
- `internal_ca_dir` is `~/usegalaxy-internal-ca/<env>` in the home of the user
  running Ansible, not in the Jenkins workspace, which is wiped: the signed node
  certificates are kept there too, so they are not re-signed at every run. If they
  are lost, the next run signs them again (same CA, service restarted once).
- Any controller with the vault password signs with the same CA.
- With `internal_ca_vault_required: true` (dev) the play fails if the CA is not in
  the vault, instead of creating a new one. Without it, a new CA is created in
  `internal_ca_dir`: only to bootstrap a new environment, then it goes into the
  vault (see [Putting a CA in the vault](#putting-a-ca-in-the-vault)).
- **One CA per environment**: the dev CA must not be used in prod.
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
5. `revproxy_dev.yml`, to expose Grafana on port 3443 of the control node

### prod

> **Do not run `prepare_node_dev.yml` in prod.** It is meant for the dev cloud VMs
> (`galaxy` user remap, autofs): on CNR it would cause damage.

0. Prod CA created once and put in the vault, as in
   [Putting a CA in the vault](#putting-a-ca-in-the-vault), with
   `internal_ca_vault_required: true`
1. `trust_ca.yml -i inventories/prod`
2. `influxdb.yml -i inventories/prod`
3. `telegraf.yml -i inventories/prod`
4. `grafana.yml -i inventories/prod`

`influxdb.yml` and `grafana.yml` install the dependencies they need by themselves,
and `telegraf.yml` installs the CA in its pre_tasks.

### Putting a CA in the vault

Create the CA once, without `internal_ca_vault_required`, e.g. with
`trust_ca.yml -i inventories/<env> --limit <one host>`, then encrypt it without
writing it in clear text:

```bash
{ echo "# Internal CA of the <env> environment (roles_dev/internal_tls/tasks/ca.yml)"
  echo "internal_ca_cert: |"; sed 's/^/  /' <internal_ca_dir>/ca.crt
  echo "internal_ca_key: |";  sed 's/^/  /' <internal_ca_dir>/ca.key
} | ansible-vault encrypt --output inventories/<env>/group_vars/all/internal_ca.yml -
```

Then set `internal_ca_vault_required: true` in
`inventories/<env>/group_vars/all/vars.yml`. Running `trust_ca.yml` again must leave
`ca.crt` and `ca.key` unchanged (same `sha256sum`) and the trust store `ok`.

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

The stream proxy forwards plain TCP: Grafana sees the control node
(`192.168.0.87`) as the client address of every session, not the real one.

## InfluxDB databases and users

| Database | Content | Written by | Read by |
|---|---|---|---|
| `galaxy` | performance metrics, Galaxy statsd | `telegraf` | `grafana`, `grafana_internal` |
| `status` | service state and checks | `telegraf` | `grafana_internal` only |
| `galaxy_stats`, `grt`, `notifications` | Galaxy statistics (to be enabled) | `telegraf` | `grafana`, `grafana_internal` |
| `_internal` | InfluxDB's own statistics | InfluxDB | `grafana`, `grafana_internal` |

How the permissions are set:

- The `usegalaxy_eu.influxdbserver` role creates every user of
  `influxdb_users.regular`, grants ALL on `influxdb_databases` to the second one
  (`telegraf`, it writes) and ALL on a fixed list of five databases (not `status`)
  to the first one (`grafana`), **on every run**.
- The `post_tasks` of `influxdb.yml` then revoke WRITE from `grafana` and grant
  READ on every database to `grafana_internal` (third user of the list, no grants
  from the role).

A datasource only sets the default database: an InfluxQL query can name another
one (`SELECT ... FROM "status"."autogen"."systemd_units"`). What a Grafana org can
read is decided by the **InfluxDB user** of its datasources, not by the datasource.

Check with the `influx` client, as admin:

```
SHOW GRANTS FOR grafana            -- READ on galaxy, galaxy_stats, grt, notifications, _internal
SHOW GRANTS FOR grafana_internal   -- READ on all of them, status included
SHOW GRANTS FOR telegraf           -- ALL PRIVILEGES, status included
```

The `galaxy` and `notifications` databases have a **14-day** default retention
policy (created by the role, named `oneweek`): older data is deleted. `status`
has no retention policy.

The statistics kept over months (`_telegraf_longterm_measurements` in
`group_vars/all/telegraf.yml`: `jobs.daily`, `upload-gb-in-past-hour`,
`cluster.alloc`, `cluster.queue`, `htcondor_node`) go to a second retention policy
of `galaxy`, `longterm` (`stats_longterm_retention`, 365 days), through a third
Telegraf output with `retention_policy`. `influxdb.yml` creates it, or alters its
duration (the role's `CREATE RETENTION POLICY` cannot change an existing one).
Dashboards query them as `"longterm"."<measurement>"`; the node metrics stay in
`oneweek`.

## Grafana organizations

| | Public org | Internal org |
|---|---|---|
| Name | `grafana_public_org` (`UseGalaxy.it`, org id 1) | `grafana_internal_org` (`UseGalaxy.it-Ops`) |
| Who | anonymous viewers, GitHub users | GitHub users only |
| Datasources | `grafana_datasources` (user `grafana`) | `grafana_internal_datasources` (user `grafana_internal`) |
| Dashboards | `files/grafana/dashboards/` | `files/grafana/dashboards-internal/` |
| Alerts | none | service state alerts |

Org names must not contain spaces: `org_mapping` entries are space separated.

Viewers can query **every datasource of their org** through `/api/ds/query`, not
only what the panels show. Folder permissions hide dashboards and alert rules,
not data: what must not be public goes in the internal org, on a database the
public user cannot read.

`roles_dev/grafana_orgs` does the org work after the `grafana.grafana` role:

- renames org 1 to `grafana_public_org` (a new Grafana only has `Main Org.`;
  anonymous access needs an org with the name in `auth.anonymous.org_name`);
- creates `grafana_internal_org` if missing and reads its id;
- writes `/etc/grafana/provisioning/datasources/internal.yml` with
  `grafana_internal_datasources` and that `orgId`, then reloads the datasources
  through the API. This is not done with `grafana_datasources` because on a new
  Grafana the internal org does not exist yet when the role provisions them;
- copies `files/grafana/dashboards-internal/` and writes a dashboard provider for
  the internal org (the role provisions dashboards only in org 1).

## GitHub login

The OAuth apps belong to the `usegalaxy-it` GitHub organization
(*Settings → Developer settings → OAuth Apps*), one per environment, because the
callback URL must match the Grafana address:

| | Callback URL |
|---|---|
| dev | `https://usegalaxy-it.ext.cineca.it:3443/login/github` |
| prod | `https://<Grafana public name>/login/github` |

Client ID and secret go in `grafana_secrets` (`github_client_id`,
`github_client_secret`). The org restricts third-party apps: a new app must be
approved by an owner (*Settings → Third-party access*), otherwise GitHub does not
tell Grafana that the user is a member and the login is refused.

`auth.github` in `grafana_ini`:

- `allowed_organizations: "usegalaxy-it"`: only members of the GitHub org can log in.
- `org_mapping: "*:<public org>:Editor *:<internal org>:Editor"`: every GitHub
  user is in both orgs.
- `role_attribute_path`: the role from the GitHub user data (JMESPath). Grafana
  uses the highest of this and the `org_mapping` role, in both orgs. dev:
  `login && 'Admin'` (everyone Admin); prod: the logins in
  `grafana_secrets.github_admins` are Admin.
- `role_attribute_strict: true`: refuse the login if no role is found, instead of
  silently giving Viewer.

Do not write a role alone in quotes (`role_attribute_path: "'Admin'"`): grafana.ini
drops the quotes around a whole value, the expression becomes the field name
`Admin`, finds nothing and the user gets Viewer. The role is computed again at
every login: changes apply from the next login.

## Anonymous access

With `grafana_anonymous_enabled: true` (dev and prod) visitors without a login
land in the public org (`auth.anonymous.org_name: "{{ grafana_public_org }}"`)
with the Viewer role. They can read every database the `grafana` InfluxDB user
can read, never `status`, and cannot write (see
[InfluxDB databases and users](#influxdb-databases-and-users)).

## Service state (`status` database)

Telegraf has three InfluxDB outputs (`telegraf_agent_output` in
`group_vars/all/telegraf.yml`). The measurements listed in
`_telegraf_status_measurements` (`http_response`, `net_response`,
`systemd_units`) go to `status`, those in `_telegraf_longterm_measurements` to the
`longterm` retention policy of `galaxy`, everything else to `galaxy` (default
policy, 14 days).

### systemd units, on every VM

The `systemd_units` plugin reports the state of the units matching
`telegraf_systemd_units_plugin` (`telegraf.service`, `sshd.service`,
`docker.service`, `nginx.service`, `galaxy-*`, `tusd-*`, `condor.service`,
`postgresql-*`, `redis.service`, `grafana-server.service`, `keycloak*`). Each VM
only reports the units it has. Fields: `active_code` (0 active, 1 reloading,
2 inactive, 3 failed, 4 activating, 5 deactivating), `load_code`, `sub_code`.

`telegraf.service` is on every VM: a VM that stops sending it is down (or its
Telegraf is).

Groups that only report service state (no performance metrics in `galaxy`) set,
in their `inventories/<env>/group_vars/<group>.yml`:

```yaml
telegraf_plugins_default:
  - "{{ telegraf_systemd_units_plugin }}"
```

Today: `rabbitmq`, `celerycluster`, `influxdb`, and `keycloak` in prod.

### Service checks

Defined in `group_vars/all/telegraf.yml`. Addresses come from the inventory
(`ansible_host` of the first host of each group); the `service` tag names each
check, and the dashboard and the alert group by it, not by host.

- Internal services (`telegraf_service_checks`) run on the Galaxy VM: it is on all
  the networks (in prod the Grafana VM cannot reach the HTCondor one) and these are
  the paths Galaxy uses.
- Galaxy over HTTP (`telegraf_galaxy_http_check`) runs on the Grafana VM, so that
  another machine looks at it.

| service | Check |
|---|---|
| `galaxy` | `http_response` on `https://<galaxy_public_hostname>/api/version` |
| `rabbitmq` | TCP 5671 |
| `redis` | TCP 6379 on the RabbitMQ VM |
| `postgresql` | TCP 5432 |
| `influxdb` | TCP 8086 |
| `htcondor` | TCP 9618 on the central manager |

`result_code` is 0 on success. If the Galaxy VM goes down the checks of the internal
services stop too (Galaxy is down anyway, and "Host not reporting" fires).

### Dashboard

*Service status* (`files/grafana/dashboards-internal/service-status.json`, uid
`usegalaxy-it-status`), in the internal org: service checks and hosts reporting
over time, current state of every unit, Galaxy response time.

## Checks

Telegraf on the VMs:

```bash
ansible telegraf -b -m shell -a "systemctl is-active telegraf"
ansible telegraf -b -m shell -a "journalctl -u telegraf --since '5 min ago' --no-pager | grep ' E! ' || echo OK"
```

Data in InfluxDB (from the client inside the container):

```
USE galaxy
SELECT last(usage_idle) FROM cpu WHERE time > now() - 2m GROUP BY host

USE status
SELECT count(active_code) FROM systemd_units WHERE time > now() - 1m GROUP BY host
SELECT last(active_code) FROM systemd_units WHERE time > now() - 1m AND active_code != 0 GROUP BY host, "name"
SELECT last(result_code) FROM net_response WHERE time > now() - 5m GROUP BY service
```

In InfluxDB 1.x `SHOW TAG VALUES` ignores time conditions: it also lists series
that no longer receive data. Use `SELECT` to check what is arriving now. `name`
is an InfluxQL keyword: write it as `"name"`.

Grafana:

```bash
ansible grafana -b -m shell -a "systemctl is-active grafana-server nginx postgresql-18"
ansible grafana -b -m shell -a "curl -sk -o /dev/null -w '%{http_code}\n' https://127.0.0.1/login"
```

From outside, without login, the internal datasource must not be reachable:

```bash
curl -sk -X POST https://<grafana>/api/ds/query -H 'Content-Type: application/json' \
  -d '{"queries":[{"refId":"A","datasource":{"uid":"status"},"rawQuery":true,"query":"SHOW MEASUREMENTS"}],"from":"now-1h","to":"now"}'
# expected: {"message":"Data source not found"}
```

## Grafana datasources

| Datasource | uid | Org | Database | InfluxDB user |
|---|---|---|---|---|
| Galaxy | `P9B81C0353945995B` | public | `galaxy` | `grafana` |
| InfluxDB - internal | `P97EDD1499B7D2981` | public | `_internal` | `grafana` |
| Galaxy Historical | `PEBD82B4560F292BD` | public | `galaxy_stats` | `grafana` |
| GRT Tool Usage | `PA4245ACF5D5D4D2B` | public | `grt` | `grafana` |
| Notifications | `P788011833A5A0F22` | public | `notifications` | `grafana` |
| Status | `status` | internal | `status` | `grafana_internal` |

They are provisioned: they cannot be edited from the UI. The `uid`s are fixed:
dashboards exported as JSON use them to find the datasource, and they must stay
the same between dev and prod.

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

## Adding a metric and a dashboard

From the data to the panel, dev first, then prod with the same commands from the
prod control node.

1. **Collect it with Telegraf.** Prefer a built-in input plugin. Inputs for every
   VM go in `group_vars/all/telegraf.yml`; inputs for one group go in
   `telegraf_plugins_extra` of `inventories/<env>/group_vars/<group>.yml` (on the
   Galaxy VM: the `telegraf_galaxy_inputs` dict). Same entry in dev and prod.
   - Database queries: `postgresql_extensible` with `queries`, as `galaxy_users`.
     Add `tagexclude = ["server", "db"]` (the connection string as a tag splits
     the series when the address changes). The `telegraf` DB user only reads what
     `database.yml` grants: new grants there, with the `db_users` tag, then
     `database.yml --tags db_users`.
   - A script only if no plugin fits: `exec`, printing Influx line protocol, as
     `files/telegraf/galaxy-active-ips`. If it reads root-only files: root-owned
     script without arguments, and a sudoers rule for that one command.
2. **Check it on the VM** after `telegraf.yml --limit <group>`:
   `telegraf --config /etc/telegraf/telegraf.conf --config-directory /etc/telegraf/telegraf.d --test --input-filter <plugin>`
   prints the points and writes nothing. No output and no error: look at the
   generated `telegraf.d/<name>.conf` (a role older than `requirements.yaml`
   drops `queries`).
3. **Retention.** Everything goes to the 14-day default policy of `galaxy`. To
   keep a measurement one year, add it to `_telegraf_longterm_measurements`;
   panels then read `FROM "longterm"."<measurement>"`. Data written before stays
   in the default policy.
4. **Build the panel in the dev Grafana**, in the org where it will live (public:
   anyone can query the whole datasource, so nothing that must stay internal).
   Raw InfluxQL with `$timeFilter`. A stat panel showing the last value also needs
   `AND time > now() - 5m`, or it keeps showing an old value when the data stops.
   A variable listing hosts: `SHOW TAG VALUES WITH KEY = "host" WHERE "host" =~ /.+/`.
   The WHERE that matches every host is on purpose: without a WHERE, InfluxDB reads
   the list of tag values of its index, which keeps the values of dropped series
   (old host names after `DROP SERIES`); with it, only hosts that still have series.
   Filter by name with a pattern that matches dev and prod (exec nodes: `/condor-exec/`).
5. **Save it in the repo.** Dashboard settings → JSON Model, copy it to
   `files/grafana/dashboards/` (public) or `files/grafana/dashboards-internal/`
   (internal). Not "Export for sharing externally": it replaces the datasource
   uids with placeholders. Give the dashboard its own `uid`.
6. **Deploy Grafana**: `grafana.yml --limit grafana --skip-tags hardening`, with
   `ANSIBLE_ALLOW_BROKEN_CONDITIONALS=True` if a dashboard file was removed or
   renamed. Dashboards are provisioned with `allowUiUpdates: false`: changes made
   in the UI cannot be saved, the JSON in the repo is the source.
7. **Alert, if needed**: a rule in `files/grafana/alerting/rules.yml` (start from
   an existing one), deployed by the same `grafana.yml` run.

Never `--diff` on `telegraf.yml` or `grafana.yml`: it prints the InfluxDB, SMTP
and GitHub secrets.

## Pre-prod checklist

- [x] InfluxDB VM (10.10.9.24 and 10.10.10.26), data storage on `/data`
- [x] Grafana VM (10.10.9.23), reached on 443 from the reverse proxy (10.10.9.26)
- [ ] Reverse proxy: public name, certificate, proxy to Grafana trusting the internal CA (or not verifying it)
- [ ] `[influxdb]` and `[grafana]` groups in `inventories/prod/inventory`, and in the `telegraf` group
- [ ] `internal_ca_dir`, `internal_ca_cn`, `internal_ca_vault_required`, `stats_secrets_file` in `inventories/prod/group_vars/all/vars.yml`
- [ ] Prod CA in `inventories/prod/group_vars/all/internal_ca.yml` (vault)
- [ ] `galaxy_public_hostname` in `inventories/prod/group_vars/all/vars.yml` (Galaxy service check)
- [ ] Prod secrets file (vault), with `influxdb.url` = the address the VMs use to reach InfluxDB through the VPN, `grafana_internal`, `github_*`, `github_admins`
- [ ] Prod `influxdb_data_device` checked with `lsblk`
- [ ] If `influxdb.url` is a name, add it to the InfluxDB `internal_tls_sans`
- [ ] Grafana public name in `inventories/prod/group_vars/grafana.yml`
- [x] Grafana login method decided: GitHub
- [ ] Prod GitHub OAuth app in the `usegalaxy-it` org, with the prod callback
- [x] VMs with Telegraf: `telegraf` group in the inventory
- [ ] Keycloak check (prod), URL to be decided
- [ ] RabbitMQ port in prod (5671 TLS or 5672) for the service check
- [ ] Backup of the Grafana PostgreSQL (the prod `ca.key` is backed up by the vault)
- [x] Dashboards saved as JSON in the repo: Node Detail and InfluxDB (public, from [usegalaxy-eu/grafana-dashboards](https://github.com/usegalaxy-eu/grafana-dashboards)), Service status and Users (internal); more to choose
- [ ] After the first prod run of `influxdb.yml`: `SHOW GRANTS` as in [InfluxDB databases and users](#influxdb-databases-and-users)
- [ ] Jenkins prod job installs the collections from `requirements.yaml` (`grafana.grafana` >= 6.2.0, needed for `grafana_dashboards_dir`)
- [ ] Alerts: rules (`files/grafana/alerting/rules.yml`), Telegram message (`telegram.tmpl`) and contact point provisioned by `grafana_orgs`; prod Telegram channel and bot token in the prod secrets file; alert emails through Galaxy's Gmail account to `grafana_secrets.alert_emails` (vault list; none while empty). `grafana.ini` holds the SMTP and GitHub secrets: never `--diff` on `grafana.yml`
