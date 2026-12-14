{
  fetchzip,
  lib,
  lndir,
  # services.github-runners overrides the package with its nodeRuntimes option
  nodeRuntimes ? [ "node24" ],
  pins,
  pkgs,
  runCommand,
  stdenv,
}:
let
  inherit (stdenv.hostPlatform) isLinux system;

  # --- [UPSTREAM] -----------------------------------------------------------------------

  upstream = pkgs.github-runner.override { inherit nodeRuntimes; };
  replaceNode = isLinux && lib.elem "node24" nodeRuntimes;
  # Container jobs mount externals into the job container, where a /nix/store symlink dangles
  node = fetchzip {
    inherit (pins.github-runner-node24.assets.${system}) url hash;
  };
  executables = [
    "Runner.Listener"
    "Runner.PluginHost"
    "Runner.Worker"
    "config.sh"
    "run.sh"
    "runsvc.sh"
  ];
in

# --- [PACKAGE] --------------------------------------------------------------------------

{
  false = lib.addMetaAttrs { hydraPlatforms = [ ]; } upstream;
  true =
    runCommand "github-runner-${upstream.version}"
      {
        nativeBuildInputs = [ lndir ];
        inherit (upstream)
          pname
          version
          meta
          passthru
          ;
      }
      ''
        mkdir -p "$out/bin" "$out/lib/github-runner" "$out/lib/externals"
        lndir -silent "${upstream}/lib/github-runner" "$out/lib/github-runner"
        # Copy apphosts and scripts so CoreCLR resolves WellKnownDirectory.Externals to $out/lib/externals without rebuilding C#
        ${lib.concatMapStrings (bin: ''
          rm -f "$out/lib/github-runner/${bin}"
          cp "${upstream}/lib/github-runner/${bin}" "$out/lib/github-runner/${bin}"
          chmod u+w "$out/lib/github-runner/${bin}"
        '') executables}
        substituteInPlace "$out/lib/github-runner/config.sh" \
          --replace-fail "${upstream}" "$out"
        substituteInPlace "$out/lib/github-runner/runsvc.sh" \
          --replace-fail "${upstream}" "$out"
        cp -r "${node}" "$out/lib/externals/node24"
        ln -s ../lib/github-runner/env.sh "$out/bin/env.sh"
        ${lib.concatMapStrings (bin: ''
          substitute "${upstream}/bin/${bin}" "$out/bin/${bin}" \
            --replace-fail "${upstream}" "$out"
          chmod +x "$out/bin/${bin}"
        '') executables}
      '';
}
.${lib.boolToString replaceNode}
