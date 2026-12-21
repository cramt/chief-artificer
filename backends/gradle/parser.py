"""gradle/verification-metadata.xml → JSON list of Maven artifacts.

Usage: python3 parser.py <verification-metadata.xml>

Output: [{"group", "name", "version", "file", "path", "sha256"}, ...], where
`path` is the artifact's location in Maven repository layout. Every artifact
must carry a sha256: that hash is the only thing that makes the fetch
reproducible, so anything without one is an error naming it.
"""
import json
import sys
import xml.etree.ElementTree as ET

NS = "{https://schema.gradle.org/dependency-verification}"


def die(msg):
    sys.exit(f"chief-artificer/gradle: {msg}")


def parse(path):
    root = ET.parse(path).getroot()
    if root.tag != f"{NS}verification-metadata":
        die(f"{path} is not a Gradle verification-metadata file (root <{root.tag}>)")
    components = root.find(f"{NS}components")
    if components is None:
        die(f"{path} has no <components>; generate it with --write-verification-metadata sha256")

    out = []
    missing = []
    for comp in components.findall(f"{NS}component"):
        group, name, version = comp.get("group"), comp.get("name"), comp.get("version")
        for art in comp.findall(f"{NS}artifact"):
            file = art.get("name")
            sha = art.find(f"{NS}sha256")
            if sha is None:
                missing.append(f"{group}:{name}:{version} {file}")
                continue
            out.append({
                "group": group,
                "name": name,
                "version": version,
                "file": file,
                "path": f"{group.replace('.', '/')}/{name}/{version}/{file}",
                "sha256": sha.get("value"),
            })
    if missing:
        die(
            "artifacts without a sha256 (regenerate with --write-verification-metadata sha256):\n  "
            + "\n  ".join(missing)
        )
    out.sort(key=lambda a: a["path"])
    return out


if __name__ == "__main__":
    json.dump(parse(sys.argv[1]), sys.stdout, indent=1)
