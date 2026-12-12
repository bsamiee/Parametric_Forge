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
            strayEnvrc = lib.optional (builtins.pathExists (tmpl.path + "/.envrc")) name;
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
        strayEnvrc =
          lib.filter (p: baseNameOf p == ".envrc") allFiles
          ++ lib.optional (builtins.pathExists (root + "/.envrc")) ".envrc";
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
  // {
    testCiNixConfParity = {
      expr = self.lib.ciNixConf;
      expected = (lib.importJSON ../../.github/actions/nix-env/versions.json).nixConf;
    };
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
    ) ((hmEvalOf cfg).config.local.redeploy.package.passthru.remoteScripts or { })
    ++ lib.optional ((hmEvalOf cfg).config.local.envs.scripts.agentEnvBash5Sh or null != null) (
      builtins.toFile "${host}-agent-env-bash5.sh" (
        builtins.unsafeDiscardStringContext (hmEvalOf cfg).config.local.envs.scripts.agentEnvBash5Sh
      )
    );
  hmPosixScriptsOf =
    host: cfg:
    [
      (builtins.toFile "${host}-session-env.sh" (
        builtins.unsafeDiscardStringContext (hmEvalOf cfg).config.local.shell.sessionEnvSh
      ))
    ]
    ++ lib.optional ((hmEvalOf cfg).config.local.envs.scripts.agentEnvSh or null != null) (
      builtins.toFile "${host}-agent-env.sh" (
        builtins.unsafeDiscardStringContext (hmEvalOf cfg).config.local.envs.scripts.agentEnvSh
      )
    );
  hmZshScriptsOf =
    host: cfg:
    lib.optional ((hmEvalOf cfg).config.local.envs.scripts.zshHook or null != null) (
      builtins.toFile "${host}-flakenv-hook.zsh" (
        builtins.unsafeDiscardStringContext (hmEvalOf cfg).config.local.envs.scripts.zshHook
      )
    );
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
      posix = lib.optionals (hasHm cfg) (hmPosixScriptsOf host cfg);
      zsh = lib.optionals (hasHm cfg) (hmZshScriptsOf host cfg);
    };
  nixosHmActivationScripts = host: cfg: {
    full = [
      (builtins.toFile "${host}-activate.sh" (
        builtins.unsafeDiscardStringContext cfg.config.system.activationScripts.script
      ))
    ];
    local = hmScriptsOf host cfg;
    posix = hmPosixScriptsOf host cfg;
    zsh = hmZshScriptsOf host cfg;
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
          zsh = [ ];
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
          let
            nixEnvNpmRoot = lib.fileset.toSource {
              root = ../../.github/actions/nix-env;
              fileset = lib.fileset.unions [
                ../../.github/actions/nix-env/package.json
                ../../.github/actions/nix-env/package-lock.json
              ];
            };
            nixEnvNodeModules = pkgs.importNpmLock.buildNodeModules {
              npmRoot = nixEnvNpmRoot;
              nodejs = pkgs.nodejs_24;
            };
          in
          mkCheck "actions-lint"
            [
              pkgs.esbuild
              pkgs.gh-actions-lock
              pkgs.jactionlint
              pkgs.jq
              pkgs.nodejs_24
              pkgs.zizmor
            ]
            ''
              mkdir -p "$TMPDIR/work/.git"
              ln -s ${srcOf [ ../../.github ]}/.github "$TMPDIR/work/.github"
              (cd "$TMPDIR/work" && jactionlint --profile pedantic --strict-exit --no-online --shellcheck=${lib.getExe pkgs.shellcheck})
              zizmor --offline --min-severity medium "$TMPDIR/work/.github"
              (cd ${srcOf [ ../../.github ]} && GH_ACTIONS_LOCK_REPO_ROOT="$PWD" gh-actions-lock --verify-local)

              # Offline TypeScript typecheck & esbuild rebuild-drift guard against committed nix-env/dist/{index,sidecar}.mjs
              mkdir -p "$TMPDIR/nix-env-build"
              cp -r "$TMPDIR/work/.github/actions/nix-env/src" "$TMPDIR/work/.github/actions/nix-env/package.json" "$TMPDIR/work/.github/actions/nix-env/tsconfig.json" "$TMPDIR/nix-env-build/"
              ln -s ${nixEnvNodeModules}/node_modules "$TMPDIR/nix-env-build/node_modules"
              (
                cd "$TMPDIR/nix-env-build"
                ./node_modules/.bin/tsc --noEmit
                esbuild src/index.ts src/sidecar.ts --bundle --minify --preserve-symlinks --platform=node --target=node24 --format=esm \
                  --banner:js="import { createRequire as __createRequire } from 'node:module'; const require = __createRequire(import.meta.url);" \
                  --outdir="$TMPDIR/rebuilt" --out-extension:.js=.mjs
              )
              diff -u "$TMPDIR/work/.github/actions/nix-env/dist/index.mjs" "$TMPDIR/rebuilt/index.mjs"
              diff -u "$TMPDIR/work/.github/actions/nix-env/dist/sidecar.mjs" "$TMPDIR/rebuilt/sidecar.mjs"

              # format.jq unit assertions
              jq -L "$TMPDIR/work/.github" -ne 'include "format";
                ([ {name: "a", size: 100}, {name: "b|c", size: 2048} ] | [table({size: "-:"})] | length == 4)
                  and (0 | iec) == "0 B"
                  and (1024 | iec) == "1.0 KiB"
                  and ("2026-12-12T03:00:00.123456Z" | epoch) == 1797044400
                  and (90000 | duration) == "1d 01h"
                  and ((try ([] | table({})) catch .kind) == "no_rows")
                  and ((try ([{a: 1}] | table({a: "bad"})) catch .kind) == "unknown_rule")' >/dev/null

              # cache.jq unit assertions (reachability, connected-component toposort, LPT bins, merged hosts + cached_pins)
              jq -L "$TMPDIR/work/.github" -ne 'include "cache";
                {
                  runners: {"x86_64-linux": {runner: "ubuntu-26.04", maxBins: 2}},
                  packages: {"x86_64-linux": [
                    {name: "base", drvPath: "/nix/store/1.drv", outputs: ["/nix/store/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa-base"], deps: [], weight: 4},
                    {name: "app", drvPath: "/nix/store/2.drv", outputs: ["/nix/store/bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb-app"], deps: ["base"], weight: 10},
                    {name: "solo", drvPath: "/nix/store/3.drv", outputs: ["/nix/store/cccccccccccccccccccccccccccccccc-solo"], deps: [], weight: 6},
                    {name: "unreached", drvPath: "/nix/store/4.drv", outputs: ["/nix/store/dddddddddddddddddddddddddddddddd-unreached"], deps: [], weight: 2}
                  ]},
                  hosts: [{name: "vps", system: "x86_64-linux", runner: "ubuntu-26.04", pinName: "host-vps", pinOutput: "/nix/store/eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee-vps", installables: [".#deploy.nodes.vps.profiles.system.path"], outputs: ["/nix/store/eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee-vps"], timeout: 60}],
                  devShellRoots: [{name: "env-x64", system: "x86_64-linux", runner: "ubuntu-26.04", pinName: "env-x64", pinOutput: "/nix/store/ffffffffffffffffffffffffffffffff-env", installables: [".#lib.ciEnvRoots.x86_64-linux"], outputs: ["/nix/store/ffffffffffffffffffffffffffffffff-env"], timeout: 45}]
                }
                | (exists_request(["/nix/store/1.drv","/nix/store/2.drv","/nix/store/3.drv"]) | .keys | length == 5)
                  and (misses({exists: ["ffffffffffffffffffffffffffffffff.narinfo"]}; ["/nix/store/1.drv","/nix/store/2.drv","/nix/store/3.drv"]; "")
                    | .cached == 1 and .total == 5
                      and (.matrix | length == 2)
                      and (.matrix[0].packages | map(.name) == ["base", "app"])
                      and (.matrix[1].packages | map(.name) == ["solo"])
                      and (.hosts | map(.name) == ["vps"])
                      and (.cached_pins == [{pinName: "env-x64", pinOutput: "/nix/store/ffffffffffffffffffffffffffffffff-env"}]))
                  and (misses({exists: ["aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.narinfo","bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb.narinfo","cccccccccccccccccccccccccccccccc.narinfo","eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee.narinfo","ffffffffffffffffffffffffffffffff.narinfo"]}; ["/nix/store/1.drv","/nix/store/2.drv","/nix/store/3.drv"]; "") | [misses_summary] | length == 3)
                  and (misses({exists: []}; ["/nix/store/1.drv"]; "vps") | .matrix == [] and (.hosts | map(.name) == ["vps"]))
                  and ({info: {"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb-app": {closureSize: 2048}}} | [build_summary([{name: "app", outputs: ["/nix/store/bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb-app"]}]; 4096; 65)] | length == 7)' >/dev/null

              # diagnostics.jq unit assertions (gate, cache_io, signed_iec, dix 3.0.0 changed, flake_lock, action_lock, stale, cache_prune)
              jq -L "$TMPDIR/work/.github" -ne 'include "diagnostics";
                (1024 | signed_iec) == "+1.0 KiB"
                  and (-2048 | signed_iec) == "-2.0 KiB"
                  and (0 | signed_iec) == "0 B"
                  and ({a: {result: "success"}, b: {result: "skipped"}} | [gate_summary("https://github.com"; "o/r"; "42")] | length == 8)
                  and ([{name: "pnpm", op: "restore", outcome: "hit", bytes: 4096, ms: 1500}] | [cache_io_summary(8192; "/nix")] | length == 7)
                  and ({host: "host1", diff: {paths: {old: 10, new: 11, added: 1, removed: 0}, diffs: [
                    {kind: "version", name: "nix", status: "upgraded", versions: [{kind: "changed", old: {name: "2.35"}, new: {name: "2.36"}}]},
                    {kind: "version", name: "foo.patch", status: "upgraded", versions: [{kind: "changed", old: {name: "1"}, new: {name: "2"}}]},
                    {kind: "version", name: "bar", status: "upgraded", versions: [{kind: "changed", old: {name: "bar.tar.gz"}, new: {name: "bar2.tar.gz"}}]}
                  ]}} | ([dix_drv_diff] | join("\n")) | contains("`nix`") and (contains("foo.patch") | not) and (contains("`bar`") | not))
                  and ({size_old: 1000, size_new: 3097152, paths: {old: 1, new: 2, added: 1, removed: 0}, diffs: [
                    {kind: "version", name: "big", status: "upgraded", size_old: 1000, size_new: 3097152, size_delta: 3096152, versions: [{kind: "changed", old: {name: "1.0"}, new: {name: "2.0"}}]}
                  ]} | ([dix_binary_delta("host-derby")] | join("\n")) | contains("[CLOSURE_DELTA]") and contains("Largest closure size movers"))
                  and ([
                    {nodes: {root: {inputs: {nixpkgs: "nixpkgs"}}, nixpkgs: {locked: {type: "tarball", url: "https://releases.nixos.org/nixpkgs/nixpkgs-1/nixexprs.tar.xz", rev: "1111111111111111111111111111111111111111", lastModified: 1796000000}}, dep: {locked: {type: "github", owner: "o", repo: "r", rev: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", lastModified: 1796000000}}}},
                    {nodes: {root: {inputs: {nixpkgs: "nixpkgs"}}, nixpkgs: {locked: {type: "tarball", url: "https://releases.nixos.org/nixpkgs/nixpkgs-2/nixexprs.tar.xz", rev: "2222222222222222222222222222222222222222", lastModified: 1796864000}}, dep: {locked: {type: "github", owner: "o", repo: "r", rev: "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb", lastModified: 1796864000}}}}
                  ] | [flake_lock_updates] | length == 2 and any(.[]; .change | contains("NixOS/nixpkgs/compare/")))
                  and ([
                    null,
                    {"o/r/.github/actions/nix-env@v1.0.0": {commit: "sha1-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}, "o/no-commit@v1": {}}
                  ] | [action_lock_updates] | length == 2)
                  and ([
                    {"o/r/.github/actions/nix-env@v1.0.0": {ref: "v1.0.0", commit: "sha1-1111111111111111111111111111111111111111"}},
                    {"o/r/.github/actions/nix-env@v1.1.0": {ref: "v1.1.0", commit: "sha1-2222222222222222222222222222222222222222"}}
                  ] | [action_lock_updates] | .[0].change | contains("https://github.com/o/r/compare/1111111111111111111111111111111111111111...2222222222222222222222222222222222222222"))
                  and ({nodes: {root: {inputs: {}}, old: {locked: {lastModified: 1700000000}}}} | stale_lock_inputs(1797000000; 30) | length == 1)
                  and ([{actions_caches: [
                    {id: 1, key: "nix-eval-v1-aaaaaaaa", ref: "refs/heads/main", version: "v1", created_at: "2026-12-01T00:00:00Z", last_accessed_at: "2026-12-01T00:00:00Z", size_in_bytes: 1024},
                    {id: 2, key: "nix-eval-v1-bbbbbbbb", ref: "refs/heads/main", version: "v1", created_at: "2026-12-02T00:00:00Z", last_accessed_at: "2026-12-02T00:00:00Z", size_in_bytes: 2048}
                  ]}] | cache_prune_families | (length == 1 and .[0].deleted[0].id == 1) and ([cache_prune_summary("refs/heads/main"; 1796256000)] | join("\n") | contains("Deleted 1 superseded entries")))' >/dev/null

              # Verify gate_errors emits ::error:: to stdout, 0 bytes to stderr, and exits 1
              set +e
              jq -L "$TMPDIR/work/.github" -r 'include "diagnostics"; gate_errors' \
                <<<'{"build":{"result":"failure"}}' >"$TMPDIR/gate.out" 2>"$TMPDIR/gate.err"
              gate_rc=$?
              set -e
              [[ $gate_rc -eq 1 ]]
              grep -q '^::error title=Job did not pass::build: failure$' "$TMPDIR/gate.out"
              [[ ! -s "$TMPDIR/gate.err" ]]

              # pins.jq unit assertions (tool locks, 6 local casks incl. sf-symbols@beta.rb, truncation)
              jq -L "$TMPDIR/work/.github" -ne 'include "diagnostics"; include "pins";
                {run:"https://example.test/1",commit:"`abc`",
                 lock:[{nodes:{root:{inputs:{nixpkgs:"nixpkgs"}},nixpkgs:{locked:{type:"github",owner:"NixOS",repo:"nixpkgs",rev:"1111111111111111111111111111111111111111",lastModified:1796000000}}}},
                       {nodes:{root:{inputs:{nixpkgs:"nixpkgs"}},nixpkgs:{locked:{type:"github",owner:"NixOS",repo:"nixpkgs",rev:"2222222222222222222222222222222222222222",lastModified:1797000000}}}}],
                 actions:[{"a/b@v1":{ref:"v1",commit:"sha1-1111111111111111111111111111111111111111"}},{"a/b@v2":{ref:"v2",commit:"sha1-2222222222222222222222222222222222222222"}}],
                 packages:[{a:"1.0"},{a:"2.0"}],releases:[{r:{version:"1"}},{r:{version:"2"}}],
                 uvHeadless:[{ruff:"0.1"},{ruff:"0.2"}],uvWorkstation:[{httpx:"0.27"},{httpx:"0.28"}],pnpmLock:[{oxlint:"1.0"},{oxlint:"1.1"}],
                 casks:"HEAD:modules/macos/Casks/sf-symbols@beta.rb:  version \"1\"\ntree:modules/macos/Casks/sf-symbols@beta.rb:  version \"2\"",
                 files:"flake.lock\n",
                 dix:[{host:"macbook",diff:{paths:{old:1,new:2,added:1,removed:0},
                       diffs:[{kind:"version",name:"nix",status:"upgraded",versions:[{kind:"changed",old:{name:"2.35"},new:{name:"2.36"}}]}]}}]}
                | ([pull_request_body(flake_lock_updates; action_lock_updates; dix_drv_diff)] | join("\n")) | contains("`2.35`") and contains("`2.36`") and contains("`sf-symbols@beta`") and contains("Python tool") and contains("Node tool")' >/dev/null
              jq -L "$TMPDIR/work/.github" -ne 'include "diagnostics"; include "pins";
                {run:"https://example.test/2",commit:"`def`",
                 lock:[{nodes:{root:{inputs:{}}}},{nodes:{root:{inputs:{}}}}],actions:[{},{}],packages:[{},{}],releases:[{},{}],
                 uvHeadless:[{},{}],uvWorkstation:[{},{}],pnpmLock:[{},{}],casks:"",
                 files:"flake.lock\n\n",
                 dix:[{host:"macbook",diff:{paths:{old:1,new:45,added:44,removed:0},
                       diffs:[range(42) | {kind:"version",name:"pkg-\(.)",status:"upgraded",versions:[{kind:"changed",old:{name:"1.0"},new:{name:"2.0"}}]}]}}]}
                | ([pull_request_body(flake_lock_updates; action_lock_updates; dix_drv_diff)] | join("\n")) | contains("changed `flake.lock`") and contains("_Showing first 40 of 42")' >/dev/null

              # Node 24 nix-env unit tests
              node --input-type=module - "$TMPDIR/work/.github/actions/nix-env/dist" <<'EOF'
              import assert from "node:assert/strict";
              import { pathToFileURL } from "node:url";

              const distDir = process.argv[2];
              const sidecar = await import(pathToFileURL(`''${distDir}/sidecar.mjs`).href);
              const idx = await import(pathToFileURL(`''${distDir}/index.mjs`).href);

              // (a) 64-bit ActivityId preservation via ES2025 context.source
              const rec = sidecar.parseNixRecord('{"action":"start","id":9007199254740993123,"parent":9007199254740993122,"type":105,"fields":["/nix/store/abc-x.drv"]}');
              assert.equal(rec.id, "9007199254740993123");
              assert.equal(rec.parent, "9007199254740993122");

              // (b) --json-format 2 basename key normalization + cache.nixos.org-1: & substitutedPaths exclusion
              const parsedInfo = idx.parsePathInfoJson(JSON.stringify({
                version: 2,
                storeDir: "/nix/store",
                info: {
                  "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa-upstream": { narSize: 100, signatures: ["cache.nixos.org-1:abc"] },
                  "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb-subbed": { narSize: 200, signatures: [] },
                  "cccccccccccccccccccccccccccccccc-local": { narSize: 300, signatures: [] },
                },
              }));
              const localOnly = idx.filterLocalOnlyPaths(
                [
                  "/nix/store/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa-upstream",
                  "/nix/store/bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb-subbed",
                  "/nix/store/cccccccccccccccccccccccccccccccc-local",
                  "/nix/store/dddddddddddddddddddddddddddddddd-skip.drv",
                ],
                parsedInfo,
                new Set(["/nix/store/bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb-subbed"]),
              );
              assert.deepEqual(localOnly, ["/nix/store/cccccccccccccccccccccccccccccccc-local"]);

              // (c) Fork-PR gate: authRead=true without OIDC omits netrc-file AND extra-substituters
              const forkConf = idx.buildSessionNixConf({
                cacheUrl: "https://nix-cache.example.test?priority=45",
                cachePublicKeys: ["nix-cache.example.test-1:abc="],
                authRead: true,
                hasOidc: false,
                netrcPath: "/tmp/netrc",
                socketPath: "/tmp/log.sock",
                upload: false,
                uploadMode: "post",
                hookWrapper: "",
                strictEval: false,
                strictEvalSettings: {},
                extraConf: "",
              });
              assert.equal(forkConf.includes("netrc-file"), false);
              assert.equal(forkConf.includes("extra-substituters"), false);
              assert.equal(forkConf.includes("extra-trusted-public-keys"), false);

              // (d) renderNixTelemetry renders [NIX_TELEMETRY], FOD annotations, and ANSI-stripped failure logs <= 900_000 bytes
              const rendered = idx.renderNixTelemetry(
                {
                  nix_version: "2.36.0",
                  substituters: { "cache.nixos.org": { hits: 3, bytes: 4096, p50_ms: 12, p90_ms: 25 } },
                  download_bytes: 4096,
                  narinfo_p50_ms: 12,
                  narinfo_p90_ms: 25,
                  builds: [{ drv: "/nix/store/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa-broken.drv", status: "failed", ms: 5000 }],
                  hash_mismatches: [{ drv: "/nix/store/bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb-fod.drv", specified: "sha256-aaa", got: "sha256-bbb" }],
                  pushed_count: 1,
                  pushed_bytes: 512,
                  push_seconds: 2,
                  peak_rss_bytes: 1048576,
                  free_bytes: 1073741824,
                },
                { "/nix/store/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa-broken.drv": `\x1b[31mboom\x1b[0m ''${"x".repeat(950_000)}` },
              );
              assert.equal(rendered.markdown.includes("### [NIX_TELEMETRY]"), true);
              assert.equal(rendered.annotations[0], "::error title=Hash mismatch (fod.drv)::specified sha256-aaa, got sha256-bbb");
              assert.equal(rendered.markdown.includes("\x1b["), false);
              assert.equal(rendered.markdown.includes("boom"), true);
              assert.ok(Buffer.byteLength(rendered.markdown, "utf8") <= 900_000);

              // (e) niks3 argv omits restated --max-concurrent-uploads 30
              const pushArgs = idx.buildNiks3PushArgs({ serverUrl: "https://cache.test", authTokenScript: "node tok.mjs", stdin: true });
              const hookArgs = idx.buildNiks3HookServeArgs({ serverUrl: "https://cache.test", authTokenScript: "node tok.mjs", socketPath: "/tmp/h.sock", dbPath: "/tmp/h.db" });
              assert.equal(pushArgs.includes("--max-concurrent-uploads"), false);
              assert.equal(hookArgs.includes("--max-concurrent-uploads"), false);
              EOF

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
            zshScripts = scripts.zsh or [ ];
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
                pkgs.zsh
              ];
              inherit
                fullScripts
                localScripts
                posixScripts
                zshScripts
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
              for script in "''${zshScripts[@]}"; do
                zsh -n "$script"
              done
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
      }
      // lib.optionalAttrs (localPackages ? flakenv) {
        flakenv-clippy = pkgs.local.flakenv.tests.clippy;
        flakenv-test = pkgs.local.flakenv.tests.test;
      };
    };
}
