{
  callPackage,
  fetchgit,
  lib,
  makeBinaryWrapper,
  pyproject-nix,
  python313,
  python313Packages,
  stdenv,
  stdenvNoCC,
  uv2nix,
}:
let
  inherit (stdenv.hostPlatform) isDarwin;

  # --- [PYTHON_SET] ---------------------------------------------------------------------

  wheelStdenv =
    {
      darwin = stdenv.override {
        targetPlatform = stdenv.targetPlatform // {
          darwinSdkVersion = "27.0";
        };
      };
    }
    .${stdenv.hostPlatform.parsed.kernel.name} or stdenv;
  hacks = callPackage pyproject-nix.build.hacks { };
  pythonBase = callPackage pyproject-nix.build.packages {
    python = python313;
    stdenv = wheelStdenv;
  };
  prebuiltBuildSystem =
    final: pkg:
    (hacks.nixpkgsPrebuilt { from = pkg; }).overrideAttrs (old: {
      installPhase = old.installPhase + ''
        mkdir -p "$out/nix-support"
        ${lib.concatMapStrings (dep: ''
          printf 'addToSearchPath NIX_PYPROJECT_PYTHONPATH "%s"\n' \
            "${dep}/${final.python.sitePackages}" >>"$out/nix-support/setup-hook"
        '') (python313Packages.requiredPythonModules [ pkg ])}
      '';
    });
  buildSystemsOverlay = final: _prev: {
    darwinMinVersionHook = null;
    hatch-vcs = prebuiltBuildSystem final python313Packages.hatch-vcs;
    hatchling = prebuiltBuildSystem final python313Packages.hatchling;
    setuptools = prebuiltBuildSystem final python313Packages.setuptools;
    wheel = prebuiltBuildSystem final python313Packages.wheel;
  };
  gitHashes = lib.importJSON ./git-hashes.json;
  gitSourcesOverlay =
    root: _: prev:
    (lib.importTOML (root + "/uv.lock")).package
    |> lib.filter (package: package.source ? git)
    |> map (
      { name, source, ... }:
      let
        locked = lib.splitString "#" source.git;
      in
      lib.nameValuePair name (
        prev.${name}.overrideAttrs (old: {
          src = fetchgit {
            url = lib.head (lib.splitString "?" (lib.head locked));
            rev = lib.last locked;
            hash = gitHashes.${source.git} or (throw "uv-tools: run update-pins --tools to hash ${source.git}");
          };
          SETUPTOOLS_SCM_PRETEND_VERSION = old.version;
        })
      )
    )
    |> lib.listToAttrs;
  workstationOverlay = final: prev: {
    ipsw-parser = prev.ipsw-parser.overrideAttrs (old: {
      postInstall = (old.postInstall or "") + ''
        rm -f "$out/${final.python.sitePackages}/overrides/main.html"
      '';
    });
  };
  mkEnv =
    root: extraOverlays:
    let
      pyproject = lib.importTOML (root + "/pyproject.toml");
      workspace = uv2nix.lib.workspace.loadWorkspace {
        workspaceRoot = root;
        inherit pyproject;
      };
      dependencies = workspace.deps.default;
      overlay = workspace.mkPyprojectOverlay {
        sourcePreference = "wheel";
        inherit dependencies;
      };
      pythonSet = pythonBase.overrideScope (
        lib.composeManyExtensions (
          [
            buildSystemsOverlay
            overlay
            (gitSourcesOverlay root)
          ]
          ++ extraOverlays
        )
      );
    in
    pythonSet.mkVirtualEnv pyproject.project.name dependencies;
  headlessEnv = mkEnv ./headless [ ];
  workstationEnv = mkEnv ./workstation [ workstationOverlay ];

  # --- [BINARIES] -----------------------------------------------------------------------

  headlessBins = [
    "mcp-proxy-for-aws"
    "mcp-proxy-for-aws-cli"
    "notebooklm"
  ];
  workstationBins = [
    "aep-compare"
    "aep-inspect"
    "aep-validate"
    "aep-visualize"
    "blender-mcp"
    "ftcli"
    "ifcquery"
    "mcp-for-blender"
    "otiocat"
    "otioconvert"
    "otiopluginfo"
    "otiostat"
    "otiotool"
    "psd2svg"
    "pymobiledevice3"
  ];
in

# --- [PACKAGE] --------------------------------------------------------------------------

stdenvNoCC.mkDerivation {
  pname = "uv-tools";
  version = "0.1.0";
  outputs = [
    "out"
    "headless"
  ];
  nativeBuildInputs = lib.optional isDarwin makeBinaryWrapper;
  dontUnpack = true;
  dontConfigure = true;
  dontBuild = true;
  installPhase = ''
    runHook preInstall
    mkdir -p "$headless/bin" "$out"
    cp -s -t "$headless/bin" ${
      lib.escapeShellArgs (map (cmd: "${headlessEnv}/bin/${cmd}") headlessBins)
    }
    ${lib.optionalString isDarwin ''
      mkdir -p "$out/bin"
      cp -s -t "$out/bin" ${
        lib.escapeShellArgs (map (cmd: "${workstationEnv}/bin/${cmd}") workstationBins)
      }
      cp -s "${workstationEnv}/bin/bat" "$out/bin/blender-asset-tracer"
      makeBinaryWrapper "${workstationEnv}/bin/python" "$out/bin/ifctester" --add-flags "-I -m ifctester"
    ''}
    runHook postInstall
  '';
  passthru.colabEnv = mkEnv ./colab [
    (final: prev: {
      google-colab-cli = prev.google-colab-cli.overrideAttrs (old: {
        postInstall = (old.postInstall or "") + ''
          substituteInPlace "$out/${final.python.sitePackages}/colab_cli/client.py" \
            --replace-fail 'def _issue_request(' 'def _issue_request[T: BaseModel = BaseModel](' \
            --replace-fail 'schema: Optional[BaseModel] = None' 'schema: type[T] | None = None' \
            --replace-fail $'    ):\n        parsed_endpoint =' $'    ) -> T | None:\n        parsed_endpoint =' \
            --replace-fail $'    def unassign(self, endpoint: str):\n        url = urljoin(self.colab_domain, f"{TUN_ENDPOINT}/unassign/{endpoint}")' \
              $'    def unassign(self, endpoint: str):\n        if self.use_public_api:\n            return self._issue_request(urljoin(self.colab_public_api, f"/v1beta/runtimes/{endpoint}"), method="DELETE", params={"allowMissing": "true"})\n        url = urljoin(self.colab_domain, f"{TUN_ENDPOINT}/unassign/{endpoint}")'
        '';
      });
    })
  ];
  meta = {
    description = "Pure-Nix Python CLI bundle built from uv.lock via uv2nix";
    outputsToInstall = [ "headless" ] ++ lib.optional isDarwin "out";
  };
}
