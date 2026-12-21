// Turn a build's store-backed node_modules into pnpm's own on-disk layout:
// a real, writable node_modules/.pnpm under the build dir.
//
// Usage: node materialize.mjs <compose farm> <root node_modules> <importer node_modules>...
//
// The cells stay cached in the store; this copies the app's closure out of
// them. Tooling that resolves a package to its real path and then writes
// next to it (Gradle included builds from `require.resolve`, Metro's file
// map) needs that path inside the build, which a store path never is.
//
//  1. every `.pnpm/<key>` the farm lists is copied (symlinks kept) from its
//     cell into <root>/.pnpm/<key>;
//  2. symlinks into a cell (inter-cell deps) are rewritten into the copy;
//  3. the farm's hoist dir becomes .pnpm/node_modules, where pnpm keeps it;
//  4. each importer's `.pnpm` link and absolute `.bin` links point at the copy.
// Every link it writes is relative.
import { execFileSync } from "node:child_process";
import fs from "node:fs";
import path from "node:path";

const [farm, rootNodeModules, ...importers] = process.argv.slice(2);
const farmStore = path.join(farm, ".pnpm");
const dest = path.resolve(rootNodeModules, ".pnpm");

// The root importer's node_modules may carry `.pnpm` as a link to its compose.
fs.mkdirSync(rootNodeModules, { recursive: true });
fs.rmSync(dest, { recursive: true, force: true });
fs.mkdirSync(dest);

const keys = fs.readdirSync(farmStore).filter((k) => k !== "node_modules");
const cellRoots = new Set();
for (const key of keys) {
  const target = fs.readlinkSync(path.join(farmStore, key)); // <cell>/<key>
  cellRoots.add(path.dirname(target));
  // cp -a keeps the dep links (rewritten below) and is reflink-aware.
  execFileSync("cp", ["-a", "--reflink=auto", target, path.join(dest, key)]);
  // Cells are read-only; the copy must be writable, for the relinking below
  // and for whatever the build writes next to a package.
  execFileSync("chmod", ["-R", "u+w", path.join(dest, key)]);
}

// /nix/store/<cell>/<key>/… → /nix/store/<cell>, if it's one of ours.
const cellOf = (t) => {
  const root = t.split("/").slice(0, 4).join("/");
  return cellRoots.has(root) ? root : null;
};

// Relative links, as pnpm writes them, so the tree still resolves wherever
// it's copied to (the t3code lock step builds one, then copies it out).
const linkTo = (target, p) => fs.symlinkSync(path.relative(path.dirname(p), target), p);

let rewritten = 0;
const relink = (p) => {
  const t = fs.readlinkSync(p);
  const root = path.isAbsolute(t) ? cellOf(t) : null;
  if (!root) return;
  fs.unlinkSync(p);
  linkTo(path.join(dest, t.slice(root.length + 1)), p);
  rewritten++;
};
// A snapshot's node_modules holds the package's own dir and links to its
// deps, scoped ones one level down under @scope/. Only the links move.
for (const key of keys) {
  const nm = path.join(dest, key, "node_modules");
  for (const ent of fs.readdirSync(nm, { withFileTypes: true })) {
    const p = path.join(nm, ent.name);
    if (ent.isSymbolicLink()) relink(p);
    else if (ent.isDirectory() && ent.name.startsWith("@")) {
      for (const sub of fs.readdirSync(p, { withFileTypes: true })) {
        if (sub.isSymbolicLink()) relink(path.join(p, sub.name));
      }
    }
  }
}

const hoist = path.join(farmStore, "node_modules");
if (fs.existsSync(hoist)) {
  execFileSync("cp", ["-a", hoist, path.join(dest, "node_modules")]);
  execFileSync("chmod", ["-R", "u+w", path.join(dest, "node_modules")]);
}

for (const nm of importers) {
  if (!fs.existsSync(nm)) continue;
  const link = path.join(nm, ".pnpm");
  if (path.resolve(link) !== dest) {
    fs.rmSync(link, { recursive: true, force: true });
    linkTo(dest, link);
  }
  const bin = path.join(nm, ".bin");
  if (!fs.existsSync(bin)) continue;
  for (const name of fs.readdirSync(bin)) {
    const p = path.join(bin, name);
    const t = fs.readlinkSync(p);
    const i = t.indexOf("/.pnpm/");
    if (path.isAbsolute(t) && t.startsWith("/nix/store/") && i !== -1) {
      fs.unlinkSync(p);
      linkTo(path.join(dest, t.slice(i + "/.pnpm/".length)), p);
    }
  }
}

console.error(
  `chief-artificer/pnpm: materialized ${keys.length} snapshots into ${dest} ` +
    `(${rewritten} inter-cell links rewritten)`,
);
