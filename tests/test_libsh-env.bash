#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 Zenaan Harkness <queries@freedbms.net>
# SPDX-License-Identifier: GPL-3.0-or-later OR LGPL-3.0-or-later OR MIT

# @file tests/test_libsh-env.bash
# @brief Unit and integration tests for bin/libsh-env.

set -euo pipefail

_self="${BASH_SOURCE[0]}"
[[ -L "$_self" ]] && _self="$(readlink -f -- "$_self")"
[[ "$_self" != */* ]] && _self="./$_self"
REPO_ROOT="$(cd -- "${_self%/*}/.." && pwd -P)"
LIBSH_ENV_SCRIPT="$REPO_ROOT/bin/libsh-env"
unset _self

if [[ ! -r "$LIBSH_ENV_SCRIPT" ]]; then
	printf 'FATAL: cannot locate %s\n' "$LIBSH_ENV_SCRIPT" >&2
	exit 1
fi

PASS_COUNT=0
FAIL_COUNT=0

pass() {
	((PASS_COUNT += 1))
	printf 'PASS: %s\n' "$1"
}

fail() {
	((FAIL_COUNT += 1))
	printf 'FAIL: %s\n' "$1" >&2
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
export LIBSH_PATH="$root/lib"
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
		cd -- "$WORK_DIR"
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
	libsh-env load dir
	printf "%s|%s" "${LIBSH_MODE:-}" "${LIBSH_HOME:-}"
EOF
)"
assert_eq "$out" "dir|$CUSTOM_TREE" "load dir walks up to LibSH root and sets LIBSH_MODE=dir"

# ---------------------------------------------------------------------------
# 2. Alias `.` behaves identically to `dir`
# ---------------------------------------------------------------------------
out="$(run_env_subshell "$FAKE_HOME" "$CUSTOM_TREE/sub" <<'EOF'
	libsh-env load .
	printf "%s|%s" "${LIBSH_MODE:-}" "${LIBSH_HOME:-}"
EOF
)"
assert_eq "$out" "dir|$CUSTOM_TREE" "load . behaves identically to load dir"

# ---------------------------------------------------------------------------
# 3. `dir` inside `~/.local/share/libsh` subdir normalizes to `local`
# ---------------------------------------------------------------------------
out="$(run_env_subshell "$FAKE_HOME" "$LOCAL_TREE/lib/core" <<'EOF'
	libsh-env load dir
	printf "%s|%s" "${LIBSH_MODE:-}" "${LIBSH_HOME:-}"
EOF
)"
assert_eq "$out" "local|$LOCAL_TREE" "load dir inside local subdir normalizes LIBSH_MODE=local"

# ---------------------------------------------------------------------------
# 4. `.` inside a Git repo subdir normalizes to `dev`
# ---------------------------------------------------------------------------
GIT_TREE="$TMP_SANDBOX/git-libsh"
make_mock_libsh "$GIT_TREE" "9.9.3-git"
mkdir -p "$GIT_TREE/sub/dir"
git -C "$GIT_TREE" init -q

out="$(run_env_subshell "$FAKE_HOME" "$GIT_TREE/sub/dir" <<'EOF'
	libsh-env load .
	printf "%s|%s" "${LIBSH_MODE:-}" "${LIBSH_HOME:-}"
EOF
)"
assert_eq "$out" "dev|$GIT_TREE" "load . inside git repo subdir normalizes LIBSH_MODE=dev"

# ---------------------------------------------------------------------------
# 5. False-positive rejection (`libsh.bash` without `lib/` directory)
# ---------------------------------------------------------------------------
BOGUS_TREE="$TMP_SANDBOX/bogus-libsh"
mkdir -p "$BOGUS_TREE/nested"
printf '# dummy\n' > "$BOGUS_TREE/libsh.bash"

if run_env_subshell "$FAKE_HOME" "$BOGUS_TREE/nested" <<'EOF' >/dev/null 2>&1
	libsh-env load dir
EOF
then
	printf 'FAIL: load dir should fail when lib/ directory is missing\n' >&2
	((FAIL_COUNT += 1))
else
	printf 'PASS: load dir rejects directory missing lib/\n'
	((PASS_COUNT += 1))
fi

# ---------------------------------------------------------------------------
# 6. Relative custom path canonicalization
# ---------------------------------------------------------------------------
REL_CALLER="$TMP_SANDBOX/a/b"
mkdir -p "$REL_CALLER"

out="$(run_env_subshell "$FAKE_HOME" "$REL_CALLER" <<'EOF'
	libsh-env load ../../custom-libsh/
	printf "%s|%s" "${LIBSH_MODE:-}" "${LIBSH_HOME:-}"
EOF
)"
assert_eq "$out" "$CUSTOM_TREE|$CUSTOM_TREE" "relative custom path canonicalizes LIBSH_MODE"

# ---------------------------------------------------------------------------
# 7. Symlink custom path canonicalization
# ---------------------------------------------------------------------------
SYMLINK_TREE="$TMP_SANDBOX/symlink-libsh"
ln -s "$CUSTOM_TREE" "$SYMLINK_TREE"

out="$(run_env_subshell "$FAKE_HOME" "$FAKE_HOME" "$SYMLINK_TREE" <<'EOF'
	libsh-env load "$1"
	printf "%s|%s" "${LIBSH_MODE:-}" "${LIBSH_HOME:-}"
EOF
)"
assert_eq "$out" "$CUSTOM_TREE|$CUSTOM_TREE" "symlink custom path canonicalizes LIBSH_MODE"

# ---------------------------------------------------------------------------
# 8. Switching modes sets `LIBSH_DIRTY=1`
# ---------------------------------------------------------------------------
out="$(run_env_subshell "$FAKE_HOME" "$CUSTOM_TREE/sub" <<'EOF'
	libsh-env load dir >/dev/null
	libsh-env load local >/dev/null 2>&1
	printf "%s|%s|%s" "${LIBSH_MODE:-}" "${LIBSH_HOME:-}" "${LIBSH_DIRTY:-0}"
EOF
)"
assert_eq "$out" "local|$LOCAL_TREE|1" "switching from dir to local sets LIBSH_DIRTY=1"

# ---------------------------------------------------------------------------
# 9. Lifecycle hooks (`libsh_env_post_load` / `libsh_env_post_unload`)
# ---------------------------------------------------------------------------
out="$(run_env_subshell "$FAKE_HOME" "$CUSTOM_TREE/sub" <<'EOF'
	HOOK_EVENTS=()
	CUSTOM_VAR=""

	libsh_env_post_load() {
		HOOK_EVENTS+=("load:$1:$2")
		export LIBSH_PATH="/extra/$1:$LIBSH_PATH"
		CUSTOM_VAR="active-$1"
	}

	libsh_env_post_unload() {
		HOOK_EVENTS+=("unload:$1")
		CUSTOM_VAR=""
	}

	libsh-env load none >/dev/null 2>&1
	libsh-env load dir >/dev/null 2>&1
	path_after_dir="$LIBSH_PATH"
	var_after_dir="$CUSTOM_VAR"

	libsh-env load local >/dev/null 2>&1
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
	"load:dir:$CUSTOM_TREE,unload:dir,load:local:$LOCAL_TREE,unload:local|/extra/dir:$CUSTOM_TREE/lib|active-dir|/extra/local:$LOCAL_TREE/lib|empty" \
	"lifecycle hooks fire in order with expected mode/path arguments"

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

out="$(run_env_subshell "$FAKE_HOME" "$UPGRADE_TREE/sub" <<'EOF'
	libsh-env load dir 2>/dev/null
	printf "%s|%s|%s|%s" \
		"${LIBSH_ENV_VERSION:-}" \
		"${LIBSH_MODE:-}" \
		"${LIBSH_HOME:-}" \
		"${LIBSH_DIRTY:-0}"
EOF
)"
assert_eq "$out" "99.0.0|dir|$UPGRADE_TREE|0" \
	"load upgrades libsh-env in-place when target ships newer LIBSH_ENV_VERSION"

printf '\nSummary: %d passed, %d failed\n' "$PASS_COUNT" "$FAIL_COUNT"
(( FAIL_COUNT == 0 ))
