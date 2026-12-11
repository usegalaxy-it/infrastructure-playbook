# usegalaxy.it gxadmin local functions: gxadmin local <name> [--help]
#
# Installed in /etc/gxadmin/gxadmin-local.sh by usegalaxy_it_<env>.yml;
# GXADMIN_SITE_SPECIFIC points here (/etc/profile.d/gxadmin.sh, cron).
# Run them as the galaxy user (sudo -iu galaxy): the database connection comes from
# PGHOST/PGPORT/PGUSER/PGDATABASE (/etc/profile.d/gxadmin.sh) and ~/.pgpass
# (hxr.postgres-connection).
#
# Without --commit they only count what they would change.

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
