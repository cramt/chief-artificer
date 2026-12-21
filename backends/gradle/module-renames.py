"""Gradle .module files → {logical path: published path} for renamed files.

Usage: python3 module-renames.py <manifest.json>
The manifest is [{"dir": "<maven dir>", "module": "<path to .module>"}].

A variant's file has a `name` (what Gradle and its verification metadata call
it) and a `url` relative to the module's directory (where it's published).
Only entries where the two differ are emitted.
"""
import json
import posixpath
import sys


def renames(manifest):
    out = {}
    for entry in manifest:
        with open(entry["module"]) as f:
            module = json.load(f)
        for variant in module.get("variants", []):
            for file in variant.get("files", []):
                name, url = file.get("name"), file.get("url")
                if not name or not url or name == url:
                    continue
                logical = posixpath.join(entry["dir"], name)
                published = posixpath.normpath(posixpath.join(entry["dir"], url))
                prev = out.setdefault(logical, published)
                if prev != published:
                    sys.exit(f"chief-artificer/gradle: {logical} published at both {prev} and {published}")
    return out


if __name__ == "__main__":
    with open(sys.argv[1]) as f:
        json.dump(renames(json.load(f)), sys.stdout, indent=1, sort_keys=True)
