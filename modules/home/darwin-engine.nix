{ config, ... }:
let
  inherit (config.local) org;
in
{
  flake.modules.homeManager = {
    core =
      { config, lib, ... }:
      {
        _module.args.withStamp =
          {
            name,
            sig,
            body,
          }:
          let
            stamp = lib.escapeShellArg "${config.xdg.stateHome}/${name}.stamp";
          in
          ''
            _sig=''${ ${sig}; }
            _prev=""
            [[ ! -f ${stamp} ]] || IFS= read -r _prev <${stamp} || true
            if [[ $_prev != "$_sig" ]]; then
              _stamp_write=1
              ${body}
              if (( _stamp_write )) && [[ ! -v DRY_RUN ]]; then
                mkdir -p ${lib.escapeShellArg config.xdg.stateHome}
                printf '%s\n' "''${ ${sig}; }" >${stamp}
              fi
            fi
          '';
      };

    darwin =
      {
        config,
        lib,
        osConfig,
        pkgs,
        withStamp,
        ...
      }:
      let
        inherit (osConfig.local) env;
        inherit (config.local) secrets;
        home = config.home.homeDirectory;
        preferences = "${home}/Library/Preferences";
        python315 = lib.getExe pkgs.python315;

        # --- [DEFAULTS_ENGINE]
        readers = {
          "com.apple.dock" = [
            "/usr/bin/killall"
            "Dock"
          ];
          "com.apple.finder" = [
            "/usr/bin/killall"
            "Finder"
          ];
          "com.apple.controlcenter" = [
            "/usr/bin/killall"
            "ControlCenter"
          ];
          "com.apple.screencapture" = [
            "/usr/bin/killall"
            "SystemUIServer"
          ];
          pbs = [
            "/System/Library/CoreServices/pbs"
            "-update"
          ];
        };
        cleanDefaults =
          settings:
          settings
          |> lib.mapAttrs (_: lib.filterAttrs (_: v: v != null))
          |> lib.filterAttrs (_: attrs: attrs != { });
        mkDefaultsEntries =
          currentHost: settings:
          cleanDefaults settings
          |> lib.mapAttrsToList (
            domain: attrs: {
              inherit domain currentHost;
              plist =
                attrs
                |> lib.generators.toPlist { escape = true; }
                |> pkgs.writeText "${domain}.plist"
                |> toString;
            }
          );
        defaultsEntries =
          mkDefaultsEntries false config.targets.darwin.defaults
          ++ mkDefaultsEntries true config.targets.darwin.currentHostDefaults;
        defaultsManifestJson = builtins.toJSON {
          entries = defaultsEntries;
          inherit readers;
        };
        defaultsManifest = pkgs.writeText "darwin-defaults-manifest.json" defaultsManifestJson;
        defaultsManifestHash = builtins.hashString "sha256" defaultsManifestJson;
        defaultsStatPaths =
          cleanDefaults config.targets.darwin.defaults
          |> lib.attrNames
          |> lib.concatMap (
            domain:
            if lib.hasPrefix "/" domain then
              [ (if lib.hasSuffix ".plist" domain then domain else "${domain}.plist") ]
            else if domain == "NSGlobalDomain" || domain == "-g" then
              [ "${preferences}/.GlobalPreferences.plist" ]
            else
              [
                "${preferences}/${domain}.plist"
                "${home}/Library/Containers/${domain}/Data/Library/Preferences/${domain}.plist"
              ]
          )
          |> lib.unique;
        currentHostStatGlobs =
          cleanDefaults config.targets.darwin.currentHostDefaults
          |> lib.attrNames
          |> lib.concatMap (
            domain:
            let
              base = if domain == "NSGlobalDomain" || domain == "-g" then ".GlobalPreferences" else domain;
            in
            [
              "${lib.escapeShellArg "${preferences}/ByHost/${base}"}.*.plist"
              "${lib.escapeShellArg "${home}/Library/Containers/${domain}/Data/Library/Preferences/ByHost/${base}"}.*.plist"
            ]
          );

        # --- [COPY_APPS]
        copiedApps = pkgs.buildEnv {
          name = "home-manager-applications";
          paths = config.home.packages;
          pathsToLink = [ "/Applications" ];
        };
        copyAppsDir = "${home}/${config.targets.darwin.copyApps.directory}";

        # --- [SCREEN_CAPTURE_HINTS]
        screenCaptureHintsScript = pkgs.writeText "screen-capture-hints.py" ''
          """Extends macOS screen-capture privacy hint dates to avoid recurring prompts."""

          import datetime
          import os
          from pathlib import Path
          import plistlib
          import sys

          _TARGET = datetime.datetime(4000, 1, 1, 0, 0, 0, tzinfo=datetime.UTC)
          _KEYS = ("kScreenCapturePrivacyHintDate", "kScreenCaptureApprovalLastAlerted")


          def main() -> int:
              """Updates stale screen-capture approval timestamps and exits 10 when modified."""
              path = Path(sys.argv[1])
              dry_run = len(sys.argv) > 2 and sys.argv[2] == "--dry-run"
              raw = path.read_bytes()
              fmt = plistlib.FMT_BINARY if raw.startswith(b"bplist") else plistlib.FMT_XML
              data: object = plistlib.loads(raw, aware_datetime=True)
              changed = False
              if isinstance(data, dict):
                  for entry in data.values():
                      if isinstance(entry, dict):
                          for key in _KEYS:
                              if entry.get(key) != _TARGET:
                                  entry[key] = _TARGET
                                  changed = True
              if changed and not dry_run:
                  tmp = path.with_name(f"{path.name}.tmp.{os.getpid()}")
                  tmp.write_bytes(plistlib.dumps(data, fmt=fmt, aware_datetime=True))
                  tmp.replace(path)
              return 10 if changed else 0


          if __name__ == "__main__":
              raise SystemExit(main())
        '';

        # --- [GUI_ENV]
        expandUser = builtins.replaceStrings [ "$USER" ] [ config.home.username ];
        formatOsEnv =
          v: expandUser (if builtins.isList v then lib.concatStringsSep ":" (map toString v) else toString v);
        osEnv = lib.mapAttrs (_: formatOsEnv) osConfig.environment.variables;
        hmGuiVars = [
          "RIPGREP_CONFIG_PATH"
          "EZA_CONFIG_DIR"
          "COMMA_PICKER"
          "JQ_COLORS"
          "AWS_CONFIG_FILE"
          "AWS_SHARED_CREDENTIALS_FILE"
        ];
        hmGuiEnv =
          hmGuiVars
          |> lib.filter (name: config.home.sessionVariables ? ${name})
          |> lib.flip lib.genAttrs (name: toString config.home.sessionVariables.${name});
        nixProfiles =
          osConfig.environment.profiles
          |> lib.reverseList
          |> map expandUser
          |> lib.concatStringsSep " ";
        guiEnvRows =
          osEnv
          // hmGuiEnv
          // {
            PATH = lib.concatStringsSep ":" env.pathEntries;
          }
          // lib.optionalAttrs (env.sshAgentSocketRel != null) {
            SSH_AUTH_SOCK = "${home}/${env.sshAgentSocketRel}";
          }
          // lib.optionalAttrs (nixProfiles != "") { NIX_PROFILES = nixProfiles; };
        guiEnv = pkgs.writeShellApplication {
          name = "gui-env";
          excludeShellChecks = [ "SC1091" ];
          text = ''
            shopt -s nullglob
            ledger=${lib.escapeShellArg "${config.xdg.stateHome}/gui-setenv/gui-env"}
            unset ${lib.escapeShellArgs secrets.cacheNames}
            [[ ! -f ${lib.escapeShellArg secrets.sessionCache} ]] || . ${lib.escapeShellArg secrets.sessionCache}

            declare -A desired=(${
              guiEnvRows
              |> lib.mapAttrsToList (name: value: "[${lib.escapeShellArg name}]=${lib.escapeShellArg value}")
              |> lib.concatStringsSep " "
            })
            for k in ${lib.escapeShellArgs secrets.cacheNames}; do
              desired["$k"]="''${!k:-}"
            done

            pairs=()
            cleared=()
            for k in "''${!desired[@]}"; do
              case "''${desired[$k]}" in
                "") cleared+=("$k") ;;
                *) pairs+=("$k" "''${desired[$k]}") ;;
              esac
            done
            if [[ -f $ledger ]]; then
              mapfile -t prev <"$ledger"
              for k in "''${prev[@]}"; do
                [[ -n $k ]] || continue
                [[ -v desired[$k] ]] || cleared+=("$k")
              done
            fi
            (( ''${#pairs[@]} == 0 )) || /bin/launchctl setenv "''${pairs[@]}"
            (( ''${#cleared[@]} == 0 )) || /bin/launchctl unsetenv "''${cleared[@]}"
            /bin/mkdir -p "''${ledger%/*}"
            printf '%s\n' "''${!desired[@]}" >"$ledger"

            for plist in ${lib.escapeShellArg "${home}/Library/LaunchAgents"}/*.plist; do
              label=''${ /usr/bin/plutil -extract Label raw "$plist"; } || continue
              [[ $label != "''${XPC_SERVICE_NAME:-}" ]] || continue
              job=''${ /bin/launchctl print "gui/$UID/$label" 2>/dev/null; } || continue
              [[ $job =~ $'\n'[[:space:]]*pid\ =\ ([0-9]+) ]] || continue
              process=''${ /bin/ps -E -ww -o command= -p "''${BASH_REMATCH[1]}"; } || continue
              [[ $process == *"="* && $process != *" XDG_CONFIG_HOME="* ]] || continue
              echo "restarting $label: it started before the GUI environment" >&2
              /bin/launchctl kickstart -k "gui/$UID/$label" || echo "gui-env: kickstart of $label failed" >&2
            done
          '';
        };
      in
      {
        targets.darwin.copyApps.enableChecks = false;

        home.activation = {
          setDarwinDefaults = lib.mkIf (defaultsEntries != [ ]) (
            lib.mkForce (
              lib.hm.dag.entryAfter [ "writeBoundary" ] ''
                (
                  shopt -s nullglob
                  defaults_sig() {
                    local -a existing=()
                    local p s
                    for p in ${lib.escapeShellArgs defaultsStatPaths}${
                      lib.optionalString (currentHostStatGlobs != [ ]) (
                        " " + lib.concatStringsSep " " currentHostStatGlobs
                      )
                    }; do
                      if [[ -e $p ]]; then existing+=("$p"); fi
                    done
                    printf '%s' ${lib.escapeShellArg defaultsManifestHash}
                    if (( ''${#existing[@]} )); then
                      s=''${ /usr/bin/stat -f '%N:%m:%i:%z' "''${existing[@]}"; }
                      printf '|%s' "''${s//$'\n'/|}"
                    fi
                  }
                  ${withStamp {
                    name = "darwin-defaults";
                    sig = "defaults_sig";
                    body = ''
                      verboseEcho "Configuring macOS user defaults"
                      _args=(${lib.escapeShellArg "${defaultsManifest}"})
                      if [[ -v DRY_RUN ]]; then _args+=(--dry-run); fi
                      ${python315} ${./_apply-darwin-defaults.py} "''${_args[@]}"
                    '';
                  }}
                )
              ''
            )
          );

          copyApps = lib.mkIf config.targets.darwin.copyApps.enable (
            lib.mkForce (
              lib.hm.dag.entryAfter [ "installPackages" "linkGeneration" ] ''
                (
                  shopt -s nullglob
                  target_folder=${lib.escapeShellArg copyAppsDir}
                  copy_apps_sig() {
                    local -a src=() dst=()
                    local p resolved s
                    printf 'dir:%s' "$target_folder"
                    if [[ -d ${lib.escapeShellArg "${copiedApps}/Applications"} ]]; then
                      for p in ${lib.escapeShellArg "${copiedApps}/Applications"}/*.app; do
                        resolved=''${ /bin/realpath "$p"; }
                        src+=("''${p##*/}=$resolved")
                      done
                    fi
                    (( ''${#src[@]} == 0 )) || printf '|src:%s' "''${src[@]}"
                    if [[ -d $target_folder && ! -L $target_folder ]]; then
                      dst+=("$target_folder")
                      for p in "$target_folder"/*.app "$target_folder"/*.app/Contents "$target_folder"/*.app/Contents/Info.plist; do
                        if [[ -e $p ]]; then dst+=("$p"); fi
                      done
                      s=''${ /usr/bin/stat -f '%N:%m:%i:%z' "''${dst[@]}"; }
                      printf '|dst:%s' "''${s//$'\n'/|}"
                    else
                      printf '|dst:missing'
                    fi
                  }
                  ${withStamp {
                    name = "copy-apps";
                    sig = "copy_apps_sig";
                    body = ''
                      echo "setting up ~/${config.targets.darwin.copyApps.directory}..." >&2
                      run mkdir -p "$target_folder"
                      rsync_flags=(
                        --recursive
                        --checksum
                        --perms
                        --links
                        --copy-unsafe-links
                        --specials
                        --delete
                        --chmod=+w
                      )
                      run ${lib.getExe pkgs.rsync} "''${rsync_flags[@]}" ${copiedApps}/Applications/ "$target_folder"
                    '';
                  }}
                )
              ''
            )
          );

          screenCaptureHints = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
            approvals="$HOME/Library/Group Containers/group.com.apple.replayd/ScreenCaptureApprovals.plist"
            if [[ -f $approvals ]]; then
              ${withStamp {
                name = "screen-capture-hints";
                sig = ''/usr/bin/stat -f '%m:%i' "$approvals"'';
                body = ''
                  hints_rc=0
                  _hints_args=("$approvals")
                  if [[ -v DRY_RUN ]]; then _hints_args+=(--dry-run); fi
                  ${python315} ${screenCaptureHintsScript} "''${_hints_args[@]}" || hints_rc=$?
                  case "$hints_rc" in
                    0) ;;
                    10) ! /usr/bin/pgrep -qx replayd || run /usr/bin/killall -9 replayd ;;
                    *) exit "$hints_rc" ;;
                  esac
                '';
              }}
            fi
          '';
        };

        # --- [GUI_ENV_AGENT]
        launchd.agents.gui-env = {
          enable = true;
          config = {
            Label = "${org.reverseDns}.gui-env";
            ProgramArguments = [ (lib.getExe guiEnv) ];
            ProcessType = "Background";
            RunAtLoad = true;
            StandardOutPath = "${home}/Library/Logs/gui-env.log";
            StandardErrorPath = "${home}/Library/Logs/gui-env.log";
          };
        };
      };
  };
}
