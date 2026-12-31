#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 Zenaan Harkness <queries@freedbms.net>
# SPDX-License-Identifier: GPL-3.0-or-later OR LGPL-3.0-or-later OR MIT

# @file tests/test_libsh-env.bash
# @brief Unit and integration tests for bin/libsh-env.

set -euo pipefail

_SELF="${BASH_SOURCE[0]}"
[[ -L "$_SELF" ]] && _SELF="$(command readlink -f -- "$_SELF")"
[[ "$_SELF" != */* ]] && _SELF="./$_SELF"
_TESTS_DIR="${_SELF%/*}"
_REPO_DIR="${_TESTS_DIR}/.."
[[ "$_REPO_DIR" == -* ]] && _REPO_DIR="./$_REPO_DIR"
REPO_ROOT="$(unset CDPATH; builtin cd -P "$_REPO_DIR" >/dev/null 2>&1 && builtin printf '%s' "$PWD")"
LIBSH_ENV_SCRIPT="$REPO_ROOT/bin/libsh-env"
# shellcheck source=tests/_test_helpers.bash
. "$_TESTS_DIR/_test_helpers.bash"
unset _SELF _TESTS_DIR _REPO_DIR

unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE

test_parse_args "$@"

if [[ ! -r "$LIBSH_ENV_SCRIPT" ]]; then
	printf 'FATAL: cannot locate %s\n' "$LIBSH_ENV_SCRIPT" >&2
	exit 1
fi

EXPECTED_LIBSH_ENV_VERSION="0.6.11"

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

printf 'Running bin/libsh-env test suite...\n'

# ---------------------------------------------------------------------------
# Test 1: Parent-directory walk for `dir` in a custom directory
# ---------------------------------------------------------------------------
out="$(run_env_subshell "$FAKE_HOME" "$CUSTOM_TREE/sub/deep/dir" <<'EOF'
	libsh-env load -q dir
	printf "%s|%s" "${LIBSH_MODE:-}" "${LIBSH_HOME:-}"
EOF
)"
assert_eq "1. load dir walks up to LibSH root and sets LIBSH_MODE=dir" "dir|$CUSTOM_TREE" "$out"

# ---------------------------------------------------------------------------
# Test 2: `.` walks up to LibSH root and pins LIBSH_MODE to canonical path
# ---------------------------------------------------------------------------
out="$(run_env_subshell "$FAKE_HOME" "$CUSTOM_TREE/sub" <<'EOF'
	libsh-env load -q .
	printf "%s|%s" "${LIBSH_MODE:-}" "${LIBSH_HOME:-}"
EOF
)"
assert_eq "2. load . walks up to LibSH root and pins canonical LIBSH_MODE" "$CUSTOM_TREE|$CUSTOM_TREE" "$out"

# ---------------------------------------------------------------------------
# Test 3: `dir` inside `~/.local/share/libsh` subdir normalizes to `local`
# ---------------------------------------------------------------------------
out="$(run_env_subshell "$FAKE_HOME" "$LOCAL_TREE/lib/core" <<'EOF'
	libsh-env load -q dir
	printf "%s|%s" "${LIBSH_MODE:-}" "${LIBSH_HOME:-}"
EOF
)"
assert_eq "3. load dir inside local subdir normalizes LIBSH_MODE=local" "local|$LOCAL_TREE" "$out"

# ---------------------------------------------------------------------------
# Test 4: `dir` inside a Git repo subdir normalizes to `dev`, while `.` pins canonical path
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
assert_eq "4a. load dir inside git repo subdir normalizes LIBSH_MODE=dev" "dev|$GIT_TREE" "$out"

out="$(run_env_subshell "$FAKE_HOME" "$GIT_TREE/sub/dir" <<'EOF'
	libsh-env load -q .
	printf "%s|%s" "${LIBSH_MODE:-}" "${LIBSH_HOME:-}"
EOF
)"
assert_eq "4b. load . inside git repo subdir pins canonical LIBSH_MODE" "$GIT_TREE|$GIT_TREE" "$out"

# ---------------------------------------------------------------------------
# Test 5: False-positive rejection (`libsh.bash` without `lib/` directory)
# ---------------------------------------------------------------------------
BOGUS_TREE="$TMP_SANDBOX/bogus-libsh"
mkdir -p "$BOGUS_TREE/nested"
printf '# dummy\n' > "$BOGUS_TREE/libsh.bash"

if run_env_subshell "$FAKE_HOME" "$BOGUS_TREE/nested" <<'EOF' >/dev/null 2>&1
	libsh-env load -q dir
EOF
then
	test_fail "5. load dir should fail when lib/ directory is missing"
else
	test_pass "5. load dir rejects directory missing lib/"
fi

# ---------------------------------------------------------------------------
# Test 6: Relative custom path canonicalization
# ---------------------------------------------------------------------------
REL_CALLER="$TMP_SANDBOX/a/b"
mkdir -p "$REL_CALLER"

out="$(run_env_subshell "$FAKE_HOME" "$REL_CALLER" <<'EOF'
	libsh-env load -q ../../custom-libsh/
	printf "%s|%s" "${LIBSH_MODE:-}" "${LIBSH_HOME:-}"
EOF
)"
assert_eq "6. relative custom path canonicalizes LIBSH_MODE" "$CUSTOM_TREE|$CUSTOM_TREE" "$out"

# ---------------------------------------------------------------------------
# Test 7: Symlink custom path canonicalization
# ---------------------------------------------------------------------------
SYMLINK_TREE="$TMP_SANDBOX/symlink-libsh"
ln -s "$CUSTOM_TREE" "$SYMLINK_TREE"

out="$(run_env_subshell "$FAKE_HOME" "$FAKE_HOME" "$SYMLINK_TREE" <<'EOF'
	libsh-env load -q "$1"
	printf "%s|%s" "${LIBSH_MODE:-}" "${LIBSH_HOME:-}"
EOF
)"
assert_eq "7. symlink custom path canonicalizes LIBSH_MODE" "$CUSTOM_TREE|$CUSTOM_TREE" "$out"

# ---------------------------------------------------------------------------
# Test 8: Switching modes sets `LIBSH_DIRTY=1`
# ---------------------------------------------------------------------------
out="$(run_env_subshell "$FAKE_HOME" "$CUSTOM_TREE/sub" <<'EOF'
	libsh-env load -q dir >/dev/null
	libsh-env load -q local >/dev/null 2>&1
	printf "%s|%s|%s" "${LIBSH_MODE:-}" "${LIBSH_HOME:-}" "${LIBSH_DIRTY:-0}"
EOF
)"
assert_eq "8. switching from dir to local sets LIBSH_DIRTY=1" "local|$LOCAL_TREE|1" "$out"

# ---------------------------------------------------------------------------
# Test 9: Lifecycle hooks (`libsh_env_post_load` / `libsh_env_post_unload`)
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
assert_eq "9. lifecycle hooks fire in order with expected mode/path arguments" \
	"pre:dir:$CUSTOM_TREE,load:dir:$CUSTOM_TREE,unload:dir,pre:local:$LOCAL_TREE,load:local:$LOCAL_TREE,unload:local|/extra/dir:/pre/dir:$CUSTOM_TREE/lib|active-dir|/extra/local:/pre/local:$LOCAL_TREE/lib|empty" \
	"$out"

# ---------------------------------------------------------------------------
# Test 10: In-place self-upgrade when target tree ships newer `LIBSH_ENV_VERSION`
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
assert_eq "10. load upgrades libsh-env in-place with labeled version message when target is newer" \
	"INFO:  libsh-env: upgrading in-place (libsh-env ${EXPECTED_LIBSH_ENV_VERSION} -> 99.0.0) from $UPGRADE_TREE/bin/libsh-env
99.0.0|dir|$UPGRADE_TREE|0" \
	"$out"

# ---------------------------------------------------------------------------
# Test 11: `load` confirmation output (`-q`/`--quiet`), `status` version, and `env` format
# ---------------------------------------------------------------------------
out="$(run_env_subshell "$FAKE_HOME" "$CUSTOM_TREE/sub" <<'EOF'
	err_default="$(libsh-env load 2>&1 >/dev/null || true)"
	err_short_q="$(libsh-env load -q dir 2>&1 >/dev/null)"
	err_long_q="$(libsh-env load --quiet dir 2>&1 >/dev/null)"
	printf "%s|%s|%s" "$err_default" "$err_short_q" "$err_long_q"
EOF
)"
assert_eq "11a. load prints loaded-mode INFO on stderr by default and is silent with -q / --quiet" \
	"INFO:  libsh-env: loaded mode \"auto\" (LibSH 9.9.1-local) from $LOCAL_TREE||" \
	"$out"

# 11b. `status` displays `libsh-env` version without exporting `LIBSH_ENV_VERSION`, and `env` prints one var per line
out="$(run_env_subshell "$FAKE_HOME" "$CUSTOM_TREE/sub" <<'EOF'
	libsh-env -q dir
	status_ver="$(libsh-env status | sed -n 's/^libsh-env:[[:space:]]*//p')"
	exported_ver="$(env | grep '^LIBSH_ENV_VERSION=' || true)"
	env_lines="$(libsh-env env | wc -l | tr -d ' ')"
	printf "%s|%s|%s" "$status_ver" "${exported_ver:-none}" "$env_lines"
EOF
)"
assert_eq "11b. status reports libsh-env version unexported and env outputs 4 separate lines" \
	"${EXPECTED_LIBSH_ENV_VERSION}|none|4" \
	"$out"

# 11c. Switching between two LibSH versions prints `old -> new` in loaded-mode INFO
out="$(run_env_subshell "$FAKE_HOME" "$CUSTOM_TREE/sub" <<'EOF'
	libsh-env load -q dir
	libsh-env load local 2>&1 >/dev/null
EOF
)"
assert_eq "11c. load prints old -> new LIBSH_VERSION when switching across different versions" \
	"INFO:  libsh-env: loaded mode \"local\" (LibSH 9.9.2-custom -> 9.9.1-local) from $LOCAL_TREE" \
	"${out##*$'\n'}"

# ---------------------------------------------------------------------------
# Test 12: Directories starting with `-` resolve cleanly without `cd --`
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
assert_eq "12a. load dir handles parent directory starting with '-'" "dir|$DASH_TREE" "$out"

# 12b. Relative custom path starting with `-`
out="$(run_env_subshell "$FAKE_HOME" "$TMP_SANDBOX" <<'EOF'
	libsh-env load -q -dash-libsh
	printf "%s|%s" "${LIBSH_MODE:-}" "${LIBSH_HOME:-}"
EOF
)"
assert_eq "12b. custom path starting with '-' canonicalizes cleanly" "$DASH_TREE|$DASH_TREE" "$out"

# ---------------------------------------------------------------------------
# Test 13: `libsh-env init`, XDG state persistence, and `LIBSH_MODE` env overrides
# ---------------------------------------------------------------------------
STATE_HOME="$TMP_SANDBOX/state-home"
mkdir -p "$STATE_HOME/.local/share"
ln -s "$LOCAL_TREE" "$STATE_HOME/.local/share/libsh"
STATE_FILE="$STATE_HOME/.local/state/libsh/mode"

# 13a. Fresh `init` (no env, no state file) defaults to `auto` -> `local`
out="$(run_env_subshell "$STATE_HOME" "$STATE_HOME" <<'EOF'
	libsh-env init -q
	printf "%s|%s|%s" "${LIBSH_MODE:-}" "${LIBSH_HOME:-}" "${LIBSH_DIRTY:-0}"
EOF
)"
assert_eq "13a. fresh libsh-env init defaults to auto" "auto|$LOCAL_TREE|0" "$out"

# 13b. `load dir` persists to XDG state and restores in a fresh D-Bus tab (no LIBSH_MODE in env)
run_env_subshell "$STATE_HOME" "$CUSTOM_TREE/sub" <<'EOF'
	libsh-env load -q dir
EOF
assert_eq "13b-1. load dir writes mode to XDG state file" "dir" "$(cat "$STATE_FILE")"

out="$(run_env_subshell "$STATE_HOME" "$CUSTOM_TREE/sub" <<'EOF'
	libsh-env init -q
	printf "%s|%s|%s" "${LIBSH_MODE:-}" "${LIBSH_HOME:-}" "${LIBSH_DIRTY:-0}"
EOF
)"
assert_eq "13b-2. fresh tab with unset LIBSH_MODE restores saved dir state" "dir|$CUSTOM_TREE|0" "$out"

# 13c. `cleanshell`-style LIBSH_MODE=none env override does not clobber saved state
out="$(LIBSH_MODE=none run_env_subshell "$STATE_HOME" "$CUSTOM_TREE/sub" <<'EOF'
	export LIBSH_MODE="none"
	libsh-env init -q
	printf "%s|%s|%s" "${LIBSH_MODE:-}" "${LIBSH_HOME:-<unset>}" "${LIBSH_DIRTY:-0}"
EOF
)"
assert_eq "13c-1. LIBSH_MODE=none env override skips loading LibSH" "none|<unset>|0" "$out"
assert_eq "13c-2. LIBSH_MODE=none env override preserves saved XDG state" "dir" "$(cat "$STATE_FILE")"

status_override="$(LIBSH_MODE=none run_env_subshell "$STATE_HOME" "$CUSTOM_TREE/sub" <<'EOF'
	export LIBSH_MODE="none"
	libsh-env init -q
	libsh-env status
EOF
)"
assert_eq "13c-3. status displays persisted XDG state when LIBSH_MODE env overrides it" \
	"none (persisted: dir)" \
	"$(printf '%s\n' "$status_override" | sed -n 's/^LIBSH_MODE:[[:space:]]*//p')"

# 13d. `libsh-env none` persists `none` so subsequent D-Bus tabs start clean with no warnings via `init -q`
err_none="$(run_env_subshell "$STATE_HOME" "$CUSTOM_TREE/sub" 2>&1 >/dev/null <<'EOF'
	libsh-env none
EOF
)"
assert_eq "13d-1. libsh-env none in clean shell emits no warning" "" "$err_none"
assert_eq "13d-2. libsh-env none writes none to XDG state file" "none" "$(cat "$STATE_FILE")"

out="$(run_env_subshell "$STATE_HOME" "$CUSTOM_TREE/sub" 2>&1 <<'EOF'
	libsh-env init -q
	printf "%s|%s|%s" "${LIBSH_MODE:-}" "${LIBSH_HOME:-<unset>}" "${LIBSH_DIRTY:-0}"
EOF
)"
assert_eq "13d-3. fresh tab after libsh-env none starts clean and silent via init -q" "none|<unset>|0" "$out"

# 13e. `libsh-env init <default_mode>` uses preferred default when no env or state file exists
FRESH_INIT_HOME="$TMP_SANDBOX/fresh-init-home"
mkdir -p "$FRESH_INIT_HOME/.local/share"
ln -s "$LOCAL_TREE" "$FRESH_INIT_HOME/.local/share/libsh"

out="$(run_env_subshell "$FRESH_INIT_HOME" "$GIT_TREE/sub/dir" <<'EOF'
	libsh-env init -q local
	printf "%s|%s" "${LIBSH_MODE:-}" "${LIBSH_HOME:-}"
EOF
)"
assert_eq "13e. fresh libsh-env init <default> uses preferred default over auto" \
	"local|$LOCAL_TREE" \
	"$out"

# 13f. Persisted XDG state overrides `init <default_mode>`
out="$(run_env_subshell "$FRESH_INIT_HOME" "$GIT_TREE/sub/dir" <<'EOF'
	libsh-env load -q dev >/dev/null 2>&1
	unset LIBSH_MODE LIBSH_HOME LIBSH_PATH _LIBSH_CORE_LOADED
	libsh-env init -q local
	printf "%s|%s" "${LIBSH_MODE:-}" "${LIBSH_HOME:-}"
EOF
)"
assert_eq "13f. saved XDG state takes precedence over init <default_mode>" \
	"dev|$GIT_TREE" \
	"$out"

# 13g. `libsh-env init none` starts clean without writing state file
NONE_INIT_HOME="$TMP_SANDBOX/none-init-home"
mkdir -p "$NONE_INIT_HOME"
out="$(run_env_subshell "$NONE_INIT_HOME" "$CUSTOM_TREE" <<'EOF'
	libsh-env init -q none
	printf "%s|%s|%s" "${LIBSH_MODE:-}" "${LIBSH_HOME:-<unset>}" "$([[ -e "$HOME/.local/state/libsh/mode" ]] && echo exists || echo missing)"
EOF
)"
assert_eq "13g. libsh-env init none starts clean without persisting state" \
	"none|<unset>|missing" \
	"$out"

# 13h. Interactive `libsh-env init` (without -q) prints INFO hint when mode is `none`
err_init_none="$(run_env_subshell "$STATE_HOME" "$CUSTOM_TREE/sub" 2>&1 >/dev/null <<'EOF'
	libsh-env init
EOF
)"
assert_contains "13h-1. interactive libsh-env init without -q reports leaving LibSH unloaded" \
	"INFO:  libsh-env init: leaving LibSH unloaded (LIBSH_MODE=none; saved state untouched)" "$err_init_none"
assert_contains "13h-2. interactive libsh-env init without -q hints libsh-env load <mode>" \
	"INFO:  libsh-env init: to load LibSH now and persist a mode, run: libsh-env load <mode>" "$err_init_none"

# ---------------------------------------------------------------------------
# Test 14: Top-level shorthand `libsh-env <mode|.|dir>` (without explicit `load`)
# ---------------------------------------------------------------------------
# 14a. `libsh-env .` walks up and pins LIBSH_MODE to canonical path
out="$(run_env_subshell "$FAKE_HOME" "$CUSTOM_TREE/sub" <<'EOF'
	libsh-env . >/dev/null 2>&1
	printf "%s|%s" "${LIBSH_MODE:-}" "${LIBSH_HOME:-}"
EOF
)"
assert_eq "14a-1. top-level 'libsh-env .' pins canonical LibSH root" "$CUSTOM_TREE|$CUSTOM_TREE" "$out"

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
assert_eq "14a-2. prefix path resolves <prefix>/share/libsh to canonical LIBSH_MODE" \
	"$PREFIX_USR/share/libsh|$PREFIX_USR/share/libsh" \
	"$out"

out="$(run_env_subshell "$FAKE_HOME" "$FAKE_HOME" "$PREFIX_OPT" <<'EOF'
	libsh-env -q "$1"
	printf "%s|%s" "${LIBSH_MODE:-}" "${LIBSH_HOME:-}"
EOF
)"
assert_eq "14a-3. prefix path resolves <prefix>/libsh to canonical LIBSH_MODE" \
	"$PREFIX_OPT/libsh|$PREFIX_OPT/libsh" \
	"$out"

# 14b. `libsh-env dev` inside Git repo loads dev mode
out="$(run_env_subshell "$FAKE_HOME" "$GIT_TREE/sub/dir" <<'EOF'
	libsh-env dev >/dev/null 2>&1
	printf "%s|%s" "${LIBSH_MODE:-}" "${LIBSH_HOME:-}"
EOF
)"
assert_eq "14b. top-level 'libsh-env dev' loads dev mode" "dev|$GIT_TREE" "$out"

# 14c. `libsh-env -q <relative_dir>` loads and canonicalizes custom path
out="$(run_env_subshell "$FAKE_HOME" "$REL_CALLER" <<'EOF'
	libsh-env -q ../../custom-libsh/
	printf "%s|%s" "${LIBSH_MODE:-}" "${LIBSH_HOME:-}"
EOF
)"
assert_eq "14c. top-level 'libsh-env -q <dir>' canonicalizes custom path" "$CUSTOM_TREE|$CUSTOM_TREE" "$out"

# 14d. Unknown non-directory command fails with FATAL diagnostic
err_bad=""
if err_bad="$(run_env_subshell "$FAKE_HOME" "$FAKE_HOME" 2>&1 >/dev/null <<'EOF'
	libsh-env bogus-subcmd
EOF
)"; then
	test_fail "14d. unknown subcommand should exit non-zero"
else
	case "$err_bad" in
		*"FATAL: libsh-env: unknown command or target \"bogus-subcmd\""*)
			test_pass "14d. unknown non-directory subcommand exits non-zero with FATAL"
			;;
		*)
			test_fail "14d. unexpected stderr for unknown subcommand: $err_bad"
			;;
	esac
fi

# 14e. `libsh-env load help` prints usage and exits 0
err_load_help="$(run_env_subshell "$FAKE_HOME" "$FAKE_HOME" <<'EOF'
	libsh-env load help
EOF
)"
case "$err_load_help" in
	*"Usage: libsh-env [load]"*)
		test_pass "14e. libsh-env load help prints usage and exits 0"
		;;
	*)
		test_fail "14e. libsh-env load help did not print expected usage: $err_load_help"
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
		test_pass "14f. help after mode prints usage without loading LibSH"
		;;
	*)
		test_fail "14f. help after mode behaved unexpectedly: $out"
		;;
esac

# ---------------------------------------------------------------------------
# Test 15: `etc/libsh.bashrc` self-discovery across raw repo, FHS prefix, and PATH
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
assert_eq "15a. etc/libsh.bashrc resolves sibling ../bin/libsh-env in raw repo layout and runs hook" \
	"auto|$LOCAL_TREE|/raw-hook:$LOCAL_TREE/lib" \
	"$out"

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
assert_eq "15b. etc/libsh.bashrc resolves <prefix>/bin/libsh-env in FHS layout without PATH" \
	"auto|$FHS_PREFIX/share/libsh" \
	"$out"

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
assert_eq "15c. etc/libsh.bashrc falls back to command -v libsh-env when copied standalone" \
	"auto|$FHS_PREFIX/share/libsh" \
	"$out"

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
assert_eq "15d. etc/libsh.bashrc resolves leading-dash directory with CDPATH set without cd --" \
	"auto|$LOCAL_TREE" \
	"$out"

# ---------------------------------------------------------------------------
# Test 16: `libsh-env upgrade` / `reload` in-place self-upgrade and downgrade protection
# ---------------------------------------------------------------------------
# 16a. `libsh-env upgrade` upgrades from active LIBSH_HOME without setting LIBSH_DIRTY=1
out="$(run_env_subshell "$FAKE_HOME" "$UPGRADE_TREE/sub" "$UPGRADE_TREE" 2>&1 <<'EOF'
	LIBSH_HOME="$1"
	libsh-env upgrade
	printf "%s|%s" "${LIBSH_ENV_VERSION:-}" "${LIBSH_DIRTY:-0}"
EOF
)"
assert_eq "16a. libsh-env upgrade updates in-place without setting LIBSH_DIRTY=1" \
	"INFO:  libsh-env: upgraded in-place (libsh-env ${EXPECTED_LIBSH_ENV_VERSION} -> 99.0.0) from $UPGRADE_TREE/bin/libsh-env
99.0.0|0" \
	"$out"

# 16b. `libsh-env reload` reports already up to date when version matches
out="$(run_env_subshell "$FAKE_HOME" "$UPGRADE_TREE/sub" "$UPGRADE_TREE" 2>&1 <<'EOF'
	LIBSH_HOME="$1"
	libsh-env upgrade -q
	libsh-env reload
EOF
)"
assert_eq "16b. libsh-env reload reports already up to date when version matches" \
	"INFO:  libsh-env: already up to date (libsh-env 99.0.0) at $UPGRADE_TREE/bin/libsh-env" \
	"$out"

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
assert_eq "16c-1. libsh-env upgrade refuses downgrade without --force" "1" "$rc"
assert_eq "16c-2. libsh-env upgrade prints downgrade refusal diagnostic" \
	"FATAL: libsh-env upgrade: refusing to downgrade (libsh-env ${EXPECTED_LIBSH_ENV_VERSION} -> 0.0.1) from $DOWNGRADE_TREE/bin/libsh-env (use -f|--force to override)" \
	"$err_down"

out_force="$(run_env_subshell "$FAKE_HOME" "$FAKE_HOME" "$DOWNGRADE_TREE" 2>&1 <<'EOF'
	libsh-env upgrade -f "$1"
	printf "%s" "${LIBSH_ENV_VERSION:-}"
EOF
)"
assert_eq "16c-3. libsh-env upgrade -f allows forced downgrade" \
	"INFO:  libsh-env: upgraded in-place (libsh-env ${EXPECTED_LIBSH_ENV_VERSION} -> 0.0.1) from $DOWNGRADE_TREE/bin/libsh-env
0.0.1" \
	"$out_force"

# 16d. `libsh-env reload` hints when target `libsh.bash` is newer by mtime or version
MTIME_TREE="$TMP_SANDBOX/mtime-libsh"
mkdir -p "$MTIME_TREE/bin" "$MTIME_TREE/lib"
cp "$REPO_ROOT/libsh.bash" "$MTIME_TREE/libsh.bash"
cp "$LIBSH_ENV_SCRIPT" "$MTIME_TREE/bin/libsh-env"
touch -d "2020-01-01 00:00:00" "$MTIME_TREE/libsh.bash"

# 16d-1. Same tree loaded in memory, then `libsh.bash` touched on disk -> suggests `libsh reload libsh`
out_mtime_same="$(run_env_subshell "$FAKE_HOME" "$MTIME_TREE" "$MTIME_TREE" 2>&1 <<'EOF'
	libsh-env load -q "$1"
	touch -d "2030-01-01 00:00:00" "$1/libsh.bash"
	libsh-env reload
EOF
)"
assert_eq "16d-1. libsh-env reload hints 'libsh reload libsh' when active libsh.bash is modified on disk" \
	"INFO:  libsh-env: already up to date (libsh-env ${EXPECTED_LIBSH_ENV_VERSION}) at $MTIME_TREE/bin/libsh-env
INFO:  libsh-env: newer libsh.bash ($(sed -n 's/^LIBSH_VERSION="\([^"]*\)"/\1/p' "$MTIME_TREE/libsh.bash" | head -n1)) on disk in $MTIME_TREE (run: libsh reload libsh)" \
	"$out_mtime_same"

# 16d-2. After `libsh reload libsh` refreshes `_LIBSH_CORE_MTIME`, subsequent `libsh-env reload` is quiet
out_mtime_clean="$(run_env_subshell "$FAKE_HOME" "$MTIME_TREE" "$MTIME_TREE" 2>&1 <<'EOF'
	libsh-env load -q "$1"
	touch -d "2030-01-01 00:00:00" "$1/libsh.bash"
	libsh reload libsh >/dev/null 2>&1
	libsh-env reload
EOF
)"
assert_eq "16d-2. libsh-env reload emits no libsh.bash hint after libsh reload libsh" \
	"INFO:  libsh-env: already up to date (libsh-env ${EXPECTED_LIBSH_ENV_VERSION}) at $MTIME_TREE/bin/libsh-env" \
	"$out_mtime_clean"

# 16d-3. Active `local` install vs newer target tree -> suggests switching or installing
sed -i 's/^LIBSH_VERSION="[^"]*"/LIBSH_VERSION="99.0.0"/' "$MTIME_TREE/libsh.bash"
out_mtime_other="$(run_env_subshell "$FAKE_HOME" "$FAKE_HOME" "$MTIME_TREE" 2>&1 <<'EOF'
	libsh-env load -q local
	libsh-env reload "$1"
EOF
)"
assert_eq "16d-3. libsh-env reload <other_dir> hints switching or running install when target is newer" \
	"INFO:  libsh-env: already up to date (libsh-env ${EXPECTED_LIBSH_ENV_VERSION}) at $MTIME_TREE/bin/libsh-env
INFO:  libsh-env: newer libsh.bash (9.9.1-local -> 99.0.0) in $MTIME_TREE (run: libsh-env $MTIME_TREE, or $MTIME_TREE/bin/libsh install)" \
	"$out_mtime_other"

# 16e. `libsh-env upgrade` with no args hints when $PWD is inside a different LibSH tree
FHS_UPGRADE_HOME="$TMP_SANDBOX/fhs-upgrade-home"
mkdir -p "$FHS_UPGRADE_HOME/.local/bin" "$FHS_UPGRADE_HOME/.local/share/libsh/lib"
cp "$REPO_ROOT/libsh.bash" "$FHS_UPGRADE_HOME/.local/share/libsh/libsh.bash"
cp "$LIBSH_ENV_SCRIPT" "$FHS_UPGRADE_HOME/.local/bin/libsh-env"

out_cwd_hint="$(run_env_subshell "$FHS_UPGRADE_HOME" "$GIT_TREE/sub/dir" 2>&1 <<'EOF'
	libsh-env load -q local
	libsh-env upgrade
EOF
)"
assert_eq "16e. libsh-env upgrade hints when PWD is inside a different LibSH tree" \
	"INFO:  libsh-env: already up to date (libsh-env ${EXPECTED_LIBSH_ENV_VERSION}) at $FHS_UPGRADE_HOME/.local/bin/libsh-env
INFO:  libsh-env: PWD is inside a different LibSH tree at $GIT_TREE (did you mean 'libsh-env dev' or 'libsh-env upgrade dev'?)" \
	"$out_cwd_hint"

# 16f. `libsh-env upgrade` appends `+<commits>-g<sha>` when target is ahead of a Git tag
GIT_VER_TREE="$TMP_SANDBOX/git-ver-libsh"
make_mock_libsh "$GIT_VER_TREE" "0.4.7"
mkdir -p "$GIT_VER_TREE/bin"
cp "$LIBSH_ENV_SCRIPT" "$GIT_VER_TREE/bin/libsh-env"
git -C "$GIT_VER_TREE" init -q
git -C "$GIT_VER_TREE" config user.email "test@example.com"
git -C "$GIT_VER_TREE" config user.name "Test"
git -C "$GIT_VER_TREE" add .
git -C "$GIT_VER_TREE" commit -q -m "release"
git -C "$GIT_VER_TREE" tag "libsh-env-v${EXPECTED_LIBSH_ENV_VERSION}"
printf '# c1\n' >> "$GIT_VER_TREE/libsh.bash"
git -C "$GIT_VER_TREE" commit -q -am "c1"
printf '# c2\n' >> "$GIT_VER_TREE/libsh.bash"
git -C "$GIT_VER_TREE" commit -q -am "c2"

out_git_ver="$(run_env_subshell "$FAKE_HOME" "$GIT_VER_TREE" "$GIT_VER_TREE" 2>&1 <<'EOF'
	libsh-env upgrade "$1"
EOF
)"
case "$out_git_ver" in
	*"already up to date (libsh-env ${EXPECTED_LIBSH_ENV_VERSION}+2-g"*)
		test_pass "16f. libsh-env upgrade appends +<commits>-g<sha> when ahead of release tag"
		;;
	*)
		test_fail "16f. expected +2-g<sha> suffix in output, got: $out_git_ver"
		;;
esac

# ---------------------------------------------------------------------------
# Test 17: Bash tab-completion (`__libsh_env_complete`) for modes and `<dir>` paths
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
assert_eq "17. __libsh_env_complete delegates directory completion to readline dirnames/filenames at cword 2 and 4" \
	"c2=empty|c4=empty" \
	"$out"

# ---------------------------------------------------------------------------
# Test 18: Subcommand-specific, position-independent help & version
# ---------------------------------------------------------------------------
out_env_help="$(bash -c '. "'"$REPO_ROOT"'/bin/libsh-env"; libsh-env load help; libsh-env upgrade -f -h; libsh-env init --help')"
assert_contains "18a. libsh-env load help prints load usage" "Usage: libsh-env [load]" "$out_env_help"
assert_contains "18b. libsh-env upgrade -f -h prints upgrade usage" "Usage: libsh-env upgrade|reload" "$out_env_help"
assert_contains "18c. libsh-env init --help prints init usage" "Usage: libsh-env init" "$out_env_help"

out_env_ver="$(bash -c '. "'"$REPO_ROOT"'/bin/libsh-env"; libsh-env version')"
assert_eq "18d. libsh-env version prints expected version cleanly" "$EXPECTED_LIBSH_ENV_VERSION" "$out_env_ver"

# ---------------------------------------------------------------------------
# Test 19: Non-quiet `libsh-env init` explains resolution precedence and hints `load`
# ---------------------------------------------------------------------------
out_init_explain="$(LIBSH_MODE=dev bash -c '. "'"$REPO_ROOT"'/bin/libsh-env"; libsh-env init none' 2>&1)"
assert_contains "19a. non-quiet init reports resolved source" \
	'resolved startup mode "dev" from inherited LIBSH_MODE env' "$out_init_explain"
assert_contains "19b. non-quiet init explains ignored fallback and hints libsh-env load" \
	'to switch modes, run: libsh-env load none' "$out_init_explain"

# ---------------------------------------------------------------------------
# Test 20: Position-independent `-q|--quiet` and `-f|--force` in `load`, `init`, and `upgrade`
# ---------------------------------------------------------------------------
pos_state="$(mktemp -d)"
out_env_pos="$(XDG_STATE_HOME="$pos_state" env -u LIBSH_MODE -u LIBSH_HOME -u LIBSH_PATH -u LIBSH_DIRTY bash -s -- "$REPO_ROOT" <<'EOF' 2>&1
	set -euo pipefail
	. "$1/bin/libsh-env"
	libsh-env init none -q
	libsh-env load dev -q
	libsh-env upgrade dev -f -q
	printf 'POS_MODE=%s\n' "${LIBSH_MODE:-unset}"
EOF
)"
rm -rf -- "$pos_state"
assert_eq "20. init, load, and upgrade accept trailing -q and -f flags silently" \
	"POS_MODE=dev" "$out_env_pos"

# ---------------------------------------------------------------------------
test_summary
