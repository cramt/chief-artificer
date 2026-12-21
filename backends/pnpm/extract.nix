{
  lib,
  runCommand,
  gnutar,
  gzip,
  stdenv,
  nodejs,
  gitMinimal,
  gnupatch,
}: parsed: fetched: workspaceSrc: let
  # One derivation per name@version. Output layout is a flat directory containing
  # the package's contents directly (i.e., the contents of `package/` from the tarball).
  # Consumers symlink this into `node_modules/<name>` at the next layer.
  #
  # patchShebangs: bin scripts in npm packages typically use `#!/usr/bin/env node`,
  # but the Nix sandbox has no /usr/bin/env. We rewrite `#!/usr/bin/env node` to
  # `#!<nodejs-store-path>/bin/node` so the scripts work when later linked into
  # `node_modules/.bin/`. Doing it at the extraction layer caches per-package,
  # not per-build.

  patchedDeps = parsed.patchedDependencies or {};

  extractOne = key: spec: let
    isDirectory = spec ? directory;
    # An injected `file:` directory: the package is that workspace dir as it
    # stands, minus its own node_modules (its deps come from its snapshot).
    directorySrc = builtins.path {
      path = workspaceSrc + "/${spec.directory}";
      name = lib.strings.sanitizeDerivationName (baseNameOf spec.directory);
      filter = path: _: baseNameOf path != "node_modules";
    };
    tarball = if isDirectory then null else fetched.${key};
    safeName = builtins.replaceStrings ["/"] ["+"] spec.name;
    patchInfo = patchedDeps.${key} or null;
    hasPatch = patchInfo != null;
    # Store path names can't contain '@', and pnpm 11 percent-encodes the '/'
    # in scoped names ('@pierre%2Fdiffs@1.3.0-beta.5.patch'), which is illegal
    # too. sanitizeDerivationName maps everything outside the legal set to '-'.
    # builtins.path lets us rename without touching the file on disk.
    patchFile = if hasPatch then builtins.path {
      path = workspaceSrc + "/${patchInfo.path}";
      name = lib.strings.sanitizeDerivationName (builtins.baseNameOf patchInfo.path);
    } else null;
  in runCommand (lib.strings.sanitizeDerivationName "pnpm-pkg-${safeName}-${spec.version}") {
    nativeBuildInputs = [ gnutar gzip nodejs ] ++ lib.optionals hasPatch [ gitMinimal gnupatch ];
    tarball = if isDirectory then "" else tarball;
    passthru = { inherit (spec) name version hasBin; };
  } (''
    mkdir -p $out
    # `--delay-directory-restore`: some npm tarballs ship directories without
    # execute bit (e.g. pngjs's `drw-rw-rw-`). Tar normally restores those
    # perms as it walks the archive, breaking its own ability to descend.
    # This flag holds dir perms until the end of extraction. We then chmod
    # `u+rwX` so we can read everything; the trailing `chmod -R a-w` makes
    # the output read-only the way Nix store outputs typically are.
    ${if isDirectory
      then "cp -r ${directorySrc}/. $out/"
      else "tar -xzf $tarball --strip-components=1 -C $out --delay-directory-restore"}
    chmod -R u+rwX $out

    # pnpm marks every `bin` target executable at install time; tarballs
    # often ship them 0644 (RN's CLI does). Without this, a bin run directly
    # (npx, a .bin link) fails with 126, and patchShebangs, which only
    # touches executables, leaves its `#!/usr/bin/env node` unpatched too.
    if [ -f $out/package.json ]; then
      node -e '
        const bin = require(process.argv[1]).bin;
        for (const p of typeof bin === "string" ? [bin] : Object.values(bin || {})) console.log(p);
      ' $out/package.json | while IFS= read -r b; do
        [ -f "$out/$b" ] && chmod +x "$out/$b"
      done
    fi

    if command -v patchShebangs >/dev/null 2>&1; then
      patchShebangs $out
    fi
  '' + lib.optionalString hasPatch ''

    # Apply pnpm patch for ${key}
    echo "chief-artificer/pnpm: applying patch ${patchInfo.path} to ${key}"
    cd $out

    # pnpm records a deleted file the way `git diff --irreversible-delete`
    # does: a bare header with no hunk body. git apply refuses to act on that
    # ("removal patch leaves file contents") and git-diff(1) says as much —
    # the form "cannot be applied with git apply". pnpm's own JS applier just
    # unlinks the file, so split those sections off, do the unlink here, and
    # hand git the rest.
    patchTmp=$(mktemp -d)
    # awk only creates the files it writes to; the reads below want both.
    touch "$patchTmp/deletions" "$patchTmp/rest.patch"
    awk -v delfile="$patchTmp/deletions" \
        -v keepfile="$patchTmp/rest.patch" \
        -v statusfile="$patchTmp/status" \
        -f ${./split-irreversible-deletes.awk} "${patchFile}"

    while IFS= read -r deletedPath; do
      [ -n "$deletedPath" ] || continue
      rm -f "$deletedPath"
    done < "$patchTmp/deletions"

    if [ "$(cat "$patchTmp/status")" = 1 ]; then
      # git apply won't move a hunk that has no context lines off its
      # recorded line (micromark-extension-llm-math@3.1.0's `@@ -10,1 +10,1 @@`
      # is really line 11); pnpm's applier and GNU patch both relocate it.
      # git apply is all-or-nothing, so a refusal leaves the tree as it was.
      if ! git apply --unsafe-paths "$patchTmp/rest.patch"; then
        echo "chief-artificer/pnpm: git apply refused ${patchInfo.path}, retrying with patch(1)"
        patch -p1 --forward --no-backup-if-mismatch < "$patchTmp/rest.patch"
      fi
    fi

    rm -rf "$patchTmp"
    cd -
  '' + ''

    chmod -R a-w $out
  '');
in
  lib.mapAttrs extractOne parsed.packages
