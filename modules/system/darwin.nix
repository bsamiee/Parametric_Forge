{
  flake.modules.darwin.base =
    {
      config,
      lib,
      ...
    }:
    let
      inherit (config.local) host user;
      inherit (config.home-manager.users.${user.username}) xdg;
      stampDir = "${xdg.stateHome}/activation";
      sysctl = {
        "kern.maxvnodes" = 1048576;
        "kern.ipc.somaxconn" = 2048;
      };
      maxfiles = {
        soft = 65536;
        hard = 245760;
      };
      # Stamp-gate slow nix-darwin activation blocks (140 dscl/id spawns for users, unconditional rsync for applications/fonts)
      wrapDarwinStamp =
        name: sigExpr: text:
        let
          stampFile = lib.escapeShellArg "${stampDir}/darwin-${name}.stamp";
        in
        ''
          _d_stamp=${stampFile}
          _d_sig="${sigExpr}"
          if [[ -n ''${REDEPLOY_FORCE-} || ! -f $_d_stamp || $(<"$_d_stamp") != "$_d_sig" ]]; then
            ${text}
            _d_sig="${sigExpr}"
            /usr/bin/sudo -u ${lib.escapeShellArg user.username} /bin/sh -c 'mkdir -p "''${1%/*}" && printf %s "$2" >"$1"' _ "$_d_stamp" "$_d_sig"
          fi
        '';
    in
    {

      # --- [ACTIVATION_STAMPS] ----------------------------------------------------------

      options.system.activationScripts = lib.mkOption {
        apply =
          scripts:
          scripts
          // {
            applications = scripts.applications // {
              text = wrapDarwinStamp "applications" ''
                ''${| _darwin_dir_links "$systemConfig/Applications"; }:''${| _darwin_stat '/Applications/Nix Apps'; }'' scripts.applications.text;
            };
            fonts = scripts.fonts // {
              text = wrapDarwinStamp "fonts" ''
                ''${| _darwin_dir_links "$systemConfig/Library/Fonts/Nix Fonts"; }:''${| _darwin_stat '/Library/Fonts/Nix Fonts'; }'' scripts.fonts.text;
            };
            users = scripts.users // {
              text = wrapDarwinStamp "users" ''
                ${builtins.hashString "sha256" scripts.users.text}:''${ /usr/bin/id -u _nixbld1 2>/dev/null || :; }'' scripts.users.text;
            };
          };
      };

      # --- [SYSTEM] ---------------------------------------------------------------------

      config.system.activationScripts.preActivation.text = lib.mkBefore ''
        enable stat 2>/dev/null || :
        _darwin_stat() {
          local -A _st=()
          if stat -A _st "$1" 2>/dev/null; then
            REPLY="''${_st[device]}:''${_st[inode]}:''${_st[mtime]}:''${_st[size]}"
          else
            REPLY=missing
          fi
        }
        _darwin_dir_links() {
          local _dir=$1 _p _out=""
          local -A _st=()
          shopt -s nullglob
          for _p in "$_dir"/*; do
            if stat -L -A _st "$_p" 2>/dev/null; then
              _out+="''${_p##*/}=>''${_st[link]:-''${_st[inode]}}"$'\n'
            fi
          done
          shopt -u nullglob
          REPLY=$_out
        }
      '';

      config.documentation.enable = false;
      config.programs.info.enable = false;
      config.system.tools = {
        darwin-uninstaller.enable = false;
        darwin-option.enable = false;
      };
      config.system.defaults.SoftwareUpdate.AutomaticallyInstallMacOSUpdates = false;

      # --- [POWER] ----------------------------------------------------------------------

      config.power = {
        sleep = {
          display = 30;
          computer = "never";
        };
        restartAfterFreeze = true;
      };
      config.system.activationScripts.postActivation.text = ''
        [[ ''${ /usr/bin/pmset -g cap; } != *highpowermode* ]] || /usr/bin/pmset -c powermode 2
        # Reap orphaned org.nixos.* LaunchDaemons that vanished from an earlier generation (nix-darwin only diffs the previous generation)
        for _plist in /Library/LaunchDaemons/org.nixos.*.plist; do
          [[ -e $_plist ]] || continue
          _name=''${_plist##*/}
          [[ -e "/run/current-system/Library/LaunchDaemons/$_name" ]] && continue
          /bin/launchctl bootout "system/''${_name%.plist}" 2>/dev/null || :
          rm -f -- "$_plist"
        done
      '';

      # --- [LOG_ROTATION] ---------------------------------------------------------------

      config.system.newsyslog = {
        enable = true;
        files.launchd =
          let
            rotation = {
              count = 3;
              size = "1024";
              flags = [
                "N"
                "Z"
              ];
            };
          in
          lib.optional host.homeManager (
            rotation
            // {
              logfilename = "${host.logDir}/launchd/*.log";
              owner = user.username;
              group = "staff";
              mode = "640";
              flags = [ "G" ] ++ rotation.flags;
            }
          )
          ++ (
            config.launchd.daemons
            |> lib.attrValues
            |> lib.concatMap (d: [
              (d.serviceConfig.StandardOutPath or null)
              (d.serviceConfig.StandardErrorPath or null)
            ])
            |> lib.remove null
            |> lib.unique
            |> map (logfilename: rotation // { inherit logfilename; })
          );
      };

      # --- [LAUNCHD] --------------------------------------------------------------------

      config.launchd.daemons.sysctl-tuning.serviceConfig = {
        ProgramArguments = [
          "/bin/sh"
          "-c"
          ''
            /usr/sbin/sysctl -w ${
              sysctl |> lib.mapAttrsToList (k: v: "${k}=${toString v}") |> lib.escapeShellArgs
            }
            /bin/launchctl limit maxfiles ${toString maxfiles.soft} ${toString maxfiles.hard}
          ''
        ];
        RunAtLoad = true;
        StandardErrorPath = "/var/log/sysctl-tuning.log";
      };
    };

  # Keep darwin activation stamps across Home Manager's pruneActivationStamps pass
  flake.modules.homeManager.darwin.local.activationStamps = {
    darwin-applications = { };
    darwin-fonts = { };
    darwin-users = { };
  };
}
