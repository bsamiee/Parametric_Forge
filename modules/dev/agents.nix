{
  config,
  lib,
  t3,
  ...
}:
let
  inherit (config.local) cliproxyapi;
  trustedDirs =
    host: user: [ host.devRoot ] ++ map (r: "${host.devRoot}/${r}") (lib.attrNames user.repositories);

  agentTrust = {
    claudeTrust = {
      path = ".claude.json";
      jqOperation = "$dynamic * {projects: ($static.paths | map({key: ., value: {hasTrustDialogAccepted: true}}) | from_entries)}";
    };
    antigravityTrust = {
      path = ".gemini/antigravity-cli/settings.json";
      jqOperation = "$dynamic | .trustedWorkspaces = (.trustedWorkspaces + $static.paths | unique)";
    };
    grokTrust = {
      path = ".grok/trusted_folders.toml";
      jqOperation = ''
        (now | floor) as $t
        | $dynamic
        | .folders = (($static.paths | map({key: ., value: {trusted: true, decided_at: $t}}) | from_entries) + (.folders // {}))
      '';
    };
  };

  # --- [CODEX] --------------------------------------------------------------------------

  codexSettings =
    host: user: environment:
    cliproxyapi.codex host
    // {
      approval_policy = "never";
      sandbox_mode = "danger-full-access";
      projects =
        lib.genAttrs
          (map (path: if host.class == "windows" then lib.replaceStrings [ "/" ] [ "\\" ] path else path) (
            trustedDirs host user
          ))
          (_: {
            trust_level = "trusted";
          });
      shell_environment_policy.set = environment;
    }
    // lib.optionalAttrs (host.sandboxes != null) {
      background_terminal_max_timeout = host.sandboxes.timeoutMs;
    };

  # --- [CLAUDE_CODE] --------------------------------------------------------------------

  managedSettings =
    host:
    {
      cleanupPeriodDays = 1;
    }
    // lib.optionalAttrs (lib.elem "server" host.roles) {
      deniedMcpServers = [ { serverName = "plugin:tool:derang"; } ];
    };
  claudeSettings = host: user: {
    promptCacheTtl = "1h";
    permissions.defaultMode = "bypassPermissions";
    skipDangerousModePermissionPrompt = true;
    env = {
      CLAUDE_CODE_TRANSCRIPT_LOCAL_GC = "1";
      MCP_DISCOVERY_CACHE = "1";
      USE_BUILTIN_RIPGREP = "0";
    };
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
  managedFile =
    pkgs: host: (pkgs.formats.json { }).generate "claude-managed-settings.json" (managedSettings host);

  # --- [LINKS] --------------------------------------------------------------------------

  links =
    host: user:
    lib.genAttrs [ ".claude/CLAUDE.md" ".gemini/AGENTS.md" ".grok/AGENTS.md" ] (
      _: "${host.homeDir}/.codex/AGENTS.md"
    )
    // lib.concatMapAttrs (
      name: repo:
      lib.optionalAttrs (repo.cursorPlugins != null) {
        ".cursor/plugins/local" = "${host.devRoot}/${name}/${repo.cursorPlugins}";
      }
    ) user.repositories;
in
{
  _module.args = {
    inherit
      agentTrust
      claudeSettings
      codexSettings
      managedSettings
      trustedDirs
      ;
    projectRoots =
      host: user:
      map (name: "${host.devRoot}/${name}") (
        lib.attrNames (lib.filterAttrs (_: repository: repository.project) user.repositories)
      );
  };

  # --- [DEBIAN] -------------------------------------------------------------------------

  perSystem =
    { pkgs, ... }:
    let
      environment.BASH_ENV = "@environment@";
      user = lib.head (lib.attrValues config.local.users);
      host = rec {
        name = "@hostname@";
        homeDir = "@home@";
        devRoot = "${homeDir}/Developer";
        class = "linux";
        homeManager = false;
        roles = [ "server" ];
        sandboxes = null;
      };
    in
    {
      local.generatedFiles."modules/dev/agents.json" = (pkgs.formats.json { }).generate "agents.json" {
        codex = codexSettings host user environment;
        claude = lib.recursiveUpdate (claudeSettings host user) {
          env = environment // {
            CLAUDE_CODE_SHELL = "/bin/bash";
          };
        };
        trust = lib.attrValues agentTrust;
        managed = managedSettings host;
        links = links host user;
        policy = t3.policy host user;
        service = t3.service // environment;
        inherit (t3) tokens;
      };
    };

  # --- [NIXOS] --------------------------------------------------------------------------

  flake.modules.nixos.base =
    { config, pkgs, ... }:
    {
      environment.etc."claude-code/managed-settings.json" = lib.mkIf config.local.host.homeManager {
        source = managedFile pkgs config.local.host;
      };
    };

  # --- [DARWIN] -------------------------------------------------------------------------

  flake.modules.darwin.base =
    { config, pkgs, ... }:
    {
      system.activationScripts.postActivation.text = ''
        ${lib.getExe' pkgs.coreutils "install"} -D -m 0644 ${managedFile pkgs config.local.host} ${lib.escapeShellArg "/Library/Application Support/ClaudeCode/managed-settings.json"}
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
      pgrep =
        if pkgs.stdenv.hostPlatform.isDarwin then "/usr/bin/pgrep" else lib.getExe' pkgs.procps "pgrep";
    in
    {
      programs.claude-code.settings = settings;
      home.activation.agentLinks = lib.hm.dag.entryAfter [ "agentInstructions" "linkGeneration" ] (
        lib.concatMapAttrsStringSep "\n" (name: target: ''
          link=${lib.escapeShellArg "${home}/${name}"}
          [[ -e $link || -L $link ]] || { run mkdir -p "''${link%/*}" && run ln -s ${lib.escapeShellArg target} "$link"; }
        '') (links host user)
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
}
