# usegalaxy_it.cvmfs_clients

CVMFS client configuration for all usegalaxy.it nodes (HTCondor exec, Galaxy web, Celery).
Use it in the playbooks in place of `galaxyproject.cvmfs`:

```yaml
  roles:
    - role: usegalaxy_it.cvmfs_clients
      tags: cvmfs
```

What it does:

1. runs `galaxyproject.cvmfs` (client: packages, keys, cvmfs-config repository, `/etc/cvmfs/default.local`);
2. writes `/etc/cvmfs/config.d/<repository>.local` for the repositories replicated on our
   Stratum 1 (`usegalaxy_it_cvmfs_local_replicas`): our Stratum 1 first, the public ones as
   fallback, GeoAPI off;
3. reloads the client (`cvmfs_config reload`, hot: running jobs keep working) only if
   `default.local` or a `config.d/*.local` file changed.

Variables (see `defaults/main.yml`): `usegalaxy_it_cvmfs_local_replicas`,
`usegalaxy_it_cvmfs_stratum1`, `usegalaxy_it_cvmfs_public_stratum1`.

Site squid proxies are set per network with `cvmfs_http_proxies` (variable of
`galaxyproject.cvmfs`) in the group_vars of each group, for example
`inventories/prod/group_vars/htcondor_exec.yml`.

`--tags cvmfs` runs only this part of a playbook.
