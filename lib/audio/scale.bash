# SPDX-FileCopyrightText: 2026 Zenaan Harkness <queries@freedbms.net>
# SPDX-License-Identifier: GPL-3.0-or-later OR LGPL-3.0-or-later OR MIT

# @file lib/audio/scale.bash
# @version 0.1.0
# @brief Zero-subshell fixed-point curve scaling between canonical micro-units (0..1000000) and host/controller domains.
# @description
#   Architectural Contract:
#   - All logical parameter state inside `fob` is stored in canonical normalized
#     integer micro-units (`0..1000000`, representing `0.000000` to `1.000000`).
#   - Controller drivers convert hardware units (e.g., 10-bit fader `0..1000`,
#     7-bit CC `0..127`) into `0..1000000` on input, and back on feedback.
#   - Host adapters convert `0..1000000` into target parameter domains (e.g.,
#     Carla rack gain `0.0..1.27`, dB trim `-20.0..20.0`, bipolar pan `-1.0..1.0`,
#     or boolean/enum values) using descriptor fields from `etc/fob-types.yml`.
#   - All functions populate a caller variable via `local -n` with zero forks.

libsh guard && return 0
[[ -v AUDIO_SCALE_VERSION ]] || readonly AUDIO_SCALE_VERSION="0.1.0"

libsh source core/msg

readonly SCALE_NORM_MIN=0
readonly SCALE_NORM_MAX=1000000

# @description Parse a signed decimal float string (e.g. "-20.0", "1.27") into signed micro-units (x 10^6).
# @arg $1 string Name of output variable (`local -n`).
# @arg $2 string Decimal number string.
scale_float_to_micros() {
	local -n _scale_f2m_out="$1"
	local _s_val="$2" _s_sign=1 _s_int="" _s_frac=""
	[[ "$_s_val" =~ ^-?[0-9]+(\.[0-9]+)?$ ]] || return 1

	if [[ "$_s_val" == -* ]]; then
		_s_sign=-1
		_s_val="${_s_val#-}"
	fi

	if [[ "$_s_val" == *.* ]]; then
		_s_int="${_s_val%%.*}"
		_s_frac="${_s_val#*.}"
	else
		_s_int="$_s_val"
		_s_frac=""
	fi

	: "${_s_int:=0}"
	_s_frac="${_s_frac}000000"
	_s_frac="${_s_frac:0:6}"

	_scale_f2m_out=$(( _s_sign * (10#$_s_int * 1000000 + 10#$_s_frac) ))
	return 0
}

# @description Format signed micro-units (x 10^6) as a 6-decimal float string (e.g. -500000 -> "-0.500000").
# @arg $1 string Name of output variable (`local -n`).
# @arg $2 int Signed micro-units.
scale_micros_to_float() {
	local -n _scale_m2f_out="$1"
	local _s_micros="$2" _s_sign="" _s_abs=0 _s_int=0 _s_frac=0

	if (( _s_micros < 0 )); then
		_s_sign="-"
		_s_abs=$(( -_s_micros ))
	else
		_s_abs="$_s_micros"
	fi

	_s_int=$(( _s_abs / 1000000 ))
	_s_frac=$(( _s_abs % 1000000 ))
	printf -v _scale_m2f_out '%s%d.%06d' "$_s_sign" "$_s_int" "$_s_frac"
}

# @description Convert a raw float/int domain value into canonical normalized micro-units (0..1000000).
# @arg $1 string Name of output variable (`local -n`).
# @arg $2 string Curve/domain type: `linear` | `bool` | `enum_range`.
# @arg $3 string Domain minimum (float for `linear`, int for `enum_range`, ignored for `bool`).
# @arg $4 string Domain maximum (float for `linear`, int for `enum_range`, ignored for `bool`).
# @arg $5 string Raw input value.
# @arg $6 string Optional `invert=1` flag for `bool` domains (default `0`).
scale_to_norm() {
	local -n _scale_to_norm_out="$1"
	local _s_curve="$2" _s_min="$3" _s_max="$4" _s_raw="$5" _s_inv="${6:-0}"
	local _s_min_m=0 _s_max_m=0 _s_raw_m=0 _s_span=0 _s_norm=0

	case "$_s_curve" in
		linear)
			scale_float_to_micros _s_min_m "$_s_min" || return 1
			scale_float_to_micros _s_max_m "$_s_max" || return 1
			scale_float_to_micros _s_raw_m "$_s_raw" || return 1
			_s_span=$(( _s_max_m - _s_min_m ))
			(( _s_span == 0 )) && return 1
			_s_norm=$(( ((_s_raw_m - _s_min_m) * SCALE_NORM_MAX + (_s_span / 2)) / _s_span ))
			;;
		bool)
			if [[ "$_s_raw" == 1* || "$_s_raw" == "true" || "$_s_raw" == "on" ]]; then
				_s_norm=$SCALE_NORM_MAX
			else
				_s_norm=$SCALE_NORM_MIN
			fi
			(( _s_inv )) && _s_norm=$(( SCALE_NORM_MAX - _s_norm ))
			;;
		enum_range|enum_set)
			scale_float_to_micros _s_raw_m "$_s_raw" || return 1
			local _s_idx=$(( (_s_raw_m + (_s_raw_m >= 0 ? 500000 : -500000)) / 1000000 ))
			_s_span=$(( _s_max - _s_min ))
			(( _s_span <= 0 )) && return 1
			_s_norm=$(( ((_s_idx - _s_min) * SCALE_NORM_MAX + (_s_span / 2)) / _s_span ))
			;;
		*)
			msg_error "audio/scale scale_to_norm():" "unknown curve '$_s_curve'"
			return 1
			;;
	esac

	(( _s_norm < SCALE_NORM_MIN )) && _s_norm=$SCALE_NORM_MIN
	(( _s_norm > SCALE_NORM_MAX )) && _s_norm=$SCALE_NORM_MAX
	_scale_to_norm_out="$_s_norm"
	return 0
}

# @description Convert canonical normalized micro-units (0..1000000) into a target domain value.
# @arg $1 string Name of output variable (`local -n`).
# @arg $2 string Curve/domain type: `linear` | `bool` | `enum_range` | `midi_7bit` | `midi_10bit`.
# @arg $3 string Domain minimum (float/int; ignored for `bool`, `midi_7bit`, `midi_10bit`).
# @arg $4 string Domain maximum (float/int; ignored for `bool`, `midi_7bit`, `midi_10bit`).
# @arg $5 int Canonical normalized value (`0..1000000`).
# @arg $6 string Optional `invert=1` flag for `bool` domains (default `0`).
scale_from_norm() {
	local -n _scale_from_norm_out="$1"
	local _s_curve="$2" _s_min="$3" _s_max="$4" _s_norm="$5" _s_inv="${6:-0}"
	local _s_min_m=0 _s_max_m=0 _s_span=0 _s_val_m=0

	(( _s_norm < SCALE_NORM_MIN )) && _s_norm=$SCALE_NORM_MIN
	(( _s_norm > SCALE_NORM_MAX )) && _s_norm=$SCALE_NORM_MAX

	case "$_s_curve" in
		linear)
			scale_float_to_micros _s_min_m "$_s_min" || return 1
			scale_float_to_micros _s_max_m "$_s_max" || return 1
			_s_span=$(( _s_max_m - _s_min_m ))
			_s_val_m=$(( _s_min_m + (_s_norm * _s_span + (SCALE_NORM_MAX / 2)) / SCALE_NORM_MAX ))
			scale_micros_to_float _scale_from_norm_out "$_s_val_m"
			;;
		bool)
			local _s_bit=0
			(( _s_norm >= 500000 )) && _s_bit=1
			(( _s_inv )) && _s_bit=$(( 1 - _s_bit ))
			_scale_from_norm_out="$_s_bit"
			;;
		enum_range)
			_s_span=$(( _s_max - _s_min ))
			_scale_from_norm_out=$(( _s_min + (_s_norm * _s_span + (SCALE_NORM_MAX / 2)) / SCALE_NORM_MAX ))
			;;
		midi_7bit)
			_scale_from_norm_out=$(( (_s_norm * 127 + 500000) / SCALE_NORM_MAX ))
			;;
		midi_10bit)
			_scale_from_norm_out=$(( (_s_norm * 1000 + 500000) / SCALE_NORM_MAX ))
			;;
		midi_7bit_enum)
			local _s_buckets=$(( _s_max - _s_min + 1 ))
			(( _s_buckets <= 0 )) && return 1
			local _s_idx=0
			_s_span=$(( _s_max - _s_min ))
			_s_idx=$(( _s_min + (_s_norm * _s_span + (SCALE_NORM_MAX / 2)) / SCALE_NORM_MAX ))
			_scale_from_norm_out=$(( ((_s_idx - _s_min) * 127 + (_s_buckets / 2)) / _s_buckets ))
			;;
		*)
			msg_error "audio/scale scale_from_norm():" "unknown curve '$_s_curve'"
			return 1
			;;
	esac
	return 0
}
