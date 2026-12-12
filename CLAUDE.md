# [CLAUDE]

Agent conventions, tool contracts, and verification commands for `Parametric_Forge`, a composable Nix platform, package overlay, dev-environment library, and multi-OS `nix-darwin`, NixOS, and Home Manager flake for `aarch64-darwin`, `aarch64-linux`, and `x86_64-linux` with hosts `macbook`, `sandbox`, `derby`, and `lucky`. `AGENTS.md` is a symlink to this file.

## [01]-[FOLDER_BOUNDARIES]

`modules/` and `packages/` are the only non-dot root directories. `inputs.import-tree ./modules` loads every `.nix` file under `modules/` as a flake-parts module and skips `_`-prefixed paths (`_templates/`, `_manifest.nix`, `_overlay.nix`):

| [INDEX] | [DIRECTORY]           | [OWNERSHIP]                                                                                               |
| :-----: | :-------------------- | :-------------------------------------------------------------------------------------------------------- |
|  [01]   | `modules/apps/`       | Desktop apps and IDEs (`adobe`, `blender/`, `f3d`, `libreoffice`, `parallels`, `unreal`, `vscode`)        |
|  [02]   | `modules/cli/`        | CLIs and `local.wrappers.*` (`bat`, `bottom`, `doppler`, `eza`, `fastfetch`, `procs`, `rclone`, `tlrc`)   |
|  [03]   | `modules/dev/`        | Toolchains (`buildbroker`, `containers`, `dotnet`, `duckdb`, `git`, `github`, `mise` [Wave F], `node`)    |
|  [04]   | `modules/hosts/`      | Host schema (`hosts`), `install`, `probes`, and host configs (`macbook`, `sandbox`, `derby`, `lucky`)     |
|  [05]   | `modules/macos/`      | Darwin UX, Homebrew, `Casks/` (6), `applications`, `catalog`, `desktop`, `defaults.js`, `launchd`         |
|  [06]   | `modules/media/`      | Media tools and colocated `local.wrappers.*` (`packages`, `svgo`, `video-sheets`, `whisper`)              |
|  [07]   | `modules/packages/`   | Packages (`nixpkgs`, `packages`, `wrappers`, `hammer`, `update-pins.{nix,py}`, `_manifest`, `_overlay`)   |
|  [08]   | `modules/repo/`       | Flat outputs: `exports`, `checks`, `formatter`, `ci`, `drvs`, `oci`, `vm-tests`, `bench` (`bench.py`)     |
|  [09]   | `modules/services/`   | Fleet services (`atuin`, `github-runner`, `niks3`, `nx-cache`, `postgresql`, `rustfs`, `traefik`)         |
|  [10]   | `modules/shell/`      | Shell tools (`carapace`, `fzf`, `starship`, `zoxide`) and `zsh/{aliases,completion,plugins,zsh}`          |
|  [11]   | `modules/system/`     | OS/HM core (`darwin`, `environment`, `hardware`, `home-manager`, `network`, `nix`, `nixos`, `redeploy`)   |
|  [12]   | `modules/terminal/`   | Key chords and terminals (`chords`, `karabiner`, `tmux`, `wezterm/`, `zellij/`)                           |
|  [13]   | `modules/theme/`      | Flake-level theme tokens (`colors`) and typography (`fonts`)                                              |
|  [14]   | `modules/_templates/` | Consumer flake templates (`default`, `rust-polyglot`, `devshell`), auto-derived into `flake.templates`    |
|  [15]   | `packages/`           | `pkgs.local` (`flakenv`, 17 `npm-tools` on `nodejs_27`, `uv-tools`, `zellij-statusbar`, 4 patches)        |
|  [16]   | `.github/`            | Node 24 `actions/nix-env/`, `workflows/{build-cache,update-pins}.yml`, `actions.lock`, `jactionlint.yaml` |

Structural rules:
- Each file holds one dendritic subject, exports `generic`, `darwin`, `nixos`, `homeManager`, `local.wrappers.*`, and `options.local.*`
- Single root `flake.lock` only; `flake.nix` imports `[ flake-parts.modules.flake.flakeModules (inputs.import-tree ./modules) ]` with zero `|>`
- `modules/repo/exports.nix` owns `options.flake.{lib,darwinConfigurations,templates}` and projects `config.processedFlake` directly
- `exports.nix` hides `modules`, exposes top-level `{nixos,darwin,home}Modules`, and exports `flakeModules.{default,formatter}`
- Exported OS and HM modules import `siteOptions` and read `config.local.site.{network,users,hosts,applications}` rather than outer `config.local`
- Libraries, modules, wrappers, and `.github/` hold zero hardcoded product or engine names outside allowlists (`testNoHardcodedProductIds`)
- File names match their subject, without class prefixes (`cli-`, `darwin-`) or banned stems (`common`, `utils`, `helpers`, `misc`, `core`, `meta`)
- Paths stay within 4 segments under `modules/` and 5 repo-wide (`packages/zellij-statusbar/.cargo/config.toml` is the sole exempt single-child dir)
- `packages/flakenv/` holds zero `.cargo/` dir, and the repo plus templates hold zero `.envrc` files (`strayEnvrc` check)
- Run `git add` on new or deleted files before evaluating, formatting, or building because flakes ignore untracked files
- Flake options live under `local.{adobe,applications,ci,devShells,extraOverlays,hosts,manifest,network,probes,roles,theme,typography,users}`
- Flake wrapper and terminal layout options live under `local.{wrappers,zellij}`
- Shared config options live under `local.{host,user,site,nix,dotnet,ports,servicePorts}`
- Darwin options live under `local.{darwin.{volumes,devCacheDir,sysctl,maxfiles,tmpfsScratch,acHighPowerMode},homebrew,spotlight,nix.storeUuid}`
- NixOS options live under `local.{atuin,routes,storage,runners,postgresql,machineSecrets,docker,systemd,hardware,server,tailscale,traefik}`
- NixOS VM and workstation options live under `local.{vm,virtualisation,workstation}`
- HM options live under `local.{activationStamps,applications,atuin,buildbroker,cacheBase,carapace,copyAppsRoot,copyAppPackages,directories}`
- Additional HM options live under `local.{duckdb,envs,jsonPatches,mcpMuxer,rclone,redeploy,resolvedEnv,secrets,shell,theme,typography,zellij,zsh}`
- Wave E keeps `local.{agentEnv,mise,shell.scrubPathPatterns}` and `local.mcpMuxer.legacyLabels` for `mise.nix` coexistence until Wave F removes them
- Flake `_module.args`: `aspects`, `siteOptions`, `portOptions`, `mkDerived`, `mkHost`, `deploySshOpts`, `mkDeployNode`, `stampStatInit`, `launchdJob`
- Remaining flake `_module.args`: `localPackageNames`, `localPkgDeps`, `pythonFor`, `mkRustToolchain`, `mkChords`
- `perSystem` `_module.args`: `pkgs`, `localPackages`; `perSystem.options.local.apps` maps derivations into `apps`
- Darwin `_module.args`: `mkStampGate`; Home Manager `_module.args`: `pkgFor`, `unpackDebugpy`, `chords`, `zsh{Compiled,Init,Order,TermGuard}`
- `local.hosts.<name>` composes `class`, `system`, `modalities`, `roles`, `aspects`, `deploy`, `homeManager`, `stateVersion`, `user`, `os`, `hm`
- `hosts.nix` derives `isDarwin`, `xdg`, `profileDir`, `sshUser`, `fqdn`, `address`, `addresses`, `secretItems`, `logDir`, and host paths
- `builder` rows (`maxJobs`, `speedFactor`, `features`) populate `nix.buildMachines` (`nixos-test` and `uid-range` on NixOS peers)
- `cores` stays unset globally (`0`), with explicit host caps on `derby` (`4`) and `sandbox` (`2`)
- `portOptions` (`modules/system/network.nix`) enforces a compile-time bijective port ledger via `local.ports` and `local.servicePorts`
- `nixos.traefik` maps `local.routes` rows (with `subroutes`) to `local.site.network.services.<name>.host`, gating `paths` behind `allowlist`
- `modules/system/nix.nix` owns Nix `2.36.0` `sharedNixSettings`, `flake.lib.ciNixConf.{base,strictEval}`, and host-truthful NixOS `system-features`
- `modules/system/nix.nix` also owns `role-server` `services.harmonia.gc`, GFS `angrr`, role-split `nix-index-database`, and `optionsDoc`
- `modules/packages/pins.json` is the sole release and extension pin lockfile, written by `update-pins.py` with sorted keys and 4-space indent
- Root `ruff.toml`, `ty.toml`, and `statix.toml` configure every linter and formatter run
- Use `makeBinaryWrapper` for static wrappers (`makeShellWrapper` for `--run`), `writeShellApplication` for deps, `writeShellScriptBin` raw

## [02]-[FILE_ORGANIZATION]

Files group declarations into sections under dividers, `<marker>` is the file's line comment (`#`, `//` in JavaScript, JSONC, and Rust, `--` in Lua):

```text
<marker> --- [<SECTION>] -----------------------------------------------------------------

<declaration>

  <marker> --- [<GROUP>]

  <member>
```

Nix module files read in one order:
1. Outer argument set, then a flake-level `let` that ends at `in`
2. `flake.modules.<class>.<name> =` and the module's argument set
3. Module `let` sections, then `in`, then body sections

[LET_SECTIONS]: Let sections follow dependency order, a binding sits in or after the sections of everything it reads

| [INDEX] | [LABEL]   | [HOLDS]                                                                     |
| :-----: | :-------- | :-------------------------------------------------------------------------- |
|  [01]   | `[PATHS]` | Paths and executable paths more than one declaration reads                  |
|  [02]   | Data      | Rows and lookup tables named for their data (`[EXCLUSIONS]`, `[MODES]`)     |
|  [03]   | Builders  | Helper functions and row builders (`[BIND_ROWS]`)                           |
|  [04]   | Programs  | Derivations named for the program or file they produce (`[KARABINER_JSON]`) |

[BODY_SECTIONS]: Body sections follow table order, and a file omits a section it holds nothing for

| [INDEX] | [LABEL]                      | [HOLDS]                                                                         |
| :-----: | :--------------------------- | :------------------------------------------------------------------------------ |
|  [01]   | `[OPTIONS]`                  | `options.*` declarations, every later attribute written as `config.<path>`      |
|  [02]   | `[MODULE_ARGUMENTS]`         | `_module.args`                                                                  |
|  [03]   | `[DEFINITIONS]`, `[CATALOG]` | Values for `local.*` options (host files name it for the host), catalog rows    |
|  [04]   | `[USER_SERVICES]`            | Systemd user services and timers                                                |
|  [05]   | `[PACKAGES]`, `[HOMEBREW]`   | `home.packages` and `environment.systemPackages`, `homebrew.*`                  |
|  [06]   | Tool sections                | One `programs.<tool>`, `services.<name>`, or defaults domain with its variables |
|  [07]   | `[CONFIG_FILES]`             | `xdg.configFile`, `home.file`, and `environment.etc`, or one file by its name   |
|  [08]   | `[ACTIVATION]`               | Activation scripts, or a section named for their subject                        |
|  [09]   | `[LAUNCHD]`                  | `launchd` agents and daemons                                                    |
|  [10]   | `[ZSH_INIT]`                 | `programs.zsh.envExtra` and `initContent` fragments from outside `shell/zsh/`   |
|  [11]   | `[COMPLETION]`               | Carapace specs and completion files                                             |
|  [12]   | `[OUTPUTS]`                  | `flake.*` and perSystem `apps`, `checks`, and `packages`                        |

[DIVIDERS]: One label names one concept in every file
- Section dividers end in dashes at column 90 at any indent, subsection dividers carry no dashes at their members' indent
- One blank line sits on each side of a divider, except where nixfmt or oxfmt owns the spacing
- Argument sets, `inherit` lines, module-path `imports`, file imports, and aliases of one attribute path precede the first divider
- Every other declaration sits under a divider, and comments state a non-obvious reason in one line
- Subsections appear in a section holding more than one member group, and then every member sits under one
- Bindings read by one body attribute move into it, a derivation or builder keeps a let section named for its output
- Rows that sibling attributes share keep a let section named in their field's terms (`[SPARKLE]`, `[MULTITOUCH]`)
- Labels appear once per file as sections, let sections take the program name and body sections the tool name (`[COMMA_PICKER]`, `[COMMA]`)
- Labels name a tool, option key, program, or file in its field's terms, without platform or class affixes (`_DARWIN`, `BASE_`)
- Groups split by a platform conditional repeat their label in each branch
- Session variables sit in their tool's section, `[SESSION_VARIABLES]` holds them where the session environment is the subject
- Body attributes are dotted paths at body indent, and a namespace attrset (`programs = {`) flattens when its members carry dividers
- `lib.mkIf` and `lib.mkMerge` values keep their inner dividers, as sections first in the body or as subsections under one section
- Files exporting more than one module open one section per module key (`[BASE]`, `[DARWIN]`, `[DEV]`), whose dividers take subsection form
- Dividers and comments inside `''` strings are string content

[LANGUAGES]: Each language maps its constructs to labels
- `packages/` recipes: argument set, let sections, then `# --- [PACKAGE]` at column 0 above the recipe expression
- Python, Rust, Lua, JavaScript, jq: `[TYPES]`, `[CONSTANTS]`, `[MODELS]`, `[ERRORS]`, `[SERVICES]`, `[OPERATIONS]`, `[COMPOSITION]`, `[EXPORTS]`
- Rust: `mod` lines are `[COMPOSITION]`, `pub use` lists `[EXPORTS]`, `impl` blocks sit with their type
- Workflows and actions: `[WORKFLOW]` or `[ACTION]`, then `[INPUTS]` and `[JOBS]` or `[STEPS]`, each job a subsection named for its id
- TOML, `.editorconfig`, `.gitignore`, and `.gitattributes`: one section per table or tool, named for it
- Casks: one `# --- [CASK]` section above the `cask` block
- JSONC under `.vscode/`: one section per extension configured, spaced as oxfmt writes it

## [03]-[LOCAL_PACKAGES]

`modules/packages/_overlay.nix` (`flakeInputs: final: prev:`, fleet-input-free) builds `pkgs.local` with `lib.makeScopeWithSplicing'`, and `modules/packages/wrappers.nix` builds `pkgs.wrapped` and exports 24 `flake.lib.wrapperModules` through `nix-wrapper-modules` (post-Wave-D, retiring `local.wrappers.direnv`):
- `mkBinaryRelease` builds each release row of `_manifest.nix` through the `cli` or `bundle` builder or a named recipe
- `lib.filesystem.packagesFromDirectoryRecursive` imports `packages/` via `self.newScope`
- `newScope` injects `craneLib`, `mkCraneLib`, `mkDotnetModule`, `mkPackageOverride`, `rustBin`, `manifest.pins`, `pyproject-nix`, and `uv2nix`
- `mkPackageOverride` disables `doCheck`/`doInstallCheck`, strips `updateScript`, adds `passthru.tripwire`, and sets `passthru.nixUpdate = [ ]`
- `modules/packages/nixpkgs.nix` sets `_module.args.pkgs`, injects `deploy-rs` via `extraOverlays`, and exports `overlays.*` and `lib.versions`
- `packages/flakenv/` builds the zero-`.envrc` Rust 2024 project-environment router and cache engine via `crane` (zero `.cargo/` dir)
- `packages/npm-tools/` bundles 17 Node CLIs on `pkgs.nodejs_27` (`pnpm-lock.yaml` `linguist-generated`), plus `pkgs.slidev-cli`
- `packages/` retains 4 `.patch` files (`packages/atuin/threads-batch.patch` and 3 `packages/buildbroker/*.patch`)
- `_manifest.nix` marks `ilspycmd.any` (`local.ilspycmd`) and `dotnet-{counters,dump,stack,trace}` `envOnly = true` (omitted from `home.packages`)

Recipes in `packages/` reach upstream packages through `pkgs.<name>` and local siblings as unqualified arguments (`whisper-cpp`, `opencolorio`, `ffmpeg-full`). An unqualified argument naming the recipe itself resolves to the recipe and recurses forever.

Package conventions:

| [INDEX] | [AVOID]                                                 | [USE]                                                                 |
| :-----: | :------------------------------------------------------ | :-------------------------------------------------------------------- |
|  [01]   | `<name>.overrideAttrs` on an unqualified self-name arg  | `mkPackageOverride pkgs.<name>` or `pkgs.<name>.override`             |
|  [02]   | Naming overrides `<name>-current` or shadowing `pkgs.*` | `pkgs.local.<name>` with the upstream name                            |
|  [03]   | `src` or `version` built inside `mkPackageOverride`     | Literal `version` and `src` in `packages/<pkg>.nix` for `nix-update`  |
|  [04]   | Upstream `updateScript` on overrides                    | `nix-update` flags in `passthru.nixUpdate`                            |
|  [05]   | `__noChroot = true` or hand-kept CI chain files         | `passthru.ciWeight` on heavy packages, chains from `flake.lib.ciPlan` |
|  [06]   | Upstream-identical builds in CI chains                  | `meta.hydraPlatforms = [ ]`, which drops the package alone            |

`_manifest.nix` reads `pins.json` and exposes `pins`, update `sources`, release `packages`, and `tools` rows as `config.local.manifest`. `testLocalPackageHygiene` rejects collisions, downgrades, missing `meta.description`, and missing `meta.license`; `testOverlayTripwires` flags stale local overrides.

Input `llm-agents` keeps its own nixpkgs, and its binaries substitute from `https://cache.numtide.com` (`local.network.caches.numtide`, priority `50`, `workstationOnly = true`) on workstations alone.

`packages/zellij-statusbar` builds a standalone Rust 2024 crate via `crane` (`buildDepsOnly`) for `wasm32-wasip1` with `wasm-opt -Oz`. `checks.zellij-statusbar-{clippy,test}` run `clippy -D warnings` and `cargo test` under `wasmtime`, and `testZellijTileParity` holds `Cargo.lock` `zellij-tile`/`zellij-utils` at `pkgs.local.zellij-unwrapped.version`.

## [04]-[BINARY_CACHE_AND_SECRETS]

Private cache `https://nix-cache.parametric-arsenal.cloud?priority=45` (`nixos.niks3` on `lucky`, input `niks3`, R2 bucket `nix-cache`) answers `401` to unauthenticated reads and writes. Nix queries `cache.nixos.org` (`40`), `private` (`45`), and workstation-only `cache.numtide.com` (`50`):
- Local Nix reads authenticate through `netrc-file = ~/.local/state/op/nix-netrc` (or `/run/secrets/nix-netrc` on zero-HM servers)
- GitHub API calls authenticate through `!include ~/.local/state/op/nix-tokens.conf`
- `secrets-refresh` writes both files out of store with mode `0600`
- Keep netrc credentials, API tokens, and signing keys out of `/nix/store`, flake files, and git history
- Keep `NIX_CACHE_API_TOKEN` out of `session.sh` and the GUI environment
- `flake.lib.ciPlan` (`modules/repo/ci.nix`) derives cacheable `packages`, deployable `hosts`, `reachabilityRoots`, and `devShellRoots`
- `flake.lib.ciNixConf` (`modules/system/nix.nix`) defines `base` (`always-allow-substitutes = true`, `max-jobs = "auto"`) and `strictEval`
- `.github/actions/nix-env` (`node24`) probes `/api/cache-config`, runs sidecar telemetry, refreshes `0600` OIDC netrc, and uploads via `niks3`
- `redeploy switch` builds locally and pushes nothing; CI fills the private cache

## [05]-[COMMANDS_AND_VERIFICATION]

Run every command standalone from repository root, never chained with `&&`:

| [INDEX] | [TASK]                             | [COMMAND]                                                                                      |
| :-----: | :--------------------------------- | :--------------------------------------------------------------------------------------------- |
|  [01]   | Format and lint repository         | `nix fmt -- --ci`                                                                              |
|  [02]   | Run flake checks                   | `nix flake check`                                                                              |
|  [03]   | Evaluate every system              | `nix flake check --all-systems --no-build`                                                     |
|  [04]   | Lint local Homebrew casks          | `brew style modules/macos/Casks/*.rb`                                                          |
|  [05]   | Inspect derived CI cache plan      | `nix eval --option allow-import-from-derivation false --json .#lib.ciPlan`                     |
|  [06]   | Refactor invariance oracle         | `nix eval --json .#lib.drvPaths`                                                               |
|  [07]   | Export fleet and NixOS inventory   | `nix eval --option allow-import-from-derivation false --json .#lib.inventory`                  |
|  [08]   | Shell, eval, and repo benchmarks   | `nix run .#bench -- [--suite all\|shell\|eval\|repo] [--json] [--save TAG] [--compare latest]` |
|  [09]   | Local package quality audit        | `nix run .#hammer` (`nixpkgs-hammering`)                                                       |
|  [10]   | Update packages, pins, and actions | `nix run .#update-pins` (casks too when `brew` is on `PATH`)                                   |
|  [11]   | Update one kind of pin             | `nix run .#update-pins -- --packages\|--pins\|--tools\|--actions\|--casks\|--flake`            |
|  [12]   | Preview or narrow an update        | `nix run .#update-pins -- --dry-run\|--filter REGEX\|--verify\|--jobs N\|<pkg>`                |
|  [13]   | Build host configuration           | `redeploy build`                                                                               |
|  [14]   | Activate host configuration        | `redeploy switch`                                                                              |
|  [15]   | Activate and upgrade Homebrew apps | `redeploy switch --upgrade`                                                                    |
|  [16]   | Upgrade Homebrew apps alone        | `redeploy upgrade`                                                                             |
|  [17]   | Clean Nix, caches, and Homebrew    | `redeploy clean [--dry]`                                                                       |
|  [18]   | Roll back, list, or diff           | `redeploy rollback [gen]`, `redeploy generations`, `redeploy diff`                             |
|  [19]   | Check fleet health and backups     | `redeploy health [--json] [--quick] [--deep]`                                                  |
|  [20]   | Store and build statistics         | `redeploy stats`                                                                               |
|  [21]   | Inspect configuration in REPL      | `redeploy repl`                                                                                |
|  [22]   | Refresh 1Password cache and netrc  | `secrets-refresh [--reauth] [--files-only]`                                                    |
|  [23]   | Deploy VPS hosts through deploy-rs | `redeploy deploy [node...] [-- deploy args]`                                                   |
|  [24]   | Reinstall a VPS host, wiping disk  | `redeploy install <host> [nixos-anywhere args]`                                                |

`nix flake check` builds per-system checks across every system, Tier-1 Linux container tests (`test-{traefik-allowlist,machine-secrets}`), and Tier-2 KVM + install VM tests on `x86_64-linux` (`vm-test-{service-stack,deploy-rollback}`, `install-<host>`):
- `actions-lint`: `jactionlint`, `zizmor`, `.github/*.jq` compile/unit tests, Node 24 `nix-env` unit tests, and `--json-format` guard
- `activation-scripts`: `bash -n` and 7-flag `shellcheck` over Darwin, HM-enabled NixOS, `darwinVolumeMounts`, `darwinBootScripts`, `nixosPreSwitch`
- `apps`: zero-realization `bash -n` and `shellcheck` over `local.apps` and `flakeModules.envs` setup apps
- `atuin-init`: verifies `atuin` `pty-proxy init zsh` and `init zsh` patch targets
- `closure-budget`: multi-surface narSize and SDK-cleanliness guard over `devShells.default`, `mkDevEnv`, and `zellij-statusbar`
- `consumer-contract`: fleet-free `_overlay.nix`, `overlays.default`, `mkTreefmt`, standalone `wrapperModules`, `lib.envs`, Linux NixOS isolation
- `deploy-schema`: zero-realization JSON Schema validation of `self.deploy` against `deploy-rs/interface.json`
- `devShells`: zero-context `drvPath` oracle for every active devShell
- `eval`: hoisted host toplevels, `probes`, context-free `nixosInventory`, fleet route bijection, `niks3Priority`, `osEvalTests`
- `invariants`: zero-OS-eval assertions (`testFlakeSchemaClean`, `testTemplateHygiene`, `testRepoHygiene`, `strayEnvrc`, `testNoHardcodedProductIds`)
- Additional `invariants`: `testNoSiteClosureLeak`, `testFlakeLockHygiene`, `testNiks3PinPrefixDisjoint`, `testInventoryContextFree`
- Parity `invariants`: `testCiNixConfParity`, `testChordsCollisions`, `testApplicationCatalog`, `testZellijTileParity`
- Package and isolation `invariants`: `testLocalPackageHygiene`, `testOverlayTripwires`, `testRcloneNoStoreSecrets`, `testSourceIsolation`
- Rust and lint checks: `flakenv-{clippy,test}`, `zellij-statusbar-{clippy,test}`, `luacheck`, `nix-lint`, `python-lint`, `tombi`, `treefmt`
- Template verification check: `templates`

## [06]-[AGENT_TOOL_CONTRACTS]

Verified CLI and evaluation contracts for agents in this repository:
- `nh`: `programs.nh.flake = host.flakeRoot` sets `NH_FLAKE` on HM hosts, and builds run through embedded `rom` (`--no-rom` disables it)
- `nh search options` takes `--scope=nix-darwin` or `--scope=home-manager` with `=` (aliases `nsd`, `nsh`)
- `dix`: use subcommands (`dix diff <old> <new>`, `dix last --output=json`, `dix snapshot`)
- Offline search: `nix-search-tv print --offline --indexes <nixpkgs|home-manager|nixos|darwin|noogle> | rg <term>`
- `flakeModules.envs` (`modules/dev/envs/builders.nix`) builds `devShells.<system>.<name>` via `mkNakedShell` and `envs.fromManifests`
- `flakenv` activates `flake.nix` + `flake.lock` shells via `devEnvRoutes` without `.envrc`, keeping `direnv` for 3rd-party `.envrc`
- `configureDopplerScopes` (`modules/cli/doppler.nix`) sets a Doppler scope for each `local.users.<name>.repositories` row with `doppler`
- Iterate with `nix eval .#darwinConfigurations.macbook.config.<attr>`, `nix eval --json .#lib.inventory`, and `nix eval --json .#lib.drvPaths`
- `COMMA_PICKER` writes candidates to stderr when stderr lacks a TTY, `TERM` is `dumb`, or `CI`/`CLAUDECODE`/`CODEX_CI`/`AGENT` is set
- `modules/system/nix.nix` sets `lint-url-literals` and `lint-short-path-literals` to `warn` locally and `fatal` in `ciNixConf.strictEval`
- `redeploy clean` runs validated `angrr` (`osConfig.local.nix.angrrConfig`) before `harmonia-gc`
- `redeploy rollback [gen]` calls `darwin-rebuild --rollback` or `--switch-generation`, and `nh os rollback` on NixOS
- `rclone-mount` (`up`/`down`/`list`) uses `nfsmount` with `/sbin/umount` (`--fskit` opt-in) on macOS and `/run/wrappers/bin/fusermount3` on Linux
- `rsync-local` and `rsync-vps` guard FileProvider hydration via `cloudGuard`; `cloud-evict` evicts items and `uaf-purge-ai` resets UAF sets
