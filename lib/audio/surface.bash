# SPDX-FileCopyrightText: 2026 Zenaan Harkness <queries@freedbms.net>
# SPDX-License-Identifier: GPL-3.0-or-later OR LGPL-3.0-or-later OR MIT

# @file lib/audio/surface.bash
# @version 0.1.0
# @brief Surface button interaction state machine, multi-button chords, and layer router.
# @description
#   Translates raw normalized control events (`fader`, `fader_touch`, `pan_encoder`,
#   `btn_*`) from `ctrl_<driver>_parse` into bound parameter operations, user shell
#   commands, and layer transitions according to compiled YAML bindings (`CFG_FLAT`).
#
#   Supported button modes (defined in `etc/fob-types.yml`):
#   - `off`, `momentary`, `toggle`, `hold_toggle`, `timed_hold`, `ramped`
#   - `double_click`, `triple_click`, `double_hold`, `triple_hold`
#   - `layer_shift`, `layer_select` (with long-press reset to layer 0)
#   - Multi-button `combo` chords (e.g., `[btn_shift, btn_output]`)

libsh guard && return 0
[[ -v AUDIO_SURFACE_VERSION ]] || readonly AUDIO_SURFACE_VERSION="0.1.0"

libsh source core/msg

# Optional timer scheduler hook overridden by daemon (writes `TIMER <token>` to $mux_fd)
: "${SURFACE_TIMER_FN:=}"

# Per-surface layer & button interaction state
declare -gA _surf_layer=()          # dev_id -> active layer int (default 0)
declare -gA _surf_layer_armed=()    # dev_id -> 1 if layer_select is armed
declare -gA _surf_layer_temp=()     # dev_id -> 1 if layer_shift is held momentarily
declare -gA _surf_down=()           # "${dev_id}:${ctrl}" -> 1 while pressed
declare -gA _surf_press_ms=()       # "${dev_id}:${ctrl}" -> press timestamp in ms
declare -gA _surf_click_count=()    # "${dev_id}:${ctrl}" -> rapid click count (1..3)
declare -gA _surf_last_click_ms=()  # "${dev_id}:${ctrl}" -> last press timestamp in ms
declare -gA _surf_hold_fired=()     # "${dev_id}:${ctrl}" -> 1 once hold threshold fired
declare -gA _surf_ramp_stage=()     # "${dev_id}:${ctrl}" -> current ramp stage (0..3)
declare -gA _surf_timer_seq=()      # "${dev_id}:${ctrl}" -> monotonic generation ID

# Monotonic millisecond timestamp using Bash 5+ $EPOCHREALTIME (zero subshells)
_surf_now_ms() {
	local -n _audio_surface_now_ms_out="$1"
	local _rt="${EPOCHREALTIME/./}"
	_audio_surface_now_ms_out=$(( 10#${_rt:0:${#_rt}-3} ))
}

# Schedule an asynchronous timer token (ignored if superseded by a newer generation ID)
_surf_arm_timer() {
	local _dev="$1" _ctrl="$2" _delay_ms="$3" _kind="$4"
	local _key="${_dev}:${_ctrl}"
	local _gen=$(( ${_surf_timer_seq[$_key]:-0} + 1 ))
	_surf_timer_seq["$_key"]="$_gen"

	local _sec=""
	printf -v _sec '%d.%03d' "$(( _delay_ms / 1000 ))" "$(( _delay_ms % 1000 ))"
	local _token="${_dev}|${_ctrl}|${_gen}|${_kind}"

	if [[ -n "${SURFACE_TIMER_FN:-}" ]] && declare -F "$SURFACE_TIMER_FN" >/dev/null; then
		"$SURFACE_TIMER_FN" "$_sec" "$_token"
	fi
}

# @description Reset all ephemeral button/layer state for <dev_id> (called on connect/disconnect).
surface_reset() {
	local _dev="$1" _k=""
	_surf_layer["$_dev"]=0
	_surf_layer_armed["$_dev"]=0
	_surf_layer_temp["$_dev"]=0
	for _k in "${!_surf_down[@]}"; do
		[[ "$_k" == "${_dev}:"* ]] && unset '_surf_down[$_k]' '_surf_press_ms[$_k]' \
			'_surf_click_count[$_k]' '_surf_last_click_ms[$_k]' \
			'_surf_hold_fired[$_k]' '_surf_ramp_stage[$_k]' '_surf_timer_seq[$_k]'
	done
}

# @description Dispatch a resolved binding action to the daemon's action executor.
#   Override `fob_exec_binding` in `bin/fob` to apply parameter changes or commands.
fob_exec_binding() {
	(( ${DEBUG:-0} > 0 )) && msg_debug "[SURFACE ACTION]" "$*"
	return 0
}

# @description Process an expired timer token emitted from `$mux_fd` (`TIMER <token>`).
surface_on_timer() {
	local _token="$1"
	local _dev="" _ctrl="" _gen="" _kind=""
	IFS='|' read -r _dev _ctrl _gen _kind <<< "$_token"
	local _key="${_dev}:${_ctrl}"

	# Ignore stale timers superseded by newer presses/releases
	[[ "${_surf_timer_seq[$_key]:-0}" == "$_gen" ]] || return 0

	local _down="${_surf_down[$_key]:-0}"
	local _layer="${_surf_layer[$_dev]:-0}"

	case "$_kind" in
		hold_toggle)
			if (( _down == 1 )); then
				_surf_hold_fired["$_key"]=1
				fob_exec_binding "$_dev" "$_layer" "$_ctrl" "momentary_on" "1"
			fi
			;;
		layer_reset)
			if (( _down == 1 )); then
				_surf_hold_fired["$_key"]=1
				_surf_layer["$_dev"]=0
				_surf_layer_armed["$_dev"]=0
				_surf_layer_temp["$_dev"]=0
				msg_info "Surface ($_dev) layer:" "0 (reset)"
				fob_exec_binding "$_dev" "0" "$_ctrl" "layer_changed" "0"
			fi
			;;
		ramp_1|ramp_2|ramp_3)
			if (( _down == 1 )); then
				local _stage="${_kind#ramp_}"
				_surf_ramp_stage["$_key"]="$_stage"
				fob_exec_binding "$_dev" "$_layer" "$_ctrl" "ramped_tick" "$_stage"
				if (( _stage == 1 )); then
					_surf_arm_timer "$_dev" "$_ctrl" 800 "ramp_2"
				elif (( _stage == 2 )); then
					_surf_arm_timer "$_dev" "$_ctrl" 1300 "ramp_3"
				fi
			fi
			;;
		click_window)
			# Multi-click window expired without further presses: flush single-click if applicable
			local _cnt="${_surf_click_count[$_key]:-0}"
			_surf_click_count["$_key"]=0
			if (( _cnt == 1 && _down == 0 )); then
				fob_exec_binding "$_dev" "$_layer" "$_ctrl" "single_click" "1"
			fi
			;;
	esac
	return 0
}

# @description Process a normalized control event from `ctrl_<driver>_parse`.
# @arg $1 string Surface ID (`fp1`).
# @arg $2 string Control ID (`fader`, `fader_touch`, `pan_encoder`, `btn_*`).
# @arg $3 string Event kind (`abs`, `rel`, `gate`, `btn`).
# @arg $4 int Normalized value.
# @arg $5 string Optional resolved binding mode (defaults to `direct`/`step`/`hold`/`toggle` lookup).
surface_on_event() {
	local _dev="$1" _ctrl="$2" _kind="$3" _val="$4" _mode="${5:-}"
	local _layer="${_surf_layer[$_dev]:-0}"
	local _key="${_dev}:${_ctrl}"

	# Continuous / relative / touch-gate controls bypass button state machines
	if [[ "$_kind" != "btn" ]]; then
		fob_exec_binding "$_dev" "$_layer" "$_ctrl" "$_kind" "$_val"
		return 0
	fi

	local _now=0
	_surf_now_ms _now

	# Check if layer_select is armed: next pressed button selects target layer
	if (( _val == 1 && ${_surf_layer_armed[$_dev]:-0} == 1 )); then
		_surf_layer_armed["$_dev"]=0
		fob_exec_binding "$_dev" "$_layer" "$_ctrl" "layer_select_pick" "1"
		return 0
	fi

	# Check multi-button chord (`combo`): if another button is currently held down
	if (( _val == 1 )); then
		local _other=""
		for _other in "${!_surf_down[@]}"; do
			if [[ "$_other" == "${_dev}:"* && "$_other" != "$_key" && "${_surf_down[$_other]}" == "1" ]]; then
				local _held_ctrl="${_other#"${_dev}":}"
				if fob_exec_binding "$_dev" "$_layer" "${_held_ctrl}+${_ctrl}" "combo" "1"; then
					_surf_hold_fired["$_other"]=1
					_surf_hold_fired["$_key"]=1
					return 0
				fi
			fi
		done
	fi

	if (( _val == 1 )); then
		_surf_down["$_key"]=1
		_surf_press_ms["$_key"]="$_now"
		_surf_hold_fired["$_key"]=0
		_surf_ramp_stage["$_key"]=0

		local _prev_click="${_surf_last_click_ms[$_key]:-0}"
		if (( _now - _prev_click <= 400 )); then
			_surf_click_count["$_key"]=$(( ${_surf_click_count[$_key]:-0} + 1 ))
		else
			_surf_click_count["$_key"]=1
		fi
		_surf_last_click_ms["$_key"]="$_now"

		case "$_mode" in
			off)
				return 0
				;;
			momentary)
				fob_exec_binding "$_dev" "$_layer" "$_ctrl" "momentary" "1"
				;;
			toggle|cycle|set|trigger)
				fob_exec_binding "$_dev" "$_layer" "$_ctrl" "$_mode" "1"
				;;
			hold_toggle)
				_surf_arm_timer "$_dev" "$_ctrl" 1000 "hold_toggle"
				;;
			timed_hold)
				fob_exec_binding "$_dev" "$_layer" "$_ctrl" "timed_hold_start" "0"
				;;
			ramped)
				fob_exec_binding "$_dev" "$_layer" "$_ctrl" "ramped_tick" "0"
				_surf_arm_timer "$_dev" "$_ctrl" 400 "ramp_1"
				;;
			double_click|triple_click)
				local _target_clicks=$(( _mode == "triple_click" ? 3 : 2 ))
				if (( ${_surf_click_count[$_key]} == _target_clicks )); then
					_surf_click_count["$_key"]=0
					_surf_hold_fired["$_key"]=1
					fob_exec_binding "$_dev" "$_layer" "$_ctrl" "$_mode" "1"
				else
					_surf_arm_timer "$_dev" "$_ctrl" 400 "click_window"
				fi
				;;
			layer_shift)
				_surf_layer_temp["$_dev"]=1
				fob_exec_binding "$_dev" "$_layer" "$_ctrl" "layer_shift_down" "1"
				;;
			layer_select)
				_surf_arm_timer "$_dev" "$_ctrl" 1500 "layer_reset"
				;;
			*)
				fob_exec_binding "$_dev" "$_layer" "$_ctrl" "press" "1"
				;;
		esac
	else
		# Button released (_val == 0)
		local _press_t="${_surf_press_ms[$_key]:-$_now}"
		local _held_ms=$(( _now - _press_t ))
		local _was_fired="${_surf_hold_fired[$_key]:-0}"
		_surf_down["$_key"]=0
		# Invalidate pending hold timers
		_surf_timer_seq["$_key"]=$(( ${_surf_timer_seq[$_key]:-0} + 1 ))

		case "$_mode" in
			off|toggle|cycle|set|trigger)
				return 0
				;;
			momentary)
				fob_exec_binding "$_dev" "$_layer" "$_ctrl" "momentary" "0"
				;;
			hold_toggle)
				if (( _was_fired == 1 )); then
					fob_exec_binding "$_dev" "$_layer" "$_ctrl" "momentary_off" "0"
				else
					fob_exec_binding "$_dev" "$_layer" "$_ctrl" "toggle" "1"
				fi
				;;
			timed_hold)
				fob_exec_binding "$_dev" "$_layer" "$_ctrl" "timed_hold_release" "$_held_ms"
				;;
			ramped)
				fob_exec_binding "$_dev" "$_layer" "$_ctrl" "ramped_release" "0"
				;;
			layer_shift)
				if (( _was_fired == 0 )); then
					fob_exec_binding "$_dev" "$_layer" "$_ctrl" "layer_shift_up" "$_held_ms"
				else
					fob_exec_binding "$_dev" "$_layer" "$_ctrl" "layer_shift_up" "999999"
				fi
				;;
			layer_select)
				if (( _was_fired == 0 )); then
					_surf_layer_armed["$_dev"]=1
					msg_info "Surface ($_dev):" "layer select armed"
				fi
				;;
			*)
				if (( _was_fired == 0 )); then
					fob_exec_binding "$_dev" "$_layer" "$_ctrl" "release" "0"
				fi
				;;
		esac
	fi
	return 0
}
