# Certificates

| Kind | Where | Renewed by |
|---|---|---|
| Let's Encrypt | Galaxy (`usegalaxy.it`), RabbitMQ (public name, for the remote Pulsar), Keycloak, reverse proxy (`stats`, `build`, `monitor`) | certbot on each VM, from 30 days before expiry (`certbot_auto_renew`) |
| Internal CA (2 years) | Grafana, InfluxDB; RabbitMQ in dev | the `internal_tls` role, from 60 days before expiry (`internal_tls_renew_days`), when a playbook that includes it runs |
| Internal CA itself (10 years) | `inventories/<env>/group_vars/all/internal_ca.yml` (vault) | by hand |

The internal certificates cannot renew themselves on the VMs: signing needs the CA
key, which is only on the controller. `certificates.yml` does it every night, from
Jenkins (`jenkins/Jenkinsfile.certs.<env>`, 04:00):

1. renews the internal certificates that expire within 60 days (tag `renew`);
2. checks every certificate on the VMs, in `/etc/letsencrypt/live/*/` and
   `/etc/ssl/certs/` (tag `check`), and fails if one expires within 14 days: Jenkins
   then sends the log, with the list. A Let's Encrypt certificate still there at
   14 days means certbot has been failing for two weeks: on that VM,
   `certbot renew --dry-run` as root shows why. Use the certbot of root's crontab
   (`crontab -l | grep certbot`): some VMs have it in a virtualenv
   (`/opt/certbot/bin/certbot`), not in the `PATH`.

The Certificates dashboard (internal Grafana org) shows what each service really serves:
Telegraf on the Galaxy VM opens a TLS connection to it with its public name every 10
minutes (`telegraf_cert_targets` in `inventories/<env>/group_vars/usegalaxy_it.yml`), and
reads the internal CA file. The alert "Certificate expiring" fires under 14 days. It
catches what the files cannot show, such as a certificate renewed on disk but not loaded
by the service. A new public name goes in `telegraf_cert_targets` too.

Keycloak (`auth`) keeps port 80 closed: the `nginx_proxy` container publishes only
443, and certbot renews in standalone mode, opening port 80 itself only while Let's
Encrypt checks it. After a renewal, `/etc/letsencrypt/renewal-hooks/post/ansible.sh`
(`certbot_post_renewal` in `keycloak_prod.yml`) reloads nginx in the container.

```
ansible-playbook -i inventories/<env> certificates.yml               # renew and check
ansible-playbook -i inventories/<env> certificates.yml --tags check  # only the check
```
