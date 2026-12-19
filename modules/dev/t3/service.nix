{
  config,
  lib,
  mkDerived,
  portOptions,
  ...
}:
let
  inherit (config.local.secrets) refs tokenNames;
  inherit (config.local.t3) channel;

  # --- [PORTS] --------------------------------------------------------------------------

  ports =
    { config, lib, ... }:
    let
      inherit (config.local) t3;
    in
    {
      imports = [ portOptions ];

      options.local.t3.port = lib.mkOption {
        type = lib.types.port;
        default = 3773;
        description = "Loopback port of the T3 user service.";
      };

      config.local.ports.${toString t3.port} = "t3code";
    };

  # --- [PATHS] --------------------------------------------------------------------------

  paths =
    { config, pkgs, ... }:
    let
      inherit (config.local) t3;
      json5 = pkgs.python3Packages.toPythonApplication pkgs.python3Packages.json5;
    in
    {
      options.local.t3 = {
        home = mkDerived lib.types.str "${config.home.homeDirectory}/.t3";
        envFile = mkDerived lib.types.str "${t3.home}/service.env";
        userData = mkDerived lib.types.str "${t3.home}/userdata";
        cli = mkDerived lib.types.str "${config.xdg.binHome}/t3";
        reader = mkDerived lib.types.str "${lib.getExe json5} --as-json";
      };
    };

  # --- [SERVICE] ------------------------------------------------------------------------

  environment = local: {
    T3CODE_PORT = toString local.servicePorts.t3code;
    T3CODE_TAILSCALE_SERVE = "true";
    T3CODE_TELEMETRY_ENABLED = "false";
  };

  installer =
    pkgs: hm:
    let
      inherit (pkgs.stdenv.hostPlatform) isDarwin isLinux;
      inherit (hm.local) shell t3;
    in
    pkgs.writeShellApplication {
      name = "t3-install";
      runtimeInputs = [
        pkgs.bash
        pkgs.coreutils
        pkgs.curl
        pkgs.gnugrep
        pkgs.gnused
        pkgs.gnutar
        pkgs.gzip
      ]
      ++ lib.optional isLinux pkgs.systemd;
      text = ''
        [[ -x ${lib.escapeShellArg t3.cli} ]] || curl -fsSL https://t3.codes/install.sh | env ${
          lib.escapeShellArgs (
            lib.mapAttrsToList (name: value: "${name}=${value}") (
              {
                T3CODE_INSTALL_BIN_DIR = dirOf t3.cli;
              }
              // lib.optionalAttrs (channel != null) { T3CODE_CHANNEL = channel; }
            )
          )
        } sh
        ${lib.optionalString isDarwin ''
          export PATH=${lib.escapeShellArg shell.session.PATH}
        ''}
        exec ${lib.escapeShellArg t3.cli} service install
      '';
    };
in
{

  # --- [OPTIONS] ------------------------------------------------------------------------

  options.local.t3.channel = lib.mkOption {
    type = lib.types.nullOr (
      lib.types.enum [
        "nightly"
        "preview"
      ]
    );
    default = "nightly";
    description = "T3 Code release train for the app, the CLI installer, and the service; null follows stable.";
  };

  # --- [OUTPUTS] ------------------------------------------------------------------------

  config.flake.modules = {

    # --- [HOME_MANAGER]

    homeManager.base = paths;

    # --- [DARWIN] -----------------------------------------------------------------------

    darwin.base = ports;

    homeManager.darwin =
      {
        config,
        lib,
        osConfig,
        pkgs,
        ...
      }:
      let
        inherit (config.local) t3;
        variables = environment osConfig.local;
        plist = "${config.home.homeDirectory}/Library/LaunchAgents/${config.local.applications.t3Code.id}.service.plist";
        servicePath = lib.escapeShellArg config.local.shell.session.PATH;
        sync = pkgs.writeShellApplication rec {
          name = "t3-service-sync";
          runtimeInputs = [
            pkgs.coreutils
            pkgs.diffutils
            pkgs.gnused
          ];
          text = ''
            shopt -s inherit_errexit
            env_file=${lib.escapeShellArg t3.envFile}
            session_env=${lib.escapeShellArg config.local.secrets.sessionEnv}
            secrets=''${ [[ ! -s $session_env ]] || echo ${lib.escapeShellArg (lib.concatStringsSep "|" tokenNames)}; }
            mkdir -p -- ${lib.escapeShellArg t3.home}
            tmp=''${ mktemp "$env_file.XXXXXX"; }
            trap 'rm -f -- "$tmp"' EXIT
            {
              [[ ! -f $env_file ]] || sed -E \
                -e ${lib.escapeShellArg "/^# ${name}$/,$d"} \
                -e "/^(${lib.concatStringsSep "|" (lib.attrNames variables)}''${secrets:+|$secrets})=/d" \
                -- "$env_file"
              printf '%s\n' ${lib.escapeShellArg "# ${name}"}
              printf %s ${lib.escapeShellArg (lib.generators.toKeyValue { } variables)}
              [[ ! -s $session_env ]] || cat -- "$session_env"
            } >"$tmp"
            recorded=''${ [[ ! -f ${lib.escapeShellArg plist} ]] || /usr/bin/plutil -extract EnvironmentVariables.PATH raw -o - ${lib.escapeShellArg plist}; }
            case $recorded in
              ${servicePath} | ${servicePath}:*)
                cmp -s -- "$tmp" "$env_file" || {
                  mv -fT -- "$tmp" "$env_file"
                  exec ${lib.escapeShellArg t3.cli} service restart
                }
                ;;
              *)
                mv -fT -- "$tmp" "$env_file"
                exec ${lib.getExe (installer pkgs config)}
                ;;
            esac
          '';
        };
      in
      {

        # --- [ENVIRONMENT]

        home.sessionVariables = { inherit (variables) T3CODE_TELEMETRY_ENABLED; };

        # --- [SECRETS]

        local.secrets.onSessionChange = [ (lib.getExe sync) ];

        # --- [ACTIVATION]

        home.activation.t3Service =
          lib.hm.dag.entryAfter
            [
              "t3codeSettingsActivation"
              "injectSecretsFromVault"
            ]
            ''
              ${lib.hm.generators.mkImpureConfigMerger {
                inherit pkgs;
                format = "json";
                empty = "{}";
                mode = "600";
                path = "${t3.userData}/desktop-settings.json";
                jqOperation = "$dynamic * $static";
                reader = t3.reader;
                staticSettings = (pkgs.formats.json { }).generate "t3-desktop-settings.json" {
                  localEnvironmentEnabled = false;
                };
              }}
              run ${lib.getExe sync}
            '';
      };

    # --- [NIXOS] ------------------------------------------------------------------------

    nixos.role-agent-host =
      {
        config,
        lib,
        pkgs,
        ...
      }:
      let
        opnix = config.services.onepassword-secrets;
        inherit (config.users.users.${config.local.user.username}) uid;
        instance = lib.optionalString (uid != null) (toString uid);
        shielded = -900;
        session.MemoryLow = "2G";
        remote = {
          MemoryLow = "256M";
          OOMScoreAdjust = shielded;
        };
        protection = {
          slices = {
            user = session;
            system.MemoryLow = "512M";
          };
          services =
            lib.optionalAttrs config.services.tailscale.enable { tailscaled = remote; }
            // lib.optionalAttrs config.services.openssh.enable { sshd = remote; };
          instances = {
            slices."user-${instance}" = session;
            services."user@${instance}" = session // {
              OOMScoreAdjust = shielded;
            };
          };
          user = {
            manager.DefaultOOMScoreAdjust = 200;
            slices.app.MemoryLow = "1536M";
            scopes.init.MemoryLow = "256M";
            services.t3code.OOMScoreAdjust = shielded;
          };
        };
      in
      {
        imports = [ ports ];

        # --- [SECRETS]

        services.onepassword-secrets = {
          secrets = lib.genAttrs' tokenNames (
            name: lib.nameValuePair (lib.toCamelCase name) { reference = refs.${name}.ref; }
          );
          templates.t3code = {
            path = "${config.local.machineSecrets.dir}/t3code.env";
            content = lib.concatMapStrings (
              name: "${name}=\"${opnix.placeholder.${lib.toCamelCase name}}\"\n"
            ) tokenNames;
            owner = config.local.user.username;
          };
        };

        # --- [BROWSER]

        programs.nix-ld.libraries = [
          pkgs.alsa-lib
          pkgs.at-spi2-core
          pkgs.cairo
          pkgs.cups
          pkgs.dbus
          pkgs.expat
          pkgs.fontconfig
          pkgs.freetype
          pkgs.gdk-pixbuf
          pkgs.glib
          pkgs.gtk3
          pkgs.libdrm
          pkgs.libgbm
          pkgs.libx11
          pkgs.libxcb
          pkgs.libxcomposite
          pkgs.libxcursor
          pkgs.libxdamage
          pkgs.libxext
          pkgs.libxfixes
          pkgs.libxi
          pkgs.libxkbcommon
          pkgs.libxrandr
          pkgs.libxrender
          pkgs.nspr
          pkgs.nss
          pkgs.pango
        ];
        environment.variables.PLAYWRIGHT_SKIP_VALIDATE_HOST_REQUIREMENTS = "1";
        fonts = {
          fontconfig.enable = true;
          enableDefaultPackages = true;
        };

        # --- [MEMORY]

        systemd = {
          slices =
            lib.mapAttrs (_: sliceConfig: { inherit sliceConfig; }) protection.slices
            // lib.mapAttrs (_: sliceConfig: {
              overrideStrategy = "asDropin";
              inherit sliceConfig;
            }) protection.instances.slices;
          services =
            lib.mapAttrs (_: serviceConfig: { inherit serviceConfig; }) protection.services
            // lib.mapAttrs (_: serviceConfig: {
              overrideStrategy = "asDropin";
              inherit serviceConfig;
            }) protection.instances.services;
          user = {
            settings.Manager = protection.user.manager;
            slices = lib.mapAttrs (_: sliceConfig: { inherit sliceConfig; }) protection.user.slices;
            units = lib.mapAttrs' (
              name: settings:
              lib.nameValuePair "${name}.scope" {
                overrideStrategy = "asDropin";
                text = lib.generators.toINI { } { Scope = settings; };
              }
            ) protection.user.scopes;
          };
        };

        # --- [USER_SERVICES]

        systemd.user.services.t3code = {
          overrideStrategy = "asDropin";
          enableDefaultPath = false;
          serviceConfig = protection.user.services.t3code // {
            EnvironmentFile = "-${opnix.templatePaths.t3code}";
          };
          environment =
            lib.mapAttrs (_: _: null) config.systemd.globalEnvironment // environment config.local;
        };
      };

    homeManager.role-agent-host =
      {
        config,
        lib,
        pkgs,
        ...
      }:
      {
        systemd.user.services.t3-install = {
          Unit = {
            Description = "T3 Code runtime and user service";
            ConditionPathExists = "!${config.xdg.configHome}/systemd/user/t3code.service";
          };
          Service = {
            Type = "oneshot";
            ExecStart = lib.getExe (installer pkgs config);
            Restart = "on-failure";
            RestartSec = 30;
          };
          Install.WantedBy = [ "default.target" ];
        };
      };
  };
}
