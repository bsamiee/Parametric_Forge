{ inputs, lib, ... }:
let
  toolset = lib.importJSON ./toolset.json;

  # --- [CLOUD_DIRECTORIES] --------------------------------------------------------------

  fileProviderDirectories = [
    "Library/CloudStorage"
    "Library/Mobile Documents"
  ];
in
{

  # --- [MODULE_ARGUMENTS] ---------------------------------------------------------------

  _module.args = { inherit fileProviderDirectories toolset; };

  # --- [WRAPPERS] -----------------------------------------------------------------------

  local.wrappers.rea =
    { lib, pkgs, ... }:
    {
      package = lib.mkDefault pkgs.rea;
      runtimePkgs = [ pkgs.jdk25 ];
      envDefault = {
        JAVA_HOME = pkgs.jdk25.home;
        GHIDRA_INSTALL_DIR = pkgs.local.ghidra.installDir;
      };
    };

  # --- [HOME_MANAGER] -------------------------------------------------------------------

  flake.modules.homeManager = {

    # --- [BASE]

    base =
      {
        config,
        lib,
        pkgFor,
        pkgs,
        ...
      }:
      let
        inherit (config.local.theme) roles;
        inherit (pkgs.stdenv.hostPlatform) isDarwin isLinux system;
        packages = pkgs // {
          agents = inputs.llm-agents.packages.${system};
        };
        resolve =
          path:
          if lib.hasInfix "." path then
            lib.getAttrFromPath (lib.splitString "." path) packages
          else
            pkgFor path;
      in
      {

        # --- [DEFINITIONS]

        local.directories."755" = [ "${config.xdg.cacheHome}/parallel" ];

        # --- [PACKAGES]

        home.packages =
          (
            toolset.tools
            |> lib.filterAttrs (_: tool: isLinux || !(tool.linux or false))
            |> lib.attrValues
            |> lib.catAttrs "nix"
            |> map resolve
          )
          ++ [
            pkgs._7zz-rar
            pkgs.xdg-ninja
            pkgs.cfspeedtest
            pkgs.grpcurl
            pkgs.oha
            pkgs.q
            pkgs.websocat
            pkgs.ssm-session-manager-plugin
            pkgs.dive
            (pkgs.google-cloud-sdk.withExtraComponents (
              lib.attrVals [ "alpha" "beta" "preview" ] pkgs.google-cloud-sdk.components
            ))
          ];

        # --- [AWSCLI]

        programs.awscli = {
          enable = true;
          package = pkgFor "awscli2";
        };
        home.sessionVariables.AWS_LOGIN_CACHE_DIRECTORY = "${config.xdg.cacheHome}/aws/login";

        # --- [JQ]

        programs.jq = {
          enable = true;
          colors = {
            null = roles.text.muted.sgr;
            false = roles.state.danger.sgr;
            true = roles.state.success.sgr;
            numbers = roles.syntax.number.sgr;
            strings = roles.syntax.string.sgr;
            arrays = roles.text.subtle.sgr;
            objects = roles.text.subtle.sgr;
            objectKeys = "1;${roles.accent.primary.sgr}";
          };
        };

        # --- [RIPGREP]

        programs.ripgrep = {
          enable = true;
          arguments = [
            "--hidden"
            "--glob=!.git"
          ]
          ++ lib.optionals isDarwin (map (dir: "--glob=!**/${dir}/**") fileProviderDirectories);
        };

        # --- [XH]

        xdg.configFile."xh/config.json".text = builtins.toJSON {
          default_options = [
            "--follow"
            "--ignore-stdin"
            "--timeout=30"
            "--max-redirects=5"
          ];
        };

        # --- [FD]

        programs.fd = {
          enable = true;
          ignores = [
            ".git"
          ]
          ++ lib.optionals isDarwin (map (dir: "**/${dir}/") fileProviderDirectories);
        };

        # --- [PARALLEL]

        programs.parallel = {
          enable = true;
          package = pkgs.parallel;
          will-cite = true;
        };
        home.file.".parallel/will-cite".target = "${config.xdg.configHome}/parallel/will-cite";
      };

    # --- [DARWIN]

    darwin =
      { pkgFor, pkgs, ... }:
      {

        # --- [PACKAGES]

        home.packages = [

          # --- [3D_PRINTING]

          pkgs.local.bambu

          # --- [SYSTEM_MONITORS]

          (pkgFor "macmon")
        ];
      };
  };
}
