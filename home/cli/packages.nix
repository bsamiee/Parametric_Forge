{
  config,
  lib,
  manifest,
  pkgs,
  ...
}:
let
  inherit (pkgs) local;
  duckdbExtensionRows = manifest.extensions.duckdb-extensions.rows;
  duckdbLoads = lib.attrNames (lib.filterAttrs (_: row: row.load or false) duckdbExtensionRows);
in
{
  programs = {
    awscli = {
      enable = true;
      package = local.awscli2;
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
      local.coderabbit
      local.curl-impersonate
      local.doctl
      pkgs.dua
      local.duckdb
      pkgs.fq
      pkgs.gawk
      local.hostinger
      pkgs.hyperfine
      local.ipsw
      pkgs.jdupes
      pkgs.jq
      local.macmon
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
      local.ssm-session-manager-plugin
      local.swift-section
      local.tscli
      local.uv
      pkgs.xdg-ninja
      local.yq-go
    ];

    # --- [DUCKDB]
    file = {
      ".duckdbrc".text = ''
        .startup_text none
        SET temp_directory = '${config.xdg.cacheHome}/duckdb';
        SET max_temp_directory_size = '64GiB';
        SET memory_limit = '16GiB';
        SET errors_as_json = true;
        ${
          lib.concatMapStrings (name: "INSTALL AND LOAD ${name};\n") duckdbLoads
        }${lib.optionalString (lib.elem "spatial" duckdbLoads) "SET geometry_always_xy = true;\n"}'';
    }
    // lib.mapAttrs' (
      name: row:
      lib.nameValuePair ".duckdb/extensions/v${local.duckdb.version}/osx_arm64/${name}.duckdb_extension" {
        source = pkgs.runCommand "${name}.duckdb_extension" {
          src = pkgs.fetchurl { inherit (row) url hash; };
        } ''gzip -dc "$src" > "$out"'';
        force = true;
      }
    ) duckdbExtensionRows;
  };

  # --- [GNU_PARALLEL]
  xdg.configFile."parallel/will-cite".text = "";
}
