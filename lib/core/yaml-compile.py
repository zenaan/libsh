#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 Zenaan Harkness <queries@freedbms.net>
# SPDX-License-Identifier: GPL-3.0-or-later OR LGPL-3.0-or-later OR MIT

# @file lib/core/yaml-compile.py
# @version 0.2.0
# @brief Layered YAML-to-Bash associative array compiler for LibSH.

import argparse
import os
import sys

try:
    import yaml
except ImportError:
    print("FATAL: PyYAML is required (install python3-yaml)", file=sys.stderr)
    sys.exit(2)


def _binding_key(bind):
    """Canonical identity key for a binding entry: (surface, layer, control, combo_tuple)."""
    surf = str(bind.get("surface", ""))
    layer = "" if bind.get("layer") is None else str(bind.get("layer"))
    ctrl = str(bind.get("control", ""))
    combo = tuple(str(x) for x in (bind.get("combo") or []))
    return (surf, layer, ctrl, combo)


def merge_bindings(base_list, override_list):
    """Merge override bindings into base_list by (surface, layer, control, combo) key."""
    merged = [dict(b) if isinstance(b, dict) else b for b in (base_list or [])]
    index_by_key = {}
    for idx, item in enumerate(merged):
        if isinstance(item, dict):
            index_by_key[_binding_key(item)] = idx

    for item in override_list or []:
        if not isinstance(item, dict):
            merged.append(item)
            continue
        key = _binding_key(item)
        if key in index_by_key:
            merged[index_by_key[key]] = deep_merge(merged[index_by_key[key]], item)
        else:
            index_by_key[key] = len(merged)
            merged.append(dict(item))
    return merged


def deep_merge(base, override):
    """Merge override into base; dicts merge recursively, bindings merge by key."""
    if not isinstance(base, dict) or not isinstance(override, dict):
        return override
    merged = dict(base)
    for k, v in override.items():
        if k == "bindings" and isinstance(merged.get(k), list) and isinstance(v, list):
            merged[k] = merge_bindings(merged[k], v)
        elif k in merged and isinstance(merged[k], dict) and isinstance(v, dict):
            merged[k] = deep_merge(merged[k], v)
        else:
            merged[k] = v
    return merged


def bash_quote(val):
    """Single-quote a string safely for GNU Bash evaluation."""
    if val is None:
        return "''"
    if isinstance(val, bool):
        s = "1" if val else "0"
    elif isinstance(val, (list, tuple)):
        s = ",".join(str(x) for x in val)
    else:
        s = str(val)
    return "'" + s.replace("'", "'\\''") + "'"


def flatten_dict(data, prefix="", out=None):
    """Flatten nested dicts into dotted keys for generic LibSH config consumers."""
    if out is None:
        out = {}
    if isinstance(data, dict):
        for k, v in data.items():
            key = f"{prefix}.{k}" if prefix else str(k)
            flatten_dict(v, key, out)
    elif isinstance(data, list):
        out[prefix] = ",".join(str(x) for x in data)
        out[f"{prefix}.__count"] = str(len(data))
        for idx, item in enumerate(data):
            flatten_dict(item, f"{prefix}.{idx}", out)
    else:
        out[prefix] = data
    return out


def normalize_yaml_11(cfg):
    """Normalize YAML 1.1 implicit bools (off/on) back to strings in string-typed fields."""
    settings = cfg.get("settings")
    if isinstance(settings, dict) and settings.get("unassigned_button_led") is False:
        settings["unassigned_button_led"] = "off"

    bmodes = cfg.get("button_modes")
    if isinstance(bmodes, dict) and False in bmodes:
        bmodes["off"] = bmodes.pop(False)

    for bind in cfg.get("bindings") or []:
        if not isinstance(bind, dict):
            continue
        if bind.get("mode") is False:
            bind["mode"] = "off"
        if bind.get("led") is False:
            bind["led"] = "off"


def _iter_shadows(pdef, targets_map=None):
    """Yield (shadow_name, resolved_shadow_dict) supporting dict, list of target names, or single shadow."""
    targets_map = targets_map or {}
    shadows = pdef.get("shadows")
    if isinstance(shadows, dict):
        for name, sdef in shadows.items():
            if isinstance(sdef, dict):
                yield str(name), sdef
            elif isinstance(sdef, str) and isinstance(targets_map.get(sdef), dict):
                yield str(name), targets_map[sdef]
    elif isinstance(shadows, list):
        for entry in shadows:
            if isinstance(entry, str) and isinstance(targets_map.get(entry), dict):
                yield entry, targets_map[entry]
            elif isinstance(entry, dict):
                name = str(entry.get("name") or entry.get("target") or "default")
                yield name, entry
    elif isinstance(pdef.get("shadow"), dict):
        yield "default", pdef["shadow"]
    elif isinstance(pdef.get("shadow"), str) and isinstance(targets_map.get(pdef["shadow"]), dict):
        yield pdef["shadow"], targets_map[pdef["shadow"]]


def _active_shadow_name(pdef, targets_map=None):
    """Return initial active shadow name, preferring explicit `default` on multi-shadow params."""
    resolved = list(_iter_shadows(pdef, targets_map))
    valid_names = [name for name, _ in resolved]
    shadows = pdef.get("shadows")

    if isinstance(shadows, (dict, list)) and pdef.get("default") is not None:
        cand = str(pdef["default"])
        if not valid_names or cand in valid_names:
            return cand
    if pdef.get("active_shadow"):
        cand = str(pdef["active_shadow"])
        if not valid_names or cand in valid_names:
            return cand
    if isinstance(pdef.get("shadow"), str):
        return pdef["shadow"]
    return valid_names[0] if valid_names else "default"


def _collect_schema_keys(base_cfg):
    """Derive allowed field sets dynamically from base YAML layers (zero hardcoded lists)."""
    top_keys = {str(k) for k in base_cfg.keys() if not str(k).startswith("_")} | {"targets"}
    settings_keys = {
        str(k) for k in (base_cfg.get("settings") or {}).keys() if not str(k).startswith("_")
    }

    types_sec = base_cfg.get("types") or {}
    param_keys = {"domain", "shadow", "shadows", "active_shadow", "default", "snap_points"}
    for ddef in (types_sec.get("domains") or {}).values():
        if isinstance(ddef, dict):
            param_keys.update(str(f) for f in (ddef.get("fields") or []))
    for pdef in (base_cfg.get("params") or {}).values():
        if isinstance(pdef, dict):
            param_keys.update(str(k) for k in pdef.keys() if not str(k).startswith("_"))

    shadow_keys = {"host", "plugin", "target", "curve", "min", "max", "out_transport", "midi_ch", "midi_cc", "invert"}
    for sdef in (types_sec.get("shadows") or {}).values():
        if isinstance(sdef, dict):
            shadow_keys.update(str(f) for f in (sdef.get("fields") or []))
    for tdef in (base_cfg.get("targets") or {}).values():
        if isinstance(tdef, dict):
            shadow_keys.update(str(k) for k in tdef.keys() if not str(k).startswith("_"))

    binding_keys = {"surface", "layer", "control", "combo", "param", "mode", "step", "value", "led", "target_layer", "action", "cmd"}
    for mdef in (base_cfg.get("binding_modes") or {}).values():
        if isinstance(mdef, dict):
            binding_keys.update(str(f) for f in (mdef.get("fields") or []))
    for bdef in base_cfg.get("bindings") or []:
        if isinstance(bdef, dict):
            binding_keys.update(str(k) for k in bdef.keys() if not str(k).startswith("_"))

    return {
        "top": top_keys,
        "settings": settings_keys,
        "param": param_keys,
        "shadow": shadow_keys,
        "binding": binding_keys,
    }


def _check_unknown_keys(mapping, allowed, context, errors):
    if not isinstance(mapping, dict) or not allowed:
        return
    for k in mapping.keys():
        sk = str(k)
        if sk.startswith("_"):
            continue
        if sk not in allowed:
            errors.append(f"{context}: unknown key '{sk}' (allowed: {', '.join(sorted(allowed))})")


def validate_fob_schema(cfg, schema_keys=None, base_cfg=None):
    base_ver = base_cfg.get("schema_version")
    user_ver = cfg.get("schema_version")
    if base_ver is not None and user_ver is not None and str(user_ver) != str(base_ver):
        errors.append(
            f"schema_version mismatch: got '{user_ver}', expected '{base_ver}' (update user config or run 'zudio lint')"
        )

    """Validate merged config against types, curves, targets, and interaction modes."""
    errors = []
    schema_keys = schema_keys or {}

    if isinstance(base_cfg, dict):
        base_ver = base_cfg.get("schema_version")
        user_ver = cfg.get("schema_version")
        if base_ver is not None and user_ver is not None and str(user_ver) != str(base_ver):
            errors.append(
                f"schema_version mismatch: got '{user_ver}', expected '{base_ver}' (update user config or run 'zudio lint')"
            )

    _check_unknown_keys(cfg, schema_keys.get("top"), "root", errors)
    _check_unknown_keys(cfg.get("settings"), schema_keys.get("settings"), "settings", errors)

    settings = cfg.get("settings") or {}
    unassigned_led = settings.get("unassigned_button_led", "off")
    if unassigned_led not in ("off", "momentary"):
        errors.append(
            f"settings.unassigned_button_led: '{unassigned_led}' invalid (allowed: \"off\", \"momentary\"; toggle disallowed)"
        )

    types_sec = cfg.get("types") or {}
    valid_curves = {
        k for k in (types_sec.get("curves") or {}).keys() if not str(k).startswith("_")
    } | {"linear", "log", "db"}
    valid_modes = (
        {k for k in (cfg.get("button_modes") or {}).keys() if not str(k).startswith("_")}
        | {k for k in (cfg.get("binding_modes") or {}).keys() if not str(k).startswith("_")}
        | {"direct", "hold", "step", "set", "cycle", "trigger"}
    )
    valid_snap_modes = {
     k for k in (cfg.get("snap_modes") or {}).keys() if not str(k).startswith("_")
 } | {"none", "micro_abs", "pct"}

    surfaces = cfg.get("surfaces") or {}
    params = cfg.get("params") or {}
    targets_map = cfg.get("targets") or {}

    for tname, tdef in targets_map.items():
        if str(tname).startswith("_"):
            continue
        if not isinstance(tdef, dict):
            errors.append(f"targets.{tname}: must be a mapping")
            continue
        _check_unknown_keys(tdef, schema_keys.get("shadow"), f"targets.{tname}", errors)
        curve = tdef.get("curve")
        if curve and curve not in valid_curves:
            errors.append(f"targets.{tname}: unknown curve '{curve}'")

    for pname, pdef in params.items():
        if str(pname).startswith("_"):
            continue
        if not isinstance(pdef, dict):
            errors.append(f"params.{pname}: must be a mapping")
            continue
        _check_unknown_keys(pdef, schema_keys.get("param"), f"params.{pname}", errors)
        domain = pdef.get("domain", "range")
        if domain == "enum_range" and ("min" not in pdef or "max" not in pdef):
            errors.append(f"params.{pname}: enum_range requires 'min' and 'max'")
        if domain == "enum_set" and "values" not in pdef:
            errors.append(f"params.{pname}: enum_set requires 'values'")

        if isinstance(pdef.get("shadows"), list):
            for entry in pdef["shadows"]:
                if isinstance(entry, str) and entry not in targets_map:
                    errors.append(f"params.{pname}.shadows: unknown target '{entry}'")
        elif isinstance(pdef.get("shadow"), str) and pdef["shadow"] not in targets_map:
            errors.append(f"params.{pname}.shadow: unknown target '{pdef['shadow']}'")

        for s_key, s_def in _iter_shadows(pdef, targets_map):
            _check_unknown_keys(s_def, schema_keys.get("shadow"), f"params.{pname}.{s_key}", errors)
            curve = s_def.get("curve")
            if curve and curve not in valid_curves:
                errors.append(f"params.{pname} ({s_key}): unknown curve '{curve}'")

        for sidx, sp in enumerate(pdef.get("snap_points") or []):
         if not isinstance(sp, dict):
             errors.append(f"params.{pname}.snap_points[{sidx}]: must be a mapping")
             continue
         smode = sp.get("mode", "micro_abs")
         if smode not in valid_snap_modes:
             errors.append(f"params.{pname}.snap_points[{sidx}]: unknown snap mode '{smode}'")
         if "target" not in sp:
             errors.append(f"params.{pname}.snap_points[{sidx}]: missing 'target'")
         enter_r = sp.get("enter_radius", 0)
         exit_r = sp.get("exit_radius", enter_r)
         if exit_r < enter_r:
             errors.append(
                 f"params.{pname}.snap_points[{sidx}]: exit_radius ({exit_r}) must be >= enter_radius ({enter_r})"
             )

    for idx, bind in enumerate(cfg.get("bindings") or []):
        if not isinstance(bind, dict):
            errors.append(f"bindings[{idx}]: must be a mapping")
            continue
        _check_unknown_keys(bind, schema_keys.get("binding"), f"bindings[{idx}]", errors)
        surf = bind.get("surface")
        if surf and surfaces and surf not in surfaces:
            errors.append(f"bindings[{idx}]: unknown surface '{surf}'")
        mode = bind.get("mode")
        if mode and mode not in valid_modes:
            errors.append(f"bindings[{idx}]: unknown mode '{mode}'")
        param = bind.get("param")
        if param and params and param not in params:
            errors.append(f"bindings[{idx}]: unknown param '{param}'")

    return errors


def _field_str(d, key):
    val = d.get(key)
    if val is None:
        return ""
    if isinstance(val, bool):
        return "1" if val else "0"
    return str(val)


def emit_bash(cfg, prefix="CFG"):
    schema_ver = cfg.get("schema_version", 1)
    lines = [
        "# Auto-generated by lib/core/yaml-compile.py — do not edit manually.",
        f"[[ -v {prefix}_SCHEMA_VERSION ]] || readonly {prefix}_SCHEMA_VERSION={bash_quote(str(schema_ver))}",
        f"declare -gA {prefix}_FLAT=()",
        f"declare -gA {prefix}_FLAT=()",
        f"declare -gA {prefix}_SETTINGS=()",
        f"declare -gA {prefix}_SURFACES=()",
        f"declare -gA {prefix}_HOSTS=()",
        f"declare -gA {prefix}_PARAMS=()",
        f"declare -gA {prefix}_SHADOW_BY_PARAM=()",
        f"declare -gA {prefix}_SHADOW_BY_HOST=()",
        f"declare -ga {prefix}_BINDINGS=()",
        f"declare -gA {prefix}_SNAP_POINTS=()",
        "",
    ]

    flat = flatten_dict(cfg)
    for k in sorted(flat.keys()):
        lines.append(f"{prefix}_FLAT[{bash_quote(k)}]={bash_quote(flat[k])}")
    lines.append("")

    for k, v in sorted((cfg.get("settings") or {}).items()):
        lines.append(f"{prefix}_SETTINGS[{bash_quote(k)}]={bash_quote(v)}")

    for sid, sdef in sorted((cfg.get("surfaces") or {}).items()):
        if not isinstance(sdef, dict):
            continue
        val = "|".join(
            _field_str(sdef, f)
            for f in ("driver", "hw_id", "alsa_name", "usb_vid_pid", "listen_port")
        )
        lines.append(f"{prefix}_SURFACES[{bash_quote(sid)}]={bash_quote(val)}")

    for hid, hdef in sorted((cfg.get("hosts") or {}).items()):
        if not isinstance(hdef, dict):
            continue
        val = "|".join(
            str(hdef.get(f, ""))
            for f in ("driver", "osc_url", "listener_port", "midi_in_port")
        )
        lines.append(f"{prefix}_HOSTS[{bash_quote(hid)}]={bash_quote(val)}")

    targets_map = cfg.get("targets") or {}
    curves_map = (cfg.get("types") or {}).get("curves") or {}

    for pid, pdef in sorted((cfg.get("params") or {}).items()):
        if not isinstance(pdef, dict):
            continue
        active = _active_shadow_name(pdef, targets_map)
        p_row = dict(pdef)
        p_row["active_shadow"] = active
        val = "|".join(
            str(p_row.get(f, ""))
            for f in ("domain", "min", "max", "default", "unit", "curve", "step", "active_shadow")
        )
        lines.append(f"{prefix}_PARAMS[{bash_quote(pid)}]={bash_quote(val)}")

        for sname, sdef in _iter_shadows(pdef, targets_map):
            cdef = curves_map.get(sdef.get("curve", "")) or {}
            merged_s = {**cdef, **sdef}
            sval = "|".join(
                _field_str(merged_s, f)
                for f in ("host", "plugin", "target", "curve", "min", "max", "out_transport", "midi_ch", "midi_cc", "invert")
            )
            lines.append(f"{prefix}_SHADOW_BY_PARAM[{bash_quote(f'{pid}:{sname}')}]={bash_quote(sval)}")
            if sname == active:
                lines.append(f"{prefix}_SHADOW_BY_PARAM[{bash_quote(pid)}]={bash_quote(sval)}")
            host_key = f"{sdef.get('host', '')}:{sdef.get('plugin', '')}:{sdef.get('target', '')}"
            lines.append(f"{prefix}_SHADOW_BY_HOST[{bash_quote(host_key)}]={bash_quote(f'{pid}:{sname}')}")

            snap_entries = []
            for sp in pdef.get("snap_points") or []:
                if not isinstance(sp, dict):
                    continue
                smode = str(sp.get("mode", "micro_abs"))
                if smode == "none":
                    continue
                target = int(sp.get("target", 0))
                raw_enter = float(sp.get("enter_radius", 0))
                raw_exit = float(sp.get("exit_radius", raw_enter))
                if smode == "pct":
                    enter_u = int(round(raw_enter * 10000.0))
                    exit_u = int(round(raw_exit * 10000.0))
                else:
                    enter_u = int(round(raw_enter))
                    exit_u = int(round(raw_exit))
                snap_entries.append(f"{target}|{enter_u}|{exit_u}")
            if snap_entries:
                lines.append(f"{prefix}_SNAP_POINTS[{bash_quote(pid)}]={bash_quote(';'.join(snap_entries))}")

    for bind in cfg.get("bindings") or []:
        if not isinstance(bind, dict):
            continue
        bind_row = dict(bind)
        bind_row["combo"] = ",".join(str(x) for x in (bind.get("combo") or []))
        val = "|".join(
            str(bind_row.get(f, ""))
            for f in ("surface", "layer", "control", "combo", "param", "mode", "step", "value", "led", "target_layer", "action", "cmd")
        )
        lines.append(f"{prefix}_BINDINGS+=({bash_quote(val)})")

    return "\n".join(lines) + "\n"


def main():
    parser = argparse.ArgumentParser(description="Compile layered YAML files into sourceable Bash arrays.")
    parser.add_argument("-o", "--output", help="Output .bash file path (defaults to stdout)")
    parser.add_argument("-p", "--prefix", default="CFG", help="Bash array prefix (default: CFG)")
    parser.add_argument("--lint", action="store_true", help="Validate schema rules and exit")
    parser.add_argument("files", nargs="+", help="YAML files merged left-to-right (later overrides earlier)")
    args = parser.parse_args()

    merged = {}
    base_merged = {}
    for idx, path in enumerate(args.files):
        if not os.path.exists(path):
            print(f"FATAL: YAML file not found: {path}", file=sys.stderr)
            sys.exit(1)
        try:
            with open(path, "r", encoding="utf-8") as fh:
                doc = yaml.safe_load(fh)
        except yaml.YAMLError as exc:
            print(f"YAML parse error in {path}: {exc}", file=sys.stderr)
            sys.exit(1)
        if doc is not None:
            merged = deep_merge(merged, doc)
            is_user_override = len(args.files) >= 3 and idx == len(args.files) - 1
            if not is_user_override:
                base_merged = deep_merge(base_merged, doc)

    normalize_yaml_11(merged)
    normalize_yaml_11(base_merged)
    schema_keys = _collect_schema_keys(base_merged)
    errors = validate_fob_schema(merged, schema_keys=schema_keys, base_cfg=base_merged)
    if errors:
        for err in errors:
            print(f"Schema error: {err}", file=sys.stderr)
        sys.exit(1)

    if args.lint:
        sys.exit(0)

    rendered = emit_bash(merged, prefix=args.prefix)
    if args.output:
        os.makedirs(os.path.dirname(os.path.abspath(args.output)), exist_ok=True)
        tmp_path = f"{args.output}.tmp.{os.getpid()}"
        with open(tmp_path, "w", encoding="utf-8") as fh:
            fh.write(rendered)
        os.replace(tmp_path, args.output)
    else:
        sys.stdout.write(rendered)


if __name__ == "__main__":
    main()
