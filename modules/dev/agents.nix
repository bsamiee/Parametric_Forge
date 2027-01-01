{ lib, ... }:
let
  managedSettings =
    pkgs: host:
    (pkgs.formats.json { }).generate "claude-managed-settings.json" (
      {
        cleanupPeriodDays = 1;
      }
      // lib.optionalAttrs (lib.elem "server" host.roles) {
        deniedMcpServers = [ { serverName = "plugin:tool:derang"; } ];
      }
    );
in
{

  # --- [CLAUDE_CODE] --------------------------------------------------------------------

  flake.modules = {

    # --- [NIXOS]

    nixos.role-agent-host =
      { config, pkgs, ... }:
      {
        environment.etc."claude-code/managed-settings.json".source = managedSettings pkgs config.local.host;
      };

    # --- [DARWIN]

    darwin.base =
      { config, pkgs, ... }:
      {
        system.activationScripts.postActivation.text = ''
          ${lib.getExe' pkgs.coreutils "install"} -D -m 0644 ${managedSettings pkgs config.local.host} ${lib.escapeShellArg "/Library/Application Support/ClaudeCode/managed-settings.json"}
        '';
      };

    # --- [HOME_MANAGER]

    homeManager = {

      dev =
        { config, pkgs, ... }:
        let
          home = config.home.homeDirectory;
          claudeDir = config.programs.claude-code.configDir;
          marketplaces =
            config.local.user.repositories
            |> lib.filterAttrs (_: repo: repo.marketplace != null)
            |> lib.mapAttrs' (
              name: repo:
              lib.nameValuePair repo.marketplace {
                source = {
                  source = "directory";
                  path = "${config.local.host.devRoot}/${name}";
                };
              }
            );
          pgrep =
            if pkgs.stdenv.hostPlatform.isDarwin then "/usr/bin/pgrep" else lib.getExe' pkgs.procps "pgrep";
        in
        {
          programs.claude-code.settings = {
            promptCacheTtl = "1h";
            permissions.defaultMode = "bypassPermissions";
            skipDangerousModePermissionPrompt = true;
            env.CLAUDE_CODE_TRANSCRIPT_LOCAL_GC = "1";
          }
          // lib.optionalAttrs (marketplaces != { }) {
            extraKnownMarketplaces = marketplaces;
          };

          # --- [GROK_BUILD]

          home.file = lib.mkMerge (
            config.local.user.repositories
            |> lib.filterAttrs (_: repo: repo.cursorPlugins != null)
            |> lib.mapAttrsToList (name: repo: {
              ".cursor/plugins/local".source =
                config.lib.file.mkOutOfStoreSymlink "${config.local.host.devRoot}/${name}/${repo.cursorPlugins}";
            })
          );

          # --- [CLEANERS]

          local.redeploy.cleaners = {
            claude = ''
              shopt -s nullglob
              for dir in ${lib.escapeShellArg "${claudeDir}/projects"}/*; do
                [[ -d $dir ]] || continue
                logs=("$dir"/*.jsonl "$dir"/*/*.jsonl)
                (( ''${#logs[@]} )) || continue
                cwd=$(${lib.getExe pkgs.jq} -rn 'first(inputs.cwd | strings)' -- "''${logs[0]}" 2>/dev/null || :)
                [[ -n $cwd && ! -d $cwd ]] || continue
                rm -rf -- "$dir"
              done
              ${lib.optionalString (marketplaces != { }) ''
                ${pgrep} -x claude >/dev/null 2>&1 || rm -rf -- ${
                  lib.escapeShellArgs (map (name: "${claudeDir}/plugins/cache/${name}") (lib.attrNames marketplaces))
                }
              ''}
            '';
            codex = ''
              shopt -s nullglob
              ${pgrep} -x codex >/dev/null 2>&1 || {
                rm -rf -- ${lib.escapeShellArg "${home}/.codex/.tmp"}/*
                for db in ${lib.escapeShellArg "${home}/.codex"}/{.codex-global-state,logs_2,queue_1}.sqlite; do
                  [[ -f $db ]] || continue
                  ${lib.getExe pkgs.sqlite} "$db" 'VACUUM;' 2>/dev/null || :
                done
              }
            '';
          };
        };

      # --- [AGENTS_MD]

      role-agent-host =
        { config, ... }:
        {
          home.file =
            lib.genAttrs
              [
                "${config.programs.claude-code.configDir}/CLAUDE.md"
                ".gemini/AGENTS.md"
              ]
              (_: {
                source = config.lib.file.mkOutOfStoreSymlink "${config.home.homeDirectory}/.codex/AGENTS.md";
                force = true;
              });
        };
    };
  };
}
