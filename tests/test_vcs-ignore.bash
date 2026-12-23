#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 Zenaan Harkness <queries@freedbms.net>
# SPDX-License-Identifier: GPL-3.0-or-later OR LGPL-3.0-or-later OR MIT

set -euo pipefail

# Bootstrap LibSH relative to this test script
_self="${BASH_SOURCE[0]}"
[[ -L "$_self" ]] && _self="$(readlink -f -- "$_self")"
[[ "$_self" != */* ]] && _self="./$_self"
. "${_self%/*}/../libsh.bash" && unset _self

libsh source core/trap vcs/ignore

PASS_COUNT=0
FAIL_COUNT=0

assert_eq() {
	local actual="$1"
	local expected="$2"
	local label="$3"
	if [[ "$actual" == "$expected" ]]; then
		printf '  [PASS]: %s\n' "$label"
		((PASS_COUNT += 1))
	else
		printf '  [FAIL]: %s (expected %q, got %q)\n' "$label" "$expected" "$actual" >&2
		((FAIL_COUNT += 1))
	fi
}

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

# ---------------------------------------------------------------------------
# 1. Absolute paths under repo root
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
assert_eq "$out" \
	"$REPO_DIR/lib/core/msg.bash,$REPO_DIR/libsh.bash" \
	"1. filters ignored absolute paths under repo root"

# ---------------------------------------------------------------------------
# 2. Absolute paths under an exported/staged directory prefix ($2 != $1)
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
assert_eq "$out" \
	"$STAGED_DIR/lib/core/msg.bash" \
	"2. filters ignored paths under separate staged base_dir"

# ---------------------------------------------------------------------------
# 3. Relative paths without leading './' (e.g. lib/...)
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
assert_eq "$out" \
	"lib/core/msg.bash,bin/check-libsh" \
	"3. filters ignored relative paths without leading ./ and preserves format"

# ---------------------------------------------------------------------------
# 4. Relative paths with leading './' (e.g. ./lib/...)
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
assert_eq "$out" \
	"./lib/core/msg.bash,./bin/check-libsh" \
	"4. filters ignored relative paths with leading ./ and preserves format"

# ---------------------------------------------------------------------------
# 5. Empty stdin returns 0 with empty output
# ---------------------------------------------------------------------------
out="$(printf '' | vcs_filter_ignored "$REPO_DIR" | collect_nul)"
assert_eq "$out" "" "5. empty stdin succeeds with empty stdout"

# ---------------------------------------------------------------------------
# 6. Non-VCS directory passes all paths through unchanged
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
assert_eq "$out" \
	"$PLAIN_DIR/lib/core/msg.bash,$PLAIN_DIR/lib/core/.msg.bash.swp,$PLAIN_DIR/old/legacy.bash" \
	"6. non-VCS directory passes stream through unchanged"

# ---------------------------------------------------------------------------
# Summary
# ---------------------------------------------------------------------------
printf 'Results: %d passed, %d failed\n\n' "$PASS_COUNT" "$FAIL_COUNT"
(( FAIL_COUNT == 0 ))
