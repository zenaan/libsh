#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 Zenaan Harkness <queries@freedbms.net>
# SPDX-License-Identifier: GPL-3.0-or-later OR LGPL-3.0-or-later OR MIT

set -euo pipefail
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE

# Locate project root relative to this test script
_SELF="${BASH_SOURCE[0]}"
[[ -L "$_SELF" ]] && _SELF="$(command readlink -f -- "$_SELF")"
[[ "$_SELF" != */* ]] && _SELF="./$_SELF"
_TESTS_DIR="${_SELF%/*}"
_PROJECT_DIR="${_TESTS_DIR}/.."
[[ "$_PROJECT_DIR" == -* ]] && _PROJECT_DIR="./$_PROJECT_DIR"
PROJECT_ROOT="$(unset CDPATH; builtin cd -P "$_PROJECT_DIR" >/dev/null 2>&1 && builtin printf '%s' "$PWD")"
# shellcheck source=tests/_test_helpers.bash
. "$_TESTS_DIR/_test_helpers.bash"
unset _SELF _TESTS_DIR _PROJECT_DIR

test_parse_args "$@"

SANDBOX="$(mktemp -d)"
trap 'rm -rf -- "$SANDBOX"' EXIT

mkdir -p "$SANDBOX/proj/lib/vcs" "$SANDBOX/repo/sub" "$SANDBOX/plain"
cp "$PROJECT_ROOT/libsh.bash"        "$SANDBOX/proj/"
cp "$PROJECT_ROOT/lib/vcs/git.bash"  "$SANDBOX/proj/lib/vcs/"

# Create an isolated synthetic Git repository in $SANDBOX/repo
git -C "$SANDBOX/repo" init -q
git -C "$SANDBOX/repo" config user.email "test@example.com"
git -C "$SANDBOX/repo" config user.name "Test User"
printf 'hello\n' > "$SANDBOX/repo/file.txt"
git -C "$SANDBOX/repo" add file.txt
git -C "$SANDBOX/repo" commit -q -m "init"
git -C "$SANDBOX/repo" tag "v0.1.0"

export LIBSH_HOME="$SANDBOX/proj"
unset LIBSH_PATH

run_git() {
	rc=0
	RUN_OUT="$({
		cat <<'EOF'
set -euo pipefail
. "$1/proj/libsh.bash"
libsh source vcs/git
EOF
		printf '%s\n' "$1"
	} | bash -s -- "$SANDBOX" 2>&1)" || rc=$?
}

printf 'Running vcs/git test suite...\n'

# ---------------------------------------------------------------------------
# Test 1: vcs_git_root resolves repository root from subdirectory and fails outside Git
# ---------------------------------------------------------------------------
# shellcheck disable=SC2016
run_git '
	root=""
	expected_root="$(cd -P "$1/repo" && printf "%s" "$PWD")"
	vcs_git_root root "$1/repo/sub"
	if [[ "$root" == "$expected_root" ]]; then
		printf "root_ok=1\n"
	fi
	if vcs_git_root root "$1/plain" 2>/dev/null; then
		printf "outside_fail=0\n"
	else
		printf "outside_fail=1\n"
	fi
'
assert_eq "1a. vcs_git_root test exits 0" "0" "$rc"
assert_eq "1b. vcs_git_root resolves top-level repo from subdir and returns 1 outside Git" \
	$'root_ok=1\noutside_fail=1' "$RUN_OUT"

# ---------------------------------------------------------------------------
# Test 2: vcs_git_describe_suffix handles clean tag, dirty working tree, and commits ahead
# ---------------------------------------------------------------------------
# shellcheck disable=SC2016
run_git '
	sfx=""
	vcs_git_describe_suffix sfx "$1/repo" "v*"
	printf "clean=[%s]\n" "$sfx"

	printf "dirty\n" >> "$1/repo/file.txt"
	vcs_git_describe_suffix sfx "$1/repo" "v*"
	printf "dirty=[%s]\n" "$sfx"

	git -C "$1/repo" add file.txt
	git -C "$1/repo" commit -q -m "second"
	vcs_git_describe_suffix sfx "$1/repo" "v*"
	[[ "$sfx" == +1-g* ]] && printf "ahead=1\n"
'
assert_eq "2a. vcs_git_describe_suffix test exits 0" "0" "$rc"
assert_eq "2b. vcs_git_describe_suffix formats clean tag, -dirty, and +N-g<sha> accurately" \
	$'clean=[]\ndirty=[-dirty]\nahead=1' "$RUN_OUT"

# ---------------------------------------------------------------------------
test_summary
