{ lib, self, ... }:
{
  perSystem =
    { pkgs, ... }:
    {
      checks = {
        darwin-eval = pkgs.runCommand "darwin-eval" { } ''
          printf '%s\n' ${lib.escapeShellArg (builtins.unsafeDiscardStringContext self.darwinConfigurations.macbook.config.system.build.toplevel.drvPath)} > "$out"
        '';
        statix = pkgs.runCommand "statix" { nativeBuildInputs = [ pkgs.statix ]; } ''
          statix check --ignore 'overlays/generated.nix' ${self}
          touch "$out"
        '';
        nixf =
          pkgs.runCommand "nixf"
            {
              nativeBuildInputs = [
                pkgs.nixf
                pkgs.jq
              ];
            }
            ''
              set -euo pipefail
              find ${self} -path '${self}/overlays/generated.nix' -prune -o -type f -name '*.nix' -print0 |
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
