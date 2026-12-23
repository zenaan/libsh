#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 Zenaan Harkness <queries@freedbms.net>
# SPDX-License-Identifier: GPL-3.0-or-later OR LGPL-3.0-or-later OR MIT

# @file tests/test_libsh-env.bash
# @brief Unit and integration tests for bin/libsh-env.

set -euo pipefail

_self="${BASH_SOURCE[0]}"
[[ -L "$_self" ]] && _self="$(readlink -f -- "$_self")"
[[ "$_self" != */* ]] && _self="./$_self"
REPO_ROOT="$(cd "${_self%/*}/.." && pwd -P)"
LIBSH_ENV_SCRIPT="$REPO_ROOT/bin/libsh-env"
unset _self

if [[ ! -r "$LIBSH_ENV_SCRIPT" ]]; then
	printf 'FATAL: cannot locate %s\n' "$LIBSH_ENV_SCRIPT" >&2
	exit 1
fi

EXPECTED_LIBSH_ENV_VERSION="0.6.6"

PASS_COUNT=0
FAIL_COUNT=0

pass() {
	((PASS_COUNT += 1))
	printf '  [PASS]: %s\n' "$1"
}

fail() {
	((FAIL_COUNT += 1))
	printf '  [FAIL]: %s\n' "$1" >&2
}

assert_eq() {
	local actual="$1" expected="$2" label="$3"
	if [[ "$actual" == "$expected" ]]; then
		pass "$label"
	else
		fail "$label (expected '$expected', got '$actual')"
	fi
}

# Helper: create a minimal valid LibSH tree (libsh.bash + lib/)
make_mock_libsh() {
	local root="$1" ver="${2:-0.0.1-test}"
	mkdir -p "$root/lib"
	cat >"$root/libsh.bash" <<EOF
export LIBSH_HOME="$root"
: "\${LIBSH_PATH:="$root/lib"}"
export LIBSH_PATH
export LIBSH_VERSION="$ver"
export _LIBSH_CORE_LOADED=1
EOF
}

TMP_SANDBOX="$(mktemp -d)"
cleanup() {
	[[ -n "${TMP_SANDBOX:-}" && -d "$TMP_SANDBOX" ]] && rm -rf -- "$TMP_SANDBOX"
}
trap cleanup EXIT

FAKE_HOME="$TMP_SANDBOX/home"
LOCAL_TREE="$FAKE_HOME/.local/share/libsh"
CUSTOM_TREE="$TMP_SANDBOX/custom-libsh"

mkdir -p "$FAKE_HOME" "$CUSTOM_TREE/sub/deep/dir"
make_mock_libsh "$LOCAL_TREE" "9.9.1-local"
mkdir -p "$LOCAL_TREE/lib/core"
make_mock_libsh "$CUSTOM_TREE" "9.9.2-custom"

# Run a snippet from stdin in a clean subshell with libsh-env sourced.
# Usage: run_env_subshell <fake_home> <work_dir> [arg1 arg2 ...] <<'EOF'
run_env_subshell() {
	local home_dir="$1"
	local cwd_dir="$2"
	shift 2

	{
		cat <<-'PRELUDE'
		set -euo pipefail
		unset CDPATH
		cd "$WORK_DIR" >/dev/null
		# shellcheck source=/dev/null
		. "$LIBSH_ENV_SCRIPT"
		PRELUDE
		cat
	} | env -i \
		HOME="$home_dir" \
		PATH="/usr/local/bin:/usr/bin:/bin" \
		LIBSH_ENV_SCRIPT="$LIBSH_ENV_SCRIPT" \
		WORK_DIR="$cwd_dir" \
		bash --noprofile --norc -s -- "$@"
}

# ---------------------------------------------------------------------------
# 1. Parent-directory walk for `dir` in a custom directory
# ---------------------------------------------------------------------------
out="$(run_env_subshell "$FAKE_HOME" "$CUSTOM_TREE/sub/deep/dir" <<'EOF'
	libsh-env load -q dir
	printf "%s|%s" "${LIBSH_MODE:-}" "${LIBSH_HOME:-}"
EOF
)"
assert_eq "$out" "dir|$CUSTOM_TREE" "1. load dir walks up to LibSH root and sets LIBSH_MODE=dir"

# ---------------------------------------------------------------------------
# 2. `.` walks up to LibSH root and pins LIBSH_MODE to canonical path
# ---------------------------------------------------------------------------
out="$(run_env_subshell "$FAKE_HOME" "$CUSTOM_TREE/sub" <<'EOF'
	libsh-env load -q .
	printf "%s|%s" "${LIBSH_MODE:-}" "${LIBSH_HOME:-}"
EOF
)"
assert_eq "$out" "$CUSTOM_TREE|$CUSTOM_TREE" "2. load . walks up to LibSH root and pins canonical LIBSH_MODE"

# ---------------------------------------------------------------------------
# 3. `dir` inside `~/.local/share/libsh` subdir normalizes to `local`
# ---------------------------------------------------------------------------
out="$(run_env_subshell "$FAKE_HOME" "$LOCAL_TREE/lib/core" <<'EOF'
	libsh-env load -q dir
	printf "%s|%s" "${LIBSH_MODE:-}" "${LIBSH_HOME:-}"
EOF
)"
assert_eq "$out" "local|$LOCAL_TREE" "3. load dir inside local subdir normalizes LIBSH_MODE=local"

# ---------------------------------------------------------------------------
# 4. `dir` inside a Git repo subdir normalizes to `dev`, while `.` pins canonical path
# ---------------------------------------------------------------------------
GIT_TREE="$TMP_SANDBOX/git-libsh"
make_mock_libsh "$GIT_TREE" "9.9.3-git"
mkdir -p "$GIT_TREE/sub/dir"
git -C "$GIT_TREE" init -q

out="$(run_env_subshell "$FAKE_HOME" "$GIT_TREE/sub/dir" <<'EOF'
	libsh-env load -q dir
	printf "%s|%s" "${LIBSH_MODE:-}" "${LIBSH_HOME:-}"
EOF
)"
assert_eq "$out" "dev|$GIT_TREE" "4a. load dir inside git repo subdir normalizes LIBSH_MODE=dev"

out="$(run_env_subshell "$FAKE_HOME" "$GIT_TREE/sub/dir" <<'EOF'
	libsh-env load -q .
	printf "%s|%s" "${LIBSH_MODE:-}" "${LIBSH_HOME:-}"
EOF
)"
assert_eq "$out" "$GIT_TREE|$GIT_TREE" "4b. load . inside git repo subdir pins canonical LIBSH_MODE"

# ---------------------------------------------------------------------------
# 5. False-positive rejection (`libsh.bash` without `lib/` directory)
# ---------------------------------------------------------------------------
BOGUS_TREE="$TMP_SANDBOX/bogus-libsh"
mkdir -p "$BOGUS_TREE/nested"
printf '# dummy\n' > "$BOGUS_TREE/libsh.bash"

if run_env_subshell "$FAKE_HOME" "$BOGUS_TREE/nested" <<'EOF' >/dev/null 2>&1
	libsh-env load -q dir
EOF
then
	printf '  [FAIL]: 5. load dir should fail when lib/ directory is missing\n' >&2
	((FAIL_COUNT += 1))
else
	printf '  [PASS]: 5. load dir rejects directory missing lib/\n'
	((PASS_COUNT += 1))
fi

# ---------------------------------------------------------------------------
# 6. Relative custom path canonicalization
# ---------------------------------------------------------------------------
REL_CALLER="$TMP_SANDBOX/a/b"
mkdir -p "$REL_CALLER"

out="$(run_env_subshell "$FAKE_HOME" "$REL_CALLER" <<'EOF'
	libsh-env load -q ../../custom-libsh/
	printf "%s|%s" "${LIBSH_MODE:-}" "${LIBSH_HOME:-}"
EOF
)"
assert_eq "$out" "$CUSTOM_TREE|$CUSTOM_TREE" "6. relative custom path canonicalizes LIBSH_MODE"

# ---------------------------------------------------------------------------
# 7. Symlink custom path canonicalization
# ---------------------------------------------------------------------------
SYMLINK_TREE="$TMP_SANDBOX/symlink-libsh"
ln -s "$CUSTOM_TREE" "$SYMLINK_TREE"

out="$(run_env_subshell "$FAKE_HOME" "$FAKE_HOME" "$SYMLINK_TREE" <<'EOF'
	libsh-env load -q "$1"
	printf "%s|%s" "${LIBSH_MODE:-}" "${LIBSH_HOME:-}"
EOF
)"
assert_eq "$out" "$CUSTOM_TREE|$CUSTOM_TREE" "7. symlink custom path canonicalizes LIBSH_MODE"

# ---------------------------------------------------------------------------
# 8. Switching modes sets `LIBSH_DIRTY=1`
# ---------------------------------------------------------------------------
out="$(run_env_subshell "$FAKE_HOME" "$CUSTOM_TREE/sub" <<'EOF'
	libsh-env load -q dir >/dev/null
	libsh-env load -q local >/dev/null 2>&1
	printf "%s|%s|%s" "${LIBSH_MODE:-}" "${LIBSH_HOME:-}" "${LIBSH_DIRTY:-0}"
EOF
)"
assert_eq "$out" "local|$LOCAL_TREE|1" "8. switching from dir to local sets LIBSH_DIRTY=1"

# ---------------------------------------------------------------------------
# 9. Lifecycle hooks (`libsh_env_post_load` / `libsh_env_post_unload`)
# ---------------------------------------------------------------------------
out="$(run_env_subshell "$FAKE_HOME" "$CUSTOM_TREE/sub" <<'EOF'
	HOOK_EVENTS=()
	CUSTOM_VAR=""

	libsh_env_pre_load() {
		HOOK_EVENTS+=("pre:$1:$2")
		export LIBSH_PATH="/pre/$1:$2/lib"
	}

	libsh_env_post_load() {
		HOOK_EVENTS+=("load:$1:$2")
		export LIBSH_PATH="/extra/$1:$LIBSH_PATH"
		CUSTOM_VAR="active-$1"
	}

	libsh_env_post_unload() {
		HOOK_EVENTS+=("unload:$1")
		CUSTOM_VAR=""
	}

	libsh-env load -q none >/dev/null 2>&1
	libsh-env load -q dir >/dev/null 2>&1
	path_after_dir="$LIBSH_PATH"
	var_after_dir="$CUSTOM_VAR"

	libsh-env load -q local >/dev/null 2>&1
	path_after_local="$LIBSH_PATH"

	libsh-env unload >/dev/null 2>&1

	IFS=,
	printf "%s|%s|%s|%s|%s" \
		"${HOOK_EVENTS[*]}" \
		"$path_after_dir" \
		"$var_after_dir" \
		"$path_after_local" \
		"${CUSTOM_VAR:-empty}"
EOF
)"
assert_eq "$out" \
	"pre:dir:$CUSTOM_TREE,load:dir:$CUSTOM_TREE,unload:dir,pre:local:$LOCAL_TREE,load:local:$LOCAL_TREE,unload:local|/extra/dir:/pre/dir:$CUSTOM_TREE/lib|active-dir|/extra/local:/pre/local:$LOCAL_TREE/lib|empty" \
	"9. lifecycle hooks fire in order with expected mode/path arguments"

# ---------------------------------------------------------------------------
# 10. In-place self-upgrade when target tree ships newer `LIBSH_ENV_VERSION`
# ---------------------------------------------------------------------------
UPGRADE_TREE="$TMP_SANDBOX/upgrade-libsh"
make_mock_libsh "$UPGRADE_TREE" "9.9.4-up"
mkdir -p "$UPGRADE_TREE/bin" "$UPGRADE_TREE/sub"

# Clone the real libsh-env into the target tree with a bumped version and marker
sed 's/^LIBSH_ENV_VERSION="[^"]*"/LIBSH_ENV_VERSION="99.0.0"/' \
	"$LIBSH_ENV_SCRIPT" > "$UPGRADE_TREE/bin/libsh-env"
chmod +x "$UPGRADE_TREE/bin/libsh-env"

out="$(run_env_subshell "$FAKE_HOME" "$UPGRADE_TREE/sub" 2>&1 <<'EOF'
	libsh-env load -q dir
	printf "%s|%s|%s|%s" \
		"${LIBSH_ENV_VERSION:-}" \
		"${LIBSH_MODE:-}" \
		"${LIBSH_HOME:-}" \
		"${LIBSH_DIRTY:-0}"
EOF
)"
assert_eq "$out" "INFO:  libsh-env: upgrading in-place (libsh-env ${EXPECTED_LIBSH_ENV_VERSION} -> 99.0.0) from $UPGRADE_TREE/bin/libsh-env
99.0.0|dir|$UPGRADE_TREE|0" \
	"10. load upgrades libsh-env in-place with labeled version message when target is newer"

# ---------------------------------------------------------------------------
# 11. `load` confirmation output (`-q`/`--quiet`), `status` version, and `env` format
# ---------------------------------------------------------------------------
out="$(run_env_subshell "$FAKE_HOME" "$CUSTOM_TREE/sub" <<'EOF'
	err_default="$(libsh-env load 2>&1 >/dev/null || true)"
	err_short_q="$(libsh-env load -q dir 2>&1 >/dev/null)"
	err_long_q="$(libsh-env load --quiet dir 2>&1 >/dev/null)"
	printf "%s|%s|%s" "$err_default" "$err_short_q" "$err_long_q"
EOF
)"
assert_eq "$out" \
	"INFO:  libsh-env: loaded mode \"auto\" (LibSH 9.9.1-local) from $LOCAL_TREE||" \
	"11a. load prints loaded-mode INFO on stderr by default and is silent with -q / --quiet"

# 11b. `status` displays `libsh-env` version without exporting `LIBSH_ENV_VERSION`, and `env` prints one var per line
out="$(run_env_subshell "$FAKE_HOME" "$CUSTOM_TREE/sub" <<'EOF'
	libsh-env -q dir
	status_ver="$(libsh-env status | sed -n 's/^libsh-env:[[:space:]]*//p')"
	exported_ver="$(env | grep '^LIBSH_ENV_VERSION=' || true)"
	env_lines="$(libsh-env env | wc -l | tr -d ' ')"
	printf "%s|%s|%s" "$status_ver" "${exported_ver:-none}" "$env_lines"
EOF
)"
assert_eq "$out" "${EXPECTED_LIBSH_ENV_VERSION}|none|4" \
	"11b. status reports libsh-env version unexported and env outputs 4 separate lines"

# 11c. Switching between two LibSH versions prints `old -> new` in loaded-mode INFO
out="$(run_env_subshell "$FAKE_HOME" "$CUSTOM_TREE/sub" <<'EOF'
	libsh-env load -q dir
	libsh-env load local 2>&1 >/dev/null
EOF
)"
assert_eq "${out##*$'\n'}" \
	"INFO:  libsh-env: loaded mode \"local\" (LibSH 9.9.2-custom -> 9.9.1-local) from $LOCAL_TREE" \
	"11c. load prints old -> new LIBSH_VERSION when switching across different versions"

# ---------------------------------------------------------------------------
# 12. Directories starting with `-` resolve cleanly without `cd --`
# ---------------------------------------------------------------------------
DASH_TREE="$TMP_SANDBOX/-dash-libsh"
make_mock_libsh "$DASH_TREE" "9.9.5-dash"
mkdir -p "$DASH_TREE/sub"

# 12a. Walking up via `dir` from inside a leading-dash tree
out="$(run_env_subshell "$FAKE_HOME" "$DASH_TREE/sub" <<'EOF'
	libsh-env load -q dir
	printf "%s|%s" "${LIBSH_MODE:-}" "${LIBSH_HOME:-}"
EOF
)"
assert_eq "$out" "dir|$DASH_TREE" "12a. load dir handles parent directory starting with '-'"

# 12b. Relative custom path starting with `-`
out="$(run_env_subshell "$FAKE_HOME" "$TMP_SANDBOX" <<'EOF'
	libsh-env load -q -dash-libsh
	printf "%s|%s" "${LIBSH_MODE:-}" "${LIBSH_HOME:-}"
EOF
)"
assert_eq "$out" "$DASH_TREE|$DASH_TREE" "12b. custom path starting with '-' canonicalizes cleanly"

# ---------------------------------------------------------------------------
# 13. `libsh-env init`, XDG state persistence, and `LIBSH_MODE` env overrides
# ---------------------------------------------------------------------------
STATE_HOME="$TMP_SANDBOX/state-home"
mkdir -p "$STATE_HOME/.local/share"
ln -s "$LOCAL_TREE" "$STATE_HOME/.local/share/libsh"
STATE_FILE="$STATE_HOME/.local/state/libsh/mode"

# 13a. Fresh `init` (no env, no state file) defaults to `auto` -> `local`
out="$(run_env_subshell "$STATE_HOME" "$STATE_HOME" <<'EOF'
	libsh-env init
	printf "%s|%s|%s" "${LIBSH_MODE:-}" "${LIBSH_HOME:-}" "${LIBSH_DIRTY:-0}"
EOF
)"
assert_eq "$out" "auto|$LOCAL_TREE|0" "13a. fresh libsh-env init defaults to auto"

# 13b. `load dir` persists to XDG state and restores in a fresh D-Bus tab (no LIBSH_MODE in env)
run_env_subshell "$STATE_HOME" "$CUSTOM_TREE/sub" <<'EOF'
	libsh-env load -q dir
EOF
assert_eq "$(cat "$STATE_FILE")" "dir" "13b-1. load dir writes mode to XDG state file"

out="$(run_env_subshell "$STATE_HOME" "$CUSTOM_TREE/sub" <<'EOF'
	libsh-env init
	printf "%s|%s|%s" "${LIBSH_MODE:-}" "${LIBSH_HOME:-}" "${LIBSH_DIRTY:-0}"
EOF
)"
assert_eq "$out" "dir|$CUSTOM_TREE|0" "13b-2. fresh tab with unset LIBSH_MODE restores saved dir state"

# 13c. `cleanshell`-style LIBSH_MODE=none env override does not clobber saved state
out="$(LIBSH_MODE=none run_env_subshell "$STATE_HOME" "$CUSTOM_TREE/sub" <<'EOF'
	export LIBSH_MODE="none"
	libsh-env init -q
	printf "%s|%s|%s" "${LIBSH_MODE:-}" "${LIBSH_HOME:-<unset>}" "${LIBSH_DIRTY:-0}"
EOF
)"
assert_eq "$out" "none|<unset>|0" "13c-1. LIBSH_MODE=none env override skips loading LibSH"
assert_eq "$(cat "$STATE_FILE")" "dir" "13c-2. LIBSH_MODE=none env override preserves saved XDG state"

status_override="$(LIBSH_MODE=none run_env_subshell "$STATE_HOME" "$CUSTOM_TREE/sub" <<'EOF'
	export LIBSH_MODE="none"
	libsh-env init -q
	libsh-env status
EOF
)"
assert_eq "$(printf '%s\n' "$status_override" | sed -n 's/^LIBSH_MODE:[[:space:]]*//p')" \
	"none (persisted: dir)" \
	"13c-3. status displays persisted XDG state when LIBSH_MODE env overrides it"

# 13d. `libsh-env none` persists `none` so subsequent D-Bus tabs start clean with no warnings via `init -q`
err_none="$(run_env_subshell "$STATE_HOME" "$CUSTOM_TREE/sub" 2>&1 >/dev/null <<'EOF'
	libsh-env none
EOF
)"
assert_eq "$err_none" "" "13d-1. libsh-env none in clean shell emits no warning"
assert_eq "$(cat "$STATE_FILE")" "none" "13d-2. libsh-env none writes none to XDG state file"

out="$(run_env_subshell "$STATE_HOME" "$CUSTOM_TREE/sub" 2>&1 <<'EOF'
	libsh-env init -q
	printf "%s|%s|%s" "${LIBSH_MODE:-}" "${LIBSH_HOME:-<unset>}" "${LIBSH_DIRTY:-0}"
EOF
)"
assert_eq "$out" "none|<unset>|0" "13d-3. fresh tab after libsh-env none starts clean and silent via init -q"

# 13e. `libsh-env init <default_mode>` uses preferred default when no env or state file exists
FRESH_INIT_HOME="$TMP_SANDBOX/fresh-init-home"
mkdir -p "$FRESH_INIT_HOME/.local/share"
ln -s "$LOCAL_TREE" "$FRESH_INIT_HOME/.local/share/libsh"

out="$(run_env_subshell "$FRESH_INIT_HOME" "$GIT_TREE/sub/dir" <<'EOF'
	libsh-env init local
	printf "%s|%s" "${LIBSH_MODE:-}" "${LIBSH_HOME:-}"
EOF
)"
assert_eq "$out" "local|$LOCAL_TREE" \
	"13e. fresh libsh-env init <default> uses preferred default over auto"

# 13f. Persisted XDG state overrides `init <default_mode>`
out="$(run_env_subshell "$FRESH_INIT_HOME" "$GIT_TREE/sub/dir" <<'EOF'
	libsh-env load -q dev >/dev/null 2>&1
	unset LIBSH_MODE LIBSH_HOME LIBSH_PATH _LIBSH_CORE_LOADED
	libsh-env init local
	printf "%s|%s" "${LIBSH_MODE:-}" "${LIBSH_HOME:-}"
EOF
)"
assert_eq "$out" "dev|$GIT_TREE" \
	"13f. saved XDG state takes precedence over init <default_mode>"

# 13g. `libsh-env init none` starts clean without writing state file
NONE_INIT_HOME="$TMP_SANDBOX/none-init-home"
mkdir -p "$NONE_INIT_HOME"
out="$(run_env_subshell "$NONE_INIT_HOME" "$CUSTOM_TREE" <<'EOF'
	libsh-env init -q none
	printf "%s|%s|%s" "${LIBSH_MODE:-}" "${LIBSH_HOME:-<unset>}" "$([[ -e "$HOME/.local/state/libsh/mode" ]] && echo exists || echo missing)"
EOF
)"
assert_eq "$out" "none|<unset>|missing" \
	"13g. libsh-env init none starts clean without persisting state"

# 13h. Interactive `libsh-env init` (without -q) prints INFO hint when mode is `none`
err_init_none="$(run_env_subshell "$STATE_HOME" "$CUSTOM_TREE/sub" 2>&1 >/dev/null <<'EOF'
	libsh-env init
EOF
)"
assert_eq "$err_init_none" \
	"INFO:  libsh-env: mode is \"none\" (run 'libsh-env [load] <mode>' to load LibSH)" \
	"13h. interactive libsh-env init without -q prints INFO hint when mode is none"

# ---------------------------------------------------------------------------
# 14. Top-level shorthand `libsh-env <mode|.|dir>` (without explicit `load`)
# ---------------------------------------------------------------------------
# 14a. `libsh-env .` walks up and pins LIBSH_MODE to canonical path
out="$(run_env_subshell "$FAKE_HOME" "$CUSTOM_TREE/sub" <<'EOF'
	libsh-env . >/dev/null 2>&1
	printf "%s|%s" "${LIBSH_MODE:-}" "${LIBSH_HOME:-}"
EOF
)"
assert_eq "$out" "$CUSTOM_TREE|$CUSTOM_TREE" "14a-1. top-level 'libsh-env .' pins canonical LibSH root"

# 14a2. FHS prefix directories (<prefix>/share/libsh and <prefix>/libsh) resolve to canonical root
PREFIX_USR="$TMP_SANDBOX/prefix-usr"
PREFIX_OPT="$TMP_SANDBOX/prefix-opt"
make_mock_libsh "$PREFIX_USR/share/libsh" "9.9.9-usr"
make_mock_libsh "$PREFIX_OPT/libsh" "9.9.9-opt"

out="$(run_env_subshell "$FAKE_HOME" "$FAKE_HOME" "$PREFIX_USR" <<'EOF'
	libsh-env -q "$1"
	printf "%s|%s" "${LIBSH_MODE:-}" "${LIBSH_HOME:-}"
EOF
)"
assert_eq "$out" "$PREFIX_USR/share/libsh|$PREFIX_USR/share/libsh" \
	"14a-2. prefix path resolves <prefix>/share/libsh to canonical LIBSH_MODE"

out="$(run_env_subshell "$FAKE_HOME" "$FAKE_HOME" "$PREFIX_OPT" <<'EOF'
	libsh-env -q "$1"
	printf "%s|%s" "${LIBSH_MODE:-}" "${LIBSH_HOME:-}"
EOF
)"
assert_eq "$out" "$PREFIX_OPT/libsh|$PREFIX_OPT/libsh" \
	"14a-3. prefix path resolves <prefix>/libsh to canonical LIBSH_MODE"

# 14b. `libsh-env dev` inside Git repo loads dev mode
out="$(run_env_subshell "$FAKE_HOME" "$GIT_TREE/sub/dir" <<'EOF'
	libsh-env dev >/dev/null 2>&1
	printf "%s|%s" "${LIBSH_MODE:-}" "${LIBSH_HOME:-}"
EOF
)"
assert_eq "$out" "dev|$GIT_TREE" "14b. top-level 'libsh-env dev' loads dev mode"

# 14c. `libsh-env -q <relative_dir>` loads and canonicalizes custom path
out="$(run_env_subshell "$FAKE_HOME" "$REL_CALLER" <<'EOF'
	libsh-env -q ../../custom-libsh/
	printf "%s|%s" "${LIBSH_MODE:-}" "${LIBSH_HOME:-}"
EOF
)"
assert_eq "$out" "$CUSTOM_TREE|$CUSTOM_TREE" "14c. top-level 'libsh-env -q <dir>' canonicalizes custom path"

# 14d. Unknown non-directory command fails with FATAL diagnostic
err_bad=""
if err_bad="$(run_env_subshell "$FAKE_HOME" "$FAKE_HOME" 2>&1 >/dev/null <<'EOF'
	libsh-env bogus-subcmd
EOF
)"; then
	printf '  [FAIL]: 14d. unknown subcommand should exit non-zero\n' >&2
	((FAIL_COUNT += 1))
else
	case "$err_bad" in
		*"FATAL: libsh-env: unknown command or target \"bogus-subcmd\""*)
			printf '  [PASS]: 14d. unknown non-directory subcommand exits non-zero with FATAL\n'
			((PASS_COUNT += 1))
			;;
		*)
			printf '  [FAIL]: 14d. unexpected stderr for unknown subcommand: %s\n' "$err_bad" >&2
			((FAIL_COUNT += 1))
			;;
	esac
fi

# 14e. `libsh-env load help` prints usage and exits 0
err_load_help="$(run_env_subshell "$FAKE_HOME" "$FAKE_HOME" 2>&1 >/dev/null <<'EOF'
	libsh-env load help
EOF
)"
case "$err_load_help" in
	*"Usage:"*"libsh-env [load]"*)
		printf '  [PASS]: 14e. libsh-env load help prints usage and exits 0\n'
		((PASS_COUNT += 1))
		;;
	*)
		printf '  [FAIL]: 14e. libsh-env load help did not print expected usage: %s\n' "$err_load_help" >&2
		((FAIL_COUNT += 1))
		;;
esac

# 14f. `help` after a mode (`libsh-env load dev help` and `libsh-env dev help`) prints usage without loading
out="$(run_env_subshell "$FAKE_HOME" "$GIT_TREE" 2>&1 <<'EOF'
	libsh-env load dev help
	libsh-env dev help
	printf "HOME=%s" "${LIBSH_HOME:-<unset>}"
EOF
)"
case "$out" in
	*"Usage:"*"Usage:"*"HOME=<unset>"*)
		printf '  [PASS]: 14f. help after mode prints usage without loading LibSH\n'
		((PASS_COUNT += 1))
		;;
	*)
		printf '  [FAIL]: 14f. help after mode behaved unexpectedly: %s\n' "$out" >&2
		((FAIL_COUNT += 1))
		;;
esac

# ---------------------------------------------------------------------------
# 15. `etc/libsh.bashrc` self-discovery across raw repo, FHS prefix, and PATH
# ---------------------------------------------------------------------------
LIBSH_BASHRC="$REPO_ROOT/etc/libsh.bashrc"

run_bashrc_subshell() {
	local home_dir="$1"
	local cwd_dir="$2"
	local bashrc_file="$3"
	local extra_path="${4:-}"

	{
		cat <<-'PRELUDE'
		set -euo pipefail
		unset CDPATH
		cd "$WORK_DIR" >/dev/null
		PRELUDE
		cat
	} | env -i \
		HOME="$home_dir" \
		PATH="${extra_path:+$extra_path:}/usr/local/bin:/usr/bin:/bin" \
		BASHRC_FILE="$bashrc_file" \
		WORK_DIR="$cwd_dir" \
		bash --noprofile --norc -s
}

# 15a. Raw repo / tarball layout (<root>/etc/libsh.bashrc -> <root>/bin/libsh-env)
RAW_HOME="$TMP_SANDBOX/raw-home"
mkdir -p "$RAW_HOME/.local/share"
ln -s "$LOCAL_TREE" "$RAW_HOME/.local/share/libsh"

RAW_REPO="$TMP_SANDBOX/raw-repo"
make_mock_libsh "$RAW_REPO" "9.9.6-raw"
mkdir -p "$RAW_REPO/bin" "$RAW_REPO/etc" "$RAW_REPO/sub"
cp "$LIBSH_ENV_SCRIPT" "$RAW_REPO/bin/libsh-env"
cp "$LIBSH_BASHRC" "$RAW_REPO/etc/libsh.bashrc"

out="$(run_bashrc_subshell "$RAW_HOME" "$RAW_REPO/sub" "$RAW_REPO/etc/libsh.bashrc" <<'EOF'
	libsh_env_post_load() { export LIBSH_PATH="/raw-hook:$LIBSH_PATH"; }
	# shellcheck source=/dev/null
	. "$BASHRC_FILE"
	printf "%s|%s|%s" "${LIBSH_MODE:-}" "${LIBSH_HOME:-}" "${LIBSH_PATH:-}"
EOF
)"
assert_eq "$out" "auto|$LOCAL_TREE|/raw-hook:$LOCAL_TREE/lib" \
	"15a. etc/libsh.bashrc resolves sibling ../bin/libsh-env in raw repo layout and runs hook"

# 15b. FHS prefix install (<prefix>/share/libsh/etc/libsh.bashrc -> <prefix>/bin/libsh-env, not in PATH)
FHS_HOME="$TMP_SANDBOX/fhs-home"
FHS_PREFIX="$FHS_HOME/.local"
make_mock_libsh "$FHS_PREFIX/share/libsh" "9.9.7-fhs"
mkdir -p "$FHS_PREFIX/bin" "$FHS_PREFIX/share/libsh/etc"
cp "$LIBSH_ENV_SCRIPT" "$FHS_PREFIX/bin/libsh-env"
cp "$LIBSH_BASHRC" "$FHS_PREFIX/share/libsh/etc/libsh.bashrc"

out="$(run_bashrc_subshell "$FHS_HOME" "$FHS_HOME" "$FHS_PREFIX/share/libsh/etc/libsh.bashrc" <<'EOF'
	# shellcheck source=/dev/null
	. "$BASHRC_FILE"
	printf "%s|%s" "${LIBSH_MODE:-}" "${LIBSH_HOME:-}"
EOF
)"
assert_eq "$out" "auto|$FHS_PREFIX/share/libsh" \
	"15b. etc/libsh.bashrc resolves <prefix>/bin/libsh-env in FHS layout without PATH"

# 15c. Standalone etc/libsh.bashrc fallback via `command -v libsh-env`
STANDALONE_ETC="$TMP_SANDBOX/standalone-etc"
mkdir -p "$STANDALONE_ETC"
cp "$LIBSH_BASHRC" "$STANDALONE_ETC/libsh.bashrc"

out="$(run_bashrc_subshell "$FHS_HOME" "$FHS_HOME" "$STANDALONE_ETC/libsh.bashrc" "$FHS_PREFIX/bin" <<'EOF'
	# shellcheck source=/dev/null
	. "$BASHRC_FILE"
	printf "%s|%s" "${LIBSH_MODE:-}" "${LIBSH_HOME:-}"
EOF
)"
assert_eq "$out" "auto|$FHS_PREFIX/share/libsh" \
	"15c. etc/libsh.bashrc falls back to command -v libsh-env when copied standalone"

# 15d. Leading-dash directory and non-empty CDPATH (without `cd --`)
DASH_BASHRC_ROOT="$TMP_SANDBOX/-dash-bashrc-repo"
make_mock_libsh "$DASH_BASHRC_ROOT" "9.9.8-dash-rc"
mkdir -p "$DASH_BASHRC_ROOT/bin" "$DASH_BASHRC_ROOT/etc"
cp "$LIBSH_ENV_SCRIPT" "$DASH_BASHRC_ROOT/bin/libsh-env"
cp "$LIBSH_BASHRC" "$DASH_BASHRC_ROOT/etc/libsh.bashrc"

out="$(CDPATH="/tmp:/var" run_bashrc_subshell "$RAW_HOME" "$TMP_SANDBOX" "./-dash-bashrc-repo/etc/libsh.bashrc" <<'EOF'
	# shellcheck source=/dev/null
	. "$BASHRC_FILE"
	printf "%s|%s" "${LIBSH_MODE:-}" "${LIBSH_HOME:-}"
EOF
)"
assert_eq "$out" "auto|$LOCAL_TREE" \
	"15d. etc/libsh.bashrc resolves leading-dash directory with CDPATH set without cd --"

# ---------------------------------------------------------------------------
# 16. `libsh-env upgrade` / `reload` in-place self-upgrade and downgrade protection
# ---------------------------------------------------------------------------
# 16a. `libsh-env upgrade` upgrades from active LIBSH_HOME without setting LIBSH_DIRTY=1
out="$(run_env_subshell "$FAKE_HOME" "$UPGRADE_TREE/sub" "$UPGRADE_TREE" 2>&1 <<'EOF'
	LIBSH_HOME="$1"
	libsh-env upgrade
	printf "%s|%s" "${LIBSH_ENV_VERSION:-}" "${LIBSH_DIRTY:-0}"
EOF
)"
assert_eq "$out" "INFO:  libsh-env: upgraded in-place (libsh-env ${EXPECTED_LIBSH_ENV_VERSION} -> 99.0.0) from $UPGRADE_TREE/bin/libsh-env
99.0.0|0" \
	"16a. libsh-env upgrade updates in-place without setting LIBSH_DIRTY=1"

# 16b. `libsh-env reload` reports already up to date when version matches
out="$(run_env_subshell "$FAKE_HOME" "$UPGRADE_TREE/sub" "$UPGRADE_TREE" 2>&1 <<'EOF'
	LIBSH_HOME="$1"
	libsh-env upgrade -q
	libsh-env reload
EOF
)"
assert_eq "$out" "INFO:  libsh-env: already up to date (libsh-env 99.0.0) at $UPGRADE_TREE/bin/libsh-env" \
	"16b. libsh-env reload reports already up to date when version matches"

# 16c. Downgrade without -f fails; with -f succeeds
DOWNGRADE_TREE="$TMP_SANDBOX/downgrade-libsh"
make_mock_libsh "$DOWNGRADE_TREE" "9.9.9-down"
mkdir -p "$DOWNGRADE_TREE/bin"
sed 's/^LIBSH_ENV_VERSION="[^"]*"/LIBSH_ENV_VERSION="0.0.1"/' \
	"$LIBSH_ENV_SCRIPT" > "$DOWNGRADE_TREE/bin/libsh-env"

rc=0
err_down="$(run_env_subshell "$FAKE_HOME" "$FAKE_HOME" "$DOWNGRADE_TREE" 2>&1 >/dev/null <<'EOF'
	libsh-env upgrade "$1"
EOF
)" || rc=$?
assert_eq "$rc" "1" "16c-1. libsh-env upgrade refuses downgrade without --force"
assert_eq "$err_down" "FATAL: libsh-env upgrade: refusing to downgrade (libsh-env ${EXPECTED_LIBSH_ENV_VERSION} -> 0.0.1) from $DOWNGRADE_TREE/bin/libsh-env (use -f|--force to override)" \
	"16c-2. libsh-env upgrade prints downgrade refusal diagnostic"

out_force="$(run_env_subshell "$FAKE_HOME" "$FAKE_HOME" "$DOWNGRADE_TREE" 2>&1 <<'EOF'
	libsh-env upgrade -f "$1"
	printf "%s" "${LIBSH_ENV_VERSION:-}"
EOF
)"
assert_eq "$out_force" "INFO:  libsh-env: upgraded in-place (libsh-env ${EXPECTED_LIBSH_ENV_VERSION} -> 0.0.1) from $DOWNGRADE_TREE/bin/libsh-env
0.0.1" \
	"16c-3. libsh-env upgrade -f allows forced downgrade"

# ---------------------------------------------------------------------------
# 17. Bash tab-completion (`__libsh_env_complete`) for modes and `<dir>` paths
# ---------------------------------------------------------------------------
out="$(run_env_subshell "$FAKE_HOME" "$CUSTOM_TREE" <<'EOF'
	COMP_WORDS=(libsh-env load sub)
	COMP_CWORD=2
	__libsh_env_complete
	printf "c2=%s|" "${COMPREPLY[*]:-empty}"

	COMP_WORDS=(libsh-env upgrade -f -q sub)
	COMP_CWORD=4
	__libsh_env_complete
	printf "c4=%s" "${COMPREPLY[*]:-empty}"
EOF
)"
assert_eq "$out" "c2=empty|c4=empty" \
	"17. __libsh_env_complete delegates directory completion to readline dirnames/filenames at cword 2 and 4"

printf 'Summary: %d passed, %d failed\n\n' "$PASS_COUNT" "$FAIL_COUNT"
(( FAIL_COUNT == 0 ))
