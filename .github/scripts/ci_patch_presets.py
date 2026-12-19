#!/usr/bin/env python3
"""CI helper: patch Godot export presets and HarmonyOS app manifest.

Used by .github/workflows/build.yml so local paths/passwords in
export_presets.cfg never leak into the build environment and versions can be
overridden from workflow_dispatch inputs.
"""
from __future__ import annotations

import argparse
import re
import sys
from pathlib import Path


def _esc(value: str) -> str:
    return value.replace("\\", "\\\\").replace('"', '\\"')


def _section_bounds(lines: list[str], header: str) -> tuple[int, int] | None:
    try:
        start = next(i for i, line in enumerate(lines) if line.strip() == header)
    except StopIteration:
        return None
    end = len(lines)
    for i in range(start + 1, len(lines)):
        stripped = lines[i].strip()
        if stripped.startswith("[") and stripped.endswith("]"):
            end = i
            break
    return start, end


def _find_android_preset(lines: list[str]) -> str | None:
    for i, line in enumerate(lines):
        m = re.match(r"^\[preset\.(\d+)\]\s*$", line)
        if not m:
            continue
        idx = m.group(1)
        bounds = _section_bounds(lines, f"[preset.{idx}]")
        if not bounds:
            continue
        start, end = bounds
        if any(l.strip() == 'platform="Android"' for l in lines[start:end]):
            return idx
    return None


def _set_option(lines: list[str], header: str, key: str, value: str) -> None:
    bounds = _section_bounds(lines, header)
    if not bounds:
        raise SystemExit(f"section not found: {header}")
    start, end = bounds
    new_line = f"{key}={value}"
    for i in range(start + 1, end):
        if lines[i].startswith(key + "="):
            lines[i] = new_line
            return
    lines.insert(end, new_line)


def patch_preset(
    path: Path,
    keystore: str | None,
    alias: str | None,
    password: str | None,
    signed: str | None,
    version_name: str | None,
    version_code: str | None,
) -> None:
    text = path.read_text(encoding="utf-8")
    lines = text.splitlines()
    idx = _find_android_preset(lines)
    if idx is None:
        raise SystemExit(f"Android preset not found in {path}")
    opts = f"[preset.{idx}.options]"

    if keystore:
        _set_option(lines, opts, "keystore/release", f'"{_esc(keystore)}"')
    if alias:
        _set_option(lines, opts, "keystore/release_user", f'"{_esc(alias)}"')
    if password is not None:
        _set_option(lines, opts, "keystore/release_password", f'"{_esc(password)}"')
    if signed is not None:
        _set_option(lines, opts, "package/signed", "true" if signed == "true" else "false")
    if version_name:
        _set_option(lines, opts, "version/name", f'"{_esc(version_name)}"')
    if version_code:
        if not str(version_code).isdigit():
            raise SystemExit(f"version-code must be a positive integer: {version_code}")
        _set_option(lines, opts, "version/code", str(int(version_code)))

    path.write_text("\n".join(lines) + "\n", encoding="utf-8", newline="\n")
    print(f"patched {path}: Android preset = preset.{idx}")


def patch_harmony_app(path: Path, version_name: str | None, version_code: str | None) -> None:
    text = path.read_text(encoding="utf-8")
    if version_name:
        text, count = re.subn(
            r'("versionName"\s*:\s*")[^"]*(")',
            lambda m: m.group(1) + version_name + m.group(2),
            text,
            count=1,
        )
        if count != 1:
            raise SystemExit(f'versionName not found in {path}')
    if version_code:
        if not str(version_code).isdigit():
            raise SystemExit(f"version-code must be a positive integer: {version_code}")
        # HarmonyOS versionCode convention used by this project: 1000000 + Android versionCode.
        hmos_code = 1000000 + int(version_code)
        text, count = re.subn(
            r'("versionCode"\s*:\s*)\d+',
            lambda m: m.group(1) + str(hmos_code),
            text,
            count=1,
        )
        if count != 1:
            raise SystemExit(f'versionCode not found in {path}')
    path.write_text(text, encoding="utf-8", newline="\n")
    print(f"patched {path}: HarmonyOS app manifest")


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--preset", default="", help="path to export_presets.cfg")
    parser.add_argument("--keystore", default="")
    parser.add_argument("--alias", default="")
    parser.add_argument("--password", default=None)
    parser.add_argument("--signed", choices=["true", "false"], default=None)
    parser.add_argument("--version-name", default="")
    parser.add_argument("--version-code", default="")
    parser.add_argument("--harmony-app", default="", help="path to AppScope/app.json5")
    args = parser.parse_args()

    if args.preset:
        patch_preset(
            Path(args.preset),
            keystore=args.keystore or None,
            alias=args.alias or None,
            password=args.password,
            signed=args.signed,
            version_name=args.version_name or None,
            version_code=args.version_code or None,
        )
    if args.harmony_app:
        patch_harmony_app(
            Path(args.harmony_app),
            version_name=args.version_name or None,
            version_code=args.version_code or None,
        )
    if not args.preset and not args.harmony_app:
        parser.error("nothing to do: pass --preset and/or --harmony-app")
    return 0


if __name__ == "__main__":
    sys.exit(main())