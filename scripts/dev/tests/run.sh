#!/usr/bin/env bash
# Cross-platform tests for ./dev and its helper scripts.
#
# Run with: bash scripts/dev/tests/run.sh
#
# Platform-specific commands (uname/stat/cygpath/wslpath/icacls/ssh) are
# replaced with small fakes so BSD, GNU, WSL, Windows ACL routing, and tunnel
# startup can be exercised on any development machine. Real-tool tests run only
# for the platform they actually support.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
LIB="$ROOT/scripts/dev/lib.sh"
TUNNEL="$ROOT/scripts/dev/ssh-tunnel.sh"
DEV_SCRIPT="$ROOT/dev"
ORIG_PATH=$PATH
BASH_BIN=${BASH:-/bin/bash}

# Unix socket paths cap at ~104 bytes and macOS's per-user TMPDIR is already
# long. Keep TEST_ROOT short and fall back to /tmp when TMPDIR is too long for
# the tunnel fixture socket paths to stay under that limit.
TEST_TMP="${TMPDIR:-/tmp}"
TEST_TMP="${TEST_TMP%/}"
if [[ -z $TEST_TMP || ! -d $TEST_TMP || ! -w $TEST_TMP || ${#TEST_TMP} -gt 55 ]]; then
	TEST_TMP=/tmp
fi
TEST_ROOT=$(mktemp -d "$TEST_TMP/bsdev.XXXXXX") || {
	printf 'could not create temporary test directory\n' >&2
	exit 1
}
LISTENER_PID=
cleanup() {
	if [[ -n ${LISTENER_PID:-} ]]; then
		kill "$LISTENER_PID" 2>/dev/null || true
		wait "$LISTENER_PID" 2>/dev/null || true
	fi
	rm -rf "$TEST_ROOT"
}
trap cleanup EXIT

PASS=0
FAIL=0
SKIP=0

pass() { PASS=$((PASS + 1)); printf 'ok - %s\n' "$1"; }
fail() { FAIL=$((FAIL + 1)); printf 'FAIL - %s\n' "$1" >&2; }
skip() { SKIP=$((SKIP + 1)); printf 'skip - %s\n' "$1"; }

assert_eq() {
	local expected=$1 actual=$2 name=$3
	if [[ $expected == "$actual" ]]; then
		pass "$name"
	else
		fail "$name (expected [$expected], got [$actual])"
	fi
}

assert_status() {
	local expected=$1 actual=$2 name=$3
	if [[ $actual == "$expected" ]]; then
		pass "$name"
	else
		fail "$name (expected exit $expected, got $actual)"
	fi
}

assert_contains() {
	local needle=$1 haystack=$2 name=$3
	if [[ $haystack == *"$needle"* ]]; then
		pass "$name"
	else
		fail "$name (missing [$needle] in [$haystack])"
	fi
}

assert_not_contains() {
	local needle=$1 haystack=$2 name=$3
	if [[ $haystack == *"$needle"* ]]; then
		fail "$name (unexpected [$needle] in [$haystack])"
	else
		pass "$name"
	fi
}

write_fake_uname() {
	local dir=$1
	cat >"$dir/uname" <<'EOF'
#!/bin/sh
case "${1:-}" in
-s) printf '%s\n' "${FAKE_UNAME_S:-Linux}" ;;
-r) printf '%s\n' "${FAKE_UNAME_R:-6.6.0-generic}" ;;
*) printf '%s\n' "${FAKE_UNAME_S:-Linux}" ;;
esac
EOF
	chmod +x "$dir/uname"
}

write_fake_az() {
	local dir=$1
	cat >"$dir/az" <<'EOF'
#!/bin/sh
case " $* " in
*" account show "*)
	exit 0
	;;
*" account get-access-token "*)
	printf '{\r\n  "accessToken": "e30.eyJ1cG4iOiJkZXZAZXhhbXBsZS50ZXN0In0.sig",\r\n  "expires_on": "4102444800",\r\n  "expiresOn": "2099-01-01 00:00:00.000000+00:00"\r\n}\r\n'
	exit 0
	;;
esac
echo "fake az: unexpected arguments: $*" >&2
exit 1
EOF
	chmod +x "$dir/az"
}

write_fake_stat() {
	local dir=$1
	cat >"$dir/stat" <<'EOF'
#!/bin/sh
if [ -n "${FAKE_STAT_LOG:-}" ]; then
	printf '%s\n' "$*" >>"$FAKE_STAT_LOG"
fi
if [ "${FAKE_STAT_FAIL:-0}" = 1 ]; then
	echo "fake stat: failed" >&2
	exit 1
fi
case "${FAKE_STAT_KIND:-}" in
bsd)
	if [ "$#" -eq 3 ] && [ "$1" = "-f" ] && [ "$2" = "%Lp" ]; then
		printf '%s\n' "${FAKE_STAT_OUTPUT:-600}"
		exit 0
	fi
	echo "fake BSD stat: unexpected arguments: $*" >&2
	exit 64
	;;
gnu)
	if [ "$#" -eq 3 ] && [ "$1" = "-c" ] && [ "$2" = "%a" ]; then
		printf '%s\n' "${FAKE_STAT_OUTPUT:-600}"
		exit 0
	fi
	echo "fake GNU stat: unexpected arguments: $*" >&2
	exit 64
	;;
*)
	echo "fake stat: FAKE_STAT_KIND not set" >&2
	exit 65
	;;
esac
EOF
	chmod +x "$dir/stat"
}

write_fake_cygpath() {
	local dir=$1
	cat >"$dir/cygpath" <<'EOF'
#!/bin/sh
if [ -n "${FAKE_CYG_LOG:-}" ]; then
	printf '%s\n' "$*" >>"$FAKE_CYG_LOG"
fi
case "${1:-}" in
-u)
	if [ -n "${FAKE_CYG_U_OUTPUT:-}" ]; then
		printf '%s\n' "$FAKE_CYG_U_OUTPUT"
		exit 0
	fi
	exit 1
	;;
-w)
	if [ -n "${FAKE_CYG_W_OUTPUT:-}" ]; then
		printf '%s\n' "$FAKE_CYG_W_OUTPUT"
		exit 0
	fi
	case "${2:-}" in
	*browsershield-acl*) printf '%s\n' "$2" ;;
	*) printf '%s\n' 'C:\repo\key.pem' ;;
	esac
	exit 0
	;;
*)
	exit 1
	;;
esac
EOF
	chmod +x "$dir/cygpath"
}

write_fake_wslpath() {
	local dir=$1
	cat >"$dir/wslpath" <<'EOF'
#!/bin/sh
if [ "${1:-}" = "-u" ] && [ -n "${FAKE_WSL_U_OUTPUT:-}" ]; then
	printf '%s\n' "$FAKE_WSL_U_OUTPUT"
	exit 0
fi
if [ "${1:-}" = "-w" ]; then
	if [ -n "${FAKE_WSL_W_OUTPUT:-}" ]; then
		printf '%s\n' "$FAKE_WSL_W_OUTPUT"
		exit 0
	fi
	case "${2:-}" in
	*browsershield-acl*) printf '%s\n' "$2" ;;
	*) printf '%s\n' 'C:\repo\key.pem' ;;
	esac
	exit 0
fi
if [ "${1:-}" = "-u" ]; then
	exit 1
fi
exit 1
EOF
	chmod +x "$dir/wslpath"
}

write_fake_icacls() {
	local dir=$1 name=${2:-icacls.exe}
	cat >"$dir/$name" <<'EOF'
#!/bin/sh
encode_utf16le() {
	{
		printf '\377\376'
		printf 'C:\\repo\\key.pem\r\n%s\r\n' "$2" |
			od -An -tu1 -v | tr -s ' ' '\n' |
			while IFS= read -r byte; do
				[ -n "$byte" ] || continue
				printf "\\$(printf '%03o' "$byte")\\000"
			done
	} >"$1"
}
if [ -n "${FAKE_ICACLS_LOG:-}" ]; then
	printf '%s\n' "$*" >>"$FAKE_ICACLS_LOG"
fi
if [ "${FAKE_ICACLS_FAIL:-0}" = 1 ]; then
	echo "fake icacls: access denied" >&2
	exit 5
fi
if [ "${2:-}" = "/save" ] && [ -n "${3:-}" ]; then
	if [ "${FAKE_ICACLS_SAVE_FAIL:-0}" = 1 ]; then
		echo "fake icacls: /save is not supported" >&2
		exit 5
	fi
	if [ "${FAKE_ICACLS_UTF16:-0}" = 1 ]; then
		encode_utf16le "$3" "${FAKE_ICACLS_SDDL:-D:AI(A;ID;FA;;;BA)(A;ID;FA;;;SY)}"
	else
		{
			printf 'C:\\repo\\key.pem\r\n'
			printf '%s\r\n' "${FAKE_ICACLS_SDDL:-D:AI(A;ID;FA;;;BA)(A;ID;FA;;;SY)}"
		} >"$3"
	fi
	exit 0
fi
if [ "$#" -eq 1 ] && [ -n "${FAKE_ICACLS_LISTING:-}" ]; then
	printf '%s\n' "$FAKE_ICACLS_LISTING"
	exit 0
fi
echo "fake icacls: unexpected arguments: $*" >&2
exit 64
EOF
	chmod +x "$dir/$name"
}

write_fake_whoami() {
	local dir=$1 name=${2:-whoami.exe}
	cat >"$dir/$name" <<'EOF'
#!/bin/sh
case "${1:-}" in
/user)
	if [ "${FAKE_WHOAMI_BAD:-0}" = 1 ]; then
		printf 'USER INFORMATION\r\nUser Name SID\r\nMACHINE\\testuser unavailable\r\n'
		exit 0
	fi
	printf 'USER INFORMATION\r\n----------------\r\nUser Name SID\r\n========= ===\r\nMACHINE\\testuser %s\r\n' \
		"${FAKE_WHOAMI_SID:-S-1-5-21-1111111111-2222222222-3333333333-1001}"
	;;
*)
	printf 'MACHINE\\testuser\r\n'
	;;
esac
EOF
	chmod +x "$dir/$name"
}

write_fake_ssh() {
	local dir=$1
	cat >"$dir/ssh" <<'EOF'
#!/bin/sh
if [ -n "${FAKE_SSH_LOG:-}" ]; then
	printf '%s\n' "$*" >>"$FAKE_SSH_LOG"
fi
sock=
prev=
forward=
for arg in "$@"; do
	if [ "$prev" = "-S" ]; then
		sock=$arg
	fi
	if [ "$prev" = "-L" ]; then
		forward=$arg
	fi
	prev=$arg
done
case " $* " in
*" -O check "*)
	if [ -n "${FAKE_SSH_CHECK_STATE:-}" ] && [ -f "$FAKE_SSH_CHECK_STATE" ]; then
		remaining=$(cat "$FAKE_SSH_CHECK_STATE" 2>/dev/null || printf '0')
		case $remaining in '' | *[!0-9]*) remaining=0 ;; esac
		if [ "$remaining" -gt 0 ]; then
			printf '%s\n' "$((remaining - 1))" >"$FAKE_SSH_CHECK_STATE"
			exit 1
		fi
	fi
	if [ -f "${FAKE_SSH_RUNNING:-}" ]; then exit 0; else exit 1; fi
	;;
*" -O exit "*)
	if [ -f "${FAKE_SSH_RUNNING:-}" ]; then
		rm -f "${FAKE_SSH_RUNNING:-}" "$sock"
		exit 0
	fi
	exit 1
	;;
esac
if [ "${FAKE_SSH_NO_MUX:-0}" = 1 ]; then
	case " $* " in
	*" -M "*)
		echo "fake ssh: ControlMaster sockets are not supported" >&2
		exit 255
		;;
	esac
fi
case " $* " in
*" -N "*)
	if [ "${FAKE_SSH_FAIL:-0}" = 1 ]; then
		echo "fake ssh: connection refused" >&2
		exit 255
	fi
	case " $* " in
	*" -f "*)
		# Foreground-then-background ControlMaster mode.
		if [ -n "${FAKE_SSH_RUNNING:-}" ]; then : >"$FAKE_SSH_RUNNING"; fi
		if [ -n "$sock" ]; then : >"$sock"; fi
		exit 0
		;;
	esac
	# Background process mode (Windows PID-file fallback). Listen on the
	# forwarded local port so the startup readiness probe succeeds.
	if [ "${FAKE_SSH_BACKGROUND_FAIL:-0}" = 1 ]; then
		echo "fake ssh: bind: Address already in use" >&2
		exit 255
	fi
	local_port=
	if [ -n "$forward" ]; then
		local_port=$(printf '%s\n' "$forward" | awk -F: '{print $(NF-2)}')
	fi
	if [ -n "${FAKE_SSH_BACKGROUND_NO_LISTEN:-}" ] || [ -z "$local_port" ] || ! command -v python3 >/dev/null 2>&1; then
		exec sleep 60
	fi
	exec python3 -c '
import socket, sys, time
s = socket.socket()
s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
s.bind(("127.0.0.1", int(sys.argv[1])))
s.listen(1)
time.sleep(60)
' "$local_port"
	;;
esac
exit 0
EOF
	chmod +x "$dir/ssh"
}

new_bin() {
	local dir="$TEST_ROOT/$1"
	mkdir -p "$dir"
	printf '%s' "$dir"
}

validate_with_fake_stat() {
	local bin=$1 uname_s=$2 uname_r=$3 kind=$4 output=$5 fail_flag=$6 key=$7
	PATH="$bin:$ORIG_PATH" \
		FAKE_UNAME_S="$uname_s" \
		FAKE_UNAME_R="$uname_r" \
		FAKE_STAT_KIND="$kind" \
		FAKE_STAT_OUTPUT="$output" \
		FAKE_STAT_FAIL="$fail_flag" \
		"$BASH_BIN" -c 'unset WSL_DISTRO_NAME WSL_INTEROP; source "$1"; validate_ssh_key_permissions "$2"' _ "$LIB" "$key" 2>&1
}

test_os_detection() {
	local bin
	bin=$(new_bin os-detection)
	write_fake_uname "$bin"

	local tmp
	tmp=$(PATH="$bin:$ORIG_PATH" FAKE_UNAME_S=Darwin FAKE_UNAME_R=23.0.0 "$BASH_BIN" -c 'unset WSL_DISTRO_NAME WSL_INTEROP; source "$1"; dev_os_family' _ "$LIB" 2>&1)
	assert_eq macos "$tmp" 'OS: Darwin -> macos'

	tmp=$(PATH="$bin:$ORIG_PATH" FAKE_UNAME_S=Linux FAKE_UNAME_R=6.6.0-generic "$BASH_BIN" -c 'unset WSL_DISTRO_NAME WSL_INTEROP; source "$1"; dev_os_family' _ "$LIB" 2>&1)
	assert_eq linux "$tmp" 'OS: Linux -> linux'

	tmp=$(PATH="$bin:$ORIG_PATH" FAKE_UNAME_S=Linux FAKE_UNAME_R=5.15.153.1-microsoft-standard-WSL2 "$BASH_BIN" -c 'unset WSL_DISTRO_NAME WSL_INTEROP; source "$1"; dev_os_family' _ "$LIB" 2>&1)
	assert_eq wsl "$tmp" 'OS: WSL kernel -> wsl'

	tmp=$(PATH="$bin:$ORIG_PATH" FAKE_UNAME_S=MINGW64_NT-10.0-22631 FAKE_UNAME_R=3.4.10 "$BASH_BIN" -c 'unset WSL_DISTRO_NAME WSL_INTEROP; source "$1"; dev_os_family' _ "$LIB" 2>&1)
	assert_eq windows "$tmp" 'OS: MINGW (Git Bash) -> windows'

	tmp=$(PATH="$bin:$ORIG_PATH" FAKE_UNAME_S=MSYS_NT-10.0 FAKE_UNAME_R=3.4.10 "$BASH_BIN" -c 'unset WSL_DISTRO_NAME WSL_INTEROP; source "$1"; dev_os_family' _ "$LIB" 2>&1)
	assert_eq windows "$tmp" 'OS: MSYS -> windows'

	tmp=$(PATH="$bin:$ORIG_PATH" FAKE_UNAME_S=CYGWIN_NT-10.0 FAKE_UNAME_R=3.4.10 "$BASH_BIN" -c 'unset WSL_DISTRO_NAME WSL_INTEROP; source "$1"; dev_os_family' _ "$LIB" 2>&1)
	assert_eq windows "$tmp" 'OS: Cygwin -> windows'

	tmp=$(PATH="$bin:$ORIG_PATH" FAKE_UNAME_S=FreeBSD FAKE_UNAME_R=14.0 "$BASH_BIN" -c 'unset WSL_DISTRO_NAME WSL_INTEROP; source "$1"; dev_os_family' _ "$LIB" 2>&1)
	assert_eq bsd "$tmp" 'OS: FreeBSD -> bsd'

	tmp=$(PATH="$bin:$ORIG_PATH" FAKE_UNAME_S=Plan9 FAKE_UNAME_R=1 "$BASH_BIN" -c 'unset WSL_DISTRO_NAME WSL_INTEROP; source "$1"; dev_os_family' _ "$LIB" 2>&1)
	assert_eq unknown "$tmp" 'OS: unknown platform -> unknown'

	tmp=$(MSYSTEM= "$BASH_BIN" -c 'unset MSYSTEM; source "$1"; dev_shell_name' _ "$LIB" 2>&1)
	assert_eq bash "$tmp" 'shell: bash'

	tmp=$(MSYSTEM=MINGW64 "$BASH_BIN" -c 'source "$1"; dev_shell_name' _ "$LIB" 2>&1)
	assert_eq git-bash "$tmp" 'shell: MSYS/MINGW -> git-bash'
}

test_permission_detection_bsd() {
	local bin key out rc
	bin=$(new_bin bsd-stat)
	write_fake_uname "$bin"
	write_fake_stat "$bin"
	key="$TEST_ROOT/bsd-key.pem"
	: >"$key"

	out=$(validate_with_fake_stat "$bin" Darwin 23.0.0 bsd 600 0 "$key")
	rc=$?
	assert_status 0 "$rc" 'BSD stat: mode 600 accepted'

	out=$(validate_with_fake_stat "$bin" Darwin 23.0.0 bsd 400 0 "$key")
	rc=$?
	assert_status 0 "$rc" 'BSD stat: mode 400 accepted'

	out=$(validate_with_fake_stat "$bin" Darwin 23.0.0 bsd 644 0 "$key")
	rc=$?
	assert_status 1 "$rc" 'BSD stat: mode 644 rejected'
	assert_contains "mode '644'" "$out" 'BSD stat: rejection names mode'
	assert_contains "chmod 600" "$out" 'BSD stat: rejection gives chmod hint'

	out=$(validate_with_fake_stat "$bin" Darwin 23.0.0 bsd 'Filesystem Type' 0 "$key")
	rc=$?
	assert_status 1 "$rc" 'BSD stat: unexpected successful output rejected'
	assert_contains "Filesystem Type" "$out" 'BSD stat: unexpected output reported, not skipped'

	out=$(validate_with_fake_stat "$bin" Darwin 23.0.0 bsd 600 1 "$key")
	rc=$?
	assert_status 1 "$rc" 'BSD stat: command failure rejected'
	assert_contains "BSD stat failed" "$out" 'BSD stat: failure is actionable'
}

test_permission_detection_gnu() {
	local bin key out rc
	bin=$(new_bin gnu-stat)
	write_fake_uname "$bin"
	write_fake_stat "$bin"
	key="$TEST_ROOT/gnu-key.pem"
	: >"$key"

	out=$(validate_with_fake_stat "$bin" Linux 6.6.0-generic gnu 600 0 "$key")
	rc=$?
	assert_status 0 "$rc" 'GNU stat: mode 600 accepted'

	out=$(validate_with_fake_stat "$bin" Linux 6.6.0-generic gnu 400 0 "$key")
	rc=$?
	assert_status 0 "$rc" 'GNU stat: mode 400 accepted'

	out=$(validate_with_fake_stat "$bin" Linux 6.6.0-generic gnu 640 0 "$key")
	rc=$?
	assert_status 1 "$rc" 'GNU stat: mode 640 rejected'
	assert_contains "mode '640'" "$out" 'GNU stat: rejection names mode'

	out=$(validate_with_fake_stat "$bin" Linux 6.6.0-generic gnu 'not-a-mode' 0 "$key")
	rc=$?
	assert_status 1 "$rc" 'GNU stat: unexpected successful output rejected'

	out=$(validate_with_fake_stat "$bin" Linux 6.6.0-generic gnu 600 1 "$key")
	rc=$?
	assert_status 1 "$rc" 'GNU stat: command failure rejected'
	assert_contains "GNU stat failed" "$out" 'GNU stat: failure is actionable'
}

test_permission_detection_real() {
	local family key out rc
	family=$("$BASH_BIN" -c 'source "$1"; dev_os_family' _ "$LIB" 2>&1)
	if [[ $family == windows ]]; then
		skip 'real Unix permission test skipped on Windows (uses ACLs)'
		return
	fi
	key="$TEST_ROOT/real-key.pem"
	: >"$key"
	chmod 600 "$key"
	out=$("$BASH_BIN" -c 'source "$1"; validate_ssh_key_permissions "$2"' _ "$LIB" "$key" 2>&1)
	rc=$?
	assert_status 0 "$rc" "real $family stat: mode 600 accepted"
	chmod 644 "$key"
	out=$("$BASH_BIN" -c 'source "$1"; validate_ssh_key_permissions "$2"' _ "$LIB" "$key" 2>&1)
	rc=$?
	assert_status 1 "$rc" "real $family stat: mode 644 rejected"
	assert_contains "chmod 600" "$out" "real $family stat: rejection gives chmod hint"
	chmod 600 "$key"
}

test_windows_acl_detection() {
	local bin key log out rc stat_log sid
	sid='S-1-5-21-1111111111-2222222222-3333333333-1001'
	bin=$(new_bin windows-acl)
	write_fake_uname "$bin"
	write_fake_stat "$bin"
	write_fake_cygpath "$bin"
	write_fake_icacls "$bin"
	write_fake_whoami "$bin"
	key="$TEST_ROOT/win-key.pem"
	: >"$key"
	stat_log="$TEST_ROOT/win-stat.log"
	log="$TEST_ROOT/win-icacls.log"
	: >"$stat_log"
	: >"$log"

	out=$(PATH="$bin:$ORIG_PATH" FAKE_UNAME_S=MINGW64_NT-10.0 FAKE_UNAME_R=3.4.10 FAKE_STAT_KIND=gnu FAKE_STAT_LOG="$stat_log" FAKE_ICACLS_LOG="$log" FAKE_ICACLS_SDDL="D:AI(A;ID;FA;;;BA)(A;ID;FA;;;SY)(A;ID;FA;;;$sid)" "$BASH_BIN" -c 'unset WSL_DISTRO_NAME WSL_INTEROP; source "$1"; validate_ssh_key_permissions "$2"' _ "$LIB" "$key" 2>&1)
	rc=$?
	assert_status 0 "$rc" 'Windows ACL: safe ACL accepted'
	assert_contains 'C:\repo\key.pem /save' "$(cat "$log")" 'Windows ACL: icacls invoked with Windows key path'
	assert_not_contains "-f" "$(cat "$stat_log")" 'Windows ACL: BSD stat not called'
	assert_not_contains "-c" "$(cat "$stat_log")" 'Windows ACL: GNU stat not called'

	# A deny ACE for another principal does not make the key world-readable.
	: >"$log"
	out=$(PATH="$bin:$ORIG_PATH" FAKE_UNAME_S=MINGW64_NT-10.0 FAKE_UNAME_R=3.4.10 FAKE_ICACLS_LOG="$log" FAKE_ICACLS_SDDL="D:AI(A;ID;FA;;;BA)(D;;GA;;;WD)" "$BASH_BIN" -c 'unset WSL_DISTRO_NAME WSL_INTEROP; source "$1"; validate_ssh_key_permissions "$2"' _ "$LIB" "$key" 2>&1)
	rc=$?
	assert_status 0 "$rc" 'Windows ACL: deny-only entry does not fail safe key'

	out=$(PATH="$bin:$ORIG_PATH" FAKE_UNAME_S=MINGW64_NT-10.0 FAKE_UNAME_R=3.4.10 FAKE_ICACLS_LOG="$log" FAKE_ICACLS_SDDL="D:AI(A;ID;FA;;;BA)(A;ID;FA;;;BU)" "$BASH_BIN" -c 'unset WSL_DISTRO_NAME WSL_INTEROP; source "$1"; validate_ssh_key_permissions "$2"' _ "$LIB" "$key" 2>&1)
	rc=$?
	assert_status 1 "$rc" 'Windows ACL: broad Users ACE rejected'
	assert_contains "Windows ACL permissions" "$out" 'Windows ACL: failure explains the problem'
	assert_contains "BU" "$out" 'Windows ACL: unexpected principal is reported'
	assert_contains "icacls" "$out" 'Windows ACL: failure gives a fix hint'
	assert_contains "/inheritance:r" "$out" 'Windows ACL: fix hint removes inheritance'
	assert_contains 'MACHINE\testuser' "$out" 'Windows ACL: fix hint uses current Windows user'

	out=$(PATH="$bin:$ORIG_PATH" FAKE_UNAME_S=MINGW64_NT-10.0 FAKE_UNAME_R=3.4.10 FAKE_ICACLS_LOG="$log" FAKE_ICACLS_SDDL="D:AI(A;ID;FA;;;BA)(A;ID;FA;;;S-1-5-32-545)" "$BASH_BIN" -c 'unset WSL_DISTRO_NAME WSL_INTEROP; source "$1"; validate_ssh_key_permissions "$2"' _ "$LIB" "$key" 2>&1)
	rc=$?
	assert_status 1 "$rc" 'Windows ACL: broad well-known SID rejected'
	assert_contains "S-1-5-32-545" "$out" 'Windows ACL: unexpected SID is reported'

	out=$(PATH="$bin:$ORIG_PATH" FAKE_UNAME_S=MINGW64_NT-10.0 FAKE_UNAME_R=3.4.10 FAKE_ICACLS_LOG="$log" FAKE_ICACLS_SDDL="D:AI(D;;GA;;;WD)" "$BASH_BIN" -c 'unset WSL_DISTRO_NAME WSL_INTEROP; source "$1"; validate_ssh_key_permissions "$2"' _ "$LIB" "$key" 2>&1)
	rc=$?
	assert_status 1 "$rc" 'Windows ACL: DACL with no allow entries rejected'
	assert_contains "no allow access rules" "$out" 'Windows ACL: empty allow list is explained'

	out=$(PATH="$bin:$ORIG_PATH" FAKE_UNAME_S=MINGW64_NT-10.0 FAKE_UNAME_R=3.4.10 FAKE_ICACLS_LOG="$log" FAKE_ICACLS_SDDL="not-an-sddl" "$BASH_BIN" -c 'unset WSL_DISTRO_NAME WSL_INTEROP; source "$1"; validate_ssh_key_permissions "$2"' _ "$LIB" "$key" 2>&1)
	rc=$?
	assert_status 1 "$rc" 'Windows ACL: unparseable icacls output rejected'
	assert_contains "could not parse the Windows ACL" "$out" 'Windows ACL: parse failure is actionable'

	out=$(PATH="$bin:$ORIG_PATH" FAKE_UNAME_S=MINGW64_NT-10.0 FAKE_UNAME_R=3.4.10 FAKE_ICACLS_LOG="$log" FAKE_ICACLS_FAIL=1 "$BASH_BIN" -c 'unset WSL_DISTRO_NAME WSL_INTEROP; source "$1"; validate_ssh_key_permissions "$2"' _ "$LIB" "$key" 2>&1)
	rc=$?
	assert_status 1 "$rc" 'Windows ACL: icacls failure rejected'
	assert_contains "cannot read Windows ACL" "$out" 'Windows ACL: icacls failure is actionable'

	out=$(PATH="$bin:$ORIG_PATH" FAKE_UNAME_S=MINGW64_NT-10.0 FAKE_UNAME_R=3.4.10 FAKE_ICACLS_LOG="$log" FAKE_WHOAMI_BAD=1 "$BASH_BIN" -c 'unset WSL_DISTRO_NAME WSL_INTEROP; source "$1"; validate_ssh_key_permissions "$2"' _ "$LIB" "$key" 2>&1)
	rc=$?
	assert_status 1 "$rc" 'Windows ACL: missing current user SID fails closed without a listing'
	assert_contains "cannot determine your Windows user SID" "$out" 'Windows ACL: missing SID is actionable'

	# icacls /save can emit UTF-16LE with a BOM; the SDDL must still parse.
	out=$(PATH="$bin:$ORIG_PATH" FAKE_UNAME_S=MINGW64_NT-10.0 FAKE_UNAME_R=3.4.10 FAKE_ICACLS_LOG="$log" FAKE_ICACLS_UTF16=1 "$BASH_BIN" -c 'unset WSL_DISTRO_NAME WSL_INTEROP; source "$1"; validate_ssh_key_permissions "$2"' _ "$LIB" "$key" 2>&1)
	rc=$?
	assert_status 0 "$rc" 'Windows ACL: UTF-16LE /save SDDL accepted'

	# If /save fails, fall back to parsing the normal icacls listing.
	local listing
	listing=$'C:\\repo\\key.pem MACHINE\\testuser:(R)\r\n                NT AUTHORITY\\SYSTEM:(I)(F)\r\n                BUILTIN\\Administrators:(I)(F)\r\n'
	out=$(PATH="$bin:$ORIG_PATH" FAKE_UNAME_S=MINGW64_NT-10.0 FAKE_UNAME_R=3.4.10 FAKE_ICACLS_LOG="$log" FAKE_ICACLS_LISTING="$listing" "$BASH_BIN" -c 'unset WSL_DISTRO_NAME WSL_INTEROP; source "$1"; validate_ssh_key_permissions "$2"' _ "$LIB" "$key" 2>&1)
	rc=$?
	assert_status 0 "$rc" 'Windows ACL: normal icacls listing fallback accepted when /save fails'

	# Missing SID also uses the listing fallback, including names with spaces.
	listing=$'C:\\repo\\key.pem MACHINE\\testuser:(R)\r\n                NT AUTHORITY\\SYSTEM:(I)(F)\r\n                BUILTIN\\Administrators:(I)(F)\r\n                BUILTIN\\Users:(DENY)(F)\r\n'
	out=$(PATH="$bin:$ORIG_PATH" FAKE_UNAME_S=MINGW64_NT-10.0 FAKE_UNAME_R=3.4.10 FAKE_ICACLS_LOG="$log" FAKE_WHOAMI_BAD=1 FAKE_ICACLS_LISTING="$listing" "$BASH_BIN" -c 'unset WSL_DISTRO_NAME WSL_INTEROP; source "$1"; validate_ssh_key_permissions "$2"' _ "$LIB" "$key" 2>&1)
	rc=$?
	assert_status 0 "$rc" 'Windows ACL: listing fallback handles NT AUTHORITY\\SYSTEM and deny entries'

	# Account names in the fallback may not be mistaken for the current user
	# when the domain differs.
	listing=$'C:\\repo\\key.pem OTHERDOMAIN\\testuser:(R)\r\n'
	out=$(PATH="$bin:$ORIG_PATH" FAKE_UNAME_S=MINGW64_NT-10.0 FAKE_UNAME_R=3.4.10 FAKE_ICACLS_LOG="$log" FAKE_WHOAMI_BAD=1 FAKE_ICACLS_LISTING="$listing" "$BASH_BIN" -c 'unset WSL_DISTRO_NAME WSL_INTEROP; source "$1"; validate_ssh_key_permissions "$2"' _ "$LIB" "$key" 2>&1)
	rc=$?
	assert_status 1 "$rc" 'Windows ACL: listing fallback rejects same name from another domain'
	assert_contains 'OTHERDOMAIN\testuser' "$out" 'Windows ACL: listing fallback reports the unexpected domain user'

	# A first line containing a file path with spaces is stripped using the
	# converted key path rather than splitting on whitespace.
	listing=$'C:\\repo dir\\my key.pem MACHINE\\testuser:(R)\r\n                               NT AUTHORITY\\SYSTEM:(I)(F)\r\n'
	out=$(PATH="$bin:$ORIG_PATH" FAKE_UNAME_S=MINGW64_NT-10.0 FAKE_UNAME_R=3.4.10 FAKE_ICACLS_LOG="$log" FAKE_CYG_W_OUTPUT='C:\repo dir\my key.pem' FAKE_WHOAMI_BAD=1 FAKE_ICACLS_LISTING="$listing" "$BASH_BIN" -c 'unset WSL_DISTRO_NAME WSL_INTEROP; source "$1"; validate_ssh_key_permissions "$2"' _ "$LIB" "$key" 2>&1)
	rc=$?
	assert_status 0 "$rc" 'Windows ACL: listing fallback strips key path with spaces'

	listing=$'C:\\repo\\key.pem MACHINE\\testuser:(R)\r\n                BUILTIN\\Users:(I)(RX)\r\n'
	out=$(PATH="$bin:$ORIG_PATH" FAKE_UNAME_S=MINGW64_NT-10.0 FAKE_UNAME_R=3.4.10 FAKE_ICACLS_LOG="$log" FAKE_WHOAMI_BAD=1 FAKE_ICACLS_LISTING="$listing" "$BASH_BIN" -c 'unset WSL_DISTRO_NAME WSL_INTEROP; source "$1"; validate_ssh_key_permissions "$2"' _ "$LIB" "$key" 2>&1)
	rc=$?
	assert_status 1 "$rc" 'Windows ACL: listing fallback rejects broad group'
	assert_contains 'BUILTIN\Users' "$out" 'Windows ACL: listing fallback reports broad group'
	assert_contains 'icacls' "$out" 'Windows ACL: listing fallback failure gives fix hint'

	listing=$'C:\\repo\\key.pem MACHINE\\testuser:(DENY)(F)\r\n'
	out=$(PATH="$bin:$ORIG_PATH" FAKE_UNAME_S=MINGW64_NT-10.0 FAKE_UNAME_R=3.4.10 FAKE_ICACLS_LOG="$log" FAKE_WHOAMI_BAD=1 FAKE_ICACLS_LISTING="$listing" "$BASH_BIN" -c 'unset WSL_DISTRO_NAME WSL_INTEROP; source "$1"; validate_ssh_key_permissions "$2"' _ "$LIB" "$key" 2>&1)
	rc=$?
	assert_status 1 "$rc" 'Windows ACL: listing fallback rejects deny-only DACL'
	assert_contains "no allow access rules" "$out" 'Windows ACL: listing fallback explains missing allow rules'

	out=$(PATH="$bin:$ORIG_PATH" FAKE_UNAME_S=MINGW64_NT-10.0 FAKE_UNAME_R=3.4.10 FAKE_ICACLS_LOG="$log" FAKE_WHOAMI_BAD=1 FAKE_ICACLS_LISTING='no ACL entries here' "$BASH_BIN" -c 'unset WSL_DISTRO_NAME WSL_INTEROP; source "$1"; validate_ssh_key_permissions "$2"' _ "$LIB" "$key" 2>&1)
	rc=$?
	assert_status 1 "$rc" 'Windows ACL: listing fallback rejects unparseable output'
	assert_contains "could not parse the Windows ACL" "$out" 'Windows ACL: listing parse failure is actionable'

	# No icacls on PATH: must fail closed, not fall back to Unix stat.
	local bin_noicacls
	bin_noicacls=$(new_bin windows-acl-noicacls)
	write_fake_uname "$bin_noicacls"
	write_fake_cygpath "$bin_noicacls"
	out=$(PATH="$bin_noicacls" FAKE_UNAME_S=MINGW64_NT-10.0 FAKE_UNAME_R=3.4.10 "$BASH_BIN" -c 'unset WSL_DISTRO_NAME WSL_INTEROP; source "$1"; validate_ssh_key_permissions "$2"' _ "$LIB" "$key" 2>&1)
	rc=$?
	assert_status 1 "$rc" 'Windows ACL: missing icacls fails closed'
	assert_contains "icacls.exe not found" "$out" 'Windows ACL: missing icacls is actionable'
}

test_wsl_windows_mount_uses_acl() {
	local bin key log out rc
	bin=$(new_bin wsl-acl)
	write_fake_uname "$bin"
	write_fake_icacls "$bin"
	write_fake_whoami "$bin"
	write_fake_wslpath "$bin"
	key="/mnt/c/Users/Test User/.ssh/id_ed25519"
	log="$TEST_ROOT/wsl-icacls.log"
	: >"$log"
	out=$(PATH="$bin:$ORIG_PATH" FAKE_UNAME_S=Linux FAKE_UNAME_R=5.15.153.1-microsoft-standard-WSL2 FAKE_ICACLS_LOG="$log" FAKE_ICACLS_SDDL="D:AI(A;ID;FA;;;BA)" "$BASH_BIN" -c 'unset WSL_DISTRO_NAME WSL_INTEROP; source "$1"; validate_ssh_key_permissions "$2"' _ "$LIB" "$key" 2>&1)
	rc=$?
	assert_status 0 "$rc" 'WSL /mnt/c key: routes to Windows ACL check'
	assert_contains 'C:\repo\key.pem /save' "$(cat "$log")" 'WSL /mnt/c key: converted to Windows path for ACL check'

	out=$(PATH="$bin:$ORIG_PATH" FAKE_UNAME_S=Linux FAKE_UNAME_R=5.15.153.1-microsoft-standard-WSL2 FAKE_ICACLS_LOG="$log" FAKE_ICACLS_SDDL="D:AI(A;ID;FA;;;WD)" "$BASH_BIN" -c 'unset WSL_DISTRO_NAME WSL_INTEROP; source "$1"; validate_ssh_key_permissions "$2"' _ "$LIB" "$key" 2>&1)
	rc=$?
	assert_status 1 "$rc" 'WSL /mnt/c key: unsafe ACL rejected'
	assert_contains "WD" "$out" 'WSL /mnt/c key: broad principal reported'
}

test_path_handling() {
	local bin out home key
	bin=$(new_bin paths)
	write_fake_uname "$bin"
	write_fake_cygpath "$bin"
	write_fake_wslpath "$bin"

	out=$(PATH="$bin:$ORIG_PATH" FAKE_UNAME_S=MINGW64_NT-10.0 FAKE_CYG_U_OUTPUT='/c/Users/Test User/.ssh/key.pem' "$BASH_BIN" -c 'unset WSL_DISTRO_NAME WSL_INTEROP; source "$1"; dev_windows_path_to_posix "$2"' _ "$LIB" 'C:\Users\Test User\.ssh\key.pem' 2>&1)
	assert_eq '/c/Users/Test User/.ssh/key.pem' "$out" 'path: Windows path converted through cygpath'

	out=$(PATH="$bin:$ORIG_PATH" FAKE_UNAME_S=MINGW64_NT-10.0 FAKE_CYG_U_OUTPUT='' "$BASH_BIN" -c 'unset WSL_DISTRO_NAME WSL_INTEROP; source "$1"; dev_windows_path_to_posix "$2"' _ "$LIB" 'C:\Users\Test User\.ssh\key.pem' 2>&1)
	assert_eq '/c/Users/Test User/.ssh/key.pem' "$out" 'path: Windows path fallback without cygpath'

	out=$(PATH="$bin:$ORIG_PATH" FAKE_UNAME_S=MINGW64_NT-10.0 FAKE_CYG_U_OUTPUT='' "$BASH_BIN" -c 'unset WSL_DISTRO_NAME WSL_INTEROP; source "$1"; dev_windows_path_to_posix "$2"' _ "$LIB" 'D:/keys/Test User/key.pem' 2>&1)
	assert_eq '/d/keys/Test User/key.pem' "$out" 'path: Windows forward-slash path fallback'

	out=$(PATH="$bin:$ORIG_PATH" FAKE_UNAME_S=Linux FAKE_UNAME_R=5.15.153.1-microsoft-standard-WSL2 FAKE_WSL_U_OUTPUT='/mnt/c/Users/Test User/.ssh/key.pem' "$BASH_BIN" -c 'unset WSL_DISTRO_NAME WSL_INTEROP; source "$1"; dev_windows_path_to_posix "$2"' _ "$LIB" 'C:\Users\Test User\.ssh\key.pem' 2>&1)
	assert_eq '/mnt/c/Users/Test User/.ssh/key.pem' "$out" 'path: Windows path converted through wslpath'

	out=$(PATH="$bin:$ORIG_PATH" FAKE_UNAME_S=Linux FAKE_UNAME_R=5.15.153.1-microsoft-standard-WSL2 FAKE_WSL_U_OUTPUT='' "$BASH_BIN" -c 'unset WSL_DISTRO_NAME WSL_INTEROP; source "$1"; dev_windows_path_to_posix "$2"' _ "$LIB" 'C:\Users\Test User\.ssh\key.pem' 2>&1)
	assert_eq '/mnt/c/Users/Test User/.ssh/key.pem' "$out" 'path: Windows path fallback in WSL without wslpath'

	home="$TEST_ROOT/home with spaces"
	mkdir -p "$home/.ssh" "$home/keys"
	key="$home/.ssh/my key.pem"
	: >"$key"

	out=$(HOME="$home" PATH="$ORIG_PATH" DEV_SSH_KEY='my key.pem' "$BASH_BIN" -c 'source "$1"; resolve_ssh_key_path' _ "$LIB" 2>&1)
	assert_eq "$home/.ssh/my key.pem" "$out" 'path: bare DEV_SSH_KEY resolved under ~/.ssh (spaces preserved)'

	key="$home/keys/space key.pem"
	: >"$key"
	out=$(HOME="$home" PATH="$ORIG_PATH" DEV_SSH_KEY='~/keys/space key.pem' "$BASH_BIN" -c 'source "$1"; resolve_ssh_key_path' _ "$LIB" 2>&1)
	assert_eq "$home/keys/space key.pem" "$out" 'path: ~/ expansion supported'

	key="$home/keys/back slash.pem"
	: >"$key"
	out=$(HOME="$home" PATH="$ORIG_PATH" DEV_SSH_KEY='~\keys\back slash.pem' "$BASH_BIN" -c 'source "$1"; resolve_ssh_key_path' _ "$LIB" 2>&1)
	assert_eq "$home/keys/back slash.pem" "$out" 'path: Windows ~\ expansion supported'

	out=$(HOME="$home" PATH="$ORIG_PATH" DEV_SSH_KEY="$home/keys/space key.pem" "$BASH_BIN" -c 'source "$1"; resolve_ssh_key_path' _ "$LIB" 2>&1)
	assert_eq "$home/keys/space key.pem" "$out" 'path: absolute path with spaces supported'

	mkdir -p "$home/.ssh/win"
	: >"$home/.ssh/win/key.pem"
	out=$(HOME="$home" PATH="$bin:$ORIG_PATH" FAKE_UNAME_S=MINGW64_NT-10.0 DEV_SSH_KEY='win\key.pem' "$BASH_BIN" -c 'unset WSL_DISTRO_NAME WSL_INTEROP; source "$1"; resolve_ssh_key_path' _ "$LIB" 2>&1)
	assert_eq "$home/.ssh/win/key.pem" "$out" 'path: relative backslash key normalized on Windows'

	# Windows-style DEV_SSH_KEY resolves through cygpath.
	local win_key="$TEST_ROOT/win resolve key.pem"
	: >"$win_key"
	out=$(HOME="$home" PATH="$bin:$ORIG_PATH" FAKE_UNAME_S=MINGW64_NT-10.0 FAKE_CYG_U_OUTPUT="$win_key" DEV_SSH_KEY='C:\Users\Test User\.ssh\id_ed25519' "$BASH_BIN" -c 'unset WSL_DISTRO_NAME WSL_INTEROP; source "$1"; resolve_ssh_key_path' _ "$LIB" 2>&1)
	assert_eq "$win_key" "$out" 'path: Windows DEV_SSH_KEY resolved via cygpath'
}

test_env_file_crlf_bom() {
	local file out
	file="$TEST_ROOT/dev.config"
	printf '\357\273\277DEV_DB_NAME="my db"\r\nexport DEV_SSH_HOST=jump.example.com\r\n' >"$file"
	out=$("$BASH_BIN" -c 'source "$1"; load_env_file "$2"; printf "%s|%s\n" "${DEV_DB_NAME:-}" "${DEV_SSH_HOST:-}"' _ "$LIB" "$file" 2>&1)
	assert_eq 'my db|jump.example.com' "$out" 'config: UTF-8 BOM and CRLF handled'
}

test_azure_token_crlf() {
	local bin state out rc content
	bin=$(new_bin az-fake)
	write_fake_az "$bin"
	state="$TEST_ROOT/azure-state"
	rm -rf "$state"
	out=$(PATH="$bin:$ORIG_PATH" \
		DEV_ENV_FILE="$TEST_ROOT/azure-no.config" \
		DEV_STATE_DIR="$state" \
		DEV_DB_NAME=browsershield \
		DEV_DB_USER= \
		DEV_DB_PASSWORD= \
		"$BASH_BIN" "$ROOT/scripts/dev/azure-db-env.sh" 2>&1)
	rc=$?
	assert_status 0 "$rc" 'Azure token: writes env with CRLF az output'
	if [[ -f $state/azure.env ]]; then
		content=$(cat "$state/azure.env")
		assert_contains 'BOILERPLATE_DATABASE__USER=dev@example.test' "$content" 'Azure token: Entra user decoded from JWT'
		assert_contains 'BOILERPLATE_DATABASE__PASSWORD=e30.eyJ1cG4iOiJkZXZAZXhhbXBsZS50ZXN0In0.sig' "$content" 'Azure token: access token written'
		assert_contains 'DEV_AZ_TOKEN_EXPIRES=4102444800' "$content" 'Azure token: expiry epoch parsed'
		if LC_ALL=C grep -q $'\r' "$state/azure.env"; then
			fail 'Azure token: generated env file has no CRLF'
		else
			pass 'Azure token: generated env file has no CRLF'
		fi
	else
		fail 'Azure token: generated env file exists'
	fi
}

# Tunnel helpers use T_* globals set by each tunnel test.
run_tunnel() {
	local bin=$1
	shift
	PATH="$bin:$ORIG_PATH" \
		HOME="$T_HOME" \
		DEV_ENV_FILE="$T_CONFIG" \
		DEV_SSH_HOST="$T_SSH_HOST" \
		DEV_SSH_USER="$T_SSH_USER" \
		DEV_SSH_KEY="$T_KEY" \
		DEV_DB_HOST="$T_DB_HOST" \
		DEV_DB_PORT="${T_DB_PORT:-5432}" \
		DEV_TUNNEL_PORT="$T_TUNNEL_PORT" \
		DEV_TUNNEL_BIND="${T_TUNNEL_BIND:-127.0.0.1}" \
		DEV_TUNNEL_SOCKET="$T_SOCKET" \
		DEV_TUNNEL_PIDFILE="${T_PIDFILE:-$T_SOCKET.pid}" \
		DEV_TUNNEL_LOG="${T_LOG:-$T_SOCKET.log}" \
		FAKE_SSH_LOG="$T_SSH_LOG" \
		FAKE_SSH_RUNNING="$T_RUNNING" \
		FAKE_SSH_CHECK_STATE="${T_SSH_CHECK_STATE:-}" \
		FAKE_SSH_BACKGROUND_FAIL="${T_SSH_BACKGROUND_FAIL:-0}" \
		FAKE_SSH_FAIL="${T_SSH_FAIL:-0}" \
		FAKE_SSH_NO_MUX="${T_SSH_NO_MUX:-0}" \
		FAKE_ICACLS_SDDL="${FAKE_ICACLS_SDDL:-}" \
		FAKE_ICACLS_LOG="${FAKE_ICACLS_LOG:-}" \
		FAKE_ICACLS_FAIL="${FAKE_ICACLS_FAIL:-0}" \
		FAKE_UNAME_S="${T_UNAME_S:-}" \
		FAKE_UNAME_R="${T_UNAME_R:-}" \
		"$BASH_BIN" "$TUNNEL" "$@" 2>&1
}

setup_tunnel_fixture() {
	local bin_name=$1
	T_BIN=$(new_bin "$bin_name")
	write_fake_ssh "$T_BIN"
	T_HOME="$TEST_ROOT/$bin_name-home"
	mkdir -p "$T_HOME"
	T_CONFIG="$TEST_ROOT/$bin_name-no-dev.config"
	T_SSH_HOST=jump.example.com
	T_SSH_USER=azureuser
	T_DB_HOST=db.example.com
	T_KEY="$TEST_ROOT/$bin_name-key.pem"
	: >"$T_KEY"
	chmod 600 "$T_KEY"
	T_SOCKET="$TEST_ROOT/$bin_name-tunnel.sock"
	T_SSH_LOG="$TEST_ROOT/$bin_name-ssh.log"
	T_RUNNING="$TEST_ROOT/$bin_name-running"
	: >"$T_SSH_LOG"
	rm -f "$T_RUNNING" "$T_SOCKET"
	T_SSH_FAIL=0
	T_SSH_NO_MUX=0
	T_SSH_CHECK_STATE=
	T_SSH_BACKGROUND_FAIL=0
	T_DB_PORT=5432
	T_TUNNEL_BIND=127.0.0.1
}

free_port() {
	if command -v python3 >/dev/null 2>&1; then
		python3 - <<'PY'
import socket
s = socket.socket()
s.bind(("127.0.0.1", 0))
print(s.getsockname()[1])
s.close()
PY
	else
		printf '%s\n' "$((40000 + RANDOM % 20000))"
	fi
}

test_tunnel_start_status_stop() {
	local out rc log
	setup_tunnel_fixture tunnel-basic
	T_TUNNEL_PORT=$(free_port)

	out=$(run_tunnel "$T_BIN" start)
	rc=$?
	assert_status 0 "$rc" 'tunnel: start succeeds with fake ssh'
	assert_contains "tunnel up" "$out" 'tunnel: start reports success'
	log=$(cat "$T_SSH_LOG")
	assert_contains "-N -f -M -S" "$log" 'tunnel: start uses ControlMaster'
	assert_contains "-i $T_KEY" "$log" 'tunnel: start passes selected key'
	assert_contains "-L 127.0.0.1:$T_TUNNEL_PORT:db.example.com:5432" "$log" 'tunnel: start forwards configured endpoint'
	assert_contains "azureuser@jump.example.com" "$log" 'tunnel: start targets configured jump host'

	out=$(run_tunnel "$T_BIN" status)
	rc=$?
	assert_status 0 "$rc" 'tunnel: status succeeds while running'
	assert_contains "tunnel: running" "$out" 'tunnel: status reports running'

	out=$(run_tunnel "$T_BIN" stop)
	rc=$?
	assert_status 0 "$rc" 'tunnel: stop succeeds while running'
	assert_contains "tunnel stopped" "$out" 'tunnel: stop reports success'
	if [[ -e $T_SOCKET ]]; then
		fail 'tunnel: stop removes control socket file'
	else
		pass 'tunnel: stop removes control socket file'
	fi

	out=$(run_tunnel "$T_BIN" status)
	rc=$?
	assert_status 1 "$rc" 'tunnel: status returns 1 when stopped'
	assert_contains "tunnel: stopped" "$out" 'tunnel: status reports stopped'
}

test_tunnel_start_idempotent() {
	local out rc log
	setup_tunnel_fixture tunnel-idempotent
	T_TUNNEL_PORT=$(free_port)
	: >"$T_RUNNING"
	: >"$T_SOCKET"

	out=$(run_tunnel "$T_BIN" start)
	rc=$?
	assert_status 0 "$rc" 'tunnel: start is idempotent when already running'
	assert_contains "tunnel already running" "$out" 'tunnel: idempotent start explains no-op'
	log=$(cat "$T_SSH_LOG")
	assert_not_contains "-N" "$log" 'tunnel: idempotent start does not launch a second ssh'
}

test_tunnel_start_failure() {
	local out rc
	setup_tunnel_fixture tunnel-fail
	T_TUNNEL_PORT=$(free_port)
	T_SSH_FAIL=1

	out=$(run_tunnel "$T_BIN" start)
	rc=$?
	assert_status 1 "$rc" 'tunnel: ssh startup failure is non-zero'
	assert_contains "ssh could not open the tunnel" "$out" 'tunnel: ssh failure is actionable'
	assert_contains "fake ssh: connection refused" "$out" 'tunnel: ssh stderr is preserved'
	if [[ -e $T_SOCKET ]]; then
		fail 'tunnel: failed start cleans up control socket'
	else
		pass 'tunnel: failed start cleans up control socket'
	fi
}

test_tunnel_bad_key_permissions() {
	local family out rc
	family=$("$BASH_BIN" -c 'source "$1"; dev_os_family' _ "$LIB" 2>&1)
	if [[ $family == windows ]]; then
		skip 'tunnel bad-key mode test skipped on Windows (uses ACLs)'
		return
	fi
	setup_tunnel_fixture tunnel-bad-key
	T_TUNNEL_PORT=$(free_port)
	chmod 644 "$T_KEY"

	out=$(run_tunnel "$T_BIN" start)
	rc=$?
	assert_status 1 "$rc" 'tunnel: permissive key mode blocks startup'
	assert_contains "mode '644'" "$out" 'tunnel: permissive key error names mode'
	assert_contains "chmod 600" "$out" 'tunnel: permissive key error gives fix'
	assert_not_contains "-N" "$(cat "$T_SSH_LOG")" 'tunnel: ssh is not launched with unsafe key'
}

test_windows_tunnel_pid_fallback() {
	local out rc log pid background_line
	if ! command -v python3 >/dev/null 2>&1; then
		skip 'Windows PID tunnel test needs python3 for the fake listener'
		return
	fi
	setup_tunnel_fixture tunnel-win-pid
	write_fake_uname "$T_BIN"
	write_fake_cygpath "$T_BIN"
	write_fake_icacls "$T_BIN"
	write_fake_whoami "$T_BIN"
	T_UNAME_S=MINGW64_NT-10.0
	T_UNAME_R=3.4.10
	T_SSH_NO_MUX=1
	T_TUNNEL_PORT=$(free_port)

	out=$(run_tunnel "$T_BIN" start)
	rc=$?
	assert_status 0 "$rc" 'Windows tunnel: falls back to background ssh when ControlMaster fails'
	assert_contains "tunnel up" "$out" 'Windows tunnel: fallback reports success'
	assert_contains "retrying with a background ssh process" "$out" 'Windows tunnel: fallback explains retry'
	assert_contains "fake ssh: ControlMaster sockets are not supported" "$out" 'Windows tunnel: ControlMaster error is preserved'

	log=$(cat "$T_SSH_LOG")
	assert_contains "-o BatchMode=yes" "$log" 'Windows tunnel: background ssh is non-interactive'
	background_line=$(grep -- 'BatchMode=yes' "$T_SSH_LOG" | head -n 1)
	assert_not_contains " -M " " $background_line " 'Windows tunnel: background ssh does not use ControlMaster'
	assert_not_contains " -S " " $background_line " 'Windows tunnel: background ssh does not use a control socket'
	assert_not_contains " -f " " $background_line " 'Windows tunnel: background ssh is not forked with -f'

	if [[ -f $T_SOCKET.pid ]]; then
		pass 'Windows tunnel: PID file written'
		pid=$(cat "$T_SOCKET.pid")
		if kill -0 "$pid" 2>/dev/null; then
			pass 'Windows tunnel: background ssh process is alive'
		else
			fail 'Windows tunnel: background ssh process is alive'
		fi
	else
		fail 'Windows tunnel: PID file written'
		pid=
	fi

	out=$(run_tunnel "$T_BIN" start)
	rc=$?
	assert_status 0 "$rc" 'Windows tunnel: start is idempotent with PID fallback'
	assert_contains "tunnel already running" "$out" 'Windows tunnel: idempotent start reports already running'

	out=$(run_tunnel "$T_BIN" status)
	rc=$?
	assert_status 0 "$rc" 'Windows tunnel: status sees PID fallback tunnel'
	assert_contains "tunnel: running" "$out" 'Windows tunnel: status reports running'

	out=$(run_tunnel "$T_BIN" stop)
	rc=$?
	assert_status 0 "$rc" 'Windows tunnel: stop kills PID fallback tunnel'
	assert_contains "tunnel stopped" "$out" 'Windows tunnel: stop reports success'
	if [[ -e $T_SOCKET.pid ]]; then
		fail 'Windows tunnel: stop removes PID file'
	else
		pass 'Windows tunnel: stop removes PID file'
	fi
	if [[ -n ${pid:-} ]] && kill -0 "$pid" 2>/dev/null; then
		kill "$pid" 2>/dev/null || true
		fail 'Windows tunnel: stop terminates background ssh process'
	else
		pass 'Windows tunnel: stop terminates background ssh process'
	fi

	out=$(run_tunnel "$T_BIN" status)
	rc=$?
	assert_status 1 "$rc" 'Windows tunnel: status returns 1 after PID fallback stop'

	# Both the ControlMaster attempt and the background fallback fail.
	T_SSH_FAIL=1
	T_SSH_NO_MUX=1
	: >"$T_SSH_LOG"
	out=$(run_tunnel "$T_BIN" start)
	rc=$?
	assert_status 1 "$rc" 'Windows tunnel: total startup failure is non-zero'
	assert_contains "ssh could not open the tunnel" "$out" 'Windows tunnel: failure is actionable'
	assert_contains "fake ssh: connection refused" "$out" 'Windows tunnel: fallback error output is preserved'
	if [[ -e $T_SOCKET.pid || -e $T_SOCKET ]]; then
		fail 'Windows tunnel: failed fallback cleans up state files'
	else
		pass 'Windows tunnel: failed fallback cleans up state files'
	fi
}

test_windows_tunnel_control_master_probe_retry() {
	local out rc log state
	setup_tunnel_fixture tunnel-win-probe
	write_fake_uname "$T_BIN"
	write_fake_cygpath "$T_BIN"
	write_fake_icacls "$T_BIN"
	write_fake_whoami "$T_BIN"
	T_UNAME_S=MINGW64_NT-10.0
	T_UNAME_R=3.4.10
	T_TUNNEL_PORT=$(free_port)
	state="$TEST_ROOT/win-probe-state"
	printf '2\n' >"$state"
	T_SSH_CHECK_STATE=$state

	out=$(run_tunnel "$T_BIN" start)
	rc=$?
	assert_status 0 "$rc" 'Windows tunnel: transient ControlMaster probe failure recovers'
	assert_contains "tunnel up" "$out" 'Windows tunnel: probe retry reports success'
	assert_not_contains "retrying without ControlMaster" "$out" 'Windows tunnel: probe retry does not fall back to background ssh'
	log=$(cat "$T_SSH_LOG")
	assert_contains "-N -f -M -S" "$log" 'Windows tunnel: probe retry ran ControlMaster once'
	assert_not_contains "BatchMode=yes" "$log" 'Windows tunnel: probe retry did not launch background ssh'
	assert_eq '0' "$(cat "$state")" 'Windows tunnel: probe retry consumed expected attempts'

	out=$(run_tunnel "$T_BIN" stop)
	rc=$?
	assert_status 0 "$rc" 'Windows tunnel: probe retry case stops cleanly'
}

test_windows_tunnel_probe_recovers_after_failed_fallback() {
	local out rc log state
	setup_tunnel_fixture tunnel-win-recover
	write_fake_uname "$T_BIN"
	write_fake_cygpath "$T_BIN"
	write_fake_icacls "$T_BIN"
	write_fake_whoami "$T_BIN"
	T_UNAME_S=MINGW64_NT-10.0
	T_UNAME_R=3.4.10
	T_TUNNEL_PORT=$(free_port)
	state="$TEST_ROOT/win-recover-state"
	printf '4\n' >"$state"
	T_SSH_CHECK_STATE=$state
	T_SSH_BACKGROUND_FAIL=1

	out=$(run_tunnel "$T_BIN" start)
	rc=$?
	assert_status 0 "$rc" 'Windows tunnel: mux becoming ready after failed fallback is not orphaned'
	assert_contains "retrying without ControlMaster" "$out" 'Windows tunnel: fallback was attempted after probe timeout'
	assert_contains "tunnel up" "$out" 'Windows tunnel: recovered ControlMaster is reported up'
	assert_not_contains "ssh could not open the tunnel" "$out" 'Windows tunnel: recovered ControlMaster is not treated as failure'
	if [[ -e $T_SOCKET ]]; then
		pass 'Windows tunnel: recovered ControlMaster keeps its socket'
	else
		fail 'Windows tunnel: recovered ControlMaster keeps its socket'
	fi
	log=$(cat "$T_SSH_LOG")
	assert_contains "fake ssh: bind: Address already in use" "$out" 'Windows tunnel: fallback port-busy error is preserved'
	assert_contains "BatchMode=yes" "$log" 'Windows tunnel: fallback ssh was attempted'

	out=$(run_tunnel "$T_BIN" stop)
	rc=$?
	assert_status 0 "$rc" 'Windows tunnel: recovered ControlMaster stops cleanly'
}

test_tunnel_port_in_use() {
	local ready port out rc
	if ! command -v python3 >/dev/null 2>&1; then
		skip 'tunnel port-in-use test needs python3'
		return
	fi
	setup_tunnel_fixture tunnel-port
	ready="$TEST_ROOT/tunnel-port.ready"
	rm -f "$ready"
	python3 - "$ready" <<'PY' &
import socket, sys, time
s = socket.socket()
s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
s.bind(("127.0.0.1", 0))
s.listen(1)
with open(sys.argv[1], "w", encoding="utf-8") as f:
    f.write(str(s.getsockname()[1]))
    f.flush()
time.sleep(30)
PY
	LISTENER_PID=$!
	for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
		[[ -s $ready ]] && break
		sleep 0.1
	done
	if [[ ! -s $ready ]]; then
		kill "$LISTENER_PID" 2>/dev/null || true
		wait "$LISTENER_PID" 2>/dev/null || true
		LISTENER_PID=
		skip 'tunnel port-in-use test: listener did not start'
		return
	fi
	port=$(cat "$ready")
	T_TUNNEL_PORT=$port

	out=$(run_tunnel "$T_BIN" start)
	rc=$?
	kill "$LISTENER_PID" 2>/dev/null || true
	wait "$LISTENER_PID" 2>/dev/null || true
	LISTENER_PID=
	assert_status 1 "$rc" 'tunnel: occupied port blocks startup'
	assert_contains "port $port is already in use" "$out" 'tunnel: occupied port error is actionable'
	assert_not_contains "-N" "$(cat "$T_SSH_LOG")" 'tunnel: ssh is not launched when port is busy'
}

test_dev_cli_help() {
	local out rc
	out=$("$BASH_BIN" "$DEV_SCRIPT" help 2>&1)
	rc=$?
	assert_status 0 "$rc" 'dev CLI: help exits 0'
	assert_contains "Usage: ./dev <command>" "$out" 'dev CLI: help output preserved'
	out=$("$BASH_BIN" "$DEV_SCRIPT" unknown-command 2>&1)
	rc=$?
	assert_status 1 "$rc" 'dev CLI: unknown command exits 1'
}

test_require_command() {
	local empty_dir out rc
	empty_dir=$(new_bin no-commands)
	out=$(PATH="$empty_dir" "$BASH_BIN" -c 'source "$1"; require_command definitely-not-a-command "custom missing dependency message"' _ "$LIB" 2>&1)
	rc=$?
	assert_status 1 "$rc" 'dependencies: missing command fails'
	assert_contains "custom missing dependency message" "$out" 'dependencies: missing command message is actionable'
}

test_os_detection
test_permission_detection_bsd
test_permission_detection_gnu
test_permission_detection_real
test_windows_acl_detection
test_wsl_windows_mount_uses_acl
test_path_handling
test_env_file_crlf_bom
test_azure_token_crlf
test_tunnel_start_status_stop
test_tunnel_start_idempotent
test_tunnel_start_failure
test_tunnel_bad_key_permissions
test_windows_tunnel_pid_fallback
test_windows_tunnel_control_master_probe_retry
test_windows_tunnel_probe_recovers_after_failed_fallback
test_tunnel_port_in_use
test_dev_cli_help
test_require_command

printf '\n%d passed, %d failed, %d skipped\n' "$PASS" "$FAIL" "$SKIP"
[[ $FAIL -eq 0 ]]
