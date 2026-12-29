# usegalaxy_it.cvmfs_clients

Completes `galaxyproject.cvmfs` on the CVMFS clients of usegalaxy.it (HTCondor exec, Galaxy
web, Celery). Run it right after it, with the same tag:

```yaml
  roles:
    - role: galaxyproject.cvmfs
      tags: cvmfs
    - role: usegalaxy_it.cvmfs_clients
      tags: cvmfs
```

What it does:

1. writes `/etc/cvmfs/config.d/<repository>.local` for the repositories replicated on our
   Stratum 1 (`usegalaxy_it_cvmfs_local_replicas`): our Stratum 1 first, the public ones as
   fallback, GeoAPI off;
2. reloads the client (`cvmfs_config reload`, hot: running jobs keep working) if a
   `config.d` file changed or `galaxyproject.cvmfs` modified `default.local` in this run
   (mtime after the facts were gathered).

Variables (see `defaults/main.yml`): `usegalaxy_it_cvmfs_local_replicas`,
`usegalaxy_it_cvmfs_stratum1`, `usegalaxy_it_cvmfs_public_stratum1`.

Site squid proxies are not set here: `cvmfs_http_proxies` (variable of
`galaxyproject.cvmfs`) is computed from the client's network in
`inventories/prod/group_vars/all/cvmfs.yml` (`usegalaxy_it_cvmfs_squid_proxies`).

The playbook must gather facts (client addresses and play start time).
`--tags cvmfs` runs only the CVMFS client part of a playbook.
