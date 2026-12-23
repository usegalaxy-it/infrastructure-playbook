# usegalaxy_it.cvmfs_clients

CVMFS client configuration for all usegalaxy.it nodes (HTCondor exec, Galaxy web, Celery).
Use it in the playbooks in place of `galaxyproject.cvmfs`:

```yaml
  roles:
    - role: usegalaxy_it.cvmfs_clients
      tags: cvmfs
```

What it does:

1. picks the site squid proxies for the client's network (see below) and runs `galaxyproject.cvmfs` (client: packages, keys, cvmfs-config repository, `/etc/cvmfs/default.local`);
2. writes `/etc/cvmfs/config.d/<repository>.local` for the repositories replicated on our
   Stratum 1 (`usegalaxy_it_cvmfs_local_replicas`): our Stratum 1 first, the public ones as
   fallback, GeoAPI off;
3. reloads the client (`cvmfs_config reload`, hot: running jobs keep working) only if
   `default.local` or a `config.d/*.local` file changed.

Variables (see `defaults/main.yml`): `usegalaxy_it_cvmfs_local_replicas`,
`usegalaxy_it_cvmfs_stratum1`, `usegalaxy_it_cvmfs_public_stratum1`, `usegalaxy_it_cvmfs_squid_proxies`.

The playbook must gather facts (the client's addresses are read from `ansible_facts`).

Site squid proxies: before `galaxyproject.cvmfs` the role sets `cvmfs_http_proxies`
(CVMFS_HTTP_PROXY in default.local) to the entry of `usegalaxy_it_cvmfs_squid_proxies` for
the client's network (same /24), then `DIRECT`; a network that is not listed stays on
`DIRECT`. To move a network to the proxies: open port 3128 to it
(`cvmfs_squid_firewall_networks`, proxy play), then add its entry to the dictionary.

`--tags cvmfs` runs only this part of a playbook.
