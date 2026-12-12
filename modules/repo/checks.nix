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

  # --- [SOURCES] ------------------------------------------------------------------------

  root = ../..;
  srcOf =
    filesets:
    lib.fileset.toSource {
      inherit root;
      fileset = lib.fileset.unions filesets;
    };
  withExt = ext: lib.fileset.fileFilter (f: f.hasExt ext) root;
  nixSources = srcOf [ (withExt "nix") ];
  pySources = srcOf [
    (withExt "py")
    ../../ruff.toml
    ../../ty.toml
  ];
  relPath = p: lib.removePrefix "${toString root}/" (toString p);
  moduleFiles = lib.filesystem.listFilesRecursive (root + "/modules") |> map relPath;
  packageFiles = lib.filesystem.listFilesRecursive (root + "/packages") |> map relPath;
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
  isSecretRcloneKey =
    k:
    k != "RCLONE_ASK_PASSWORD"
    && builtins.match ".*(ACCESS_KEY|SECRET_ACCESS_KEY|_KEY|_ACCOUNT|TOKEN|PASSWORD)$" k != null;
  rawRoot = builtins.unsafeDiscardStringContext (toString self);
  sourceLeakPredicates = {
    string = v: lib.hasInfix rawRoot (builtins.unsafeDiscardStringContext v);
    path =
      v:
      let
        s = builtins.unsafeDiscardStringContext (toString v);
      in
      s == rawRoot || (lib.hasPrefix "${rawRoot}/" s && lib.pathIsDirectory v);
    list = lib.any hasSourceLeak;
  };
  hasSourceLeak = v: (sourceLeakPredicates.${builtins.typeOf v} or (_: false)) v;
  sourceLeaksIn =
    prefix: attrs:
    attrs
    |> lib.filterAttrs (
      _: drv: lib.isDerivation drv && lib.any hasSourceLeak (builtins.attrValues (drv.drvAttrs or { }))
    )
    |> lib.attrNames
    |> map (n: "${prefix}.${n}");

  # --- [HOISTED_INVARIANTS] -------------------------------------------------------------

  # Strictly zero OS/HM evaluation so checks.invariants stays <300 ms across all systems
  sharedInvariantTests = {
    testFlakeSchemaClean =
      let
        allowed = [
          "apps"
          "bundlers"
          "checks"
          "darwinConfigurations"
          "darwinModules"
          "deploy"
          "devShells"
          "flakeModule"
          "flakeModules"
          "formatter"
          "herculesCI"
          "homeConfigurations"
          "homeModule"
          "homeModules"
          "hydraJobs"
          "legacyPackages"
          "lib"
          "nixosConfigurations"
          "nixosModules"
          "nixopsConfigurations"
          "overlays"
          "packages"
          "templates"
        ];
      in
      expectEmpty (lib.filter (k: !lib.elem k allowed) (lib.attrNames self.outputs));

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
        expectedFleetStubs =
          lib.attrNames inputs |> lib.filter (n: !lib.elem n consumerInputs) |> lib.sort builtins.lessThan;
        checkTemplate =
          name: tmpl:
          let
            expr = import (tmpl.path + "/flake.nix");
            stubbed =
              (expr.inputs.platform.inputs or { })
              |> lib.filterAttrs (_: v: (v.follows or null) == "")
              |> lib.attrNames
              |> lib.sort builtins.lessThan;
          in
          {
            missingEnvrc = lib.optional (!builtins.pathExists (tmpl.path + "/.envrc")) name;
            strayLock = lib.optional (builtins.pathExists (tmpl.path + "/flake.lock")) name;
            stubMismatch = lib.optional (
              stubbed != expectedFleetStubs
            ) "${name}: stubbed=[${toString stubbed}] expected=[${toString expectedFleetStubs}]";
          };
      in
      expectEmpty (
        lib.zipAttrsWith (_: lib.concatLists) (lib.mapAttrsToList checkTemplate self.templates)
      );

    testRepoHygiene =
      let
        nonDotRootDirs =
          builtins.readDir root
          |> lib.filterAttrs (n: t: t == "directory" && !lib.hasPrefix "." n)
          |> lib.attrNames
          |> lib.sort builtins.lessThan;
        allFiles = moduleFiles ++ packageFiles;
        segments = lib.splitString "/";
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
        dirsOf =
          base:
          let
            walk =
              dir:
              let
                entries = builtins.readDir dir;
                subDirs =
                  entries
                  |> lib.filterAttrs (_: t: t == "directory")
                  |> lib.attrNames
                  |> map (n: dir + "/${n}");
              in
              [
                {
                  path = relPath dir;
                  count = builtins.length (lib.attrNames entries);
                }
              ]
              ++ lib.concatMap walk subDirs;
          in
          walk base;
        allDirs = dirsOf (root + "/modules") ++ dirsOf (root + "/packages");
      in
      expectEmpty {
        rootDirs = lib.optional (
          nonDotRootDirs != [
            "modules"
            "packages"
          ]
        ) "got ${toString nonDotRootDirs}";
        defaultNix = lib.filter (p: baseNameOf p == "default.nix") allFiles;
        nestedFlakeLocks = lib.filter (p: baseNameOf p == "flake.lock") allFiles;
        nestedFlakeNix = lib.filter (
          p: baseNameOf p == "flake.nix" && !lib.hasPrefix "modules/_templates/" p
        ) allFiles;
        tooDeepModules = lib.filter (p: lib.hasPrefix "modules/" p && lib.length (segments p) > 4) allFiles;
        tooDeepRepo = lib.filter (p: lib.length (segments p) > 5) allFiles;
        singleChildDirs =
          allDirs
          |> lib.filter (d: d.count <= 1 && d.path != "packages/zellij-statusbar/.cargo")
          |> map (d: d.path);
        bannedNames =
          (map (d: d.path) allDirs ++ allFiles)
          |> lib.filter (
            p:
            lib.any (
              seg:
              !(lib.hasPrefix "modules/_templates/" p && seg == "flake.nix") && lib.elem (stemOf seg) bannedStems
            ) (segments p)
          );
      };

    testNoHardcodedProductIds =
      let
        sourceExts = [
          ".nix"
          ".py"
          ".sh"
          ".rs"
          ".ts"
          ".js"
          ".lua"
          ".jq"
          ".rb"
          ".yml"
          ".yaml"
        ];
        hasSourceExt = p: lib.any (ext: lib.hasSuffix ext p) sourceExts;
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
        codeFiles =
          (
            moduleFiles
            ++ packageFiles
            ++ (lib.filesystem.listFilesRecursive (root + "/.github") |> map relPath)
          )
          |> lib.filter (
            p:
            hasSourceExt p
            && baseNameOf p != "pnpm-lock.yaml"
            && !lib.hasPrefix ".github/actions/nix-env/dist/" p
            && !lib.elem p dataFiles
            && !isHostData p
          );
        productInfix = [
          "parametric_forge"
          "__forge"
          "_forge"
          "forge-"
        ];
        productWordRe = ".*([^[:alnum:]_]|^)(forge|rasm|zirbana)([^[:alnum:]_]|$).*";
        engineRe = ".*([^[:alnum:]_]|^)(unreal|epicgames)([^[:alnum:]_]|$).*";
        hasLine =
          pred: p: lib.any pred (lib.splitString "\n" (lib.toLower (builtins.readFile (root + "/${p}"))));
        hasProduct =
          l: lib.any (t: lib.hasInfix t l) productInfix || builtins.match productWordRe l != null;
        hasEngine = l: builtins.match engineRe l != null;
      in
      expectEmpty {
        productLeaks = lib.filter (hasLine hasProduct) codeFiles;
        engineLeaks = lib.filter (p: !lib.elem p engineAllowlist && hasLine hasEngine p) codeFiles;
      };

    testNoSiteClosureLeak =
      let
        # builders.nix reads flake-level users strictly outside flakeModules.envs (defines no flake.modules)
        exempt = [ "modules/dev/envs/builders.nix" ];
        # Files defining flake-level site options/hosts above flake.modules: scan the exported flake.modules body after splitting
        splitOnModules = [
          "modules/system/hardware.nix"
          "modules/system/network.nix"
          "modules/system/users.nix"
          "modules/system/vm.nix"
        ];
        stripComments =
          text:
          text
          |> lib.splitString "\n"
          |> map (line: lib.head (lib.splitString "#" line))
          |> lib.concatStringsSep " ";
        globalLeakRe = ".*(config\\.local\\.(network|users|hosts)|inherit[[:space:]]*\\(config\\.local\\)[^;]*(network|users|hosts)).*";
        outerAppLeakRe = ".*(inherit[[:space:]]*\\(config\\.local(\\.[^)]*)?\\)[^;]*applications|=[[:space:]]*[^;]*config\\.local\\.applications).*";
        hasLeak =
          p:
          let
            body = stripComments (builtins.readFile (root + "/${p}"));
            parts = lib.splitString "flake.modules" body;
            outerPrelude = lib.head parts;
            exportedBody = lib.concatStringsSep "flake.modules" (lib.tail parts);
          in
          if lib.elem p splitOnModules then
            lib.hasInfix "flake.modules" body && builtins.match globalLeakRe exportedBody != null
          else
            builtins.match globalLeakRe body != null
            || (lib.hasInfix "flake.modules" body && builtins.match outerAppLeakRe outerPrelude != null);
        scanned =
          moduleFiles
          |> lib.filter (
            p:
            lib.hasSuffix ".nix" p
            && !lib.hasPrefix "modules/_" p
            && !lib.hasPrefix "modules/hosts/" p
            && !lib.hasPrefix "modules/repo/" p
            && !lib.elem p exempt
          );
      in
      expectEmpty (lib.filter hasLeak scanned);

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
        userOverlaps =
          userName: u:
          let
            repos =
              u.repositories
              |> lib.filterAttrs (_: r: r.ciCache.enable)
              |> lib.mapAttrsToList (
                repoName: r: {
                  repo = repoName;
                  prefixes = map (lib.removeSuffix "*") ([ "${repoName}-*" ] ++ r.ciCache.extraPins);
                }
              );
          in
          lib.concatMap (
            a:
            lib.concatMap (
              b:
              lib.optionals (a.repo < b.repo) (
                lib.concatMap (
                  pa:
                  lib.concatMap (
                    pb:
                    lib.optional (
                      lib.hasPrefix pa pb || lib.hasPrefix pb pa
                    ) "${userName}: ${a.repo}(${pa}*) overlaps ${b.repo}(${pb}*)"
                  ) b.prefixes
                ) a.prefixes
              )
            ) repos
          ) repos;
      in
      expectEmpty (lib.concatLists (lib.mapAttrsToList userOverlaps flakeConfig.local.users));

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
        caskToken = a: if lib.isString a.cask then a.cask else a.cask.name;
        localCaskStems =
          builtins.readDir (root + "/modules/macos/Casks")
          |> lib.attrNames
          |> lib.filter (lib.hasSuffix ".rb")
          |> map (lib.removeSuffix ".rb")
          |> lib.sort builtins.lessThan;
        declaredLocalCasks =
          siteApps
          |> lib.filterAttrs (_: a: a.localCask && a.cask != null)
          |> lib.mapAttrsToList (_: caskToken)
          |> lib.sort builtins.lessThan;
      in
      expectEmpty {
        duplicateUtis = duplicates (lib.concatMap (a: a.utis) siteAppRows);
        duplicateExtensions = duplicates (lib.concatMap (a: a.extensions) siteAppRows);
        duplicateSchemes = duplicates (lib.concatMap (a: a.schemes) siteAppRows);
        duplicateBins = duplicates (lib.concatMap (a: lib.attrNames a.appBins) siteAppRows);
        duplicateIds = duplicates (
          siteApps |> lib.filterAttrs (_: a: a.id != null) |> lib.mapAttrsToList (_: a: a.id)
        );
        duplicatePaths = duplicates (
          siteApps |> lib.filterAttrs (_: a: a.path != null) |> lib.mapAttrsToList (_: a: a.path)
        );
        duplicateCasks = duplicates (
          siteApps |> lib.filterAttrs (_: a: a.cask != null) |> lib.mapAttrsToList (_: caskToken)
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
  }
  // lib.optionalAttrs (builtins.pathExists ../../.github/actions/nix-env/versions.json) {
    testCiNixConfParity = {
      expr = self.lib.ciNixConf;
      expected = (lib.importJSON ../../.github/actions/nix-env/versions.json).nixConf;
    };
  }
  // lib.optionalAttrs (builtins.pathExists ../../.github/actions/setup-nix/action.yml) {
    testSetupNixNoRemovedFeatures = expectEmpty (
      lib.filter (tok: lib.hasInfix tok (builtins.readFile ../../.github/actions/setup-nix/action.yml)) [
        "parse-toml-timestamps"
        "ca-derivations"
        "lazy-trees"
        "download-buffer-size"
        "nar-buffer-size"
        "connect-timeout"
        "accept-flake-config"
        "auto-optimise-store"
      ]
    );
  };

  # --- [ACTIVATION_SCRIPTS] -------------------------------------------------------------

  hmEvalOf =
    cfg: cfg.options.home-manager.users.valueMeta.attrs.${cfg.config.local.host.user}.configuration;
  hasHm = cfg: cfg.options ? home-manager && cfg.config.local.host.homeManager;
  isLocalDef = d: lib.hasPrefix rawRoot (builtins.unsafeDiscardStringContext d.file);
  localDefs = opt: lib.filter isLocalDef opt.definitionsWithLocations;
  hmScriptsOf =
    host: cfg:
    let
      hmActivation = (hmEvalOf cfg).options.home.activation;
      rawHmEntries =
        (lib.modules.mergeDefinitions hmActivation.loc hmActivation.type (localDefs hmActivation))
        .optionalValue.value or { };
      hmEntries = (hmActivation.apply or lib.id) rawHmEntries;
    in
    (lib.mapAttrsToList (
      name: entry:
      builtins.toFile "${host}-hm-${name}.sh" ''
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
        ${builtins.unsafeDiscardStringContext entry.data}
      ''
    ) hmEntries)
    ++ lib.mapAttrsToList (
      name: text: builtins.toFile "${host}-redeploy-${name}.sh" (builtins.unsafeDiscardStringContext text)
    ) ((hmEvalOf cfg).config.local.redeploy.package.passthru.remoteScripts or { });
  darwinActivationScripts =
    host: cfg:
    let
      darwinTexts =
        removeAttrs cfg.options.system.activationScripts.valueMeta.attrs [ "script" ]
        |> lib.mapAttrs (_: a: a.configuration.options.text)
        |> (texts: texts // { checks = cfg.options.system.checks.text; })
        |> lib.mapAttrs (
          _: opt: localDefs opt |> map (d: builtins.unsafeDiscardStringContext d.value) |> lib.concatLines
        )
        |> lib.filterAttrs (_: text: text != "");
    in
    {
      full = [
        (builtins.toFile "${host}-activate.sh" (
          builtins.unsafeDiscardStringContext cfg.config.system.activationScripts.script.text
        ))
        (builtins.toFile "${host}-activate-system.sh" (
          builtins.unsafeDiscardStringContext cfg.config.launchd.daemons.activate-system.script
        ))
      ];
      local =
        lib.mapAttrsToList (
          name: text:
          builtins.toFile "${host}-darwin-${name}.sh" ''
            # shellcheck shell=bash
            ${lib.optionalString (name != "preActivation") ''
              # shellcheck disable=SC2329
              _stamp_stat() { REPLY=""; }
              # shellcheck disable=SC2329
              _has_entries() { return 1; }
            ''}
            ${text}
          ''
        ) darwinTexts
        ++ lib.optionals (hasHm cfg) (hmScriptsOf host cfg)
        ++ lib.mapAttrsToList (
          name: drv: builtins.toFile "${host}-vol-${name}.sh" (builtins.unsafeDiscardStringContext drv.text)
        ) (cfg.config.system.build.darwinVolumeMounts or { })
        ++ lib.mapAttrsToList (
          name: drv: builtins.toFile "${host}-boot-${name}.sh" (builtins.unsafeDiscardStringContext drv.text)
        ) (cfg.config.system.build.darwinBootScripts or { });
      posix = lib.optional (hasHm cfg) (
        builtins.toFile "${host}-session-env.sh" (
          builtins.unsafeDiscardStringContext (hmEvalOf cfg).config.local.shell.sessionEnvSh
        )
      );
    };
  nixosHmActivationScripts = host: cfg: {
    full = [
      (builtins.toFile "${host}-activate.sh" (
        builtins.unsafeDiscardStringContext cfg.config.system.activationScripts.script
      ))
    ];
    local = hmScriptsOf host cfg;
    posix = [
      (builtins.toFile "${host}-session-env.sh" (
        builtins.unsafeDiscardStringContext (hmEvalOf cfg).config.local.shell.sessionEnvSh
      ))
    ];
  };
  nixosPreSwitch =
    lib.mapAttrsToList (
      host: cfg:
      let
        opt = cfg.options.system.preSwitchChecks or null;
        entries =
          if opt == null then
            { }
          else
            (lib.modules.mergeDefinitions opt.loc opt.type (localDefs opt)).optionalValue.value or { };
      in
      lib.mapAttrsToList (
        name: text:
        builtins.toFile "${host}-preswitch-${name}.sh" "# shellcheck shell=bash\n${builtins.unsafeDiscardStringContext text}"
      ) entries
    ) self.nixosConfigurations
    |> lib.concatLists;
  scripts =
    (
      lib.mapAttrsToList darwinActivationScripts self.darwinConfigurations
      ++ lib.mapAttrsToList nixosHmActivationScripts (lib.filterAttrs (_: hasHm) self.nixosConfigurations)
      ++ [
        {
          full = [ ];
          local = nixosPreSwitch;
          posix = [ ];
        }
      ]
    )
    |> lib.zipAttrsWith (_: lib.concatLists);

  # --- [HOISTED_EVAL] -------------------------------------------------------------------

  # Hoisted out of perSystem so nix flake check --all-systems evaluates every host and OS/HM invariant once
  sharedEvalJson =
    let
      nixosInv = self.lib.nixosInventory;
      nixosInvJson = builtins.toJSON nixosInv;
      routeOwners =
        nixosInv
        |> lib.mapAttrsToList (
          host: row:
          map (route: {
            inherit host route;
          }) (lib.attrNames row.routes)
        )
        |> lib.concatLists
        |> lib.groupBy (x: x.route)
        |> lib.mapAttrs (_: map (x: x.host));
      declaredServices = lib.attrNames flakeConfig.local.network.services;
      splitBrainRoutes = lib.filterAttrs (_: hs: builtins.length hs > 1) routeOwners;
      unservedRoutes = lib.filter (s: !(routeOwners ? ${s})) declaredServices;
      niks3Hosts = lib.filterAttrs (_: row: row.niks3Priority != null) nixosInv;
      expectedPriority = flakeConfig.local.network.caches.private.priority;
      badNiks3Priority =
        lib.optional (niks3Hosts == { }) "no niks3 host found"
        ++ lib.concatLists (
          lib.mapAttrsToList (
            host: row:
            lib.optional (
              row.niks3Priority != expectedPriority || row.niks3Priority <= 40
            ) "${host}: priority=${toString row.niks3Priority} (expected ${toString expectedPriority} > 40)"
          ) niks3Hosts
        );
      osEvalTests = {
        testRcloneHmNoStoreSecrets = expectEmpty (
          (self.darwinConfigurations // self.nixosConfigurations)
          |> lib.filterAttrs (_: hasHm)
          |> lib.mapAttrsToList (
            host: cfg:
            let
              hmCfg = (hmEvalOf cfg).config;
              leaks = lib.filter isSecretRcloneKey hmCfg.local.rclone.package.passthru.envKeys;
            in
            lib.optional (leaks != [ ]) "${host}: ${toString leaks}"
          )
          |> lib.concatLists
        );

        testDarwinCatalogEval =
          let
            darwinHosts = lib.attrValues self.darwinConfigurations;
            hmHosts = lib.filter hasHm darwinHosts;
            dockTiles = lib.concatMap (
              cfg: (hmEvalOf cfg).config.targets.darwin.defaults."com.apple.dock".persistent-apps
            ) hmHosts;
            allSpotlightExclusions = lib.concatMap (cfg: cfg.config.local.spotlight.exclusions) darwinHosts;
            aiProfiles = lib.mapAttrsToList (host: cfg: {
              inherit host;
              text = cfg.config.environment.etc."mobileconfig/apple-intelligence-off.mobileconfig".text;
            }) self.darwinConfigurations;
          in
          expectEmpty {
            duplicateBins = lib.concatMap (
              cfg:
              duplicates (
                lib.concatMap (a: lib.attrNames a.bins) (lib.attrValues (hmEvalOf cfg).config.local.applications)
              )
            ) hmHosts;
            badDockTiles = lib.filter (
              t:
              !(
                builtins.isAttrs t
                && (
                  lib.elem (t.tile-type or "") [
                    "spacer-tile"
                    "small-spacer-tile"
                  ]
                  || (
                    builtins.isString (t.tile-data.file-data._CFURLString or null)
                    && t.tile-data.file-data._CFURLString != ""
                  )
                )
              )
            ) dockTiles;
            badSpotlightPaths = lib.filter (
              path:
              let
                sz = builtins.stringLength "/System/Volumes/Data${path}" + 1;
              in
              sz > 1024 || builtins.bitAnd sz 128 != 0
            ) allSpotlightExclusions;
            badMobileconfigAssetOverride =
              aiProfiles
              |> lib.filter (p: lib.hasInfix "DownloadServerBaseURLOverride-" p.text)
              |> map (p: "${p.host}: mobileconfig contains DownloadServerBaseURLOverride-");
          };

        testDarwinVolumes =
          let
            uuidRe = "[[:xdigit:]]{8}-[[:xdigit:]]{4}-[[:xdigit:]]{4}-[[:xdigit:]]{4}-[[:xdigit:]]{12}";
            allVols = lib.concatLists (
              lib.mapAttrsToList (
                host: cfg:
                lib.mapAttrsToList (name: vol: vol // { inherit host name; }) cfg.config.local.darwin.volumes
              ) self.darwinConfigurations
            );
            allScripts = lib.concatLists (
              lib.mapAttrsToList (
                host: cfg:
                lib.mapAttrsToList (name: drv: {
                  inherit host name;
                  text = builtins.unsafeDiscardStringContext drv.text;
                }) (cfg.config.system.build.darwinVolumeMounts or { })
              ) self.darwinConfigurations
            );
          in
          expectEmpty {
            badUuids =
              allVols
              |> lib.filter (v: builtins.match uuidRe v.uuid == null)
              |> map (v: "${v.host}.${v.name}: ${v.uuid}");
            duplicateMountPoints = duplicates (map (v: "${v.host}:${v.mountPoint}") allVols);
            badNonSyntheticParent =
              allVols
              |> lib.filter (
                v:
                v.synthetic == null
                && (!lib.hasPrefix "/" v.mountPoint || v.mountPoint == "/" || dirOf v.mountPoint == "")
              )
              |> map (v: "${v.host}.${v.name}: ${v.mountPoint}");
            missingNoLogUnderUsers =
              allVols
              |> lib.filter (v: lib.hasPrefix "/Users/" v.mountPoint && !v.fseventsNoLog)
              |> map (v: "${v.host}.${v.name}: ${v.mountPoint} requires fseventsNoLog = true");
            bannedScriptPatterns =
              allScripts
              |> lib.filter (
                s:
                lib.hasInfix "/.fseventsd/ignore" s.text
                || lib.hasInfix "tmutil -v" s.text
                || lib.hasInfix "tmutil addexclusion -v" s.text
              )
              |> map (s: "${s.host}.${s.name}");
          };

        testDarwinChecksAfterOrder =
          let
            allowed = f: lib.hasSuffix "/modules/users" f || lib.hasSuffix "/modules/system/applications.nix" f;
            checkHost =
              host: cfg:
              let
                files = map (
                  d: builtins.unsafeDiscardStringContext d.file
                ) cfg.options.system.checks.text.definitionsWithLocations;
                gateIndices =
                  lib.imap0 (i: f: if lib.hasInfix "/modules/system/darwin.nix" f then i else null) files
                  |> lib.remove null;
                openIdx = lib.head gateIndices;
                closeIdx = lib.last gateIndices;
                inside = lib.imap0 (i: f: if i > openIdx && i < closeIdx then f else null) files |> lib.remove null;
              in
              {
                gateCount = lib.optional (
                  builtins.length gateIndices != 2
                ) "${host}: expected 2 darwin.nix gate definitions, got ${toString (builtins.length gateIndices)}";
                unexpectedInsideGate = lib.optionals (builtins.length gateIndices == 2) (
                  map (f: "${host}: ${f}") (lib.filter (f: !allowed f) inside)
                );
              };
          in
          expectEmpty (
            lib.zipAttrsWith (_: lib.concatLists) (lib.mapAttrsToList checkHost self.darwinConfigurations)
          );

        testDarwinLaunchdWait4Path = expectEmpty {
          unwrappedStoreDaemons = lib.concatLists (
            lib.mapAttrsToList (
              host: cfg:
              cfg.config.launchd.daemons
              |> lib.filterAttrs (
                _: d:
                let
                  argv = d.serviceConfig.ProgramArguments or [ ];
                in
                argv != [ ] && lib.hasPrefix "/nix/store/" (builtins.head argv)
              )
              |> lib.attrNames
              |> map (name: "${host}.${name}")
            ) self.darwinConfigurations
          );
        };

        testNixosHardeningInvariants =
          let
            nixosHosts = self.nixosConfigurations;
            hasCustomActivation =
              cfg:
              let
                opt = cfg.options.system.activationScripts;
                localScripts =
                  (lib.modules.mergeDefinitions opt.loc opt.type (localDefs opt)).optionalValue.value or { };
              in
              cfg.config.system.nixos-init.enable && removeAttrs localScripts [ "script" ] != { };
            hardeningViolations =
              host: cfg:
              cfg.config.systemd.services
              |> lib.filterAttrs (_: s: (s.hardening.profile or "none") != "none")
              |> lib.mapAttrsToList (
                unit: s:
                let
                  sc = s.serviceConfig;
                in
                lib.optional ((sc.ProtectSystem or "") != "strict") "${host}.${unit}: ProtectSystem != strict"
                ++ lib.optional (!(sc.NoNewPrivileges or false)) "${host}.${unit}: NoNewPrivileges != true"
                ++ lib.optional (
                  (sc.SystemCallArchitectures or "") != "native"
                ) "${host}.${unit}: SystemCallArchitectures != native"
                ++ lib.optional (
                  duplicates (lib.toList (sc.ReadWritePaths or [ ])) != [ ]
                ) "${host}.${unit}: duplicate ReadWritePaths"
                ++ lib.optional (
                  duplicates (lib.toList (sc.SystemCallFilter or [ ])) != [ ]
                ) "${host}.${unit}: duplicate SystemCallFilter"
              )
              |> lib.flatten;
            serverViolations =
              host: cfg:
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
                lib.optional (!cfg.config.system.tools.nixos-version.enable) "${host}: nixos-version disabled"
                ++ lib.optional cfg.config.security.sudo.enable "${host}: security.sudo enabled"
                ++ map (w: "${host}: unexpected SUID wrapper ${w}") bannedWrappers
              );
          in
          expectEmpty {
            nixosInitActivation = lib.attrNames (lib.filterAttrs (_: hasCustomActivation) nixosHosts);
            hardening = lib.flatten (lib.mapAttrsToList hardeningViolations nixosHosts);
            servers = lib.flatten (lib.mapAttrsToList serverViolations nixosHosts);
          };
      };
    in
    assert lib.assertMsg (!builtins.hasContext nixosInvJson) "nixosInventory carries store context";
    assert lib.assertMsg (
      splitBrainRoutes == { }
    ) "split-brain routes: ${builtins.toJSON splitBrainRoutes}";
    assert lib.assertMsg (
      unservedRoutes == [ ]
    ) "unserved network.services: ${toString unservedRoutes}";
    assert lib.assertMsg (
      badNiks3Priority == [ ]
    ) "niks3 priority mismatch: ${toString badNiks3Priority}";
    builtins.seq
      (lib.debug.throwTestFailures {
        description = "OS/HM eval invariants";
        failures = lib.debug.runTests osEvalTests;
      })
      (
        builtins.toJSON {
          hosts = lib.mapAttrs (
            _: cfg: builtins.unsafeDiscardStringContext cfg.config.system.build.toplevel.drvPath
          ) (self.darwinConfigurations // self.nixosConfigurations);
          inherit (self.lib.drvPaths) probes;
          nixosInventory = nixosInv;
        }
      );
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
        testRcloneNoStoreSecrets = expectEmpty (
          lib.filter isSecretRcloneKey pkgs.wrapped.rclone.passthru.envKeys
        );
        # Exclude OS/VM-evaluating checks so checks.invariants stays <300 ms zero-OS-eval
        testSourceIsolation =
          let
            osChecks = [
              "invariants"
              "eval"
              "activation-scripts"
              "consumer-contract"
            ];
            fastChecks = lib.filterAttrs (
              n: _:
              !lib.elem n osChecks
              && !lib.hasPrefix "install-" n
              && !lib.hasPrefix "test-" n
              && !lib.hasPrefix "vm-test-" n
            ) self'.checks;
          in
          expectEmpty (
            sourceLeaksIn "packages" self'.packages
            ++ sourceLeaksIn "devShells" self'.devShells
            ++ sourceLeaksIn "devShellTools" (lib.mapAttrs (_: env: env.passthru.tools or env) self'.devShells)
            ++ sourceLeaksIn "checks" fastChecks
          );
      };

      # --- [CHECKS] ---------------------------------------------------------------------

      noBarePathInfoJson = label: target: ''
        if grep -rnE 'nix[[:space:]]+path-info.*--json([^[:alnum:]_-]|$)' ${target} | grep -v -- '--json-format'; then
          echo "${label}: bare 'nix path-info --json' without --json-format" >&2
          exit 1
        fi
      '';
      mkCheck =
        name: nativeBuildInputs: cmd:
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
          mkCheck "nix-lint"
            [
              pkgs.statix
              pkgs.deadnix
              pkgs.nixVersions.latest
            ]
            ''
              statix check --config ${../../statix.toml} ${nixSources}
              deadnix --warn-used-underscore --fail ${nixSources}
              lint_flags=(
                --store dummy://
                --option extra-experimental-features ""
                --option lint-url-literals fatal
                --option lint-short-path-literals fatal
                --option lint-absolute-path-literals fatal
              )
              shopt -s globstar nullglob
              pass1=(${nixSources}/flake.nix ${nixSources}/modules/_templates/*/flake.nix)
              GLOBIGNORE="${nixSources}/flake.nix:${nixSources}/modules/_templates/*/flake.nix"
              pass2=(${nixSources}/**/*.nix)
              unset GLOBIGNORE
              nix-instantiate --parse --option experimental-features flakes "''${lint_flags[@]}" "''${pass1[@]}" >/dev/null
              nix-instantiate --parse --option experimental-features "flakes pipe-operators" "''${lint_flags[@]}" "''${pass2[@]}" >/dev/null
              ${noBarePathInfoJson "nix-lint" nixSources}
            '';
        actions-lint =
          mkCheck "actions-lint"
            [
              pkgs.jactionlint
              pkgs.zizmor
              pkgs.jq
            ]
            ''
              mkdir -p "$TMPDIR/work/.git"
              ln -s ${srcOf [ ../../.github ]}/.github "$TMPDIR/work/.github"
              (cd "$TMPDIR/work" && jactionlint --profile pedantic --strict-exit --no-online --shellcheck=${lib.getExe pkgs.shellcheck})
              zizmor --offline --min-severity medium "$TMPDIR/work/.github"
              jq -L "$TMPDIR/work/.github" -ne 'include "format";
                ([ {name: "a", size: 100}, {name: "b|c", size: 2048} ] | [table({size: "-:"})] | length == 4)
                  and (0 | iec) == "0 B"
                  and (1024 | iec) == "1.0 KiB"
                  and ("2026-12-12T03:00:00.123456Z" | epoch) == 1797044400
                  and (90000 | duration) == "1d 01h"
                  and ((try ([] | table({})) catch .kind) == "no_rows")
                  and ((try ([{a: 1}] | table({a: "bad"})) catch .kind) == "unknown_rule")' >/dev/null
              jq -L "$TMPDIR/work/.github" -ne 'include "cache";
                {chains:[{name:"linux",runner:"ubuntu-26.04",packages:[
                  {name:"hit",outputs:["/nix/store/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa-hit"]},
                  {name:"miss",outputs:["/nix/store/bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb-miss"]}
                ]}],
                 hosts:[{name:"vps",runner:"ubuntu-26.04",installables:[".#deploy.nodes.vps.profiles.system.path"],outputs:["/nix/store/cccccccccccccccccccccccccccccccc-vps"]}]}
                | (exists_request == {keys:["aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.narinfo","bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb.narinfo","cccccccccccccccccccccccccccccccc.narinfo"]})
                  and (misses({exists:["aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.narinfo"]}; "") ==
                    {cached:1,total:3,chains:[{name:"linux",runner:"ubuntu-26.04",packages:[{name:"miss",outputs:["/nix/store/bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb-miss"]}]}],
                     hosts:[{name:"vps",runner:"ubuntu-26.04",installables:[".#deploy.nodes.vps.profiles.system.path"],outputs:["/nix/store/cccccccccccccccccccccccccccccccc-vps"]}]})
                  and (misses({exists:["aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.narinfo"]}; "") | [misses_summary] | length == 8)
                  and (misses({exists:["aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.narinfo","bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb.narinfo","cccccccccccccccccccccccccccccccc.narinfo"]}; "") | [misses_summary] | length == 3)
                  and (misses({exists:[]}; "vps") | .chains == [] and (.hosts | map(.name)) == ["vps"])
                  and ({info:{"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb-miss":{closureSize:2048}}} | [build_summary([{name:"miss",outputs:["/nix/store/bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb-miss"]}]; 4096; 65)] | length == 7)' >/dev/null
              jq -L "$TMPDIR/work/.github" -ne 'include "pins";
                {run:"https://example.test/1",commit:"`abc`",
                 lock:[{nodes:{root:{inputs:{nixpkgs:"nixpkgs"}},nixpkgs:{locked:{rev:"1111111111111111111111111111111111111111",lastModified:1796000000}}}},
                       {nodes:{root:{inputs:{nixpkgs:"nixpkgs"}},nixpkgs:{locked:{rev:"2222222222222222222222222222222222222222",lastModified:1797000000}}}}],
                 packages:[{a:"1.0"},{a:"2.0"}],releases:[{r:{version:"1"}},{r:{version:"2"}}],
                 casks:"HEAD:modules/macos/Casks/f3d-app.rb:  version \"1\"\ntree:modules/macos/Casks/f3d-app.rb:  version \"2\"",
                 actions:"HEAD:.github/workflows/build-cache.yml: uses: a/b@1 # v1\ntree:.github/workflows/build-cache.yml: uses: a/b@2 # v2",
                 files:"flake.lock\n",
                 dix:[{host:"macbook",diff:{paths:{old:1,new:2,added:1,removed:0},
                       diffs:[{kind:"version",name:"nix",status:"upgraded",versions:[{kind:"changed",old:{name:"2.35"},new:{name:"2.36"}}]}]}}]}
                | ([pull_request_body] | join("\n")) | contains("`2.35`") and contains("`2.36`") and contains("`f3d-app`")' >/dev/null
              jq -L "$TMPDIR/work/.github" -ne 'include "pins";
                {run:"https://example.test/2",commit:"`def`",
                 lock:[{nodes:{root:{inputs:{}}}},{nodes:{root:{inputs:{}}}}],packages:[{},{}],releases:[{},{}],casks:"",actions:"",
                 files:"flake.lock\n\n",
                 dix:[{host:"macbook",diff:{paths:{old:1,new:45,added:44,removed:0},
                       diffs:[range(42) | {kind:"version",name:"pkg-\(.)",status:"upgraded",versions:[{kind:"changed",old:{name:"1.0"},new:{name:"2.0"}}]}]}}]}
                | ([pull_request_body] | join("\n")) | contains("changed `flake.lock`") and contains("_Showing first 40 of 42")' >/dev/null
              ${noBarePathInfoJson "actions-lint" ''"$TMPDIR/work/.github"''}
            '';
        python-lint =
          let
            # Cached python3 site-packages supplies third-party type stubs without compiling python315 deps in checks
            pyTypeEnv = pkgs.python3.withPackages (ps: [
              ps.httpx
              ps.h2
            ]);
            blenderTarget = (lib.importTOML ../../ruff.toml).per-file-target-version."**/blender/*.py";
            blenderVersion = lib.concatStringsSep "." (builtins.match "py([0-9])([0-9]+)" blenderTarget);
            excludeFlags = lib.concatMap (d: [
              "--exclude"
              d
            ]) blenderDirs;
          in
          mkCheck "python-lint"
            [
              pkgs.ruff
              pkgs.ty
            ]
            ''
              cd ${pySources}
              ruff check --no-cache
              ty check --extra-search-path ${lib.escapeShellArg "${pyTypeEnv}/${pkgs.python3.sitePackages}"} ${lib.escapeShellArgs excludeFlags}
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
        tombi = mkCheck "tombi" [ pkgs.tombi ] ''
          tombi lint --offline ${
            srcOf [
              (withExt "toml")
              (withExt "rs")
            ]
          }
        '';
        invariants = builtins.seq (lib.debug.throwTestFailures {
          description = "flake invariants";
          failures = lib.debug.runTests invariantTests;
        }) (pkgs.writeText "invariants" (lib.concatLines (lib.attrNames invariantTests)));
        eval =
          let
            evalDrv = pkgs.writeText "eval.json" sharedEvalJson;
            osCheckLeaks = sourceLeaksIn "checks" {
              eval = evalDrv;
              inherit (self'.checks) activation-scripts consumer-contract;
            };
          in
          assert lib.assertMsg (osCheckLeaks == [ ]) "OS check source leaks: ${toString osCheckLeaks}";
          evalDrv;
        zellij-statusbar-clippy = pkgs.local.zellij-statusbar.tests.clippy;
        zellij-statusbar-test = pkgs.local.zellij-statusbar.tests.test;
        atuin-init =
          let
            atuin = lib.getExe pkgs.wrapped.atuin;
          in
          mkCheck "atuin-init" [ ] ''
            ${atuin} pty-proxy init zsh > "$TMPDIR/pty-proxy.zsh"
            substituteInPlace "$TMPDIR/pty-proxy.zsh" --replace-fail \
              '  elif __atuin_pty_proxy_answer=$(atuin __internal pty-proxy-active 2>/dev/null) &&' \
              '  elif [[ -n ''${ATUIN_PTY_PROXY_SOCKET-} ]]; then'
            HOME="$TMPDIR" ${atuin} init zsh > "$TMPDIR/init.zsh"
            substituteInPlace "$TMPDIR/init.zsh" \
              --replace-fail 'export ATUIN_SESSION=$(atuin uuid)' 'export ATUIN_SESSION' \
              --replace-fail 'if [[ -z ''${__atuin_pty_proxy_owns_tty-} ]] && [[ -n ''${ATUIN_PTY_PROXY_ACTIVE-} ]]; then' 'if [[ -t 0 && -t 1 ]]; then' \
              --replace-fail '(ATUIN_SHELL=zsh atuin __internal prepare-search-index >/dev/null 2>&1 &)' ""
          '';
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
            fullScripts = scripts.full or [ ];
            localScripts = scripts.local or [ ];
            posixScripts = scripts.posix or [ ];
            shellcheckEnables = lib.concatStringsSep "," [
              "avoid-negated-conditions"
              "avoid-nullary-conditions"
              "check-unassigned-uppercase"
              "deprecate-which"
              "quote-safe-variables"
              "require-double-brackets"
              "useless-use-of-cat"
            ];
          in
          pkgs.runCommandLocal "activation-scripts"
            {
              __structuredAttrs = true;
              strictDeps = true;
              nativeBuildInputs = [
                pkgs.shellcheck
                pkgs.writableTmpDirAsHomeHook
              ];
              inherit
                fullScripts
                localScripts
                posixScripts
                shellcheckEnables
                ;
            }
            ''
              for script in "''${fullScripts[@]}" "''${localScripts[@]}"; do
                bash -n "$script"
              done
              if (( ''${#localScripts[@]} )); then
                shellcheck --enable="$shellcheckEnables" "''${localScripts[@]}"
              fi
              for script in "''${posixScripts[@]}"; do
                sh -n "$script"
              done
              if (( ''${#posixScripts[@]} )); then
                shellcheck -s sh "''${posixScripts[@]}"
              fi
              touch "$out"
            '';
        consumer-contract =
          let
            pkgsNoFleet = import inputs.nixpkgs {
              inherit system;
              overlays = [
                (import ../packages/_overlay.nix {
                  inherit (inputs)
                    crane
                    pyproject-nix
                    rust-overlay
                    uv2nix
                    ;
                })
              ];
              config.allowUnfree = true;
            };
            pkgsOverlay = import inputs.nixpkgs {
              inherit system;
              overlays = [ self.overlays.default ];
              config.allowUnfree = true;
            };
            vanillaPkgs = import inputs.nixpkgs { inherit system; };
            linuxPkgs =
              if pkgs.stdenv.hostPlatform.isLinux then
                vanillaPkgs
              else
                import inputs.nixpkgs { system = "x86_64-linux"; };
            ociImage = self.lib.oci.mkNixDevImage linuxPkgs { };
            ociIndex = self.lib.oci.mkMultiArchIndex vanillaPkgs {
              name = "contract-oci";
              perArch.amd64 = ociImage;
            };
            baseEnv = self.lib.envs.mkDevEnv pkgs {
              name = "contract";
              packages = [ pkgs.jq ];
            };
            extEnv = baseEnv.withPackages [ pkgs.fd ];
            overrideEnv = baseEnv.overrideEnv { name = "contract-override"; };
            composedEnv = self.lib.envs.composeEnvSlices pkgs "contract" [
              { packages = [ pkgs.jq ]; }
            ];
            mkConsumerNixos =
              extraModules:
              inputs.nixpkgs.lib.nixosSystem {
                system = "x86_64-linux";
                modules = [
                  self.nixosModules.traefik
                  self.nixosModules.traefik
                  self.nixosModules.tailscale
                  {
                    local.site.network = {
                      domain = "example.test";
                      services.demo.host = "demo.example.test";
                      tailnet.magicDnsSuffix = "example.ts.net";
                    };
                    local.routes.demo.port = 8080;
                    fileSystems."/".device = "/dev/null";
                    boot.loader.grub.enable = false;
                    system.stateVersion = "26.11";
                  }
                  {
                    local.site.network.services.extra.host = "extra.example.test";
                  }
                ]
                ++ extraModules;
              };
            baseNixos = mkConsumerNixos [ ];
            traefikOff = mkConsumerNixos [ { services.traefik.enable = lib.mkForce false; } ];
            tailscaleOff = mkConsumerNixos [ { disabledModules = [ self.nixosModules.tailscale ]; } ];
            serializedServices = builtins.unsafeDiscardStringContext (
              builtins.toJSON {
                traefik = baseNixos.config.services.traefik.dynamicConfigOptions;
                tailscale = {
                  inherit (baseNixos.config.services.tailscale)
                    enable
                    extraUpFlags
                    extraSetFlags
                    ;
                };
              }
            );
            contractTests = {
              testOverlayFleetFree = {
                expr = pkgsNoFleet.local ? oxfmt && pkgsNoFleet.local ? zellij-statusbar;
                expected = true;
              };
              testDefaultOverlayAndTreefmt = {
                expr = pkgsOverlay.local ? oxfmt && builtins.isString (self.lib.mkTreefmt vanillaPkgs { }).drvPath;
                expected = true;
              };
              testStandaloneWrapperModules = {
                expr =
                  builtins.isString (self.lib.wrapperModules.bat.wrap { pkgs = vanillaPkgs; }).drvPath
                  && builtins.isString (self.lib.wrapperModules.delta.wrap { pkgs = vanillaPkgs; }).drvPath
                  && builtins.isString (self.lib.wrapperModules.ripgrep.wrap { pkgs = vanillaPkgs; }).drvPath;
                expected = true;
              };
              testEnvsApi = {
                expr =
                  baseEnv.drvPath != extEnv.drvPath
                  && lib.isDerivation extEnv.tools
                  && lib.isDerivation overrideEnv.tools
                  && lib.isDerivation composedEnv.tools;
                expected = true;
              };
              testOciApi = {
                expr = builtins.isString ociImage.drvPath && builtins.isString ociIndex.drvPath;
                expected = true;
              };
              testNixosConsumerIsolation = {
                expr =
                  baseNixos.config.local.site.network.services ? demo
                  && baseNixos.config.local.site.network.services ? extra
                  &&
                    baseNixos.config.services.traefik.dynamicConfigOptions.http.routers.demo.rule
                    == "Host(`demo.example.test`)"
                  && baseNixos.config.local.servicePorts.demo == 8080
                  && lib.elem 443 baseNixos.config.networking.firewall.allowedTCPPorts
                  && !(lib.elem 443 traefikOff.config.networking.firewall.allowedTCPPorts)
                  && !(lib.hasInfix flakeConfig.local.network.domain serializedServices)
                  && !(lib.hasInfix flakeConfig.local.network.github.owner serializedServices)
                  && baseNixos.config.services.tailscale.enable
                  && !tailscaleOff.config.services.tailscale.enable;
                expected = true;
              };
            };
          in
          builtins.seq (lib.debug.throwTestFailures {
            description = "consumer contract";
            failures = lib.debug.runTests contractTests;
          }) (pkgs.writeText "consumer-contract-${system}" (lib.concatLines (lib.attrNames contractTests)));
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
              jq -en \
                --slurpfile attrs "$NIX_ATTRS_JSON_FILE" \
                --argjson wasm "$wasm_bytes" '
                def forbidden: [.[] | .path | select(test("apple-sdk|clang-wrapper|gcc-wrapper|stdenv-darwin"))];
                $attrs[0] |
                [
                  (select($wasm > 2097152) | "statusbar.wasm \($wasm) > 2097152 B"),
                  (.statusbar | length | select(. != 1) | "statusbar closure has \(.) store paths (expected 1 self-contained WASM)"),
                  (add(0, .devShell[].narSize) | select(. > 1932735283) | "devShell closure \(.) > 1932735283 B"),
                  (.devShell | forbidden | select(length > 0) | "forbidden devShell references: \(join(", "))"),
                  (.nakedProbe | forbidden | select(length > 0) | "forbidden mkDevEnv probe references: \(join(", "))")
                ] | (select(length > 0) | join("; ") | error), true
              ' > /dev/null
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
      };
    };
}
