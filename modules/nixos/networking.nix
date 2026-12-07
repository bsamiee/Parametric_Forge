{
  flake.modules.nixos.base =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (config.local) host;
      ts = host.tailscale;
      useTailscale = ts.mode == "daemon";
      useTailscaleSsh = useTailscale && ts.sshServer;
      hasAuthKey = useTailscale && ts.authKeyFile != null;
    in
    {
      # --- [FIREWALL]
      networking = {
        nftables.enable = true;
        firewall.trustedInterfaces = lib.optional useTailscale config.services.tailscale.interfaceName;
      };

      # --- [TAILSCALE]
      services = {
        tailscale = lib.mkIf useTailscale (
          {
            enable = true;
            openFirewall = true;
            extraUpFlags =
              lib.optional ts.sshServer "--ssh"
              ++ lib.optional (ts.tags != [ ]) "--advertise-tags=${lib.concatStringsSep "," ts.tags}";
          }
          // lib.optionalAttrs (ts.authKeyFile != null) { inherit (ts) authKeyFile; }
          // lib.optionalAttrs ts.ephemeral { authKeyParameters.ephemeral = true; }
        );

        openssh.enable = !useTailscaleSsh;
      };

      # Guard autoconnect on key presence and scrub one-time enrolment keys after first join.
      systemd.services.tailscaled-autoconnect = lib.mkIf hasAuthKey {
        unitConfig.ConditionPathExists = config.services.tailscale.authKeyFile;
        serviceConfig.ExecStartPost = lib.mkIf (
          !ts.ephemeral
        ) "+${pkgs.coreutils}/bin/rm -f ${lib.escapeShellArg config.services.tailscale.authKeyFile}";
      };
    };
}
