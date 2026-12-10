# shellcheck disable=SC1091
. "${LIBSH_HOME:-${XDG_DATA_HOME:-${HOME:+$HOME/.local/share}}/libsh}/libsh.bash" 2>/dev/null \
	|| . "/usr/local/share/libsh/libsh.bash" 2>/dev/null \
	|| . "/opt/libsh/libsh.bash" 2>/dev/null \
	|| . "/usr/share/libsh/libsh.bash" \
	|| exit 1

