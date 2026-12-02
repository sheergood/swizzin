#!/usr/bin/env python3
"""Every question the installers and remove scripts the panel runs (panel-box) can ask, against the list in
panel-box-prompts.json that was checked by hand: each one is answered by panel-box (SWIZZIN_ANSWERS, the
environment, stdin) or can't be reached from the panel. A new or changed question (an update from upstream)
fails here until someone checks it and updates the list:

    python3 .github/scripts/test-panel-box-prompts.py            # check
    python3 .github/scripts/test-panel-box-prompts.py --write    # after checking the new questions by hand
"""
import json
import os
import re
import runpy
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
LIST = os.path.join(os.path.dirname(os.path.abspath(__file__)), "panel-box-prompts.json")
PROMPT = re.compile(r"\bwhiptail\b|(^|[;&|(]\s*|\bif\s+!?\s*)ask\s|\bread\s+(-[a-z]*\s+)*['\"]?[A-Za-z_]+['\"]?\s*($|[;<])")
SOURCE = re.compile(r"\.\s+/etc/swizzin/sources/functions/([A-Za-z0-9_]+)")


def prompts(path, seen):
    out = []
    if path in seen or not os.path.isfile(path):
        return out
    seen.add(path)
    with open(path, encoding="utf-8", errors="replace") as f:
        lines = f.read().splitlines()
    rel = os.path.relpath(path, ROOT)
    for line in lines:
        s = line.strip()
        if s.startswith("#"):
            continue
        if PROMPT.search(s) and "<<<" not in s:
            out.append(rel + ": " + re.sub(r"\s+", " ", s)[:160])
        for m in SOURCE.finditer(s):
            out += prompts(os.path.join(ROOT, "sources", "functions", m.group(1)), seen)
    return out


def current():
    apps = runpy.run_path(os.path.join(ROOT, "scripts", "panel-box"), run_name="not_main")["APPS"]
    found = {}
    for app in sorted(apps):
        for kind in ("install", "remove"):
            p = prompts(os.path.join(ROOT, "scripts", kind, app + ".sh"), set())
            if p:
                found["{} {}".format(kind, app)] = sorted(set(p))
    return found


if __name__ == "__main__":
    now = current()
    if "--write" in sys.argv:
        with open(LIST, "w") as f:
            json.dump(now, f, indent=1, sort_keys=True)
            f.write("\n")
        print("wrote", LIST)
        sys.exit(0)
    with open(LIST) as f:
        known = json.load(f)
    bad = []
    for k in sorted(set(now) | set(known)):
        new = sorted(set(now.get(k, [])) - set(known.get(k, [])))
        gone = sorted(set(known.get(k, [])) - set(now.get(k, [])))
        bad += ["{}: new question, check panel-box answers it: {}".format(k, n) for n in new]
        bad += ["{}: question no longer there (update the list): {}".format(k, g) for g in gone]
    for b in bad:
        print("::error::" + b)
    print("{} scripts checked, {} problem(s)".format(len(now), len(bad)))
    sys.exit(1 if bad else 0)
