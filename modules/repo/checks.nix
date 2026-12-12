{
  config,
  inputs,
  lib,
  localPackageNames,
  mkChords,
  self,
  ...
}:
let
  flakeConfig = config;
  inherit (flakeConfig.local) manifest;
  inherit (self) darwinConfigurations nixosConfigurations;
  configurations = darwinConfigurations // nixosConfigurations;
  hmConfigurations = lib.filterAttrs (_: hasHm) configurations;

  # --- [SOURCES] ------------------------------------------------------------------------

  root = ../..;
  srcOf =
    filesets:
    lib.fileset.toSource {
      inherit root;
      fileset = lib.fileset.unions filesets;
    };
  withExt = ext: lib.fileset.fileFilter (f: f.hasExt ext) root;
  nixFiles = withExt "nix";
  nixSources = srcOf [ nixFiles ];
  pySources = srcOf [
    (withExt "py")
    ../../ruff.toml
    ../../ty.toml
  ];
  relPath = p: lib.removePrefix "${toString root}/" (toString p);
  repoFiles = lib.filesystem.listFilesRecursive root |> map relPath;
  moduleFiles = lib.filter (lib.hasPrefix "modules/") repoFiles;
  codeFiles = moduleFiles ++ lib.filter (lib.hasPrefix "packages/") repoFiles;
  blenderDirs =
    moduleFiles
    |> lib.filter (p: lib.hasSuffix ".py" p && baseNameOf (dirOf p) == "blender")
    |> map dirOf
    |> lib.uniqueStrings;

  # --- [ASSERTIONS] ---------------------------------------------------------------------

  duplicates =
    xs:
    xs
    |> lib.groupBy lib.id
    |> lib.filterAttrs (_: g: builtins.length g > 1)
    |> lib.attrNames;
  expectEmpty = expr: {
    inherit expr;
    expected = if builtins.isAttrs expr then lib.mapAttrs (_: _: [ ]) expr else [ ];
  };
  checked =
    description: tests:
    builtins.seq (
      lib.debug.throwTestFailures {
        inherit description;
        failures = lib.debug.runTests tests;
      }
    );
  isSecretRcloneKey =
    k:
    k != "RCLONE_ASK_PASSWORD"
    && builtins.match ".*_(ACCESS_KEY_ID|KEY|ACCOUNT|TOKEN|PASSWORD)" k != null;
  rawRoot = builtins.unsafeDiscardStringContext (toString self);
  referencesCheckout = text: (builtins.getContext text) ? ${rawRoot};

  # --- [HOISTED_INVARIANTS] -------------------------------------------------------------

  sharedInvariantTests = {
    testPublicModules = {
      expr = self.outputs ? modules;
      expected = false;
    };

    testTemplateHygiene =
      let
        consumerInputs = [
          "crane"
          "flake-parts"
          "import-tree"
          "nix-wrapper-modules"
          "nixpkgs"
          "pyproject-nix"
          "rust-overlay"
          "self"
          "uv2nix"
        ];
        fleetInputs = lib.attrNames (removeAttrs inputs consumerInputs);
        stubs =
          template:
          (import (template.path + "/flake.nix")).inputs.platform.inputs
          |> lib.filterAttrs (_: v: v.follows or null == "")
          |> lib.attrNames;
      in
      expectEmpty (lib.attrNames (lib.filterAttrs (_: t: stubs t != fleetInputs) self.templates));

    testRepoHygiene =
      let
        nonDotRootDirs =
          builtins.readDir root
          |> lib.filterAttrs (n: t: t == "directory" && !lib.hasPrefix "." n)
          |> lib.attrNames;
        depth = p: lib.length (lib.splitString "/" p);
        stemOf = seg: if lib.hasPrefix "." seg then seg else lib.head (lib.splitString "." seg);
        bannedStems = [
          "common"
          "utils"
          "helpers"
          "misc"
          "drivers"
          "types"
          "core"
          "profile"
          "aspects"
          "outputs"
          "flake"
          "meta"
        ];
        parents =
          path:
          let
            dir = dirOf path;
          in
          lib.optionals (dir != ".") ([ dir ] ++ parents dir);
        dirs = lib.uniqueStrings (lib.concatMap parents codeFiles);
        children = lib.groupBy dirOf (dirs ++ codeFiles);
      in
      expectEmpty {
        rootDirs = lib.optional (
          nonDotRootDirs != [
            "modules"
            "packages"
          ]
        ) "got ${toString nonDotRootDirs}";
        defaultNix = lib.filter (p: baseNameOf p == "default.nix") repoFiles;
        strayEnvrc = lib.filter (p: baseNameOf p == ".envrc") repoFiles;
        nestedFlakeLocks = lib.filter (p: p != "flake.lock" && baseNameOf p == "flake.lock") repoFiles;
        nestedFlakeNix = lib.filter (
          p: p != "flake.nix" && baseNameOf p == "flake.nix" && !lib.hasPrefix "modules/_templates/" p
        ) repoFiles;
        tooDeepModules = lib.filter (p: depth p > 4) moduleFiles;
        tooDeepRepo = lib.filter (p: depth p > 5) repoFiles;
        singleChildDirs = lib.filter (
          d: d != "packages/zellij-statusbar/.cargo" && lib.length children.${d} == 1
        ) dirs;
        bannedNames = lib.filter (
          p:
          !(lib.hasPrefix "modules/_templates/" p && baseNameOf p == "flake.nix")
          && lib.elem (stemOf (baseNameOf p)) bannedStems
        ) (dirs ++ codeFiles);
      };

    testNoHardcodedProductIds =
      let
        hasSourceExt = p: builtins.match ".*\\.(nix|py|sh|rs|ts|m?js|lua|jq|rb|ya?ml)" p != null;
        dataFiles = [
          "modules/system/users.nix"
          "modules/macos/catalog.nix"
          "modules/repo/checks.nix"
        ];
        engineAllowlist = [
          "modules/apps/unreal.nix"
          "modules/packages/_manifest.nix"
        ];
        isHostData =
          p:
          lib.hasPrefix "modules/hosts/" p
          && !lib.elem p [
            "modules/hosts/hosts.nix"
            "modules/hosts/install.nix"
            "modules/hosts/probes.nix"
          ];
        targets =
          (codeFiles ++ lib.filter (lib.hasPrefix ".github/") repoFiles)
          |> lib.filter (
            p: hasSourceExt p && baseNameOf p != "pnpm-lock.yaml" && !lib.elem p dataFiles && !isHostData p
          );
        sources = lib.genAttrs targets (p: lib.toLower (builtins.readFile (root + "/${p}")));
        filesMatching =
          pattern: files:
          lib.attrNames (lib.filterAttrs (_: text: builtins.length (builtins.split pattern text) > 1) files);
        word = names: "(^|[^[:alnum:]_])(${names})([^[:alnum:]_]|$)";
      in
      expectEmpty {
        productLeaks = filesMatching "_forge|forge-|${word "forge|rasm|zirbana"}" sources;
        engineLeaks = filesMatching (word "unreal|epicgames") (removeAttrs sources engineAllowlist);
      };

    testFlakeLockHygiene = expectEmpty (
      self.lib.checkFlakeLock {
        lockFile = root + "/flake.lock";
        allowedExtraNixpkgs = [ "llm-agents" ];
        bannedInputs = [
          "flake-compat"
          "opnix"
          "pyproject-build-systems"
          "treefmt-nix"
        ];
      }
    );

    testNiks3PinPrefixDisjoint =
      let
        pins =
          lib.attrValues flakeConfig.local.users
          |> lib.concatMap (
            user:
            user.repositories
            |> lib.filterAttrs (_: repo: repo.ciCache.enable)
            |> lib.mapAttrsToList (
              repo: row:
              map (pin: {
                inherit repo;
                prefix = lib.removeSuffix "*" pin;
              }) ([ "${repo}-*" ] ++ row.ciCache.extraPins)
            )
            |> lib.concatLists
          );
      in
      expectEmpty (
        lib.cartesianProduct {
          a = pins;
          b = pins;
        }
        |> lib.filter ({ a, b }: a.repo != b.repo && lib.hasPrefix a.prefix b.prefix)
        |> map ({ a, b }: "${a.repo} (${a.prefix}*) overlaps ${b.repo} (${b.prefix}*)")
        |> lib.uniqueStrings
      );

    testInventoryContextFree =
      let
        inv = self.lib.inventory;
        invJson = builtins.toJSON inv;
        expectedKeys = [
          "applications"
          "ci"
          "hosts"
          "network"
          "packages"
          "users"
        ];
      in
      expectEmpty {
        hasContext = lib.optional (builtins.hasContext invJson) "flake.lib.inventory carries store context";
        missingKeys = lib.subtractLists (lib.attrNames inv) expectedKeys;
      };

    testChordsCollisions =
      let
        chords = mkChords { isDarwin = true; };
        zellijModes = flakeConfig.local.zellij.modes;
        bindArgs = lib.concatMap (n: n.bind._args or [ ]);
        weztermWord = lib.listToAttrs (map (m: lib.nameValuePair m.wez m.word) chords.modVocab);
        # WezTerm consumes its keys before Zellij in every mode, so they share each mode's key space
        weztermKeys = map (
          r: "${lib.concatMapStringsSep " " (m: weztermWord.${m}) (lib.splitString "|" r.mods)} ${r.key}"
        ) chords.wezterm.rows;
        canonicalKey =
          key:
          let
            parts = builtins.split "[[:space:]]+" key |> lib.filter (x: builtins.isString x && x != "");
            bare = lib.last parts;
            shifted = builtins.match "[A-Z]" bare != null;
            mods = lib.init parts |> map lib.toLower;
            keyName = if lib.toLower bare == "del" then "delete" else lib.toLower bare;
          in
          lib.concatStringsSep " " (
            lib.sort builtins.lessThan (lib.unique (mods ++ lib.optional shifted "shift")) ++ [ keyName ]
          );
        entryKeysFor =
          mode:
          chords.zellij.entryBinds
          |> lib.filter (n: !lib.elem mode n.shared_except._args)
          |> lib.concatMap (n: bindArgs n.shared_except._children);
        explicitKeys =
          mode:
          if mode == "normal" then
            bindArgs chords.zellij.normalBinds
          else
            lib.concatMap (r: r.keys or [ ]) zellijModes.${mode}.rows;
        # Shared Enter/Esc is a fallback for modes without an explicit rename or search action
        keysFor =
          mode:
          weztermKeys
          ++ lib.optionals (mode != "locked") (bindArgs chords.zellij.layerBinds)
          ++ entryKeysFor mode
          ++ explicitKeys mode;
      in
      expectEmpty {
        karabiner = duplicates (
          map (r: (builtins.head r.manipulators).from.key_code) chords.karabiner.rules
        );
        zellij = lib.concatMap (
          mode: duplicates (map canonicalKey (keysFor mode)) |> map (k: "${mode}: ${k}")
        ) ([ "normal" ] ++ lib.attrNames zellijModes);
      };
  }
  // lib.optionalAttrs (flakeConfig.local ? applications) {
    testApplicationCatalog =
      let
        siteApps = flakeConfig.local.applications;
        siteAppRows = lib.attrValues siteApps;
        localCaskStems =
          builtins.readDir (root + "/modules/macos/Casks")
          |> lib.attrNames
          |> lib.filter (lib.hasSuffix ".rb")
          |> map (lib.removeSuffix ".rb")
          |> lib.sort builtins.lessThan;
        declaredLocalCasks =
          siteApps
          |> lib.filterAttrs (_: a: a.localCask && a.cask != null)
          |> lib.mapAttrsToList (_: a: a.cask.name or a.cask)
          |> lib.sort builtins.lessThan;
      in
      expectEmpty {
        duplicateUtis = duplicates (lib.concatMap (a: a.utis) siteAppRows);
        duplicateExtensions = duplicates (lib.concatMap (a: a.extensions) siteAppRows);
        duplicateSchemes = duplicates (lib.concatMap (a: a.schemes) siteAppRows);
        duplicateBins = duplicates (lib.concatMap (a: lib.attrNames a.appBins) siteAppRows);
        duplicateIds = duplicates (lib.remove null (builtins.catAttrs "id" siteAppRows));
        duplicatePaths = duplicates (lib.remove null (builtins.catAttrs "path" siteAppRows));
        duplicateCasks = duplicates (
          map (cask: cask.name or cask) (lib.remove null (builtins.catAttrs "cask" siteAppRows))
        );
        localCaskDrift =
          lib.optional (localCaskStems != declaredLocalCasks)
            "disk=${lib.concatStringsSep "," localCaskStems} catalog=${lib.concatStringsSep "," declaredLocalCasks}";
        missingId =
          siteApps
          |> lib.filterAttrs (
            _: a:
            a.id == null
            && (
              a.sparkle
              || a.preventSleep
              || a.defaults != { }
              || a.utis != [ ]
              || a.extensions != [ ]
              || a.schemes != [ ]
              || a.appBins != { }
            )
          )
          |> lib.attrNames;
        missingPathForRelativeBin =
          siteApps
          |> lib.filterAttrs (
            _: a:
            a.path == null
            && a.copyApp == null
            && lib.any (rel: !lib.hasPrefix "/" rel) (lib.attrValues a.appBins)
          )
          |> lib.attrNames;
      };

    testCiNixConfParity = {
      expr = {
        nixVersion = self.lib.versions.nix;
        nixConf = self.lib.ciNixConf;
      };
      expected = lib.importJSON ../../.github/actions/nix-env/versions.json;
    };
  };

  # --- [ACTIVATION_SCRIPTS] -------------------------------------------------------------

  hmEvalOf =
    cfg: cfg.options.home-manager.users.valueMeta.attrs.${cfg.config.local.host.user}.configuration;
  hasHm = cfg: cfg.options ? home-manager && cfg.config.local.host.homeManager;
  hmEvaluations = lib.mapAttrs (_: hmEvalOf) hmConfigurations;
  isLocalDef = d: lib.hasPrefix rawRoot (builtins.unsafeDiscardStringContext d.file);
  localDefs = opt: lib.filter isLocalDef opt.definitionsWithLocations;
  mergedLocal =
    opt: (lib.modules.mergeDefinitions opt.loc opt.type (localDefs opt)).optionalValue.value or { };
  scriptFiles =
    prefix: ext: render:
    lib.mapAttrsToList (
      name: value:
      builtins.toFile "${prefix}-${name}.${ext}" (builtins.unsafeDiscardStringContext (render name value))
    );
  scriptTexts = prefix: scriptFiles prefix "sh" (_: lib.id);
  hmScripts =
    host: hm:
    let
      inherit (hm.options.home) activation;
      inherit (hm.config) local;
      env = local.envs.scripts or { };
      entryScript = name: entry: ''
        # shellcheck shell=bash
        run() { :; }
        verboseEcho() { :; }
        ${lib.optionalString (name != "stampStatInit") ''
          # shellcheck disable=SC2329
          _stamp_stat() { REPLY=""; }
        ''}
        DRY_RUN=""
        newGenPath=""
        : "$DRY_RUN" "$newGenPath"
        ${entry.data}
      '';
    in
    {
      local =
        scriptFiles "${host}-hm" "sh" entryScript ((activation.apply or lib.id) (mergedLocal activation))
        ++ scriptTexts "${host}-redeploy" (local.redeploy.package.passthru.remoteScripts or { })
        ++ scriptTexts host (builtins.intersectAttrs { agentEnvSh = null; } env);
      posix = scriptTexts host { inherit (local.shell) sessionEnvSh; };
      zsh = scriptFiles host "zsh" (_: lib.id) (builtins.intersectAttrs { zshHook = null; } env);
    };
  darwinScripts =
    host: cfg:
    let
      inherit (cfg.config.system) build;
      darwinTexts =
        removeAttrs cfg.options.system.activationScripts.valueMeta.attrs [ "script" ]
        |> lib.mapAttrs (_: a: a.configuration.options.text)
        |> (texts: texts // { checks = cfg.options.system.checks.text; })
        |> lib.mapAttrs (_: opt: localDefs opt |> map (d: d.value) |> lib.concatLines)
        |> lib.filterAttrs (_: text: text != "");
      darwinScript = name: text: ''
        # shellcheck shell=bash
        ${lib.optionalString (name != "preActivation") ''
          # shellcheck disable=SC2329
          _stamp_stat() { REPLY=""; }
          # shellcheck disable=SC2329
          _has_entries() { return 1; }
        ''}
        ${text}
      '';
      buildFiles = prefix: scriptFiles "${host}-${prefix}" "sh" (_: drv: drv.text);
    in
    {
      full = scriptTexts host {
        activate = cfg.config.system.activationScripts.script.text;
        activate-system = cfg.config.launchd.daemons.activate-system.script;
      };
      local =
        scriptFiles "${host}-darwin" "sh" darwinScript darwinTexts
        ++ buildFiles "vol" (build.darwinVolumeMounts or { })
        ++ buildFiles "boot" (build.darwinBootScripts or { });
    };
  nixosScripts = host: cfg: {
    full = scriptTexts host (
      lib.optionalAttrs (hasHm cfg) { activate = cfg.config.system.activationScripts.script; }
    );
    local = scriptFiles "${host}-preswitch" "sh" (_: text: "# shellcheck shell=bash\n${text}") (
      mergedLocal cfg.options.system.preSwitchChecks
    );
  };
  scripts =
    (
      lib.mapAttrsToList darwinScripts darwinConfigurations
      ++ lib.mapAttrsToList nixosScripts nixosConfigurations
      ++ lib.mapAttrsToList hmScripts hmEvaluations
    )
    |> lib.zipAttrsWith (_: lib.concatLists);

  # --- [HOISTED_EVAL] -------------------------------------------------------------------

  # Hoisted out of perSystem so nix flake check --all-systems evaluates every host and OS/HM invariant once
  sharedEvalJson =
    let
      nixosInv = self.lib.nixosInventory;
      nixosInvJson = builtins.toJSON nixosInv;
      routes =
        nixosInv
        |> lib.mapAttrsToList (
          machine: row:
          lib.mapAttrsToList (name: route: {
            inherit machine name;
            authority = lib.toLower route.host;
          }) row.routes
        )
        |> lib.concatLists;
      niks3Hosts = lib.filterAttrs (_: row: row.niks3Priority != null) nixosInv;
      expectedPriority = flakeConfig.local.network.caches.private.priority;
      hostProblems =
        check: hosts:
        lib.concatLists (
          lib.mapAttrsToList (host: cfg: map (problem: "${host}: ${problem}") (check cfg)) hosts
        );
      osEvalTests = {
        testFleetRouting = expectEmpty {
          context = lib.optional (builtins.hasContext nixosInvJson) "nixosInventory carries store context";
          duplicateServices = duplicates (builtins.catAttrs "name" routes);
          duplicateAuthorities =
            routes
            |> lib.groupBy (r: r.authority)
            |> lib.filterAttrs (_: owners: lib.length owners > 1)
            |> lib.mapAttrsToList (
              authority: owners:
              "${authority}: ${lib.concatMapStringsSep ", " (r: "${r.machine}/${r.name}") owners}"
            );
          unserved = lib.subtractLists (builtins.catAttrs "name" routes) (
            lib.attrNames flakeConfig.local.network.services
          );
          cachePriority =
            lib.optional (niks3Hosts == { }) "no niks3 host found"
            ++ (lib.mapAttrsToList
              (
                host: row:
                "${host}: priority=${toString row.niks3Priority} (expected ${toString expectedPriority} > 40)"
              )
              (lib.filterAttrs (_: r: r.niks3Priority != expectedPriority || r.niks3Priority <= 40) niks3Hosts)
            );
        };

        testRcloneHmNoStoreSecrets = expectEmpty (
          hostProblems (
            hm: lib.filter isSecretRcloneKey hm.config.local.rclone.package.passthru.envKeys
          ) hmEvaluations
        );

        testDarwinApplicationBins = expectEmpty (
          hostProblems (
            hm:
            duplicates (lib.concatMap (a: lib.attrNames a.bins) (lib.attrValues hm.config.local.applications))
          ) (lib.intersectAttrs darwinConfigurations hmEvaluations)
        );

        testDarwinSpotlightPaths = expectEmpty (
          hostProblems (
            cfg:
            cfg.config.local.spotlight.exclusions
            |> lib.filter (
              path:
              let
                bytes = builtins.stringLength "/System/Volumes/Data${path}" + 1;
              in
              bytes > 1024 || builtins.bitAnd bytes 128 != 0
            )
          ) darwinConfigurations
        );

        testDarwinVolumes = expectEmpty (
          hostProblems (
            cfg:
            let
              inherit (cfg.config.local.darwin) volumes;
              mounts = builtins.catAttrs "mountPoint" (lib.attrValues volumes);
            in
            map (path: "duplicate mount point ${path}") (duplicates mounts)
            ++ (
              volumes
              |> lib.filterAttrs (
                _: v: v.synthetic == null && (!lib.hasPrefix "/" v.mountPoint || v.mountPoint == "/")
              )
              |> lib.mapAttrsToList (
                name: v: "${name}: mount point ${v.mountPoint} must be an absolute non-root path"
              )
            )
          ) darwinConfigurations
        );

        testDarwinChecksAfterOrder = expectEmpty (
          hostProblems (
            cfg:
            let
              files =
                builtins.catAttrs "file" cfg.options.system.checks.text.definitionsWithLocations
                |> map (f: lib.head (lib.splitString ", via option " f));
              gates = lib.remove null (
                lib.imap0 (i: f: if f == toString ../system/darwin.nix then i else null) files
              );
            in
            if lib.length gates == 2 then
              files
              |> lib.take (lib.last gates)
              |> lib.drop (lib.head gates + 1)
              |> lib.filter (
                f: !lib.hasSuffix "/modules/users" f && !lib.hasSuffix "/modules/system/applications.nix" f
              )
              |> map (f: "unexpected check inside users gate: ${f}")
            else
              [ "expected two Darwin user-check gate definitions, found ${toString (lib.length gates)}" ]
          ) darwinConfigurations
        );

        testDarwinLaunchdWait4Path = expectEmpty (
          hostProblems (
            cfg:
            cfg.config.launchd.daemons
            |> lib.filterAttrs (
              _: d:
              let
                inherit (d) serviceConfig;
                arguments = lib.defaultTo [ ] (serviceConfig.ProgramArguments or null);
                program = lib.defaultTo (lib.head (arguments ++ [ "" ])) (serviceConfig.Program or null);
              in
              lib.hasPrefix "/nix/store/" program
            )
            |> lib.attrNames
          ) darwinConfigurations
        );

        testNixosHardeningInvariants =
          let
            hasCustomActivation =
              cfg:
              let
                opt = cfg.options.system.activationScripts;
                localScripts = mergedLocal opt;
              in
              cfg.config.system.nixos-init.enable && removeAttrs localScripts [ "script" ] != { };
            required = {
              ProtectSystem = "strict";
              NoNewPrivileges = true;
              SystemCallArchitectures = "native";
            };
            hardeningViolations =
              cfg:
              hostProblems (
                s:
                let
                  sc = s.serviceConfig;
                in
                lib.mapAttrsToList (name: value: "${name} != ${builtins.toJSON value}") (
                  lib.filterAttrs (name: value: (sc.${name} or null) != value) required
                )
                ++ map (name: "duplicate ${name}") (
                  lib.filter (name: duplicates (lib.toList (sc.${name} or [ ])) != [ ]) [
                    "ReadWritePaths"
                    "SystemCallFilter"
                  ]
                )
              ) (lib.filterAttrs (_: s: (s.hardening.profile or "none") != "none") cfg.config.systemd.services);
            serverViolations =
              cfg:
              let
                enabledWrappers = cfg.config.security.wrappers |> lib.filterAttrs (_: w: w.enable) |> lib.attrNames;
                bannedWrappers = lib.intersectLists enabledWrappers [
                  "chsh"
                  "fusermount3"
                  "passwd"
                  "sudo"
                  "sudoedit"
                ];
              in
              lib.optionals (lib.elem "server" cfg.config.local.host.roles) (
                lib.optional (!cfg.config.system.tools.nixos-version.enable) "nixos-version disabled"
                ++ lib.optional cfg.config.security.sudo.enable "security.sudo enabled"
                ++ map (w: "unexpected SUID wrapper ${w}") bannedWrappers
              );
          in
          expectEmpty {
            nixosInitActivation = lib.attrNames (lib.filterAttrs (_: hasCustomActivation) nixosConfigurations);
            hardening = hostProblems hardeningViolations nixosConfigurations;
            servers = hostProblems serverViolations nixosConfigurations;
          };
      };
    in
    checked "OS/HM eval invariants" osEvalTests (
      builtins.toJSON {
        hosts = lib.intersectAttrs configurations self.lib.drvPaths.hosts;
        inherit (self.lib.drvPaths) probes;
        nixosInventory = nixosInv;
      }
    );

  # --- [NIXOS_CONSUMER] -----------------------------------------------------------------

  # The same Linux fixture tests composition on every evaluation host.
  nixosConsumerIsolation =
    let
      fixture = inputs.nixpkgs.lib.nixosSystem {
        system = "x86_64-linux";
        modules = [
          self.nixosModules.traefik
          self.nixosModules.traefik
          self.nixosModules.tailscale
          {
            local.site.network = {
              domain = "example.test";
              services.demo.host = lib.mkDefault "default.example.test";
              services.demo.health = {
                path = lib.mkDefault "/default";
                status = 204;
              };
              tailnet.magicDnsSuffix = "example.ts.net";
            };
            local.ports."8080" = "demo";
            local.routes.demo.port = 8080;
            fileSystems."/".device = "/dev/null";
            boot.loader.grub.enable = false;
            system.stateVersion = "26.11";
          }
          {
            local.site.network.services = {
              demo = {
                host = "demo.example.test";
                health.path = "/live";
              };
              extra.host = "extra.example.test";
            };
          }
        ];
      };
      cfg = fixture.config;
      inherit (cfg.local.site.network.services) demo extra;
      inherit (cfg.services) tailscale;
      dynamic = cfg.services.traefik.dynamicConfigOptions;
      projection = builtins.unsafeDiscardStringContext (
        builtins.toJSON {
          traefik = dynamic;
          inherit (tailscale) enable extraUpFlags extraSetFlags;
        }
      );
      extend = modules: (fixture.extendModules { inherit modules; }).config;
    in
    {
      expr = {
        inherit (demo) url;
        inherit (demo.health) path status;
        sibling = extra.host;
        port = cfg.local.servicePorts.demo;
        # The duplicate module import must retain one copy of its firewall rules.
        firewall = lib.filter (p: p == 443) cfg.networking.firewall.allowedTCPPorts;
        firewallWithoutTraefik =
          lib.filter (p: p == 443)
            (extend [ { services.traefik.enable = lib.mkForce false; } ]).networking.firewall.allowedTCPPorts;
        rule = dynamic.http.routers.demo.rule;
        tailscaleEnabled = tailscale.enable;
        tailscaleWhenDisabled =
          (extend [ { disabledModules = [ self.nixosModules.tailscale ]; } ]).services.tailscale.enable;
        capturedSite = lib.filter (value: lib.hasInfix value projection) [
          flakeConfig.local.network.domain
          flakeConfig.local.network.github.owner
        ];
      };
      expected = {
        url = "https://demo.example.test";
        path = "/live";
        status = 204;
        sibling = "extra.example.test";
        port = 8080;
        firewall = [ 443 ];
        firewallWithoutTraefik = [ ];
        rule = "Host(`demo.example.test`)";
        tailscaleEnabled = true;
        tailscaleWhenDisabled = false;
        capturedSite = [ ];
      };
    };
in
{
  perSystem =
    {
      config,
      localPackages,
      pkgs,
      self',
      system,
      ...
    }:
    let

      # --- [INVARIANTS] -----------------------------------------------------------------

      localNames = lib.attrNames localPackages;
      invariantTests = sharedInvariantTests // {
        testZellijTileParity =
          let
            crates = [
              "zellij-tile"
              "zellij-utils"
            ];
          in
          {
            expr =
              (lib.importTOML ../../packages/zellij-statusbar/Cargo.lock).package
              |> lib.filter (p: lib.elem p.name crates)
              |> lib.groupBy (p: p.name)
              |> lib.mapAttrs (_: ps: lib.uniqueStrings (map (p: p.version) ps));
            expected = lib.genAttrs crates (_: [ pkgs.local.zellij-unwrapped.version ]);
          };
        testLocalPackageHygiene = expectEmpty {
          pkgCollisions = lib.intersectLists (lib.attrNames manifest.packages) localPackageNames;
          downgrades = lib.filter (
            n:
            pkgs ? ${n}
            && pkgs.${n} ? version
            && pkgs.local.${n} ? version
            && lib.meta.availableOn pkgs.stdenv.hostPlatform pkgs.${n}
            && lib.versionOlder pkgs.local.${n}.version pkgs.${n}.version
          ) localNames;
          missingDescription = lib.filter (n: (pkgs.local.${n}.meta.description or "") == "") localNames;
          missingLicense = lib.filter (n: !(pkgs.local.${n}.meta ? license)) localNames;
        };
        testOverlayTripwires = expectEmpty (
          pkgs.local
          |> lib.filterAttrs (
            _: drv:
            lib.isDerivation drv
            && lib.meta.availableOn pkgs.stdenv.hostPlatform drv
            && (drv.passthru or { }) ? tripwire
            && !drv.passthru.tripwire.stillNeeded
          )
          |> lib.mapAttrsToList (name: drv: "${name}: ${drv.passthru.tripwire.reason}")
        );
        testSourceIsolation =
          let
            # Reject unfiltered checkout inputs in recipes without evaluating unrelated build attributes.
            usesCheckout =
              src:
              (builtins.isString src && referencesCheckout src)
              || (
                builtins.isPath src
                && lib.hasPrefix "${toString root}/" "${toString src}/"
                && lib.pathIsDirectory src
              );
          in
          expectEmpty (
            localPackages
            |> lib.filterAttrs (
              _: pkg: lib.any usesCheckout ([ (pkg.src or null) ] ++ lib.toList (pkg.srcs or [ ]))
            )
            |> lib.attrNames
          );
      };

      # --- [CHECKS] ---------------------------------------------------------------------

      mkCheck =
        name: nativeBuildInputs: cmd:
        assert lib.assertMsg (!referencesCheckout cmd) "${name}: use a filtered checkout input";
        pkgs.runCommandLocal name
          { nativeBuildInputs = nativeBuildInputs ++ [ pkgs.writableTmpDirAsHomeHook ]; }
          ''
            ${cmd}
            touch "$out"
          '';
    in
    {

      # --- [OUTPUTS] --------------------------------------------------------------------

      checks = {
        nix-lint =
          let
            entrypoints = lib.partition (p: baseNameOf p == "flake.nix") (
              map relPath (lib.fileset.toList nixFiles)
            );
            lintFlags = lib.escapeShellArgs [
              "--store"
              "dummy://"
              "--option"
              "extra-experimental-features"
              ""
              "--option"
              "lint-url-literals"
              "fatal"
              "--option"
              "lint-short-path-literals"
              "fatal"
              "--option"
              "lint-absolute-path-literals"
              "fatal"
            ];
            parse =
              features: files:
              "nix-instantiate --parse ${lintFlags} --option experimental-features ${lib.escapeShellArg features} "
              + "${lib.escapeShellArgs (map (file: "${nixSources}/${file}") files)} >/dev/null";
          in
          mkCheck "nix-lint"
            [
              pkgs.statix
              pkgs.deadnix
              pkgs.nixVersions.latest
            ]
            ''
              statix check --config ${../../statix.toml} ${nixSources}
              deadnix --warn-used-underscore --fail ${nixSources}
              ${parse "flakes" entrypoints.right}
              ${parse "flakes pipe-operators" entrypoints.wrong}
            '';
        actions-lint =
          mkCheck "actions-lint"
            [
              pkgs.gh-actions-lock
              pkgs.jactionlint
              pkgs.jq
              pkgs.nodejs_27
              pkgs.shellcheck
              pkgs.yq-go
              pkgs.zizmor
            ]
            ''
              # Both scanners resolve same-repository action paths inside the project root.
              mkdir .git
              cp -R ${srcOf [ ../../.github ]}/.github .github
              jactionlint --profile pedantic --strict-exit --no-online --shellcheck=${lib.getExe pkgs.shellcheck}
              zizmor --offline --min-severity medium .github
              GH_ACTIONS_LOCK_REPO_ROOT="$PWD" gh-actions-lock --verify-local
              shellcheck .github/*.sh .github/actions/*/*.sh
              jq -L .github -n 'include "cache"; empty'
              yq -o=json '.jobs.verify.strategy.matrix.include' .github/workflows/build-cache.yml \
                | jq -e --argjson runners ${lib.escapeShellArg (builtins.toJSON self.lib.ciPlan.runners)} \
                    'map({key: .system, value: {runner}}) | sort_by(.key) == ($runners | to_entries | sort_by(.key))'
            '';
        python-lint =
          let
            blenderTarget = (lib.importTOML ../../ruff.toml).per-file-target-version."**/blender/*.py";
            blenderVersion = lib.concatStringsSep "." (builtins.match "py([0-9])([0-9]+)" blenderTarget);
            excludeFlags = lib.concatMap (d: [
              "--exclude"
              d
            ]) blenderDirs;
          in
          mkCheck "python-lint"
            [
              pkgs.local.ruff
              pkgs.local.ty
            ]
            ''
              cd ${pySources}
              ruff check --no-cache
              ty check ${lib.escapeShellArgs excludeFlags}
              ${lib.optionalString (blenderDirs != [ ]) ''
                ty check --python-version ${lib.escapeShellArg blenderVersion} --python-platform darwin ${lib.escapeShellArgs blenderDirs}
              ''}
            '';
        # StyLua wraps Lua at the .editorconfig line length, so luacheck reads the same value
        luacheck =
          let
            maxLineLength = lib.head (
              builtins.match ".*max_line_length = ([0-9]+).*" (builtins.readFile ../../.editorconfig)
            );
          in
          mkCheck "luacheck" [ pkgs.luajitPackages.luacheck ] ''
            luacheck --std lua54 --max-line-length ${maxLineLength} ${srcOf [ (withExt "lua") ]}
          '';
        # tombi resolves the target paths Cargo.toml names, so its source includes the Rust files
        tombi = mkCheck "tombi" [ pkgs.local.tombi ] ''
          tombi lint --offline ${
            srcOf [
              (withExt "toml")
              (withExt "rs")
            ]
          }
        '';
        invariants = checked "flake invariants" invariantTests (
          pkgs.writeText "invariants" (lib.concatLines (lib.attrNames invariantTests))
        );
        eval = pkgs.writeText "eval.json" sharedEvalJson;
        zellij-statusbar-clippy = pkgs.local.zellij-statusbar.tests.clippy;
        zellij-statusbar-test = pkgs.local.zellij-statusbar.tests.test;
        apps =
          let
            envSetupApps =
              self'.devShells
              |> lib.filterAttrs (_: env: (env.setup or null) != null)
              |> lib.mapAttrs' (
                name: env: lib.nameValuePair (if name == "default" then "setup" else "${name}-setup") env.setup
              );
            appScripts = lib.mapAttrsToList (
              name: drv:
              let
                script = builtins.toFile "app-${name}.sh" (builtins.unsafeDiscardStringContext drv.text);
                excludes = drv.passthru.excludeShellChecks or [ ];
                excludeArgs = lib.optionals (excludes != [ ]) [
                  "--exclude"
                  (lib.concatStringsSep "," excludes)
                ];
              in
              ''
                bash -n ${lib.escapeShellArg script}
                shellcheck ${lib.escapeShellArgs excludeArgs} ${lib.escapeShellArg script}
              ''
            ) (lib.filterAttrs (_: drv: drv ? text) (config.local.apps // envSetupApps));
          in
          mkCheck "apps" [ pkgs.shellcheck ] (lib.concatLines appScripts);
        deploy-schema =
          let
            deployJson = pkgs.writeText "deploy.json" (
              builtins.unsafeDiscardStringContext (builtins.toJSON (self.deploy or { }))
            );
          in
          mkCheck "deploy-schema" [ pkgs.check-jsonschema ] ''
            check-jsonschema --schemafile ${inputs.deploy-rs}/interface.json ${deployJson}
          '';
        activation-scripts =
          let
            parse = shell: lib.concatMapStrings (file: "${shell} -n ${file}\n");
            lint =
              flags: files: lib.optionalString (files != [ ]) "shellcheck ${flags} ${lib.escapeShellArgs files}";
            optionalChecks = lib.concatStringsSep "," [
              "avoid-negated-conditions"
              "avoid-nullary-conditions"
              "check-unassigned-uppercase"
              "deprecate-which"
              "quote-safe-variables"
              "require-double-brackets"
              "useless-use-of-cat"
            ];
          in
          mkCheck "activation-scripts" [ pkgs.shellcheck pkgs.zsh ] ''
            ${parse "bash" (scripts.full ++ scripts.local)}
            ${parse "sh" scripts.posix}
            ${parse "zsh" scripts.zsh}
            ${lint "--enable=${optionalChecks}" scripts.local}
            ${lint "-s sh" scripts.posix}
          '';
        consumer-contract =
          let
            vanillaPkgs = import inputs.nixpkgs {
              inherit system;
              config.allowUnfree = true;
            };
            pkgsNoFleet = vanillaPkgs.extend (
              import ../packages/_overlay.nix {
                inherit (inputs)
                  crane
                  pyproject-nix
                  rust-overlay
                  uv2nix
                  ;
              }
            );
            pkgsOverlay = vanillaPkgs.extend self.overlays.default;
            mkDevEnv = self.lib.envs.mkDevEnv pkgs;
            baseEnv = mkDevEnv {
              name = "contract";
              packages = [ pkgs.jq ];
            };
            extended = baseEnv.withPackages [ pkgs.fd ];
            overridden = baseEnv.overrideEnv { packages = [ pkgs.fd ]; };
            composed = self.lib.envs.composeEnvSlices pkgs "contract" [
              { packages = [ pkgs.jq ]; }
              { packages = [ pkgs.fd ]; }
            ];
            contractTests = {
              testOverlayFleetFree = {
                expr =
                  pkgsNoFleet.local.oxfmt.drvPath == pkgsOverlay.local.oxfmt.drvPath
                  && pkgsNoFleet.local.zellij-statusbar.drvPath == pkgsOverlay.local.zellij-statusbar.drvPath;
                expected = true;
              };
              testStandaloneTooling = {
                expr =
                  builtins.isString (self.lib.mkTreefmt vanillaPkgs { }).drvPath
                  &&
                    lib.all
                      (tool: builtins.isString (self.lib.wrapperModules.${tool}.wrap { pkgs = vanillaPkgs; }).drvPath)
                      [
                        "bat"
                        "delta"
                        "ripgrep"
                      ];
                expected = true;
              };
              testEnvsApi = {
                expr =
                  extended.tools.drvPath != baseEnv.tools.drvPath
                  && extended.tools.drvPath == composed.tools.drvPath
                  &&
                    overridden.tools.drvPath == (mkDevEnv {
                      name = "contract";
                      packages = [ pkgs.fd ];
                    }).tools.drvPath;
                expected = true;
              };
              testNixosConsumerIsolation = nixosConsumerIsolation;
            };
          in
          checked "consumer contract" contractTests (
            pkgs.writeText "consumer-contract-${system}" (lib.concatLines (lib.attrNames contractTests))
          );
        closure-budget =
          let
            statusbar = self'.packages.zellij-statusbar;
            nakedProbe = self.lib.envs.mkDevEnv pkgs {
              name = "budget-probe";
              packages = [ pkgs.jq ];
            };
          in
          pkgs.runCommandLocal "closure-budget"
            {
              __structuredAttrs = true;
              strictDeps = true;
              nativeBuildInputs = [ pkgs.jq ];
              exportReferencesGraph = {
                devShell = [ self'.devShells.default.passthru.tools ];
                nakedProbe = [ nakedProbe ];
                statusbar = [ statusbar ];
              };
            }
            ''
              wasm_bytes=''${ wc -c < ${lib.escapeShellArg "${statusbar}/bin/statusbar.wasm"}; }
              jq -e \
                --argjson wasm "$wasm_bytes" '
                def forbidden: [.[] | .path | select(test("apple-sdk|clang-wrapper|gcc-wrapper|stdenv-darwin"))];
                [
                  (select($wasm > 2097152) | "statusbar.wasm \($wasm) > 2097152 B"),
                  (.statusbar | length | select(. != 1) | "statusbar closure has \(.) store paths (expected 1 self-contained WASM)"),
                  (add(0, .devShell[].narSize) | select(. > 1932735283) | "devShell closure \(.) > 1932735283 B"),
                  (.devShell | forbidden | select(length > 0) | "forbidden devShell references: \(join(", "))"),
                  (.nakedProbe | forbidden | select(length > 0) | "forbidden mkDevEnv probe references: \(join(", "))")
                ] | (select(length > 0) | join("; ") | error), true
              ' "$NIX_ATTRS_JSON_FILE" > /dev/null
              touch "$out"
            '';
        templates =
          let
            mockInputs = {
              platform = self;
              inherit (inputs) nixpkgs flake-parts;
            };
            drvMap = lib.mapAttrs (_: drv: builtins.unsafeDiscardStringContext drv.drvPath);
            appMap = lib.mapAttrs (_: app: builtins.unsafeDiscardStringContext (toString app.program));
            evalTemplate =
              _: tmpl:
              let
                tmplFlake = import (tmpl.path + "/flake.nix");
                declared = lib.intersectAttrs (tmplFlake.inputs or { }) mockInputs;
                evaluated = tmplFlake.outputs (
                  declared
                  // {
                    self = evaluated // {
                      _type = "flake";
                      outPath = tmpl.path;
                      inputs = declared;
                    };
                  }
                );
              in
              {
                devShells = drvMap (evaluated.devShells.${system} or { });
                checks = drvMap (evaluated.checks.${system} or { });
                packages = drvMap (evaluated.packages.${system} or { });
                apps = appMap (evaluated.apps.${system} or { });
              }
              // lib.optionalAttrs (evaluated ? formatter.${system}) {
                formatter = builtins.unsafeDiscardStringContext evaluated.formatter.${system}.drvPath;
              };
          in
          pkgs.writeText "templates-${system}.json" (
            builtins.toJSON (lib.mapAttrs evalTemplate self.templates)
          );
      }
      // lib.optionalAttrs (localPackages ? flakenv) {
        flakenv-clippy = pkgs.local.flakenv.tests.clippy;
        flakenv-test = pkgs.local.flakenv.tests.test;
      };
    };
}
