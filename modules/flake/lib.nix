{
  config,
  lib,
  self,
  ...
}:
let
  inherit (config.local) org;
  pkgDir = ../../packages;

  mkStampGate =
    { name, sigExpr }:
    let
      v = "_${lib.replaceStrings [ "-" ] [ "_" ] name}";
      stamp = "/var/db/nix-darwin-${name}.stamp";
    in
    lib.mkMerge [
      (lib.mkBefore ''
        ${v}_sig=${sigExpr}
        ${v}_prev=""
        if [[ -f ${stamp} ]]; then
          IFS= read -r ${v}_prev <"${stamp}" || true
        fi
        if [[ -z ''$${v}_sig || ''$${v}_prev != "''$${v}_sig" ]]; then
      '')
      (lib.mkOrder 2000 ''
          ${v}_sig=${sigExpr}
          if [[ -n ''$${v}_sig ]]; then
            printf '%s\n' "''$${v}_sig" >"${stamp}"
          else
            rm -f "${stamp}"
          fi
        fi
      '')
    ];

  darwinJob =
    {
      name,
      argv,
      logDir ? "/var/log",
      reverseDns ? org.reverseDns,
      lowPriority ? true,
      extra ? { },
    }:
    let
      logPath = "${logDir}/${name}.log";
    in
    {
      serviceConfig = {
        Label = "${reverseDns}.${name}";
        ProgramArguments = argv;
        ProcessType = "Background";
        StandardOutPath = logPath;
        StandardErrorPath = logPath;
      }
      // lib.optionalAttrs lowPriority {
        LowPriorityIO = true;
        LowPriorityBackgroundIO = true;
      }
      // extra;
    };

  mkUserService =
    {
      config,
      pkgs,
      reverseDns ? org.reverseDns,
    }:
    {
      name,
      argv,
      description ? name,
      daily ? null,
      lowPriority ? false,
      darwin ? { },
      systemd ? { },
    }:
    let
      inherit (pkgs.stdenv.hostPlatform) isDarwin isLinux;
      isDaemon = daily == null;
      pad2 = lib.fixedWidthNumber 2;
      escapeSystemdExecArgs = lib.concatMapStringsSep " " (
        arg: lib.replaceStrings [ "%" "$" ] [ "%%" "$$" ] (builtins.toJSON (toString arg))
      );
    in
    {
      launchd.agents.${name} = lib.mkIf isDarwin {
        enable = true;
        waitForNixStore = false;
        config = {
          Label = "${reverseDns}.${name}";
          ProgramArguments = argv;
          ProcessType = "Background";
        }
        // lib.optionalAttrs isDaemon {
          RunAtLoad = true;
          KeepAlive = true;
        }
        // lib.optionalAttrs (!isDaemon) {
          StartCalendarInterval = [
            {
              Hour = daily.hour;
              Minute = daily.minute;
            }
          ];
          StandardOutPath = "${config.home.homeDirectory}/Library/Logs/${name}.log";
          StandardErrorPath = "${config.home.homeDirectory}/Library/Logs/${name}.log";
        }
        // lib.optionalAttrs lowPriority {
          LowPriorityIO = true;
          LowPriorityBackgroundIO = true;
        }
        // darwin;
      };

      systemd.user = lib.mkIf isLinux (
        {
          services.${name} = {
            Unit.Description = description;
            Service = {
              ExecStart = escapeSystemdExecArgs argv;
            }
            // lib.optionalAttrs (!isDaemon) {
              Type = "oneshot";
            }
            // lib.optionalAttrs isDaemon {
              Restart = "always";
              RestartSec = 5;
            }
            // lib.optionalAttrs lowPriority {
              Nice = 10;
              IOSchedulingClass = "idle";
            }
            // systemd;
          }
          // lib.optionalAttrs isDaemon {
            Install.WantedBy = [ "default.target" ];
          };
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

  pkgFor =
    pkgs: name:
    if (pkgs.local ? ${name}) && lib.meta.availableOn pkgs.stdenv.hostPlatform pkgs.local.${name} then
      pkgs.local.${name}
    else
      pkgs.${name};

  localPackageNames =
    lib.filesystem.packagesFromDirectoryRecursive {
      callPackage = _: _: null;
      directory = pkgDir;
    }
    |> builtins.attrNames;

  localPkgDeps =
    knownSet: name:
    let
      file = pkgDir + "/${name}.nix";
      pkgFile = pkgDir + "/${name}/package.nix";
      target =
        if builtins.pathExists file then
          file
        else if builtins.pathExists pkgFile then
          pkgFile
        else
          null;
    in
    if target == null then
      [ ]
    else
      target
      |> import
      |> builtins.functionArgs
      |> builtins.attrNames
      |> lib.filter (arg: arg != name && knownSet ? ${arg});

  ciRunnerFor = {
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
      cfg = ciRunnerFor.${system} or (throw "mkCiChains: unsupported system ${system}");
      isDarwin = lib.hasSuffix "-darwin" system;
      plat = lib.systems.elaborate system;
      rawAvailable = lib.filterAttrs (
        n: p:
        !(lib.hasPrefix "vm-" n)
        && !(p.passthru.ciSkip or false)
        && (
          lib.meta.availableOn plat p || lib.any (x: lib.elem x lib.platforms.wasi) (p.meta.platforms or [ ])
        )
      ) packages;
      allDepsOf = localPkgDeps packages;
      isAvail = lib.fix (check: n: (rawAvailable ? ${n}) && lib.all check (allDepsOf n));
      available = lib.filterAttrs (n: _: isAvail n) rawAvailable;
      names = builtins.attrNames available;
      depsOf = localPkgDeps available;
      weightOf = n: available.${n}.passthru.ciWeight or 2;
      neighbors = lib.genAttrs names (
        n: lib.unique (depsOf n ++ lib.filter (m: lib.elem n (depsOf m)) names)
      );
      bfs =
        visited: queue:
        if queue == [ ] then
          visited
        else
          let
            h = builtins.head queue;
            t = builtins.tail queue;
            next = lib.filter (x: !(lib.elem x visited) && !(lib.elem x t)) neighbors.${h};
          in
          bfs (visited ++ [ h ]) (t ++ next);
      components =
        builtins.foldl' (
          acc: n:
          if lib.any (c: lib.elem n c.topo) acc then
            acc
          else
            let
              members = bfs [ ] [ n ];
              topo = (lib.toposort (a: b: lib.elem a (depsOf b)) members).result;
              weight = builtins.foldl' (s: m: s + weightOf m) 0 topo;
            in
            acc ++ [ { inherit topo weight; } ]
        ) [ ] names
        |> lib.sort (
          a: b: a.weight > b.weight || (a.weight == b.weight && builtins.head a.topo < builtins.head b.topo)
        );
      nBins = lib.min cfg.maxBins (builtins.length components);
      initBins = builtins.genList (_: {
        packages = [ ];
        weight = 0;
      }) nBins;
      packed = builtins.foldl' (
        bins: comp:
        let
          indexed = lib.imap0 (i: b: {
            inherit i;
            inherit (b) weight;
          }) bins;
          bestIdx =
            (builtins.foldl' (a: b: if b.weight < a.weight then b else a) (builtins.head indexed) (
              builtins.tail indexed
            )).i;
        in
        lib.imap0 (
          i: b:
          if i == bestIdx then
            {
              packages = b.packages ++ comp.topo;
              weight = b.weight + comp.weight;
            }
          else
            b
        ) bins
      ) initBins components;
    in
    packed
    |> lib.filter (b: b.packages != [ ])
    |> map (
      b:
      let
        headPkg = builtins.head b.packages;
        count = builtins.length b.packages;
        maxWeight = builtins.foldl' lib.max 0 (map weightOf b.packages);
      in
      {
        name = "${if isDarwin then "darwin" else system}/${headPkg}${
          lib.optionalString (count > 1) "+${toString (count - 1)}"
        }";
        inherit system;
        inherit (cfg) runner;
        inherit (b) weight;
        max_jobs =
          if count == 1 || maxWeight >= 20 then
            1
          else if maxWeight >= 8 then
            2
          else
            3;
        reclaim = isDarwin && maxWeight >= 20;
        timeout = lib.max 25 (lib.min 90 (b.weight + 25));
        packages = map (p: {
          name = p;
          outputs = map (o: (builtins.getAttr o available.${p}).outPath) (
            available.${p}.meta.outputsToInstall or [ "out" ]
          );
        }) b.packages;
      }
    );

  helpers = {
    inherit
      mkStampGate
      darwinJob
      mkUserService
      pkgFor
      localPackageNames
      localPkgDeps
      mkCiChains
      ;
  };
in
{
  options.local.lib = lib.mkOption {
    type = lib.types.attrsOf lib.types.anything;
    default = { };
  };

  config = {
    local.lib = helpers;

    flake.lib = config.local.lib // {
      ciPlan.chains = lib.concatMap (s: mkCiChains s (self.packages.${s} or { })) config.systems;
    };
  };
}
