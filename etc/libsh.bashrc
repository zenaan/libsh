# shellcheck shell=bash


# A. Bootstrap LibSH - completely clean shell when mode is `none`.
#
# When active mode (from $LIBSH_MODE or saved XDG state) is `none`, the shell
# starts 100% pure with zero `libsh-env` function or completions loaded.
#
# (If you want `libsh-env` available inside a `none` shell so you can later
# run `libsh-env load dev`, use Option B below instead.)
#
#_libsh_saved_mode=""
#[[ -r "${XDG_STATE_HOME:-$HOME/.local/state}/libsh/mode" ]] && \
#	IFS= read -r _libsh_saved_mode < "${XDG_STATE_HOME:-$HOME/.local/state}/libsh/mode"
#if [[ "${LIBSH_MODE:-${_libsh_saved_mode:-auto}}" != "none" && -r "$HOME/.local/bin/libsh-env" ]]; then
#	. "$HOME/.local/bin/libsh-env"      # load LibSH environment manager
#	#libsh_env_post_load() { ...; }     # post load hook - customize LIBSH_PATH, custom env
#	#libsh_env_post_unload() { ...; }   # post unload hook - clean up custom env
#	libsh-env init                      # load current LibSH mode
#fi
#unset _libsh_saved_mode

# B. Bootstrap LibSH - always keep shell function `libsh-env load` available,
# even when LIBSH_MODE=none
#
# (For a completely clean shell without even `libsh-env` shell function and its
# completions, see Option A above instead.)
#
# shellcheck source=/dev/null
if [[ -r "$HOME/.local/bin/libsh-env" ]]; then
	. "$HOME/.local/bin/libsh-env"   # load LibSH environment manager

	# Optional: customize LIBSH_PATH (or load site modules) after every `libsh-env load`.
	# Only runs when LibSH loads successfully (skipped for `none`).
	# Arguments: $1 = effective LIBSH_MODE, $2 = LIBSH_HOME
	# libsh_env_post_load() {
	# 	case "$1" in
	# 		dev)
	# 			export LIBSH_PATH="$HOME/dev/my/my-bash-libs:$LIBSH_PATH"
	# 			;;
	# 		local|opt|usr)
	# 			export LIBSH_PATH="$LIBSH_PATH:$HOME/.local/share/my-bash-libs"
	# 			;;
	# 	esac
	# }

	# Optional: clean up custom state when LibSH is unloaded or before switching.
	# Arguments: $1 = previous LIBSH_MODE
	# libsh_env_post_unload() {
	# 	unset MY_CUSTOM_LIB_VAR
	# }

	libsh-env init   # load current LibSH mode
fi

# Open a fresh, completely clean shell with no preloaded LibSH (without altering saved state)
alias cleanshell='exec env -u LIBSH_HOME -u LIBSH_PATH -u LIBSH_DIRTY LIBSH_MODE=none bash'
