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

# Create isolated sandbox mirroring libsh structure
SANDBOX="$(mktemp -d)"
trap 'rm -rf -- "$SANDBOX"' EXIT

mkdir -p "$SANDBOX/proj/bin" "$SANDBOX/proj/lib/core" "$SANDBOX/proj/lib/audio" "$SANDBOX/state"
cp "$PROJECT_ROOT/libsh.bash"        "$SANDBOX/proj/"
cp "$PROJECT_ROOT/lib/core/msg.bash" "$SANDBOX/proj/lib/core/"
mkdir -p "$SANDBOX/proj/etc"
[[ -r "$PROJECT_ROOT/etc/libsh.bash-completions" ]] && cp "$PROJECT_ROOT/etc/libsh.bash-completions" "$SANDBOX/proj/etc/"
[[ -x "$PROJECT_ROOT/bin/libsh-env" ]] && cp "$PROJECT_ROOT/bin/libsh-env" "$SANDBOX/proj/bin/"

cat > "$SANDBOX/proj/lib/core/utils.bash" <<'EOF'
libsh guard && return 0
core_util() { printf 'core-util-ok'; }
EOF

cat > "$SANDBOX/proj/lib/audio/_helper.bash" <<'EOF'
libsh guard && return 0
audio_helper() { printf 'audio-helper-ok'; }
EOF

cat > "$SANDBOX/proj/lib/audio/player.bash" <<'EOF'
libsh guard && return 0
, source --rel _helper
audio_play() { printf 'play:%s' "$(audio_helper)"; }
EOF

export LIBSH_HOME="$SANDBOX/proj"
unset LIBSH_PATH

printf 'Running libsh interactive & hostile-shell test suite...\n'

# ==============================================================================
# PART 1: Hostile Shell Environment (Shadowed builtins/commands, CDPATH, IFS)
# ==============================================================================

# ---------------------------------------------------------------------------
# Test 1: Custom interactive cd() function printing directory output (v0.4.5 bug)
# ---------------------------------------------------------------------------
log_verbose "Test 1: Defining cd() wrapper printing HIJACKED_LS_OUTPUT, sourcing core & audio/player"
rc=0
out="$(bash -c '
	cd() { builtin cd "$@" && printf "HIJACKED_LS_OUTPUT\n"; }
	. "'"$SANDBOX"'/proj/libsh.bash"
	libsh source core
	libsh source audio/player
	printf "RES=%s|%s\n" "$(core_util)" "$(audio_play)"
' 2>&1)" || rc=$?
log_verbose_output "Test 1 (rc=$rc)" "$out"
assert_eq "1a. Custom cd() wrapper exits cleanly" "0" "$rc"
assert_contains "1b. Directory & relative library resolution succeed under cd() wrapper" \
	"RES=core-util-ok|play:audio-helper-ok" "$out"
assert_not_contains "1c. Custom cd() stdout does not leak into resolved paths" \
	"HIJACKED_LS_OUTPUT" "$out"

# ---------------------------------------------------------------------------
# Test 2: Exported CDPATH pointing to a directory with a colliding 'core' folder
# ---------------------------------------------------------------------------
log_verbose "Test 2: Exporting CDPATH with colliding core/ directory"
mkdir -p "$SANDBOX/cdpath_trap/core"
rc=0
out="$(CDPATH="$SANDBOX/cdpath_trap" bash -c '
	. "'"$SANDBOX"'/proj/libsh.bash"
	libsh source core
	printf "RES=%s\n" "$(core_util)"
' 2>&1)" || rc=$?
log_verbose_output "Test 2 (rc=$rc)" "$out"
assert_eq "2a. Polluted CDPATH does not hijack directory resolution" "0" "$rc"
assert_contains "2b. Module libraries load from LIBSH_HOME despite CDPATH collision" "RES=core-util-ok" "$out"

# ---------------------------------------------------------------------------
# Test 3: Hostile interactive aliases with expand_aliases enabled
# ---------------------------------------------------------------------------
log_verbose "Test 3: Enabling expand_aliases with hostile aliases for cd, grep, ls"
rc=0
out="$(bash -c '
	shopt -s expand_aliases
	alias cd="echo ALIAS_CD_TRAP; false"
	alias grep="grep --color=always"
	alias ls="ls -la"
	. "'"$SANDBOX"'/proj/libsh.bash"
	libsh source core
	printf "RES=%s\n" "$(core_util)"
' 2>&1)" || rc=$?
log_verbose_output "Test 3 (rc=$rc)" "$out"
assert_eq "3a. Interactive aliases (cd/grep/ls) do not break libsh" "0" "$rc"
assert_contains "3b. Core module loads cleanly with expand_aliases active" "RES=core-util-ok" "$out"

# ---------------------------------------------------------------------------
# Test 4: Non-default shell options (nullglob, nocaseglob) & custom IFS
# ---------------------------------------------------------------------------
log_verbose "Test 4: Setting IFS=newline and shopt -s nullglob nocaseglob"
rc=0
out="$(bash -c '
	IFS=$'\''\n'\''
	shopt -s nullglob nocaseglob
	. "'"$SANDBOX"'/proj/libsh.bash"
	libsh source core
	printf "RES=%s\n" "$(core_util)"
' 2>&1)" || rc=$?
log_verbose_output "Test 4 (rc=$rc)" "$out"
assert_eq "4a. Custom IFS and glob shopts do not break core/ module loading" "0" "$rc"
assert_contains "4b. Module core/ loads cleanly under non-default IFS/shopts" "RES=core-util-ok" "$out"

# ---------------------------------------------------------------------------
# Test 5: Interactive shell safety — sourcing libsh must NOT enable `set -e` or `set -u`
# ---------------------------------------------------------------------------
log_verbose "Test 5: Verifying sourcing libsh does not leak set -e or set -u"
out="$(bash -c '
	set +e +u
	. "'"$SANDBOX"'/proj/libsh.bash"
	libsh source core
	false
	printf "SURVIVED_FALSE_AND_UNSET=%s\n" "${UNSET_VAR_PROBE:-safe}"
' 2>&1)"
log_verbose_output "Test 5" "$out"
assert_contains "5. Sourcing libsh does not leak set -e or set -u into caller shell" \
	"SURVIVED_FALSE_AND_UNSET=safe" "$out"

# ---------------------------------------------------------------------------
# Test 6: Hostile shell functions shadowing external utilities (`find`, `sort`, `readlink`, `sed`, `head`, `rm`, `rmdir`, `install`)
# ---------------------------------------------------------------------------
log_verbose "Test 6: Defining hostile shell functions for find, sort, readlink, sed, head, install, rm, rmdir"
rc=0
out="$(bash -c '
	find()     { echo "HIJACKED_FIND" >&2; return 1; }
	sort()     { echo "HIJACKED_SORT" >&2; return 1; }
	readlink() { echo "HIJACKED_READLINK" >&2; return 1; }
	sed()      { echo "HIJACKED_SED" >&2; return 1; }
	head()     { echo "HIJACKED_HEAD" >&2; return 1; }
	install()  { echo "HIJACKED_INSTALL" >&2; return 1; }
	rm()       { echo "HIJACKED_RM_PROMPT" >&2; return 1; }
	rmdir()    { echo "HIJACKED_RMDIR" >&2; return 1; }

	. "'"$SANDBOX"'/proj/libsh.bash"
	libsh source core
	libsh install --prefix /opt/libsh --destdir "'"$SANDBOX"'/hostile-stage" core >/dev/null
	libsh uninstall --prefix /opt/libsh --destdir "'"$SANDBOX"'/hostile-stage" >/dev/null
	printf "HOSTILE_CMDS_OK=%s\n" "$(core_util)"
' 2>&1)" || rc=$?
log_verbose_output "Test 6 (rc=$rc)" "$out"
assert_eq "6a. Hostile external command functions do not break libsh" "0" "$rc"
assert_contains "6b. Module core/ load, install, and uninstall succeed despite shadowed tools" \
	"HOSTILE_CMDS_OK=core-util-ok" "$out"
assert_not_contains "6c. No hijacked external command wrapper executed" \
	"HIJACKED_" "$out"

# ---------------------------------------------------------------------------
# Test 7: Non-whitespace IFS (`IFS=:`) during `libsh-env none` unload (mapfile + builtin compgen safety)
# ---------------------------------------------------------------------------
if [[ -x "$SANDBOX/proj/bin/libsh-env" ]]; then
	log_verbose "Test 7: Testing libsh-env unload with IFS=: (colon) active"
	rc=0
	out="$(XDG_STATE_HOME="$SANDBOX/state" bash -c '
		. "'"$SANDBOX"'/proj/bin/libsh-env"
		libsh-env -q "'"$SANDBOX"'/proj"
		, . core
		IFS=:
		libsh-env none >/dev/null 2>&1
		printf "UNLOADED=%s|%s|%s|%s\n" \
			"${_LIBSH_CORE_LOADED:-unset}" \
			"$(declare -F libsh || echo unset)" \
			"$(declare -F , || echo unset)" \
			"${LIBSH_DIRTY:-0}"
	' 2>&1)" || rc=$?
	log_verbose_output "Test 7 (rc=$rc)" "$out"
	assert_eq "7a. libsh-env unload with IFS=: exits cleanly" "0" "$rc"
	assert_contains "7b. All _LIBSH_* vars and libsh/, functions are unset under IFS=:" \
		"UNLOADED=unset|unset|unset|1" "$out"
else
	printf '  [SKIP]: 7. libsh-env IFS=: unload test skipped (bin/libsh-env unavailable)\n'
fi

# ==============================================================================
# PART 2: True Interactive PTY REPL Session (bash --norc -i)
# ==============================================================================

if command -v python3 >/dev/null 2>&1 && [[ -x "$SANDBOX/proj/bin/libsh-env" ]]; then
	log_verbose "Test 8: Spawning interactive PTY (bash --norc --noprofile -i) with custom cd() hook and libsh-env"
	pty_out="$(python3 - "$SANDBOX/proj" "$SANDBOX/state" <<'PYEOF'
import os, pty, select, subprocess, sys, termios, time

proj = sys.argv[1]
state_home = sys.argv[2]
master, slave = pty.openpty()

attrs = termios.tcgetattr(slave)
attrs[3] &= ~termios.ECHO
termios.tcsetattr(slave, termios.TCSANOW, attrs)

env = os.environ.copy()
env["TERM"] = "dumb"
env["INPUTRC"] = "/dev/null"
env["PS1"] = "READY> "
env["PROMPT_COMMAND"] = ""
env["XDG_STATE_HOME"] = state_home
env.pop("LIBSH_HOME", None)
env.pop("LIBSH_PATH", None)
env.pop("LIBSH_MODE", None)
env.pop("LIBSH_DIRTY", None)

proc = subprocess.Popen(
    ["bash", "--norc", "--noprofile", "-i"],
    stdin=slave, stdout=slave, stderr=slave,
    close_fds=True, env=env, preexec_fn=os.setsid
)
os.close(slave)

def read_until(marker, timeout=4.0):
    buf = b""
    deadline = time.time() + timeout
    while time.time() < deadline:
        r, _, _ = select.select([master], [], [], 0.05)
        if r:
            try:
                chunk = os.read(master, 4096)
                if not chunk:
                    break
                buf += chunk
                if marker.encode() in buf:
                    break
            except OSError:
                break
    return buf.decode("utf-8", errors="replace")

read_until("READY> ")

step = 0
def run_step(cmd):
    global step
    step += 1
    marker = f"__TEST_CMD_DONE_{step}__"
    payload = f"{cmd}\nprintf '\\n{marker}\\n'\n"
    os.write(master, payload.encode())
    raw = read_until(marker)
    before_marker = raw.split(marker, 1)[0]
    lines = [
        ln.replace("READY> ", "").rstrip("\r")
        for ln in before_marker.splitlines()
        if ln.replace("READY> ", "").strip()
    ]
    return "\n".join(lines)

try:
    # 1. Define interactive cd() + ls hook inside the live REPL
    run_step('cd() { builtin cd "$@" && ls -1 >/dev/null; }')

    # 2. Source libsh-env and load sandbox project via path
    out_env = run_step(f'. "{proj}/bin/libsh-env" && libsh-env "{proj}"')

    # 3. Load whole directory module `core` and verify function works
    out_load = run_step(', . core && printf "PTY_UTIL=%s\\n" "$(core_util)"')

	# 3b. Reload core in-place inside interactive REPL and verify completions & LIBSH_DIRTY=1
    out_reload = run_step(', reload libsh && printf "PTY_CORE_RELOAD=%s|%s\\n" "${LIBSH_DIRTY:-0}" "$(complete -p libsh 2>/dev/null || echo missing)"')

    # 4. Trigger a failing command to prove REPL session does not abort (no leaked set -e)
    out_survive = run_step('false; printf "PTY_ALIVE=%d\\n" "$?"')

    # 5. Unload via `libsh-env none` and verify LIBSH_DIRTY=1 and cleanup
    out_unload = run_step('libsh-env none; printf "PTY_DIRTY=%s\\n" "${LIBSH_DIRTY:-0}"')

    os.write(master, b"exit\n")
    proc.wait(timeout=2)
finally:
    try:
        os.close(master)
    except OSError:
        pass
    if proc.poll() is None:
        proc.terminate()

for label, content in [
    ("step_env", out_env),
    ("step_load", out_load),
    ("step_reload", out_reload),
    ("step_survive", out_survive),
    ("step_unload", out_unload),
]:
    if content.strip():
        print(f"[{label}] {content.strip()}")
PYEOF
)"
	log_verbose_output "Test 8 (PTY transcript)" "$pty_out"
	assert_contains '8a. PTY REPL: libsh-env load + ", . core" works with interactive cd() hook' \
		"PTY_UTIL=core-util-ok" "$pty_out"
	assert_contains "8b. PTY REPL: ', reload libsh' refreshes completions and sets LIBSH_DIRTY=1" \
		"PTY_CORE_RELOAD=1|complete -F __libsh_complete libsh" "$pty_out"
	assert_contains "8c. PTY REPL: Interactive shell survives non-zero exit (no leaked set -e)" \
		"PTY_ALIVE=1" "$pty_out"
	assert_contains "8d. PTY REPL: libsh-env none unloads cleanly and sets LIBSH_DIRTY=1" \
		"PTY_DIRTY=1" "$pty_out"
else
	printf '  [SKIP]: 8. PTY REPL tests skipped (python3 or bin/libsh-env unavailable)\n'
fi

# ---------------------------------------------------------------------------
test_summary
