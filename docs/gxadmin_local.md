# gxadmin local commands

Our own gxadmin commands, for what gxadmin does not do: `gxadmin local <name>`.
They are all in one file, `files/gxadmin/gxadmin-local.sh`, each with its `--help`.

```
gxadmin local                 # list them (also: gxadmin local help / -h / --help)
gxadmin local <name> --help   # what one does, with examples
```

| Command | What it does | More |
|---|---|---|
| `job-trace <job id> \| --cluster <id>` | One job from Galaxy to HTCondor and the handler log (read only) | below |
| `sessions-expire <days> [--commit]` | Log out users whose session is older than `<days>` days | [galaxy_sessions.md](galaxy_sessions.md) |
| `logout-all [--commit]` | Log out every user | [galaxy_sessions.md](galaxy_sessions.md) |
| `logout-user <user>... [--file <list>] [--commit]` | Log out the given users | [galaxy_sessions.md](galaxy_sessions.md) |

## Where and how they run

- The file is copied to `/etc/gxadmin/gxadmin-local.sh` on the Galaxy VM by
  `usegalaxy_it_<env>.yml` (tags `gxadmin_local` and `galaxy_sessions`).
  `/etc/profile.d/gxadmin.sh` points gxadmin to it (`GXADMIN_SITE_SPECIFIC`) and
  sets the database connection (`PGHOST`, `PGPORT`, `PGUSER`, `PGDATABASE`).
- Run them in a login shell, as `galaxy` (`sudo -iu galaxy`) or as root (`sudo -i`).
  The database password is only in `~galaxy/.pgpass`; as root the file makes
  `psql` use that one (`PGPASSFILE`), so there is no second copy of it.
- Only the commands: `ansible-playbook usegalaxy_it_<env>.yml --tags gxadmin_local`.
- Without `GXADMIN_SITE_SPECIFIC`, gxadmin reads `~/.config/gxadmin-local.sh`:
  for root that is the example the `galaxyproject.gxadmin` role installs
  (`gxadmin local cats`), not ours.

## job-trace

Everything about one job, from three places, in one output:

1. **Galaxy (database)**: user, tool, state, exit code of the tool, destination,
   handler, HTCondor cluster id, times, the last 20 lines of the tool and job stderr.
2. **HTCondor** (`condor_q` while it runs, then `condor_history`): node and slot,
   status, exit, run time, memory used and requested.
3. **Job handler log**: the lines of the journal of `galaxy-handler@N` that name the
   job, between its creation and its last update.

```
gxadmin local job-trace 17            # by Galaxy job id
gxadmin local job-trace --cluster 26  # by HTCondor cluster id
```

To start from a user, gxadmin already has the list of their jobs (with the cluster id
in `external_id`):

```
gxadmin query jobs --user=<email|username|id> --limit=20
gxadmin query jobs --user=<email|username|id> --states=error
```

Reading the output:

- HTCondor runs only the script Galaxy submits, which writes the exit code of the tool
  to `galaxy_<id>.ec` and then exits 0. **HTCondor "Completed, exit code 0" with the job
  in error in Galaxy means the tool failed**: the reason is in the tool exit code and
  stderr. A problem of the node shows in HTCondor: killed by a signal, Held (with the
  hold reason), memory used close to the requested one.
- The handler is `handler_<host>_<N>`: its log is in the journal of `galaxy-handler@N`
  on that host.
- Times are UTC, as in the database and on the VMs.
- `condor_history` keeps a limited history: for old jobs the HTCondor part can be
  missing, the other two are still there.
- The journal is read by root and by `galaxy` (group `systemd-journal`, task "Append
  some users to the systemd-journal group" in the playbook); any other user gets the
  `journalctl` command to run.

## Adding a command

- A function `local_<name>() { ## <arguments>: <one line description>` in
  `files/gxadmin/gxadmin-local.sh`: the `##` line is what `gxadmin local` lists.
- `handle_help "$@" <<-EOF … EOF` first, with what it does and an example.
- Check the arguments before they reach SQL (numbers, or a strict character set).
- If it changes the database, count only by default and change with `--commit`.
- Deploy with `--tags gxadmin_local` and add it to the table above.
