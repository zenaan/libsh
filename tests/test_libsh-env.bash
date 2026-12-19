#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 Zenaan Harkness <queries@freedbms.net>
# SPDX-License-Identifier: GPL-3.0-or-later OR LGPL-3.0-or-later OR MIT

set -euo pipefail

# Bootstrap libsh relative to this test script (without polluting child subshells)
_self="${BASH_SOURCE[0]}"
[[ -L "$_self" ]] && _self="$(readlink -f -- "$_self")"
[[ "$_self" != */* ]] && _self="./$_self"
REPO_ROOT="$(cd -P -- "${_self%/*}/.." && printf '%s' "$PWD")"
unset _self

LIBSH_ENV_BIN="$REPO_ROOT/bin/libsh-env"
[[ -x "$LIBSH_ENV_BIN" ]] || {
	printf 'FATAL: missing executable %s\n' "$LIBSH_ENV_BIN" >&2
	exit 1
}

PASS=0
FAIL=0

assert_eq() {
	local label="$1" actual="$2" expected="$3"
	if [[ "$actual" == "$expected" ]]; then
		(( PASS += 1 ))
	else
		printf 'FAIL: %s\n  expected: %q\n  actual:   %q\n' "$label" "$expected" "$actual" >&2
		(( FAIL += 1 ))
	fi
}

assert_contains() {
	local label="$1" haystack="$2" needle="$3"
	if [[ "$haystack" == *"$needle"* ]]; then
		(( PASS += 1 ))
	else
		printf 'FAIL: %s\n  expected substring: %q\n  in output:          %q\n' "$label" "$needle" "$haystack" >&2
		(( FAIL += 1 ))
	fi
}

assert_rc() {
	local label="$1" actual_rc="$2" expected_rc="$3"
	if [[ "$actual_rc" -eq "$expected_rc" ]]; then
		(( PASS += 1 ))
	else
		printf 'FAIL: %s (expected rc=%d, got rc=%d)\n' "$label" "$expected_rc" "$actual_rc" >&2
		(( FAIL += 1 ))
	fi
}

# Create isolated sandbox with fake HOME, local install, and mock git repo
TMP_SANDBOX="$(mktemp -d "${TMPDIR:-/tmp}/test-libsh-env.XXXXXX")"
trap 'rm -rf -- "$TMP_SANDBOX"' EXIT

FAKE_HOME="$TMP_SANDBOX/home"
FAKE_LOCAL="$FAKE_HOME/.local/share/libsh"
FAKE_CUSTOM="$TMP_SANDBOX/custom-libsh"
FAKE_REPO="$TMP_SANDBOX/dev-repo"

mkdir -p "$FAKE_HOME" "$FAKE_LOCAL" "$FAKE_CUSTOM" "$FAKE_REPO/sub/dir"

# Copy real libsh.bash + lib/ into mock installs and dev repo
cp -a "$REPO_ROOT/libsh.bash" "$REPO_ROOT/lib" "$FAKE_LOCAL/"
cp -a "$REPO_ROOT/libsh.bash" "$REPO_ROOT/lib" "$FAKE_CUSTOM/"
cp -a "$REPO_ROOT/libsh.bash" "$REPO_ROOT/lib" "$FAKE_REPO/"

# Initialize mock Git repository in FAKE_REPO
git -C "$FAKE_REPO" init -q
git -C "$FAKE_REPO" config user.email "test@example.com"
git -C "$FAKE_REPO" config user.name "Test User"
git -C "$FAKE_REPO" add libsh.bash lib
git -C "$FAKE_REPO" commit -q -m "init"

# Helper to run a clean bash subshell from stdin with stripped LIBSH_* environment
run_clean_bash() {
	local workdir="$1"
	(
		cd -- "$workdir"
		env -i \
			HOME="$FAKE_HOME" \
			PATH="$PATH" \
			BASH_ENV="" \
			REPO_ROOT="$REPO_ROOT" \
			LIBSH_ENV_BIN="$LIBSH_ENV_BIN" \
			FAKE_CUSTOM="$FAKE_CUSTOM" \
			bash --noprofile --norc -s
	)
}

# 1. Direct execution (subprocess) behavior
out="" rc=0
out="$(run_clean_bash "$FAKE_HOME" <<'EOF' 2>&1
"$LIBSH_ENV_BIN"
EOF
)" || rc=$?
assert_rc "direct execution exits 1" "$rc" 1
assert_contains "direct execution explains sourcing" "$out" "executed as a subprocess"
assert_contains "direct execution prints usage" "$out" "Usage:"

out="" rc=0
out="$(run_clean_bash "$FAKE_HOME" <<'EOF'
"$LIBSH_ENV_BIN" version
EOF
)" || rc=$?
assert_rc "direct version exits 0" "$rc" 0
assert_contains "direct version prints semver" "$out" "0."

out="" rc=0
out="$(run_clean_bash "$FAKE_HOME" <<'EOF'
LIBSH_VERSION=0.3.0 LIBSH_DIRTY=1 LIBSH_HOME=/tmp/a LIBSH_PATH=/tmp/a/lib "$LIBSH_ENV_BIN" env
EOF
)" || rc=$?
assert_rc "direct env exits 0" "$rc" 0
assert_eq "direct env formats variables" "$out" "LIBSH_VERSION=0.3.0 LIBSH_DIRTY=1 LIBSH_HOME=/tmp/a LIBSH_PATH=/tmp/a/lib"

# 2. Sourced: auto mode outside repo falls back to local (~/.local/share/libsh)
out="$(run_clean_bash "$FAKE_HOME" <<'EOF'
. "$LIBSH_ENV_BIN"
libsh-env load auto
libsh-env env
EOF
)"
assert_contains "auto outside repo loads local LIBSH_HOME" "$out" "LIBSH_HOME=$FAKE_LOCAL"
assert_contains "auto outside repo starts clean (LIBSH_DIRTY=0)" "$out" "LIBSH_DIRTY=0"

# 3. Sourced: auto mode inside repo subdirectory resolves git root
out="$(run_clean_bash "$FAKE_REPO/sub/dir" <<'EOF'
. "$LIBSH_ENV_BIN"
libsh-env load auto
libsh-env env
EOF
)"
assert_contains "auto inside repo subdir loads git root" "$out" "LIBSH_HOME=$FAKE_REPO"
assert_contains "auto inside repo subdir starts clean" "$out" "LIBSH_DIRTY=0"

# 4. Sourced: explicit local mode overrides dev repo
out="$(run_clean_bash "$FAKE_REPO" <<'EOF'
. "$LIBSH_ENV_BIN"
libsh-env load local
libsh-env env
EOF
)"
assert_contains "load local inside dev repo uses local install" "$out" "LIBSH_HOME=$FAKE_LOCAL"

# 5. Sourced: custom directory path mode
out="$(run_clean_bash "$FAKE_HOME" <<'EOF'
. "$LIBSH_ENV_BIN"
libsh-env load "$FAKE_CUSTOM"
libsh-env env
EOF
)"
assert_contains "load custom dir sets LIBSH_HOME" "$out" "LIBSH_HOME=$FAKE_CUSTOM"

# 6. Hot-swap sets LIBSH_DIRTY=1 and updates LIBSH_HOME/LIBSH_PATH
out="$(run_clean_bash "$FAKE_REPO" <<'EOF'
. "$LIBSH_ENV_BIN"
libsh-env load dev
libsh-env load local 2>/dev/null
libsh-env env
EOF
)"
assert_contains "hot-swap updates LIBSH_HOME to local" "$out" "LIBSH_HOME=$FAKE_LOCAL"
assert_contains "hot-swap marks LIBSH_DIRTY=1" "$out" "LIBSH_DIRTY=1"

# 7. Unload clears LIBSH_* vars/functions, sets LIBSH_MODE=none and LIBSH_DIRTY=1, preserves libsh-env
out="$(run_clean_bash "$FAKE_REPO" <<'EOF'
. "$LIBSH_ENV_BIN"
libsh-env load dev
libsh source core/msg
err_file="$(mktemp)"
libsh-env unload 2>"$err_file"
printf "ERR=%s\n" "$(<"$err_file")"
rm -f -- "$err_file"
printf "MODE=%s\n" "${LIBSH_MODE:-}"
printf "FN_LIBSH=%s\n" "$(type -t libsh || echo unset)"
printf "FN_ENV=%s\n" "$(type -t libsh-env || echo unset)"
libsh-env env
EOF
)"
assert_contains "unload emits dirty warning" "$out" "declarations from previously loaded libraries will not be cleared"
assert_contains "unload exports LIBSH_MODE=none" "$out" "MODE=none"
assert_contains "unload removes libsh function" "$out" "FN_LIBSH=unset"
assert_contains "unload keeps libsh-env function" "$out" "FN_ENV=function"
assert_contains "unload clears LIBSH_HOME" "$out" "LIBSH_HOME= "

# 8. Inherited LIBSH_MODE=none starts clean without setting LIBSH_DIRTY=1
out="$(run_clean_bash "$FAKE_REPO" <<'EOF'
export LIBSH_MODE=none
. "$LIBSH_ENV_BIN"
libsh-env load "${LIBSH_MODE:-auto}"
libsh-env env
EOF
)"
assert_contains "LIBSH_MODE=none keeps LIBSH_HOME empty" "$out" "LIBSH_HOME= "
assert_contains "LIBSH_MODE=none does not mark LIBSH_DIRTY=1" "$out" "LIBSH_DIRTY=0"

# 9. Self-upgrade when target ships a newer LIBSH_ENV_VERSION
mkdir -p "$FAKE_CUSTOM/bin"
sed 's/^LIBSH_ENV_VERSION="[^"]*"/LIBSH_ENV_VERSION="99.0.0"/' "$LIBSH_ENV_BIN" > "$FAKE_CUSTOM/bin/libsh-env"
chmod +x "$FAKE_CUSTOM/bin/libsh-env"

out="$(run_clean_bash "$FAKE_HOME" <<'EOF'
. "$LIBSH_ENV_BIN"
err_file="$(mktemp)"
libsh-env load "$FAKE_CUSTOM" 2>"$err_file"
printf "UP_ERR=%s\n" "$(<"$err_file")"
rm -f -- "$err_file"
printf "NEW_VER=%s\n" "$(libsh-env version)"
EOF
)"
assert_contains "self-upgrade logs upgrade notice" "$out" "upgrading in-place"
assert_contains "self-upgrade updates function version to 99.0.0" "$out" "NEW_VER=99.0.0"

# 10. check-libsh aborts immediately when LIBSH_DIRTY=1
out="" rc=0
out="$(run_clean_bash "$REPO_ROOT" <<'EOF' 2>&1
LIBSH_DIRTY=1 "$REPO_ROOT/bin/check-libsh" --help
EOF
)" || rc=$?
assert_rc "check-libsh exits 1 when LIBSH_DIRTY=1" "$rc" 1
assert_contains "check-libsh explains LIBSH_DIRTY=1" "$out" "LIBSH_DIRTY=1"

printf 'test_libsh-env: %d passed, %d failed\n' "$PASS" "$FAIL"
(( FAIL == 0 ))
