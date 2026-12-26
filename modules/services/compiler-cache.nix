{ config, ... }:
let
  inherit (config.local.secrets) refs;
  inherit (config.local.network.services.${store}) host url;
  store = "compiler-cache";
  writer = "\${SCCACHE_WEBDAV_PASSWORD:+";
  readonly = {
    CTCACHE_HOST = host;
    CTCACHE_HOST_READ_ONLY = "1";
    VCPKG_BINARY_SOURCES = "http,${url}/vcpkg/{sha}.zip,read";
  };
  shared = {
    CTCACHE_HOST = "${writer}${store}:$SCCACHE_WEBDAV_PASSWORD@}${host}";
    CTCACHE_HOST_READ_ONLY = "$((\${#SCCACHE_WEBDAV_PASSWORD} == 0))";
    VCPKG_BINARY_SOURCES = "http,${url}/vcpkg/{sha}.zip,read${writer}write,Authorization: Bearer $SCCACHE_WEBDAV_PASSWORD}";
  };
in
{

  # --- [DEFINITIONS] --------------------------------------------------------------------

  local.secrets.refs.SCCACHE_WEBDAV_PASSWORD = {
    inherit (refs.NX_SELF_HOSTED_REMOTE_CACHE_ACCESS_TOKEN) item field session;
  };
  local.sandboxVariables = _: shared;

  # --- [OUTPUTS] ------------------------------------------------------------------------

  flake.modules.homeManager.dev =
    { pkgs, ... }:
    {
      local.secrets.derived =
        if refs.SCCACHE_WEBDAV_PASSWORD.session pkgs.stdenv.hostPlatform then shared else readonly;
    };

  flake.modules.nixos.${store} =
    { config, lib, ... }:
    {
      local.routes.${store} = { inherit (lib.head config.local.listeners.nx-cache) address port; };
    };
}
