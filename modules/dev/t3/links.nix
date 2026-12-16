{ self, siteOptions, ... }:
{
  flake.modules.homeManager.role-agent-host =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (config.local) host;
      environments = lib.filterAttrs (_: peer: peer.t3Environment != null) config.local.site.hosts;
      coordinator = lib.findFirst (
        peer: lib.elem "agent-host" peer.roles && lib.elem "server" peer.roles
      ) null (lib.attrValues environments);

      # --- [LINKS] ----------------------------------------------------------------------

      t3 =
        peer:
        lib.escapeShellArgs (
          lib.optionals (peer.name != host.name) [
            "ssh"
            "-o"
            "BatchMode=yes"
            peer.name
          ]
          ++ [ "${peer.homeDir}/.local/bin/t3" ]
        );
      links = pkgs.writeShellApplication {
        name = "t3-link-renew";
        runtimeInputs = [
          pkgs.jq
          pkgs.openssh
        ];
        # Batch linking skips live links, which expire after 30 idle days.
        text = lib.concatMapAttrsStringSep "\n" (
          name: target:
          let
            inherit (self."${target.class}Configurations".${name}.config.local.t3) servePort;
            url = "https://${target.fqdn}${lib.optionalString (servePort != 443) ":${toString servePort}"}";
          in
          lib.concatMapAttrsStringSep "\n" (from: source: ''
            {
              code=$(${t3 target} auth pairing create --json | jq -er .credential) &&
                ${t3 source} environment link ${lib.escapeShellArg url} --access full-access --pairing-code "$code"
            } || echo ${lib.escapeShellArg "Skipped T3 link from ${from} to ${name}"} >&2
          '') (removeAttrs environments [ name ])
        ) environments;
      };
    in
    {
      imports = [ siteOptions ];

      # --- [USER_SERVICES] --------------------------------------------------------------

      systemd.user = lib.mkIf (host.name == (coordinator.name or null)) {
        services.t3-link-renew = {
          Unit.Description = "Renew full-access T3 environment links";
          Service = {
            Type = "oneshot";
            ExecStart = lib.getExe links;
          };
        };
        timers.t3-link-renew = {
          Timer = {
            OnCalendar = "weekly";
            Persistent = true;
          };
          Install.WantedBy = [ "timers.target" ];
        };
      };
    };
}
