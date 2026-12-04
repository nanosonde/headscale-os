# Shared helpers for headscale-os's init scripts and tools (busybox ash).

# --- locations ------------------------------------------------------------------
HSOS_STATE=/var/run/headscale-os
HSOS_CONF=/data/etc/headscale-os.conf

HEADSCALE_OS_HS_DIR=/data/headscale
HEADSCALE_OS_HS_CONFIG=$HEADSCALE_OS_HS_DIR/config.yaml
HEADSCALE_OS_POLICY_FILE=$HEADSCALE_OS_HS_DIR/policy.hujson
HEADSCALE_OS_POLICY_TEMPLATE=/etc/headscale/policy.template.hujson
HEADSCALE_OS_HS_SOCKET=/var/run/headscale/headscale.sock
# Offline access to headscale's database. Only safe while headscale is NOT running.
HEADSCALE_OS_HS_OFFLINE="--bypass-grpc-and-access-database-directly --force"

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
# error (message on stdout). headscale must not be running.
headscale_os_policy_in_db() {
	local out
	# shellcheck disable=SC2086
	out="$(headscale --config "$HEADSCALE_OS_HS_CONFIG" policy get $HEADSCALE_OS_HS_OFFLINE 2>&1)" && return 0
	case "$out" in
		*"acl policy not found"*) return 1 ;;
	esac
	echo "$out"
	return 2
}

# headscale_os_policy_import <file>
# Stores <file> as the policy in headscale's database without a running
# server, so headscale never starts without a policy. headscale 0.29 drops
# HuJSON comments on this path; see headscale_os_policy_restore_comments.
headscale_os_policy_import() {
	local out
	# shellcheck disable=SC2086
	out="$(headscale --config "$HEADSCALE_OS_HS_CONFIG" policy set -f "$1" $HEADSCALE_OS_HS_OFFLINE 2>&1)" || {
		echo "$out"
		return 1
	}
	# the offline command ran as root and may have created database files
	chown -R headscale:headscale "$HEADSCALE_OS_HS_DIR"
}

# headscale_os_policy_restore_comments <file>
# Once headscale is up, sets the identical policy again over the local socket.
# That path stores the file verbatim, so its comments come back. The rules do
# not change. Waits up to 15 minutes for the server (the first start migrates
# the database, which can take minutes on a slow disk); meant to run in the
# background.
headscale_os_policy_restore_comments() {
	local i=0
	while [ "$i" -lt 900 ]; do
		if [ -S "$HEADSCALE_OS_HS_SOCKET" ] &&
			headscale --config "$HEADSCALE_OS_HS_CONFIG" policy set -f "$1" >/dev/null 2>&1; then
			logger -t headscale -p daemon.notice "ACL policy stored with its comments from $1"
			return 0
		fi
		sleep 5
		i=$((i + 5))
	done
	logger -t headscale -p daemon.warn \
		"could not store the policy comments from $1 (the rules are imported, only the comments are missing)"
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
# CLI calls such as "headscale version", the ujail wrapper or the init script:
# "#!/bin/sh /etc/rc.common" scripts run with the process name of their file,
# so a bare "pidof headscale" matches /etc/init.d/headscale itself. A CLI call
# while headscale starts must not count: the init script would skip the import
# of the ACL policy.
hsos_headscale_pids() {
	local p
	for p in $(pidof headscale); do
		[ "$(readlink "/proc/$p/exe" 2>/dev/null)" = /usr/bin/headscale ] || continue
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
