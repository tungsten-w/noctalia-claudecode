#!/usr/bin/env python3
"""Régénère catalog.toml (index lu par Noctalia pour une source git) à partir du
plugin.toml de chaque sous-dossier. À relancer après chaque changement de version."""
import pathlib, subprocess, time, tomllib

root = pathlib.Path(__file__).resolve().parent.parent
keys = ["id", "name", "version", "author", "license", "icon", "description", "plugin_api", "tags"]

def q(v):
    if isinstance(v, list):
        return "[" + ", ".join(q(x) for x in v) + "]"
    if isinstance(v, int):
        return str(v)
    return '"' + str(v).replace("\\", "\\\\").replace('"', '\\"') + '"'

def first_commit(path):
    out = subprocess.run(["git", "-C", str(root), "log", "--reverse", "--format=%ct", "--", path],
                         capture_output=True, text=True).stdout.split()
    return int(out[0]) if out else int(time.time())

rows = ["# Généré par tools/gen-catalog.py — ne pas éditer à la main.\n"]
for manifest in sorted(root.glob("*/plugin.toml")):
    m = tomllib.loads(manifest.read_text())
    rows.append("[[plugin]]")
    for k in keys:
        if k in m:
            rows.append(f"{k} = {q(m[k])}")
        if k == "version":
            rows.append(f"updated_at = {int(time.time())}")
            rows.append(f"added_at = {first_commit(manifest.parent.name)}")
    rows.append("")
(root / "catalog.toml").write_text("\n".join(rows))
print("catalog.toml :", len(rows) - 1, "lignes")
