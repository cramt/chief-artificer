# Shell function `populate_bin_for_pkg <pkg-dir> <bin-dir>`: reads the `bin`
# field from a package's package.json and creates symlinks in the bin dir.
# Handles both `"bin": "path"` and `"bin": { "name": "path" }` forms. Bin
# names are basenamed the way npm's normalize-package-bin does —
# `"@vercel/config"` as a bin key means `.bin/config`, not a nested dir.
{jq}: ''
    populate_bin_for_pkg() {
      local pkg_dir="$1"
      local bin_dir="$2"
      local pkg_json="$pkg_dir/package.json"
      [ -f "$pkg_json" ] || return 0

      local entries
      entries=$(${jq}/bin/jq -r '
        if (.bin | type) == "string"
          then "\((.name // "") | split("/") | last)\t\(.bin)"
        elif (.bin | type) == "object"
          then .bin | to_entries | map("\((.key) | split("/") | last)\t\(.value)") | .[]
        else empty
        end
      ' "$pkg_json" 2>/dev/null) || return 0

      [ -z "$entries" ] && return 0
      mkdir -p "$bin_dir"
      while IFS=$'\t' read -r bin_name bin_path; do
        [ -z "$bin_name" ] && continue
        [ -z "$bin_path" ] && continue
        bin_path="''${bin_path#./}"
        ln -sf "$pkg_dir/$bin_path" "$bin_dir/$bin_name"
      done <<<"$entries"
    }
  ''
