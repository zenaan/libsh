#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 Zenaan Harkness <queries@freedbms.net>
# SPDX-License-Identifier: GPL-3.0-or-later OR LGPL-3.0-or-later OR MIT

set -euo pipefail

# Locate project root relative to this test script
_SELF="${BASH_SOURCE[0]}"
[[ -L "$_SELF" ]] && _SELF="$(readlink -f -- "$_SELF")"
[[ "$_SELF" != */* ]] && _SELF="./$_SELF"
PROJECT_ROOT="$(cd -P -- "${_SELF%/*}/.." && printf '%s' "$PWD")"

PASS_COUNT=0
FAIL_COUNT=0

assert_eq() {
	local desc="$1" expected="$2" actual="$3"
	if [[ "$expected" == "$actual" ]]; then
		printf '  [PASS] %s\n' "$desc"
		((PASS_COUNT += 1))
	else
		printf '  [FAIL] %s\n         expected: %q\n         actual:   %q\n' \
			"$desc" "$expected" "$actual" >&2
		((FAIL_COUNT += 1))
	fi
}

assert_contains() {
	local desc="$1" needle="$2" haystack="$3"
	if [[ "$haystack" == *"$needle"* ]]; then
		printf '  [PASS] %s\n' "$desc"
		((PASS_COUNT += 1))
	else
		printf '  [FAIL] %s\n         missing substring: %q\n         actual output:\n%s\n' \
			"$desc" "$needle" "$haystack" >&2
		((FAIL_COUNT += 1))
	fi
}

# Create isolated temp sandbox and clean up on exit
SANDBOX="$(mktemp -d)"
trap 'rm -rf -- "$SANDBOX"' EXIT

mkdir -p "$SANDBOX/proj/lib"
cp "$PROJECT_ROOT/libsh.bash" "$SANDBOX/proj/"

export LIBSH_HOME="$SANDBOX/proj"
unset LIBSH_PATH

# Runs snippet in an isolated child bash process, populating RUN_OUT and rc
run_libsh() {
	rc=0
	RUN_OUT="$(bash -c 'set -euo pipefail; . "'"$SANDBOX"'/proj/libsh.bash"; '"$1" 2>&1)" || rc=$?
}

printf 'Running circular dependency test suite...\n'

# 1. Direct self-dependency (self_loop -> self_loop)
cat > "$SANDBOX/proj/lib/self_loop.bash" <<'EOF'
libsh guard && return 0
libsh source self_loop
EOF

run_libsh 'libsh source self_loop'
assert_eq "1a. Direct self-dependency exits with status 1" "1" "$rc"
assert_contains "1b. Reports circular dependency error header" \
	"Circular dependency detected:" "$RUN_OUT"
assert_contains "1c. Reports self-loop import chain" \
	"self_loop.bash -> $SANDBOX/proj/lib/self_loop.bash" "$RUN_OUT"

# 2. Two-module cycle (alpha -> beta -> alpha)
cat > "$SANDBOX/proj/lib/alpha.bash" <<'EOF'
libsh guard && return 0
libsh source beta
EOF

cat > "$SANDBOX/proj/lib/beta.bash" <<'EOF'
libsh guard && return 0
libsh source alpha
EOF

run_libsh 'libsh source alpha'
assert_eq "2a. Two-step cycle exits with status 1" "1" "$rc"
assert_contains "2b. Reports full two-step import chain" \
	"alpha.bash -> $SANDBOX/proj/lib/beta.bash -> $SANDBOX/proj/lib/alpha.bash" "$RUN_OUT"

# 3. Relative import cycle (rel_a -> --rel rel_b -> --rel rel_a)
cat > "$SANDBOX/proj/lib/rel_a.bash" <<'EOF'
libsh guard && return 0
libsh source --rel rel_b
EOF

cat > "$SANDBOX/proj/lib/rel_b.bash" <<'EOF'
libsh guard && return 0
libsh source --rel rel_a
EOF

run_libsh 'libsh source rel_a'
assert_eq "3a. Relative import cycle exits with status 1" "1" "$rc"
assert_contains "3b. Reports full relative import chain" \
	"rel_a.bash -> $SANDBOX/proj/lib/rel_b.bash -> $SANDBOX/proj/lib/rel_a.bash" "$RUN_OUT"

# 4. Interactive stack cleanup after a failed circular load
RUN_OUT="$(
	bash -c '
		. "'"$SANDBOX"'/proj/libsh.bash"
		libsh source alpha 2>/dev/null || true
		printf "loading=%d stack=%d loaded=%d" \
			"${#_LIBSH_LOADING[@]}" "${#_LIBSH_LOAD_STACK[@]}" "${#_LIBSH_LOADED[@]}"
	'
)"
assert_eq "4. Active load stack and caches stay clean after cycle abort" \
	"loading=0 stack=0 loaded=0" "$RUN_OUT"

printf '\nSummary: %d passed, %d failed\n' "$PASS_COUNT" "$FAIL_COUNT"
(( FAIL_COUNT == 0 ))

