#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 Zenaan Harkness <queries@freedbms.net>
# SPDX-License-Identifier: GPL-3.0-or-later OR LGPL-3.0-or-later OR MIT

set -euo pipefail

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

mkdir -p "$SANDBOX/proj/lib/fs" "$SANDBOX/real_dir/nested" "$SANDBOX/-dash-dir"
cp "$PROJECT_ROOT/libsh.bash"       "$SANDBOX/proj/"
cp "$PROJECT_ROOT/lib/fs/path.bash" "$SANDBOX/proj/lib/fs/"

printf 'marker\n' > "$SANDBOX/real_dir/root.marker"
printf 'data\n'   > "$SANDBOX/real_dir/nested/target.txt"
printf 'dash\n'   > "$SANDBOX/-dash-dir/item.sh"
ln -s "$SANDBOX/real_dir/nested/target.txt" "$SANDBOX/link_file.txt"
ln -s "$SANDBOX/real_dir"                   "$SANDBOX/link_dir"

export LIBSH_HOME="$SANDBOX/proj"
unset LIBSH_PATH

run_path() {
	rc=0
	RUN_OUT="$({
		cat <<'EOF'
set -euo pipefail
. "$1/proj/libsh.bash"
libsh source fs/path
EOF
		printf '%s\n' "$1"
	} | bash -s -- "$SANDBOX" 2>&1)" || rc=$?
}

printf 'Running fs/path test suite...\n'

# ---------------------------------------------------------------------------
# Test 1: path_resolve handles symlinks, .. segments, dash-prefixed dirs, and CDPATH
# ---------------------------------------------------------------------------
# shellcheck disable=SC2016
run_path '
	canon_real="$(cd -P "$1/real_dir" && printf "%s" "$PWD")"
	path="" dir=""
	CDPATH="/tmp:/"

	path_resolve path "$1/link_file.txt"
	[[ "$path" == "$canon_real/nested/target.txt" ]] && printf "file_symlink=1\n"

	path_resolve dir "$1/link_dir/nested/.."
	[[ "$dir" == "$canon_real" ]] && printf "dir_symlink_dotdot=1\n"

	cd "$1"
	path_resolve path "-dash-dir/item.sh"
	[[ "$path" == */-dash-dir/item.sh ]] && printf "dash_dir=1\n"
'
assert_eq "1a. path_resolve test exits 0" "0" "$rc"
assert_eq "1b. path_resolve canonicalizes symlinks, .. segments, and leading-dash paths under CDPATH" \
	$'file_symlink=1\ndir_symlink_dotdot=1\ndash_dir=1' "$RUN_OUT"

# ---------------------------------------------------------------------------
# Test 2: Pure-Bash path_dir, path_base, path_ext, path_stem, and path_join
# ---------------------------------------------------------------------------
# shellcheck disable=SC2016
run_path '
	d="" b="" e="" s="" j=""
	path_dir  d "/usr/local/bin/fob/"
	path_base b "/usr/local/bin/fob/"
	path_ext  e "lib/core/msg.bash"
	path_stem s "lib/core/msg.bash"
	path_join j "/usr/local/" "share/libsh/" "libsh.bash"

	e_dot="unset" s_dot=""
	path_ext  e_dot "/home/zen/.bashrc"
	path_stem s_dot "/home/zen/.bashrc"

	printf "dir=%s\nbase=%s\next=%s\nstem=%s\njoin=%s\ndot_ext=[%s]\ndot_stem=%s\n" \
		"$d" "$b" "$e" "$s" "$j" "$e_dot" "$s_dot"
'
assert_eq "2a. Pure-Bash path manipulation helpers exit 0" "0" "$rc"
assert_eq "2b. path_dir, path_base, path_ext, path_stem, and path_join produce expected outputs" \
	$'dir=/usr/local/bin\nbase=fob\next=.bash\nstem=msg\njoin=/usr/local/share/libsh/libsh.bash\ndot_ext=[]\ndot_stem=.bashrc' \
	"$RUN_OUT"

# ---------------------------------------------------------------------------
# Test 3: path_walk_up and path_is_within
# ---------------------------------------------------------------------------
# shellcheck disable=SC2016
run_path '
	canon_real="$(cd -P "$1/real_dir" && printf "%s" "$PWD")"
	root=""
	path_walk_up root "$1/link_dir/nested" "root.marker"
	[[ "$root" == "$canon_real" ]] && printf "walk_ok=1\n"

	if path_walk_up root "$1/link_dir/nested" "nonexistent.marker" 2>/dev/null; then
		printf "walk_miss=0\n"
	else
		printf "walk_miss=1\n"
	fi

	path_is_within "$1/link_file.txt" "$1/real_dir" && printf "within_ok=1\n"
	if path_is_within "$1/real_dir_sibling" "$1/real_dir" 2>/dev/null; then
		printf "within_prefix_guard=0\n"
	else
		printf "within_prefix_guard=1\n"
	fi
'
assert_eq "3a. path_walk_up and path_is_within test exits 0" "0" "$rc"
assert_eq "3b. path_walk_up finds ancestor marker and path_is_within enforces directory boundaries" \
	$'walk_ok=1\nwalk_miss=1\nwithin_ok=1\nwithin_prefix_guard=1' "$RUN_OUT"

# ---------------------------------------------------------------------------
test_summary
