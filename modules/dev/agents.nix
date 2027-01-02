{
  config,
  lib,
  site,
  t3,
  ...
}:
let
  inherit (config.local) cliproxyapi;
  inherit (site) agents;
  trustedDirs =
    host: user: [ host.devRoot ] ++ map (r: "${host.devRoot}/${r}") (lib.attrNames user.repositories);

  # --- [CODEX] --------------------------------------------------------------------------

  codexSettings =
    host: user: environment:
    cliproxyapi.codex host
    // agents.codex
    // {
      projects = lib.genAttrs (map (
        path: if host.class == "windows" then lib.replaceStrings [ "/" ] [ "\\" ] path else path
      ) (trustedDirs host user)) (_: agents.project);
      shell_environment_policy.set = environment;
    }
    // lib.optionalAttrs (host.sandboxes != null) {
      background_terminal_max_timeout = host.sandboxes.timeoutMs;
    };

  # --- [CLAUDE_CODE] --------------------------------------------------------------------

  claudeSettings =
    host: user:
    agents.claude
    // {
      extraKnownMarketplaces =
        user.repositories
        |> lib.filterAttrs (_: repo: repo.marketplace != null)
        |> lib.mapAttrs' (
          name: repo:
          lib.nameValuePair repo.marketplace {
            source = {
              source = "directory";
              path = "${host.devRoot}/${name}";
            };
          }
        );
    };
  managedFile = pkgs: (pkgs.formats.json { }).generate "claude-managed-settings.json" agents.managed;

  # --- [LINKS] --------------------------------------------------------------------------

  links =
    host: user:
    lib.genAttrs agents.links (_: "${host.homeDir}/${agents.instructions}")
    // lib.concatMapAttrs (
      name: repo:
      lib.optionalAttrs (repo.sharedPlugins != null) {
        ${agents.cursorPlugins} = "${host.devRoot}/${name}/${repo.sharedPlugins}";
      }
    ) user.repositories;
in
{
  _module.args = {
    agentTrust = agents.trust;
    inherit claudeSettings codexSettings trustedDirs;
    managedSettings = {
      claude = agents.managed;
      t3 = t3.policy;
    };
    projectRoots =
      host: user:
      map (name: "${host.devRoot}/${name}") (
        lib.attrNames (lib.filterAttrs (_: repository: repository.project) user.repositories)
      );
  };

  # --- [NIXOS] --------------------------------------------------------------------------

  flake.modules.nixos.base =
    { config, pkgs, ... }:
    {
      environment.etc."claude-code/managed-settings.json" = lib.mkIf config.local.host.homeManager {
        source = managedFile pkgs;
      };
    };

  # --- [DARWIN] -------------------------------------------------------------------------

  flake.modules.darwin.base =
    { pkgs, ... }:
    {
      system.activationScripts.postActivation.text = ''
        ${lib.getExe' pkgs.coreutils "install"} -D -m 0644 ${managedFile pkgs} ${lib.escapeShellArg "/Library/Application Support/ClaudeCode/managed-settings.json"}
      '';
    };

  # --- [HOME_MANAGER] -------------------------------------------------------------------

  flake.modules.homeManager.dev =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (config.local) host user;
      home = config.home.homeDirectory;
      claudeDir = config.programs.claude-code.configDir;
      settings = claudeSettings host user;
      marketplaces = settings.extraKnownMarketplaces;
      python = pkgs.local.python.withPackages (p: [ p.tomli-w ]);
      pgrep =
        if pkgs.stdenv.hostPlatform.isDarwin then "/usr/bin/pgrep" else lib.getExe' pkgs.procps "pgrep";
      find = lib.getExe' pkgs.findutils "find";
      lsof = lib.getExe pkgs.lsof;
      sqlite = lib.getExe pkgs.sqlite;
    in
    {
      programs.claude-code.settings = settings;
      home.activation.agentLinks = lib.hm.dag.entryAfter [ "agentInstructions" "linkGeneration" ] (
        lib.concatMapAttrsStringSep "\n" (name: target: ''
          link=${lib.escapeShellArg "${home}/${name}"}
          [[ -e $link || -L $link ]] || { run mkdir -p "''${link%/*}" && run ln -s ${lib.escapeShellArg target} "$link"; }
        '') (links host user)
      );
      home.activation.agentPlugins =
        lib.hm.dag.entryAfter
          [
            "agentLinks"
            "claudeCodeSettings"
            "claudeTrust"
            "piCodingAgentMutableSettings"
          ]
          ''
            source ${lib.escapeShellArg config.local.secrets.sessionFile}
            run ${lib.getExe python} ${./agents.py} --plugins ${../hosts/site.toml} ${lib.escapeShellArg host.devRoot}
          '';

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
          GLOBSORT=-mtime
          codex_dir=${lib.escapeShellArg "${home}/.codex"}
          for dir in "$codex_dir"/archived_sessions "$codex_dir"/sessions "$codex_dir"/.tmp; do
            [[ -d $dir ]] || continue
            ${find} "$dir" -type f -mtime +1 -delete 2>/dev/null || :
            ${find} "$dir" -mindepth 1 -type d -empty -delete 2>/dev/null || :
          done
          catalog_files=("$codex_dir"/cache/remote_plugin_catalog/*)
          (( ''${#catalog_files[@]} > 1 )) && ${find} "''${catalog_files[@]:1}" -maxdepth 0 -type f -mtime +1 -delete 2>/dev/null || :
          history_db="$codex_dir/thread_history_1.sqlite"
          [[ ! -f $history_db ]] || {
            ${sqlite} "$history_db" \
              "PRAGMA busy_timeout = 10000; DELETE FROM thread_items WHERE created_at_ms < (strftime('%s','now') - 86400) * 1000; DELETE FROM thread_turns WHERE completed_at < (strftime('%s','now') - 86400) AND thread_id NOT IN (SELECT DISTINCT thread_id FROM thread_items); PRAGMA incremental_vacuum; PRAGMA wal_checkpoint(TRUNCATE);" \
              2>/dev/null || :
            ${lsof} -- "$history_db" >/dev/null 2>&1 || ${sqlite} "$history_db" 'VACUUM;' 2>/dev/null || :
          }
          for db in "$codex_dir"/{.codex-global-state,logs_2,queue_1,turn_metadata_1}.sqlite; do
            [[ -f $db ]] || continue
            ${sqlite} "$db" 'PRAGMA busy_timeout = 5000; PRAGMA incremental_vacuum; PRAGMA wal_checkpoint(TRUNCATE);' 2>/dev/null || :
            ${lsof} -- "$db" >/dev/null 2>&1 || ${sqlite} "$db" 'VACUUM;' 2>/dev/null || :
          done
        '';
        antigravity = ''
          shopt -s nullglob
          for base in ${lib.escapeShellArg "${home}/.t3/userdata/providers/antigravity"}/*/antigravity-acp ${lib.escapeShellArg "${home}/.gemini/antigravity-cli"}; do
            [[ -d $base ]] || continue
            for dir in "$base"/brain/*/ "$base"/conversations/*/ "$base"/mcp/*_[0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]/; do
              dir=''${dir%/}
              [[ ! -L $dir && -z $(${find} "$dir" -type f -mtime -1 -print -quit 2>/dev/null) ]] && rm -rf -- "$dir" || :
            done
            [[ ! -d $base/conversations ]] || ${find} "$base/conversations" -maxdepth 1 -type f -mtime +1 -delete 2>/dev/null || :
          done
          speech=${lib.escapeShellArg "${home}/.t3/userdata/speech"}
          [[ ! -d $speech ]] || {
            ${find} "$speech" -type f -mtime +1 -delete 2>/dev/null || :
            ${find} "$speech" -mindepth 1 -type d -empty -delete 2>/dev/null || :
          }
          npm_cache=${lib.escapeShellArg "${home}/.t3/caches/npm"}
          [[ ! -d $npm_cache ]] || ${pgrep} -x npm >/dev/null 2>&1 || rm -rf -- "''${npm_cache:?}"/*
        '';
      };
    };
}
