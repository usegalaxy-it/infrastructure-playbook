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
