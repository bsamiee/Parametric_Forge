{
  config,
  lib,
  self,
  ...
}:
let
  inherit (config.local) org;

  # --- [STAMP_GATE] ---------------------------------------------------------------------
  mkStampGate =
    {
      name,
      sigExpr,
      bypass ? null,
      order ? {
        open = 500;
        close = 2000;
      },
    }:
    let
      v = "_${lib.replaceStrings [ "-" ] [ "_" ] name}";
      stamp = "/var/db/nix-darwin-${name}.stamp";
      forced = lib.optionalString (bypass != null) "${bypass} || ";
    in
    lib.mkMerge [
      (lib.mkOrder order.open ''
        ${v}_sig=${sigExpr}
        ${v}_prev=""
        if [[ -f ${stamp} ]]; then
          IFS= read -r ${v}_prev <"${stamp}" || true
        fi
        if ${forced}[[ -z ''$${v}_sig || ''$${v}_prev != "''$${v}_sig" ]]; then
      '')
      (lib.mkOrder order.close ''
          ${v}_sig=${sigExpr}
          ${forced}if [[ -n ''$${v}_sig ]]; then
            printf '%s\n' "''$${v}_sig" >"${stamp}"
          else
            rm -f "${stamp}"
          fi
        fi
      '')
    ];

  # --- [LAUNCHD] ------------------------------------------------------------------------
  launchdJob =
    {
      name,
      argv,
      logDir ? null,
      lowPriority ? false,
      extra ? { },
    }:
    {
      Label = "${org.reverseDns}.${name}";
      ProgramArguments = argv;
      ProcessType = "Background";
    }
    // lib.optionalAttrs (logDir != null) {
      StandardOutPath = "${logDir}/${name}.log";
      StandardErrorPath = "${logDir}/${name}.log";
    }
    // lib.optionalAttrs lowPriority {
      LowPriorityIO = true;
      LowPriorityBackgroundIO = true;
    }
    // extra;

  # --- [USER_SERVICES] ------------------------------------------------------------------
  mkUserService =
    {
      name,
      argv,
      description ? name,
      daily ? null,
      lowPriority ? false,
    }:
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (pkgs.stdenv.hostPlatform) isDarwin isLinux;
      isDaemon = daily == null;
      pad2 = lib.fixedWidthNumber 2;
    in
    {
      launchd.agents.${name} = lib.mkIf isDarwin {
        enable = true;
        waitForNixStore = false;
        config = launchdJob {
          inherit name argv lowPriority;
          logDir = if isDaemon then null else "${config.home.homeDirectory}/Library/Logs";
          extra =
            if isDaemon then
              {
                RunAtLoad = true;
                KeepAlive = true;
              }
            else
              {
                StartCalendarInterval = [
                  {
                    Hour = daily.hour;
                    Minute = daily.minute;
                  }
                ];
              };
        };
      };

      systemd.user = lib.mkIf isLinux (
        {
          services.${name} = {
            Unit.Description = description;
            Service = {
              ExecStart = lib.hm.strings.escapeSystemdExecArgs argv;
            }
            // (
              if isDaemon then
                {
                  Restart = "always";
                  RestartSec = 5;
                }
              else
                { Type = "oneshot"; }
            )
            // lib.optionalAttrs lowPriority {
              Nice = 10;
              IOSchedulingClass = "idle";
            };
          }
          // lib.optionalAttrs isDaemon { Install.WantedBy = [ "default.target" ]; };
        }
        // lib.optionalAttrs (!isDaemon) {
          timers.${name} = {
            Unit.Description = "${description} timer";
            Timer = {
              OnCalendar = "*-*-* ${pad2 daily.hour}:${pad2 daily.minute}:00";
              Persistent = true;
            };
            Install.WantedBy = [ "timers.target" ];
          };
        }
      );
    };

  # --- [LOCAL_PACKAGES] -----------------------------------------------------------------
  localPackageFiles = lib.filesystem.packagesFromDirectoryRecursive {
    callPackage = lib.const;
    directory = ../../packages;
  };
  localPkgDeps =
    known: name:
    lib.optionals (localPackageFiles ? ${name}) (
      import localPackageFiles.${name}
      |> builtins.functionArgs
      |> lib.attrNames
      |> lib.filter (arg: arg != name && known ? ${arg})
    );
  isAvailable =
    platform: pkg:
    lib.meta.availableOn platform pkg
    || lib.any (lib.flip lib.elem lib.platforms.wasi) (pkg.meta.platforms or [ ]);

  # --- [CI_PLAN] ------------------------------------------------------------------------
  ciRunners = {
    aarch64-darwin = {
      runner = "macos-26";
      maxBins = 7;
    };
    aarch64-linux = {
      runner = "ubuntu-26.04-arm";
      maxBins = 3;
    };
    x86_64-linux = {
      runner = "ubuntu-26.04";
      maxBins = 3;
    };
  };

  mkCiChains =
    system: packages:
    let
      inherit (ciRunners.${system}) runner maxBins;
      isDarwin = lib.hasSuffix "-darwin" system;
      candidates = lib.filterAttrs (
        _: p: (p.meta.hydraPlatforms or null) != [ ] && isAvailable (lib.systems.elaborate system) p
      ) packages;
      isBuildable = n: candidates ? ${n} && lib.all isBuildable (localPkgDeps packages n);
      available = lib.filterAttrs (n: _: isBuildable n) candidates;
      depsOf = localPkgDeps available;
      weightOf = n: available.${n}.passthru.ciWeight or 2;
      names = lib.attrNames available;
      neighbors = lib.genAttrs names (n: depsOf n ++ lib.filter (m: lib.elem n (depsOf m)) names);
      componentOf =
        n:
        builtins.genericClosure {
          startSet = [ { key = n; } ];
          operator = { key }: map (key: { inherit key; }) neighbors.${key};
        }
        |> map (c: c.key);
      components =
        names
        |> lib.groupBy (n: componentOf n |> lib.sort lib.lessThan |> lib.head)
        |> lib.mapAttrsToList (
          root: _:
          let
            members = componentOf root;
          in
          {
            topo = (lib.toposort (a: b: lib.elem a (depsOf b)) members).result;
            weight = lib.foldl' (sum: m: sum + weightOf m) 0 members;
          }
        )
        |> lib.sort (
          a: b: a.weight > b.weight || (a.weight == b.weight && lib.head a.topo < lib.head b.topo)
        );
      bins =
        lib.foldl'
          (
            bins: comp:
            let
              lightest = lib.foldl' (
                best: i: if (lib.elemAt bins i).weight < (lib.elemAt bins best).weight then i else best
              ) 0 (lib.range 0 (lib.length bins - 1));
            in
            lib.imap0 (
              i: bin:
              if i == lightest then
                {
                  packages = bin.packages ++ comp.topo;
                  weight = bin.weight + comp.weight;
                }
              else
                bin
            ) bins
          )
          (lib.replicate (lib.min maxBins (lib.length components)) {
            packages = [ ];
            weight = 0;
          })
          components;
    in
    bins
    |> lib.filter (bin: bin.packages != [ ])
    |> map (
      bin:
      let
        count = lib.length bin.packages;
        maxWeight = lib.foldl' lib.max 0 (map weightOf bin.packages);
      in
      {
        name = "${if isDarwin then "darwin" else system}/${lib.head bin.packages}${
          lib.optionalString (count > 1) "+${toString (count - 1)}"
        }";
        inherit system runner;
        inherit (bin) weight;
        max_jobs =
          if count == 1 || maxWeight >= 20 then
            1
          else if maxWeight >= 8 then
            2
          else
            3;
        reclaim = isDarwin && maxWeight >= 20;
        timeout = lib.min 90 (bin.weight + 25);
        packages = map (p: {
          name = p;
          outputs = map (o: available.${p}.${o}.outPath) (available.${p}.meta.outputsToInstall or [ "out" ]);
        }) bin.packages;
      }
    );
in
{
  options.local.lib = lib.mkOption { type = lib.types.attrsOf lib.types.raw; };

  config = {
    local.lib = {
      inherit
        mkStampGate
        launchdJob
        mkUserService
        localPkgDeps
        isAvailable
        ;
      localPackageNames = lib.attrNames localPackageFiles;
    };

    flake.lib.ciPlan.chains = lib.concatMap (
      system: mkCiChains system self.packages.${system}
    ) config.systems;
  };
}
