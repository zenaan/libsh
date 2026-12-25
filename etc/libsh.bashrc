# SPDX-FileCopyrightText: 2026 Zenaan Harkness <queries@freedbms.net>
# SPDX-License-Identifier: GPL-3.0-or-later OR LGPL-3.0-or-later OR MIT
# shellcheck shell=bash

# DO NOT EDIT - changes to this file will be overwritten on upgrade.

# In your .bashrc, source this file or copy the lines below to load LibSH in
# new shells; use `libsh-env` to unload and load LibSH from your current shell
# and all new shells, and to switch between LibSH installs and/or LibSH
# checkouts.
#
# To customize LIBSH_PATH, define `libsh_env_post_load` in your .bashrc before
# sourcing this file (or in a copied snippet before calling `libsh-env init`):
#
#   libsh_env_post_load() { export LIBSH_PATH="$HOME/dev/my-modules:$LIBSH_PATH"; }
#
# NOTE: If you pass a mode (such as dev) e.g `libsh-env init dev` in `.bashrc`,
#       then that mode will always be chosen in newly launched shells, overriding
#       the libsh-env persisted mode.

_libsh_etc_dir="${BASH_SOURCE[0]}"
[[ "$_libsh_etc_dir" != */* ]] && _libsh_etc_dir="./$_libsh_etc_dir"
[[ -L "$_libsh_etc_dir" ]] && _libsh_etc_dir="$(command readlink -f -- "$_libsh_etc_dir")"  # handle symlinked .bashrc
_libsh_etc_dir="${_libsh_etc_dir%/*}"
[[ "$_libsh_etc_dir" == -* ]] && _libsh_etc_dir="./$_libsh_etc_dir"
_libsh_etc_dir="$(unset CDPATH; builtin cd -P "$_libsh_etc_dir" >/dev/null 2>&1 && printf '%s\n' "$PWD")"
_libsh_env_bin=""
if [[ -r "$_libsh_etc_dir/../bin/libsh-env" ]]; then
	# Raw repo checkout or /opt/libsh layout (<root>/etc/libsh.bashrc -> <root>/bin/libsh-env)
	_libsh_env_bin="$_libsh_etc_dir/../bin/libsh-env"
elif [[ "$_libsh_etc_dir" == */share/libsh/etc && -r "${_libsh_etc_dir%/share/libsh/etc}/bin/libsh-env" ]]; then
	# FHS prefix install (<prefix>/share/libsh/etc/libsh.bashrc -> <prefix>/bin/libsh-env)
	_libsh_env_bin="${_libsh_etc_dir%/share/libsh/etc}/bin/libsh-env"
elif command -v libsh-env >/dev/null 2>&1; then
	_libsh_env_bin="$(command -v libsh-env)"
fi
unset _libsh_etc_dir

if [[ -n "$_libsh_env_bin" ]]; then
	# shellcheck source=/dev/null
	. "$_libsh_env_bin"                 # load LibSH environment manager
	# declare environment hooks (if you use them) prior to sourcing this file:
	#libsh_env_post_load() { ...; }     # post load hook - customize LIBSH_PATH, custom env
	#libsh_env_post_unload() { ...; }   # post unload hook - clean up custom env
	#libsh_env_pre_load() { ...; }      # pre LibSH load hook
	libsh-env init -q "$@"              # load current persisted LibSH mode or `auto` (optional default: $1)
fi
unset _libsh_env_bin

# Optional cleanshell helper:
#alias cleanshell='env -u LIBSH_HOME -u LIBSH_PATH -u LIBSH_DIRTY LIBSH_MODE=none bash'
