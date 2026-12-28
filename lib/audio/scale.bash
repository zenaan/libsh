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
	local val="$2" sign=1 int_part="" frac_part=""
	[[ "$val" =~ ^-?[0-9]+(\.[0-9]+)?$ ]] || return 1

	if [[ "$val" == -* ]]; then
		sign=-1
		val="${val#-}"
	fi

	if [[ "$val" == *.* ]]; then
		int_part="${val%%.*}"
		frac_part="${val#*.}"
	else
		int_part="$val"
		frac_part=""
	fi

	: "${int_part:=0}"
	frac_part="${frac_part}000000"
	frac_part="${frac_part:0:6}"

	_scale_f2m_out=$(( sign * (10#$int_part * 1000000 + 10#$frac_part) ))
	return 0
}

# @description Format signed micro-units (x 10^6) as a 6-decimal float string (e.g. -500000 -> "-0.500000").
# @arg $1 string Name of output variable (`local -n`).
# @arg $2 int Signed micro-units.
scale_micros_to_float() {
	local -n _scale_m2f_out="$1"
	local micros="$2" sign="" abs_m=0 int_part=0 frac_part=0

	if (( micros < 0 )); then
		sign="-"
		abs_m=$(( -micros ))
	else
		abs_m="$micros"
	fi

	int_part=$(( abs_m / 1000000 ))
	frac_part=$(( abs_m % 1000000 ))
	printf -v _scale_m2f_out '%s%d.%06d' "$sign" "$int_part" "$frac_part"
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
	local curve="$2" min_s="$3" max_s="$4" raw_s="$5" invert="${6:-0}"
	local min_m=0 max_m=0 raw_m=0 span=0 norm=0

	case "$curve" in
		linear)
			scale_float_to_micros min_m "$min_s" || return 1
			scale_float_to_micros max_m "$max_s" || return 1
			scale_float_to_micros raw_m "$raw_s" || return 1
			span=$(( max_m - min_m ))
			(( span == 0 )) && return 1
			norm=$(( ((raw_m - min_m) * SCALE_NORM_MAX + (span / 2)) / span ))
			;;
		bool)
			if [[ "$raw_s" == 1* || "$raw_s" == "true" || "$raw_s" == "on" ]]; then
				norm=$SCALE_NORM_MAX
			else
				norm=$SCALE_NORM_MIN
			fi
			(( invert )) && norm=$(( SCALE_NORM_MAX - norm ))
			;;
		enum_range)
			scale_float_to_micros raw_m "$raw_s" || return 1
			local idx=$(( (raw_m + (raw_m >= 0 ? 500000 : -500000)) / 1000000 ))
			span=$(( max_s - min_s ))
			(( span <= 0 )) && return 1
			norm=$(( ((idx - min_s) * SCALE_NORM_MAX + (span / 2)) / span ))
			;;
		*)
			msg_error "audio/scale scale_to_norm():" "unknown curve '$curve'"
			return 1
			;;
	esac

	(( norm < SCALE_NORM_MIN )) && norm=$SCALE_NORM_MIN
	(( norm > SCALE_NORM_MAX )) && norm=$SCALE_NORM_MAX
	_scale_to_norm_out="$norm"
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
	local curve="$2" min_s="$3" max_s="$4" norm="$5" invert="${6:-0}"
	local min_m=0 max_m=0 span=0 val_m=0

	(( norm < SCALE_NORM_MIN )) && norm=$SCALE_NORM_MIN
	(( norm > SCALE_NORM_MAX )) && norm=$SCALE_NORM_MAX

	case "$curve" in
		linear)
			scale_float_to_micros min_m "$min_s" || return 1
			scale_float_to_micros max_m "$max_s" || return 1
			span=$(( max_m - min_m ))
			val_m=$(( min_m + (norm * span + (SCALE_NORM_MAX / 2)) / SCALE_NORM_MAX ))
			scale_micros_to_float _scale_from_norm_out "$val_m"
			;;
		bool)
			local bit=0
			(( norm >= 500000 )) && bit=1
			(( invert )) && bit=$(( 1 - bit ))
			_scale_from_norm_out="$bit"
			;;
		enum_range)
			span=$(( max_s - min_s ))
			_scale_from_norm_out=$(( min_s + (norm * span + (SCALE_NORM_MAX / 2)) / SCALE_NORM_MAX ))
			;;
		midi_7bit)
			_scale_from_norm_out=$(( (norm * 127 + 500000) / SCALE_NORM_MAX ))
			;;
		midi_10bit)
			_scale_from_norm_out=$(( (norm * 1000 + 500000) / SCALE_NORM_MAX ))
			;;
		*)
			msg_error "audio/scale scale_from_norm():" "unknown curve '$curve'"
			return 1
			;;
	esac
	return 0
}
