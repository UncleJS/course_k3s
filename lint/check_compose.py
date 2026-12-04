# SPDX-License-Identifier: CC-BY-NC-SA-4.0
# Copyright (C) 2026 UncleJS
"""Sanity-check compose files without any compose tooling.

Needs PyYAML? Not in stdlib, so a tiny indentation-based parser is used.
Checks: no top-level `version:`; every named volume used by a service is
declared under top-level `volumes:`.
"""
import re
import sys


def top_level_blocks(lines):
    """Return {key: [lines]} for top-level keys."""
    blocks, cur = {}, None
    for ln in lines:
        if not ln.strip() or ln.lstrip().startswith("#"):
            continue
        if not ln.startswith((" ", "\t", "-")):
            m = re.match(r"([A-Za-z0-9_.-]+)\s*:(.*)$", ln)
            if m:
                cur = m.group(1)
                blocks[cur] = [m.group(2).strip()]
                continue
        if cur:
            blocks[cur].append(ln)
    return blocks


def child_keys(block_lines):
    body = [l for l in block_lines[1:]]
    indents = [len(l) - len(l.lstrip()) for l in body]
    if not indents:
        return set()
    base = min(indents)
    out = set()
    for l, i in zip(body, indents):
        m = re.match(r"([A-Za-z0-9_.-]+)\s*:", l.strip().strip('"\''))
        if i == base and m and not l.lstrip().startswith("-"):
            out.add(m.group(1))
    return out


def used_named_volumes(services_lines):
    used = set()
    in_vols = False
    vol_indent = 0
    for l in services_lines:
        s = l.strip()
        ind = len(l) - len(l.lstrip())
        if re.match(r"volumes\s*:\s*$", s):
            in_vols, vol_indent = True, ind
            continue
        if in_vols:
            if ind <= vol_indent and not s.startswith("-"):
                in_vols = False
            elif s.startswith("-"):
                item = s[1:].strip().strip('"\'')
                if item.startswith(("type:", "source:")):
                    continue
                src = item.split(":")[0]
                if src and not src.startswith((".", "/", "~", "$")):
                    used.add(src)
                continue
        m = re.match(r"-?\s*source\s*:\s*(\S+)", s)
        if m and in_vols:
            src = m.group(1).strip('"\'')
            if not src.startswith((".", "/", "~", "$")):
                used.add(src)
    return used


def check(path):
    errs = []
    with open(path, encoding="utf-8") as fh:
        lines = fh.read().splitlines()
    blocks = top_level_blocks(lines)
    if "version" in blocks:
        errs.append("top-level 'version:' key is obsolete")
    if "services" not in blocks:
        errs.append("no top-level 'services:'")
        return errs
    declared = child_keys(blocks["volumes"]) if "volumes" in blocks else set()
    for name in sorted(used_named_volumes(blocks["services"])):
        if name not in declared:
            errs.append(f"named volume '{name}' used by a service but not declared at top level")
    return errs


def main(paths):
    bad = 0
    for p in paths:
        errs = check(p)
        for e in errs:
            print(f"{p}: {e}")
        bad += bool(errs)
        if not errs:
            print(f"{p}: ok")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
