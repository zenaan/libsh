#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 Zenaan Harkness <queries@freedbms.net>
# SPDX-License-Identifier: GPL-3.0-or-later OR LGPL-3.0-or-later OR MIT

set -euo pipefail

# Bootstrap LibSH relative to this test script
_SELF="${BASH_SOURCE[0]}"
[[ -L "$_SELF" ]] && _SELF="$(command readlink -f -- "$_SELF")"
[[ "$_SELF" != */* ]] && _SELF="./$_SELF"
_TESTS_DIR="${_SELF%/*}"
# shellcheck source=/dev/null
. "${_TESTS_DIR}/../libsh.bash"
# shellcheck source=tests/_test_helpers.bash
. "${_TESTS_DIR}/_test_helpers.bash"
unset _SELF _TESTS_DIR

unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE

test_parse_args "$@"

libsh source core/trap vcs/ignore

TMP_SANDBOX="$(mktemp -d "${TMPDIR:-/tmp}/libsh-vcs-ignore-test.XXXXXX")"
_cleanup_sandbox() {
	[[ -n "${TMP_SANDBOX:-}" && -d "$TMP_SANDBOX" ]] && rm -rf -- "$TMP_SANDBOX"
}
trap_on_exit _cleanup_sandbox

# Helper: collect NUL-delimited stdout into a comma-separated string
collect_nul() {
	local -a items=()
	local item=""
	while IFS= read -r -d '' item; do
		items+=("$item")
	done
	local IFS=,
	printf '%s' "${items[*]}"
}

# Set up an isolated Git repository with .gitignore rules
REPO_DIR="$TMP_SANDBOX/repo"
mkdir -p "$REPO_DIR/lib/core" "$REPO_DIR/old"
git -C "$REPO_DIR" init -q
cat > "$REPO_DIR/.gitignore" <<'EOF'
*.swp
*~
old/
EOF

printf 'Running vcs/ignore test suite...\n'

# ---------------------------------------------------------------------------
# Test 1: Absolute paths under repo root
# ---------------------------------------------------------------------------
out="$(
	printf '%s\0' \
		"$REPO_DIR/lib/core/msg.bash" \
		"$REPO_DIR/lib/core/.msg.bash.swp" \
		"$REPO_DIR/lib/core/msg.bash~" \
		"$REPO_DIR/old/legacy.bash" \
		"$REPO_DIR/libsh.bash" \
		| vcs_filter_ignored "$REPO_DIR" \
		| collect_nul
)"
assert_eq "1. filters ignored absolute paths under repo root" \
	"$REPO_DIR/lib/core/msg.bash,$REPO_DIR/libsh.bash" \
	"$out"

# ---------------------------------------------------------------------------
# Test 2: Absolute paths under an exported/staged directory prefix ($2 != $1)
# ---------------------------------------------------------------------------
STAGED_DIR="$TMP_SANDBOX/staged-export"
mkdir -p "$STAGED_DIR/lib/core" "$STAGED_DIR/old"

out="$(
	printf '%s\0' \
		"$STAGED_DIR/lib/core/msg.bash" \
		"$STAGED_DIR/lib/core/.msg.bash.swp" \
		"$STAGED_DIR/old/legacy.bash" \
		| vcs_filter_ignored "$REPO_DIR" "$STAGED_DIR" \
		| collect_nul
)"
assert_eq "2. filters ignored paths under separate staged base_dir" \
	"$STAGED_DIR/lib/core/msg.bash" \
	"$out"

# ---------------------------------------------------------------------------
# Test 3: Relative paths without leading './' (e.g. lib/...)
# ---------------------------------------------------------------------------
out="$(
	printf '%s\0' \
		"lib/core/msg.bash" \
		"lib/core/.msg.bash.swp" \
		"old/legacy.bash" \
		"bin/check-libsh" \
		| vcs_filter_ignored "$REPO_DIR" \
		| collect_nul
)"
assert_eq "3. filters ignored relative paths without leading ./ and preserves format" \
	"lib/core/msg.bash,bin/check-libsh" \
	"$out"

# ---------------------------------------------------------------------------
# Test 4: Relative paths with leading './' (e.g. ./lib/...)
# ---------------------------------------------------------------------------
out="$(
	printf '%s\0' \
		"./lib/core/msg.bash" \
		"./lib/core/msg.bash~" \
		"./old/legacy.bash" \
		"./bin/check-libsh" \
		| vcs_filter_ignored "$REPO_DIR" "." \
		| collect_nul
)"
assert_eq "4. filters ignored relative paths with leading ./ and preserves format" \
	"./lib/core/msg.bash,./bin/check-libsh" \
	"$out"

# ---------------------------------------------------------------------------
# Test 5: Empty stdin returns 0 with empty output
# ---------------------------------------------------------------------------
out="$(printf '' | vcs_filter_ignored "$REPO_DIR" | collect_nul)"
assert_eq "5. empty stdin succeeds with empty stdout" "" "$out"

# ---------------------------------------------------------------------------
# Test 6: Non-VCS directory passes all paths through unchanged
# ---------------------------------------------------------------------------
PLAIN_DIR="$TMP_SANDBOX/not-a-repo"
mkdir -p "$PLAIN_DIR/old"

out="$(
	printf '%s\0' \
		"$PLAIN_DIR/lib/core/msg.bash" \
		"$PLAIN_DIR/lib/core/.msg.bash.swp" \
		"$PLAIN_DIR/old/legacy.bash" \
		| vcs_filter_ignored "$PLAIN_DIR" \
		| collect_nul
)"
assert_eq "6. non-VCS directory passes stream through unchanged" \
	"$PLAIN_DIR/lib/core/msg.bash,$PLAIN_DIR/lib/core/.msg.bash.swp,$PLAIN_DIR/old/legacy.bash" \
	"$out"

# ---------------------------------------------------------------------------
test_summary
