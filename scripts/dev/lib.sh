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

# load_env_file <path>
# Exports KEY=VALUE lines from a .env file, skipping blanks and comments.
# Variables already set in the environment win, so
# `DEV_DB_NAME=other ./dev up` overrides dev.config.
load_env_file() {
	local file=$1 line key val
	[[ -f $file ]] || return 0
	while IFS= read -r line || [[ -n $line ]]; do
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
