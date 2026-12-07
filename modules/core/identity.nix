{ config, lib, ... }:
let
  inherit (lib) mkOption types;
  inherit (config.local) org;

  userSubmodule = types.submodule (
    { name, config, ... }:
    {
      options = {
        username = mkOption {
          type = types.str;
          default = name;
          readOnly = true;
        };
        fullName = mkOption { type = types.str; };
        github = mkOption { type = types.str; };
        personalEmail = mkOption { type = types.str; };
        workEmail = mkOption { type = types.str; };
        sshPublicKey = mkOption { type = types.str; };
        role = mkOption {
          type = types.enum [
            "owner"
            "admin"
            "member"
          ];
          default = "member";
        };
        onePassword = {
          sshKeyItem = mkOption {
            type = types.nullOr types.str;
            default = null;
          };
          vault = mkOption {
            type = types.str;
            default = "Personal";
          };
          serviceAccountRef = mkOption {
            type = types.str;
            default = "op://Tokens/OP_SERVICE_ACCOUNT_TOKEN/token";
          };
        };
        signingKey = mkOption {
          type = types.str;
          readOnly = true;
          default =
            config.sshPublicKey
            |> lib.splitString " "
            |> lib.take 2
            |> lib.concatStringsSep " ";
        };
      };
    }
  );

  cacheSubmodule =
    {
      includeLogin ? false,
    }:
    types.submodule (
      { config, ... }:
      {
        options = {
          host = mkOption { type = types.str; };
          publicKey = mkOption { type = types.str; };
          priority = mkOption { type = types.int; };
          url = mkOption {
            type = types.str;
            readOnly = true;
            default = "https://${config.host}?priority=${toString config.priority}";
          };
        }
        // lib.optionalAttrs includeLogin {
          login = mkOption { type = types.str; };
        };
      }
    );

  servicesSubmodule = types.submodule {
    options = {
      nixCache = mkOption { type = cacheSubmodule { includeLogin = true; }; };
      llmCache = mkOption { type = cacheSubmodule { }; };
      atuin = mkOption {
        type = types.submodule (
          { config, ... }:
          {
            options = {
              host = mkOption { type = types.str; };
              url = mkOption {
                type = types.str;
                readOnly = true;
                default = "https://${config.host}";
              };
            };
          }
        );
      };
    };
  };

  profileSubmodule = types.submodule {
    options = {
      os = mkOption {
        type = types.listOf types.str;
        default = [ ];
      };
      hm = mkOption {
        type = types.listOf types.str;
        default = [ ];
      };
    };
  };
in
{
  options.local = {
    org = mkOption {
      readOnly = true;
      type = types.submodule {
        options = {
          name = mkOption { type = types.str; };
          slug = mkOption { type = types.str; };
          domain = mkOption { type = types.str; };
          workDomain = mkOption { type = types.str; };
          reverseDns = mkOption { type = types.str; };
          githubOrg = mkOption { type = types.str; };
          repoName = mkOption { type = types.str; };
          knownHosts = mkOption {
            type = types.attrsOf (
              types.submodule {
                options.publicKey = mkOption { type = types.str; };
              }
            );
          };
        };
      };
    };

    tailnet = mkOption {
      readOnly = true;
      type = types.submodule {
        options = {
          id = mkOption { type = types.str; };
          magicDnsSuffix = mkOption { type = types.str; };
          cidrs = mkOption { type = types.listOf types.str; };
        };
      };
    };

    services = mkOption {
      readOnly = true;
      type = servicesSubmodule;
    };

    users = mkOption {
      type = types.attrsOf userSubmodule;
      default = { };
    };

    profiles = mkOption {
      type = types.attrsOf profileSubmodule;
      default = { };
    };

    manifest = mkOption {
      type = types.attrsOf types.anything;
      readOnly = true;
      default = import ../../overlays/manifest.nix;
    };
  };

  config.local = {
    org = {
      name = "Parametric Forge";
      slug = "parametric-forge";
      domain = "parametric-arsenal.cloud";
      workDomain = "mzn-group.com";
      reverseDns = "dev.bsamiee";
      githubOrg = "bsamiee";
      repoName = "Parametric_Forge";
      knownHosts."github.com".publicKey =
        "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl";
    };

    tailnet = {
      id = "TAqg7DGFte11CNTRL";
      magicDnsSuffix = "tailec0014.ts.net";
      cidrs = [
        "100.64.0.0/10"
        "fd7a:115c:a1e0::/48"
      ];
    };

    services = {
      nixCache = {
        host = "nix-cache.${org.domain}";
        publicKey = "nix-cache.parametric-arsenal.cloud-1:OWOPlkNBYbIC758cynh/l3U8wR2ZlTZaNj9dqZFpkqo=";
        login = "niks3";
        priority = 50;
      };
      llmCache = {
        host = "cache.numtide.com";
        publicKey = "niks3.numtide.com-1:DTx8wZduET09hRmMtKdQDxNNthLQETkc/yaX7M4qK0g=";
        priority = 45;
      };
      atuin.host = "atuin.${org.domain}";
    };

    users.bardiasamiee = {
      fullName = "Bardia Samiee";
      github = "bsamiee";
      personalEmail = "b.samiee93@gmail.com";
      workEmail = "b.samiee@${org.workDomain}";
      sshPublicKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIJ13xqqm/BVTzJNN/V0Cukvk4xAentt3qqE525URRqwS Bardia SSH Key";
      role = "owner";
      onePassword.sshKeyItem = "3mtwmcjq3ywwglpkrdqt25enhe";
    };

    profiles = {
      workstation = {
        os = [
          "generic.core"
          "darwin.base"
        ];
        hm = [
          "core"
          "dev"
          "terminal"
          "media"
          "darwin"
        ];
      };
      sandbox = {
        os = [
          "generic.core"
          "nixos.base"
        ];
        hm = [
          "core"
          "dev"
          "terminal"
        ];
      };
      server = {
        os = [
          "generic.core"
          "nixos.base"
          "nixos.server"
        ];
        hm = [ "core" ];
      };
    };
  };
}
