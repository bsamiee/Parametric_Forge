{
  aspects,
  mkDerived,
  ...
}:
{

  # --- [BASE] ---------------------------------------------------------------------------

  flake.modules.nixos.base = {
    imports = [ aspects.nixos.systemd-hardening ];
  };

  # --- [SYSTEMD_HARDENING] --------------------------------------------------------------

  flake.modules.nixos.systemd-hardening =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (lib)
        mkDefault
        mkIf
        mkOption
        mkOverride
        types
        ;

      # --- [PROFILES]

      baseSandbox = {
        CapabilityBoundingSet = "";
        DevicePolicy = "closed";
        LockPersonality = true;
        NoNewPrivileges = true;
        PrivateDevices = true;
        PrivateIPC = true;
        PrivateTmp = true;
        PrivateUsers = true;
        ProcSubset = "pid";
        ProtectClock = true;
        ProtectControlGroups = "strict";
        ProtectHome = true;
        ProtectHostname = true;
        ProtectKernelLogs = true;
        ProtectKernelModules = true;
        ProtectKernelTunables = true;
        ProtectProc = "invisible";
        ProtectSystem = "strict";
        RemoveIPC = true;
        RestrictAddressFamilies = [
          "AF_INET"
          "AF_INET6"
          "AF_UNIX"
        ];
        RestrictNamespaces = true;
        RestrictRealtime = true;
        RestrictSUIDSGID = true;
        SystemCallArchitectures = "native";
        SystemCallFilter = [
          "@system-service"
          "~@privileged"
          "~@resources"
        ];
        UMask = "0077";
      };

      profileTable = {
        none = { };
        strict = baseSandbox // {
          PrivateNetwork = true;
          RestrictAddressFamilies = [ "none" ];
        };
        network = baseSandbox;
        bind-privileged = baseSandbox // {
          AmbientCapabilities = [ "CAP_NET_BIND_SERVICE" ];
          CapabilityBoundingSet = [ "CAP_NET_BIND_SERVICE" ];
          PrivateUsers = false;
          RestrictAddressFamilies = baseSandbox.RestrictAddressFamilies ++ [ "AF_NETLINK" ];
        };
        oneshot = baseSandbox // {
          SystemCallFilter = lib.remove "~@resources" baseSandbox.SystemCallFilter;
        };
      };

      # --- [SERVICE_EXTENSION]

      # Priority 90 overrides upstream priority-100 defaults while yielding to mkForce (50)
      override90 = mkOverride 90;

      hardeningModule =
        { config, ... }:
        let
          h = config.hardening;
          base = profileTable.${h.profile};
          syscalls = (base.SystemCallFilter or [ ]) ++ h.extraSyscalls;
          caps = lib.defaultTo (base.CapabilityBoundingSet or "") h.capabilities;
        in
        {
          options.hardening = {
            profile = mkOption {
              type = types.enum (lib.attrNames profileTable);
              default = "none";
            };
            dynamicUser = mkOption {
              type = types.bool;
              default = false;
            };
            memoryDenyWriteExecute = mkOption {
              type = types.bool;
              default = false;
            };
            privateTmp = mkOption {
              type = types.nullOr (
                types.enum [
                  true
                  false
                  "disconnected"
                ]
              );
              default = null;
            };
            privateUsers = mkOption {
              type = types.nullOr types.bool;
              default = null;
            };
            capabilities = mkOption {
              type = types.nullOr (types.either types.str (types.listOf types.str));
              default = null;
            };
            extraSyscalls = mkOption {
              type = types.listOf types.str;
              default = [ ];
            };
            readWritePaths = mkOption {
              type = types.listOf types.str;
              default = [ ];
            };
            maxExposure = mkOption {
              type = types.nullOr (types.ints.between 0 100);
              default = if h.profile == "none" then null else 25;
            };
          };

          config.serviceConfig = mkIf (h.profile != "none") (
            (lib.mapAttrs (_: override90) (
              base
              // {
                CapabilityBoundingSet = caps;
                SystemCallFilter = syscalls;
              }
              // lib.optionalAttrs h.dynamicUser { DynamicUser = true; }
              // lib.optionalAttrs h.memoryDenyWriteExecute { MemoryDenyWriteExecute = true; }
              // lib.optionalAttrs (h.privateTmp != null) { PrivateTmp = h.privateTmp; }
              // lib.optionalAttrs (h.privateUsers != null) { PrivateUsers = h.privateUsers; }
            ))
            // lib.optionalAttrs (h.readWritePaths != [ ]) {
              ReadWritePaths = h.readWritePaths;
            }
          );
        };

      # --- [SECURITY_AUDIT]

      auditedUnits =
        config.systemd.services
        |> lib.attrValues
        |> lib.filter (svc: svc.enable && svc.hardening.maxExposure != null)
        |> lib.groupBy (svc: toString svc.hardening.maxExposure);

      auditScript = pkgs.writeShellApplication {
        name = "systemd-security-audit";
        runtimeInputs = [ config.systemd.package ];
        text = ''
          status=0
          ${lib.concatMapAttrsStringSep "\n" (
            limit: units:
            let
              services = lib.escapeShellArgs (lib.catAttrs "name" units);
            in
            ''
              out=''${ systemd-analyze security --no-pager --threshold=${limit} ${services} 2>&1; } || {
                printf 'Systemd security audit failed at threshold %s/100\n%s\n' ${limit} "$out" >&2
                status=1
              }
            ''
          ) auditedUnits}
          exit "$status"
        '';
      };
    in
    {

      # --- [OPTIONS]

      options.systemd.services = mkOption {
        type = types.attrsOf (types.submodule hardeningModule);
      };
      options.local.systemd.securityAudit = mkDerived types.package auditScript;

      # --- [PACKAGES]

      config.environment.systemPackages = mkIf (auditedUnits != { }) [ auditScript ];

      # --- [SYSTEMD]

      config.systemd.enableStrictShellChecks = mkDefault true;
    };
}
