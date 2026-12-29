# Reverse proxy, certificates and internal CA (dev)

This document describes how the development environment is exposed to the
internet through a single public IP, how certificates are managed and how the
internal services talk to each other.

## Architecture

The CINECA cloud provides **a single floating IP**, assigned to the control node
(`control-galaxy`). An nginx reverse proxy running on that machine forwards the
traffic to the internal VMs.

```
internet → control-galaxy (131.175.80.230, nginx "stream", TCP only)
             :80    → Galaxy:80     certbot + redirect to https
             :443   → Galaxy:443    Galaxy
             :3443  → Grafana:443   Grafana (dev only)
             (5671 and 9443 prepared but closed)

private network 192.168.0.0/24
  Galaxy   ──TLS 5671──▶  RabbitMQ
  Celery   ──TLS 5671──▶  RabbitMQ
  HTCondor CM, exec nodes, NFS, database, ...
```

The proxy works at the **TCP** level (nginx `stream` module): it does not decrypt
the traffic and holds no certificates. TLS is handled by the VMs that serve the
services.

## The proxy

Files:

- `revproxy_dev.yml`: the playbook;
- `templates/proxy/nginx.conf.j2`: the full nginx configuration;
- `inventories/dev/group_vars/proxy.yml`: the ports to forward.

The control node is in the `proxy` group of the inventory, with
`ansible_connection=local`.

Ports are configured only through the `proxy_streams` list:

```yaml
proxy_streams:
  - name: galaxy_http
    listen: 80
    backend_group: usegalaxy_it    # the first host of the group is used
    backend_port: 80
  - name: galaxy_https
    listen: 443
    backend_group: usegalaxy_it
    backend_port: 443
```

To add a service, add an item to the list and run `ansible-playbook revproxy_dev.yml`
again. Backend IPs come from the inventory.

Notes:

- the playbook works on both Ubuntu (control node) and RHEL/Alma;
- the template replaces the whole `/etc/nginx/nginx.conf` and does **not** contain
  an `http` block: on that machine nginx is only a TCP proxy;
- `proxy_timeout 1h` keeps long-lived connections (websocket, AMQP) open;
- the per-connection log is `/var/log/nginx/stream_access.log`
  (`200` = ok, `502` = backend unreachable).

Security groups on the control node: `public-web` (80, 443, 8080; 8080 is not
used) and `grafana-dev` (3443).

## Certificates

| Where | Certificate | Managed by |
|---|---|---|
| Galaxy (443, public) | Let's Encrypt | `usegalaxy-eu.certbot` on the Galaxy VM |
| RabbitMQ (5671 and management page) | signed by the **internal CA** | `internal_tls` role |
| InfluxDB (8086), Grafana (dev) | signed by the **internal CA** | `internal_tls` role |

### Galaxy public certificate

- The public name is the `galaxy_public_hostname` variable. In dev it is
  `usegalaxy-it.ext.cineca.it` (a CNAME of `fip-131-175-80-230.gaia.cineca.it`).
- `certbot_domains` must contain **only** the public name (Let's Encrypt rejects
  internal names):
  ```yaml
  certbot_domains:
    - "{{ galaxy_public_hostname }}"
  ```
- nginx always uses `/etc/ssl/certs/fullchain.pem`; certbot's post-renewal script
  copies the certificate of `certbot_domains[0]` there.

**When the public name changes:**

1. create the DNS record pointing to the floating IP and check it with `dig +short <name>`;
2. change `galaxy_public_hostname`;
3. run the Galaxy playbook again (and `grafana.yml`, whose dev URL and
   certificate depend on the same name);
4. update the redirect URIs of the Galaxy client in Keycloak;
5. delete the old certificate: `certbot delete --cert-name <old-name>`.

### Internal CA

RabbitMQ is not reachable from the internet, so Let's Encrypt cannot issue a
certificate for it. Internal traffic uses a small CA managed with Ansible.

- `ca.key` (secret) and `ca.crt` (public) are in the vault
  (`inventories/<env>/group_vars/all/internal_ca.yml`), which is also their backup.
  Every run writes them to `internal_ca_dir` on the machine running Ansible
  (`~/usegalaxy-internal-ca/<env>` of the user running it), where the signed node
  certificates are kept too.
- Losing `ca.key` would mean generating a new CA and distributing it to every
  client again: with `internal_ca_vault_required: true` the play refuses to create a
  new one when the vault variables are missing.
- The CA is valid for 10 years, server certificates for 2 years: running the
  playbook again renews them.

#### The `internal_tls` role

`usegalaxyit_roles/internal_tls/` generates the key **on the VM** (it never leaves the
machine), has it signed by the CA on the machine running Ansible and installs the files
**in the same paths certbot used**:

| File | Used by |
|---|---|
| `/etc/ssl/certs/cert.pem` | server certificate (RabbitMQ) |
| `/etc/ssl/certs/fullchain.pem` | certificate + CA (nginx, RabbitMQ `cacertfile`, InfluxDB) |
| `/etc/ssl/certs/internal-ca.pem` | CA only |
| `/etc/ssl/user/privkey-<user>.pem` | private key, one copy per user |

The role is **not** called from the playbook: it is hooked into the
`galaxyproject.nginx` role in place of certbot.

```yaml
# inventories/dev/group_vars/rabbitmq.yml
nginx_ssl_role: internal_tls
internal_tls_sans:
  - "DNS:{{ inventory_hostname }}"
  - "IP:{{ ansible_host }}"
internal_tls_key_users:
  - nginx
  - { name: rabbitmq, owner: "999" }   # rabbitmq UID inside the container
internal_tls_reload_containers:
  rabbit_hole: "rabbitmqctl eval 'ssl:clear_pem_cache().'"
```

Why `nginx_ssl_role`: when HTTPS servers are defined (`nginx_ssl_servers`),
`galaxyproject.nginx` runs the role named in `nginx_ssl_role` to obtain the
certificates. If the variable is not defined it tries to copy them from the repo
(`files/ssl/`) instead, and fails.

`owner: "999"`: RabbitMQ runs in a container whose user has UID 999, different
from the host `rabbitmq` user (UID 1999). The key must belong to the container
UID, otherwise RabbitMQ does not start
(`ssl_options.keyfile invalid ... cannot be read`).

When the certificate or key changes, the role reloads nginx (if it is running),
runs the command given in `internal_tls_reload_containers` inside each listed
container, and restarts the containers in `internal_tls_restart_containers`.
RabbitMQ does not need a restart: `ssl:clear_pem_cache()` makes it read the new
certificate for new connections, while open ones (Galaxy, Celery) stay up; if the
command fails the container is restarted. InfluxDB 1.8 reads the certificate only
at startup, so it is restarted.

The `internal_ca_dir`, `internal_ca_cn` and `internal_ca_vault_required` variables
are in `inventories/dev/group_vars/all/vars.yml`; the CA itself is in
`inventories/dev/group_vars/all/internal_ca.yml` (vault). See
[stats_stack.md](stats_stack.md#internal-ca) for how a CA is put in the vault.

#### Clients: trusting the CA

Clients connecting to RabbitMQ must trust the CA. `trust_internal_ca.yml` copies
`ca.crt` into the system trust store and updates it (`update-ca-trust` on RHEL,
`update-ca-certificates` on Debian/Ubuntu). It also writes the CA from the vault to
`internal_ca_dir` (or creates it, where the vault is not required).

It must be included in the **`pre_tasks`** (not the `post_tasks`) of the client
playbooks: Galaxy must trust the CA before its services start, otherwise the
`Restart Galaxy` handler hangs waiting for a gunicorn that never comes up.

```yaml
  pre_tasks:
    - name: Trust internal CA
      ansible.builtin.include_tasks: trust_internal_ca.yml
      when: internal_ca_dir is defined
```

It is currently included in: `usegalaxy_it_dev.yml`, `celerycluster_dev.yml`,
`prepare_node_dev.yml`, `telegraf.yml`. `trust_ca.yml` runs it on every host of the
inventory.

## RabbitMQ

- Listens **only** with TLS on 5671 (`listeners: tcp: none`).
- Galaxy, Celery and Flower connect with `...:5671/...?ssl=1` URLs.
- The library used by Galaxy (`py-amqp`) checks that the certificate is signed by
  a trusted CA, but does **not** check the name.
- `rabbitmq_dev.yml`: certbot removed, `rabbitmq` (UID 1999) and `nginx` users
  created in the `pre_tasks` before the roles, `initscripts-service` installed
  (needed by `os_hardening` to restart auditd).
- On the RabbitMQ VM, nginx serves the RabbitMQ **management page**
  (443 → 15672), not the AMQP traffic.

The RabbitMQ host name in the inventory is still the one from the old setup
(`rabbitmq-usegalaxy-it...`). `rabbitmq_url` must match one of the certificate
SANs (inventory name or IP).

## Galaxy: proxy-related notes

- **tusd hook.** tusd receives the uploads and then notifies Galaxy through an
  HTTPS hook. The URL uses the public name:
  ```yaml
  - "-hooks-http=https://{{ galaxy_public_hostname }}/api/upload/hooks"
  ```
- **`/etc/hosts` on the Galaxy VM.** The public name is resolved locally, so the
  calls Galaxy makes to itself (e.g. the tusd hooks) do not go out to the
  internet and back in through the proxy, and the certificate stays valid:
  ```yaml
  - name: Resolve public hostname locally (tusd hooks)
    ansible.builtin.lineinfile:
      path: /etc/hosts
      line: "127.0.0.1 {{ galaxy_public_hostname }}"
  ```

## Open work

- RabbitMQ management page on `https://<name>:9443`, served by the Galaxy nginx
  (which has the public certificate) and forwarded to RabbitMQ.
- Flower under `https://<name>/flower` through the Galaxy nginx.
- Keycloak under `https://<name>/auth`.
- **RabbitMQ in prod**: Galaxy and RabbitMQ currently talk in plain text (AMQP
  without TLS) on the CNR private network. To be moved to TLS with the prod
  internal CA, as already done in dev (`nginx_ssl_role: internal_tls` on the
  `rabbitmq` group, CA in the clients' trust store with `trust_ca.yml`).
