# Shared helpers for headscale-os's init scripts and tools (busybox ash).

# --- locations ------------------------------------------------------------------
HSOS_STATE=/var/run/headscale-os
HSOS_CONF=/data/etc/headscale-os.conf

HEADSCALE_OS_HS_DIR=/data/headscale
HEADSCALE_OS_HS_CONFIG=$HEADSCALE_OS_HS_DIR/config.yaml
HEADSCALE_OS_POLICY_FILE=$HEADSCALE_OS_HS_DIR/policy.hujson
HEADSCALE_OS_POLICY_TEMPLATE=/etc/headscale/policy.template.hujson
HEADSCALE_OS_HS_SOCKET=/var/run/headscale/headscale.sock
# Offline access to headscale's database. Only safe while headscale is NOT
# running. headscale 0.30 opens only a database that exists and has its own
# schema: see headscale_os_db_prepare.
HEADSCALE_OS_HS_OFFLINE="--bypass-server-and-access-database-directly --force"

# headscale_os_policy_mode [config]
# Prints headscale's policy mode from the config: "file" or "database".
# A missing setting means "file", headscale's default.
headscale_os_policy_mode() {
	local mode
	mode="$(awk '
		/^policy:/ { p = 1; next }
		p && /^[^[:space:]#]/ { exit }
		p && $1 == "mode:" { gsub(/["\047]/, "", $2); print $2; exit }
	' "${1:-$HEADSCALE_OS_HS_CONFIG}" 2>/dev/null)"
	echo "${mode:-file}"
}

# headscale_os_policy_in_db
# Exit 0 if the database holds a policy, 1 if it holds none, 2 on any other
# error (message on stdout), e.g. no database yet, or one that a new headscale
# has not migrated yet. headscale must not be running.
headscale_os_policy_in_db() {
	local out err=/tmp/headscale-os-policy-get.$$
	# shellcheck disable=SC2086
	if out="$(headscale --config "$HEADSCALE_OS_HS_CONFIG" policy get $HEADSCALE_OS_HS_OFFLINE 2>"$err")"; then
		rm -f "$err"
		# no policy: exit 0, nothing on stdout, a note on stderr
		echo "$out" | grep -q '[^[:space:]]' && return 0
		return 1
	fi
	grep -v '^warning: ' "$err"
	rm -f "$err"
	return 2
}

# headscale_os_policy_import <file>
# Stores <file> as it is (with its comments) as the policy in headscale's
# database, without a running server, so headscale never starts without a
# policy. The database must exist: headscale_os_db_prepare.
headscale_os_policy_import() {
	local out
	# shellcheck disable=SC2086
	out="$(headscale --config "$HEADSCALE_OS_HS_CONFIG" policy set "$1" $HEADSCALE_OS_HS_OFFLINE 2>&1)" || {
		echo "$out" | grep -v '^warning: '
		return 1
	}
	# the offline command ran as root and may have created database files
	chown -R headscale:headscale "$HEADSCALE_OS_HS_DIR"
}

# headscale_os_db_prepare
# Creates headscale's database, or migrates one of an older headscale, so the
# offline commands above can use it: headscale 0.30 no longer does either
# without a server. Runs "headscale serve" once, reachable from this machine
# only (random ports on 127.0.0.1 for HTTP and the embedded DERP server's STUN,
# its own unix socket, no ACME, no metrics), until it is healthy, then stops
# it. The DERP server stays as configured: without it, and without the network
# for derp.urls, headscale has no DERP region and does not start. Migrating a
# large database on a slow disk takes minutes; waits at most 15. headscale must
# not be running.
# Messages on stdout; the server's log is $HSOS_STATE/headscale-db-prepare.log.
headscale_os_db_prepare() {
	local pid i=0 rc sock=$HSOS_STATE/headscale-db-prepare.sock log=$HSOS_STATE/headscale-db-prepare.log
	mkdir -p "$HSOS_STATE"
	rm -f "$sock"
	HEADSCALE_LISTEN_ADDR=127.0.0.1:0 HEADSCALE_UNIX_SOCKET="$sock" \
		HEADSCALE_TLS_ACME_HOSTNAME='""' HEADSCALE_DERP_SERVER_STUN_LISTEN_ADDR=127.0.0.1:0 \
		HEADSCALE_METRICS_LISTEN_ADDR='""' HEADSCALE_CHECK_UPDATES=false \
		headscale serve --config "$HEADSCALE_OS_HS_CONFIG" > "$log" 2>&1 &
	pid=$!
	while kill -0 "$pid" 2>/dev/null; do
		if [ -S "$sock" ] && HEADSCALE_UNIX_SOCKET="$sock" \
			headscale --config "$HEADSCALE_OS_HS_CONFIG" debug health >/dev/null 2>&1; then
			kill -TERM "$pid"
			wait "$pid"
			rc=$?
			chown -R headscale:headscale "$HEADSCALE_OS_HS_DIR"
			[ $rc -eq 0 ] && return 0
			echo "headscale exited with $rc after preparing the database: $(grep -E ' (ERR|FTL) |^Error' "$log" | tail -n 1)"
			return 1
		fi
		if [ "$i" -ge 900 ]; then
			kill -TERM "$pid"
			wait "$pid"
			echo "the database was not ready after 15 minutes"
			return 1
		fi
		sleep 1
		i=$((i + 1))
	done
	wait "$pid"
	rc=$?
	chown -R headscale:headscale "$HEADSCALE_OS_HS_DIR"
	echo "headscale stopped with $rc: $(grep -vE ' (INF|DBG|TRC|WRN) ' "$log" | grep -v '^[[:space:]]*$' | tail -n 1)"
	return 1
}

# --- log and settings -----------------------------------------------------------
# hsos_problems <lines>: warnings and errors from the newest <lines> log lines.
# headscale logs everything to stderr, which procd records as daemon.err: its
# own level (INF, DBG, TRC) decides instead.
hsos_problems() {
	logread -l "$1" 2>/dev/null |
		grep -E ' [a-z]+\.(warn|err|crit|alert|emerg) ' |
		grep -vE ' headscale\[[0-9]+\]: [0-9T:.-]+Z (INF|DBG|TRC) '
}

# hsos_conf_get <VAR>: value of VAR in headscale-os.conf (sourced in a subshell)
hsos_conf_get() {
	[ -f "$HSOS_CONF" ] || return 0
	(eval "$1="; . "$HSOS_CONF" >/dev/null 2>&1; eval "echo \"\$$1\"")
}

# --- state ----------------------------------------------------------------------
# hsos_headscale_pids: PIDs of the headscale server ("headscale serve"), not of
# the ujail wrapper, the init script or CLI calls: "#!/bin/sh /etc/rc.common"
# scripts run with the process name of their file, so a bare "pidof headscale"
# matches /etc/init.d/headscale itself. A CLI call (an administrator, a status
# screen) while headscale starts must not count: the init script would then skip
# the database and policy preparation, and headscale 0.30 without a policy
# allows all traffic.
hsos_headscale_pids() {
	local p
	for p in $(pidof headscale); do
		[ "$(readlink "/proc/$p/exe" 2>/dev/null)" = /usr/bin/headscale ] || continue
		# argv[1] is the command
		[ "$(tr '\0' '\n' < "/proc/$p/cmdline" 2>/dev/null | sed -n 2p)" = serve ] && echo "$p"
	done
}
hsos_headscale_running() { [ -n "$(hsos_headscale_pids)" ]; }

# --- dynamic DNS ----------------------------------------------------------------
hsos_ddns_family() {
	# the updater's last word on ipv4/ipv6, from its log file
	local log="/var/log/ddns/ipv$1.log" last
	if [ -f "/var/run/ddns/ipv$1.waiting" ]; then
		echo "waiting for a public address"
		return
	fi
	last="$(grep -E 'uccessful - IP|ERROR|CRIT|WARN|Rerun IP check' "$log" 2>/dev/null | tail -n 1)"
	case "$last" in
		"") echo "not updated yet" ;;
		# a rate limit (deSEC: the IPv4 and IPv6 updates after a boot come seconds apart):
		# ddns-scripts checks again at the next interval, without sending more
		*"IP update not accepted by DDNS Provider"*)
			if awk '/Update needed|Forced Update/ { r = 0 } /429 Too Many Requests/ { r = 1 } END { exit !r }' "$log"; then
				echo "refused by the provider (too many requests), checked again in 10 minutes"
			else
				echo "FAILED: $(echo "$last" | sed 's/^ *[0-9]* *[A-Z]* *: //; s/ [0-9]*\/0 in / in /')"
			fi ;;
		*"Rerun IP check"*) echo "ok" ;;
		*"uccessful - IP"*) echo "update sent" ;;
		*"Updating IP at DDNS provider failed"*|*"NO valid IP found"*|*"Get registered/public IP"*) echo "update sent, not visible in the DNS yet" ;;
		*) echo "FAILED: $(echo "$last" | sed 's/^ *[0-9]* *[A-Z]* *: //; s/ [0-9]*\/0 in / in /')" ;;
	esac
}

# hsos_ddns_status: one line on dynamic DNS, for the console and the login banner
hsos_ddns_status() {
	local f out=""
	[ -f "$HSOS_STATE/ddns" ] || { echo off; return; }
	for f in 4 6; do
		[ "$(uci -q get "ddns.ipv$f.enabled")" = 1 ] && out="$out; IPv$f $(hsos_ddns_family "$f")"
	done
	echo "$(cat "$HSOS_STATE/ddns")${out:+ -${out#;}}"
}
