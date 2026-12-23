#!/usr/bin/env bash
# SSH tunnel to the Azure PostgreSQL server.
#
#   bash scripts/dev/ssh-tunnel.sh start|stop|status|restart
#
# Opens <DEV_TUNNEL_BIND>:<DEV_TUNNEL_PORT> on this machine and forwards it to
# <DEV_DB_HOST>:<DEV_DB_PORT> as resolved on the jump host, so local tools
# (psql, ./dev migrate, the compose server container) can reach a private
# Azure Postgres instance without a VPN.
#
# The tunnel is an OpenSSH ControlMaster: -f authenticates in the foreground
# (so a passphrase prompt works) and then backgrounds itself, and the control
# socket is what `status` and `stop` talk to.
#
# Config comes from dev.config (see dev.config.example); environment variables win.
set -euo pipefail

source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

load_env_file "$DEV_ENV_FILE"

DEV_SSH_PORT="${DEV_SSH_PORT:-22}"
DEV_DB_PORT="${DEV_DB_PORT:-5432}"
DEV_TUNNEL_PORT="${DEV_TUNNEL_PORT:-5433}"
DEV_TUNNEL_BIND="${DEV_TUNNEL_BIND:-127.0.0.1}"
# The control socket must stay short (unix socket paths cap at ~104 bytes),
# so prefer /tmp when TMPDIR is long or unavailable (macOS TMPDIR is often
# long). Override DEV_TUNNEL_SOCKET to place it elsewhere.
_tunnel_tmp="${TMPDIR:-/tmp}"
_tunnel_tmp=${_tunnel_tmp%/}
if [[ -z $_tunnel_tmp || ! -d $_tunnel_tmp || ! -w $_tunnel_tmp || ${#_tunnel_tmp} -gt 60 ]]; then
	_tunnel_tmp=/tmp
fi
DEV_TUNNEL_SOCKET="${DEV_TUNNEL_SOCKET:-$_tunnel_tmp/browsershield-pg-tunnel-${DEV_TUNNEL_PORT}.sock}"
unset _tunnel_tmp

usage() {
	cat <<'EOF'
Usage: bash scripts/dev/ssh-tunnel.sh <command>

Commands:
  start     open the tunnel in the background (idempotent)
  stop      close the tunnel
  status    report whether the tunnel is up (exit 1 when it is down)
  restart   stop, then start

Config: dev.config — DEV_SSH_KEY, DEV_SSH_USER, DEV_SSH_HOST, DEV_SSH_PORT,
DEV_DB_HOST, DEV_DB_PORT, DEV_TUNNEL_BIND, DEV_TUNNEL_PORT.
EOF
}

require_ssh() {
	require_command ssh "ssh not found — install an OpenSSH client (Windows: use Git Bash's bundled ssh or enable the Windows OpenSSH Client feature)"
}

ssh_target() { printf '%s@%s' "${DEV_SSH_USER:-}" "${DEV_SSH_HOST:-}"; }

# probe_host — address to test the local side of the tunnel on.
probe_host() {
	case $DEV_TUNNEL_BIND in
	0.0.0.0 | '::' | '*') printf '127.0.0.1' ;;
	*) printf '%s' "$DEV_TUNNEL_BIND" ;;
	esac
}

port_open() {
	local host=$1 port=$2
	# Bash's /dev/tcp is available on POSIX bash and usually Git Bash. If it
	# is unavailable, try nc. When no probe is available return "not open" so
	# ssh's ExitOnForwardFailure still reports a busy port instead of hanging.
	if (exec 3<>"/dev/tcp/$host/$port") 2>/dev/null; then
		return 0
	fi
	if command -v nc >/dev/null 2>&1; then
		nc -z -w 1 "$host" "$port" >/dev/null 2>&1
		return $?
	fi
	return 1
}

tunnel_is_running() {
	if control_tunnel_is_running; then
		return 0
	fi
	if [[ $(dev_os_family) == windows ]] && pid_tunnel_is_running; then
		return 0
	fi
	return 1
}

# ControlMaster uses a Unix socket. Windows' built-in OpenSSH does not support
# ControlMaster, so Windows has a PID-file fallback that runs ssh as a
# background process. On Git Bash the bundled MSYS OpenSSH usually supports the
# control socket and takes the normal path.
tunnel_pidfile() {
	printf '%s' "${DEV_TUNNEL_PIDFILE:-$DEV_TUNNEL_SOCKET.pid}"
}

tunnel_logfile() {
	printf '%s' "${DEV_TUNNEL_LOG:-$DEV_TUNNEL_SOCKET.log}"
}

pid_is_alive() {
	local pid=$1
	case $pid in
	'' | *[!0-9]*) return 1 ;;
	esac
	kill -0 "$pid" 2>/dev/null
}

read_pidfile() {
	local pidfile=$1 pid=
	[[ -f $pidfile ]] || return 1
	IFS= read -r pid <"$pidfile" || return 1
	pid=${pid%$'\r'}
	pid=${pid//[[:space:]]/}
	[[ -n $pid ]] || return 1
	printf '%s' "$pid"
}

control_tunnel_is_running() {
	[[ -n ${DEV_TUNNEL_SOCKET:-} ]] || return 1
	command -v ssh >/dev/null 2>&1 || return 1
	# Let ssh validate the control socket; this also behaves sensibly when
	# Git Bash's socket is not visible to the shell's test -S builtin.
	ssh -S "$DEV_TUNNEL_SOCKET" -O check "$(ssh_target)" >/dev/null 2>&1
}

# wait_for_control_tunnel [attempts] — ssh -f can return before its control
# socket is ready to answer probes; retry briefly before declaring it dead.
wait_for_control_tunnel() {
	local attempts=${1:-3} attempt=0
	while (( attempt < attempts )); do
		if control_tunnel_is_running; then
			return 0
		fi
		attempt=$((attempt + 1))
		if (( attempt < attempts )); then
			sleep 0.5
		fi
	done
	return 1
}

pid_tunnel_is_running() {
	local pid
	pid=$(read_pidfile "$(tunnel_pidfile)") || return 1
	pid_is_alive "$pid"
}

# start_pid_tunnel [ssh-args...] — background ssh without ControlMaster.
start_pid_tunnel() {
	local pidfile logfile pid i
	pidfile=$(tunnel_pidfile)
	logfile=$(tunnel_logfile)
	rm -f "$pidfile"
	(umask 077; : >"$logfile") || logfile=/dev/null

	# BatchMode=yes: there is no foreground terminal for a passphrase prompt.
	# Redirect all descriptors so the background process does not hold the
	# caller's stdout/stderr (or a command-substitution pipe) open.
	ssh -N -o BatchMode=yes "$@" >"$logfile" 2>&1 </dev/null &
	pid=$!
	if ! (umask 077; printf '%s\n' "$pid" >"$pidfile"); then
		kill "$pid" 2>/dev/null || true
		wait "$pid" 2>/dev/null || true
		printf '[dev] error: could not write tunnel PID file: %s\n' "$pidfile" >&2
		return 1
	fi

	# Wait until the local forward accepts connections, or ssh exits early
	# with an error (bad key, refused connection, etc.). 30 * 0.5s = 15s.
	i=0
	while (( i < 30 )); do
		if ! pid_is_alive "$pid"; then
			wait "$pid" 2>/dev/null || true
			rm -f "$pidfile"
			if [[ -s $logfile && $logfile != /dev/null ]]; then
				printf '[dev] ssh output:\n' >&2
				cat "$logfile" >&2
			fi
			rm -f "$logfile" 2>/dev/null || true
			return 1
		fi
		if port_open "$(probe_host)" "$DEV_TUNNEL_PORT"; then
			return 0
		fi
		sleep 0.5
		i=$((i + 1))
	done

	kill "$pid" 2>/dev/null || true
	wait "$pid" 2>/dev/null || true
	rm -f "$pidfile"
	if [[ -s $logfile && $logfile != /dev/null ]]; then
		printf '[dev] ssh output:\n' >&2
		cat "$logfile" >&2
	fi
	rm -f "$logfile" 2>/dev/null || true
	printf '[dev] error: timed out waiting for the SSH tunnel to start (15s)\n' >&2
	return 1
}

cmd_start() {
	require_ssh
	require_config DEV_SSH_HOST DEV_SSH_USER DEV_DB_HOST
	local key family forward_bind ssh_args=() control_master_attempted=0
	key=$(resolve_ssh_key_path) || exit 1
	validate_ssh_key_permissions "$key"

	if tunnel_is_running; then
		info "tunnel already running ($DEV_TUNNEL_BIND:$DEV_TUNNEL_PORT -> $DEV_DB_HOST:$DEV_DB_PORT)"
		return 0
	fi
	rm -f "$DEV_TUNNEL_SOCKET"
	family=$(dev_os_family)
	[[ $family == windows ]] && rm -f "$(tunnel_pidfile)"

	if port_open "$(probe_host)" "$DEV_TUNNEL_PORT"; then
		die "port $DEV_TUNNEL_PORT is already in use on this machine — free it or set DEV_TUNNEL_PORT"
	fi

	if [[ $family != windows && ${#DEV_TUNNEL_SOCKET} -gt 100 ]]; then
		die "tunnel control socket path is too long for a Unix socket (${#DEV_TUNNEL_SOCKET} chars): $DEV_TUNNEL_SOCKET — set DEV_TUNNEL_SOCKET to a shorter path"
	fi

	info "tunnel $(probe_host):$DEV_TUNNEL_PORT -> $DEV_DB_HOST:$DEV_DB_PORT via $(ssh_target) (key $key)"

	# Keep IPv6 literals bracketed in OpenSSH's -L bind syntax.
	forward_bind=$DEV_TUNNEL_BIND
	case $forward_bind in
	\[*\]) ;;
	*:*) forward_bind="[$forward_bind]" ;;
	esac

	ssh_args=(
		-i "$key" -p "$DEV_SSH_PORT"
		-o IdentitiesOnly=yes
		-o ExitOnForwardFailure=yes
		-o ServerAliveInterval=30
		-o ServerAliveCountMax=3
		-o ConnectTimeout=10
		-o StrictHostKeyChecking=accept-new
		-L "$forward_bind:$DEV_TUNNEL_PORT:$DEV_DB_HOST:$DEV_DB_PORT"
	)

	# -M -S: control master, so status/stop can query this ssh process.
	# -f: authenticate in the foreground (passphrase prompts work), then background.
	# ExitOnForwardFailure: fail loudly instead of running without the forward.
	if ssh -N -f -M -S "$DEV_TUNNEL_SOCKET" \
		"${ssh_args[@]}" \
		"$(ssh_target)"; then
		if wait_for_control_tunnel; then
			info "tunnel up"
			return 0
		fi
		if [[ $family == windows ]]; then
			# Leave the socket in place until the fallback settles: the master
			# may still be alive and owning the forwarded port.
			control_master_attempted=1
			warn "ssh started but the ControlMaster socket did not become ready — retrying without ControlMaster"
		else
			rm -f "$DEV_TUNNEL_SOCKET"
			die "ssh exited without leaving a tunnel behind (socket $DEV_TUNNEL_SOCKET)"
		fi
	elif [[ $family == windows ]]; then
		rm -f "$DEV_TUNNEL_SOCKET"
		warn "ssh ControlMaster failed — retrying with a background ssh process"
	else
		rm -f "$DEV_TUNNEL_SOCKET"
		die "ssh could not open the tunnel — check DEV_SSH_HOST/DEV_SSH_USER/DEV_SSH_KEY in dev.config, and run 'ssh-add \"$key\"' if the key has a passphrase"
	fi

	if start_pid_tunnel "${ssh_args[@]}" "$(ssh_target)"; then
		if (( control_master_attempted == 1 )) && ! control_tunnel_is_running; then
			rm -f "$DEV_TUNNEL_SOCKET"
		fi
		info "tunnel up"
		return 0
	fi
	# A failed background retry can mean the first ControlMaster is in fact
	# alive and holding the port. Give its socket another chance before
	# tearing down state that could strand that tunnel.
	if (( control_master_attempted == 1 )) && wait_for_control_tunnel; then
		rm -f "$(tunnel_pidfile)" "$(tunnel_logfile)" 2>/dev/null || true
		info "tunnel up"
		return 0
	fi
	rm -f "$DEV_TUNNEL_SOCKET" "$(tunnel_pidfile)" "$(tunnel_logfile)" 2>/dev/null || true
	if [[ $family == windows ]]; then
		die "ssh could not open the tunnel — check DEV_SSH_HOST/DEV_SSH_USER/DEV_SSH_KEY in dev.config, and run 'ssh-add \"$key\"' if the key has a passphrase. On Windows, use Git Bash's bundled ssh or WSL; Windows' built-in OpenSSH does not support ControlMaster sockets."
	fi
	die "ssh could not open the tunnel — check DEV_SSH_HOST/DEV_SSH_USER/DEV_SSH_KEY in dev.config, and run 'ssh-add \"$key\"' if the key has a passphrase"
}

cmd_stop() {
	local family had_socket=0 had_pid=0 stopped=0 pidfile pid i
	family=$(dev_os_family)

	if [[ -e $DEV_TUNNEL_SOCKET ]]; then
		had_socket=1
		if command -v ssh >/dev/null 2>&1; then
			if control_tunnel_is_running && ssh -S "$DEV_TUNNEL_SOCKET" -O exit "$(ssh_target)" >/dev/null 2>&1; then
				stopped=1
			fi
		elif [[ $family != windows ]]; then
			die "ssh not found — cannot close the existing tunnel control socket $DEV_TUNNEL_SOCKET"
		fi
		rm -f "$DEV_TUNNEL_SOCKET"
	fi

	if [[ $family == windows ]]; then
		pidfile=$(tunnel_pidfile)
		if [[ -f $pidfile ]]; then
			had_pid=1
			pid=$(read_pidfile "$pidfile") || pid=
			if [[ -n $pid ]] && pid_is_alive "$pid"; then
				kill "$pid" 2>/dev/null || true
				i=0
				while (( i < 50 )) && pid_is_alive "$pid"; do
					sleep 0.1
					i=$((i + 1))
				done
				if pid_is_alive "$pid"; then
					kill -9 "$pid" 2>/dev/null || true
				fi
				stopped=1
			fi
			rm -f "$pidfile"
		fi
		rm -f "$(tunnel_logfile)" 2>/dev/null || true
	fi

	if [[ $stopped == 1 ]]; then
		info "tunnel stopped"
	elif [[ $had_socket == 1 ]]; then
		info "tunnel was not running (removed stale socket)"
	elif [[ $had_pid == 1 ]]; then
		info "tunnel was not running (removed stale PID file)"
	else
		info "tunnel: stopped (nothing to do)"
	fi
}

cmd_status() {
	require_ssh
	if ! tunnel_is_running; then
		info "tunnel: stopped"
		return 1
	fi
	info "tunnel: running ($DEV_TUNNEL_BIND:$DEV_TUNNEL_PORT -> $DEV_DB_HOST:$DEV_DB_PORT via $(ssh_target))"
}

case "${1:-help}" in
start) cmd_start ;;
stop) cmd_stop ;;
status) cmd_status ;;
restart)
	cmd_stop
	cmd_start
	;;
-h | --help | help) usage ;;
*)
	usage >&2
	exit 1
	;;
esac
