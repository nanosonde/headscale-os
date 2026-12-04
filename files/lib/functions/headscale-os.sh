# Shared helpers for headscale-os's init scripts and tools (busybox ash).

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
# not change. Waits up to 120 s for the server; meant to run in the background.
headscale_os_policy_restore_comments() {
	local i=0
	while [ "$i" -lt 120 ]; do
		if [ -S "$HEADSCALE_OS_HS_SOCKET" ] &&
			headscale --config "$HEADSCALE_OS_HS_CONFIG" policy set -f "$1" >/dev/null 2>&1; then
			logger -t headscale -p daemon.notice "ACL policy stored with its comments from $1"
			return 0
		fi
		sleep 2
		i=$((i + 2))
	done
	logger -t headscale -p daemon.warn \
		"could not store the policy comments from $1 (the rules are imported, only the comments are missing)"
	return 1
}
