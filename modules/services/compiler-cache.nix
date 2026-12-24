{
  config,
  secretName,
  ...
}:
let
  inherit (config.local.secrets) refs;
  store = "compiler-cache";
in
{

  # --- [DEFINITIONS] --------------------------------------------------------------------

  local.secrets.refs.SCCACHE_WEBDAV_PASSWORD = {
    item = "NX_SELF_HOSTED_REMOTE_CACHE_ACCESS_TOKEN";
    session = true;
  };

  # --- [OUTPUTS] ------------------------------------------------------------------------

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
          extraConfig = ''
            client_max_body_size 0;
            client_body_temp_path ${dirOf root}/client_body;
          '';
          locations."/".extraConfig = ''
            dav_methods PUT;
            create_full_put_path on;
            limit_except GET HEAD {
              auth_basic ${store};
              auth_basic_user_file ${opnix.templatePaths.${store}};
            }
          '';
        };
      };
      systemd.tmpfiles.settings.${store}.${root}.d = {
        inherit (nginx) user group;
        mode = "0750";
        age = "14d";
      };
    };
}
