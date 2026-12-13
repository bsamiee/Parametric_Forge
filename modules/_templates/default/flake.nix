{
  description = "Project whose shells read their toolchains from its manifests";

  inputs = {
    platform = {
      url = "github:OWNER/PLATFORM";
      inputs = {
        nix-darwin.follows = "";
        home-manager.follows = "";
        nix-index-database.follows = "";
        disko.follows = "";
        llm-agents.follows = "";
        nixos-apple-silicon.follows = "";
        nixos-wsl.follows = "";
      };
    };
    flake-parts.follows = "platform/flake-parts";
  };

  # rust-toolchain.toml, uv.lock, package.json, global.json and CMakePresets.json select each toolchain
  outputs =
    inputs:
    inputs.flake-parts.lib.mkFlake { inherit inputs; } {
      imports = [ inputs.platform.flakeModules.default ];
      perSystem =
        { pkgs, ... }:
        {
          devEnvs = {
            slices.default = {
              rust = { };
              packages = [ pkgs.jq ];
            };
            shells.default = [ "default" ];
          };
        };
    };
}
