{ fileProviderDirectories, siteOptions, ... }:
{

  # --- [DEFINITIONS] --------------------------------------------------------------------

  local.secrets.signIns.RCLONE_CONF = cfg: "${cfg.xdg.configHome}/rclone/rclone.conf";

  # --- [WRAPPERS] -----------------------------------------------------------------------

  local.wrappers.rclone =
    { lib, pkgFor, ... }:
    {
      package = lib.mkDefault (pkgFor "rclone");
    };

  # --- [HOME_MANAGER] -------------------------------------------------------------------

  flake.modules.homeManager.base =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (config.local) host secrets user;
      inherit (config.local.site.network) cloudflare;

      # --- [REMOTES]

      secret = name: { inherit name; };
      sftpHashes = [
        "md5"
        "sha1"
        "sha256"
      ];
      sftp = name: {
        ssh = "${lib.getExe' (lib.defaultTo pkgs.openssh config.programs.ssh.package) "ssh"} -oControlPath=none ${name}";
        # External ssh verifies the host against the system file.
        known_hosts_file = "none";
      };
      # rclone lists each RCLONE_CONFIG_<NAME>_TYPE variable as a remote, so a shell_type key would add a <peer>_shell
      # remote; a Windows peer aliases an on-the-fly sftp remote that carries it
      connection =
        options:
        ":sftp,${
          lib.concatMapAttrsStringSep "," (
            key: value: "${key}=\"${lib.replaceStrings [ "\"" ] [ "\"\"" ] value}\""
          ) options
        }:";
      remotes =
        lib.genAttrs host.peers (
          name:
          if config.local.site.hosts.${name}.class == "windows" then
            {
              type = "alias";
              remote = connection (sftp name // { shell_type = "powershell"; });
            }
          else
            { type = "sftp"; } // sftp name
        )
        // {
          b2 = {
            type = "b2";
            account = secret "BACKBLAZE_ACCESS_KEY_ID";
            key = secret "BACKBLAZE_SECRET_ACCESS_KEY";
          };
          r2 = {
            type = "s3";
            provider = "Cloudflare";
            region = "auto";
            endpoint = cloudflare.r2Endpoint;
            no_check_bucket = "true";
            access_key_id = secret "R2_ACCESS_KEY_ID";
            secret_access_key = secret "R2_SECRET_ACCESS_KEY";
          };
          drive_work = {
            type = "drive";
            impersonate = user.workEmail;
            service_account_file = secrets.gamServiceAccount;
          };
        };
      remoteEnv = lib.concatMapAttrs (
        remote:
        lib.mapAttrs' (key: lib.nameValuePair "RCLONE_CONFIG_${lib.toUpper remote}_${lib.toUpper key}")
      ) remotes;
    in
    {
      imports = [ siteOptions ];

      # --- [PACKAGES]

      home.packages = [
        pkgs.rsync
        (pkgs.wrapped.rclone.wrap {
          wrapperImplementation = "shell";
          envDefault =
            lib.filterAttrs (_: value: !lib.isAttrs value) remoteEnv
            // lib.genAttrs' sftpHashes (
              hash: lib.nameValuePair "RCLONE_SFTP_${lib.toUpper hash}SUM_COMMAND" "${hash}sum"
            )
            // {
              RCLONE_CACHE_DIR = "${config.xdg.cacheHome}/rclone";
              # Environment remotes cannot save sftp detection, and sha256 detection probes the wrong command
              RCLONE_SFTP_SHELL_TYPE = "unix";
              RCLONE_SFTP_HASHES = lib.concatStringsSep "," sftpHashes;
              RCLONE_VFS_CACHE_MODE = "full";
              RCLONE_VFS_CACHE_MAX_SIZE = "4G";
              RCLONE_VFS_CACHE_MIN_FREE_SPACE = "10G";
            };
          runShell = [
            "[ ! -r ${lib.escapeShellArg secrets.sessionCache} ] || . ${lib.escapeShellArg secrets.sessionCache}"
          ]
          ++ lib.mapAttrsToList (name: value: "export ${name}=\"\$${value.name}\"") (
            lib.filterAttrs (_: lib.isAttrs) remoteEnv
          );
        })
      ];

      # --- [CONFIG_FILES]

      # Archive transfers skip FileProvider trees under a parent source, so placeholders never hydrate
      home.file.".popt".text = "rsync alias -a -a ${
        lib.escapeShellArgs (map (dir: "--exclude=${baseNameOf dir}/") fileProviderDirectories)
      }\n";
    };

  # --- [DARWIN] -------------------------------------------------------------------------

  flake.modules.homeManager.darwin =
    { pkgs, ... }:
    {
      home.packages = [ (pkgs.writeScriptBin "cloud-evict" (builtins.readFile ./cloud-evict.js)) ];
    };
}
