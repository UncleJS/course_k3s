# SPDX-License-Identifier: CC-BY-NC-SA-4.0
# Copyright (C) 2026 UncleJS
"""Markdown checks for the course. Errors fail the run; warnings do not.

Errors:   broken #anchor links, broken relative links, missing TOC,
          toLocaleString usage.
Warnings: ASCII box-drawing diagrams in fenced blocks, TOC missing in short files.
"""
import os
import re
import sys
import unicodedata
from urllib.parse import unquote

EXCLUDE = {"AGENTS.md", "CLAUDE.md"}
FENCE = re.compile(r"^\s*(```|~~~)")
HEADING = re.compile(r"^(#{1,6})\s+(.*?)\s*#*\s*$")
LINK = re.compile(r"\]\(\s*<?([^)\s>]+)>?(?:\s+\"[^\"]*\")?\s*\)")


def slug(text):
    text = re.sub(r"`", "", text)
    text = re.sub(r"\[([^\]]*)\]\([^)]*\)", r"\1", text)  # link text only
    text = re.sub(r"<[^>]+>", "", text)
    text = text.strip().lower()
    out = []
    for ch in text:
        cat = unicodedata.category(ch)
        if ch in "-_":
            out.append(ch)
        elif ch.isspace():
            out.append("-")
        elif cat[0] in "LN" or cat == "Mn":
            out.append(ch)
        # punctuation, symbols, emoji dropped
    return "".join(out)


def parse(path):
    """Return (headings_anchors, link list [(lineno, target)], fenced blocks, lines)."""
    with open(path, encoding="utf-8") as fh:
        lines = fh.read().splitlines()
    anchors, counts = set(), {}
    links, blocks, h2 = [], [], []
    infence, cur, start, lang = False, [], 0, ""
    for n, ln in enumerate(lines, 1):
        if FENCE.match(ln):
            if infence:
                blocks.append((start, lang, cur))
                cur = []
            else:
                start = n
                lang = ln.strip().lstrip("`~").strip().lower()
            infence = not infence
            continue
        if infence:
            cur.append(ln)
            continue
        m = HEADING.match(ln)
        if m:
            s = slug(m.group(2))
            k = counts.get(s, 0)
            counts[s] = k + 1
            anchors.add(s if k == 0 else f"{s}-{k}")
            if len(m.group(1)) == 2:
                h2.append(m.group(2))
        # strip inline code before collecting links
        clean = re.sub(r"`[^`]*`", "", ln)
        for lm in LINK.finditer(clean):
            links.append((n, lm.group(1)))
    return anchors, links, blocks, lines, h2


# A border line of tabular command output (mysql, etcdctl --write-out=table,
# psql), optionally inside a "# " comment: only "+" and "-", e.g. +-----+----+.
TABLE_BORDER = re.compile(r"^\s*(#\s*)?\+(-+\+)+\s*$")
# Connector lines between boxes: -->, <--, or a lone v / ^ / | on its own line.
ARROW = re.compile(r"-+>|<-+|^\s*(#\s*)?[v^|]\s*$")


def looks_like_diagram(block):
    # Ignore table borders, so pasted command output is not mistaken for an
    # ASCII box diagram, but only when every "+-"/"-+" line in the block is a
    # plain border. A box with a labelled or broken border (+--[ x ]--+) keeps
    # all its lines and is still reported.
    edges = [l for l in block if "+-" in l or "-+" in l]
    arrows = any(ARROW.search(l) for l in block)
    if edges and not arrows and all(TABLE_BORDER.match(l) for l in edges):
        block = [l for l in block if not TABLE_BORDER.match(l)]
    tree = any(("├──" in l or "└──" in l) for l in block)
    box = any(re.search(r"[┌┐┘╔╗╚╝]|─►|\+-{2,}\+|^\s*│|│\s*$", l) for l in block)
    if tree and not any(re.search(r"[┌┐┘╔╗╚╝]|─►|\+-{2,}\+", l) for l in block):
        return False
    return box


def main(root):
    files = []
    for d, dirs, fs in os.walk(root):
        dirs[:] = [x for x in dirs if x not in (".git", "node_modules")]
        for f in fs:
            if f.endswith(".md") and f not in EXCLUDE:
                files.append(os.path.normpath(os.path.join(d, f)))
    files.sort()
    cache = {}

    def info(p):
        if p not in cache:
            cache[p] = parse(p)
        return cache[p]

    errors, warnings = [], []
    for f in files:
        anchors, links, blocks, lines, h2 = info(f)
        for n, t in links:
            if re.match(r"^[a-z][a-z0-9+.-]*:", t, re.I) or t.startswith("//"):
                continue
            path, _, frag = t.partition("#")
            frag = unquote(frag).lower() if frag else ""
            if not path:
                if frag and frag not in anchors:
                    errors.append(f"{f}:{n}: anchor '#{frag}' not found")
                continue
            target = os.path.normpath(os.path.join(os.path.dirname(f), unquote(path)))
            if not os.path.exists(target):
                errors.append(f"{f}:{n}: relative link '{path}' does not exist")
            elif frag and target.endswith(".md") and target not in EXCLUDE:
                if frag not in info(target)[0]:
                    errors.append(f"{f}:{n}: anchor '#{frag}' not found in {target}")
        if not any(re.match(r"^##\s+Table of Contents\s*$", l) for l in lines):
            msg = f"{f}: no '## Table of Contents' heading"
            (warnings if len(h2) < 3 else errors).append(msg)
        for start, lang, blk in blocks:
            if lang.startswith("mermaid"):
                continue
            if looks_like_diagram(blk):
                warnings.append(f"{f}:{start}: fenced block looks like an ASCII diagram (use Mermaid)")
        for n, ln in enumerate(lines, 1):
            if "toLocaleString" in ln:
                errors.append(f"{f}:{n}: toLocaleString is not allowed")
    for w in warnings:
        print("WARN  " + w)
    for e in errors:
        print("ERROR " + e)
    print(f"markdown: {len(files)} files, {len(errors)} errors, {len(warnings)} warnings")
    return 1 if errors else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1] if len(sys.argv) > 1 else "."))
