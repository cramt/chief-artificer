// Prints tests/encode/vectors.json: depPathToFilename and createShortHash
// copied verbatim out of pnpm's bundled dist (pnpm 11.27.0, dist/pnpm.mjs).
const crypto3=require("node:crypto");
function createShortHash(input) {
  return createHexHash(input).substring(0, 32);
}
function createHexHash(input) {
  return crypto3.hash("sha256", input, "hex");
}
function depPathToFilename(depPath, maxLengthWithoutHash) {
  let filename = depPathToFilenameUnescaped(depPath).replace(/[\\/:*?"<>|#]/g, "+");
  if (filename.includes("(")) {
    filename = filename.replace(/\)$/, "").replace(/\)\(|\(|\)/g, "_");
  }
  if (filename.length > maxLengthWithoutHash || filename !== filename.toLowerCase() && !filename.startsWith("file+")) {
    return `${filename.substring(0, maxLengthWithoutHash - 33)}_${createShortHash(filename)}`;
  }
  return filename;
}
function depPathToFilenameUnescaped(depPath) {
  if (!depPath.startsWith("file:")) {
    if (depPath[0] === "/") {
      depPath = depPath.substring(1);
    }
    const index2 = depPath.indexOf("@", 1);
    if (index2 === -1)
      return depPath;
    return `${depPath.substring(0, index2)}@${depPath.slice(index2 + 1)}`;
  }
  return depPath.replace(":", "+");
}
const keys = [
  "left-pad@1.3.0",
  "@babel/core@7.25.2",
  "react-native@0.88.1(@babel/core@7.25.2)(@types/react@19.2.0)(react@19.3.0)",
  "@react-native/babel-plugin-codegen@0.88.1(@babel/core@7.25.2)(@babel/preset-env@7.25.3(@babel/core@7.25.2))(react-native@0.88.1(@babel/core@7.25.2)(@types/react@19.2.0)(react@19.3.0))",
  "JSONStream@1.3.5",
  "shout@file:local/shout",
  "file:local/shout",
  "foo@https://codeload.github.com/a/b/tar.gz/abc#x",
];
console.log(JSON.stringify(keys.map(k => [k, depPathToFilename(k, 120)]), null, 2));
