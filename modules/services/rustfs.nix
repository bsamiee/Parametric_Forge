{
  flake.modules.nixos.rustfs =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (lib) mkOption types;
      inherit (config.local) user storage;
      opnix = config.services.onepassword-secrets;

      # --- [ENDPOINT] -------------------------------------------------------------------

      name = "storage";
      address = "127.0.0.1:${toString config.local.routes.${name}.port}";

      # --- [SCHEMA] ---------------------------------------------------------------------

      derived =
        type: default:
        mkOption {
          inherit type default;
          readOnly = true;
        };
      # opnix names secrets in camel case alone
      secretOf = account: key: lib.toCamelCase "storage-${account}-${key}";
      bucketType = types.submodule {
        options = {
          # Objects expire this many days after their upload
          expireDays = mkOption { type = types.ints.positive; };
          # Incomplete multipart uploads abort this many days after they start
          abortDays = mkOption { type = types.ints.positive; };
        };
      };
      accountType = types.submodule (
        { name, ... }:
        {
          options = {
            buckets = mkOption { type = types.nonEmptyListOf (types.enum (lib.attrNames storage.buckets)); };
            # Token vault item paths, as onePassword.ref takes them
            accessKey = mkOption { type = types.str; };
            secretKey = mkOption { type = types.str; };
            # Units besides the provisioning one that read the account's keys
            units = mkOption {
              type = types.listOf types.str;
              default = [ ];
            };
            accessKeyFile = derived types.str opnix.secretPaths.${secretOf name "access-key"};
            secretKeyFile = derived types.str opnix.secretPaths.${secretOf name "secret-key"};
          };
        }
      );

      # --- [PROVISION] ------------------------------------------------------------------

      lifecycle =
        bucket: rules:
        pkgs.writeText "${bucket}-lifecycle.json" (
          builtins.toJSON {
            rules = [
              {
                id = "expire";
                status = "Enabled";
                expiration.days = rules.expireDays;
              }
              {
                id = "abort";
                status = "Enabled";
                abortIncompleteMultipartUploadDays = rules.abortDays;
              }
            ];
          }
        );
      policy =
        account: buckets:
        pkgs.writeText "${account}-policy.json" (
          builtins.toJSON {
            Version = "2012-10-17";
            Statement = [
              {
                Effect = "Allow";
                Action = [ "s3:*" ];
                Resource = lib.concatMap (bucket: [
                  "arn:aws:s3:::${bucket}"
                  "arn:aws:s3:::${bucket}/*"
                ]) buckets;
              }
            ];
          }
        );
      # Bucket creation, lifecycle import, and account updates all replace in place, so each run converges
      provision = pkgs.writeShellApplication {
        name = "rustfs-provision";
        runtimeInputs = [
          pkgs.jq
          pkgs.rustfs-cli
        ];
        text = ''
          credential() { jq -Rrj '@uri' <"$CREDENTIALS_DIRECTORY/$1"; }
          RC_HOST_root="http://$(credential access-key):$(credential secret-key)@${address}"
          export RC_HOST_root RC_CONFIG_DIR="$RUNTIME_DIRECTORY"
          ${lib.concatMapAttrsStringSep "\n" (bucket: rules: ''
            rc --quiet bucket create --ignore-existing root/${bucket}
            rc --quiet bucket lifecycle rule import root/${bucket} ${lifecycle bucket rules}
          '') storage.buckets}
          ${lib.concatMapAttrsStringSep "\n" (account: row: ''
            access=$(<"$CREDENTIALS_DIRECTORY/${account}-access-key")
            secret=$(<"$CREDENTIALS_DIRECTORY/${account}-secret-key")
            status=0
            rc --quiet admin service-account info root "$access" >/dev/null || status=$?
            case $status in
              0) rc --quiet admin service-account update root "$access" --secret-key "$secret" --policy ${policy account row.buckets} ;;
              5) rc --quiet admin service-account create root "$access" "$secret" --name ${account} --policy ${policy account row.buckets} ;;
              *) exit "$status" ;;
            esac
          '') storage.accounts}
        '';
      };
    in
    {

      # --- [OPTIONS] --------------------------------------------------------------------

      options.local.storage = {
        endpoint = derived types.str "http://${address}";
        region = derived types.str "us-east-1";
        buckets = mkOption {
          type = types.attrsOf bucketType;
          default = { };
        };
        # Service accounts holding every S3 action on their buckets alone
        accounts = mkOption {
          type = types.attrsOf accountType;
          default = { };
        };
      };

      # --- [DEFINITIONS] ----------------------------------------------------------------

      # The tailnet reaches the same port directly, since tailscale0 is a trusted firewall interface
      config.local.routes.${name}.port = 7412;

      # --- [OPNIX] ----------------------------------------------------------------------

      config.services.onepassword-secrets = {
        secrets =
          lib.mapAttrs
            (_: item: {
              reference = user.onePassword.ref item;
              services = [ "rustfs-provision" ];
            })
            {
              rustfsAccessKey = "RUSTFS_ACCESS_KEY/token";
              rustfsSecretKey = "RUSTFS_SECRET_KEY/token";
            }
          // lib.concatMapAttrs (
            account: row:
            let
              secret = item: {
                reference = user.onePassword.ref item;
                services = [ "rustfs-provision" ] ++ row.units;
              };
            in
            {
              ${secretOf account "access-key"} = secret row.accessKey;
              ${secretOf account "secret-key"} = secret row.secretKey;
            }
          ) storage.accounts;
        templates.rustfsEnvironment = {
          path = "rustfs.env";
          content = ''
            RUSTFS_ACCESS_KEY=${opnix.placeholder.rustfsAccessKey}
            RUSTFS_SECRET_KEY=${opnix.placeholder.rustfsSecretKey}
          '';
          services = [ "rustfs" ];
        };
      };

      # --- [RUSTFS] ---------------------------------------------------------------------

      config.services.rustfs = {
        enable = true;
        environmentFile = opnix.templatePaths.rustfsEnvironment;
        settings = {
          RUSTFS_ADDRESS = ":${toString config.local.routes.${name}.port}";
          RUSTFS_CONSOLE_ENABLE = "false";
          # Logs go to standard output and on to the journal
          RUSTFS_OBS_LOG_DIRECTORY = "";
        };
      };
      config.systemd.services.rustfs-provision = {
        description = "RustFS buckets, lifecycle rules, and service accounts";
        wantedBy = [ "multi-user.target" ];
        after = [ "rustfs.service" ];
        requires = [ "rustfs.service" ];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          ExecStart = lib.getExe provision;
          Restart = "on-failure";
          RestartSec = "30s";
          DynamicUser = true;
          RuntimeDirectory = "rustfs-provision";
          LoadCredential = [
            "access-key:${opnix.secretPaths.rustfsAccessKey}"
            "secret-key:${opnix.secretPaths.rustfsSecretKey}"
          ]
          ++ lib.concatLists (
            lib.mapAttrsToList (account: row: [
              "${account}-access-key:${row.accessKeyFile}"
              "${account}-secret-key:${row.secretKeyFile}"
            ]) storage.accounts
          );
          CapabilityBoundingSet = "";
          LockPersonality = true;
          NoNewPrivileges = true;
          PrivateDevices = true;
          PrivateTmp = true;
          PrivateUsers = true;
          ProtectHome = true;
          ProtectSystem = "strict";
          RestrictAddressFamilies = [
            "AF_INET"
            "AF_INET6"
            "AF_UNIX"
          ];
          SystemCallArchitectures = "native";
          SystemCallFilter = [ "@system-service" ];
        };
      };
    };
}
