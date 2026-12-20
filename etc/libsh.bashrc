# DO NOT EDIT - changes to this file will be overwritten on upgrade.
# In your .bashrc, either source this file, or copy the lines below, to auto-load LibSH.

# Bootstrap LibSH
if [[ -r "$HOME/.local/bin/libsh-env" ]]; then
	# shellcheck source=/dev/null
	. "$HOME/.local/bin/libsh-env"      # load LibSH environment manager
	#libsh_env_post_load() { ...; }     # post load hook - customize LIBSH_PATH, custom env
	#libsh_env_post_unload() { ...; }   # post unload hook - clean up custom env
	libsh-env init                      # load current LibSH mode
fi
