# shellcheck shell=bash

# LIBSH_PATH may also contain assets :)

# Optionally prepend external lib to LIBSH_PATH:
export LIBSH_PATH="$HOME/dev/my/my-bash-libs"

# Bootstrap LibSH
# shellcheck source=/dev/null
[[ -r "$HOME/.local/bin/libsh-env" ]] && . "$HOME/.local/bin/libsh-env"
libsh-env load "${LIBSH_MODE:-auto}"

# Optionally append external lib to LIBSH_PATH:
export LIBSH_PATH="$HOME/.local/share/my-bash-libs:$LIBSH_HOME/lib"

# Open a fresh, completely clean shell with no preloaded LibSH
alias cleanshell='exec env -u LIBSH_HOME -u LIBSH_PATH -u LIBSH_DIRTY LIBSH_MODE=none bash'
