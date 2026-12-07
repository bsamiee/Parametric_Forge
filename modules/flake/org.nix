{ config, lib, ... }:
let
  inherit (lib) mkOption types;
  inherit (config.local) org;

  # --- [USER_SCHEMA] --------------------------------------------------------------------
  userType = types.submodule (
    { name, config, ... }:
    {
      options = {
        username = mkOption {
          type = types.str;
          default = name;
          readOnly = true;
        };
        fullName = mkOption { type = types.str; };
        personalEmail = mkOption { type = types.str; };
        workEmail = mkOption { type = types.str; };
        sshPublicKey = mkOption { type = types.str; };
        onePassword = {
          sshKeyItem = mkOption { type = types.str; };
          vault = mkOption { type = types.str; };
          serviceAccountRef = mkOption { type = types.str; };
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

  # --- [SERVICE_SCHEMA] -----------------------------------------------------------------
  cacheType = types.submodule (
    { config, ... }:
    {
      options = {
        host = mkOption { type = types.str; };
        publicKey = mkOption { type = types.str; };
        priority = mkOption { type = types.int; };
        login = mkOption {
          type = types.nullOr types.str;
          default = null;
        };
        url = mkOption {
          type = types.str;
          readOnly = true;
          default = "https://${config.host}?priority=${toString config.priority}";
        };
      };
    }
  );
  atuinType = types.submodule (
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
in
{
  # --- [OPTIONS] ------------------------------------------------------------------------
  options.local = {
    org = mkOption {
      readOnly = true;
      type = types.submodule {
        options = {
          domain = mkOption { type = types.str; };
          reverseDns = mkOption { type = types.str; };
          repoName = mkOption { type = types.str; };
          dopplerScopes = mkOption {
            type = types.attrsOf (
              types.submodule {
                options = {
                  project = mkOption { type = types.str; };
                  config = mkOption { type = types.str; };
                };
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
          magicDnsSuffix = mkOption { type = types.str; };
          cidrs = mkOption { type = types.listOf types.str; };
        };
      };
    };

    services = mkOption {
      readOnly = true;
      type = types.submodule {
        options = {
          caches = mkOption { type = types.attrsOf cacheType; };
          atuin = mkOption { type = atuinType; };
        };
      };
    };

    users = mkOption { type = types.attrsOf userType; };
  };

  config.local = {
    # --- [ORGANIZATION] -----------------------------------------------------------------
    org = {
      domain = "parametric-arsenal.cloud";
      reverseDns = "dev.bsamiee";
      repoName = "Parametric_Forge";
      dopplerScopes = {
        ${org.repoName} = {
          project = "parametric-forge";
          config = "dev_machine";
        };
        Rasm = {
          project = "rasm";
          config = "dev";
        };
      };
    };

    # --- [TAILNET] ----------------------------------------------------------------------
    tailnet = {
      magicDnsSuffix = "tailec0014.ts.net";
      cidrs = [
        "100.64.0.0/10"
        "fd7a:115c:a1e0::/48"
      ];
    };

    # --- [SERVICES] ---------------------------------------------------------------------
    services = {
      caches = {
        numtide = {
          host = "cache.numtide.com";
          publicKey = "niks3.numtide.com-1:DTx8wZduET09hRmMtKdQDxNNthLQETkc/yaX7M4qK0g=";
          priority = 45;
        };
        private = {
          host = "nix-cache.${org.domain}";
          publicKey = "nix-cache.parametric-arsenal.cloud-1:OWOPlkNBYbIC758cynh/l3U8wR2ZlTZaNj9dqZFpkqo=";
          login = "niks3";
          priority = 50;
        };
      };
      atuin.host = "atuin.${org.domain}";
    };

    # --- [USERS] ------------------------------------------------------------------------
    users.bardiasamiee = {
      fullName = "Bardia Samiee";
      personalEmail = "b.samiee93@gmail.com";
      workEmail = "b.samiee@mzn-group.com";
      sshPublicKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIJ13xqqm/BVTzJNN/V0Cukvk4xAentt3qqE525URRqwS Bardia SSH Key";
      onePassword = {
        sshKeyItem = "3mtwmcjq3ywwglpkrdqt25enhe";
        vault = "Personal";
        serviceAccountRef = "op://Tokens/OP_SERVICE_ACCOUNT_TOKEN/token";
      };
    };
  };
}
