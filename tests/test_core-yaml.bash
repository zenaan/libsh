#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 Zenaan Harkness <queries@freedbms.net>
# SPDX-License-Identifier: GPL-3.0-or-later OR LGPL-3.0-or-later OR MIT

set -euo pipefail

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

export LIBSH_HOME="$PROJECT_ROOT"
export LIBSH_PATH="$PROJECT_ROOT/lib"

. "$PROJECT_ROOT/libsh.bash"
libsh source core/yaml

SANDBOX="$(mktemp -d)"
trap 'rm -rf -- "$SANDBOX"' EXIT

printf 'Running core/yaml unit test suite...\n'

# ---------------------------------------------------------------------------
# Test 1: Validate real repository etc/*.yml specs end-to-end
# ---------------------------------------------------------------------------
if yaml_lint \
	"$PROJECT_ROOT/lib/audio/types.yml" \
	"$PROJECT_ROOT/lib/audio/defaults.yml" \
	"$PROJECT_ROOT/etc/audio-example-config.yml"; then
	assert_eq "1. Repo etc/*.yml passes yaml_lint" "0" "0"
else
	assert_eq "1. Repo etc/*.yml passes yaml_lint" "0" "1"
fi

# ---------------------------------------------------------------------------
# Test 2: Layered merge (last-wins) & YAML 1.1 `off` normalization
# ---------------------------------------------------------------------------
cat > "$SANDBOX/base.yml" <<'EOF'
settings:
  state_flush: discrete
  unassigned_button_led: momentary
params:
  master.vol:
    default: 500000
    shadow:
      host: carla
      plugin: "Stereo Balance Control"
      target: "param:0"
      curve: linear
      midi_ch: 16
      midi_cc: 7
EOF

cat > "$SANDBOX/user.yml" <<'EOF'
settings:
  unassigned_button_led: off
params:
  master.vol:
    default: 784000
    shadow:
      target: host.volume
      midi_cc: 20
EOF

CACHE_FILE="$SANDBOX/compiled.bash"
yaml_load "$CACHE_FILE" "$SANDBOX/base.yml" "$SANDBOX/user.yml"

assert_eq "2a. YAML 1.1 unquoted 'off' normalized to string 'off'" "off" "${CFG_SETTINGS[unassigned_button_led]:-}"
assert_eq "2b. Unoverridden setting preserved from base layer" "discrete" "${CFG_SETTINGS[state_flush]:-}"
assert_eq "2c. User layer overrides default param value" "784000" "${CFG_FLAT[params.master.vol.default]:-}"

# Test 2d (4 middle pipes for min, max, out_transport):
assert_eq "2d. Deep merge overrides target while preserving midi_ch=16" \
	"carla|Stereo Balance Control|host.volume|linear||||16|20|" \
	"${CFG_SHADOW_BY_PARAM[master.vol]:-}"

# ---------------------------------------------------------------------------
# Test 3: use future date 2030/2031 so $_YAML_COMPILER_PY is always older than $CACHE_FILE:
# ---------------------------------------------------------------------------
touch -d "2020-01-01 00:00:00" "$SANDBOX/base.yml" "$SANDBOX/user.yml"
touch -d "2030-01-01 00:00:00" "$CACHE_FILE"
printf '# sentinel-marker\n' >> "$CACHE_FILE"
touch -d "2030-01-01 00:00:00" "$CACHE_FILE"

yaml_load "$CACHE_FILE" "$SANDBOX/base.yml" "$SANDBOX/user.yml"
if grep -q '# sentinel-marker' "$CACHE_FILE"; then
	assert_eq "3a. Fresh cache skips unnecessary recompilation" "cached" "cached"
else
	assert_eq "3a. Fresh cache skips unnecessary recompilation" "cached" "rebuilt"
fi

touch -d "2031-01-01 00:00:00" "$SANDBOX/user.yml"
yaml_load "$CACHE_FILE" "$SANDBOX/base.yml" "$SANDBOX/user.yml"
if ! grep -q '# sentinel-marker' "$CACHE_FILE"; then
	assert_eq "3b. Updated YAML triggers automatic recompilation" "rebuilt" "rebuilt"
else
	assert_eq "3b. Updated YAML triggers automatic recompilation" "rebuilt" "stale"
fi

# ---------------------------------------------------------------------------
# Test 4: Schema validation rejects disallowed unassigned_button_led: toggle
# ---------------------------------------------------------------------------
cat > "$SANDBOX/bad.yml" <<'EOF'
settings:
  unassigned_button_led: toggle
EOF

if yaml_lint "$SANDBOX/bad.yml" >/dev/null 2>&1; then
	assert_eq "4. yaml_lint rejects unassigned_button_led: toggle" "rejected" "accepted"
else
	assert_eq "4. yaml_lint rejects unassigned_button_led: toggle" "rejected" "rejected"
fi

# ---------------------------------------------------------------------------
test_summary
