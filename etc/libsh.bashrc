# shellcheck shell=bash


# Bootstrap LibSH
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

	libsh-env load "${LIBSH_MODE:-auto}"   # load current LibSH mode
fi

# Open a fresh, completely clean shell with no preloaded LibSH
alias cleanshell='exec env -u LIBSH_HOME -u LIBSH_PATH -u LIBSH_DIRTY LIBSH_MODE=none bash'
