{
  config,
  inputs,
  lib,
  manifest,
  pkgFor,
  pkgs,
  ...
}:
let
  inherit (pkgs) local;
  inherit (pkgs.stdenv.hostPlatform) isDarwin system;
  llmAgents = inputs.llm-agents.packages.${system};
  inherit (config.local.theme) palette roles;
  sgr = c: "38;2;${toString c.r};${toString c.g};${toString c.b}";
  duckdbExtensionRows = manifest.extensions.duckdb-extensions.rows;
  duckdbLoads = duckdbExtensionRows |> lib.filterAttrs (_: row: row.load or false) |> lib.attrNames;
  duckdbPlatform =
    {
      aarch64-darwin = "osx_arm64";
      x86_64-linux = "linux_amd64";
      aarch64-linux = "linux_arm64";
    }
    .${system};
in
{
  programs = {
    awscli = {
      enable = true;
      package = pkgFor "awscli2";
    };

    jq = {
      enable = true;
      colors = {
        null = sgr roles.text.muted;
        false = sgr roles.state.danger;
        true = sgr roles.state.success;
        numbers = sgr palette.purple;
        strings = sgr palette.yellow;
        arrays = sgr roles.text.subtle;
        objects = sgr roles.text.subtle;
        objectKeys = "1;${sgr roles.accent.primary}";
      };
    };

    ripgrep = {
      enable = true;
      arguments = [
        "--hidden"
        "--glob=!.git"
        "--max-columns=500"
        "--max-columns-preview"
      ];
    };
  };

  home = {
    packages = [
      pkgs._7zz-rar
      pkgs.ast-grep
      llmAgents.coderabbit-cli
      local.curl-impersonate
      local.doctl
      pkgs.dua
      local.duckdb
      pkgs.fq
      pkgs.gawk
      local.hostinger
      pkgs.hyperfine
      pkgs.ipsw
      pkgs.jdupes
      local.mq
      local.single-file-cli
      pkgs.oha
      pkgs.openssl_4_1
      pkgs.ouch
      pkgs.parallel
      local.powershell
      local.rclone
      pkgs.rsync
      pkgs.sd
      pkgs.ssm-session-manager-plugin
      local.tscli
      pkgs.uv
      pkgs.xdg-ninja
      pkgs.yq-go
    ]
    ++ lib.optionals isDarwin [
      local.macmon
      local.swift-section
    ];

    # --- [DUCKDB]
    file = {
      ".duckdbrc".text = ''
        .startup_text none
        SET temp_directory = '${config.xdg.cacheHome}/duckdb';
        SET secret_directory = '${config.xdg.dataHome}/duckdb/stored_secrets';
        SET max_temp_directory_size = '64GiB';
        SET memory_limit = '16GiB';
        ${
          lib.concatMapStrings (name: "INSTALL AND LOAD ${name};\n") duckdbLoads
        }${lib.optionalString (lib.elem "spatial" duckdbLoads) "SET geometry_always_xy = true;\n"}'';
    }
    // lib.mapAttrs' (
      name: row:
      lib.nameValuePair
        ".duckdb/extensions/v${local.duckdb.version}/${duckdbPlatform}/${name}.duckdb_extension"
        {
          source = pkgs.runCommand "${name}.duckdb_extension" {
            src = pkgs.fetchurl { inherit (row.assets.${system}) url hash; };
          } ''gzip -dc "$src" > "$out"'';
          force = true;
        }
    ) duckdbExtensionRows;
  };

  # --- [GNU_PARALLEL]
  xdg.configFile."parallel/will-cite".text = "";
}
