# usegalaxy_it.cvmfs_clients

CVMFS client configuration for all usegalaxy.it nodes (HTCondor exec, Galaxy web, Celery).
Use it in the playbooks in place of `galaxyproject.cvmfs`:

```yaml
  roles:
    - role: usegalaxy_it.cvmfs_clients
      tags: cvmfs
```

What it does:

1. picks the site squid proxies for the client (see below) and runs `galaxyproject.cvmfs` (client: packages, keys, cvmfs-config repository, `/etc/cvmfs/default.local`);
2. writes `/etc/cvmfs/config.d/<repository>.local` for the repositories replicated on our
   Stratum 1 (`usegalaxy_it_cvmfs_local_replicas`): our Stratum 1 first, the public ones as
   fallback, GeoAPI off;
3. reloads the client (`cvmfs_config reload`, hot: running jobs keep working) only if
   `default.local` or a `config.d/*.local` file changed.

Variables (see `defaults/main.yml`): `usegalaxy_it_cvmfs_local_replicas`,
`usegalaxy_it_cvmfs_stratum1`, `usegalaxy_it_cvmfs_public_stratum1`, `usegalaxy_it_cvmfs_use_squids`.

The playbook must gather facts (the client's addresses are read from `ansible_facts`).

Site squid proxies: before `galaxyproject.cvmfs` the role sets `cvmfs_http_proxies`
(CVMFS_HTTP_PROXY in default.local) to the proxies of the group `cvmfslocalproxies` that are
on the client's network (same /24) and whose port 3128 is open to it
(`cvmfs_squid_firewall_networks` of the proxies), in name order, then `DIRECT`. The
addresses come from the encrypted inventory: `ansible_host` of each proxy and, for its other
network, `usegalaxy_it_squid_extra_addresses` (list). A client with no proxy on its network
keeps `cvmfs_http_proxies` as set elsewhere (role default `DIRECT`). Set
`usegalaxy_it_cvmfs_use_squids: false` to turn this off. So, to move a network to the
proxies: add it to `cvmfs_squid_firewall_networks`, run the proxy play, run the clients.

`--tags cvmfs` runs only this part of a playbook.
