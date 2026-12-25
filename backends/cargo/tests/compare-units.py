"""Diff the backend's units against cargo's own `--unit-graph`.

    compare-units.py <cargo unit-graph.json> <backend units.json>

Cargo must have been run with an explicit --target, so its host units are
the ones with no platform. A unit here is a package built for the host or the
target: its features, its dependencies (with the names the code sees them
by), and its build script's dependencies. Cargo's separate lib and bin units
of one package fold into one, as they do in buildRustCrate.
"""

import json
import sys


def parse_pkg_id(pkg_id):
    # registry+URL#name@ver, path+file:///dir#ver (name = dir), or the old
    # "name ver (source)"
    if " " in pkg_id:
        name, ver = pkg_id.split(" ")[:2]
        return name, ver
    url, _, frag = pkg_id.rpartition("#")
    if "@" in frag:
        name, _, ver = frag.rpartition("@")
        return name, ver
    return url.rstrip("/").rsplit("/", 1)[-1], frag


def cargo_units(graph):
    units = graph["units"]

    def kind(u):
        return "host" if u["platform"] is None else "target"

    def is_compile(u):
        return u["mode"] == "build" and "custom-build" not in u["target"]["kind"]

    out = {}
    for u in units:
        if not is_compile(u):
            continue
        name, ver = parse_pkg_id(u["pkg_id"])
        key = (name, ver, kind(u))
        entry = out.setdefault(key, {"features": sorted(u["features"]), "deps": set()})
        for d in u["dependencies"]:
            du = units[d["index"]]
            if du["mode"] == "run-custom-build":
                # the build script: its compile unit's library deps
                for rd in du["dependencies"]:
                    cu = units[rd["index"]]
                    if cu["mode"] == "build" and "custom-build" in cu["target"]["kind"]:
                        for bd in cu["dependencies"]:
                            bu = units[bd["index"]]
                            if is_compile(bu):
                                bn, bv = parse_pkg_id(bu["pkg_id"])
                                entry["deps"].add((bn, bv, kind(bu), True, bd["extern_crate_name"]))
                continue
            if not is_compile(du) or du["pkg_id"] == u["pkg_id"]:
                continue
            dn, dv = parse_pkg_id(du["pkg_id"])
            entry["deps"].add((dn, dv, kind(du), False, d["extern_crate_name"]))
    return out


def our_units(units):
    return {
        (u["name"], u["version"], u["kind"]): {
            "features": sorted(u["features"]),
            "deps": {(d["name"], d["version"], d["kind"], d["build"], d["extern"]) for d in u["deps"]},
        }
        for u in units
    }


def main(cargo_path, ours_path):
    with open(cargo_path) as f:
        theirs = cargo_units(json.load(f))
    with open(ours_path) as f:
        ours = our_units(json.load(f))
    problems = []
    for key in sorted(set(theirs) | set(ours)):
        label = " ".join(key)
        if key not in ours:
            problems.append(f"missing unit {label}")
            continue
        if key not in theirs:
            problems.append(f"extra unit {label}")
            continue
        t, o = theirs[key], ours[key]
        if t["features"] != o["features"]:
            problems.append(f"{label}: features {o['features']}, cargo has {t['features']}")
        for d in sorted(t["deps"] - o["deps"]):
            problems.append(f"{label}: lacks dependency {d}")
        for d in sorted(o["deps"] - t["deps"]):
            problems.append(f"{label}: extra dependency {d}")
    for p in problems:
        print(p)
    print(f"{len(ours)} units, {len(problems)} differences from cargo")
    sys.exit(1 if problems else 0)


if __name__ == "__main__":
    main(sys.argv[1], sys.argv[2])
