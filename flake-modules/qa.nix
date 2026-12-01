{self, ...}: {
  perSystem = {pkgs, ...}: {
    checks = {
      statix = pkgs.runCommand "statix" {nativeBuildInputs = [pkgs.statix];} ''
        statix check --ignore 'overlays/_sources/**' ${self}
        touch "$out"
      '';
      nixf = pkgs.runCommand "nixf" {nativeBuildInputs = [pkgs.nixf pkgs.jq];} ''
        set -euo pipefail
        find ${self} -path '${self}/overlays/_sources' -prune -o -type f -name '*.nix' -print0 |
          while IFS= read -r -d "" file; do
            printf '%s\n' "$file"
            nixf-tidy --variable-lookup < "$file" |
              jq -e 'if type == "array" and length == 0 then true else error(tostring) end' >/dev/null
          done
        touch "$out"
      '';
    };
  };
}
