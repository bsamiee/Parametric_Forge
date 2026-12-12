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

      baseStrict = {
        DevicePolicy = "closed";
        LockPersonality = true;
        NoNewPrivileges = true;
        PrivateDevices = true;
        PrivateIPC = true;
        PrivateTmp = true;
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
        RestrictNamespaces = true;
        RestrictRealtime = true;
        RestrictSUIDSGID = true;
        SystemCallArchitectures = "native";
        UMask = "0077";
      };

      profileTable = {
        none = { };
        strict = baseStrict // {
          CapabilityBoundingSet = "";
          PrivateNetwork = true;
          PrivateUsers = true;
          RestrictAddressFamilies = [ "none" ];
          SystemCallFilter = [
            "@system-service"
            "~@privileged"
            "~@resources"
          ];
        };
        network = baseStrict // {
          CapabilityBoundingSet = "";
          PrivateUsers = true;
          RestrictAddressFamilies = [
            "AF_INET"
            "AF_INET6"
            "AF_UNIX"
          ];
          SystemCallFilter = [
            "@system-service"
            "~@privileged"
            "~@resources"
          ];
        };
        bind-privileged = baseStrict // {
          AmbientCapabilities = [ "CAP_NET_BIND_SERVICE" ];
          CapabilityBoundingSet = [ "CAP_NET_BIND_SERVICE" ];
          PrivateUsers = false;
          RestrictAddressFamilies = [
            "AF_INET"
            "AF_INET6"
            "AF_UNIX"
            "AF_NETLINK"
          ];
          SystemCallFilter = [
            "@system-service"
            "~@privileged"
            "~@resources"
          ];
        };
        oneshot = baseStrict // {
          CapabilityBoundingSet = "";
          PrivateUsers = true;
          RestrictAddressFamilies = [
            "AF_INET"
            "AF_INET6"
            "AF_UNIX"
          ];
          SystemCallFilter = [
            "@system-service"
            "~@privileged"
          ];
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
          caps = if h.capabilities != null then h.capabilities else base.CapabilityBoundingSet or "";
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
            privatePids = mkOption {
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
            addressFamilies = mkOption {
              type = types.nullOr (types.listOf types.str);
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
              // lib.optionalAttrs h.privatePids { PrivatePIDs = true; }
              // lib.optionalAttrs (h.privateTmp != null) { PrivateTmp = h.privateTmp; }
              // lib.optionalAttrs (h.privateUsers != null) { PrivateUsers = h.privateUsers; }
              // lib.optionalAttrs (h.addressFamilies != null) {
                RestrictAddressFamilies = h.addressFamilies;
              }
            ))
            // lib.optionalAttrs (h.readWritePaths != [ ]) {
              ReadWritePaths = h.readWritePaths;
            }
          );
        };

      # --- [SECURITY_AUDIT]

      auditedUnits =
        config.systemd.services
        |> lib.filterAttrs (_: svc: (svc.hardening.maxExposure or null) != null)
        |> lib.mapAttrs (_: svc: svc.hardening.maxExposure);

      unitRows = lib.concatMapAttrsStringSep "\n" (u: l: "${u}\t${toString l}") auditedUnits;

      auditScript = pkgs.writeShellApplication {
        name = "systemd-security-audit";
        runtimeInputs = [ config.systemd.package ];
        text = ''
          status=0
          while IFS=$'\t' read -r unit limit; do
            [[ -n $unit ]] || continue
            systemctl cat "$unit.service" >/dev/null 2>&1 || continue
            if ! out=''${ systemd-analyze security --no-pager --threshold="$limit" "$unit.service" 2>&1; }; then
              printf 'FAIL %s.service exceeded threshold %d.%d (%s/100)\n%s\n' \
                "$unit" "$(( limit / 10 ))" "$(( limit % 10 ))" "$limit" "$out" >&2
              status=1
            fi
          done <<<${lib.escapeShellArg unitRows}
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

      # --- [SYSTEMD]

      config.systemd.enableStrictShellChecks = mkDefault true;
    };
}
