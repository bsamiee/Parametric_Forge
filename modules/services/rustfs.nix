{
  aspects,
  mkDerived,
  siteOptions,
  ...
}:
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
      inherit (config.local.site) network;
      inherit (config.local.machineSecrets) secrets templates;
      placeholders = config.local.machineSecrets.placeholder;

      # --- [ENDPOINT] -------------------------------------------------------------------

      name = "storage";
      inherit (config.services.rustfs) settings;
      tailnetPort = network.services.${name}.tailnetPort or null;
      tailnet = config.services.tailscale.enable && tailnetPort != null;
      defaultPort = toString (lib.defaultTo 9000 tailnetPort);
      listener = lib.defaultTo (throw "RustFS requires a fixed port in services.rustfs.settings.RUSTFS_ADDRESS") (
        builtins.match "(.*):([0-9]+)" settings.RUSTFS_ADDRESS
      );
      port = lib.toInt (builtins.elemAt listener 1);
      host = builtins.elemAt listener 0;
      clientHost =
        {
          "" = "127.0.0.1";
          "0.0.0.0" = "127.0.0.1";
          "[::]" = "[::1]";
        }
        .${host} or host;
      authority = "${clientHost}:${toString port}";

      # --- [SCHEMA] ---------------------------------------------------------------------

      secretOf = account: key: "storage-${account}-${key}";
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
            accessKeyFile = mkDerived types.str secrets.${secretOf name "access-key"}.path;
            secretKeyFile = mkDerived types.str secrets.${secretOf name "secret-key"}.path;
          };
        }
      );

      # --- [PROVISION] ------------------------------------------------------------------

      provisionEnabled = storage.buckets != { };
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
          RC_HOST_root=''${ jq -nr --rawfile k "$CREDENTIALS_DIRECTORY/access-key" --rawfile s "$CREDENTIALS_DIRECTORY/secret-key" --arg addr ${lib.escapeShellArg authority} '"http://\($k | sub("\r?\n$"; "") | @uri):\($s | sub("\r?\n$"; "") | @uri)@\($addr)"'; }
          export RC_HOST_root RC_CONFIG_DIR="$RUNTIME_DIRECTORY"
          service_account() {
            local account=$1 policy=$2 access secret result status
            access=$(<"$CREDENTIALS_DIRECTORY/$account-access-key")
            secret=$(<"$CREDENTIALS_DIRECTORY/$account-secret-key")
            result=''${ rc --quiet admin service-account update root "$access" --secret-key "$secret" --name "$account" --policy "$policy" 2>&1; } || {
              status=$?
              case $status in
                5) rc --quiet admin service-account create root "$access" "$secret" --name "$account" --policy "$policy" ;;
                *) printf '%s\n' "$result" >&2; return "$status" ;;
              esac
            } >/dev/null
          }

          ${lib.concatMapAttrsStringSep "\n" (bucket: rules: ''
            rc --quiet bucket create --ignore-existing ${lib.escapeShellArg "root/${bucket}"}
            rc --quiet bucket lifecycle rule import ${lib.escapeShellArg "root/${bucket}"} ${lifecycle bucket rules}
          '') storage.buckets}
          ${lib.concatMapAttrsStringSep "\n" (account: row: ''
            service_account ${lib.escapeShellArg account} ${policy account row.buckets}
          '') storage.accounts}
        '';
      };
    in
    {
      imports = [
        aspects.nixos.routes
        aspects.nixos.systemd-hardening
        siteOptions
      ];

      # --- [OPTIONS] --------------------------------------------------------------------

      options.local.storage = {
        endpoint = mkDerived types.str "http://${authority}";
        region = mkDerived types.str (settings.RUSTFS_REGION or "us-east-1");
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

      config.assertions = [
        {
          assertion = port > 0 && port <= 65535;
          message = "RustFS requires a port between 1 and 65535";
        }
        {
          assertion = !tailnet || port == tailnetPort;
          message = "RustFS listener must use the advertised storage tailnet port";
        }
      ];
      config.local.ports.${toString port} = name;
      config.local.routes.${name} = lib.mkIf (network.services ? ${name}) {
        address = clientHost;
        allowlist = network.tailnet.cidrs;
        readTimeout = "30m";
      };
      config.networking.firewall.interfaces.${config.services.tailscale.interfaceName}.allowedTCPPorts =
        lib.mkIf tailnet
          [ port ];

      # --- [SECRETS] --------------------------------------------------------------------

      config.local.machineSecrets = {
        secrets =
          lib.mapAttrs (_: item: { ref = user.onePassword.ref item; }) {
            rustfs-access-key = "RUSTFS_ACCESS_KEY/token";
            rustfs-secret-key = "RUSTFS_SECRET_KEY/token";
          }
          // lib.concatMapAttrs (
            account: row:
            let
              secret = item: {
                ref = user.onePassword.ref item;
                services = [ "rustfs-provision" ] ++ row.units;
              };
            in
            {
              ${secretOf account "access-key"} = secret row.accessKey;
              ${secretOf account "secret-key"} = secret row.secretKey;
            }
          ) storage.accounts;
        templates."rustfs.env" = {
          content = ''
            RUSTFS_ACCESS_KEY=${placeholders.rustfs-access-key}
            RUSTFS_SECRET_KEY=${placeholders.rustfs-secret-key}
          '';
          services = [ "rustfs" ];
        };
      };

      # --- [RUSTFS] ---------------------------------------------------------------------

      config.services.rustfs = {
        enable = true;
        environmentFile = templates."rustfs.env".path;
        settings = {
          RUSTFS_ADDRESS = lib.mkDefault (if tailnet then ":${defaultPort}" else "127.0.0.1:${defaultPort}");
          RUSTFS_CONSOLE_ENABLE = "false";
          # Logs go to standard output and on to the journal
          RUSTFS_OBS_LOG_DIRECTORY = "";
        };
      };
      config.systemd.services = {
        rustfs = {
          hardening = {
            profile = "network";
            memoryDenyWriteExecute = true;
            readWritePaths = [ (toString settings.RUSTFS_VOLUMES) ];
            maxExposure = 25;
          };
          serviceConfig = {
            OOMScoreAdjust = lib.mkForce 0;
            # Keep the provisioner's readiness dependency pending across transient startup failures.
            RestartMode = "direct";
          };
        };
        rustfs-provision = lib.mkIf provisionEnabled {
          description = "RustFS buckets, lifecycle rules, and service accounts";
          wantedBy = [ "multi-user.target" ];
          after = [ "rustfs.service" ];
          requires = [ "rustfs.service" ];
          partOf = [ "rustfs.service" ];
          hardening = {
            profile = "oneshot";
            dynamicUser = true;
            privateTmp = "disconnected";
            maxExposure = 20;
          };
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
            ExecStart = lib.getExe provision;
            Restart = "on-failure";
            RestartMode = "direct";
            RestartSec = "30s";
            RuntimeDirectory = "rustfs-provision";
            LoadCredential = [
              "access-key:${secrets.rustfs-access-key.path}"
              "secret-key:${secrets.rustfs-secret-key.path}"
            ]
            ++ lib.concatLists (
              lib.mapAttrsToList (account: row: [
                "${account}-access-key:${row.accessKeyFile}"
                "${account}-secret-key:${row.secretKeyFile}"
              ]) storage.accounts
            );
          };
        };
      };
    };
}
