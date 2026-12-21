#!/usr/bin/env node
// Regenerate data/gradle-versions.json: Gradle release version → sha256 (hex)
// of its `gradle-<version>-bin.zip` from services.gradle.org.
//
// One request: the versions endpoint carries each release's checksum inline.
// Releases only: no snapshots, nightlies, RCs, milestones, or broken builds.
// Existing entries are kept (distributions are immutable), new ones added.
//
// Requires: Node 18+ (for the global fetch).

import { readFileSync, writeFileSync, existsSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { dirname, join } from "node:path";

const file = join(dirname(fileURLToPath(import.meta.url)), "..", "data", "gradle-versions.json");

const res = await fetch("https://services.gradle.org/versions/all");
if (!res.ok) throw new Error(`versions/all: ${res.status}`);
const all = await res.json();

const existing = existsSync(file) ? JSON.parse(readFileSync(file, "utf8")) : {};
const merged = { ...existing };
for (const v of all) {
  const isRelease =
    !v.snapshot && !v.nightly && !v.releaseNightly && !v.broken && !v.rcFor && !v.milestoneFor;
  if (isRelease && v.checksum && !(v.version in merged)) merged[v.version] = v.checksum;
}

const sorted = Object.fromEntries(
  Object.entries(merged).sort(([a], [b]) => a.localeCompare(b, "en", { numeric: true })),
);
writeFileSync(file, JSON.stringify(sorted, null, 2) + "\n");
console.log(`wrote ${file}`);
console.log(`  versions: ${Object.keys(existing).length} -> ${Object.keys(sorted).length}`);
