{
  config,
  inputs,
  lib,
  self,
  withSystem,
  ...
}:
let
  inherit (lib) mkOption types;
  inherit (config.local)
    org
    tailnet
    users
    profiles
    manifest
    hosts
    fleet
    ;
  localLib = config.local.lib;

  hostSubmodule = types.submodule (
    { name, config, ... }:
    let
      isDarwin = config.kind == "darwin";
      isVm = config.kind == "nixos-vm";
      u = if config.user != null then users.${config.user} else null;
      homeDir =
        if u == null then
          "/root"
        else if isDarwin then
          "/Users/${u.username}"
        else
          "/home/${u.username}";
      devRoot = "${homeDir}/${if isDarwin then "Developer" else "dev"}";
    in
    {
      options = {
        name = mkOption {
          type = types.str;
          default = name;
          readOnly = true;
        };
        kind = mkOption {
          type = types.enum [
            "darwin"
            "nixos-vm"
            "nixos-vps"
            "nixos-workstation"
            "external-linux"
          ];
        };
        profile = mkOption {
          type = types.nullOr types.str;
          default = null;
        };
        system = mkOption {
          type = types.enum [
            "aarch64-darwin"
            "aarch64-linux"
            "x86_64-linux"
          ];
        };
        label = mkOption {
          type = types.str;
          default = name;
        };
        user = mkOption {
          type = types.nullOr types.str;
          default = null;
        };
        emailScope = mkOption {
          type = types.enum [
            "personal"
            "work"
          ];
          default = "personal";
        };
        stateVersion = {
          system = mkOption {
            type = types.either types.int types.str;
            default = if isDarwin then 7 else "26.11";
          };
          home = mkOption {
            type = types.str;
            default = "26.11";
          };
        };
        nixStoreUuid = mkOption {
          type = types.nullOr types.str;
          default = null;
        };
        linuxBuilder.enable = mkOption {
          type = types.bool;
          default = false;
        };
        rcloneSftp = mkOption {
          type = types.bool;
          default = false;
        };
        hasGui = mkOption {
          type = types.bool;
          default = isDarwin || config.kind == "nixos-workstation";
        };
        has1PasswordApp = mkOption {
          type = types.bool;
          default = isDarwin;
        };
        sshAgentSocketRel = mkOption {
          type = types.nullOr types.str;
          default =
            if isDarwin then "Library/Group Containers/2BUA8C4S2C.com.1password/t/agent.sock" else null;
        };
        build = {
          maxJobs = mkOption {
            type = types.either types.int (types.enum [ "auto" ]);
            default = "auto";
          };
          cores = mkOption {
            type = types.int;
            default = 0;
          };
          minFree = mkOption {
            type = types.str;
            default = "10G";
          };
          maxFree = mkOption {
            type = types.str;
            default = "30G";
          };
        };
        vm = {
          driver = mkOption {
            type = types.enum [
              "vz"
              "parallels"
              "qemu"
            ];
            default = "vz";
          };
          cores = mkOption {
            type = types.int;
            default = 4;
          };
          memorySize = mkOption {
            type = types.int;
            default = 4096;
          };
          diskSize = mkOption {
            type = types.int;
            default = 20480;
          };
          sshPort = mkOption {
            type = types.int;
            default = 2222;
          };
        };
        tailscale = {
          mode = mkOption {
            type = types.enum [
              "standalone-app"
              "daemon"
              "none"
            ];
            default =
              if isDarwin then
                "standalone-app"
              else if isVm then
                "none"
              else
                "daemon";
          };
          ephemeral = mkOption {
            type = types.bool;
            default = false;
          };
          tags = mkOption {
            type = types.listOf types.str;
            default = [ ];
          };
          sshServer = mkOption {
            type = types.bool;
            default = false;
          };
          authKeyFile = mkOption {
            type = types.nullOr types.str;
            default = null;
          };
        };
        ssh = {
          inbound = mkOption {
            type = types.nullOr (
              types.enum [
                "apple-sshd-tailnet"
                "tailscale-ssh"
                "vsock-openssh"
                "openssh-tailnet"
              ]
            );
            default =
              if isDarwin then
                "apple-sshd-tailnet"
              else if isVm then
                "vsock-openssh"
              else
                "tailscale-ssh";
          };
          hostName = mkOption {
            type = types.nullOr types.str;
            default = if isVm then "127.0.0.1" else null;
          };
          port = mkOption {
            type = types.nullOr types.int;
            default = if isVm then config.vm.sshPort else null;
          };
          user = mkOption {
            type = types.str;
            default = "root";
          };
        };
        extraOsModules = mkOption {
          type = types.listOf types.deferredModule;
          default = [ ];
        };
        extraHmModules = mkOption {
          type = types.listOf types.deferredModule;
          default = [ ];
        };

        # Pure derived host attributes
        isDarwin = mkOption {
          type = types.bool;
          readOnly = true;
          default = isDarwin;
        };
        homeDir = mkOption {
          type = types.str;
          readOnly = true;
          default = homeDir;
        };
        devRoot = mkOption {
          type = types.str;
          readOnly = true;
          default = devRoot;
        };
        flakeRoot = mkOption {
          type = types.str;
          readOnly = true;
          default = "${devRoot}/${org.repoName}";
        };
        shell = mkOption {
          type = types.str;
          readOnly = true;
          default = "/run/current-system/sw/bin/zsh";
        };
        fqdn = mkOption {
          type = types.str;
          readOnly = true;
          default = "${name}.${tailnet.magicDnsSuffix}";
        };
        gitEmail = mkOption {
          type = types.str;
          readOnly = true;
          default =
            if u == null then
              ""
            else if config.emailScope == "work" then
              u.workEmail
            else
              u.personalEmail;
        };
      };
    }
  );

  resolveOsModule =
    spec:
    let
      parts = lib.splitString "." spec;
    in
    config.flake.modules.${builtins.elemAt parts 0}.${builtins.elemAt parts 1};

  resolveHmModule = bucket: config.flake.modules.homeManager.${bucket} or { };

  mkIdentityModule =
    host: userObj:
    { lib, ... }:
    {
      options.local = {
        host = lib.mkOption {
          type = lib.types.attrsOf lib.types.anything;
          readOnly = true;
          default = host;
        };
        user = lib.mkOption {
          type = lib.types.nullOr (lib.types.attrsOf lib.types.anything);
          readOnly = true;
          default = userObj;
        };
      };
    };

  mkHost =
    host:
    let
      profile = profiles.${host.profile};
      rawUser = if host.user != null then users.${host.user} else null;
      userObj =
        if rawUser == null then
          null
        else
          rawUser
          // {
            home = host.homeDir;
            inherit (host) shell;
            email = host.gitEmail;
          };
      # Temporary Wave 1-3 bridge for unmigrated darwin/homebrew.nix and home/* modules
      legacyHost = {
        inherit (host)
          name
          label
          system
          stateVersion
          flakeRoot
          nixStoreUuid
          ;
        user = {
          name = userObj.username;
          home = host.homeDir;
          inherit (host) shell;
        };
        ssh.publicKey = userObj.sshPublicKey;
        tailnet = {
          node = host.fqdn;
          range = tailnet.cidrs;
          servers = fleet.rcloneRemotes;
        };
      };
      osModules = map resolveOsModule profile.os;
      hmModules = map resolveHmModule profile.hm;
      identityMod = mkIdentityModule host userObj;
    in
    withSystem host.system (
      { pkgs, ... }:
      let
        hmCommon = lib.optionalAttrs (userObj != null) {
          home-manager = {
            useGlobalPkgs = true;
            useUserPackages = true;
            sharedModules = [
              inputs.nix-index-database.homeModules.nix-index
              identityMod
              (
                { config, pkgs, ... }:
                {
                  _module.args = {
                    pkgFor = localLib.pkgFor pkgs;
                    mkUserService = localLib.mkUserService { inherit config pkgs; };
                  }
                  // lib.optionalAttrs host.isDarwin {
                    host = legacyHost;
                    inherit manifest;
                  };
                }
              )
            ];
            users.${userObj.username} = {
              imports =
                hmModules ++ lib.optional host.isDarwin (inputs.import-tree ../../home) ++ host.extraHmModules;
              home.stateVersion = host.stateVersion.home;
              manual.manpages.enable = false;
              news.display = "silent";
            };
          };
        };
      in
      if host.isDarwin then
        inputs.nix-darwin.lib.darwinSystem {
          modules = [
            inputs.home-manager.darwinModules.home-manager
            identityMod
            ../../darwin/homebrew.nix
            (
              { config, ... }:
              {
                _module.args = {
                  pkgFor = localLib.pkgFor pkgs;
                  host = legacyHost;
                };
                nixpkgs.pkgs = pkgs;
                documentation.enable = false;

                networking = {
                  hostName = host.name;
                  computerName = host.label;
                };

                system = {
                  configurationRevision = self.rev or self.dirtyRev or null;
                  stateVersion = host.stateVersion.system;
                  primaryUser = userObj.username;
                  tools = {
                    darwin-uninstaller.enable = false;
                    darwin-option.enable = false;
                  };
                };

                programs = {
                  info.enable = false;
                  zsh = {
                    enableCompletion = false;
                    enableBashCompletion = false;
                    promptInit = "";
                    histSize = 50000;
                    histFile = "${config.local.env.sharedEnv.XDG_STATE_HOME}/zsh/history";
                  };
                  bash.interactiveShellInit = "HISTFILE=${config.local.env.sharedEnv.XDG_STATE_HOME}/bash/history";
                };
              }
              // hmCommon
            )
          ]
          ++ osModules
          ++ host.extraOsModules;
        }
      else
        inputs.nixpkgs.lib.nixosSystem {
          modules =
            lib.optional (userObj != null) inputs.home-manager.nixosModules.home-manager
            ++ [
              identityMod
              (
                {
                  _module.args.pkgFor = localLib.pkgFor pkgs;
                  nixpkgs.pkgs = pkgs;
                  networking.hostName = host.name;
                  system = {
                    configurationRevision = self.rev or self.dirtyRev or null;
                    stateVersion = host.stateVersion.system;
                  };
                }
                // hmCommon
              )
            ]
            ++ osModules
            ++ host.extraOsModules;
        }
    );

  mkDeployProfile =
    pkgs: nixosCfg:
    let
      inherit (nixosCfg.config.system.build) toplevel;
      activateScript = pkgs.writeShellScript "deploy-rs-activate" ''
        set -euo pipefail
        cd /tmp
        mode=switch
        [[ ''${DRY_ACTIVATE:-} == 1 ]] && mode=dry-activate
        [[ ''${BOOT:-} == 1 ]] && mode=boot
        [[ ''${TEST:-} == 1 ]] && mode=test
        exec "$PROFILE/bin/switch-to-configuration" "$mode"
      '';
      activate = pkgs.runCommand "${toplevel.name}-activate" { } ''
        install -Dm755 ${activateScript} "$out/deploy-rs-activate"
        printf '#!%s\nexec %s/bin/activate "$@"\n' \
          ${lib.escapeShellArg pkgs.runtimeShell} \
          ${lib.escapeShellArg "${pkgs.deploy-rs}"} >"$out/activate-rs"
        chmod 755 "$out/activate-rs"
      '';
    in
    pkgs.buildEnv {
      name = "activatable-${toplevel.name}";
      paths = [
        toplevel
        activate
      ];
    };
in
{
  imports = [ inputs.nix-darwin.flakeModules.default ];

  options.local = {
    hosts = mkOption {
      type = types.attrsOf hostSubmodule;
      default = { };
    };
    fleet = mkOption {
      type = types.attrsOf types.anything;
      readOnly = true;
      default = {
        inherit hosts;
        fqdnOf = name: "${name}.${tailnet.magicDnsSuffix}";
        sshPeersFor = selfName: lib.filterAttrs (n: h: n != selfName && h.ssh.inbound != null) hosts;
        rcloneRemotes = hosts |> lib.filterAttrs (_: h: h.rcloneSftp) |> builtins.attrNames;
        darwinHosts = lib.filterAttrs (_: h: h.kind == "darwin") hosts;
        nixosHosts = lib.filterAttrs (_: h: lib.hasPrefix "nixos-" h.kind) hosts;
        nixosDeployHosts = lib.filterAttrs (_: h: h.kind == "nixos-vps") hosts;
        adminUsers = lib.filterAttrs (_: u: u.role == "owner" || u.role == "admin") users;
      };
    };
  };

  config = {
    systems = [
      "aarch64-darwin"
      "aarch64-linux"
      "x86_64-linux"
    ];

    local = {
      lib.mkDeployProfile = mkDeployProfile;

      hosts = {
        derby = {
          kind = "external-linux";
          system = "x86_64-linux";
          rcloneSftp = true;
          tailscale = {
            tags = [ "tag:server" ];
            sshServer = true;
          };
        };
        lucky = {
          kind = "external-linux";
          system = "x86_64-linux";
          rcloneSftp = true;
          tailscale = {
            tags = [ "tag:server" ];
            sshServer = true;
          };
        };
      };
    };

    flake = {
      darwinConfigurations = lib.mapAttrs (_: mkHost) fleet.darwinHosts;
      nixosConfigurations = lib.mapAttrs (_: mkHost) fleet.nixosHosts;
    }
    // lib.optionalAttrs (fleet.nixosDeployHosts != { }) {
      deploy.nodes = lib.mapAttrs (
        name: host:
        withSystem host.system (
          { pkgs, ... }:
          {
            hostname = host.fqdn;
            profiles.system = {
              user = "root";
              path = mkDeployProfile pkgs self.nixosConfigurations.${name};
            };
          }
        )
      ) fleet.nixosDeployHosts;
    };
  };
}
