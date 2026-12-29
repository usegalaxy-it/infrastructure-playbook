# Roles

Roles live in two folders (`roles_path = roles:usegalaxyit_roles` in `ansible.cfg`):

- **`usegalaxyit_roles/`**: the roles written for usegalaxy.it (for example `internal_tls`,
  `grafana_orgs`, `usegalaxy_it.keycloak`, `usegalaxy-it.postgres_replication`). A new role of
  ours goes here.
- **`roles/`**, which holds two kinds of roles:
  - **roles from `requirements.yaml`**, installed on the control node and by Jenkins with
    `ansible-galaxy install -r requirements.yaml --force --no-deps`. They are not committed: `roles/` is in
    `.gitignore`, and the pinned version in `requirements.yaml` is the one that runs;
  - **local roles written by others**, committed here because they cannot be installed from
    GitHub (most were copied from the usegalaxy.eu playbook; `pdg.galaxy_session_cleanup` from
    usegalaxy.be). Since `roles/` is ignored, add a new one with `git add -f roles/<name>`.

`usegalaxy-it.galaxy-systemd` stays in its own repository and is installed from
`requirements.yaml`: it is a fork of the usegalaxy.eu role, to be realigned with it.

After pulling a change to `requirements.yaml`:

    ansible-galaxy install -r requirements.yaml --force --no-deps

## Local roles not used by any playbook, kept on purpose

Not installable elsewhere, kept in case we start using them. Most come from
[usegalaxy-eu/infrastructure-playbook](https://github.com/usegalaxy-eu/infrastructure-playbook/tree/master/roles),
where newer versions may exist: compare before using one.

| Role | What it does |
|---|---|
| `usegalaxy-eu.galaxy-slurp` | Job statistics from the Galaxy database into InfluxDB (failed vs launched jobs) |
| `usegalaxy-eu.galaxy-cleanup` | Nightly Galaxy cleanup through gxadmin (we have our own cron) |
| `usegalaxy-eu.fix-stuck-handlers` | Galaxy maintenance cron: restarts handlers that stop picking up jobs |
| `usegalaxy-eu.fix-unscheduled-jobs`, `usegalaxy-eu.fix-unscheduled-workflows` | Galaxy maintenance crons: jobs and workflow invocations left unscheduled |
| `usegalaxy-eu.fix-failing-to-fail-jobs` | Galaxy maintenance cron: jobs that never reach the error state |
| `usegalaxy-eu.fix-user-quotas`, `usegalaxy-eu.fix-missing-api-keys`, `usegalaxy-eu.fix-oidc` | Galaxy maintenance: user quotas, API keys, OIDC identities |
| `usegalaxy-eu.fix-galaxy-server-dir` | Galaxy maintenance: ownership of the server directory |
| `usegalaxy-eu.log-cleaner`, `hxr.galaxy-cron`, `hxr.admin-tools` | Log cleanup, Galaxy cron jobs, admin tools on the VMs |
| `hxr.monitor-galaxy`, `hxr.monitor-galaxy-queue`, `hxr.monitor-galaxy-journalctl`, `hxr.monitor-uwsgi` | Telegraf inputs for Galaxy |
| `hxr.monitor-ssl`, `hxr.monitor-email` | Telegraf inputs for certificates and mail |
| `hxr.monitor-cvmfs`, `hxr.monitor-squid` | Telegraf inputs for CVMFS and squid (Stratum 1, site proxies) |
| `usegalaxy-eu.galaxy-procstat`, `usegalaxy-eu.monitor-disk-access-time`, `usegalaxy-eu.monitoring` | Other Telegraf inputs |
| `hxr.simple-nagios`, `hxr.api-check` | Simple service checks |
| `hxr.sentry`, `sentry` | Sentry error tracking |
| `usegalaxy-eu.subdomain-themes` | Themes of the Galaxy custom sites (subdomains) |
| `usegalaxy-eu.gie-deployer`, `usegalaxy-eu.gie-node-proxy`, `hxr.gx-cookie-proxy` | Interactive tools (we use `usegalaxy_eu.gie_proxy`) |
| `usegalaxy-eu.webhooks`, `usegalaxy-eu.gapars-galaxy` | Galaxy webhooks, GAPARS |

## Installable roles not used now

Removed from the repository and from `requirements.yaml`. To use one, add it back to
`requirements.yaml`:

| Role | Source |
|---|---|
| `usegalaxy_eu.fs_maintenance` | Ansible Galaxy `usegalaxy_eu.fs_maintenance`, [GitHub](https://github.com/usegalaxy-eu/ansible-fs-maintenance). 0.1.0 fails with ansible-core >= 2.19: replaced by the tmpwatch cron tasks (#78) |
| `galaxyproject.tiaas2` | [GitHub](https://github.com/usegalaxy-eu/ansible-tiaas2) (TIaaS; its configuration is in the history of `chore/repo-cleanup`) |
