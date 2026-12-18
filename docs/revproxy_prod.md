# Reverse proxy (prod)

The services of prod without a public IP (Grafana, later Jenkins and monitor) are
published by `vm-usegalaxy-revproxy`: public IP `193.205.33.23` on `ens19`, internal
`10.10.9.26` on `ens18`. It is set up by `revproxy_prod.yml`, with the sites in
`inventories/prod/group_vars/revproxy.yml`. Dev works differently: see
[proxy-and-tls.md](proxy-and-tls.md).

## How it works

- **One Let's Encrypt certificate per name** in `revproxy_sites`
  (`usegalaxy-eu.certbot` in a loop, standalone mode), used by nginx from
  `/etc/letsencrypt/live/<name>/`.
- **Port 80 is closed** in firewalld. certbot opens it only while it runs
  (`--pre-hook`/`--post-hook`, stored in the renewal config) and reloads nginx after
  a renewal (`--deploy-hook`). Plain `http://` gets no redirect.
- **nginx terminates TLS** and forwards to the backend over HTTPS, checking its
  certificate (internal CA, `backend_tls_name`). It passes `X-Forwarded-For` and
  `X-Real-IP`. Names not in the list and the bare IP get no certificate.

## Requirements outside the VM

- The CNR firewall lets 80 and 443 from the internet reach the public IP
  (Let's Encrypt checks port 80 from outside).
- The only default route is on the public interface, as on the web VM: with a second
  default on `ens18`, replies to internet clients leave from the wrong interface and
  `rp_filter` drops the requests. The play stops with an assert in that case.
- Nothing else listens on port 80 (certbot needs it while renewing).

## Adding a site

Create the DNS record pointing to the public IP, add an item to `revproxy_sites`
(`backend` and `backend_tls_name` only if nginx has to serve it), run the playbook.
