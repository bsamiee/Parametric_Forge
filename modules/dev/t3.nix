{
  agentVariables,
  config,
  lib,
  mkDerived,
  projectRoots,
  secretName,
  setupCheckout,
  site,
  toolset,
  ...
}:
let
  inherit (config.local) cliproxyapi hosts secrets;
  inherit (site.t3) service;

  # --- [PROVIDERS] ----------------------------------------------------------------------

  instances =
    host:
    site.t3.instances
    // lib.optionalAttrs host.homeManager {
      ${config.local.colab.instance.id} = removeAttrs config.local.colab.instance [ "id" ];
      ${config.local.venice.instance.id} = removeAttrs config.local.venice.instance [ "id" ];
    }
    // lib.mapAttrs' (
      account: row:
      lib.nameValuePair "${site.t3.googleDriver}_${account}" {
        inherit (row) displayName;
        driver = site.t3.googleDriver;
      }
    ) (lib.filterAttrs (_: row: row ? displayName) toolset.google.accounts);

  # --- [POLICY] -------------------------------------------------------------------------

  policyFor =
    user: settings: limits:
    {
      inherit settings;
      inherit (site.t3) schemaVersion;
      organization = user.flakeRepository;
      supportUrl = "https://github.com/${
        user.repositories.${user.flakeRepository}.owner
      }/${user.flakeRepository}";
    }
    // lib.optionalAttrs (limits != { }) { inherit limits; };

  settingsFor =
    host: navgan:
    let
      settings = locked: lib.mapAttrs (_: value: { inherit value locked; });
      supported = {
        darwin = host.class == "darwin";
        workstation = lib.elem host.class [
          "darwin"
          "windows"
        ];
      };
    in
    settings true (
      site.t3.locked
      // {
        addProjectBaseDirectory = host.devRoot;
        worktreesDirectory = "${host.devRoot}/${site.t3.worktrees}";
        worktreeCleanup = null;
        defaultProjectScripts = [
          (
            site.t3.setup
            // {
              command = setupCheckout {
                inherit navgan;
                flakenv = host.homeManager;
                windows = host.class == "windows";
              };
            }
          )
        ]
        ++ lib.optional (host.sandboxes != null) {
          id = "release";
          name = "Release sandbox";
          command = "${navgan} release";
          icon = "configure";
          runOnWorktreeCreate = false;
          runOnSettle = true;
        };
      }
      // lib.mapAttrs' (
        name: instance: lib.nameValuePair "providerInstances.${name}" (instance // site.t3.provider)
      ) (lib.recursiveUpdate (instances host) (cliproxyapi.providers host))
    )
    // settings false (
      site.t3.defaults
      // {
        environmentName = host.name;
        disabledAgentMcpServers =
          site.agents.mcp.requires
          |> lib.filterAttrs (capability: _: !supported.${capability})
          |> lib.attrValues
          |> lib.concatLists
          |> map (server: "plugin:${server}");
        deviceHosts =
          lib.attrValues hosts
          |> lib.filter (peer: peer.class == "darwin" && peer.name != host.name)
          |> map (
            peer:
            site.t3.device
            // {
              id = peer.name;
              label = peer.name;
              target = peer.name;
            }
          );
      }
    );
in
{
  _module.args.t3.policy = host: user: policyFor user (settingsFor host null) { };

  flake.modules = {

    # --- [GENERIC] ----------------------------------------------------------------------

    generic.base =
      { config, pkgs, ... }:
      let
        inherit (config.local) host user;
        json = pkgs.formats.json { };
        cfg = config.local.t3;
      in
      {

        # --- [OPTIONS]

        options.local.t3 = {
          settings = lib.mkOption {
            type = lib.types.attrsOf (
              lib.types.submodule {
                options = {
                  value = lib.mkOption { type = json.type; };
                  locked = lib.mkOption {
                    type = lib.types.bool;
                    default = false;
                  };
                };
              }
            );
            default = { };
            description = "Server settings of the managed policy by dot path, as `t3 policy settings` lists them.";
          };
          limits = lib.mkOption {
            inherit (json) type;
            default = { };
            description = "Limits of the managed policy.";
          };
          policy = mkDerived lib.types.path (
            json.generate "policy.json" (policyFor user cfg.settings cfg.limits)
          );
        };

        # --- [DEFINITIONS]

        config.local.t3.settings = settingsFor host pkgs.local.navgan.systemExecutable;
      };

    # --- [NIXOS] ------------------------------------------------------------------------

    nixos.base =
      { config, ... }:
      {
        environment.etc."t3code/policy.json" = lib.mkIf config.local.host.homeManager {
          source = config.local.t3.policy;
        };
      };

    # --- [DARWIN] -----------------------------------------------------------------------

    darwin.base =
      { config, pkgs, ... }:
      {
        system.activationScripts.postActivation.text = ''
          ${lib.getExe' pkgs.coreutils "install"} -D -m 0644 ${config.local.t3.policy} ${lib.escapeShellArg "/Library/Application Support/T3Code/policy.json"}
        '';
      };

    # --- [HOME_MANAGER] -----------------------------------------------------------------

    homeManager.dev =
      {
        config,
        lib,
        pkgFor,
        ...
      }:
      let
        inherit (config.local) host user;
        opnix = config.programs.onepassword-secrets;
        tokens = lib.intersectLists (lib.attrNames secrets.refs) (
          site.t3.tokens ++ lib.optional (host.class == "darwin") "RAYCAST_MCP_TOKEN"
        );
        home = config.home.homeDirectory;
        roots = projectRoots host user;
      in
      {

        # --- [DEFINITIONS]

        local.directories."755" = [ (dirOf opnix.templatePaths.t3) ];

        # --- [CONFIG_FILES]

        programs.onepassword-secrets = {
          secrets = lib.genAttrs' tokens (
            name: lib.nameValuePair (secretName name) { reference = secrets.refs.${name}.ref; }
          );
          templates.t3 = {
            path = "${config.home.homeDirectory}/.t3/service.env";
            mode = "0600";
            content = lib.concatMapAttrsStringSep "" (name: value: "${name}=${value}\n") (
              agentVariables
              // service
              // {
                inherit (config.home.sessionVariables) BASH_ENV;
              }
              // lib.genAttrs tokens (name: opnix.placeholder.${secretName name})
            );
          };
        };

        # --- [ACTIVATION]

        local.activationStamps.t3Projects = {
          paths = [ "${home}/.t3/userdata/environment-id" ];
          existPaths = roots;
        };
        home.activation.t3Projects = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
          t3=${lib.getExe (pkgFor toolset.tools.t3.nix)}
          "$t3" mcp url >/dev/null || {
            printf 'T3 project registration deferred until the server is running\n' >&2
            exit 0
          }
          ${lib.concatMapStringsSep "\n" (
            root:
            "[[ ! -d ${root} ]] || \"$t3\" thread list --project ${root} >/dev/null 2>&1 || run \"$t3\" project add ${root}"
          ) (map lib.escapeShellArg roots)}
        '';
      };
  };
}
