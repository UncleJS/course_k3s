# SPDX-License-Identifier: CC-BY-NC-SA-4.0
# Copyright (C) 2026 UncleJS
"""Checks the code inside fenced blocks of the course Markdown files.

  ```bash / ```sh   bash -n (syntax only; nothing is executed)
  ```yaml / ```yml  blocks that start with a manifest (first line that is not a
                    comment or blank is apiVersion: or ---) and have kind::
                    yamllint (lint/yamllint.yaml) and, when the KC_CMD
                    environment variable holds a kubeconform command line,
                    kubeconform on the block (unknown CRDs are skipped).

Skipped: blocks with a placeholder (<name> tokens or a line that is just
"..."), a "# lint: skip" line, an info string that marks output (text, output,
console, ...), and YAML with Helm "{{ }}" templating.
Usage: python3 -I lint/check_blocks.py [ROOT]   (exit 1 on any failure)
"""
import os
import re
import shlex
import subprocess
import sys
import tempfile

EXCLUDE = {"CLAUDE.md"}
OPEN = re.compile(r"^(\s*)(`{3,}|~{3,})\s*(.*?)\s*$")
PLACEHOLDER = re.compile(r"<[A-Za-z][A-Za-z0-9_.-]*>|^\s*(#\s*)?(\.\.\.|…)\s*$", re.M)
SKIP = re.compile(r"#\s*lint:\s*skip")
OUTPUT_WORDS = {"text", "output", "console", "txt", "log", "diff", "none", "plain"}
BASH = {"bash", "sh", "shell"}
YAML = {"yaml", "yml"}
MANIFEST_START = re.compile(r"^\s*(apiVersion:|---)")
# Teaching snippets show only part of an object: required fields left out are
# not errors. Wrong types, unknown fields and bad values still are.
FRAGMENT = re.compile(r"missing propert(y|ies)|missing 'kind' key")
YAML_K8S = re.compile(r"^apiVersion:", re.M), re.compile(r"^kind:", re.M)


def blocks(path):
    """Yield (first_line_no, lang, info_words, text) for each fenced block."""
    with open(path, encoding="utf-8") as fh:
        lines = fh.read().splitlines()
    cur = None
    for n, ln in enumerate(lines, 1):
        if cur is None:
            m = OPEN.match(ln)
            if m:
                words = m.group(3).replace("{", " ").replace("}", " ").split()
                cur = (n, m.group(2), words, m.group(1), [])
        else:
            m = OPEN.match(ln)
            if m and m.group(2)[0] == cur[1][0] and len(m.group(2)) >= len(cur[1]) and not m.group(3):
                yield cur[0] + 1, (cur[2][0].lower() if cur[2] else ""), [w.lower() for w in cur[2]], "\n".join(cur[4])
                cur = None
            else:
                ind = len(cur[3])
                cur[4].append(ln[ind:] if ln[:ind].strip() == "" else ln)


def run(cmd, text, suffix):
    with tempfile.NamedTemporaryFile("w", suffix=suffix, delete=False) as fh:
        fh.write(text + "\n")
        name = fh.name
    try:
        p = subprocess.run(cmd + [name], capture_output=True, text=True)
    finally:
        os.unlink(name)
    out = (p.stdout + p.stderr).replace(name, "<block>").strip()
    return p.returncode, out


def main(root):
    kc = shlex.split(os.environ.get("KC_CMD", ""))
    files = []
    for d, dirs, fs in os.walk(root):
        dirs[:] = [x for x in dirs if x not in (".git", "node_modules")]
        files += [os.path.normpath(os.path.join(d, f)) for f in fs if f.endswith(".md") and f not in EXCLUDE]
    files.sort()
    checked = {"bash": 0, "yaml": 0}
    skipped = 0
    failures = 0
    for f in files:
        for n, lang, words, text in blocks(f):
            kind = "bash" if lang in BASH else "yaml" if lang in YAML else None
            if kind is None:
                continue
            if OUTPUT_WORDS & set(words[1:]) or SKIP.search(text) or PLACEHOLDER.search(text):
                skipped += 1
                continue
            if kind == "yaml":
                first = next((l for l in text.splitlines() if l.strip() and not l.lstrip().startswith("#")), "")
                if not all(r.search(text) for r in YAML_K8S) or "{{" in text or not MANIFEST_START.match(first):
                    skipped += 1
                    continue
                checked["yaml"] += 1
                rc, out = run(["yamllint", "-c", "lint/yamllint.yaml"], text, ".yaml")
                if rc:
                    failures += 1
                    print(f"{f}:{n}: yamllint: {out}")
                    continue
                if kc:
                    rc, out = run(kc, text, ".yaml")
                    errs = [l for l in out.splitlines() if "is invalid" in l or "failed validation" in l]
                    if rc and not (errs and all(FRAGMENT.search(l) for l in errs)):
                        failures += 1
                        print(f"{f}:{n}: kubeconform: {out}")
            else:
                checked["bash"] += 1
                rc, out = run(["bash", "-n"], text, ".sh")
                if rc:
                    failures += 1
                    print(f"{f}:{n}: bash -n: {out}")
    print(f"blocks: {checked['bash']} bash, {checked['yaml']} yaml checked, {skipped} skipped, {failures} failed")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1] if len(sys.argv) > 1 else "."))
