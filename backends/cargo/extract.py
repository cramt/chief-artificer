"""Read the manifests of every registry crate in a Cargo.lock.

Input: a JSON list of {id, crate, dir}, `crate` a .crate tarball and `dir`
the directory it unpacks to (name-version). Output: one JSON object, id ->
{manifest, hasLibRs, hasBuildRs}. Registry crates are only ever dependencies,
so the files that matter for finding targets are the library root and the
build script; binaries and tests of a dependency are never built.
"""

import json
import sys
import tarfile
import tomllib


def main(inputs_path, out_path):
    with open(inputs_path) as f:
        inputs = json.load(f)
    result = {}
    for item in inputs:
        with tarfile.open(item["crate"], "r:gz") as tar:
            names = set(tar.getnames())
            prefix = item["dir"] + "/"
            member = tar.extractfile(prefix + "Cargo.toml")
            if member is None:
                sys.exit(f"{item['id']}: no Cargo.toml in {item['crate']}")
            manifest = tomllib.loads(member.read().decode())
        result[item["id"]] = {
            "manifest": manifest,
            "hasLibRs": prefix + "src/lib.rs" in names,
            "hasBuildRs": prefix + "build.rs" in names,
        }
    with open(out_path, "w") as f:
        # TOML datetimes have no JSON form; no Cargo.toml field takes one
        json.dump(result, f, default=str)


if __name__ == "__main__":
    main(sys.argv[1], sys.argv[2])
