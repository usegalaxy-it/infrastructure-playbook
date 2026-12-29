# Galaxy sessions: expiry and logout

This document describes how Galaxy sessions of logged-in users are limited and
how administrators can log users out: one user, a list of users, or everyone.

## Background

A Galaxy session is a row of the `galaxy_session` table, identified by the
`galaxysession` cookie of the browser. A user stays logged in while the session
is valid (`is_valid = true`).

- Galaxy has **no absolute session limit**. `session_duration` in `galaxy.yml`
  is an inactivity timeout; we do not set it (`0`, disabled).
- Setting `is_valid = false` logs the user out **at the next request**, with
  no cache to wait for (tested in dev on 9/12 and 10/12). An invalidated
  session is treated as anonymous: for example, the tus upload hook rejects it
  like a user without credentials.
- With Keycloak, a user sent to the login page gets back in **without a
  password** while the Keycloak session is still valid. Logging out of Galaxy
  only is not enough to block someone (see below).

Invalidated sessions stay in the table: removing old rows is the job of the
session cleanup (see below).

## What is deployed

No role: a few tasks with standard modules in `usegalaxy_it_<env>.yml`, tag
`galaxy_sessions`, on the Galaxy VM.

| Task | Result |
|---|---|
| `file` | `/etc/gxadmin/` |
| `copy` | `/etc/gxadmin/gxadmin-local.sh` from `files/gxadmin/gxadmin-local.sh` |
| `copy` | `/etc/profile.d/gxadmin.sh`: `GXADMIN_SITE_SPECIFIC` and `PGHOST`, `PGPORT`, `PGUSER`, `PGDATABASE` for login shells |
| `cron` | "Expire Galaxy sessions", every night at 00:30, as `galaxy`, if `galaxy_session_expire_cron_enabled` |

gxadmin loads its site-specific functions from **one file**, the one named by
`GXADMIN_SITE_SPECIFIC` (default `~/.config/gxadmin-local.sh`). In that file a
function called `local_<name>` becomes the command `gxadmin local <name>`; the
`## ...` comment on its first line is the text shown by `gxadmin local`, and
`--help` shows the longer description. Functions starting with `__` are helpers,
not commands.

The database password is not in these files: it stays in `~galaxy/.pgpass`
(`hxr.postgres-connection`). Run the commands as the `galaxy` user with a login
shell, so that `/etc/profile.d/gxadmin.sh` is read:

```bash
sudo -iu galaxy gxadmin local
```

Deploy only these tasks:

```bash
ansible-playbook usegalaxy_it_<env>.yml --tags galaxy_sessions --skip-tags always
```

## Variables

| Variable | Where | Default | Meaning |
|---|---|---|---|
| `galaxy_session_max_days` | `inventories/<env>/group_vars/usegalaxy_it.yml` | `30` | Sessions of logged-in users created more than this many days ago are invalidated every night |
| `galaxy_session_expire_cron_enabled` | same | `true` in dev, `false` in prod | Nightly cron of the limit on or off (off: the cron is removed). The first night it is on, every user who logged in more than `galaxy_session_max_days` days ago is logged out |

Keep Keycloak's **SSO Session Max** of the realm at the same value: otherwise a
user whose Galaxy session expired logs in again through the Keycloak session
without typing a password.

## Commands

All the commands only count what they would change; add `--commit` to change it.
How the local commands are installed and run: [gxadmin_local.md](gxadmin_local.md).
They end with a single summary line (sessions and users).

### `gxadmin local sessions-expire <days> [--commit]`

Invalidates the sessions of logged-in users created more than `<days>` days ago.
Run every night by the cron with `galaxy_session_max_days`; its output is in the
journal of the Galaxy VM:

```bash
journalctl -t gxadmin-sessions-expire --since yesterday
```

### `gxadmin local logout-all [--commit]`

Invalidates every valid session of logged-in users: everyone has to log in
again. Use it when the terms of service (AUP) change. With Keycloak the order
matters:

1. in Keycloak, add the "Terms and Conditions" required action and sign out all
   the sessions of the realm;
2. then run `gxadmin local logout-all --commit`.

In the other order, a user can log in again through the still valid Keycloak
session without seeing the new terms.

### `gxadmin local logout-user <user>... [--file <list>] [--commit]`

Invalidates every valid session of the given users. A user is an email, a
username or a numeric id. The users can be given as arguments, in a text file
with `--file`, or both. In the file there is one user per line; empty lines and
text after `#` are ignored:

```
# course of 15/12
mario.rossi@uniba.it
lverdi
1234          # test account
```

The dry run lists the users found, the names that match nobody, and the number
of sessions:

```bash
$ sudo -iu galaxy gxadmin local logout-user alice@example.org nobody@example.org
user 17 alice@example.org alice
not found: nobody@example.org
dry_run sessions=2 users=1 (add --commit)
```

The file must be readable by the `galaxy` user (`/tmp` or its home, not
`/root`). Only the characters of emails, usernames and ids are accepted, since
the values end up in an SQL query.

This logs users out, it does not block them: they can log in again. To block an
account, also sign out its Keycloak sessions and disable it in Keycloak, or
delete the account in Galaxy.

## Cleanup of old sessions

Galaxy keeps a row in `galaxy_session` for every visit, anonymous ones included
(bots and crawlers too), with the IP address and host name of the visitor, and
never removes it. `gxadmin galaxy cleanup` does not touch this table either.

The role `pdg.galaxy_session_cleanup` (TODO-049), taken from usegalaxy.be with
the author's permission (see its README in `roles/pdg.galaxy_session_cleanup/`), runs every night at
03:15:

- it deletes the sessions not used for `galaxy_session_cleanup_anonymous_days`
  (14) if anonymous, `galaxy_session_cleanup_user_days` (90) if of a user, and
  always keeps the newest session of each user;
- it replaces the IP address and host name of the sessions older than
  `galaxy_session_cleanup_ip_days` (14) with `redacted`.

The cron is on in dev and off in prod (`galaxy_session_cleanup_cron_enabled`).
Dry run and output:

```bash
cd /tmp && sudo -u galaxy DRY_RUN=1 /usr/local/bin/galaxy-session-cleanup
journalctl -t galaxy-session-cleanup
```

## Not done (yet)

- **Logging out a Galaxy group** (`--group <name>`): for now, put its users in a
  file and use `logout-user --file`.
- **A blocklist applied by cron**: discussed and not needed for now; it would
  only keep a user out until the next login.
