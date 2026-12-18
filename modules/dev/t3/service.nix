{
  config,
  lib,
  mkDerived,
  portOptions,
  pythonFor,
  ...
}:
let
  inherit (config.local.secrets) refs;

  # --- [PORTS] --------------------------------------------------------------------------

  ports =
    { config, lib, ... }:
    let
      inherit (config.local) t3;
    in
    {
      imports = [ portOptions ];

      options.local.t3 = {
        port = lib.mkOption {
          type = lib.types.port;
          default = 3773;
          description = "Loopback port of the T3 user service.";
        };
        servePorts = lib.mkOption {
          type = lib.types.nonEmptyListOf lib.types.port;
          default = [
            443
            8443
            10000
          ];
          description = "Tailscale Serve HTTPS ports in preference order.";
        };
        servePort = mkDerived (lib.types.nullOr lib.types.port) (
          lib.findFirst (port: !(config.local.ports ? ${toString port})) null t3.servePorts
        );
      };

      config.assertions = [
        {
          assertion = t3.servePort != null;
          message = "t3: listeners claim every configured Serve port (${toString t3.servePorts})";
        }
      ];
      config.local.ports.${toString t3.port} = "t3code";
    };

  # --- [SERVICE] ------------------------------------------------------------------------

  environment = local: {
    T3CODE_PORT = toString local.servicePorts.t3code;
    T3CODE_TAILSCALE_SERVE = "true";
    T3CODE_TAILSCALE_SERVE_PORT = toString local.t3.servePort;
    T3CODE_TELEMETRY_ENABLED = "false";
  };

  installer =
    pkgs: shell:
    let
      inherit (pkgs.stdenv.hostPlatform) isDarwin isLinux;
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
        [[ -x $HOME/.local/bin/t3 ]] || curl -fsSL https://t3.codes/install.sh | T3CODE_CHANNEL=nightly sh
        ${lib.optionalString isDarwin ''
          export PATH=${lib.escapeShellArg shell.session.PATH}
        ''}
        exec "$HOME/.local/bin/t3" service install
      '';
    };
in
{
  flake.modules = {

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
        variables = environment osConfig.local;
        python = lib.getExe (
          (pythonFor pkgs).withPackages (
            ps: [ ps.python-dotenv ] ++ ps.python-dotenv.optional-dependencies.cli
          )
        );
        plist = "${config.home.homeDirectory}/Library/LaunchAgents/${config.local.applications.t3Code.id}.service.plist";
      in
      {

        # --- [ENVIRONMENT]

        home.sessionVariables = { inherit (variables) T3CODE_TELEMETRY_ENABLED; };

        # --- [ACTIVATION]

        home.activation.t3Service = lib.hm.dag.entryAfter [ "t3codeSettingsActivation" ] ''
          ${lib.hm.generators.mkImpureConfigMerger {
            inherit pkgs;
            format = "json";
            empty = "{}";
            mode = "600";
            path = "${config.home.homeDirectory}/.t3/userdata/desktop-settings.json";
            jqOperation = "$dynamic * $static";
            staticSettings = (pkgs.formats.json { }).generate "t3-desktop-settings.json" {
              localEnvironmentEnabled = false;
            };
          }}
          ${lib.concatMapAttrsStringSep "\n" (
            name: value:
            ''run --quiet ${python} -m dotenv -f "$HOME/.t3/service.env" -q never set ${
              lib.escapeShellArgs [
                name
                value
              ]
            }''
          ) variables}
          [[ ! -s ${lib.escapeShellArg config.local.secrets.serviceAccount} ]] ||
            run --quiet ${python} -m dotenv -f "$HOME/.t3/service.env" -q never set OP_SERVICE_ACCOUNT_TOKEN "$(<${lib.escapeShellArg config.local.secrets.serviceAccount})"
          [[ -f ${lib.escapeShellArg plist} ]] ||
            run ${lib.getExe (installer pkgs config.local.shell)}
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
      in
      {
        imports = [ ports ];

        # --- [SECRETS]

        services.onepassword-secrets = {
          secrets.opServiceAccountToken.reference = refs.OP_SERVICE_ACCOUNT_TOKEN.ref;
          templates.t3code = {
            path = "${config.local.machineSecrets.dir}/t3code.env";
            content = "OP_SERVICE_ACCOUNT_TOKEN=${opnix.placeholder.opServiceAccountToken}\n";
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
          slices = {
            user.sliceConfig.MemoryLow = "2G";
            user- = {
              overrideStrategy = "asDropin";
              sliceConfig.MemoryLow = "2G";
            };
          };
          services."user@".serviceConfig = {
            MemoryLow = "2G";
            OOMScoreAdjust = -900;
          };
          user = {
            settings.Manager.DefaultOOMScoreAdjust = 200;
            slices.app.sliceConfig.MemoryLow = "1536M";
            units."init.scope" = {
              overrideStrategy = "asDropin";
              text = ''
                [Scope]
                MemoryLow=256M
              '';
            };
          };
        };

        # --- [USER_SERVICES]

        systemd.user.services.t3code = {
          overrideStrategy = "asDropin";
          enableDefaultPath = false;
          serviceConfig = {
            OOMScoreAdjust = -900;
            ManagedOOMPreference = "avoid";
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
            ConditionPathExists = "!%h/.config/systemd/user/t3code.service";
          };
          Service = {
            Type = "oneshot";
            ExecStart = lib.getExe (installer pkgs config.local.shell);
            Restart = "on-failure";
            RestartSec = 30;
          };
          Install.WantedBy = [ "default.target" ];
        };
      };
  };
}
