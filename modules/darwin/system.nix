{
  flake.modules.darwin.base =
    { config, lib, ... }:
    let
      inherit (config.local) host user;
      userHome = config.home-manager.users.${user.username};

      # --- [STAMPS] ---------------------------------------------------------------------

      appsDir = "/Applications/Nix Apps";
      usersStamp = {
        hash =
          {
            inherit (config.users) knownUsers;
            users =
              config.users.users
              |> lib.filterAttrs (_: u: lib.elem u.name config.users.knownUsers)
              |> lib.mapAttrs (
                _: u: {
                  inherit (u)
                    name
                    uid
                    gid
                    description
                    home
                    shell
                    isHidden
                    createHome
                    ;
                }
              );
          }
          |> builtins.toJSON
          |> builtins.hashString "sha256";
        paths = [ "/var/db/dslocal/nodes/Default/users" ];
      };
      mkStampGate =
        {
          name,
          hash,
          paths,
          bypass ? null,
          order ? {
            open = 500;
            close = 2000;
          },
        }:
        let
          v = "_${lib.replaceStrings [ "-" ] [ "_" ] name}";
          stamp = lib.escapeShellArg "/var/db/nix-darwin-${name}.stamp";
          sig =
            lib.escapeShellArg hash
            + ''"''${ /usr/bin/stat -n -L -f '|%i:%m:%z' -- ${lib.concatStringsSep " " paths} 2>/dev/null || true; }"'';
          forced = lib.optionalString (bypass != null) "${bypass} || ";
        in
        lib.mkMerge [
          (lib.mkOrder order.open ''
            ${v}_sig=${sig}
            ${v}_prev=""
            [[ ! -f ${stamp} ]] || IFS= read -r ${v}_prev <${stamp} || true
            if ${forced}[[ ''$${v}_prev != "''$${v}_sig" ]]; then
          '')
          (lib.mkOrder order.close ''
              ${forced}printf '%s\n' ${sig} >${stamp}
            fi
          '')
        ];
    in
    {

      # --- [MODULE_ARGUMENTS] -----------------------------------------------------------

      _module.args = { inherit mkStampGate; };

      # --- [IDENTITY] -------------------------------------------------------------------

      networking.computerName = host.label;
      system.primaryUser = user.username;

      # --- [DOCUMENTATION] --------------------------------------------------------------

      documentation.enable = false;
      programs.info.enable = false;

      # --- [SYSTEM] ---------------------------------------------------------------------

      system = {

        # --- [TOOLS]

        tools = {
          darwin-uninstaller.enable = false;
          darwin-option.enable = false;
        };

        # --- [SOFTWARE_UPDATE]

        defaults.SoftwareUpdate.AutomaticallyInstallMacOSUpdates = false;

        # --- [ACTIVATION_GATES]

        checks.text = mkStampGate (
          usersStamp
          // {
            name = "checks-users";
            bypass = "{ [[ \${checkActivation:-0} -eq 1 ]] || compgen -G ${lib.escapeShellArg "${appsDir}/*.app"} >/dev/null; }";
            order = {
              open = 1400;
              close = 1600;
            };
          }
        );
        activationScripts = {
          users.text = mkStampGate (usersStamp // { name = "users"; });
          applications.text = mkStampGate {
            name = "applications";
            hash = "${config.system.build.applications}";
            paths = [ (lib.escapeShellArg appsDir) ];
            bypass = "{ [[ ! -d ${lib.escapeShellArg appsDir} || -L ${lib.escapeShellArg appsDir} ]] || compgen -G ${lib.escapeShellArg "${appsDir}/*"} >/dev/null; }";
          };
          power.text = mkStampGate {
            name = "power";
            hash = config.power |> builtins.toJSON |> builtins.hashString "sha256";
            paths = [ "/Library/Preferences/com.apple.PowerManagement*.plist" ];
          };
        };

        # --- [TAILSPIN]

        activationScripts.postActivation.text = ''
          [[ ''${ /usr/bin/tailspin info 2>&1; } != *'tailspin has been disabled'* ]] || /usr/bin/tailspin enable >/dev/null
        '';

        # --- [LOG_ROTATION]

        newsyslog = {
          enable = true;
          files.launchd =
            let
              rotate =
                owner: group: jobs:
                jobs
                |> lib.concatMap (job: [
                  (job.StandardOutPath or null)
                  (job.StandardErrorPath or null)
                ])
                |> lib.remove null
                |> lib.unique
                |> map (logfilename: {
                  inherit logfilename owner group;
                  count = 3;
                  size = "1024";
                  flags = [ "N" ];
                });
            in
            rotate user.username "staff" (
              (
                userHome.launchd.agents
                |> lib.attrValues
                |> lib.filter (agent: agent.enable)
                |> map (agent: agent.config)
              )
              ++ (config.launchd.user.agents |> lib.attrValues |> map (agent: agent.serviceConfig))
            )
            ++ rotate "root" "wheel" (
              config.launchd.daemons |> lib.attrValues |> map (daemon: daemon.serviceConfig)
            );
        };
      };

      # --- [POWER] ----------------------------------------------------------------------

      power = {
        sleep = {
          display = 30;
          computer = "never";
        };
        restartAfterFreeze = true;
      };
    };
}
