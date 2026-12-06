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
                pkgs.fd
                pkgs.jq
                pkgs.nixf
              ];
            }
            ''
              set -euo pipefail
              mapfile -d "" -t files < <(fd -H --no-ignore -t f -e nix -E 'overlays/generated.nix' -0 . ${self})
              for file in "''${files[@]}"; do
                printf '%s\n' "$file"
                nixf-tidy --variable-lookup < "$file" |
                  jq -e 'type == "array" and length == 0 or error(tostring)' >/dev/null
              done
              touch "$out"
            '';
      };
    };
}
