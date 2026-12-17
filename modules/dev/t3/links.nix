{ self, siteOptions, ... }:
let
  home =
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
      isCoordinator = host.name == (coordinator.name or null);
      service = peer: self."${peer.class}Configurations".${peer.name}.config.local.t3;
      https =
        peer:
        let
          inherit (service peer) servePort;
        in
        "https://${peer.fqdn}${lib.optionalString (servePort != 443) ":${toString servePort}"}";
      t3 =
        peer:
        lib.escapeShellArgs (
          lib.optionals (peer.name != host.name) [
            "ssh"
            "-T"
            "-o"
            "BatchMode=yes"
            peer.name
          ]
          ++ [ "${peer.homeDir}/.local/bin/t3" ]
        );
      runtimeInputs = [
        pkgs.jq
        pkgs.openssh
      ];

      # --- [PAIRING] --------------------------------------------------------------------

      desktop = pkgs.writeShellApplication {
        name = "t3-pair";
        inherit runtimeInputs;
        text = ''
          pairing=$(case "''${1-}" in
            ${lib.concatMapAttrsStringSep "\n" (
              name: peer:
              let
                address =
                  if name == host.name then "http://localhost:${toString (service peer).port}" else https peer;
              in
              "${name}) ${t3 peer} auth pairing create --json --base-url ${lib.escapeShellArg address} ;;"
            ) environments}
            *) echo 'Usage: t3-pair ${lib.concatStringsSep "|" (lib.attrNames environments)}' >&2; exit 2 ;;
          esac)
          # The desktop encrypts its saved environments, so only the app knows the machine is saved and refuses a second backend.
          # That machine takes the pairing through its row: Routes, Add route, with this address and code.
          jq -er '"Address: \(.pairUrl | sub("/pair#.*"; ""))\nPairing code: \(.credential)"' <<<"$pairing" >&2
          jq -er '@uri "t3code://pair?pairingUrl=\(.pairUrl)"' <<<"$pairing" |
            xargs -n 1 /usr/bin/open -a ${lib.escapeShellArg config.local.applications.t3Code.path}
        '';
      };

      # --- [LINKS] ----------------------------------------------------------------------

      # A new link mints a session on its target and leaves the one it replaces valid, so the newest session's client outlives the rest.
      superseded = ''
        map(select(.subject == "mcp-client")) | max_by(.issuedAt) as $new
        | .[] | select(.subject == $new.subject and .client.label == $new.client.label and .sessionId != $new.sessionId) | .sessionId
      '';

      links = pkgs.writeShellApplication {
        name = "t3-link-renew";
        inherit runtimeInputs;
        # Single-target linking replaces a live link. Batch linking skips it until it expires.
        text = lib.concatMapAttrsStringSep "\n" (
          name: target:
          lib.concatMapAttrsStringSep "\n" (from: source: ''
            {
              code=$(${t3 target} auth pairing create --json | jq -er .credential) &&
                ${t3 source} environment link ${lib.escapeShellArg (https target)} --access full-access --pairing-code "$code" &&
                ${t3 target} auth session list --json | jq -r ${lib.escapeShellArg superseded} |
                xargs -r -n 1 ${t3 target} auth session revoke
            } || echo ${lib.escapeShellArg "Skipped T3 link from ${from} to ${name}"} >&2
          '') (removeAttrs environments [ name ])
        ) environments;
      };
    in
    {
      imports = [ siteOptions ];

      # --- [PACKAGES] -------------------------------------------------------------------

      home.packages = lib.optional pkgs.stdenv.hostPlatform.isDarwin desktop;

      # --- [USER_SERVICES] --------------------------------------------------------------

      programs.t3code.userSettings = lib.optionalAttrs isCoordinator {
        workflowsEnabled = true;
      };
      # T3 owns its unit file, so the workflow folder of this checkout, which auto-pull keeps on main, reaches it through a drop-in.
      xdg.configFile = lib.optionalAttrs isCoordinator {
        "systemd/user/t3code.service.d/workflows.conf".text = lib.generators.toINI { } {
          Service.Environment = "T3CODE_WORKFLOWS=${host.flakeRoot}/${lib.removePrefix "${self}/" (toString ./workflows)}";
        };
      };
      systemd.user = lib.mkIf isCoordinator {
        services.t3-link-renew = {
          Unit.Description = "Renew full-access T3 environment links";
          Service = {
            Type = "oneshot";
            ExecStart = lib.getExe links;
          };
        };
        timers.t3-link-renew = {
          Timer = {
            OnActiveSec = "5min";
            OnCalendar = "Sun *-*-* 18:00:00 UTC";
            Persistent = true;
          };
          Install.WantedBy = [ "timers.target" ];
        };
      };
    };
in
{
  flake.modules.homeManager = {
    darwin = home;
    role-agent-host = home;
  };
}
