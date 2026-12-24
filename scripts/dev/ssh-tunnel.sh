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
# so it lives in /tmp rather than in the repo.
DEV_TUNNEL_SOCKET="${DEV_TUNNEL_SOCKET:-/tmp/browsershield-pg-tunnel-${DEV_TUNNEL_PORT}.sock}"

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

# resolve_ssh_key — absolute path of the private key to use.
resolve_ssh_key() {
	local key=${DEV_SSH_KEY:-} candidate perms
	if [[ -z $key ]]; then
		for candidate in id_ed25519 id_ecdsa id_rsa; do
			if [[ -f "$HOME/.ssh/$candidate" ]]; then
				key=$candidate
				break
			fi
		done
	fi
	[[ -n $key ]] || die "no SSH key found — set DEV_SSH_KEY in dev.config (name in ~/.ssh or a full path)"
	case $key in
	/*) ;;
	'~/'*) key="$HOME/${key#\~/}" ;;
	*) key="$HOME/.ssh/$key" ;;
	esac
	[[ -f $key ]] || die "SSH key not found: $key — fix DEV_SSH_KEY in dev.config"
	# ssh refuses a key other users can read, which is the usual state of a
	# freshly downloaded .pem; catch it here instead of in ssh's own error.
	perms=$(stat -c '%a' "$key" 2>/dev/null || stat -f '%Lp' "$key" 2>/dev/null || true)
	perms=$(printf '%s' "$perms" | tr -dc '0-7' | tail -c 3)
	# On Windows Git Bash/MSYS/Cygwin, NTFS mode bits don't map reliably to
	# Unix perms and Windows OpenSSH enforces ACLs instead of chmod bits.
	case "$(uname -s 2>/dev/null || true)" in
	MINGW*|MSYS*|CYGWIN*) perms="" ;;
	esac
	if [[ -n $perms && $perms != 600 && $perms != 400 ]]; then
		die "SSH key $key has mode $perms — ssh will refuse it; run: chmod 600 $key"
	fi
	printf '%s' "$key"
}

ssh_target() { printf '%s@%s' "$DEV_SSH_USER" "$DEV_SSH_HOST"; }

# probe_host — address to test the local side of the tunnel on.
probe_host() {
	case $DEV_TUNNEL_BIND in
	0.0.0.0 | '::' | '*') printf '127.0.0.1' ;;
	*) printf '%s' "$DEV_TUNNEL_BIND" ;;
	esac
}

port_open() {
	(exec 3<>"/dev/tcp/$1/$2") 2>/dev/null
}

tunnel_is_running() {
	[[ -S $DEV_TUNNEL_SOCKET ]] || return 1
	ssh -S "$DEV_TUNNEL_SOCKET" -O check "$(ssh_target)" >/dev/null 2>&1
}

cmd_start() {
	require_config DEV_SSH_HOST DEV_SSH_USER DEV_DB_HOST
	local key
	key=$(resolve_ssh_key)

	if tunnel_is_running; then
		info "tunnel already running ($DEV_TUNNEL_BIND:$DEV_TUNNEL_PORT -> $DEV_DB_HOST:$DEV_DB_PORT)"
		return 0
	fi
	rm -f "$DEV_TUNNEL_SOCKET"

	if port_open "$(probe_host)" "$DEV_TUNNEL_PORT"; then
		die "port $DEV_TUNNEL_PORT is already in use on this machine — free it or set DEV_TUNNEL_PORT"
	fi

	info "tunnel $(probe_host):$DEV_TUNNEL_PORT -> $DEV_DB_HOST:$DEV_DB_PORT via $(ssh_target) (key $key)"

	# -M -S: control master, so status/stop can query this ssh process.
	# -f: authenticate in the foreground (passphrase prompts work), then background.
	# ExitOnForwardFailure: fail loudly instead of running without the forward.
	if ! ssh -N -f -M -S "$DEV_TUNNEL_SOCKET" \
		-i "$key" -p "$DEV_SSH_PORT" \
		-o IdentitiesOnly=yes \
		-o ExitOnForwardFailure=yes \
		-o ServerAliveInterval=30 \
		-o ServerAliveCountMax=3 \
		-o ConnectTimeout=10 \
		-o StrictHostKeyChecking=accept-new \
		-L "$DEV_TUNNEL_BIND:$DEV_TUNNEL_PORT:$DEV_DB_HOST:$DEV_DB_PORT" \
		"$(ssh_target)"; then
		rm -f "$DEV_TUNNEL_SOCKET"
		die "ssh could not open the tunnel — check DEV_SSH_HOST/DEV_SSH_USER/DEV_SSH_KEY in dev.config, and run 'ssh-add $key' if the key has a passphrase"
	fi

	tunnel_is_running || die "ssh exited without leaving a tunnel behind (socket $DEV_TUNNEL_SOCKET)"
	info "tunnel up"
}

cmd_stop() {
	if [[ ! -S $DEV_TUNNEL_SOCKET ]]; then
		info "tunnel: stopped (nothing to do)"
		return 0
	fi
	if ssh -S "$DEV_TUNNEL_SOCKET" -O exit "$(ssh_target)" >/dev/null 2>&1; then
		info "tunnel stopped"
	else
		info "tunnel was not running (removed stale socket)"
	fi
	rm -f "$DEV_TUNNEL_SOCKET"
}

cmd_status() {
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
