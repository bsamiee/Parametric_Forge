{
  config,
  toolset,
  sshAuthorizedKeys,
  sshLoginKeys,
  lib,
  mkDerived,
  ...
}:
let
  inherit (lib) mkOption types;
  inherit (config.local.network.github) owner;
  identities = lib.importJSON ../hosts/identities.json;

  # --- [USER_SCHEMA] --------------------------------------------------------------------

  userType = types.submodule (
    { name, config, ... }:
    {
      options = {
        username = mkDerived types.str name;
        fullName = mkOption { type = types.str; };
        personalEmail = mkOption { type = types.str; };
        workEmail = mkOption { type = types.str; };
        sshClients = mkOption {
          type = types.listOf types.str;
          default = [ ];
          description = "Clients without an SSH server, such as an iPhone, whose login key `identity` records.";
        };
        sshClientKeys = mkDerived (types.listOf types.singleLineStr) (
          map (client: identities.${client}.user) config.sshClients
        );
        repositories = mkOption {
          type = types.attrsOf (
            types.submodule {
              options = {
                doppler = mkOption {
                  type = types.nullOr (
                    types.submodule {
                      options = {
                        project = mkOption { type = types.str; };
                        config = mkOption { type = types.str; };
                      };
                    }
                  );
                  default = null;
                };
                cloud = mkOption {
                  type = types.bool;
                  default = false;
                };
                owner = mkOption {
                  type = types.str;
                  default = owner;
                };
                windowsToolchain = mkOption {
                  type = types.bool;
                  default = false;
                };
                marketplace = mkOption {
                  type = types.nullOr types.str;
                  default = null;
                  description = "Claude Code plugin marketplace name served from this checkout.";
                };
                cursorPlugins = mkOption {
                  type = types.nullOr types.str;
                  default = null;
                  description = "Directory of local Grok Build plugins relative to this checkout.";
                };
                project = mkOption {
                  type = types.bool;
                  default = true;
                  description = "Agents open threads in this checkout.";
                };
              };
            }
          );
          default = { };
        };
        flakeRepository = mkOption { type = types.enum (lib.attrNames config.repositories); };
      };
    }
  );
in
{

  # --- [OPTIONS] ------------------------------------------------------------------------

  options.local.users = mkOption { type = types.attrsOf userType; };

  # --- [DEFINITIONS] --------------------------------------------------------------------

  config.local.users.bardiasamiee = {
    fullName = "Bardia Samiee";
    personalEmail = toolset.google.accounts.personal.email;
    workEmail = toolset.google.accounts.work.email;
    sshClients = [ "iphone" ];
    repositories = {
      Parametric_Forge = {
        doppler = {
          project = "parametric-forge";
          config = "dev_machine";
        };
        cloud = true;
      };
      Rasm = {
        doppler = {
          project = "rasm";
          config = "dev";
        };
        cloud = true;
        windowsToolchain = true;
        marketplace = "rasm";
        cursorPlugins = "plugins/shared";
      };
      zirbana = {
        doppler = {
          project = "zirbana";
          config = "dev";
        };
        cloud = true;
      };
      mazan-group = { };
      seventhcross = { };
      zinafzar.project = true;
      Rasm-Assets.project = false;
    };
    flakeRepository = "Parametric_Forge";
  };

  # --- [OUTPUTS] ------------------------------------------------------------------------

  config.flake.modules = {

    # --- [GENERIC]

    generic.base =
      { config, ... }:
      let
        inherit (config.local) host user;
      in
      {

        # --- [ACCOUNTS]

        users.users.${user.username} = {
          home = host.homeDir;
          openssh.authorizedKeys.keys = sshLoginKeys config.local;
        };
      };

    # --- [DARWIN]

    darwin.base =
      { config, lib, ... }:
      let
        inherit (config.local) host user;
        account = config.users.users.${user.username};
        accountRecord = lib.escapeShellArg "/Users/${account.name}";
        loginShell =
          {
            true = "/run/current-system/sw${account.shell.shellPath}";
            false = account.shell;
          }
          .${lib.boolToString (lib.types.shellPackage.check account.shell)};
      in
      {

        # --- [IDENTITY]

        system.primaryUser = user.username;

        # --- [USER_SHELL]

        users.users.${user.username}.shell = lib.mkDefault host.shell;
        environment.shells = lib.optional (account.shell != null) account.shell;
        system.activationScripts.postActivation.text =
          lib.mkIf (account.shell != null && !lib.elem account.name config.users.knownUsers)
            ''
              [[ ''${ /usr/bin/dscl . -read ${accountRecord} UserShell; } == ${lib.escapeShellArg "UserShell: ${loginShell}"} ]] ||
                /usr/bin/chsh -l /Local/Default -s ${lib.escapeShellArg loginShell} -- ${lib.escapeShellArg account.name}
            '';
      };

    # --- [NIXOS]

    nixos.base =
      { config, ... }:
      let
        inherit (config.local) host user;
      in
      {

        # --- [ACCOUNTS]

        users.users = {
          ${user.username} = {
            isNormalUser = true;
            description = user.fullName;
            shell = config.programs.zsh.package;
            extraGroups = [ config.users.groups.wheel.name ];
            linger = host.homeManager;
          };
          root = {
            openssh.authorizedKeys.keys = sshAuthorizedKeys config.local;
            hashedPasswordFile = config.local.machineSecrets.rootPassword;
          };
        };
      };
  };
}
