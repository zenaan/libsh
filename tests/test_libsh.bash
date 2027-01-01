#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 Zenaan Harkness <queries@freedbms.net>
# SPDX-License-Identifier: GPL-3.0-or-later OR LGPL-3.0-or-later OR MIT

set -euo pipefail

# _______________ PART 1, sandbox setup:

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

EXPECTED_LIBSH_VERSION="0.5.2"

# Create isolated temp sandbox and clean up on exit
SANDBOX="$(mktemp -d)"
trap 'rm -rf -- "$SANDBOX"' EXIT

mkdir -p "$SANDBOX/proj/bin" "$SANDBOX/proj/lib/core" "$SANDBOX/proj/lib/audio" "$SANDBOX/ext_lib"

# Copy core libsh.bash into sandbox root (LIBSH_HOME) and mods/libs into lib/
cp "$PROJECT_ROOT/libsh.bash"         "$SANDBOX/proj/"
cp "$PROJECT_ROOT/lib/core/msg.bash"  "$SANDBOX/proj/lib/core/"

# Create sibling helper and parent library using libsh guard
cat > "$SANDBOX/proj/lib/audio/_codecs.bash" <<'EOF'
libsh guard && return 0
CODEC_LOAD_COUNT=$(( ${CODEC_LOAD_COUNT:-0} + 1 ))
codec_name() { printf 'opus'; }
EOF

cat > "$SANDBOX/proj/lib/audio/faderport.bash" <<'EOF'
libsh guard && return 0
AUDIO_LOAD_COUNT=$(( ${AUDIO_LOAD_COUNT:-0} + 1 ))
, source core/msg
, source --rel _codecs
audio_info() { msg_info "Codec:" "$(codec_name)"; }
EOF

# Create a >1 level deep module hierarchy (media/audio/dsp/eq.bash)
mkdir -p "$SANDBOX/proj/lib/media/audio/dsp"
cat > "$SANDBOX/proj/lib/media/audio/dsp/_filters.bash" <<'EOF'
libsh guard && return 0
eq_filter() { printf 'lowpass'; }
EOF

cat > "$SANDBOX/proj/lib/media/audio/dsp/eq.bash" <<'EOF'
libsh guard && return 0
EQ_LOAD_COUNT=$(( ${EQ_LOAD_COUNT:-0} + 1 ))
, source --rel _filters
eq_preset() { printf 'eq:%s' "$(eq_filter)"; }
EOF

# Create two libraries with identical basenames in different folders (core/utils.bash vs audio/utils.bash)
cat > "$SANDBOX/proj/lib/core/utils.bash" <<'EOF'
libsh guard && return 0
core_util() { printf 'core-util'; }
EOF

cat > "$SANDBOX/proj/lib/audio/utils.bash" <<'EOF'
libsh guard && return 0
audio_util() { printf 'audio-util'; }
EOF

# Create a POSIX .sh library using the canonical hierarchical guard variable
cat > "$SANDBOX/proj/lib/core/posix-only.sh" <<'EOF'
[ -n "${_LIBSH_GUARD_CORE_POSIX_ONLY:-}" ] && return 0
_LIBSH_GUARD_CORE_POSIX_ONLY=1
posix_fn() { printf 'posix-ok'; }
EOF

# Create a dual-extension library (.bash + .sh) to test library-stem collision warning
cat > "$SANDBOX/proj/lib/core/dual-lib.bash" <<'EOF'
libsh guard && return 0
dual_fn() { printf 'bash-impl'; }
EOF

cat > "$SANDBOX/proj/lib/core/dual-lib.sh" <<'EOF'
[ -n "${_LIBSH_GUARD_CORE_DUAL_LIB:-}" ] && return 0
_LIBSH_GUARD_CORE_DUAL_LIB=1
dual_fn() { printf 'sh-impl'; }
EOF

# Create a reloadable library to test libsh reload with libsh guard
cat > "$SANDBOX/proj/lib/core/reloadable.bash" <<'EOF'
libsh guard && return 0
reload_ver() { printf 'v1'; }
EOF

# Create an external library in LIBSH_PATH
cat > "$SANDBOX/ext_lib/ext-lib.bash" <<'EOF'
libsh guard && return 0
ext_hello() { printf 'hello-from-ext'; }
EOF

# Create non-shell assets and an override copy to test `libsh locate` and `--rel`
printf '# base python worker\n' > "$SANDBOX/proj/lib/audio/fob-bridge.py"
mkdir -p "$SANDBOX/ext_lib/audio"
printf '# override python worker\n' > "$SANDBOX/ext_lib/audio/fob-bridge.py"
printf 'raw-manifest-data\n' > "$SANDBOX/proj/lib/core/manifest"
printf '{"sibling":true}\n' > "$SANDBOX/proj/lib/audio/_settings.json"

cat > "$SANDBOX/proj/lib/audio/asset-caller.bash" <<'EOF'
libsh guard && return 0
locate_rel_json() { libsh locate --rel _settings.json; }
locate_rel_lib()  { libsh locate --rel _codecs; }
EOF

# Create an entry script exercising all features
cat > "$SANDBOX/proj/bin/app.bash" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
# shellcheck source=/dev/null
. "${LIBSH_HOME:-${XDG_DATA_HOME:-${HOME:+$HOME/.local/share}}/libsh}/libsh.bash" 2>/dev/null \
  || . "/opt/libsh/libsh.bash" \
  || exit 1

# Require libraries multiple times (both with and without extensions, via libsh and ',')
libsh source core/msg
, source audio/faderport.bash
, source core/msg.bash
libsh source --rel ../lib/audio/faderport

# Direct sourcing after libsh source must also be blocked by libsh guard
. "${LIBSH_HOME}/lib/audio/faderport.bash"

printf 'AUDIO_LOADS=%d CODEC_LOADS=%d\n' "$AUDIO_LOAD_COUNT" "$CODEC_LOAD_COUNT"
audio_info
msg_text "plain-stdout-line"

if [[ -n "${TEST_SAME_BASENAME:-}" ]]; then
	, source core/utils audio/utils
	printf 'UTILS=%s+%s\n' "$(core_util)" "$(audio_util)"
	printf 'GUARDS=%s,%s\n' "${_LIBSH_GUARD_CORE_UTILS:-0}" "${_LIBSH_GUARD_AUDIO_UTILS:-0}"
fi

if [[ -n "${TEST_DEEP:-}" ]]; then
	, source media/audio/dsp/eq
	, source media/audio/dsp/eq.bash
	printf 'DEEP=%s LOADS=%d GUARD=%s\n' \
		"$(eq_preset)" "$EQ_LOAD_COUNT" "${_LIBSH_GUARD_MEDIA_AUDIO_DSP_EQ:-0}"
fi

if [[ -n "${TEST_EXT:-}" ]]; then
	, source ext-lib
	printf 'EXT=%s\n' "$(ext_hello)"
fi

if [[ -n "${TEST_POSIX:-}" ]]; then
	, source core/posix-only
	printf 'POSIX=%s\n' "$(posix_fn)"
fi

if [[ -n "${TEST_STEM_WARN:-}" ]]; then
	, source core/dual-lib
	, source core/dual-lib.sh
	printf 'DUAL=%s\n' "$(dual_fn)"
fi

if [[ -n "${TEST_RELOAD:-}" ]]; then
	, source core/reloadable
	before="$(reload_ver)"
	# Modify the file on disk and reload it
	cat > "${LIBSH_HOME}/lib/core/reloadable.bash" <<'LIBEOF'
libsh guard && return 0
reload_ver() { printf 'v2'; }
LIBEOF
	libsh reload core/reloadable
	after="$(reload_ver)"
	printf 'RELOAD=%s->%s DIRTY=%s\n' "$before" "$after" "${LIBSH_DIRTY:-0}"
fi

if [[ -n "${TEST_LOCATE:-}" ]]; then
	, source audio/asset-caller
	printf 'LOC_PY=%s\n' "$(libsh locate audio/fob-bridge.py)"
	printf 'LOC_RAW=%s\n' "$(libsh locate core/manifest)"
	printf 'LOC_SH=%s\n' "$(libsh locate core/posix-only)"
	printf 'LOC_REL_JSON=%s\n' "$(locate_rel_json)"
	printf 'LOC_REL_LIB=%s\n' "$(locate_rel_lib)"
	if libsh locate does/not/exist.txt >/dev/null 2>&1; then
		printf 'LOC_MISSING=unexpected-ok\n'
	else
		printf 'LOC_MISSING=failed-cleanly\n'
	fi
fi

if [[ -n "${TEST_DIR_MOD:-}" ]]; then
	# Flat directory module import (`core` -> loads core/utils, skips _private files)
	, source core
	printf 'DIR_FLAT=%s\n' "$(core_util)"

	# Recursive module import (`-r media` -> loads media/audio/dsp/eq)
	libsh source -r media
	printf 'DIR_REC=%s\n' "$(eq_preset)"

	# Passing a library file (not a module directory) to `-r` must fail cleanly
	if libsh source -r core/msg >/dev/null 2>&1; then
		printf 'DIR_REC_FILE=unexpected-ok\n'
	else
		printf 'DIR_REC_FILE=failed-cleanly\n'
	fi
fi

if [[ -n "${TEST_TREE:-}" ]]; then
	libsh list loaded
	libsh list tree
fi
EOF
chmod +x "$SANDBOX/proj/bin/app.bash"

# Create dummy project metadata, completions, and executables for `libsh install` tests
mkdir -p "$SANDBOX/proj/docs" "$SANDBOX/proj/LICENSES" "$SANDBOX/proj/etc/templates"
printf '# LibSH Docs\n' > "$SANDBOX/proj/docs/README.md"
printf 'MIT License\n'  > "$SANDBOX/proj/LICENSES/MIT.txt"
printf '# completions\n'> "$SANDBOX/proj/etc/libsh.bash-completions"
printf '.bash\n.sh\n.py\n.txt\n' > "$SANDBOX/proj/etc/scannable-exts.conf"
printf '#!/usr/bin/env bash\n' > "$SANDBOX/proj/etc/templates/app-script-template.bash"
printf 'schema_version: 1\n' > "$SANDBOX/proj/etc/audio-example-config.yml"

cat > "$SANDBOX/proj/bin/zudio" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
_self="${BASH_SOURCE[0]}"
[[ -L "$_self" ]] && _self="$(readlink -f -- "$_self")"
[[ "$_self" != */* ]] && _self="./$_self"
if [[ -r "${_self%/*}/../libsh.bash" ]]; then
	. "${_self%/*}/../libsh.bash"
elif [[ -r "${_self%/*}/../share/libsh/libsh.bash" ]]; then
	. "${_self%/*}/../share/libsh/libsh.bash"
else
	exit 1
fi
unset _self
libsh source core/msg
msg_text "zudio-installed-ok"
EOF
chmod +x "$SANDBOX/proj/bin/zudio"

cat > "$SANDBOX/proj/bin/fob" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
printf 'fob-installed-ok\n'
EOF

chmod +x "$SANDBOX/proj/bin/zudio" "$SANDBOX/proj/bin/fob"


# _______________ PART 2, run tests

# Point LIBSH_HOME at the isolated sandbox for all test runs
export LIBSH_HOME="$SANDBOX/proj"
unset LIBSH_PATH

printf 'Running libsh end-to-end test suite...\n'

# ---------------------------------------------------------------------------
# Test 1: Direct execution from project root
# ---------------------------------------------------------------------------
out="$("$SANDBOX/proj/bin/app.bash" 2>&1)" || true
assert_contains "1. Direct execution runs cleanly" "plain-stdout-line" "$out"

# ---------------------------------------------------------------------------
# Test 2: Execution via 'bash app.bash' (no slash in $0 / BASH_SOURCE) from inside bin/
# ---------------------------------------------------------------------------
out="$(cd "$SANDBOX/proj/bin" && bash app.bash 2>&1)" || true
assert_contains "2. 'bash app.bash' without slash works" "plain-stdout-line" "$out"

# ---------------------------------------------------------------------------
# Test 3: Execution via symlinked binary in another directory
# ---------------------------------------------------------------------------
ln -s "$SANDBOX/proj/bin/app.bash" "$SANDBOX/symlinked-app"
out="$("$SANDBOX/symlinked-app" 2>&1)" || true
assert_contains "3. Symlinked binary resolves LIBSH_HOME" "plain-stdout-line" "$out"

# ---------------------------------------------------------------------------
# Test 4: Execution through a symlinked parent directory (both stdout & stderr piped)
# ---------------------------------------------------------------------------
ln -s "$SANDBOX/proj" "$SANDBOX/proj-link"
out="$("$SANDBOX/proj-link/bin/app.bash" 2>&1)" || true
assert_contains "4. Symlinked parent directory resolves cleanly" "plain-stdout-line" "$out"

# ---------------------------------------------------------------------------
# Test 5: Deduplication (each library parsed strictly once despite multiple requires + direct source)
# ---------------------------------------------------------------------------
assert_contains "5. Libraries sourced only once" "AUDIO_LOADS=1 CODEC_LOADS=1" "$out"

# Test 5b: Deeply nested (>1 level) library loading, relative helper, and hierarchical guard
out="$(TEST_DEEP=1 "$SANDBOX/proj/bin/app.bash" 2>&1)" || true
assert_contains "5b. Deep (>1 level) library loads with relative helper and guard" \
	"DEEP=eq:lowpass LOADS=1 GUARD=1" "$out"

# ---------------------------------------------------------------------------
# Test 6: Non-TTY pipe strips ANSI escape codes automatically
# ---------------------------------------------------------------------------
if [[ "$out" == *$'\033'* ]]; then
	assert_eq "6. Non-TTY output contains no ANSI escapes" "no-ansi" "has-ansi"
else
	assert_eq "6. Non-TTY output contains no ANSI escapes" "no-ansi" "no-ansi"
fi

# ---------------------------------------------------------------------------
# Test 7: Trailing whitespace stripped when optional args omitted
# ---------------------------------------------------------------------------
single_arg_out="$(bash -c '. "'"$SANDBOX"'/proj/libsh.bash"; , source core/msg; msg_info "OnlyOneArg"' 2>&1)"
assert_eq "7. No trailing whitespace on single-arg msg_info" "INFO:  OnlyOneArg" "$single_arg_out"

# ---------------------------------------------------------------------------
# Test 8: LIBSH_PATH lookup (with extensionless request)
# ---------------------------------------------------------------------------
out="$(LIBSH_PATH="$SANDBOX/proj/lib:$SANDBOX/ext_lib" TEST_EXT=1 "$SANDBOX/proj/bin/app.bash" 2>&1)" || true
assert_contains "8. LIBSH_PATH resolves external library" "EXT=hello-from-ext" "$out"

# ---------------------------------------------------------------------------
# Test 9: Introspection helpers (libsh list loaded & libsh list tree)
# ---------------------------------------------------------------------------
out="$(TEST_TREE=1 "$SANDBOX/proj/bin/app.bash" 2>&1)" || true
assert_contains "9a. libsh list loaded reports 3 loaded libraries" "Loaded libraries (3):" "$out"
assert_contains "9b. Full dependency graph records app -> msg edge" "app.bash -> $SANDBOX/proj/lib/core/msg.bash" "$out"
assert_contains "9c. Full dependency graph records audio -> msg edge" "faderport.bash -> $SANDBOX/proj/lib/core/msg.bash" "$out"

# Test 9d & 9e: `libsh list` is flat by default and shows nested (>1 level) libraries only with `-r|--recurse`
out_nested="$(TEST_TREE=1 TEST_DEEP=1 "$SANDBOX/proj/bin/app.bash" 2>&1)" || true
if [[ "$out_nested" == *"media/audio/dsp/eq.bash"* ]]; then
	assert_eq "9d. libsh list . omits deeply nested libraries by default (without -r)" "flat-only" "recursed-by-default"
else
	assert_eq "9d. libsh list . omits deeply nested libraries by default (without -r)" "flat-only" "flat-only"
fi

out_nested_rec="$(LIBSH_HOME="$SANDBOX/proj" bash -c '. "'"$SANDBOX"'/proj/libsh.bash"; , . media/audio/dsp/eq; libsh ls -r loaded')" || true
assert_contains "9e. libsh ls -r loaded includes deeply nested libraries" "media/audio/dsp/eq.bash" "$out_nested_rec"

# Test 9f, 9g & 9h: `libsh list` optional module/prefix filtering with relative depth rules
out_pfx_exact="$(LIBSH_HOME="$SANDBOX/proj" bash -c '. "'"$SANDBOX"'/proj/libsh.bash"; , . core/msg media/audio/dsp/eq; libsh ls . media/audio/dsp')"
assert_contains "9f-1. libsh ls . <prefix> includes libraries directly inside <prefix>" "media/audio/dsp/eq.bash" "$out_pfx_exact"
assert_contains "9f-2. libsh ls . <prefix> includes sibling helpers inside <prefix>" "media/audio/dsp/_filters.bash" "$out_pfx_exact"
if [[ "$out_pfx_exact" == *"core/msg.bash"* ]]; then
	assert_eq "9f-3. libsh ls . <prefix> excludes libraries outside <prefix>" "filtered" "leaked-core-msg"
else
	assert_eq "9f-4. libsh ls . <prefix> excludes libraries outside <prefix>" "filtered" "filtered"
fi

out_pfx_shallow="$(LIBSH_HOME="$SANDBOX/proj" bash -c '. "'"$SANDBOX"'/proj/libsh.bash"; , . core/msg media/audio/dsp/eq; libsh ls . media')"
if [[ "$out_pfx_shallow" == *"media/audio/dsp/eq.bash"* ]]; then
	assert_eq "9g-1. libsh ls . <parent_prefix> omits deeper sub-modules without -r" "shallow-only" "recursed-under-prefix"
else
	assert_eq "9g-2. libsh ls . <parent_prefix> omits deeper sub-modules without -r" "shallow-only" "shallow-only"
fi

# Test 9i & 9j: `libsh list -0|--null` emits raw NUL-delimited paths without headers
out_ls_nul="$(LIBSH_HOME="$SANDBOX/proj" bash -c '
	. "'"$SANDBOX"'/proj/libsh.bash"
	, . core/msg core/utils
	mapfile -d "" -t items < <(libsh ls -0 loaded)
	printf "N=%d|0=%s|1=%s\n" "${#items[@]}" "${items[0]##*/}" "${items[1]##*/}"
')"
assert_eq "9i. libsh ls -0 loaded emits raw NUL-delimited paths without headers" \
	"N=2|0=msg.bash|1=utils.bash" "$out_ls_nul"

rc=0
bash -c '. "'"$SANDBOX"'/proj/libsh.bash"; libsh ls -0 tree' >/dev/null 2>&1 || rc=$?
assert_eq "9j. libsh ls -0 rejects non-loaded subcommands (tree/paths) with code 1" "1" "$rc"

out_pfx_rec="$(LIBSH_HOME="$SANDBOX/proj" bash -c '. "'"$SANDBOX"'/proj/libsh.bash"; , . core/msg media/audio/dsp/eq; libsh ls -r . media')"
assert_contains "9h. libsh ls -r . <parent_prefix> includes nested sub-modules under <parent_prefix>" "media/audio/dsp/eq.bash" "$out_pfx_rec"

# ---------------------------------------------------------------------------
# Test 10: Extensionless .sh POSIX fallback inference (when no .bash exists)
# ---------------------------------------------------------------------------
out="$(TEST_POSIX=1 "$SANDBOX/proj/bin/app.bash" 2>&1)" || true
assert_contains "10. Extensionless source falls back to .sh when no .bash exists" "POSIX=posix-ok" "$out"

# Test 11 & 12: .bash takes precedence over .sh, and stem collision warns and skips .sh
out="$(TEST_STEM_WARN=1 "$SANDBOX/proj/bin/app.bash" 2>&1)" || true
assert_contains "11. Cross-extension stem collision emits warning" "WARN:  libsh skipping" "$out"
assert_contains "12. Extensionless source prefers .bash over .sh and preserves it" "DUAL=bash-impl" "$out"

# ---------------------------------------------------------------------------
# Test 13: Interactive library hot-reloading via libsh reload (with libsh guard)
# ---------------------------------------------------------------------------
out="$(TEST_RELOAD=1 "$SANDBOX/proj/bin/app.bash" 2>&1)" || true
assert_contains "13. libsh reload hot-reloads updated function and sets LIBSH_DIRTY=1" "RELOAD=v1->v2 DIRTY=1" "$out"

# Test 13b & 13c: `libsh reload --core` / `libsh` and `libsh reload --all` preserve registries and reload core + libraries
cp -r "$SANDBOX/proj" "$SANDBOX/reload_proj"
out="$(LIBSH_HOME="$SANDBOX/reload_proj" bash -c '
	set -euo pipefail
	. "'"$SANDBOX"'/reload_proj/libsh.bash"
	, . core/utils
	# Bump LIBSH_VERSION inside isolated copy to verify core reload picks up changes
	sed -i "s/^LIBSH_VERSION=\"[^\"]*\"/LIBSH_VERSION=\"99.9.9-core\"/" "'"$SANDBOX"'/reload_proj/libsh.bash"
	libsh reload libsh 2>&1
	printf "CORE_RELOAD=%s|COUNT=%d|DIRTY=%s\n" "$LIBSH_VERSION" "${#_LIBSH_LOAD_ORDER[@]}" "${LIBSH_DIRTY:-0}"

	# Modify core/utils.bash on disk and run `libsh reload --all` (must reload core AND loaded libs)
	sed -i "s/^LIBSH_VERSION=\"[^\"]*\"/LIBSH_VERSION=\"99.9.10-all\"/" "'"$SANDBOX"'/reload_proj/libsh.bash"
	cat > "'"$SANDBOX"'/reload_proj/lib/core/utils.bash" <<'\''LIBEOF'\''
libsh guard && return 0
core_util() { printf "core-util-v2"; }
LIBEOF
	libsh reload --all 2>&1
	printf "ALL_RELOAD=%s|%s|COUNT=%d\n" "$LIBSH_VERSION" "$(core_util)" "${#_LIBSH_LOAD_ORDER[@]}"
')"
assert_contains "13b. libsh reload libsh reloads libsh.bash in-place, sets LIBSH_DIRTY=1, and preserves load order" \
	"CORE_RELOAD=99.9.9-core|COUNT=1|DIRTY=1" "$out"
assert_contains "13c. libsh reload --all reloads both libsh.bash core and all loaded libraries" \
	"ALL_RELOAD=99.9.10-all|core-util-v2|COUNT=1" "$out"

# Test 14 & 15: Same-basename libraries across different folders get distinct hierarchical guards
out="$(TEST_SAME_BASENAME=1 "$SANDBOX/proj/bin/app.bash" 2>&1)" || true
assert_contains "14. Same-basename libraries in different folders both load" "UTILS=core-util+audio-util" "$out"
assert_contains "15. Hierarchical guard variables set independently" "GUARDS=1,1" "$out"

# ---------------------------------------------------------------------------
# Test 16: Asset, module and library path resolution via `libsh locate` (LIBSH_PATH precedence, extensions, --rel, missing)
# ---------------------------------------------------------------------------
out="$(LIBSH_PATH="$SANDBOX/ext_lib:$SANDBOX/proj/lib" TEST_LOCATE=1 "$SANDBOX/proj/bin/app.bash" 2>&1)" || true
assert_contains "16a. libsh locate respects LIBSH_PATH override order" "LOC_PY=$SANDBOX/ext_lib/audio/fob-bridge.py" "$out"
assert_contains "16b. libsh locate resolves extensionless raw assets" "LOC_RAW=$SANDBOX/proj/lib/core/manifest" "$out"
assert_contains "16c. libsh locate falls back to .sh for extensionless libraries" "LOC_SH=$SANDBOX/proj/lib/core/posix-only.sh" "$out"
assert_contains "16d. libsh locate --rel resolves sibling asset" "LOC_REL_JSON=$SANDBOX/proj/lib/audio/_settings.json" "$out"
assert_contains "16e. libsh locate --rel resolves sibling library" "LOC_REL_LIB=$SANDBOX/proj/lib/audio/_codecs.bash" "$out"
assert_contains "16f. libsh locate returns non-zero on missing asset" "LOC_MISSING=failed-cleanly" "$out"

# Test 16g-16k: `libsh locate -f|--fuzzy` and `-i|--ignore-case`
out_fzy_one="$(LIBSH_PATH="$SANDBOX/ext_lib:$SANDBOX/proj/lib" bash -c '. "'"$SANDBOX"'/proj/libsh.bash"; , locate -r -f fob-bridge.py')"
assert_eq "16g. libsh locate -r -f finds asset by basename and respects LIBSH_PATH shadow precedence" \
	"$SANDBOX/ext_lib/audio/fob-bridge.py" "$out_fzy_one"

out_fzy_multi="$(LIBSH_PATH="$SANDBOX/ext_lib:$SANDBOX/proj/lib" bash -c '. "'"$SANDBOX"'/proj/libsh.bash"; , locate -r --fuzzy utils')"
assert_contains "16h-1. libsh locate -r --fuzzy returns matching audio/utils.bash" "$SANDBOX/proj/lib/audio/utils.bash" "$out_fzy_multi"
assert_contains "16h-2. libsh locate -r --fuzzy returns matching core/utils.bash" "$SANDBOX/proj/lib/core/utils.bash" "$out_fzy_multi"

rc=0
bash -c '. "'"$SANDBOX"'/proj/libsh.bash"; , locate -f FOB-BRIDGE' >/dev/null 2>&1 || rc=$?
assert_eq "16i. libsh locate -f is case-sensitive by default (exits 2 on case mismatch)" "2" "$rc"

out_fzy_icase="$(LIBSH_PATH="$SANDBOX/ext_lib:$SANDBOX/proj/lib" bash -c '. "'"$SANDBOX"'/proj/libsh.bash"; , locate -r -f -i FOB-BRIDGE')"
assert_eq "16j. libsh locate -r -f -i matches case-insensitively" "$SANDBOX/ext_lib/audio/fob-bridge.py" "$out_fzy_icase"

rc=0
bash -c '. "'"$SANDBOX"'/proj/libsh.bash"; , locate --rel -f fob-bridge.py' >/dev/null 2>&1 || rc=$?
assert_eq "16k. libsh locate rejects combining --rel and -f|--fuzzy with code 1" "1" "$rc"

# Test 16l: `libsh locate -0|--null` emits NUL-terminated paths for mapfile -d ""
out_loc_nul="$(LIBSH_PATH="$SANDBOX/ext_lib:$SANDBOX/proj/lib" bash -c '
	. "'"$SANDBOX"'/proj/libsh.bash"
	mapfile -d "" -t matches < <(libsh locate -0 -r --fuzzy utils)
	printf "N=%d|0=%s|1=%s\n" "${#matches[@]}" "${matches[0]}" "${matches[1]}"
')"
assert_eq "16l. libsh locate -0 -r -f emits NUL-terminated paths for mapfile -d ''" \
	"N=2|0=$SANDBOX/proj/lib/audio/utils.bash|1=$SANDBOX/proj/lib/core/utils.bash" "$out_loc_nul"

out_fzy_mod="$(LIBSH_PATH="$SANDBOX/ext_lib:$SANDBOX/proj/lib" bash -c '. "'"$SANDBOX"'/proj/libsh.bash"; , locate audio -f')"
assert_eq "16m. libsh locate -f matches top-level module directories in flat mode" \
	"$SANDBOX/ext_lib/audio" "$out_fzy_mod"

# Test 16n-16p: `libsh locate -E|--regex`
out_loc_re="$(LIBSH_PATH="$SANDBOX/ext_lib:$SANDBOX/proj/lib" bash -c '. "'"$SANDBOX"'/proj/libsh.bash"; , locate -r -E "^audio/.*\.py$"')"
assert_eq "16n. libsh locate -r -E matches POSIX extended regular expressions" \
	"$SANDBOX/ext_lib/audio/fob-bridge.py" "$out_loc_re"

out_loc_re_icase="$(LIBSH_PATH="$SANDBOX/ext_lib:$SANDBOX/proj/lib" bash -c '
	. "'"$SANDBOX"'/proj/libsh.bash"
	shopt -u nocasematch
	res="$(, locate -r -E -i "^AUDIO/.*\.PY$")"
	leaked="no"
	shopt -q nocasematch && leaked="yes"
	printf "%s|leaked=%s\n" "$res" "$leaked"
')"
assert_eq "16o. libsh locate -r -E -i matches case-insensitively without leaking nocasematch" \
	"$SANDBOX/ext_lib/audio/fob-bridge.py|leaked=no" "$out_loc_re_icase"

rc=0
bash -c '. "'"$SANDBOX"'/proj/libsh.bash"; , locate -E "["' >/dev/null 2>&1 || rc=$?
assert_eq "16p. libsh locate -E exits with code 1 on invalid regex syntax" "1" "$rc"

# ---------------------------------------------------------------------------
# Test 17: Directory module sourcing (flat & -r|--recurse)
# ---------------------------------------------------------------------------
out="$(TEST_DIR_MOD=1 "$SANDBOX/proj/bin/app.bash" 2>&1)" || true
assert_contains "17a. Flat directory module import loads libraries in folder" "DIR_FLAT=core-util" "$out"
assert_contains "17b. Recursive module import (-r) traverses subdirectories" "DIR_REC=eq:lowpass" "$out"
assert_contains "17c. Recursive flag (-r) rejects non-directory library file" "DIR_REC_FILE=failed-cleanly" "$out"

# ---------------------------------------------------------------------------
# Test 18: Circular dependency detection and load-stack cleanup
# ---------------------------------------------------------------------------
cat > "$SANDBOX/proj/lib/alpha.bash" <<'EOF'
libsh guard && return 0
libsh source beta
EOF
cat > "$SANDBOX/proj/lib/beta.bash" <<'EOF'
libsh guard && return 0
libsh source alpha
EOF

rc=0
out="$(bash -c 'set -euo pipefail; . "'"$SANDBOX"'/proj/libsh.bash"; libsh source alpha' 2>&1)" || rc=$?
assert_eq "18a. Circular dependency exits with status 3" "3" "$rc"
assert_contains "18b. Reports circular dependency chain" \
	"alpha.bash -> $SANDBOX/proj/lib/beta.bash -> $SANDBOX/proj/lib/alpha.bash" "$out"

out="$(bash -c '. "'"$SANDBOX"'/proj/libsh.bash"; libsh source alpha 2>/dev/null || true; printf "%d:%d:%d" "${#_LIBSH_LOADING[@]}" "${#_LIBSH_LOAD_STACK[@]}" "${#_LIBSH_LOADED[@]}"')"
assert_eq "18c. Active load stack and caches stay clean after cycle abort" "0:0:0" "$out"

# ---------------------------------------------------------------------------
# Test 19: libsh install & uninstall (component selection, DESTDIR, manifest, cleanup)
# ---------------------------------------------------------------------------
printf '#!/usr/bin/env bash\nLIBSH_ENV_VERSION="0.6.1"\necho libsh-env-installed-ok\n' > "$SANDBOX/proj/bin/libsh-env"
chmod +x "$SANDBOX/proj/bin/libsh-env"

# 19a. Dry-run does not create files
out="$(bash -c '. "'"$SANDBOX"'/proj/libsh.bash"; libsh install --dry-run --prefix "'"$SANDBOX"'/prefix" core' 2>&1)"
assert_contains "19a. install --dry-run previews file installation" "[dry-run] install -p -Dm0644" "$out"
assert_eq "19b. install --dry-run leaves target directory uncreated" "missing" "$([[ -e "$SANDBOX/prefix" ]] && echo exists || echo missing)"

# 19c. Component install (`zudio` installs core + zudio, omits fob) with DESTDIR staging
install_out="$(bash -c '. "'"$SANDBOX"'/proj/libsh.bash"; libsh install --prefix /opt/libsh --destdir "'"$SANDBOX"'/stage" zudio')"
cur_ver="$(bash -c '. "'"$SANDBOX"'/proj/libsh.bash"; printf "%s" "$LIBSH_VERSION"')"
assert_contains "19c-msg. Fresh install message includes libsh-env, LibSH version, components, and file count" \
	"New install (libsh-env 0.6.1, LibSH ${cur_ver} [core zudio]). Installed " "$install_out"
assert_eq "19c-zudio. DESTDIR+PREFIX installs zudio executable" "yes" "$([[ -x "$SANDBOX/stage/opt/libsh/bin/zudio" ]] && echo yes || echo no)"
assert_eq "19d. Component filter omits unselected fob binary" "no" "$([[ -e "$SANDBOX/stage/opt/libsh/bin/fob" ]] && echo yes || echo no)"
assert_eq "19e. Core library installed under share/libsh" "yes" "$([[ -r "$SANDBOX/stage/opt/libsh/share/libsh/libsh.bash" ]] && echo yes || echo no)"
assert_eq "19e-templates. Template installed under share/libsh/etc/templates" "yes" \
	"$([[ -r "$SANDBOX/stage/opt/libsh/share/libsh/etc/templates/app-script-template.bash" ]] && echo yes || echo no)"
src_mtime="$(date -u -r "$SANDBOX/proj/libsh.bash" +%s)"
dst_mtime="$(date -u -r "$SANDBOX/stage/opt/libsh/share/libsh/libsh.bash" +%s)"
assert_eq "19e-mtime. Installed files preserve source modification timestamps" "$src_mtime" "$dst_mtime" 

# 19f. Manifest records libsh-env header, version header, components header, and target paths without DESTDIR prefix
manifest_content="$(<"$SANDBOX/stage/opt/libsh/share/libsh/.libsh-manifest")"
assert_contains "19f-env. Manifest records libsh-env version header" "# libsh-env: 0.6.1" "$manifest_content"
assert_contains "19f-ver. Manifest records version header" "# version: ${cur_ver}" "$manifest_content"
assert_contains "19f-comp. Manifest records components header" "# components: core zudio" "$manifest_content"
assert_contains "19f. Manifest records target path without DESTDIR" "/opt/libsh/bin/zudio" "$manifest_content"
assert_contains "19f-conf. Manifest records installed etc/audio-example-config.yml" \
	"/opt/libsh/share/libsh/etc/audio-example-config.yml" "$manifest_content"
assert_contains "19f-templates. Manifest records installed template path" \
	"/opt/libsh/share/libsh/etc/templates/app-script-template.bash" "$manifest_content"
assert_contains "19f-scannable. Manifest records installed scannable-exts.conf path" \
	"/opt/libsh/share/libsh/etc/scannable-exts.conf" "$manifest_content"

# 19g. Installed zudio resolves share/libsh/libsh.bash via relative bootstrap with LIBSH_HOME unset
out="$(env -u LIBSH_HOME -u LIBSH_PATH "$SANDBOX/stage/opt/libsh/bin/zudio" 2>&1)"
assert_eq "19g. Installed binary runs with LIBSH_HOME and LIBSH_PATH unset" "zudio-installed-ok" "$out"

# 19h. Reinstall, upgrade, downgrade rejection, and --force downgrade
reinstall_nodest_out="$(HOME="$SANDBOX/stage" bash -c '. "'"$SANDBOX"'/proj/libsh.bash"; libsh install core' 2>&1)"
assert_not_contains "19h-nodest. Reinstall without DESTDIR emits no uninstall error" "FATAL:" "$reinstall_nodest_out"

reinstall_out="$(bash -c '. "'"$SANDBOX"'/proj/libsh.bash"; libsh install --prefix /opt/libsh --destdir "'"$SANDBOX"'/stage" zudio')"
assert_contains "19h-reinstall. Reinstalling same version reports reinstall message" \
	"Reinstalling (libsh-env 0.6.1, LibSH ${cur_ver} [core zudio]). Installed " "$reinstall_out"

printf '#!/usr/bin/env bash\nLIBSH_ENV_VERSION="0.7.0"\necho libsh-env-installed-ok\n' > "$SANDBOX/proj/bin/libsh-env"
sed -i 's/^LIBSH_VERSION="[^"]*"/LIBSH_VERSION="99.0.0"/' "$SANDBOX/proj/libsh.bash"
upgrade_out="$(bash -c '. "'"$SANDBOX"'/proj/libsh.bash"; libsh install --prefix /opt/libsh --destdir "'"$SANDBOX"'/stage" all')"
assert_contains "19h-upgrade. Upgrading reports old -> new versions and component transition" \
	"Upgrading (libsh-env 0.6.1 -> 0.7.0, LibSH ${cur_ver} -> 99.0.0 [core zudio -> core zudio fob]). Installed " "$upgrade_out"

sed -i "s/^LIBSH_VERSION=\"[^\"]*\"/LIBSH_VERSION=\"${cur_ver}\"/" "$SANDBOX/proj/libsh.bash"
rc=0
downgrade_err="$(bash -c '. "'"$SANDBOX"'/proj/libsh.bash"; libsh install --prefix /opt/libsh --destdir "'"$SANDBOX"'/stage" core' 2>&1)" || rc=$?
assert_eq "19h-downgrade-fail. Downgrade without --force exits non-zero" "1" "$rc"
assert_contains "19h-downgrade-msg. Downgrade error instructs using -f|--force" \
	"refusing to downgrade (libsh-env 0.7.0, LibSH 99.0.0 -> ${cur_ver}) (use -f|--force to override)" "$downgrade_err"

printf '#!/usr/bin/env bash\nLIBSH_ENV_VERSION="0.6.1"\necho libsh-env-installed-ok\n' > "$SANDBOX/proj/bin/libsh-env"
downgrade_ok="$(bash -c '. "'"$SANDBOX"'/proj/libsh.bash"; libsh install --force --prefix /opt/libsh --destdir "'"$SANDBOX"'/stage" core')"
assert_contains "19h-downgrade-force. Downgrade with --force succeeds and reports transition" \
	"Downgrading (libsh-env 0.7.0 -> 0.6.1, LibSH 99.0.0 -> ${cur_ver} [core zudio fob -> core]). Installed " "$downgrade_ok"

printf '#!/usr/bin/env bash\nLIBSH_ENV_VERSION="0.6.2"\necho libsh-env-installed-ok\n' > "$SANDBOX/proj/bin/libsh-env"
env_only_upgrade="$(bash -c '. "'"$SANDBOX"'/proj/libsh.bash"; libsh install --prefix /opt/libsh --destdir "'"$SANDBOX"'/stage" core')"
assert_contains "19h-env-upgrade. Upgrading libsh-env alone reports Upgrading" \
	"Upgrading (libsh-env 0.6.1 -> 0.6.2, LibSH ${cur_ver} [core]). Installed " "$env_only_upgrade"

assert_eq "19h-downgrade-prune. Downgrading to core removes stale zudio and fob binaries" "no" \
	"$([[ -e "$SANDBOX/stage/opt/libsh/bin/zudio" || -e "$SANDBOX/stage/opt/libsh/bin/fob" ]] && echo yes || echo no)"

# 19i. Uninstall removes all installed files and prunes empty directories
bash -c '. "'"$SANDBOX"'/proj/libsh.bash"; libsh uninstall --prefix /opt/libsh --destdir "'"$SANDBOX"'/stage"' >/dev/null
assert_eq "19i-bin. Uninstall removes libsh-env binary" "no" "$([[ -e "$SANDBOX/stage/opt/libsh/bin/libsh-env" ]] && echo yes || echo no)"
assert_eq "19i-dir. Uninstall removes share/libsh directory tree" "no" "$([[ -d "$SANDBOX/stage/opt/libsh/share/libsh" ]] && echo yes || echo no)"

# 19j. Stale in-memory version check aborts with WARN unless --force is passed
rc=0
stale_warn="$(bash -c '. "'"$SANDBOX"'/proj/libsh.bash"; LIBSH_VERSION="0.0.1"; libsh install --prefix /opt/libsh --destdir "'"$SANDBOX"'/stage" core' 2>&1)" || rc=$?
assert_eq "19j-fail. libsh install aborts with code 1 when in-memory libsh.bash is older than on-disk" "1" "$rc"
assert_contains "19j-msg. Stale version warning suggests reload and -f|--force" "use -f|--force to install anyway without reloading" "$stale_warn"

# ---------------------------------------------------------------------------
# Test 20: `help` and `version` accepted in any position before `--` (while preserving `install`/`uninstall` help)
# ---------------------------------------------------------------------------
out="$(bash -c '. "'"$SANDBOX"'/proj/libsh.bash"; libsh source --help; , . core/msg -h')"
assert_contains "20a. libsh source --help / -h prints source-specific usage" "Usage: libsh source|." "$out"

out="$(bash -c '. "'"$SANDBOX"'/proj/libsh.bash"; libsh ls help; libsh ls paths -h')"
assert_contains "20b. libsh ls help / -h prints list-specific usage and subcommands" "Usage: libsh list|ls" "$out"

out="$(bash -c '. "'"$SANDBOX"'/proj/libsh.bash"; libsh install --help')"
assert_contains "20c. libsh install --help prints install-specific usage" "Usage: libsh install [--prefix DIR]" "$out"

out="$(bash -c '. "'"$SANDBOX"'/proj/libsh.bash"; libsh uninstall help')"
assert_contains "20d. libsh uninstall help prints uninstall-specific usage" "Usage: libsh uninstall [--prefix DIR]" "$out"

out="$(bash -c '. "'"$SANDBOX"'/proj/libsh.bash"; libsh search utils help; libsh doc core/msg -h; libsh status core/msg help')"
assert_contains "20e-1. libsh search help prints search usage" "Usage: libsh search" "$out"
assert_contains "20e-2. libsh doc -h prints doc|info usage" "Usage: libsh doc|info" "$out"
assert_contains "20e-3. libsh status help prints status usage" "Usage: libsh status" "$out"

rc=0
bash -c '. "'"$SANDBOX"'/proj/libsh.bash"; libsh locate -- help' >/dev/null 2>&1 || rc=$?
assert_eq "20f. '--' stops help interception and treats 'help' as a literal target (exits 2)" "2" "$rc"

out="$(bash -c '. "'"$SANDBOX"'/proj/libsh.bash"; libsh --version')"
assert_eq "20g. libsh --version prints expected version string" "$EXPECTED_LIBSH_VERSION" "$out"

# ---------------------------------------------------------------------------
# Test 21: `bin/check-libsh` auto-dispatches test paths to `test` mode and non-test paths to `lint` mode
# ---------------------------------------------------------------------------
mkdir -p "$SANDBOX/proj/tests"
cat > "$SANDBOX/proj/tests/test_auto_dispatch.bash" <<'EOF'
#!/usr/bin/env bash
printf 'AUTO_DISPATCH_TEST_RAN\n'
EOF
chmod +x "$SANDBOX/proj/tests/test_auto_dispatch.bash"

cat > "$SANDBOX/proj/bin/sample_tool" <<'EOF'
#!/usr/bin/env bash
printf 'ok\n'
EOF
chmod +x "$SANDBOX/proj/bin/sample_tool"

out="$(cd "$SANDBOX/proj" && env -u LIBSH_DIRTY "$PROJECT_ROOT/bin/check-libsh" tests/test_auto_dispatch.bash 2>&1)"
assert_contains "21a. check-libsh tests/<test_name> auto-dispatches to test mode" "AUTO_DISPATCH_TEST_RAN" "$out"

out="$(cd "$SANDBOX/proj" && env -u LIBSH_DIRTY "$PROJECT_ROOT/bin/check-libsh" bin/sample_tool 2>&1)"
if [[ "$out" == *"AUTO_DISPATCH_TEST_RAN"* ]]; then
	assert_eq "21b. check-libsh <non-test> does not run test suites" "no-test-run" "ran-tests"
else
	assert_eq "21b. check-libsh <non-test> defaults to lint mode" "lint-only" "lint-only"
fi

cat > "$SANDBOX/proj/bin/multi_import_tool" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
. "${LIBSH_HOME}/libsh.bash"
, . core/utils audio/utils
printf '%s %s\n' "$(core_util)" "$(audio_util)"
EOF
chmod +x "$SANDBOX/proj/bin/multi_import_tool"

if command -v shellcheck >/dev/null 2>&1; then
	rm -f -- "$SANDBOX/proj/lib/alpha.bash" "$SANDBOX/proj/lib/beta.bash"
	sc_rc=0
	sc_out="$(unset CDPATH; builtin cd -P "$SANDBOX/proj" && LIBSH_HOME="$SANDBOX/proj" LIBSH_PATH="$SANDBOX/proj/lib" "$PROJECT_ROOT/bin/shellcheck" bin/multi_import_tool 2>&1)" || sc_rc=$?
	assert_eq "21c. bin/shellcheck passes with 0 warnings on multi-argument 'libsh source a b' imports${sc_out:+ ($sc_out)}" "0" "$sc_rc"
fi

# ---------------------------------------------------------------------------
# Test 22: `libsh list paths` displays LIBSH_PATH search order, module, asset & library origins, and shadowed overrides
# ---------------------------------------------------------------------------
mkdir -p "$SANDBOX/ext_lib/core"
cat > "$SANDBOX/ext_lib/core/utils.bash" <<'EOF'
libsh guard && return 0
core_util() { printf 'ext-override-util'; }
EOF

out="$(LIBSH_PATH="$SANDBOX/ext_lib:$SANDBOX/proj/lib" bash -c '. "'"$SANDBOX"'/proj/libsh.bash"; , . core/utils core/msg; libsh list paths')"
assert_contains "22a. libsh list paths lists LIBSH_PATH entries in order" "1. $SANDBOX/ext_lib" "$out"
assert_contains "22b. libsh list paths shows winning LIBSH_PATH origin for overridden library" "core/utils.bash  [$SANDBOX/ext_lib]" "$out"
assert_contains "22c. libsh list paths reports shadowed lower-priority library" "(shadows $SANDBOX/proj/lib/core/utils.bash)" "$out"
assert_contains "22d. libsh list paths shows default LIBSH_PATH origin for non-overridden library" "core/msg.bash  [$SANDBOX/proj/lib]" "$out"

out_multi="$(LIBSH_PATH="$SANDBOX/ext_lib:$SANDBOX/proj/lib" bash -c '. "'"$SANDBOX"'/proj/libsh.bash"; , . core/utils core/msg; libsh ls paths tree')"
assert_contains "22e. libsh ls accepts multiple subcommands in requested order" "Loaded library origins (2):" "$out_multi"
assert_contains "22f. libsh ls paths tree includes dependency graph section" "Dependency graph (2 edges):" "$out_multi"

out_all="$(LIBSH_PATH="$SANDBOX/ext_lib:$SANDBOX/proj/lib" bash -c '. "'"$SANDBOX"'/proj/libsh.bash"; , . core/utils core/msg; libsh ls all')"
assert_contains "22g. libsh ls all prints loaded, paths, and tree sections" "Loaded libraries (2):" "$out_all"

# ---------------------------------------------------------------------------
# Test 23: Optional module, asset & library loading (`-o` | `--optional` | `--if-exists`)
# ---------------------------------------------------------------------------
out="$(bash -c '
	set -euo pipefail
	. "'"$SANDBOX"'/proj/libsh.bash"
	, . -o does/not/exist core/utils also/missing
	printf "OPT_OK=%s\n" "$(core_util)"
' 2>&1)"
assert_eq "23a. libsh source -o skips missing libraries and loads existing ones" "OPT_OK=core-util" "$out"

out="$(bash -c '
	set -euo pipefail
	. "'"$SANDBOX"'/proj/libsh.bash"
	libsh source --optional -r no_such_module_dir
	printf "OPT_REC_OK=1\n"
' 2>&1)"
assert_eq "23b. libsh source --optional -r skips missing directory modules" "OPT_REC_OK=1" "$out"

cat > "$SANDBOX/proj/lib/core/opt_caller.bash" <<'EOF'
libsh guard && return 0
, . --rel -o _no_such_sibling
opt_caller_fn() { printf 'rel-opt-ok'; }
EOF

out="$(bash -c '
	set -euo pipefail
	. "'"$SANDBOX"'/proj/libsh.bash"
	, . core/opt_caller
	printf "OPT_REL_OK=%s\n" "$(opt_caller_fn)"
' 2>&1)"
assert_eq "23c. libsh source --rel -o skips missing sibling helper" "OPT_REL_OK=rel-opt-ok" "$out"

cat > "$SANDBOX/proj/lib/core/broken_opt.bash" <<'EOF'
libsh guard && return 0
return 1
EOF

rc=0
bash -c '
	set -euo pipefail
	. "'"$SANDBOX"'/proj/libsh.bash"
	, . -o core/broken_opt
' >/dev/null 2>&1 || rc=$?
assert_eq "23d. libsh source -o still fails with code 4 when an existing optional file errors on source" "4" "$rc"

# ---------------------------------------------------------------------------
# Test 24: Structured exit codes (1=usage/args, 2=not found, 3=circular dep, 4=source crash)
# ---------------------------------------------------------------------------
rc=0; bash -c '. "'"$SANDBOX"'/proj/libsh.bash"; libsh --unknown-flag' >/dev/null 2>&1 || rc=$?
assert_eq "24a. Invalid CLI option exits with code 1" "1" "$rc"

rc=0; bash -c '. "'"$SANDBOX"'/proj/libsh.bash"; libsh source no/such/lib' >/dev/null 2>&1 || rc=$?
assert_eq "24b. Missing library on source exits with code 2" "2" "$rc"

rc=0; bash -c '. "'"$SANDBOX"'/proj/libsh.bash"; libsh locate no/such/asset.txt' >/dev/null 2>&1 || rc=$?
assert_eq "24c. Missing asset on locate exits with code 2" "2" "$rc"

rc=0; bash -c '. "'"$SANDBOX"'/proj/libsh.bash"; libsh reload no/such/lib' >/dev/null 2>&1 || rc=$?
assert_eq "24d. Missing library on reload exits with code 2" "2" "$rc"

# ---------------------------------------------------------------------------
# Test 25: Minimum version requirement assertions (`libsh version --min` & `libsh min-version`)
# ---------------------------------------------------------------------------
out_ver_ok="$(bash -c '. "'"$SANDBOX"'/proj/libsh.bash"; libsh version --min 0.1.0; , min-version "$LIBSH_VERSION"' 2>&1)"
assert_eq "25a. libsh version --min and min-version succeed silently when satisfied" "" "$out_ver_ok"

rc=0
err_ver_low="$(bash -c '. "'"$SANDBOX"'/proj/libsh.bash"; libsh version --min 99.0.0' 2>&1)" || rc=$?
assert_eq "25b-1. libsh version --min exits 1 when loaded version is older" "1" "$rc"
assert_contains "25b-2. libsh version --min prints clear requirement diagnostic" \
	"FATAL: libsh: requires LibSH >= 99.0.0" "$err_ver_low"

rc=0
bash -c '. "'"$SANDBOX"'/proj/libsh.bash"; libsh min-version 99.0.0' >/dev/null 2>&1 || rc=$?
assert_eq "25c. libsh min-version exits 1 when loaded version is older" "1" "$rc"

rc=0
bash -c '. "'"$SANDBOX"'/proj/libsh.bash"; libsh version --min' >/dev/null 2>&1 || rc=$?
assert_eq "25d. libsh version --min without argument exits 1" "1" "$rc"

# ---------------------------------------------------------------------------
# Test 26: Position-independent options across all subcommands (`source`, `locate`, `list`, `reload`, `install`, `uninstall`, `version`)
# ---------------------------------------------------------------------------
out_pos="$(LIBSH_PATH="$SANDBOX/ext_lib:$SANDBOX/proj/lib" bash -c '
	set -euo pipefail
	. "'"$SANDBOX"'/proj/libsh.bash"

	# 1. source: trailing -o and -r
	, . core/utils missing/opt_lib -o
	, . media -r
	printf "SRC=%s|%s\n" "$(core_util)" "$(eq_preset)"

	# 2. locate: trailing -f -i
	printf "LOC=%s\n" "$(, locate FOB-BRIDGE -f -i -r)"

	# 3. list: trailing -r after subcommand & prefix
	ls_out="$(, ls loaded media -r)"
	[[ "$ls_out" == *"media/audio/dsp/eq.bash"* ]] && printf "LS=ok\n"

	# 4. version: trailing --min
	, version 0.1.0 --min
	printf "VER=ok\n"

	# 5. install / uninstall: trailing flags after component/manifest
	, install core --prefix /opt/libsh --destdir "'"$SANDBOX"'/pos-stage" >/dev/null
	, uninstall "'"$SANDBOX"'/pos-stage/opt/libsh/share/libsh/.libsh-manifest" --destdir "'"$SANDBOX"'/pos-stage" --quiet
	printf "INST=ok\n"
' 2>&1)"
assert_contains "26a. source accepts trailing -o and -r flags" "SRC=ext-override-util|eq:lowpass" "$out_pos"
assert_contains "26b. locate accepts trailing -f -i flags" "LOC=$SANDBOX/ext_lib/audio/fob-bridge.py" "$out_pos"
assert_contains "26c. list accepts trailing -r flag after subcommand and prefix" "LS=ok" "$out_pos"
assert_contains "26d. version accepts trailing --min flag" "VER=ok" "$out_pos"
assert_contains "26e. install and uninstall accept trailing flags" "INST=ok" "$out_pos"

# ---------------------------------------------------------------------------
# Test 27: `libsh locate` and `libsh locate -f` are flat by default and recurse only with `-r|--recurse`
# ---------------------------------------------------------------------------
rc=0
bash -c 'LIBSH_PATH="'"$SANDBOX"'/proj/lib"; . "'"$SANDBOX"'/proj/libsh.bash"; , locate -f fob-bridge.py' >/dev/null 2>&1 || rc=$?
assert_eq "27a. libsh locate -f is flat by default (omits subdirectory files without -r)" "2" "$rc"

rc=0
bash -c 'LIBSH_PATH="'"$SANDBOX"'/proj/lib"; . "'"$SANDBOX"'/proj/libsh.bash"; , locate fob-bridge.py' >/dev/null 2>&1 || rc=$?
assert_eq "27b. libsh locate is flat by default (omits subdirectory files without -r)" "2" "$rc"

out_loc_rec="$(LIBSH_PATH="$SANDBOX/ext_lib:$SANDBOX/proj/lib" bash -c '. "'"$SANDBOX"'/proj/libsh.bash"; , locate fob-bridge.py -r')"
assert_eq "27c. libsh locate <basename> -r resolves nested asset respecting LIBSH_PATH order" \
	"$SANDBOX/ext_lib/audio/fob-bridge.py" "$out_loc_rec"

out_loc_deep="$(LIBSH_PATH="$SANDBOX/proj/lib" bash -c '. "'"$SANDBOX"'/proj/libsh.bash"; , locate dsp/eq -r')"
assert_eq "27d. libsh locate <subpath> -r resolves nested library with extension inference" \
	"$SANDBOX/proj/lib/media/audio/dsp/eq.bash" "$out_loc_deep"

out_loc_dir_rec="$(LIBSH_PATH="$SANDBOX/proj/lib" bash -c '. "'"$SANDBOX"'/proj/libsh.bash"; , locate dsp -r')"
assert_eq "27e. libsh locate <subdir> -r resolves nested module/asset directory" \
	"$SANDBOX/proj/lib/media/audio/dsp" "$out_loc_dir_rec"

# ---------------------------------------------------------------------------
# Test 28: Module, asset & library introspection (`libsh doc` / `libsh info`)
# ---------------------------------------------------------------------------
cat > "$SANDBOX/proj/lib/core/documented.bash" <<'EOF'
# @file core/documented.bash
# @brief Documented test library for introspection.
# @description Longer description explaining documented.bash behavior.
# @example
#   libsh source core/documented
#   doc_greet "LibSH"

libsh guard && return 0

# @description Public greeting helper.
# @example
#   doc_greet "LibSH"
# @arg $1 string Target name.
# @stdout Formatted greeting line.
# @exitcode 0 Always succeeds.
doc_greet() {
	printf 'hello %s\n' "${1:-world}"
}

_doc_internal() {
	return 0
}
EOF

out_doc_sum="$(bash -c '. "'"$SANDBOX"'/proj/libsh.bash"; libsh doc core/documented')"
assert_contains "28a. libsh doc prints @brief summary" "Brief:  Documented test library for introspection." "$out_doc_sum"
assert_contains "28b. libsh doc shows not-loaded status before sourcing" "(not loaded)" "$out_doc_sum"
assert_contains "28c. libsh doc lists public functions and hides _private functions by default" "Funcs:  doc_greet" "$out_doc_sum"
assert_not_contains "28d. libsh doc omits _private functions without -a" "_doc_internal" "$out_doc_sum"

out_doc_full="$(bash -c '. "'"$SANDBOX"'/proj/libsh.bash"; , . core/documented; libsh info core/documented --full -a')"
assert_contains "28e. libsh info --full shows loaded status after sourcing" "(loaded)" "$out_doc_full"
assert_contains "28f. libsh info --full includes @description" "Desc:   Longer description explaining documented.bash behavior." "$out_doc_full"
assert_contains "28g. libsh info --full -a includes _private functions" "_doc_internal()" "$out_doc_full"
assert_contains "28h. libsh info --full prints function @arg metadata" "arg:  \$1 string Target name." "$out_doc_full"
assert_contains "28i. libsh info --full prints function @exitcode metadata" "exit: 0 Always succeeds." "$out_doc_full"

out_doc_core="$(bash -c '. "'"$SANDBOX"'/proj/libsh.bash"; libsh doc libsh -v')"
assert_contains "28j. libsh doc libsh -v introspects libsh.bash itself" "File:   libsh.bash" "$out_doc_core"
assert_contains "28k. libsh doc libsh -v includes libsh() function documentation" "libsh()" "$out_doc_core"

out_doc_dir="$(bash -c '. "'"$SANDBOX"'/proj/libsh.bash"; libsh info core')"
assert_contains "28l. libsh info <module_dir> lists member libraries and @brief lines" "documented.bash" "$out_doc_dir"
assert_contains "28m. libsh info <module_dir> renders member @brief text" "Documented test library for introspection." "$out_doc_dir"

rc=0
bash -c '. "'"$SANDBOX"'/proj/libsh.bash"; libsh doc no/such/library' >/dev/null 2>&1 || rc=$?
assert_eq "28n. libsh doc exits with code 2 when library is not found" "2" "$rc"

out_doc_media_flat="$(bash -c '. "'"$SANDBOX"'/proj/libsh.bash"; libsh doc media -v')"
assert_not_contains "28o. libsh doc <dir> -v is flat by default (omits nested sub-modules without -r)" "dsp/eq.bash" "$out_doc_media_flat"

out_doc_media_rec="$(bash -c '. "'"$SANDBOX"'/proj/libsh.bash"; libsh doc media -r')"
assert_contains "28p. libsh doc <dir> -r traverses nested sub-modules recursively" "audio/dsp/eq.bash" "$out_doc_media_rec"

out_doc_dir_v="$(bash -c '. "'"$SANDBOX"'/proj/libsh.bash"; libsh doc core -v')"
assert_contains "28q. libsh doc <dir> -v expands member @description" "Desc:   Longer description explaining documented.bash behavior." "$out_doc_dir_v"
assert_contains "28r. libsh doc <dir> -v expands member public functions" "Funcs: doc_greet" "$out_doc_dir_v"

out_doc_merge="$(LIBSH_PATH="$SANDBOX/ext_lib:$SANDBOX/proj/lib" bash -c '. "'"$SANDBOX"'/proj/libsh.bash"; libsh doc core')"
assert_contains "28s. libsh doc <dir> merges libraries from lower-priority LIBSH_PATH roots" \
	"documented.bash" "$out_doc_merge"
assert_contains "28t. libsh doc <dir> includes overridden libraries from higher-priority root" \
	"utils.bash" "$out_doc_merge"

# Test 28u-28x: Asset shdoc headers (.py) & binary hardening
cat > "$SANDBOX/proj/lib/audio/documented-worker.py" <<'EOF'
# SPDX-FileCopyrightText: 2026 Zenaan Harkness <queries@freedbms.net>
# @file audio/documented-worker.py
# @version 2.1.0
# @brief Python worker asset with shdoc metadata.

def fake_fn_not_parsed():
    pass
EOF

out_doc_py="$(bash -c '. "'"$SANDBOX"'/proj/libsh.bash"; libsh doc audio/documented-worker.py')"
assert_contains "28u-1. libsh doc extracts @brief from allow-listed .py asset" \
	"Python worker asset with shdoc metadata." "$out_doc_py"
assert_not_contains "28u-2. libsh doc does not extract shell functions from non-shell assets" \
	"Funcs:" "$out_doc_py"
assert_contains "28u-3. libsh doc extracts @version from allow-listed .py asset" \
	"File:   audio/documented-worker.py (v2.1.0)" "$out_doc_py"

out_st_py="$(bash -c '. "'"$SANDBOX"'/proj/libsh.bash"; libsh status audio/documented-worker.py -d')"
assert_contains "28v. libsh status -d displays @version and @brief for .py asset" \
	"v2.1.0  Python worker asset with shdoc metadata." "$out_st_py"

# Disallowed extension (.bin) and spoofed .py containing NUL byte must not be scanned
printf '# @brief Should not scan .bin\n\x00\x01\x02' > "$SANDBOX/proj/lib/audio/raw.bin"
out_doc_bin="$(bash -c '. "'"$SANDBOX"'/proj/libsh.bash"; libsh doc audio/raw.bin')"
assert_not_contains "28w. libsh doc skips disallowed binary extensions" \
	"Should not scan .bin" "$out_doc_bin"

printf '# @brief Spoofed binary with .py extension\n\x00\x01\x02' > "$SANDBOX/proj/lib/audio/spoofed.py"
out_doc_spoof="$(bash -c '. "'"$SANDBOX"'/proj/libsh.bash"; libsh doc audio/spoofed.py')"
assert_not_contains "28x. libsh doc rejects binary NUL/control bytes even on allow-listed extensions" \
	"Spoofed binary" "$out_doc_spoof"

# Test 28y: `libsh doc <dir> -A|--assets`
out_doc_assets_def="$(bash -c '. "'"$SANDBOX"'/proj/libsh.bash"; libsh doc audio')"
assert_not_contains "28y-1. libsh doc <dir> omits non-shell assets by default" \
	"documented-worker.py" "$out_doc_assets_def"

out_doc_assets="$(bash -c '. "'"$SANDBOX"'/proj/libsh.bash"; libsh doc audio -A')"
assert_contains "28y-2. libsh doc <dir> -A includes non-shell assets and @brief" \
	"Python worker asset with shdoc metadata." "$out_doc_assets"

# Test 28z: `libsh doc <dir> -0|--null`
out_doc_nul="$(bash -c '
	. "'"$SANDBOX"'/proj/libsh.bash"
	mapfile -d "" -t items < <(libsh doc core -0)
	printf "N=%d|first=%s\n" "${#items[@]}" "${items[0]##*/}"
')"
assert_contains "28z. libsh doc <dir> -0 emits NUL-delimited canonical member paths" "N=" "$out_doc_nul"

out_doc_ex="$(bash -c '. "'"$SANDBOX"'/proj/libsh.bash"; libsh doc core/documented -v')"
assert_contains "28aa. libsh doc -v renders file-level @example block" \
	"Example:" "$out_doc_ex"
assert_contains "28ab. libsh doc -v renders function-level @example block" \
	"    example:" "$out_doc_ex"
assert_contains "28ac. libsh doc -v preserves indented example code" \
	"      doc_greet \"LibSH\"" "$out_doc_ex"

# ---------------------------------------------------------------------------
# Test 29: Module, asset & library discovery across LIBSH_PATH (`libsh search`)
# ---------------------------------------------------------------------------
out_srch_flat="$(LIBSH_PATH="$SANDBOX/ext_lib:$SANDBOX/proj/lib" bash -c '. "'"$SANDBOX"'/proj/libsh.bash"; libsh search')"
assert_contains "29a. libsh search lists top-level libraries in LIBSH_PATH" "ext-lib.bash" "$out_srch_flat"
assert_not_contains "29b. libsh search is flat by default (omits subdirectory modules without -r)" "core/documented.bash" "$out_srch_flat"

out_srch_rec="$(LIBSH_PATH="$SANDBOX/ext_lib:$SANDBOX/proj/lib" bash -c '. "'"$SANDBOX"'/proj/libsh.bash"; libsh search -r')"
assert_contains "29c. libsh search -r includes nested subdirectory libraries" "core/documented.bash" "$out_srch_rec"
assert_contains "29d. libsh search -r includes deeply nested libraries" "media/audio/dsp/eq.bash" "$out_srch_rec"
assert_not_contains "29e. libsh search -r excludes _private helpers by default" "_codecs.bash" "$out_srch_rec"

out_srch_all="$(LIBSH_PATH="$SANDBOX/ext_lib:$SANDBOX/proj/lib" bash -c '. "'"$SANDBOX"'/proj/libsh.bash"; libsh search -r -a')"
assert_contains "29f. libsh search -r -a includes _private helpers" "audio/_codecs.bash" "$out_srch_all"

out_srch_doc="$(LIBSH_PATH="$SANDBOX/ext_lib:$SANDBOX/proj/lib" bash -c '. "'"$SANDBOX"'/proj/libsh.bash"; libsh search documented -r -d')"
assert_contains "29g. libsh search -d attaches @brief summary" "Documented test library for introspection." "$out_srch_doc"

out_srch_verb="$(LIBSH_PATH="$SANDBOX/ext_lib:$SANDBOX/proj/lib" bash -c '. "'"$SANDBOX"'/proj/libsh.bash"; libsh search utils -r -v')"
assert_contains "29h. libsh search -v displays winning LIBSH_PATH origin" "core/utils.bash  [$SANDBOX/ext_lib]" "$out_srch_verb"
assert_contains "29i. libsh search -v displays shadowed lower-priority libraries" "(shadows $SANDBOX/proj/lib/core/utils.bash)" "$out_srch_verb"

out_srch_icase="$(LIBSH_PATH="$SANDBOX/ext_lib:$SANDBOX/proj/lib" bash -c '. "'"$SANDBOX"'/proj/libsh.bash"; libsh search DOCUMENTED -r -i -d')"
assert_contains "29j. libsh search -i matches case-insensitively with trailing flags" "core/documented.bash" "$out_srch_icase"

out_srch_nul="$(LIBSH_PATH="$SANDBOX/ext_lib:$SANDBOX/proj/lib" bash -c '
	. "'"$SANDBOX"'/proj/libsh.bash"
	mapfile -d "" -t found < <(libsh search utils -r -0)
	printf "N=%d|0=%s\n" "${#found[@]}" "${found[0]}"
')"
assert_eq "29k. libsh search -0 emits NUL-delimited canonical paths" \
	"N=2|0=$SANDBOX/ext_lib/core/utils.bash" "$out_srch_nul"

rc=0
bash -c '. "'"$SANDBOX"'/proj/libsh.bash"; libsh search -0 -d' >/dev/null 2>&1 || rc=$?
assert_eq "29l. libsh search -0 rejects -d|--doc with code 1" "1" "$rc"

rc=0
bash -c '. "'"$SANDBOX"'/proj/libsh.bash"; libsh search does_not_exist_anywhere -r' >/dev/null 2>&1 || rc=$?
assert_eq "29m. libsh search exits with code 2 when query matches nothing" "2" "$rc"

# Test 29n-29p: `libsh search -E|--regex`
out_srch_re="$(LIBSH_PATH="$SANDBOX/ext_lib:$SANDBOX/proj/lib" bash -c '. "'"$SANDBOX"'/proj/libsh.bash"; libsh search -r -E "^core/(msg|utils)\.bash$"')"
assert_contains "29n-1. libsh search -r -E matches core/msg.bash" "core/msg.bash" "$out_srch_re"
assert_contains "29n-2. libsh search -r -E matches core/utils.bash" "core/utils.bash" "$out_srch_re"
assert_not_contains "29n-3. libsh search -r -E excludes non-matching libraries" "core/documented.bash" "$out_srch_re"

out_srch_re_icase="$(LIBSH_PATH="$SANDBOX/ext_lib:$SANDBOX/proj/lib" bash -c '
	. "'"$SANDBOX"'/proj/libsh.bash"
	shopt -u nocasematch
	res="$(libsh search -r -E -i "^CORE/DOCUMENTED\.BASH$")"
	leaked="no"
	shopt -q nocasematch && leaked="yes"
	printf "%s|leaked=%s\n" "$res" "$leaked"
')"
assert_contains "29o-1. libsh search -r -E -i matches case-insensitively" "core/documented.bash" "$out_srch_re_icase"
assert_contains "29o-2. libsh search -r -E -i does not leak nocasematch" "|leaked=no" "$out_srch_re_icase"

rc=0
bash -c '. "'"$SANDBOX"'/proj/libsh.bash"; libsh search -E "["' >/dev/null 2>&1 || rc=$?
assert_eq "29p. libsh search -E exits with code 1 on invalid regex syntax" "1" "$rc"

# Test 29q-29r: `libsh search -A|--assets` and `-f|--fuzzy`
out_srch_assets="$(LIBSH_PATH="$SANDBOX/ext_lib:$SANDBOX/proj/lib" bash -c '. "'"$SANDBOX"'/proj/libsh.bash"; libsh search fob-bridge.py -r -A -d')"
assert_contains "29q. libsh search -r -A discovers non-shell assets" "audio/fob-bridge.py" "$out_srch_assets"

out_srch_fuzzy="$(LIBSH_PATH="$SANDBOX/ext_lib:$SANDBOX/proj/lib" bash -c '. "'"$SANDBOX"'/proj/libsh.bash"; libsh search -f -r documented')"
assert_contains "29r. libsh search -f|--fuzzy works as an accepted alias" "core/documented.bash" "$out_srch_fuzzy"

# Test 29s-29u: `libsh search` header label adapts to modules vs libraries vs mixed entries
out_srch_mods_only="$(LIBSH_PATH="$SANDBOX/proj/lib" bash -c '. "'"$SANDBOX"'/proj/libsh.bash"; libsh search audio')"
assert_contains "29s. libsh search prints 'Available modules' when only module directories match" \
	"Available modules (1):" "$out_srch_mods_only"

out_srch_libs_only="$(LIBSH_PATH="$SANDBOX/proj/lib" bash -c '. "'"$SANDBOX"'/proj/libsh.bash"; libsh search -r')"
assert_contains "29t. libsh search -r prints 'Available libraries' when only libraries match" \
	"Available libraries (" "$out_srch_libs_only"

out_srch_mixed="$(LIBSH_PATH="$SANDBOX/ext_lib:$SANDBOX/proj/lib" bash -c '. "'"$SANDBOX"'/proj/libsh.bash"; libsh search')"
assert_contains "29u. libsh search prints 'Available entries' when both libraries and modules match" \
	"Available entries (" "$out_srch_mixed"

# ---------------------------------------------------------------------------
# Test 30: `libsh list` (`ls`) with `-d|--doc` and `-v|--verbose|--full`
# ---------------------------------------------------------------------------
out_ls_doc="$(LIBSH_HOME="$SANDBOX/proj" bash -c '. "'"$SANDBOX"'/proj/libsh.bash"; , . core/documented core/utils; libsh ls . -d')"
assert_contains "30a. libsh ls . -d attaches @brief summary for documented libraries" \
	"Documented test library for introspection." "$out_ls_doc"
assert_contains "30b. libsh ls . -d still lists libraries without @brief cleanly" \
	"core/utils.bash" "$out_ls_doc"

out_ls_full="$(LIBSH_HOME="$SANDBOX/proj" bash -c '. "'"$SANDBOX"'/proj/libsh.bash"; , . core/documented; libsh list loaded --full')"
assert_contains "30c. libsh list loaded --full prints @description" \
	"Desc:  Longer description explaining documented.bash behavior." "$out_ls_full"
assert_contains "30d. libsh list loaded --full prints public function names" \
	"Funcs: doc_greet" "$out_ls_full"

rc=0
bash -c '. "'"$SANDBOX"'/proj/libsh.bash"; libsh ls -0 -d loaded' >/dev/null 2>&1 || rc=$?
assert_eq "30e. libsh ls -0 rejects -d|--doc with code 1" "1" "$rc"

# ---------------------------------------------------------------------------
# Test 31: `libsh status <library|asset|module>` with version metadata and `-d` / `-v`
# ---------------------------------------------------------------------------
cat > "$SANDBOX/proj/lib/core/versioned.bash" <<'EOF'
# @file core/versioned.bash
# @version 1.2.3
# @brief Versioned library for status inspection.

libsh guard && return 0
CORE_VERSIONED_VERSION="1.2.3"
ver_fn() { printf 'ok'; }
EOF

out_st_unloaded="$(LIBSH_HOME="$SANDBOX/proj" bash -c '. "'"$SANDBOX"'/proj/libsh.bash"; libsh status core/versioned -d')"
out_doc_ver="$(bash -c '. "'"$SANDBOX"'/proj/libsh.bash"; libsh doc core/versioned')"
assert_contains "31a. libsh status reports not loaded state before sourcing" "[not loaded]" "$out_st_unloaded"
assert_contains "31b. libsh status displays library @version" "v1.2.3" "$out_st_unloaded"
assert_contains "31b-doc. libsh doc displays library @version on File line" \
	"File:   core/versioned.bash (v1.2.3)" "$out_doc_ver"
assert_contains "31c. libsh status -d displays @brief summary" "Versioned library for status inspection." "$out_st_unloaded"

out_st_loaded="$(LIBSH_HOME="$SANDBOX/proj" bash -c '. "'"$SANDBOX"'/proj/libsh.bash"; , . core/versioned; libsh status core/versioned -v')"
assert_contains "31d. libsh status reports loaded state after sourcing" "[loaded    ]" "$out_st_loaded"
assert_contains "31e. libsh status -v prints public function names" "Funcs: ver_fn" "$out_st_loaded"

# Cross-extension shadow (.bash in higher-priority root shadows .sh in lower-priority root)
cat > "$SANDBOX/ext_lib/core/posix-only.bash" <<'EOF'
libsh guard && return 0
posix_fn() { printf 'ext-bash-override'; }
EOF

out_st_ext="$(LIBSH_PATH="$SANDBOX/ext_lib:$SANDBOX/proj/lib" bash -c '. "'"$SANDBOX"'/proj/libsh.bash"; , . core/posix-only; libsh status core/posix-only -v')"
assert_contains "31f. libsh status -v shows winning root" "[$SANDBOX/ext_lib]" "$out_st_ext"
assert_contains "31g. libsh status -v detects cross-extension .sh shadow" "(shadows $SANDBOX/proj/lib/core/posix-only.sh)" "$out_st_ext"

out_srch_ext="$(LIBSH_PATH="$SANDBOX/ext_lib:$SANDBOX/proj/lib" bash -c '. "'"$SANDBOX"'/proj/libsh.bash"; libsh search posix-only -r -v')"
assert_contains "31h. libsh search -v detects cross-extension .sh shadow" "(shadows $SANDBOX/proj/lib/core/posix-only.sh)" "$out_srch_ext"

out_paths_ext="$(LIBSH_PATH="$SANDBOX/ext_lib:$SANDBOX/proj/lib" bash -c '. "'"$SANDBOX"'/proj/libsh.bash"; , . core/posix-only; libsh list paths')"
assert_contains "31i. libsh list paths detects cross-extension .sh shadow" "(shadows $SANDBOX/proj/lib/core/posix-only.sh)" "$out_paths_ext"

out_st_dir_ext="$(LIBSH_PATH="$SANDBOX/ext_lib:$SANDBOX/proj/lib" bash -c '. "'"$SANDBOX"'/proj/libsh.bash"; libsh status core -v')"
assert_contains "31j. libsh status <dir> -v detects cross-extension .sh shadow" \
	"(shadows $SANDBOX/proj/lib/core/posix-only.sh)" "$out_st_dir_ext"

out_st_dir_merge="$(LIBSH_PATH="$SANDBOX/ext_lib:$SANDBOX/proj/lib" bash -c '. "'"$SANDBOX"'/proj/libsh.bash"; libsh status core -v')"
assert_contains "31k. libsh status <dir> includes overridden library from higher-priority root" \
	"core/utils.bash" "$out_st_dir_merge"
assert_contains "31l. libsh status <dir> merges non-overridden libraries from lower-priority roots" \
	"core/msg.bash" "$out_st_dir_merge"

# Test 31m-31p: `libsh status <dir> -a|--all` and `-A|--assets`
out_st_priv_def="$(LIBSH_HOME="$SANDBOX/proj" bash -c '. "'"$SANDBOX"'/proj/libsh.bash"; libsh status audio')"
assert_not_contains "31m-1. libsh status <dir> omits private _* libraries by default" \
	"_codecs.bash" "$out_st_priv_def"

out_st_priv="$(LIBSH_HOME="$SANDBOX/proj" bash -c '. "'"$SANDBOX"'/proj/libsh.bash"; libsh status audio -a')"
assert_contains "31m-2. libsh status <dir> -a includes private _* libraries" \
	"audio/_codecs.bash" "$out_st_priv"

out_st_priv_fn="$(LIBSH_HOME="$SANDBOX/proj" bash -c '. "'"$SANDBOX"'/proj/libsh.bash"; libsh status core/documented -v -a')"
assert_contains "31n. libsh status <lib> -v -a includes private _* functions" \
	"_doc_internal" "$out_st_priv_fn"

out_st_assets="$(LIBSH_HOME="$SANDBOX/proj" bash -c '. "'"$SANDBOX"'/proj/libsh.bash"; libsh status audio -A -d')"
assert_contains "31o-1. libsh status <dir> -A includes non-shell assets with [asset] state" \
	"[asset     ]" "$out_st_assets"
assert_contains "31o-2. libsh status <dir> -A -d includes asset @brief summary" \
	"Python worker asset with shdoc metadata." "$out_st_assets"

out_st_all_assets="$(LIBSH_HOME="$SANDBOX/proj" bash -c '. "'"$SANDBOX"'/proj/libsh.bash"; libsh status audio -a -A')"
assert_contains "31p. libsh status <dir> -a -A includes private _* non-shell assets" \
	"audio/_settings.json" "$out_st_all_assets"

# Test 31q-31r: `libsh status -0|--null`
out_st_nul="$(LIBSH_HOME="$SANDBOX/proj" bash -c '
	. "'"$SANDBOX"'/proj/libsh.bash"
	mapfile -d "" -t items < <(libsh status audio -A -0)
	printf "N=%d|has_py=%s\n" "${#items[@]}" "$([[ "${items[*]}" == *documented-worker.py* ]] && echo yes || echo no)"
')"
assert_contains "31q. libsh status <dir> -A -0 emits NUL-delimited member paths including assets" "has_py=yes" "$out_st_nul"

rc=0
bash -c '. "'"$SANDBOX"'/proj/libsh.bash"; libsh status -0' >/dev/null 2>&1 || rc=$?
assert_eq "31r. libsh status -0 without target exits with code 1" "1" "$rc"

# Test 31s-31w: Library-level `libsh version`, `--min`, `min-version`, and `--reqs`
lib_ver_out="$(bash -c '. "'"$SANDBOX"'/proj/libsh.bash"; libsh version core/versioned')"
assert_eq "31s. libsh version <library> prints library version" "1.2.3" "$lib_ver_out"

out_reqs="$(bash -c '
	set -euo pipefail
	. "'"$SANDBOX"'/proj/libsh.bash"
	libsh version --min 0.1.0
	libsh min-version 1.0.0 core/versioned
	libsh version --min 1.2.0 core/versioned
	libsh version --reqs
	libsh status core/versioned
')"
assert_contains "31t. libsh version --reqs lists satisfied constraints (2)" "Declared minimum versions (2):" "$out_reqs"
assert_contains "31u. libsh version --reqs keeps highest declared min version for a library" \
	"$SANDBOX/proj/lib/core/versioned.bash >= 1.2.0" "$out_reqs"
assert_contains "31v. libsh status <library> shows recorded minimum version" \
	"(requires >= 1.2.0)" "$out_reqs"

rc=0
bash -c '. "'"$SANDBOX"'/proj/libsh.bash"; libsh min-version 9.9.9 core/versioned' >/dev/null 2>&1 || rc=$?
assert_eq "31w. libsh min-version exits 1 when library version is older than required" "1" "$rc"

# ---------------------------------------------------------------------------
# Test 32: Library vs. module collision precedence & trailing '/' disambiguation
# ---------------------------------------------------------------------------
mkdir -p "$SANDBOX/proj/lib/collide"
cat > "$SANDBOX/proj/lib/collide.bash" <<'EOF'
# @file collide.bash
# @brief Top-level library sharing a stem with module collide/.
libsh guard && return 0
collide_lib_fn() { printf 'from-collide-lib'; }
EOF

cat > "$SANDBOX/proj/lib/collide/member.bash" <<'EOF'
# @file collide/member.bash
# @brief Member library inside module collide/.
libsh guard && return 0
collide_mod_fn() { printf 'from-collide-mod'; }
EOF

out_col="$(LIBSH_HOME="$SANDBOX/proj" bash -c '
	set -euo pipefail
	. "'"$SANDBOX"'/proj/libsh.bash"
	printf "LOC_LIB=%s\n" "$(libsh locate collide)"
	printf "LOC_MOD=%s\n" "$(libsh locate collide/)"
	, . collide
	printf "SRC_LIB=%s\n" "$(collide_lib_fn)"
	, . collide/
	printf "SRC_MOD=%s\n" "$(collide_mod_fn)"
	libsh doc collide
	libsh doc collide/
	libsh status collide
	libsh status collide/
')"
assert_contains "32a. locate collide prefers collide.bash over collide/" \
	"LOC_LIB=$SANDBOX/proj/lib/collide.bash" "$out_col"
assert_contains "32b. locate collide/ resolves module directory collide/" \
	"LOC_MOD=$SANDBOX/proj/lib/collide" "$out_col"
assert_contains "32c. source collide loads collide.bash library" \
	"SRC_LIB=from-collide-lib" "$out_col"
assert_contains "32d. source collide/ loads collide/ module members" \
	"SRC_MOD=from-collide-mod" "$out_col"
assert_contains "32e. doc collide inspects collide.bash library" \
	"File:   collide.bash" "$out_col"
assert_contains "32f. doc collide/ inspects Module collide/" \
	"Module: collide/" "$out_col"
assert_contains "32g. status collide/ inspects Module collide/" \
	"Module collide/ (" "$out_col"

# ---------------------------------------------------------------------------
# Test 33: Per-module metadata (`lib/<module>/.module.bash`)
# ---------------------------------------------------------------------------
mkdir -p "$SANDBOX/proj/lib/modmeta"
cat > "$SANDBOX/proj/lib/modmeta/.module.bash" <<'EOF'
# @file modmeta/.module.bash
# @version 0.3.0
# @brief Module metadata test module.
# @description Foundational test module with per-module shdoc metadata.
[[ -v MODMETA_VERSION ]] || readonly MODMETA_VERSION="0.3.0"
MODMETA_MODULE_SOURCED=1
EOF

cat > "$SANDBOX/proj/lib/modmeta/sample.bash" <<'EOF'
libsh guard && return 0
modmeta_fn() { printf 'modmeta-ok'; }
EOF

out_mod_meta="$(LIBSH_HOME="$SANDBOX/proj" bash -c '
	set -euo pipefail
	. "'"$SANDBOX"'/proj/libsh.bash"
	, . modmeta/
	printf "SOURCED_FLAG=%s\n" "${MODMETA_MODULE_SOURCED:-0}"
	libsh doc modmeta/ -v
	libsh status modmeta/ -d
	libsh search -d
')"
assert_contains "33a. libsh source modmeta/ does not source .module.bash as a library" \
	"SOURCED_FLAG=0" "$out_mod_meta"
assert_contains "33b. libsh doc modmeta/ displays module version from .module.bash" \
	"Module: modmeta/ (v0.3.0)" "$out_mod_meta"
assert_contains "33c. libsh doc modmeta/ -v displays module @brief and @description" \
	"Desc:   Foundational test module with per-module shdoc metadata." "$out_mod_meta"
assert_contains "33d. libsh status modmeta/ -d displays module version and @brief" \
	"Module modmeta/ v0.3.0 (" "$out_mod_meta"
assert_contains "33e. libsh search -d displays module @brief for modmeta/" \
	"Module metadata test module." "$out_mod_meta"

bash -c '. "'"$SANDBOX"'/proj/libsh.bash"; libsh install --prefix /opt/libsh --destdir "'"$SANDBOX"'/mod-stage" core >/dev/null'
assert_eq "33f. libsh install installs .module.bash into share/libsh/lib/modmeta/.module.bash" "yes" \
	"$([[ -r "$SANDBOX/mod-stage/opt/libsh/share/libsh/lib/modmeta/.module.bash" ]] && echo yes || echo no)"
bash -c '. "'"$SANDBOX"'/proj/libsh.bash"; libsh uninstall --prefix /opt/libsh --destdir "'"$SANDBOX"'/mod-stage" --quiet'

# ---------------------------------------------------------------------------
# Test 34: Module-level `libsh version`, `--min`, `min-version`, and collision precedence
# ---------------------------------------------------------------------------
cat > "$SANDBOX/proj/lib/collide/.module.bash" <<'EOF'
# @file collide/.module.bash
# @version 0.5.0
# @brief Colliding module directory metadata.
[[ -v COLLIDE_VERSION ]] || readonly COLLIDE_VERSION="0.5.0"
EOF

sed -i 's/^# @brief Top-level library/# @version 0.4.0\n# @brief Top-level library/' "$SANDBOX/proj/lib/collide.bash"

out_mod_ver="$(LIBSH_HOME="$SANDBOX/proj" bash -c '
	set -euo pipefail
	. "'"$SANDBOX"'/proj/libsh.bash"
	printf "MOD_VER=%s\n" "$(libsh version modmeta)"
	printf "COL_LIB_VER=%s\n" "$(libsh version collide)"
	printf "COL_MOD_VER=%s\n" "$(libsh version collide/)"
	libsh version --min 0.3.0 modmeta
	libsh min-version 0.5.0 collide/
	libsh version --reqs
	libsh status modmeta/
')"
assert_contains "34a. libsh version <module> prints version from .module.bash" \
	"MOD_VER=0.3.0" "$out_mod_ver"
assert_contains "34b. libsh version collide prefers collide.bash over collide/" \
	"COL_LIB_VER=0.4.0" "$out_mod_ver"
assert_contains "34c. libsh version collide/ resolves module collide/.module.bash" \
	"COL_MOD_VER=0.5.0" "$out_mod_ver"
assert_contains "34d. libsh version --reqs records satisfied module .module.bash constraints" \
	"$SANDBOX/proj/lib/modmeta/.module.bash >= 0.3.0" "$out_mod_ver"
assert_contains "34e. libsh status <module>/ displays recorded module minimum version" \
	"Module modmeta/ v0.3.0 (requires >= 0.3.0)" "$out_mod_ver"

rc=0
LIBSH_HOME="$SANDBOX/proj" bash -c '. "'"$SANDBOX"'/proj/libsh.bash"; libsh min-version 9.0.0 modmeta/' >/dev/null 2>&1 || rc=$?
assert_eq "34f. libsh min-version exits 1 when module version is older than required" "1" "$rc"

# ---------------------------------------------------------------------------
# Test 35: `bin/check-libsh versions` enforces required & matching version metadata
# ---------------------------------------------------------------------------
mkdir -p "$SANDBOX/ver_proj/lib/core" "$SANDBOX/ver_proj/lib/audio" "$SANDBOX/ver_proj/lib/vcs" "$SANDBOX/ver_proj/lib/fs/" "$SANDBOX/ver_proj/bin"
cp "$PROJECT_ROOT/libsh.bash"            "$SANDBOX/ver_proj/"
cp "$PROJECT_ROOT/bin/check-libsh"       "$SANDBOX/ver_proj/bin/"
cp "$PROJECT_ROOT/lib/core/msg.bash"     "$SANDBOX/ver_proj/lib/core/"
cp "$PROJECT_ROOT/lib/core/trap.bash"    "$SANDBOX/ver_proj/lib/core/"
cp "$PROJECT_ROOT/lib/core/semver.bash"  "$SANDBOX/ver_proj/lib/core/"
cp "$PROJECT_ROOT/lib/vcs/ignore.bash"   "$SANDBOX/ver_proj/lib/vcs/"
cp "$PROJECT_ROOT/lib/fs/path.bash"      "$SANDBOX/ver_proj/lib/fs/"
cp "$PROJECT_ROOT/lib/audio/.module.bash"  "$SANDBOX/ver_proj/lib/audio/"
cp "$PROJECT_ROOT/lib/core/.module.bash"   "$SANDBOX/ver_proj/lib/core/"
cp "$PROJECT_ROOT/lib/vcs/.module.bash"    "$SANDBOX/ver_proj/lib/vcs/"
cp "$PROJECT_ROOT/lib/fs/.module.bash"     "$SANDBOX/ver_proj/lib/fs/"

cat > "$SANDBOX/ver_proj/lib/core/.module.bash" <<'EOF'
# @file core/.module.bash
# @version 0.1.0
# @brief Core module metadata.
[[ -v CORE_VERSION ]] || readonly CORE_VERSION="0.1.0"
EOF

cat > "$SANDBOX/ver_proj/lib/core/good.bash" <<'EOF'
# @file core/good.bash
# @version 0.2.0
# @brief Valid versioned library.
libsh guard && return 0
[[ -v CORE_GOOD_VERSION ]] || readonly CORE_GOOD_VERSION="0.2.0"
EOF

# Private helper (_helper.bash) and non-shell asset without versions must be allowed
cat > "$SANDBOX/ver_proj/lib/core/_private.bash" <<'EOF'
libsh guard && return 0
_priv_helper() { return 0; }
EOF
printf '# unversioned asset\n' > "$SANDBOX/ver_proj/lib/audio/worker.py"

# 35a. Clean tree passes
ok_ver_out="$(cd "$SANDBOX/ver_proj" && env -u LIBSH_DIRTY "$SANDBOX/ver_proj/bin/check-libsh" versions 2>&1)"
assert_contains "35a. check-libsh versions passes when all modules/libraries declare matching versions" \
	"Version consistency check passed" "$ok_ver_out"

# 35b. Mismatched # @version vs <LIB>_VERSION fails with exit code 1
cat > "$SANDBOX/ver_proj/lib/core/mismatch.bash" <<'EOF'
# @file core/mismatch.bash
# @version 1.0.0
# @brief Library with mismatched version declarations.
libsh guard && return 0
CORE_MISMATCH_VERSION="1.0.1"
EOF

rc=0
mismatch_out="$(cd "$SANDBOX/ver_proj" && env -u LIBSH_DIRTY "$SANDBOX/ver_proj/bin/check-libsh" versions 2>&1)" || rc=$?
assert_eq "35b-1. check-libsh versions exits 1 on @version vs <TARGET>_VERSION mismatch" "1" "$rc"
assert_contains "35b-2. check-libsh versions reports mismatched file and values" \
	"Version mismatch in lib/core/mismatch.bash: # @version 1.0.0 != CORE_MISMATCH_VERSION=1.0.1" "$mismatch_out"
rm -f -- "$SANDBOX/ver_proj/lib/core/mismatch.bash"

# 35c. Public library missing both # @version and <LIB>_VERSION fails with exit code 1
cat > "$SANDBOX/ver_proj/lib/core/unversioned.bash" <<'EOF'
# @file core/unversioned.bash
# @brief Public library missing version metadata.
libsh guard && return 0
EOF

rc=0
missing_lib_out="$(cd "$SANDBOX/ver_proj" && env -u LIBSH_DIRTY "$SANDBOX/ver_proj/bin/check-libsh" versions 2>&1)" || rc=$?
assert_eq "35c-1. check-libsh versions exits 1 when a public library lacks version metadata" "1" "$rc"
assert_contains "35c-2. check-libsh versions reports missing version in public library" \
	"Missing version in lib/core/unversioned.bash:" "$missing_lib_out"
rm -f -- "$SANDBOX/ver_proj/lib/core/unversioned.bash"

# 35d. Module .module.bash missing version metadata fails with exit code 1
cat > "$SANDBOX/ver_proj/lib/audio/.module.bash" <<'EOF'
# @file audio/.module.bash
# @brief Audio module missing version metadata.
EOF

rc=0
missing_mod_out="$(cd "$SANDBOX/ver_proj" && env -u LIBSH_DIRTY "$SANDBOX/ver_proj/bin/check-libsh" versions 2>&1)" || rc=$?
assert_eq "35d-1. check-libsh versions exits 1 when .module.bash lacks version metadata" "1" "$rc"
assert_contains "35d-2. check-libsh versions reports missing version in .module.bash" \
	"Missing version in lib/audio/.module.bash:" "$missing_mod_out"

rm -f -- "$SANDBOX/ver_proj/lib/audio/.module.bash"
bad_mod_rc=0
bad_mod_out="$(cd "$SANDBOX/ver_proj" && env -u LIBSH_DIRTY "$SANDBOX/ver_proj/bin/check-libsh" versions 2>&1)" || bad_mod_rc=$?
assert_eq "35d. check-libsh versions fails when a module directory lacks .module.bash" "1" "$bad_mod_rc"
assert_contains "35e. check-libsh versions reports missing module metadata path" "Missing module metadata in lib/audio/:" "$bad_mod_out"

# 35f-g. Positive + negative namerefs assertions:
cat > "$SANDBOX/ver_proj/lib/core/bad_nameref.bash" <<'EOF'
# @file lib/core/bad_nameref.bash
# @version 0.1.0
# @brief Fixture with unprefixed local inside nameref function.
libsh guard && return 0
[[ -v CORE_BAD_NAMEREF_VERSION ]] || readonly CORE_BAD_NAMEREF_VERSION="0.1.0"
bad_ref_fn() {
	local -n _out="$1"
	local val="oops"
	_out="$val"
}
EOF
bad_nr_rc=0
bad_nr_out="$(cd "$SANDBOX/ver_proj" && env -u LIBSH_DIRTY "$SANDBOX/ver_proj/bin/check-libsh" namerefs 2>&1)" || bad_nr_rc=$?
assert_eq "35f. check-libsh namerefs fails on unprefixed local inside local -n function" "1" "$bad_nr_rc"
assert_contains "35g. check-libsh namerefs reports exact file and variable name" "unprefixed local 'val'" "$bad_nr_out"
rm -f -- "$SANDBOX/ver_proj/lib/core/bad_nameref.bash"

# ---------------------------------------------------------------------------
# Test 36: TTY & core/msg-aware colorized output in doc, search, and status
# ---------------------------------------------------------------------------
out_plain_pipe="$(LIBSH_HOME="$SANDBOX/proj" bash -c '
	. "'"$SANDBOX"'/proj/libsh.bash"
	libsh doc core/versioned
	libsh search -r versioned
	libsh status core/versioned
')"
if [[ "$out_plain_pipe" == *$'\033'* ]]; then
	assert_eq "36a. Piped doc/search/status output has no ANSI escapes by default" "no-ansi" "has-ansi"
else
	assert_eq "36a. Piped doc/search/status output has no ANSI escapes by default" "no-ansi" "no-ansi"
fi

out_forced_standalone="$(FORCE_COLOR=1 LIBSH_HOME="$SANDBOX/proj" bash -c '
	. "'"$SANDBOX"'/proj/libsh.bash"
	libsh doc core/versioned
	libsh search -r versioned
	libsh status core/versioned
')"
assert_contains "36b. FORCE_COLOR=1 highlights names with cyan (36m) without core/msg" \
	$'\033[36mcore/versioned.bash\033[0m' "$out_forced_standalone"
assert_contains "36c. FORCE_COLOR=1 highlights [not loaded] badge without core/msg" \
	$'[\033[33mnot loaded\033[0m]' "$out_forced_standalone"

out_forced_msg_light="$(FORCE_COLOR=1 MSG_THEME=light LIBSH_HOME="$SANDBOX/proj" bash -c '
	. "'"$SANDBOX"'/proj/libsh.bash"
	libsh source core/msg core/versioned
	libsh status core/versioned
')"
assert_contains "36d. Reuses core/msg light theme (_C_INFO=34m) for [loaded] badge when core/msg is loaded" \
	$'[\033[34mloaded    \033[0m]' "$out_forced_msg_light"

# ---------------------------------------------------------------------------
test_summary
