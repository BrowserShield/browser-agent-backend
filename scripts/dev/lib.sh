#!/usr/bin/env bash
# Shared helpers for ./dev and scripts/dev/*.sh. Sourced, never executed.
#
# Must stay compatible with macOS's /bin/bash 3.2 (no associative arrays,
# no mapfile, no ${var,,}).

# Repo root: this file lives in <root>/scripts/dev/.
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# Config written by the developer from dev.config.example (gitignored; the
# legacy name .env.dev was renamed to dev.config).
DEV_ENV_FILE="${DEV_ENV_FILE:-$REPO_ROOT/dev.config}"
# Generated state: the token env file compose reads. Gitignored.
DEV_STATE_DIR="${DEV_STATE_DIR:-$REPO_ROOT/.dev}"
DEV_AZURE_ENV_FILE="$DEV_STATE_DIR/azure.env"

info() { printf '[dev] %s\n' "$*"; }
warn() { printf '[dev] warning: %s\n' "$*" >&2; }
die() { printf '[dev] error: %s\n' "$*" >&2; exit 1; }

require_command() {
	local name=$1 message=${2:-"$1 not found"}
	command -v "$name" >/dev/null 2>&1 || die "$message"
}

# dev_os_family — normalize uname values into a small platform family.
# Values: macos, linux, wsl, windows, bsd, unknown.
dev_os_family() {
	local sysname release
	sysname=$(uname -s 2>/dev/null) || sysname=unknown
	case $sysname in
	Darwin) printf 'macos\n' ;;
	Linux)
		release=$(uname -r 2>/dev/null || true)
		if [[ -n ${WSL_DISTRO_NAME:-} || -n ${WSL_INTEROP:-} || $release == *[Mm]icrosoft* || $release == *WSL* ]]; then
			printf 'wsl\n'
		else
			printf 'linux\n'
		fi
		;;
	MINGW* | MSYS* | CYGWIN* | Windows_NT) printf 'windows\n' ;;
	FreeBSD | OpenBSD | NetBSD | DragonFly) printf 'bsd\n' ;;
	*) printf 'unknown\n' ;;
	esac
}

# dev_shell_name — identify the shell running these scripts.
dev_shell_name() {
	if [[ -n ${BASH_VERSION:-} ]]; then
		case ${MSYSTEM:-${OSTYPE:-}} in
		MINGW* | MSYS* | msys* | cygwin* | win32*) printf 'git-bash\n' ;;
		*) printf 'bash\n' ;;
		esac
	elif [[ -n ${ZSH_VERSION:-} ]]; then
		printf 'zsh\n'
	elif [[ -n ${FISH_VERSION:-} ]]; then
		printf 'fish\n'
	else
		printf '%s\n' "${SHELL##*/}"
	fi
}

# dev_windows_path_to_posix <path> — convert C:\foo or C:/foo for the current
# Windows compatibility layer (Git Bash/MSYS uses /c/foo, WSL uses /mnt/c/foo).
dev_windows_path_to_posix() {
	local path=$1 family drive rest converted
	family=$(dev_os_family)
	case $path in
	[A-Za-z]:[\\/]*)
		if [[ $family == windows ]] && command -v cygpath >/dev/null 2>&1; then
			if converted=$(cygpath -u "$path" 2>/dev/null) && [[ -n $converted ]]; then
				printf '%s\n' "$converted"
				return 0
			fi
		fi
		if [[ $family == wsl ]] && command -v wslpath >/dev/null 2>&1; then
			if converted=$(wslpath -u "$path" 2>/dev/null) && [[ -n $converted ]]; then
				printf '%s\n' "$converted"
				return 0
			fi
		fi
		drive=${path%%:*}
		drive=$(printf '%s' "$drive" | tr '[:upper:]' '[:lower:]')
		rest=${path#*:}
		rest=${rest//\\//}
		case $family in
		windows) printf '/%s%s\n' "$drive" "$rest" ;;
		wsl) printf '/mnt/%s%s\n' "$drive" "$rest" ;;
		*) return 1 ;;
		esac
		;;
	*) printf '%s\n' "$path" ;;
	esac
}

# dev_to_windows_path <path> — convert a POSIX path for native Windows tools.
dev_to_windows_path() {
	local path=$1 family converted
	family=$(dev_os_family)
	if [[ $family == windows ]] && command -v cygpath >/dev/null 2>&1; then
		if converted=$(cygpath -w "$path" 2>/dev/null) && [[ -n $converted ]]; then
			printf '%s\n' "$converted"
			return 0
		fi
	fi
	if [[ $family == wsl ]] && command -v wslpath >/dev/null 2>&1; then
		if converted=$(wslpath -w "$path" 2>/dev/null) && [[ -n $converted ]]; then
			printf '%s\n' "$converted"
			return 0
		fi
	fi
	return 1
}

# dev_is_windows_mount_path <path> — true for WSL paths backed by Windows drives.
dev_is_windows_mount_path() {
	case $1 in
	/mnt/[A-Za-z]/*) return 0 ;;
	*) return 1 ;;
	esac
}

# _validate_windows_ssh_key_acl <key> — validate NTFS permissions with icacls.
# Windows has no meaningful Unix mode bits; icacls /save exposes the DACL as
# SDDL with SIDs, which is locale-independent and works from Bash on Git Bash
# and WSL. The temporary ACL file is removed before returning.
_validate_windows_ssh_key_acl() {
	local key=$1 family acldir='' aclfile win_key win_aclfile raw dacl maybe
	local icacls_bin candidate whoami_bin='' win_user='' current_sid='' current_sid_lc=''
	local aces ace ace_type trustee line principal rights principal_lc
	local win_user_lc unexpected='' allow_count=0 parsed_count=0

	family=$(dev_os_family)
	for candidate in icacls.exe icacls; do
		if command -v "$candidate" >/dev/null 2>&1; then
			icacls_bin=$(command -v "$candidate")
			break
		fi
	done
	[[ -n ${icacls_bin:-} ]] || die "cannot verify Windows ACL permissions for SSH key $key: icacls.exe not found on PATH (run from Git Bash, or from WSL with Windows interop enabled)"

	for candidate in whoami.exe whoami; do
		if command -v "$candidate" >/dev/null 2>&1; then
			whoami_bin=$(command -v "$candidate")
			break
		fi
	done
	if [[ -n $whoami_bin ]]; then
		current_sid=$("$whoami_bin" /user 2>/dev/null | tr -d '\r' |
			sed -n 's/.*\(S-1-[0-9][0-9-]*\).*/\1/p' | head -n 1)
		win_user=$("$whoami_bin" 2>/dev/null | tr -d '\r' | head -n 1)
	fi
	[[ -n $win_user ]] || win_user=${USERNAME:-${USER:-}}
	[[ -n $win_user ]] || die "cannot verify Windows ACL permissions for SSH key $key: cannot determine your Windows user name (whoami.exe not found and USERNAME unset)"
	if [[ -n $current_sid ]]; then
		current_sid_lc=$(printf '%s' "$current_sid" | tr '[:upper:]' '[:lower:]')
	fi
	win_user_lc=$(printf '%s' "$win_user" | tr '[:upper:]' '[:lower:]')

	win_key=$(dev_to_windows_path "$key") || die "cannot convert SSH key path '$key' to a Windows path for ACL validation — use Git Bash/WSL with cygpath/wslpath available"

	# Preferred path: icacls /save writes the DACL as SDDL containing SIDs, so
	# the check is independent of localized Windows account names.
	if [[ -n $current_sid ]]; then
		if [[ $family == wsl && $key == /mnt/* ]]; then
			# Prefer a temporary ACL file on the Windows-accessible drive beside
			# the key rather than in the Linux /tmp filesystem.
			acldir=$(mktemp -d "${key%/*}/.browsershield-acl.XXXXXX" 2>/dev/null || true)
		fi
		if [[ -z ${acldir:-} ]]; then
			acldir=$(mktemp -d "${TMPDIR:-/tmp}/browsershield-acl.XXXXXX" 2>/dev/null || true)
		fi
		if [[ -z ${acldir:-} ]]; then
			acldir=$(mktemp -d "/tmp/browsershield-acl.XXXXXX" 2>/dev/null) ||
				die "cannot create a temporary directory for Windows ACL validation of SSH key $key"
		fi
		aclfile="$acldir/acl.txt"
		if ! win_aclfile=$(dev_to_windows_path "$aclfile"); then
			rm -rf "$acldir"
			die "cannot convert temporary ACL path '$aclfile' to a Windows path — use Git Bash/WSL with cygpath/wslpath available"
		fi
		if "$icacls_bin" "$win_key" /save "$win_aclfile" >/dev/null 2>&1 && [[ -s $aclfile ]]; then
			# icacls /save writes UTF-16LE on Windows; skip a possible BOM and
			# strip NUL/CR bytes so the SDDL line is plain ASCII on every shell.
			raw=$(tail -c +3 <"$aclfile" 2>/dev/null | LC_ALL=C tr -d '\000' | tr -d '\r')
			rm -rf "$acldir"
			dacl=
			while IFS= read -r line; do
				case $line in
				D:*)
					maybe=${line#D:}
					maybe=${maybe%%(*}
					case $maybe in
					'' | *[!A-Z]*) ;;
					*)
						dacl=$line
						break
						;;
					esac
					;;
				esac
			done <<EOF
$raw
EOF
			if [[ -z $dacl ]]; then
				die "could not parse the Windows ACL for SSH key $key from icacls output — refusing to continue without verifying key security"
			fi
			aces=$(printf '%s\n' "$dacl" | tr '()' '\n\n')
			allow_count=0
			while IFS= read -r ace; do
				[[ $ace == *';'* ]] || continue
				ace_type=${ace%%;*}
				trustee=${ace##*;}
				case $ace_type in
				A)
					allow_count=$((allow_count + 1))
					# Allow only the current user and built-in
					# SYSTEM/Administrators (plus owner aliases). Both SIDs
					# and SDDL short names are accepted.
					case $trustee in
					"$current_sid" | S-1-5-18 | S-1-5-32-544 | S-1-3-0 | S-1-3-4 | SY | BA | CO | OW) ;;
					*) unexpected="${unexpected:+$unexpected; }$trustee" ;;
					esac
					;;
				D) ;;
				*) unexpected="${unexpected:+$unexpected; }ACE type $ace_type" ;;
				esac
			done <<EOF
$aces
EOF
			if (( allow_count == 0 )); then
				die "Windows ACL for SSH key $key has no allow access rules (unprotected DACL?) — refusing to continue without verifying key security"
			fi
			if [[ -n $unexpected ]]; then
				die "SSH key $key has Windows ACL permissions that are too open (unexpected principals: $unexpected) — restrict access to your user account only, e.g.: icacls \"$win_key\" /inheritance:r /grant:r \"$win_user:(R)\""
			fi
			return 0
		fi
		rm -rf "$acldir"
	fi

	# Fallback when /save is unavailable (or no SID could be read): parse the
	# normal icacls listing and compare principal names. Account names can
	# contain spaces (e.g. NT AUTHORITY\SYSTEM), so split on the :( before the
	# rights and strip the key path from the first line. Still fail-closed:
	# unparseable output or any unexpected principal is rejected.
	if ! raw=$("$icacls_bin" "$win_key" 2>/dev/null); then
		die "cannot read Windows ACL for SSH key $key with icacls — cannot determine your Windows user SID or permissions reliably; refusing to continue without verifying key security"
	fi
	raw=$(printf '%s\n' "$raw" | tr -d '\r')
	parsed_count=0
	allow_count=0
	while IFS= read -r line; do
		line=${line#"${line%%[![:space:]]*}"}
		[[ -n $line ]] || continue
		# The first icacls line starts with the file path; later lines only
		# name the principal. Strip the known path when present.
		if [[ $line == "$win_key "* ]]; then
			line=${line#"$win_key"}
			line=${line#"${line%%[![:space:]]*}"}
		fi
		[[ $line == *':('* ]] || continue
		principal=${line%%:\(*}
		rights=${line#"$principal"}
		[[ -n $principal && -n $rights ]] || continue
		parsed_count=$((parsed_count + 1))
		case $rights in
		*"(DENY)"*) continue ;;
		esac
		allow_count=$((allow_count + 1))
		principal_lc=$(printf '%s' "$principal" | tr '[:upper:]' '[:lower:]')
		if [[ -n $current_sid_lc && $principal_lc == "$current_sid_lc" ]]; then
			continue
		fi
		case $principal_lc in
		"$win_user_lc" | "nt authority\\system" | system | "builtin\\administrators" | administrators | "creator owner" | "creator owner rights" | "owner rights" | s-1-5-18 | s-1-5-32-544 | s-1-3-0 | s-1-3-4 | sy | ba | co | ow) ;;
		*)
			if [[ $win_user_lc != *\\* && $principal_lc == *"\\$win_user_lc" ]]; then
				:
			else
				unexpected="${unexpected:+$unexpected; }$principal"
			fi
			;;
		esac
	done <<EOF
$raw
EOF

	if (( parsed_count == 0 )); then
		die "could not parse the Windows ACL for SSH key $key from icacls output — refusing to continue without verifying key security"
	fi
	if (( allow_count == 0 )); then
		die "Windows ACL for SSH key $key has no allow access rules (unprotected DACL?) — refusing to continue without verifying key security"
	fi
	if [[ -n $unexpected ]]; then
		die "SSH key $key has Windows ACL permissions that are too open (unexpected principals: $unexpected) — restrict access to your user account only, e.g.: icacls \"$win_key\" /inheritance:r /grant:r \"$win_user:(R)\""
	fi
}

# validate_ssh_key_permissions <key> — refuse keys that are group/world
# accessible. Uses BSD stat on macOS/BSD, GNU stat on Linux/WSL, and NTFS ACLs
# via icacls on Windows (and WSL paths stored on a Windows drive). Never
# silently skips validation when a platform tool fails or returns odd output.
validate_ssh_key_permissions() {
	local key=$1 family raw
	family=$(dev_os_family)
	case $family in
	windows)
		_validate_windows_ssh_key_acl "$key"
		return 0
		;;
	wsl)
		if dev_is_windows_mount_path "$key"; then
			_validate_windows_ssh_key_acl "$key"
			return 0
		fi
		;;
	esac
	require_command stat "stat not found — cannot verify permissions for SSH key $key"
	case $family in
	macos | bsd)
		if ! raw=$(stat -f '%Lp' "$key" 2>/dev/null); then
			die "cannot determine permissions for SSH key $key (BSD stat failed) — refusing to continue without verifying key security"
		fi
		;;
	linux | wsl)
		if ! raw=$(stat -c '%a' "$key" 2>/dev/null); then
			die "cannot determine permissions for SSH key $key (GNU stat failed) — refusing to continue without verifying key security"
		fi
		;;
	*)
		die "cannot verify SSH key permissions on platform '$family' (shell: $(dev_shell_name)) — use Linux, macOS, WSL, or Windows Git Bash"
		;;
	esac
	case $raw in
	600 | 0600 | 400 | 0400) ;;
	*)
		if [[ -n $raw ]]; then
			die "SSH key $key has mode '$raw' — ssh will refuse it; run: chmod 600 \"$key\""
		fi
		die "could not parse permissions for SSH key $key (stat returned no mode) — refusing to continue without verifying key security"
		;;
	esac
}

# resolve_ssh_key_path — expand DEV_SSH_KEY (or an ~/.ssh default) to a usable path.
resolve_ssh_key_path() {
	local key=${DEV_SSH_KEY:-} candidate family converted
	family=$(dev_os_family)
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
	'~/'*) key="$HOME/${key#\~/}" ;;
	'~\'*) key="$HOME/${key#\~\\}"; key=${key//\\//} ;;
	[A-Za-z]:[\\/]*)
		converted=$(dev_windows_path_to_posix "$key") || die "cannot convert Windows SSH key path '$key' on platform '$family' — use a POSIX path or run under Git Bash/WSL with cygpath/wslpath available"
		key=$converted
		;;
	/*) ;;
	*)
		if [[ $family == windows || $family == wsl ]]; then
			key=${key//\\//}
		fi
		key="$HOME/.ssh/$key"
		;;
	esac
	[[ -f $key ]] || die "SSH key not found: $key — fix DEV_SSH_KEY in dev.config"
	printf '%s' "$key"
}

# load_env_file <path>
# Exports KEY=VALUE lines from a .env file, skipping blanks and comments.
# Variables already set in the environment win, so
# `DEV_DB_NAME=other ./dev up` overrides dev.config.
load_env_file() {
	local file=$1 line key val
	[[ -f $file ]] || return 0
	while IFS= read -r line || [[ -n $line ]]; do
		line=${line%$'\r'}
		line=${line#$'\xEF\xBB\xBF'}
		line=${line#"${line%%[![:space:]]*}"}
		[[ -z $line || $line == '#'* ]] && continue
		[[ $line == export[[:space:]]* ]] && line=${line#export}
		[[ $line == *=* ]] || continue
		key=${line%%=*}
		val=${line#*=}
		key=${key//[[:space:]]/}
		case $val in
		\"*\") val=${val#\"}; val=${val%\"} ;;
		\'*\') val=${val#\'}; val=${val%\'} ;;
		esac
		[[ -n ${!key:-} ]] || export "$key=$val"
	done <"$file"
}

# require_config NAME... — fail with one message listing every unset variable.
require_config() {
	local missing=() name
	for name in "$@"; do
		[[ -n ${!name:-} ]] || missing+=("$name")
	done
	if (( ${#missing[@]} > 0 )); then
		die "missing config: ${missing[*]} — copy dev.config.example to dev.config and fill it in"
	fi
}

# urlencode <string> — percent-encode for use in a postgres:// URL.
urlencode() {
	local s=$1 out= c i
	for (( i = 0; i < ${#s}; i++ )); do
		c=${s:i:1}
		case $c in
		[a-zA-Z0-9._~-]) out+=$c ;;
		*) printf -v c '%%%02X' "'$c"; out+=$c ;;
		esac
	done
	printf '%s' "$out"
}

# jwt_payload <jwt> — print the decoded (base64url) payload segment.
jwt_payload() {
	local p
	p=$(printf '%s' "$1" | cut -d. -f2 | tr '_-' '/+')
	case $(( ${#p} % 4 )) in
	2) p="$p==" ;;
	3) p="$p=" ;;
	esac
	# BSD base64 spells decode -D, GNU spells it -d.
	printf '%s' "$p" | base64 -D 2>/dev/null || printf '%s' "$p" | base64 -d 2>/dev/null
}

# jwt_claim <jwt> <claim>... — print the first claim present as a string.
jwt_claim() {
	local token=$1 claim payload value
	shift
	payload=$(jwt_payload "$token") || return 0
	for claim in "$@"; do
		value=$(printf '%s' "$payload" | sed -n "s/.*\"$claim\":[[:space:]]*\"\([^\"]*\)\".*/\1/p")
		if [[ -n $value ]]; then
			printf '%s' "$value"
			return 0
		fi
	done
}
