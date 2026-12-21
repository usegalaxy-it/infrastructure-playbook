# usegalaxy.it gxadmin local functions: gxadmin local <name> [--help]
#
# Installed in /etc/gxadmin/gxadmin-local.sh by usegalaxy_it_<env>.yml;
# GXADMIN_SITE_SPECIFIC points here (/etc/profile.d/gxadmin.sh, cron).
# Run them as the galaxy user (sudo -iu galaxy) or as root in a login shell
# (sudo -i): the database connection comes from PGHOST/PGPORT/PGUSER/PGDATABASE
# (/etc/profile.d/gxadmin.sh) and the galaxy user's ~/.pgpass (hxr.postgres-connection).
#
# List them with: gxadmin local (or gxadmin local help). Documentation: docs/gxadmin_local.md
#
# The session commands change nothing without --commit: they only count.
# job-trace only reads (database, HTCondor, journal of the job handler).

# As root, use the galaxy user's .pgpass: the database password stays in one place
if [[ "$(id -u)" == "0" && -z "${PGPASSFILE:-}" ]]; then
	__usegalaxy_it_pgpass="$(getent passwd galaxy | cut -d: -f6)/.pgpass"
	[[ -r "$__usegalaxy_it_pgpass" ]] && export PGPASSFILE="$__usegalaxy_it_pgpass"
	unset __usegalaxy_it_pgpass
fi

local_help() { ## : List the usegalaxy.it local commands
	handle_help "$@" <<-EOF
		Lists the commands defined in this file ($GXADMIN_SITE_SPECIFIC), with
		their arguments and description. gxadmin itself does not list them:
		"gxadmin local", "gxadmin local -h" and "gxadmin local --help" run this too.
	EOF

	echo "usegalaxy.it local commands (gxadmin local <name> --help for details):"
	echo
	grep -h -o '^local_[a-z0-9_-]*()[[:space:]]*{ ## .*' "$GXADMIN_SITE_SPECIFIC" | sort |
		sed -E 's/^local_([a-z0-9_-]+)\(\)[[:space:]]*\{ ## ?/\1 /' |
		while IFS= read -r line; do
			printf '  %s\n      %s\n' "${line%%: *}" "${line#*: }"
		done
}

# gxadmin has no listing of its own for "local": these run local_help
local_() { local_help "$@"; }
local_-h() { local_help; }
local_--help() { local_help; }

local_sessions-expire() { ## <days> [--commit]: Log out users whose Galaxy session was created more than <days> days ago
	handle_help "$@" <<-EOF
		Invalidates (is_valid = false) the sessions of logged-in users created more
		than <days> days ago: Galaxy sends them to the login page at their next
		request. Galaxy itself has no absolute session limit (session_duration is
		an inactivity timeout).

		Run every night by cron with galaxy_session_max_days.

		    $ gxadmin local sessions-expire 30
		    dry_run sessions=12 users=9 (add --commit)
		    $ gxadmin local sessions-expire 30 --commit
		    sessions_invalidated=12 users=9
	EOF

	local days="" commit=0 arg
	for arg in "$@"; do
		case "$arg" in
			--commit) commit=1 ;;
			*) days="$arg" ;;
		esac
	done
	if [[ ! "$days" =~ ^[0-9]+$ ]]; then
		error "Usage: gxadmin local sessions-expire <days> [--commit]"
		exit 1
	fi

	__usegalaxy_it_invalidate_sessions "create_time < now() - interval '${days} days'" "$commit"
}

local_logout-all() { ## [--commit]: Log out every user (all sessions of logged-in users invalidated)
	handle_help "$@" <<-EOF
		Invalidates every valid session of logged-in users: everyone is sent to the
		login page at the next request.

		To make users accept new terms of service with Keycloak: first add the
		"Terms and Conditions" required action and sign out all the Keycloak sessions
		of the realm, then run this. In the other order a user can log in again
		through the still valid Keycloak session without seeing the terms.

		    $ gxadmin local logout-all
		    dry_run sessions=40 users=31 (add --commit)
		    $ gxadmin local logout-all --commit
		    sessions_invalidated=40 users=31
	EOF

	local commit=0
	[[ "$1" == "--commit" ]] && commit=1

	__usegalaxy_it_invalidate_sessions "true" "$commit"
}

local_logout-user() { ## <user>... [--file <list>] [--commit]: Log out the given users (email, username or id), also from a list file
	handle_help "$@" <<-EOF
		Invalidates every valid session of the given users: they are sent to the
		login page at their next request. A user is an email, a username or a
		numeric id; give them as arguments, or in a file (--file) with one per line,
		where empty lines and text after # are ignored. Both can be combined.

		This does not block anyone: the user can log in again (with Keycloak, even
		without typing a password, while the Keycloak session is valid). To block
		an account, also sign out its Keycloak sessions and disable it there, or
		delete it in Galaxy.

		    $ gxadmin local logout-user alice@example.org 1234
		    user 17 alice@example.org alice
		    user 1234 bob@example.org bob
		    dry_run sessions=3 users=2 (add --commit)
		    $ gxadmin local logout-user --file /etc/gxadmin/blocklist --commit
		    sessions_invalidated=3 users=2
	EOF

	local commit=0 file="" arg line item
	local -a users=()
	while (( $# )); do
		case "$1" in
			--commit) commit=1 ;;
			--file)
				file="$2"
				shift
				if [[ -z "$file" || ! -r "$file" ]]; then
					error "Cannot read the list file '$file'"
					exit 1
				fi
				while IFS= read -r line || [[ -n "$line" ]]; do
					line="${line%%#*}"
					for item in $line; do users+=("$item"); done
				done < "$file"
				;;
			*) users+=("$1") ;;
		esac
		shift
	done
	if (( ${#users[@]} == 0 )); then
		error "Usage: gxadmin local logout-user <user>... [--file <list>] [--commit]"
		exit 1
	fi

	# The values end up in SQL: only the characters of emails, usernames and ids
	local list=""
	for item in "${users[@]}"; do
		if [[ ! "$item" =~ ^[A-Za-z0-9._@+-]+$ ]]; then
			error "Not a valid email, username or id: '$item'"
			exit 1
		fi
		list+="${list:+,}'${item,,}'"
	done
	local match="id::text = ANY(ARRAY[$list]) OR lower(email) = ANY(ARRAY[$list]) OR lower(username) = ANY(ARRAY[$list])"

	# Which users were found, and which names match nobody
	psql -X -q -t -A -F ' ' -v ON_ERROR_STOP=1 -c "
		SELECT 'user', id, email, username FROM galaxy_user WHERE $match ORDER BY id"
	psql -X -q -t -A -v ON_ERROR_STOP=1 -c "
		SELECT 'not found: ' || x FROM unnest(ARRAY[$list]) AS x
		WHERE NOT EXISTS (SELECT 1 FROM galaxy_user
		                  WHERE id::text = x OR lower(email) = x OR lower(username) = x)"

	__usegalaxy_it_invalidate_sessions "user_id IN (SELECT id FROM galaxy_user WHERE $match)" "$commit"
}

local_job-trace() { ## <job id> | --cluster <id>: Follow a job from Galaxy to HTCondor (node, exit) and the job handler log
	handle_help "$@" <<-EOF
		Puts together what is known about one job, from three places:

		- Galaxy's database: user, tool, state, exit code of the tool, destination,
		  handler, HTCondor cluster id, stderr of the tool and of the job;
		- HTCondor (condor_history, or condor_q while it runs): the node and slot it
		  ran on, how HTCondor saw it end, run time and memory;
		- the journal of its job handler (galaxy-handler@N), from its creation to its
		  last update: the lines that name the job.

		A job can be given by its Galaxy id or by its HTCondor cluster id.
		HTCondor only sees the script Galaxy submits: "Completed, exit code 0" there
		with the job in error in Galaxy means the tool failed (see the tool exit code
		and stderr), not the node. Times are UTC, as in the database.

		The journal is read by root and by the galaxy user (systemd-journal group,
		set in the playbook); any other user gets the command to run instead.
		For the jobs of a user: gxadmin query jobs --user=<email|username|id>

		    $ gxadmin local job-trace 17
		    $ gxadmin local job-trace --cluster 4242
	EOF

	local job="" cluster=""
	case "$1" in
		--cluster) cluster="$2" ;;
		*) job="$1" ;;
	esac
	if [[ -n "$cluster" && ! "$cluster" =~ ^[0-9]+$ ]] || [[ -z "$cluster" && ! "$job" =~ ^[0-9]+$ ]]; then
		error "Usage: gxadmin local job-trace <job id> | --cluster <id>"
		exit 1
	fi

	local where="j.id = ${job}"
	[[ -n "$cluster" ]] && where="j.job_runner_name = 'htcondor' AND j.job_runner_external_id = '${cluster}'"

	# One line, fields separated by \x1f (not a tab: read would merge empty fields)
	local row
	row=$(psql -X -q -t -A -F $'\x1f' -v ON_ERROR_STOP=1 -c "
		SELECT j.id, coalesce(j.handler, ''), coalesce(j.job_runner_name, ''),
		       coalesce(j.job_runner_external_id, ''),
		       to_char(j.create_time - interval '1 minute', 'YYYY-MM-DD HH24:MI:SS'),
		       to_char(j.update_time + interval '1 minute', 'YYYY-MM-DD HH24:MI:SS')
		FROM job j WHERE ${where} ORDER BY j.id DESC LIMIT 1") || exit 1
	if [[ -z "$row" ]]; then
		error "No job found"
		exit 1
	fi
	local handler runner extid since until
	IFS=$'\x1f' read -r job handler runner extid since until <<< "$row"

	echo "== Galaxy (database, times UTC)"
	psql -X -q -t -A -F ': ' -v ON_ERROR_STOP=1 -c "
		SELECT k, v FROM job j LEFT JOIN galaxy_user u ON u.id = j.user_id,
		LATERAL (VALUES
			(1, 'job', j.id::text),
			(2, 'user', coalesce(u.id::text || ' ' || u.username, '(anonymous)')),
			(3, 'tool', j.tool_id || ' ' || coalesce(j.tool_version, '')),
			(4, 'state', j.state),
			(5, 'tool exit code', coalesce(j.exit_code::text, '-')),
			(6, 'destination', coalesce(j.destination_id, '-')),
			(7, 'handler', coalesce(j.handler, '-')),
			(8, 'runner', coalesce(j.job_runner_name, '-') || ' ' || coalesce(j.job_runner_external_id, '')),
			(9, 'created', to_char(j.create_time, 'YYYY-MM-DD HH24:MI:SS')),
			(10, 'updated', to_char(j.update_time, 'YYYY-MM-DD HH24:MI:SS')),
			(11, 'info', coalesce(nullif(j.info, ''), '-'))
		) AS t(n, k, v)
		WHERE j.id = ${job} ORDER BY n"
	local stream text
	for stream in tool_stderr job_stderr; do
		text=$(psql -X -q -t -A -v ON_ERROR_STOP=1 -c "SELECT ${stream} FROM job WHERE id = ${job}")
		[[ -z "${text//[[:space:]]/}" ]] && continue
		echo "-- ${stream} (last 20 lines)"
		tail -n 20 <<< "$text"
	done

	echo
	echo "== HTCondor"
	if [[ "$runner" != "htcondor" || -z "$extid" ]]; then
		echo "not an HTCondor job (runner: ${runner:-none})"
	elif ! command -v condor_history > /dev/null; then
		echo "condor_history not found: run this on the HTCondor submit host"
	else
		# Tab separated (-af:t): HoldReason has spaces, asked apart when the job is held
		local -a attrs=(ClusterId LastRemoteHost RemoteHost JobStatus ExitCode ExitBySignal ExitSignal
		                RemoteWallClockTime MemoryUsage RequestMemory RequestCpus EnteredCurrentStatus
		                JobCurrentStartDate)
		local out
		out=$(condor_q "$extid" -af:t "${attrs[@]}" 2>/dev/null)
		[[ -z "$out" ]] && out=$(condor_history "$extid" -limit 1 -af:t "${attrs[@]}" 2>/dev/null)
		if [[ -z "$out" ]]; then
			echo "cluster $extid: not in the queue nor in the history (history already rotated?)"
		else
			local cid lrh rh st ec ebs es wall mem reqmem reqcpu ecs jcs
			IFS=$'\t' read -r cid lrh rh st ec ebs es wall mem reqmem reqcpu ecs jcs <<< "$out"
			local status
			case "$st" in
				1) status="Idle" ;; 2) status="Running" ;; 3) status="Removed" ;;
				4) status="Completed" ;; 5) status="Held" ;; 6) status="Transferring output" ;;
				7) status="Suspended" ;; *) status="$st" ;;
			esac
			local node="$rh"
			[[ "$node" == "undefined" || -z "$node" ]] && node="$lrh"
			echo "cluster: $cid"
			echo "node: $node"
			echo "status: $status since $(date -u -d "@$ecs" '+%F %T' 2>/dev/null || echo "$ecs")"
			if [[ "$ebs" == "true" ]]; then
				echo "exit: killed by signal $es"
			else
				echo "exit: code $ec"
			fi
			[[ "$st" == "5" ]] && echo "hold reason: $(condor_q "$extid" -af HoldReason 2>/dev/null)"
			# RemoteWallClockTime is only updated when the job stops: for a running job,
			# count from the start of the current run
			local secs="${wall%.*}" running=""
			if [[ "$st" == "2" && "$jcs" =~ ^[0-9]+$ ]]; then
				secs=$(( $(date +%s) - jcs ))
				running=" (so far)"
			fi
			if [[ "$secs" =~ ^[0-9]+$ ]]; then
				secs=$(printf '%dd %02dh %02dm %02ds' $((secs / 86400)) $((secs % 86400 / 3600)) $((secs % 3600 / 60)) $((secs % 60)))
			fi
			echo "run time: ${secs}${running}, memory used: ${mem} MB of ${reqmem} MB requested, cpus: ${reqcpu}"
		fi
	fi

	echo
	echo "== Job handler log"
	if [[ -z "$handler" ]]; then
		echo "no handler assigned"
		return
	fi
	local unit="galaxy-handler@${handler##*_}"
	local host="${handler#handler_}"
	host="${host%_*}"
	[[ "$host" != "$(hostname -s)" ]] && echo "note: handler $handler is on host $host, not $(hostname -s)"
	local pattern="\\(${job}[/)]|[Jj]ob ${job}\\b"
	if [[ "$(id -u)" != "0" ]] && ! id -nG | grep -qwE 'systemd-journal|adm'; then
		echo "cannot read the journal as $(whoami); run:"
		echo "  sudo journalctl -u $unit --utc --since '$since UTC' --until '$until UTC' -o cat | grep -E '$pattern'"
		return
	fi
	local cmd=(journalctl -u "$unit" --utc --since "$since UTC" --until "$until UTC" -o cat)
	local lines
	lines=$("${cmd[@]}" | grep -E "$pattern" | sed -E 's/ \[pN:[^]]*\]//')
	if [[ -n "$lines" ]]; then
		echo "$lines"
		return
	fi
	# Nothing found: say whether the journal still goes back to the job
	local first
	first=$(journalctl -u "$unit" --utc -o short-iso --no-pager 2>/dev/null | head -n 1 | cut -d' ' -f1)
	if [[ -z "$first" ]]; then
		echo "no lines: the journal has nothing for $unit"
	elif [[ "$(date -u -d "$first" +%s 2>/dev/null)" -gt "$(date -u -d "$since UTC" +%s)" ]]; then
		echo "no lines: the journal of $unit starts at $first, after the job ($since UTC)"
	else
		echo "no lines name job $job in the journal of $unit between $since and $until UTC"
	fi
}

# Helper (not a gxadmin command): $1 = extra WHERE condition, $2 = 1 to commit
__usegalaxy_it_invalidate_sessions() {
	local cond="is_valid AND user_id IS NOT NULL AND ($1)" commit="$2"

	if (( commit )); then
		psql -X -q -t -A -v ON_ERROR_STOP=1 -c "
			WITH s AS (
				UPDATE galaxy_session SET is_valid = false WHERE ${cond} RETURNING user_id
			)
			SELECT 'sessions_invalidated=' || count(*) || ' users=' || count(DISTINCT user_id) FROM s"
	else
		psql -X -q -t -A -v ON_ERROR_STOP=1 -c "
			SELECT 'dry_run sessions=' || count(*) || ' users=' || count(DISTINCT user_id) || ' (add --commit)'
			FROM galaxy_session WHERE ${cond}"
	fi
}
