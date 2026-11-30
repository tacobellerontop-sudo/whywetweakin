#!/usr/bin/env python3
"""Validate config/*.json and regenerate docs/TWEAKS.md.

    python3 tools/check_config.py           # validate and rewrite docs/TWEAKS.md
    python3 tools/check_config.py --check   # validate and fail if docs/TWEAKS.md is out of date
"""
import json
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
RISKS = ("safe", "moderate", "advanced")
REG_TYPES = {"DWord", "QWord", "String", "ExpandString", "Binary", "MultiString"}
STARTUP = {"Automatic", "AutomaticDelayed", "Manual", "Disabled"}
GUID = re.compile(r"^[0-9a-fA-F]{8}-([0-9a-fA-F]{4}-){3}[0-9a-fA-F]{12}$")
errors = []


def err(msg):
    errors.append(msg)


def load(name):
    raw = (ROOT / "config" / name).read_bytes()
    try:
        raw.decode("ascii")
    except UnicodeDecodeError:
        err(f"{name}: keep config files ASCII so Windows PowerShell 5.1 reads them the same everywhere")
    return json.loads(raw)


tweaks = load("tweaks.json")
apps = load("apps.json")
debloat = load("debloat.json")

ids = set()
for t in tweaks["tweaks"]:
    tid = t.get("id", "?")
    if tid in ids:
        err(f"duplicate tweak id {tid}")
    ids.add(tid)
    for field in ("name", "category", "risk", "description", "source"):
        if not t.get(field):
            err(f"{tid}: missing {field}")
    if t.get("risk") not in RISKS:
        err(f"{tid}: bad risk {t.get('risk')}")
    if t.get("category") not in tweaks["categories"]:
        err(f"{tid}: unknown category {t.get('category')}")
    for r in t.get("registry", []):
        if not re.match(r"^(HKLM|HKCU|HKU|HKCR):\\", r.get("path", "")):
            err(f"{tid}: bad registry path {r.get('path')}")
        if "|" in r["path"]:
            err(f"{tid}: '|' is not allowed in registry paths")
        if not r.get("delete") and r.get("type") not in REG_TYPES:
            err(f"{tid}: bad registry type {r.get('type')}")
    for s in t.get("services", []):
        if s.get("startup") not in STARTUP:
            err(f"{tid}: bad service startup {s}")
    for task in t.get("tasks", []):
        if not task.startswith("\\"):
            err(f"{tid}: task path must start with a backslash: {task}")
    for p in t.get("power", []):
        if not (GUID.match(p.get("subgroup", "")) and GUID.match(p.get("setting", ""))):
            err(f"{tid}: power entries need subgroup and setting GUIDs")
        if "ac" not in p and "dc" not in p:
            err(f"{tid}: power entry sets neither ac nor dc")
    has_snapshot = any(k in t for k in ("registry", "services", "tasks", "power"))
    if not has_snapshot and "apply" not in t:
        err(f"{tid}: does nothing")
    if "apply" in t and not t.get("action") and "undo" not in t and not has_snapshot:
        err(f"{tid}: script tweak without undo must be marked as a one-time action")

app_ids = set()
for a in apps["apps"]:
    if a["id"] in app_ids:
        err(f"duplicate app {a['id']}")
    app_ids.add(a["id"])
    for field in ("name", "category", "description"):
        if not a.get(field):
            err(f"app {a['id']}: missing {field}")

for p in debloat["packages"]:
    if p.get("risk") not in RISKS:
        err(f"debloat {p.get('name')}: bad risk")

if errors:
    print("\n".join(errors))
    sys.exit(1)

# ---------------------------------------------------------------- docs
LABEL = {"safe": "Safe", "moderate": "Moderate", "advanced": "Advanced"}
out = ["# Tweak list", "",
       "Generated from `config/tweaks.json` by `tools/check_config.py`. Don't edit by hand.", "",
       f"{len(tweaks['tweaks'])} tweaks. Sources: [WinUtil](https://github.com/ChrisTitusTech/winutil) and "
       "[FrozenTweaks](https://frozentweaks.com/tweaks); tweaks both had are merged into one entry.", "",
       "## Risk levels", ""]
for r in RISKS:
    n = sum(1 for t in tweaks["tweaks"] if t["risk"] == r)
    out.append(f"- **{LABEL[r]}** ({n}): {tweaks['risks'][r]}")
out += ["", "Every tweak except the one-time cleanup actions can be undone. WhyWeTweakin records the exact value of every "
        "registry entry, service, scheduled task and power setting before changing it, and puts that value back on undo.", ""]
for cat in tweaks["categories"]:
    items = [t for t in tweaks["tweaks"] if t["category"] == cat]
    items.sort(key=lambda t: (RISKS.index(t["risk"]), t["name"].lower()))
    out += [f"## {cat}", "", "| Tweak | Risk | What it does | Source |", "|---|---|---|---|"]
    for t in items:
        notes = []
        if t.get("recommended"):
            notes.append("recommended")
        if t.get("action"):
            notes.append("one-time")
        if t.get("reboot"):
            notes.append("restart")
        elif t.get("signOut"):
            notes.append("sign out")
        note = f" _({', '.join(notes)})_" if notes else ""
        desc = t["description"].replace("|", "\\|")
        out.append(f"| {t['name']} `{t['id']}`{note} | {LABEL[t['risk']]} | {desc} | {' + '.join(t['source'])} |")
    out.append("")

out += ["## Debloat (Store apps)", "", "| App | Risk | Package | Reinstall |", "|---|---|---|---|"]
for p in sorted(debloat["packages"], key=lambda p: (RISKS.index(p["risk"]), p["name"].lower())):
    out.append(f"| {p['name']} | {LABEL[p['risk']]} | `{p['package']}` | {'Store' if p.get('storeId') else 'no'} |")
out.append("")

doc = "\n".join(out)
path = ROOT / "docs" / "TWEAKS.md"
if "--check" in sys.argv:
    if not path.exists() or path.read_text() != doc:
        print("docs/TWEAKS.md is out of date. Run: python3 tools/check_config.py")
        sys.exit(1)
else:
    path.parent.mkdir(exist_ok=True)
    path.write_text(doc)
print(f"OK: {len(tweaks['tweaks'])} tweaks, {len(apps['apps'])} apps, {len(debloat['packages'])} debloat packages")
