# usegalaxy.eu infrastructure playbook

Ansible playbooks for UseGalaxy.it infrastructure.   
<!-- For the playbook managing Galaxy itself, see https://github.com/galaxyproject/usegalaxy-playbook/ -->

## Provisioned infrastructure

At least 5 VMs are required:
| VM                       | Image      | Tested on                          |
| ------------------------ | ---------- | ---------------------------------- |
| Galaxy VM                | RockyLinux | RockyLinux 9.1                     |
| NFS server               | vggp       | vggp-v60-j225-1a1df01ec8f3-dev.raw |
| HTCondor Central Manager | vggp       | vggp-v60-j225-1a1df01ec8f3-dev.raw |
| Database                 | RockyLinux | RockyLinux 9.1                     |
| Rabbit-MQ server         | RockyLinux | RockyLinux 9.1                     |

Addtitional VMs for Database management:
| VM      | Image      | Tested on      |
| ------- | ---------- | -------------- |
| Replica | RockyLinux | RockyLinux 9.2 |
| Backup  | RockyLinux | RockyLinux 9.2 |

vggp images are located at https://usegalaxy.eu/static/vgcn/  
Recommended to use the latest main version.


## Requiremets

On the control VM you need to install:
1. Virtual environment

```
python3 -m venv master_env/
```
2. Ansible [core 2.11.3] in the venv

```
. master_env/bin/activate
pip install wheel ansible-core==2.11.3
```
3. Install the roles and collections that are not tracked in this repository (all from GitHub; `--no-deps` because
   every dependency is listed in `requirements.yaml`)

```
ansible-galaxy install -r requirements.yaml --force --no-deps
```

## Infrastructure-playbook

`hosts` inventory file contains each infrastructure element created using Terraform (IP adresses of machines and FQDNs)  
Make sure, there are FQDNs for Galaxy and RabbitMQ VMs.  

### Configuration playbooks in order of execution

1. `db_cluster.yml` creates PostgresQL cluster: `database`, `replica` and `backup` servers. Variables:  
   - `group_vars/database.yml` (backup and replication are enabled by default, may be changed in this var file)  
   - `secret_group_vars/db-main.yml` (sensitive data)  
2. `mount.yml` creates shared directories.
3. `central-manager.yml` creates and configures HTCondor Central Manager. Variabes:  
   - `group_vars/central-manager.yml`
   - `secret_group_vars/htcondor.yml` (sensitive data)
4. `sn06.yml` creates and configures Galaxy instance. Variables:
   - `group_vars/gxconfig.yml` (the base galaxy configuration)
   - `secret_group_vars/db-main.yml` (database secrets)
   - `secret_group_vars/htcondor.yml` (condor secrets)
   - `secret_group_vars/rabbitmq.yml` (rabbitmq and pulsar secrets)
   - `secret_group_vars/all.yml` (all of the other assorted secrets)
5. `rabbitmq.yml` configures RabbitMQ server. Variables:
   - `group_vars/rabbitmq.yml`
   - `secret_group_vars/rabbitmq.yml`

Executors for HTCondor are managed by Terrform+Jenkins (https://github.com/usegalaxy-it/vgcn-infrastructure)

### Galaxy deploy (Jenkins)

The production Galaxy (`usegalaxy_it_prod.yml`) is deployed by Jenkins with `jenkins/JenkinsFile.prod` (dev:
`jenkins/Jenkinsfile.dev`). Each build starts from a clean workspace, installs the roles pinned in `requirements.yaml`
with `--force` (the copies vendored in `roles/` are replaced) and runs:

```
ansible-playbook -i inventories/prod --vault-password-file "$VAULT_PASS" usegalaxy_it_prod.yml
```

No `--extra-vars` are needed: `os_env_umask: "022"`, previously passed on the command line, is in
`inventories/prod/group_vars/usegalaxy_it.yml`, so a manual run behaves like a Jenkins build. The Galaxy directories
(`/opt/galaxy`, `server`, `venv`, `config`, `mutable-*`) get mode `0750`, group `galaxy`: the `galaxyproject.galaxy`
role computes `__galaxy_dir_perms` with `set_fact`, so it cannot be set in `group_vars`. nginx runs as `galaxy` and can
read `/opt/galaxy/server`; other users need `sudo` to enter `/opt/galaxy`.

### Jenkins (`build.yml`)

`build.yml` configures the Jenkins controller. Variables:
   - `group_vars/build.yml`
   - `secret_group_vars/jenkins.yml` (sensitive data)

The `geerlingguy.java` and `geerlingguy.jenkins` roles use conditionals that evaluate to strings, which
ansible-core 2.19+ rejects. Run the playbook with broken conditionals allowed:

```
ANSIBLE_ALLOW_BROKEN_CONDITIONALS=True ansible-playbook -i inventories/prod build.yml
```

### Keycloak (`keycloak_prod.yml`)

`keycloak_prod.yml` deploys Keycloak on `auth.elixirservices.it` (inventory group `keycloak`) as a docker compose
stack in `/data/keycloak`: `postgres_db`, `keycloak_app` and the `nginx_proxy` reverse proxy. Variables:
   - `inventories/prod/group_vars/keycloak.yml` (image versions, JVM options, custom theme switch)
   - `secret_group_vars/all.yml` (database and admin credentials, rendered into `/data/keycloak/.env`)
   - `secret_group_vars/os.yml` (service user password): **not tracked in this repository**, it exists only on the
     control VM and must be recreated there when the control VM is rebuilt

Templates: `templates/keycloak/compose.yml.j2`, `templates/keycloak/keycloak_prod.conf.j2`, `templates/keycloak/env.j2`
and `templates/nginx/keycloak-ssl.j2`. The login theme lives in `files/keycloak/themes/usegalaxy-it/` and is copied to
`/data/keycloak/themes/` (enabled by `keycloak_custom_themes_enabled`). A theme change restarts `keycloak_app` and clears
its theme cache. The certificate is managed by `usegalaxy-eu.certbot` and is only requested if it does not exist yet.

All images are pinned in `inventories/prod/group_vars/keycloak.yml` (`_keycloack_version`, `_kc_postgresql_version`,
`keycloak_nginx_image`). To upgrade a component, bump its version there. Changing an image recreates its container:
a PostgreSQL change restarts the database, so run it when a short login outage is acceptable.

Run a dry-run first, check the diff, then apply (the certbot role has string conditionals, see the Jenkins note above):

```
ANSIBLE_ALLOW_BROKEN_CONDITIONALS=True ansible-playbook -i inventories/prod keycloak_prod.yml --check --diff
ANSIBLE_ALLOW_BROKEN_CONDITIONALS=True ansible-playbook -i inventories/prod keycloak_prod.yml
```

The `--diff` output includes `/data/keycloak/.env` when it changes, i.e. the database and admin passwords: do not share
it unredacted. After the run, check the stack on the Keycloak VM:

```
docker ps --format '{{.Names}}\t{{.Image}}\t{{.Status}}'
curl -sI https://auth.elixirservices.it/ | head -1
```

### CVMFS Stratum 1 and squid proxies (`cvmfs.yml`)

`cvmfs.yml` has two plays, one per inventory group (see #81):
   - `cvmfsstratum1servers` (`vm-stratum-01`, public name `cvmfs1.elixirservices.it`): CVMFS Stratum 1. Replicas
     live in `/srv/cvmfs` on the 60 TB volume mounted on `/srv`. Squid listens on port 80 in front of Apache
     (port 8008, localhost only); the play opens port 80 in firewalld. Variables: `inventories/prod/group_vars/cvmfsstratum1servers.yml`
   - `cvmfslocalproxies` (`vm-squid-01`, `vm-squid-02`): squid forward proxies on port 3128 for the CVMFS clients of
     our two private networks. The cache is on the 1 TB volume mounted on `/var/spool/cvmfs`. Variables:
     `inventories/prod/group_vars/cvmfslocalproxies.yml`, template `templates/cvmfs/localproxy_squid.conf.j2`
   - `secret_group_vars/os.yml` (sudo password): **not tracked in this repository**, it exists only on the control VM

Each play first checks that its data volume is mounted (`/srv`, `/var/spool/cvmfs`) and stops if it is not.

The roles come from `requirements.yaml` (`galaxyproject.cvmfs` is pinned to a commit of upstream `main`). After
changing them, update the installed roles:

```
ansible-galaxy role install -r requirements.yaml --force
```

**Stratum 1.** The replicated repositories are listed in `usegalaxy_it_cvmfs_replicas`. Add them one at a time:
when a repository is added, the play runs its initial snapshot and waits for it to finish. This takes minutes for
`cvmfs-config`, but many hours for `data` or `singularity`. Run the play in `tmux`, so that a dropped SSH session
does not interrupt it:

```
tmux new -s cvmfs
ansible-playbook -i inventories/prod cvmfs.yml --limit cvmfsstratum1servers 2>&1 | tee ~/cvmfs-$(date +%F).log
# detach: Ctrl-b d, reattach: tmux attach -t cvmfs
```

Re-running the play does not snapshot existing replicas again. A cron job (`/etc/cron.d/ansible_cvmfs_stratum1_snapshot`)
keeps them up to date. Check a replica on the Stratum 1:

```
cvmfs_server info <repository>
curl -sI http://localhost/cvmfs/<repository>/.cvmfspublished         # squid, port 80
curl -sI http://127.0.0.1:8008/cvmfs/<repository>/.cvmfspublished    # Apache
curl -sI http://cvmfs1.elixirservices.it/cvmfs/<repository>/.cvmfspublished   # public name, from outside
```

**Squid proxies.**

```
ansible-playbook -i inventories/prod cvmfs.yml --limit cvmfslocalproxies
```

Then, from a node on each network, check that the proxy forwards to our Stratum 1:

```
curl -sI -x http://<squid>:3128 http://<stratum1 internal IP>/cvmfs/cvmfs-config.galaxyproject.org/.cvmfspublished
```

The CVMFS clients (Galaxy, Celery, HTCondor nodes) are configured by their own playbooks.
