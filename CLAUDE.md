# [CLAUDE]

Agent conventions, tool contracts, and verification commands for `Parametric_Forge`, a `nix-darwin`, NixOS, and Home Manager flake for `aarch64-darwin`, `aarch64-linux`, and `x86_64-linux` with hosts `macbook` and `sandbox`. `AGENTS.md` is a symlink to this file.

## [01]-[FOLDER_BOUNDARIES]

`modules/` and `packages/` are the only non-dot root directories. `inputs.import-tree ./modules` loads every `.nix` file under `modules/` as a flake-parts module and skips `_`-prefixed files:

| [INDEX] | [DIRECTORY]               | [OWNERSHIP]                                                                                                  |
| :-----: | :------------------------ | :----------------------------------------------------------------------------------------------------------- |
|  [01]   | `modules/flake/`          | Flake modules `users`, `network`, `services`, `ci`, `checks`, `drvs`, `bench` with `bench.py`, `formatter`   |
|  [02]   | `modules/flake/envs/`     | `local.envs` schema, dev shells, and generated hook (`envs`), Rasm rows from its mise files (`rasm`)         |
|  [03]   | `modules/flake/packages/` | Package set (`nixpkgs`, `packages`, `hammer`, `update-pins`, `_manifest`, `_overlay`, `pins.json`)           |
|  [04]   | `modules/hosts/`          | Host schema (`hosts.nix`), probes (`probes.nix`), one file per host (`macbook`, `sandbox`, `derby`, `lucky`) |
|  [05]   | `modules/base/`           | `flake.modules.generic.base` cross-OS system modules (`environment`, `nix`, `security`, `users`)             |
|  [06]   | `modules/darwin/`         | `darwin.base`: `adobe`, `environment`, `homebrew`, `nix`, `security`, `spotlight` (`spotlight.js`), `system` |
|  [07]   | `modules/darwin/Casks/`   | Tap `local/casks` cask files (`blender@daily`, `f3d-app`, `mrv2`, `voicebox`)                                |
|  [08]   | `modules/nixos/`          | `nixos.*`: `environment`, `nix`, `secrets`, `security`, `server`, `system`, `tailscale`, `users`, `vm-guest` |
|  [09]   | `modules/nixos/`          | Services hosts opt into: `traefik`, `atuin`, `niks3`, `rustfs`, `nx-cache`, `github-runner`                  |
|  [10]   | `modules/home/`           | Home Manager groups `apps`, `cli`, `dev`, `macos`, `media`, `shell`, `terminal`, `theme`                     |
|  [11]   | `modules/home/`           | Root files `environment`, `home-manager` (settings, `_module.args`), `maintenance`, `redeploy`               |
|  [12]   | `packages/`               | Recipes `packagesFromDirectoryRecursive` adds to `pkgs.local`, folders for patched, Rust, or npm-locked ones |
|  [13]   | `.github/`                | `actions/setup-nix/`, `workflows/{build-cache,update-pins}.yml`, jq modules `{cache,format,pins}.jq`         |

Structural rules:
- Each file holds one subject, exports the classes that subject needs, and may declare its `options.local.*` schema
- Flake-level options, data, and outputs go in `modules/flake/`, and the host schema, builder, and declarations in `modules/hosts/`
- Classes `generic`, `darwin`, `nixos`, and `homeManager` go in `modules/base/`, `modules/darwin/`, `modules/nixos/`, and `modules/home/<group>/`
- Home Manager groups sort files by program kind, and each file picks its class (`base`, `dev`, `media`, `darwin`)
- Name files for the program or subject they configure, without class prefixes (`cli-`, `darwin-`) or mechanism words (`core`, `profile`, `utils`)
- Subjects keep one file name across classes (`base/nix.nix`, `darwin/nix.nix`, `nixos/nix.nix`)
- Home Manager tools with configuration get a file named for the tool, and package-only tools go in their folder's `packages.nix`
- Aliases and functions typed at the prompt go in `shell/zsh/aliases.nix`, and file type and URL handlers in `macos/handlers.nix`
- App identities (`id`, `path`, `bins` that `bundled-cli` wraps onto `PATH`) go in the `local.applications` catalog or the app's own module
- Tools spanning files get a folder: `apps/blender/`, `shell/zsh/`, `terminal/wezterm/`, and `terminal/zellij/` sit at the 5-segment limit
- `_` marks non-module `.nix` files a sibling imports (`_manifest.nix`, `_overlay.nix`)
- Shell scripts, jq filters, and tool settings stay inline in their consumer, values shared across modules go in a typed option
- Tool modules set their own session variables and fill `local.maintenance.tasks`, `local.carapace.specs`, and `local.directories`
- Repository, project, and organization names appear once in the typed option that owns them (`local.users.<name>.repositories`, `local.network`)
- Programs with their own linter or formatter sit beside their consumer without a prefix (`spotlight.js`, `events.lua`)
- Paths stay within 5 segments, with no `default.nix` and no single-child directory except `packages/zellij-statusbar/.cargo`
- Run `git add` on new or deleted files before evaluating, formatting, or building, since flakes ignore untracked files
- Typed flake-level state lives under `local.network`, `users`, `hosts`, `probes`, `profiles`, `envs`, and `manifest`
- Typed configuration state lives under `local.host` and `local.user` (identity), `local.env`, `local.nix`, and Darwin `local.homebrew`
- Typed NixOS service state lives under `local.routes`, `local.storage`, and `local.runner`
- Typed Home Manager state lives under `local.applications`, `copyAppsRoot`, `secrets`, `redeploy`, `duckdb`, `mise`, `agentEnv`, `zellij`, `typography`, `theme`
- Flake `_module.args`: `mkHost`, `mkDeployNode`, `vzSystem`, `launchdJob`, `mkUserService`, `localPackageNames`, `localPkgDeps`, `mkDotnetTool`, `pythonFor`, `mkEnvHook`, `mkRustToolchain`
- `perSystem` `_module.args`: `pkgs`, `localPackages`, `localDrvs`, `mkApp`
- Darwin `_module.args`: `mkStampGate`
- Home Manager `_module.args`: `pkgFor`, `withStamp`, `mergeAppJson`, `wrapPackage`, `unpackDebugpy`, `chords`, `zsh{Compiled,Init,Order,TermGuard}`
- `local.hosts.<name>` sets `kind`, `system`, `profile`, `user`, `os`, and `hm`, `hosts.nix` derives `isVm`, `isVps`, `sshUser`, `fqdn`, `address`, `secretItems`, `logDir`, and paths
- VPS hosts name `vps.provider`, whose `vps-<provider>` module sets the disko disk, firmware, console, and resolvers
- `builder` rows (`maxJobs`, `features`) become other hosts' `nix.buildMachines`, and `cores` stays fleet-wide since ssh-ng sends the client's value
- Fleet scaffolding (`nixos-vps`, `external-linux`, `nixos.server`, deploy-rs, Tailscale, VM drivers) stays, evaluated through `local.probes`
- Each NixOS service file exports `nixos.<service>`, hosts list it in `os` beside `nixos.traefik`, and `local.routes.<service>` sets its port
- `nixos.traefik` turns each `local.routes` row into a router at `local.network.services.<name>.host`, with `paths` rows behind `allowlist`
- `local.network.domain` names the zone, and `local.network.services` derives each service's `host` and `url` from it
- NixOS services read 1Password items as files through opnix (`nixos/secrets.nix`), referenced by `onePassword.ref`, never literal `op://`
- `nixos/secrets.nix` holds every opnix consumer at `ConditionPathExists` on `machineSecrets.opServiceAccount`, so a host without the token boots
- `modules/base/environment.nix` (`local.env`) owns `systemEnv` (no home paths), `userEnv`, their union `sharedEnv`, XDG layout, .NET SDK, and Linux `machineSecrets`
- `modules/home/theme/colors.nix` (`local.theme`) owns palette tokens, the ANSI table, roles, and `LS_COLORS`, and each tool maps roles itself
- `modules/home/terminal/chords.nix` owns key chords for Karabiner-Elements, WezTerm, and Zellij
- User-domain macOS defaults go in Home Manager `targets.darwin.defaults`, root-domain rows in nix-darwin `system.defaults`
- `modules/flake/packages/pins.json` is the only release and extension pin lockfile, written by `update-pins.py` with sorted keys and 4-space indent
- Root `ruff.toml` and `ty.toml` configure every reader of Python files (editors, `python-lint`, `ruff-format`), `statix.toml` every statix run
- Keep `|>` out of `flake.nix`
- Use `makeBinaryWrapper` for static wrappers (`makeShellWrapper` for `--run` alone) and `writeShellApplication` for scripts with runtime inputs
- Use `writeShellScriptBin` for closure-free one-liners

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
|  [04]   | `[USER_SERVICES]`            | `mkUserService` imports                                                         |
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

`modules/flake/packages/_overlay.nix` builds `pkgs.local` with `lib.makeScope prev.newScope`:
- `mkBinaryRelease` builds each release row of `_manifest.nix` through the `cli` or `bundle` builder or a named recipe
- `lib.filesystem.packagesFromDirectoryRecursive` imports `packages/` through `self.newScope { inherit mkPackageOverride pins; }`
- Recipes read extension pins as `pins.<name>.assets.<system>` (`github-runner` takes its container Node build from `github-runner-node24`)
- `mkPackageOverride` disables `doCheck` and `doInstallCheck`, strips `updateScript`, and sets `passthru.nixUpdate = [ ]` on a new `src`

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

`_manifest.nix` reads `pins.json` and exposes `pins`, update `sources`, release `packages`, and `tools.{npm,dotnet,uv}` rows (`commands`, `headless`, `env`) as `config.local.manifest`. `mkDotnetTool` installs a `tools.dotnet` row naming `rids` from its system's runtime package, native ones without the SDK. `testLocalPackageHygiene` rejects `packages/` names that collide with release rows and downgrades from nixpkgs.

Input `llm-agents` keeps its own nixpkgs, and its `coderabbit-cli`, `mcp-remote`, `officecli`, and Linux-only `antigravity-cli`, `claude-code`, and `codex` substitute from `https://cache.numtide.com` (`local.network.caches.numtide`, priority `45`) on hosts alone, since CI builds no `llm-agents` package.

`packages/zellij-statusbar` builds a standalone Rust 2024 crate (empty `[workspace]`) for `wasm32-wasip1` with `wasm-opt -Oz`. It embeds `settings` (default `tests/fixture.json`), and its `settings-check` bin rejects a document `Config` cannot decode during install. `checks.zellij-statusbar` runs `clippy -D warnings` and `cargo test` under `wasmtime`. `testZellijTileParity` holds the `Cargo.lock` versions of `zellij-tile` and `zellij-utils` at `pkgs.local.zellij-unwrapped.version`.

## [04]-[BINARY_CACHE_AND_SECRETS]

Private cache `https://nix-cache.parametric-arsenal.cloud?priority=50` (`nixos.niks3` on `lucky`, input `niks3`, R2 bucket `nix-cache`) answers `401` to unauthenticated reads and writes. Nix queries it after `cache.nixos.org` (priority `40`) and `cache.numtide.com` (priority `45`):
- Local Nix reads authenticate through `netrc-file = ~/.local/state/op/nix-netrc`
- GitHub API calls authenticate through `!include ~/.local/state/op/nix-tokens.conf`
- `secrets-refresh` writes both files out of store with mode `0600`
- Keep netrc credentials, API tokens, and signing keys out of `/nix/store`, flake files, and git history
- Keep `NIX_CACHE_API_TOKEN` out of `session.sh` and the GUI environment
- `flake.lib.ciPlan` (`modules/flake/ci.nix`) derives CI chains in pure Nix: `builtins.genericClosure` components, `lib.toposort`, greedy LPT bins
- Each chain is one connected component in topological order, and no chain depends on another
- `ciPlan` leaves out packages with `meta.hydraPlatforms = [ ]` or `allowSubstitutes = false`, and their dependents keep a chain
- `niks3` OIDC policy grants `bsamiee/Parametric_Forge` read and write on `refs/heads/main` and `refs/heads/update/*`, read alone on `pull_request`
- `niks3` keeps its index in a local PostgreSQL 19 over peer authentication, and its daily GC drops closures older than 30 days
- Traefik admits `/metrics` and `/api/cache-stats` from tailnet addresses (`local.network.tailnet.cidrs`) alone
- `.github/actions/setup-nix` runs `Mic92/niks3-action`, which uploads builds outside pull requests, and refreshes a `0600` OIDC netrc every 180s
- `setup-nix` installs the hosts' `nix.package` version and sets `sandbox = relaxed` on macOS
- `update-pins --flake` rewrites the `setup-nix` installer version and the `zellij-statusbar` Rust channel after `nix flake update`
- `update-pins.yml` runs `nix run .#update-pins` on `macos-26` with `github.token` alone
- `update-pins.yml` publishes `update/pins` from an `ubuntu-slim` job in environment `pins` as the `bsamiee-pins` App
- `redeploy switch` builds locally and pushes nothing, and CI fills the private cache
- `ciPlan.hosts` rows build each VPS deploy profile and `install-<host>` check in a `hosts` job after the package chains

## [05]-[COMMANDS_AND_VERIFICATION]

Run every command standalone from repository root, never chained with `&&`:

| [INDEX] | [TASK]                             | [COMMAND]                                                                                      |
| :-----: | :--------------------------------- | :--------------------------------------------------------------------------------------------- |
|  [01]   | Format and lint repository         | `nix fmt -- --ci`                                                                              |
|  [02]   | Run flake checks                   | `nix flake check`                                                                              |
|  [03]   | Evaluate every system              | `nix flake check --all-systems --no-build`                                                     |
|  [04]   | Lint local Homebrew casks          | `brew style modules/darwin/Casks/*.rb`                                                         |
|  [05]   | Inspect derived CI cache plan      | `nix eval --option allow-import-from-derivation false --json .#lib.ciPlan`                     |
|  [06]   | Refactor invariance oracle         | `nix eval --json .#lib.drvPaths`                                                               |
|  [07]   | Shell, eval, and repo benchmarks   | `nix run .#bench -- [--suite all\|shell\|eval\|repo] [--json] [--save TAG] [--compare latest]` |
|  [08]   | Local package quality audit        | `nix run .#hammer` (`nixpkgs-hammering`)                                                       |
|  [09]   | Update packages, pins, and actions | `nix run .#update-pins` (casks too when `brew` is on `PATH`)                                   |
|  [10]   | Update one kind of pin             | `nix run .#update-pins -- --packages\|--pins\|--actions\|--casks\|--flake`                     |
|  [11]   | Preview or narrow an update        | `nix run .#update-pins -- --dry-run\|--filter REGEX\|--verify\|--jobs N\|<pkg>`                |
|  [12]   | Build host configuration           | `redeploy build`                                                                               |
|  [13]   | Activate host configuration        | `redeploy switch`                                                                              |
|  [14]   | Activate and upgrade Homebrew apps | `redeploy switch --upgrade`                                                                    |
|  [15]   | Upgrade Homebrew apps alone        | `redeploy upgrade`                                                                             |
|  [16]   | Clean Nix, caches, and Homebrew    | `redeploy clean [--dry]`                                                                       |
|  [17]   | Roll back, list, or diff           | `redeploy rollback [gen]`, `redeploy generations`, `redeploy diff`                             |
|  [18]   | Store and build statistics         | `redeploy stats`                                                                               |
|  [19]   | Inspect configuration in REPL      | `redeploy repl`                                                                                |
|  [20]   | Refresh 1Password cache and netrc  | `secrets-refresh [--reauth] [--files-only]`                                                    |
|  [21]   | Deploy VPS hosts through deploy-rs | `redeploy deploy [node...] [-- deploy args]`                                                   |
|  [22]   | Reinstall a VPS host, wiping disk  | `redeploy install <host> [nixos-anywhere args]`                                                |

`nix flake check` builds the same 11 checks on every system, and `install-<host>` VM tests on `x86_64-linux`:
- `actions-lint`: `jactionlint --profile pedantic --strict-exit --no-online`, `zizmor --offline --min-severity medium`, `.github/*.jq` compile
- `activation-scripts`: `bash -n` over each Darwin activate script, `shellcheck` over local activation snippets and `nix-store-mount`
- `eval`: toplevel `drvPath` of every host and `lib.drvPaths.probes` (`vps` with its deploy-rs profile, `parallels`, `qemu`)
- `invariants`: `testChordsCollisions`, `testZellijTileParity`, `testLocalPackageHygiene`
- `luacheck` (`--std lua54`), `nix-lint` (`statix`, `deadnix -W`), `python-lint` (`ruff check`, `ty check`), and `tombi` (`tombi lint`)
- `treefmt` (`modules/flake/formatter.nix`, no unmatched files) and `zellij-statusbar` (`clippy` and `wasmtime` tests)
- `apps`: builds every app program, so `writeShellApplication` runs `shellcheck` over each
- `install-<host>`: disko partitions, installs, and reboots each VPS layout under SeaBIOS in a KVM guest

Verification after edits:
- Run `nix fmt -- --ci` and `nix flake check` after every change
- Run `brew style modules/darwin/Casks/*.rb` after editing `modules/darwin/Casks/`
- Run `redeploy build` (`redeploy switch` when applying locally) to build the full Darwin system closure

## [06]-[AGENT_TOOL_CONTRACTS]

Verified CLI and evaluation contracts for agents in this repository:
- `nh`: `programs.nh.flake = host.flakeRoot` sets `NH_FLAKE`, and builds run through embedded `rom` (`--no-rom` disables it)
- `nh search options` takes `--scope=nix-darwin` or `--scope=home-manager` with `=` (aliases `nsd`, `nsh`)
- `nh search prs` and `nh search issues` reject `-l`, and `--dry` has no effect on `nh darwin build`
- Pass `--dry` to preview `nh clean`
- `dix`: use subcommands (`dix diff <old> <new>`, `dix last --output=json`, `dix snapshot`), since positional `dix <old> <new>` fails
- Offline search: `nix-search-tv print --offline --indexes <nixpkgs|home-manager|nixos|darwin|noogle> | rg <term>`
- Offline detail: `nix-search-tv preview --json --indexes <idx> <key>`
- `local.envs.<name>` rows (`modules/flake/envs/`) are `devShells.<system>.<name>`: test one with `nix develop .#<name> -c true`
- A row's tools are one `buildEnv` rust-overlay toolchains join, and `<name>-setup` runs its `setup` steps, never on `cd`
- zsh `chpwd` and Claude Code `SessionStart` (`claude-env-init`) source one generated hook entering rows with `activate = true`
- The hook resolves worktrees to their repository, prepends the row's `PATH`, and restores every variable it set on leaving
- Rasm rows (`rasm`, `rasm-blender`, `rasm-ci-<job>`) keep `activate = false`, so mise stays authoritative in Rasm
- `configureDopplerScopes` (`modules/home/cli/doppler.nix`) sets a Doppler scope for each `local.users.<name>.repositories` row with `doppler`
- `mise` activates only below a directory holding a config that `local.mise.configGlobs` matches
- Single-file `dev` tools on `PATH`: `deadnix`, `statix`, `nixf`, `nixfmt`, `ruff`, `ty`, `jactionlint`, `zizmor`, `luacheck`, `tombi`, `nurl`
- Iterate with `nix eval .#darwinConfigurations.macbook.config.<attr>` and `nix eval --json .#lib.drvPaths` in place of full rebuilds
- `COMMA_PICKER` exits with candidates on stderr when stderr is no TTY, `TERM` is `dumb`, or `CI` or `CLAUDECODE` is set
- `nix-your-shell` runs without `nom`, and `bash` and `zsh` come in one version each on `PATH`
- `modules/base/nix.nix` sets `lint-url-literals` and `lint-short-path-literals` to `warn`
- CI sets both lints to `fatal` with `abort-on-warn` and `allow-import-from-derivation = false`
- Darwin `nix-maintenance` runs `angrr` with `/etc/angrr/config.toml`, validated at build time from `local.nix.angrrPolicy`
- `angrrPolicy` expires `result` roots after `3d`, before `nh clean all` with `programs.nh.clean.extraArgs`
- `programs.nh.clean.extraArgs` (`--no-gcroots`) keeps the current generation alone, with no rollback points
- NixOS runs `services.angrr` before `programs.nh.clean`
- `redeploy rollback [gen]` calls `darwin-rebuild --rollback` or `--switch-generation`, and `nh os rollback` on NixOS
