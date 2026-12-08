# [CLAUDE]

Agent conventions, tool contracts, and verification commands for `Parametric_Forge`, a `nix-darwin`, NixOS, and Home Manager flake for `aarch64-darwin`, `aarch64-linux`, and `x86_64-linux` with hosts `macbook` and `sandbox`. `AGENTS.md` is a symlink to this file.

## [01]-[FOLDER_BOUNDARIES]

`modules/` and `packages/` are the only non-dot root directories. `inputs.import-tree ./modules` loads every `.nix` file under `modules/` as a flake-parts module and skips `_`-prefixed files:

| [INDEX] | [DIRECTORY]               | [OWNERSHIP]                                                                                              |
| :-----: | :------------------------ | :------------------------------------------------------------------------------------------------------- |
|  [01]   | `modules/flake/`          | Flake modules `users`, `network`, `services`, `ci`, `apps`, `checks`, `formatter`                        |
|  [02]   | `modules/flake/packages/` | Package set (`nixpkgs`, `packages`, `update-pins`, `_manifest`, `_overlay`, `pins.json`)                 |
|  [03]   | `modules/hosts/`          | Host schema and builder (`hosts.nix`), one file per host (`macbook`, `sandbox`, `derby`, `lucky`)        |
|  [04]   | `modules/base/`           | `flake.modules.generic.base` cross-OS system modules (`environment`, `nix`, `security`, `users`)         |
|  [05]   | `modules/darwin/`         | `flake.modules.darwin.base` (`homebrew`, `nix`, `security`, `spotlight` with `spotlight.js`, `system`)   |
|  [06]   | `modules/darwin/Casks/`   | Tap `local/casks` cask files (`blender@daily`, `f3d-app`, `mrv2`, `voicebox`)                            |
|  [07]   | `modules/nixos/`          | `nixos.{base,server}` (`nix`, `security`, `server`, `system`, `tailscale`, `users`), `vm-guest.nix`      |
|  [08]   | `modules/home/`           | Home Manager groups `apps`, `cli`, `dev`, `macos`, `media`, `shell`, `terminal`, `theme`                 |
|  [09]   | `modules/home/`           | Root files `environment`, `home-manager` (settings, `_module.args`), `maintenance`, `redeploy`           |
|  [10]   | `packages/`               | Recipes `packagesFromDirectoryRecursive` adds to `pkgs.local`, with folders for patched or Rust packages |
|  [11]   | `.github/`                | `actions/setup-nix/`, `workflows/{build-cache,update-pins}.yml`, jq modules `{cache,format,pins}.jq`     |

Structural rules:
- Each file holds one subject, exports the classes that subject needs, and may declare its `options.local.*` schema
- Flake-level options, data, and outputs go in `modules/flake/`, and the host schema, builder, and declarations in `modules/hosts/`
- Classes `generic`, `darwin`, `nixos`, and `homeManager` go in `modules/base/`, `modules/darwin/`, `modules/nixos/`, and `modules/home/<group>/`
- Home Manager groups sort files by program kind, and each file picks its class (`base`, `dev`, `terminal`, `media`, `darwin`)
- Name files for the program or subject they configure, without class prefixes (`cli-`, `darwin-`) or mechanism words (`core`, `profile`, `utils`)
- Subjects keep one file name across classes (`base/nix.nix`, `darwin/nix.nix`, `nixos/nix.nix`)
- Home Manager tools with configuration get a file named for the tool, and package-only tools go in their folder's `packages.nix`
- Aliases and functions typed at the prompt go in `shell/zsh/aliases.nix`, and file type and URL handlers in `macos/handlers.nix`
- App identities (`id`, `path`) go in the `local.applications` catalog of `macos/applications.nix` or in the app's own module
- Tools spanning files get a folder: `apps/blender/`, `shell/zsh/`, `terminal/wezterm/`, and `terminal/zellij/` sit at the 5-segment limit
- `_` marks non-module `.nix` files a sibling imports (`_manifest.nix`, `_overlay.nix`)
- Shell scripts, jq filters, and tool settings stay inline in their consumer, values shared across modules go in a typed option
- Programs with their own linter or formatter sit beside their consumer without a prefix (`spotlight.js`, `events.lua`)
- `testRepoStructure` rejects `default.nix`, paths over 5 segments, and single-child directories except `packages/zellij-statusbar/{.cargo,tests}`
- Sections open with a divider padded with dashes to column 90 (`# --- [INPUTS] ---`), subsections with an indented `# --- [GROUP]`
- Dividers start with the file's comment marker (`//` in JavaScript, JSONC, and Rust, `--` in Lua), and comments state a non-obvious why alone
- Run `git add` on new or deleted files before evaluating, formatting, or building, since flakes ignore untracked files
- Typed flake-level state lives under `local.network`, `users`, `hosts`, `profiles`, and `manifest`
- Typed configuration state lives under `local.host` and `local.user` (identity), `local.env` (`generic`), and `local.nix` (`generic` and `darwin`)
- Typed Home Manager state lives under `local.applications`, `secrets`, `maintenance`, `duckdb`, `mise`, `zellij`, `typography`, and `theme`
- Flake `_module.args` holds `mkHost`, `mkDeployNode`, `launchdJob`, `mkUserService`, `localPackageNames`, and `localPkgDeps`
- `perSystem` `_module.args` holds `pkgs` and `localPackages`, and darwin `_module.args` holds `mkStampGate`
- Home Manager `_module.args` holds `pkgFor`, `withStamp`, `wrapPackage`, `chords`, `zshCompiled`, `zshInit`, and `zshOrder`
- `local.hosts.<name>` sets `kind`, `profile`, `user`, and host `os` and `hm` modules; `hosts.nix` derives paths, `fqdn`, and `sshAgentSocket`
- Fleet scaffolding (`nixos-vps`, `external-linux`, `nixos.server`, deploy-rs, Tailscale, VM drivers) stays, and `eval` probe hosts keep it evaluated
- `modules/base/environment.nix` (`local.env`) owns shared environment variables (`sharedEnv`), XDG layout, history paths, and .NET SDK root
- `modules/home/theme/colors.nix` (`local.theme`) owns palette tokens and shared projections (tmTheme, WezTerm scheme, `JQ_COLORS`)
- `modules/home/terminal/chords.nix` owns key chords for Karabiner-Elements, WezTerm, and Zellij
- User-domain macOS defaults go in Home Manager `targets.darwin.defaults`, root-domain rows in nix-darwin `system.defaults`
- `modules/flake/packages/pins.json` is the only release and extension pin lockfile, written by `update-pins.py` with sorted keys and 4-space indent
- Root `ruff.toml` and `ty.toml` configure every reader of Python files (editors, `python-lint`, `ruff-format`)
- Keep `|>` out of `flake.nix`
- Use `makeBinaryWrapper` for static wrappers (`makeShellWrapper` for `--run` alone) and `writeShellApplication` for scripts with runtime inputs
- Use `writeShellScriptBin` for closure-free one-liners

## [02]-[LOCAL_PACKAGES]

`modules/flake/packages/_overlay.nix` builds `pkgs.local` with `lib.makeScope prev.newScope`:
- `mkBinaryRelease` builds each release row of `_manifest.nix` through the `cli` or `bundle` builder or a named recipe
- `lib.filesystem.packagesFromDirectoryRecursive` imports `packages/` through `self.newScope { inherit mkPackageOverride; }`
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
|  [06]   | Upstream-identical builds in CI chains                  | `meta.hydraPlatforms = [ ]` on leaf packages, which drops their chain |

`_manifest.nix` reads `pins.json` and exposes `pins`, update `sources`, release `packages`, and `extensions.{npm-tools,dotnet-tools,uv-tools}` as `config.local.manifest`. `testPinBijectivity` keeps `sources` and `pins` in step. `testLocalPackageHygiene` rejects leaked `updateScript`, `__noChroot`, missing `meta.description` or `meta.license`, `packages/` names that collide with release rows, and downgrades from nixpkgs.

Input `llm-agents` keeps its own nixpkgs, and its `coderabbit-cli`, `mcp-remote`, `officecli`, and Linux-only `antigravity-cli`, `claude-code`, and `codex` substitute from `https://cache.numtide.com` (`local.services.caches.numtide`, priority `45`).

`packages/zellij-statusbar` builds a standalone Rust 2024 crate (empty `[workspace]`) for `wasm32-wasip1` with `wasm-opt -Oz`. `checks.zellij-statusbar` runs `clippy -D warnings` and `cargo test` under `wasmtime`, and `testZellijTileParity` holds its `zellij-tile` dependency at `pkgs.local.zellij-unwrapped.version`.

## [03]-[BINARY_CACHE_AND_SECRETS]

Private cache `https://nix-cache.parametric-arsenal.cloud?priority=50` (`niks3` on external host `lucky`) answers `401` to unauthenticated reads and writes. Nix queries it after `cache.nixos.org` (priority `40`) and `cache.numtide.com` (priority `45`):
- Local Nix reads authenticate through `netrc-file = ~/.local/state/op/nix-netrc`
- GitHub API calls authenticate through `!include ~/.local/state/op/nix-tokens.conf`
- `secrets-refresh` writes both files out of store with mode `0600`
- Keep netrc credentials, API tokens, and signing keys out of `/nix/store`, flake files, and git history
- Keep `NIX_CACHE_API_TOKEN` out of `session.sh` and the GUI environment
- `flake.lib.ciPlan` (`modules/flake/ci.nix`) derives CI chains in pure Nix: `builtins.genericClosure` components, `lib.toposort`, greedy LPT bins
- Each chain is one connected component in topological order, and no chain depends on another
- `niks3` OIDC policy grants `bsamiee/Parametric_Forge` read and write on `refs/heads/main` and `refs/heads/update/*`, read alone on `pull_request`
- `.github/actions/setup-nix` runs `Mic92/niks3-action`, which uploads builds outside pull requests, and refreshes a `0600` OIDC netrc every 180s
- `update-pins.yml` runs `nix run .#update-pins` on `macos-26` with `github.token` alone
- `update-pins.yml` publishes `update/pins` from an `ubuntu-slim` job in environment `pins` as the `bsamiee-pins` App
- `redeploy switch` builds locally and pushes nothing, and CI fills the private cache

## [04]-[COMMANDS_AND_VERIFICATION]

Run every command standalone from repository root, never chained with `&&`:

| [INDEX] | [TASK]                             | [COMMAND]                                                                                      |
| :-----: | :--------------------------------- | :--------------------------------------------------------------------------------------------- |
|  [01]   | Format and lint repository         | `nix fmt -- --ci`                                                                              |
|  [02]   | Run flake checks                   | `nix flake check`                                                                              |
|  [03]   | Evaluate every system              | `nix flake check --all-systems --no-build`                                                     |
|  [04]   | Lint local Homebrew casks          | `brew style modules/darwin/Casks/*.rb`                                                         |
|  [05]   | Inspect derived CI cache plan      | `nix eval --option allow-import-from-derivation false --json .#lib.ciPlan`                     |
|  [06]   | Refactor invariance oracle         | `nix run .#drvs`                                                                               |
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

`nix flake check` builds the same 10 checks on every system:
- `actions-lint`: `jactionlint --profile pedantic --strict-exit --no-online`, `zizmor --offline --min-severity medium`, `.github/*.jq` compile
- `activation-scripts`: `bash -n` over each Darwin activate script, `shellcheck` over local activation snippets and `nix-store-mount`
- `eval`: toplevel `drvPath` of every Darwin and NixOS host and of probe hosts `vps` (with its deploy-rs profile), `parallels`, and `qemu`
- `invariants` over files and packages: `testRepoStructure`, `testZellijTileParity`, `testLocalPackageHygiene`
- `invariants` over pins and fleet: `testPinBijectivity`, `testToolCommandUniqueness`, `testFleetInvariants`
- `invariants` over Home Manager data: `testChordsCollisions`, `testApplicationsUniqueness`, `testLaunchdLabelUniqueness`, `testThemeWcagContrast`
- `luacheck` (`--std lua54`), `nix-lint` (`statix`, `deadnix -W`), `python-lint` (`ruff check`, `ty check`), and `tombi` (`tombi lint`)
- `treefmt` (`modules/flake/formatter.nix`, no unmatched files) and `zellij-statusbar` (`clippy` and `wasmtime` tests)

Verification after edits:
- Run `nix fmt -- --ci` and `nix flake check` after every change
- Run `brew style modules/darwin/Casks/*.rb` after editing `modules/darwin/Casks/`
- Run `redeploy build` (`redeploy switch` when applying locally) to build the full Darwin system closure

## [05]-[AGENT_TOOL_CONTRACTS]

Verified CLI and evaluation contracts for agents in this repository:
- `nh`: `programs.nh.flake = host.flakeRoot` sets `NH_FLAKE`, and builds run through embedded `rom` (`--no-rom` disables it)
- `nh search options` takes `--scope=nix-darwin` or `--scope=home-manager` with `=` (aliases `nsd`, `nsh`)
- `nh search prs` and `nh search issues` reject `-l`, and `--dry` has no effect on `nh darwin build`
- Pass `--dry` to preview `nh clean`
- `dix`: use subcommands (`dix diff <old> <new>`, `dix last --output=json`, `dix snapshot`), since positional `dix <old> <new>` fails
- Offline search: `nix-search-tv print --offline --indexes <nixpkgs|home-manager|nixos|darwin|noogle> | rg <term>`
- Offline detail: `nix-search-tv preview --json --indexes <idx> <key>`
- Devshells: `nix-devshell-env` loads `devShells.<system>.default` of any other repository's `flake.nix` on `cd`, with no `.envrc` or `direnv`
- `claude-env-init` loads the same devshell in Claude Code `SessionStart`, with GC-rooted profiles under `~/.cache/nix-devshell/`
- `configureDopplerScopes` (`modules/home/cli/doppler.nix`) sets Doppler scopes for the flake root and `Rasm`
- `mise` activates only below a directory holding a config that `local.mise.configGlobs` matches
- Single-file tools on `PATH`: `deadnix`, `statix`, `nixf`, `nixfmt`, `ruff`, `ty`, `jactionlint`, `zizmor`, `luacheck`, `tombi`, `nix-tree`, `nurl`
- Iterate with `nix eval .#darwinConfigurations.macbook.config.<attr>` and `nix run .#drvs` in place of full rebuilds
- `COMMA_PICKER` exits with candidates on stderr when stderr is no TTY, `TERM` is `dumb`, or `CI` or `CLAUDECODE` is set
- `nix-your-shell` runs without `nom`, and `bash` and `zsh` come in one version each on `PATH`
- `modules/base/nix.nix` sets `lint-url-literals` and `lint-short-path-literals` to `warn`
- CI sets both lints to `fatal` with `abort-on-warn` and `allow-import-from-derivation = false`
- Darwin `nix-maintenance` runs `angrr` with `/etc/angrr/config.toml`, validated at build time from `local.nix.angrrPolicy`
- `angrrPolicy` expires `result` roots after `3d` and `nix-devshell` roots after `14d`, before `nh clean all` with `programs.nh.clean.extraArgs`
- `programs.nh.clean.extraArgs` (`--keep 3 --keep-since 3d --no-gcroots`) keeps at least 3 rollback points
- NixOS runs `services.angrr` before `programs.nh.clean`
- `redeploy rollback [gen]` calls `darwin-rebuild --rollback` or `--switch-generation`, and `nh os rollback` on NixOS
