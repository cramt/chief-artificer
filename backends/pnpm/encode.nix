{ lib }: let
  # pnpm's depPathToFilename (pnpm 10 and 11, @pnpm/dependency-path), so a
  # .pnpm/<dir> here has the name a real `pnpm install` gives it. Tools bake
  # those names into their output: Metro names every asset it copies out of
  # node_modules after its path, so a mismatch shows up as different files in
  # an APK than the same app built by pnpm itself.
  #
  # virtualStoreDirMaxLength's default off Windows; past it (or with any
  # uppercase, which case-insensitive filesystems would fold), the name is cut
  # and suffixed with 32 hex chars of its sha256.
  maxLength = 120;

  unescape = key: let
    k = lib.removePrefix "/" key;
  in
    if lib.hasPrefix "file:" key
    then builtins.replaceStrings [ ":" ] [ "+" ] key
    else k;

  sanitize = builtins.replaceStrings
    [ "\\" "/" ":" "*" "?" "\"" "<" ">" "|" "#" ]
    [ "+" "+" "+" "+" "+" "+" "+" "+" "+" "+" ];

  # `a(b)(c)` → `a_b_c`: the trailing `)` goes, `)(`, `(` and `)` become `_`.
  flattenPeers = s:
    if lib.hasInfix "(" s
    then builtins.replaceStrings [ ")(" "(" ")" ] [ "_" "_" "_" ] (lib.removeSuffix ")" s)
    else s;
in {
  encodeKey = key: let
    s = flattenPeers (sanitize (unescape key));
  in
    if builtins.stringLength s > maxLength || (s != lib.toLower s && !lib.hasPrefix "file+" s)
    then "${builtins.substring 0 (maxLength - 33) s}_${builtins.substring 0 32 (builtins.hashString "sha256" s)}"
    else s;
}
