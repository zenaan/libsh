# shellcheck shell=bash

# Bootstrap LibSH
# shellcheck source=/dev/null
[[ -r "$HOME/.local/bin/libsh-env" ]] && . "$HOME/.local/bin/libsh-env"
libsh-env load "${LIBSH_MODE:-auto}"

# Open a fresh, completely clean shell with no preloaded LibSH
alias cleanshell='exec env -u LIBSH_HOME -u LIBSH_PATH -u LIBSH_DIRTY LIBSH_MODE=none bash'
