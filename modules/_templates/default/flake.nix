{
  description = "Project whose shells read their toolchains from its manifests";

  inputs.platform = {
    url = "github:OWNER/PLATFORM";
    inputs = {
      nix-darwin.follows = "";
      home-manager.follows = "";
      nix-index-database.follows = "";
      disko.follows = "";
      llm-agents.follows = "";
    };
  };

  # rust-toolchain.toml, uv.lock, package.json, global.json and CMakePresets.json select each toolchain
  outputs =
    inputs:
    inputs.platform.lib.mkFlake { inherit inputs; } {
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
