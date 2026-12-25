{
  config,
  secretName,
  ...
}:
let
  inherit (config.local.secrets) refs;
  inherit (config.local.network.services.${store}) host url;
  store = "compiler-cache";
  writer = "\${SCCACHE_WEBDAV_PASSWORD:+";
  shared = base64: {
    CTCACHE_HOST = "${writer}${store}:$SCCACHE_WEBDAV_PASSWORD@}${host}";
    CTCACHE_HOST_READ_ONLY = "$((\${#SCCACHE_WEBDAV_PASSWORD} == 0))";
    VCPKG_BINARY_SOURCES = "http,${url}/vcpkg/{sha}.zip,read${writer}write,Authorization: Basic $(printf %s ${store}:$SCCACHE_WEBDAV_PASSWORD | ${base64} -w0)}";
  };
in
{

  # --- [DEFINITIONS] --------------------------------------------------------------------

  local.secrets.refs.SCCACHE_WEBDAV_PASSWORD = {
    inherit (refs.NX_SELF_HOSTED_REMOTE_CACHE_ACCESS_TOKEN) item field session;
  };
  local.sandboxVariables = _: shared "base64";

  # --- [OUTPUTS] ------------------------------------------------------------------------

  flake.modules.homeManager.dev =
    { lib, pkgs, ... }:
    {
      local.secrets.derived = lib.mkIf (refs.SCCACHE_WEBDAV_PASSWORD.session pkgs.stdenv.hostPlatform) (
        shared "${pkgs.coreutils}/bin/base64"
      );
    };

  flake.modules.nixos.${store} =
    { config, lib, ... }:
    let
      opnix = config.services.onepassword-secrets;
      inherit (config.services) nginx;
      socket = lib.head config.local.listeners.${store};
      password = secretName "SCCACHE_WEBDAV_PASSWORD";
      root = "/var/cache/nginx/${store}";
    in
    {

      # --- [DEFINITIONS]

      local.listeners.${store} = [ { port = 3002; } ];
      local.routes.${store} = { };
      services.onepassword-secrets = {
        secrets.${password}.reference = refs.SCCACHE_WEBDAV_PASSWORD.ref;
        templates.${store} = {
          path = "${store}.htpasswd";
          content = "${store}:{PLAIN}${opnix.placeholder.${password}}\n";
          owner = nginx.user;
          services = [ "nginx" ];
        };
      };

      # --- [NGINX]

      services.nginx = {
        enable = true;
        virtualHosts.${store} = {
          listen = [
            {
              addr = socket.address;
              inherit (socket) port;
            }
          ];
          inherit root;
          locations."= /stats".return = "200 '{}'";
          locations."/".extraConfig = ''
            client_max_body_size 0;
            client_body_temp_path ${dirOf root}/client_body;
            dav_methods PUT;
            create_full_put_path on;
            limit_except GET {
              auth_basic ${store};
              auth_basic_user_file ${opnix.templatePaths.${store}};
            }
          '';
        };
      };
      systemd.services.nginx.unitConfig.RequiresMountsFor = root;

      # --- [RETENTION]

      fileSystems.${root} = {
        device = root;
        fsType = "none";
        options = [
          "bind"
          "relatime"
        ];
      };
      systemd.tmpfiles.settings.${store}.${root}.d = {
        inherit (nginx) user group;
        mode = "0750";
        age = "amM:3d";
      };
    };
}
