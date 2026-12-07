# [CLAUDE]

Agent conventions, tool contracts, and verification commands for `Parametric_Forge`, a multi-OS `nix-darwin`, NixOS, and Home Manager flake (`aarch64-darwin`, `aarch64-linux`, `x86_64-linux`; hosts `macbook` and `sandbox`). `AGENTS.md` is a canonical symlink to `CLAUDE.md` so nested monorepo discovery reads one source of truth.

## [01]-[FOLDER_BOUNDARIES]

The repository has **exactly 2 non-dot root directories** (`modules/` and `packages/`). All Nix modules under `modules/` load automatically via `inputs.import-tree ./modules` (files prefixed with `_` are skipped):

| [INDEX] | [DIRECTORY]             | [OWNERSHIP]                                                                                                                                                                                                                                                                                                                                                                               |
| :-----: | :---------------------- | :---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
|  [01]   | `modules/flake/`        | Flake-parts modules owning option schemas, shared data and outputs (`org`, `hosts`, `lib`, `nixpkgs`, `packages`, `formatter`, `checks`, `_manifest`, `_overlay`, `pins.json`, `bench.py`, `update-pins.py`)                                                                                                                                                                              |
|  [02]   | `modules/hosts/`        | Host declarations: one file per managed host (`macbook`, `sandbox`) and the unmanaged tailnet peers (`external`)                                                                                                                                                                                                                                                                          |
|  [03]   | `modules/base/`         | Cross-OS system modules (`environment`, `nix`, `security`, `users`) exported under `flake.modules.generic.base`                                                                                                                                                                                                                                                                           |
|  [04]   | `modules/darwin/`       | `nix-darwin` system modules (`homebrew`, `nix`, `security`, `spotlight`, `system`) exported under `flake.modules.darwin.base`                                                                                                                                                                                                                                                             |
|  [05]   | `modules/darwin/Casks/` | Local Homebrew tap `local/casks` cask files (`blender@daily`, `f3d-app`, `mrv2`, `voicebox`)                                                                                                                                                                                                                                                                                              |
|  [06]   | `modules/nixos/`        | NixOS system modules (`networking`, `nix`, `server`, `system`, `users`, `vm-guest`) exported under `flake.modules.nixos.{base,server}`                                                                                                                                                                                                                                                    |
|  [07]   | `modules/home/`         | Home Manager modules in the groups `apps`, `cli`, `dev`, `macos`, `media`, `shell`, `terminal`, `theme` plus `environment.nix`, `lib.nix` (the `pkgFor` and `withStamp` helpers) and `maintenance.nix`, exported under `flake.modules.homeManager.{base,dev,terminal,media,darwin}`; tool folders (`shell/zsh/`, `terminal/wezterm/`, `terminal/zellij/`) reach the 5-segment depth limit |
|  [08]   | `packages/`             | Source-built and patched derivations auto-imported into `pkgs.local` (incl. `zellij-statusbar/{src/,tests/}`)                                                                                                                                                                                                                                                                             |
|  [09]   | `.github/`              | `actions/setup-nix/action.yml`, `workflows/{build-cache,update-pins}.yml`, `{cache,format,pins}.jq` (zero `chains.json`)                                                                                                                                                                                                                                                                  |

Structural rules:

- The module class a file exports decides its folder: flake-level options, data and outputs in `modules/flake/` (host data in `modules/hosts/`), `generic` in `modules/base/`, `darwin` in `modules/darwin/`, `nixos` in `modules/nixos/`, `homeManager` in `modules/home/<group>/`; never mix scopes in one module, while a file may declare the `options.local.*` schema of its own subject
- Name a file for the program or subject it configures: no category or class prefixes (`cli-`, `dev-`, `darwin-`), no mechanism words (`core`, `engine`, `profile`, `tools`, `utils`), and the same subject in different classes keeps the same name (`base/nix.nix`, `darwin/nix.nix`, `nixos/nix.nix`)
- A Home Manager tool with its own configuration lives in its own file named for the tool, in the folder for its kind of program; a tool spanning several files gets a folder; package-only tools sit in that folder's `packages.nix` under category subsections
- The `_` prefix marks only non-module `.nix` expressions imported by a sibling (`_manifest.nix`, `_overlay.nix`); other non-Nix files sit beside their consumer without it
- Zero `default.nix` barrels, zero single-child Nix directories, max 5 path segments globally (enforced by `testRepoStructure` in `checks.invariants`)
- Stage new/deleted files with `git add` before evaluating, formatting, or building (Nix flakes ignore untracked files)
- Typed cross-module state lives under `options.local.*` (`org`, `tailnet`, `services`, `users`, `profiles`, `hosts`, `host`, `user`, `manifest`, `lib`, `env`, `nix`, `applications`, `secrets`, `maintenance`, `duckdb`, `zellij`, `typography`, `theme`); keep `_module.args` strictly for pure helpers (`pkgs`, `pkgFor`, `chords`, `withStamp`, `zshCompiled`, `zshInit`, `zshOrder`)
- Keep `modules/base/environment.nix` (`options.local.env`) as sole owner of shared env vars and XDG layout (incl. `DUCKDB_HISTORY`), `modules/home/theme/colors.nix` (`options.local.theme`) as sole owner of palette tokens (incl. `programs.jq` 24-bit SGR `JQ_COLORS`), and `modules/home/terminal/chords.nix` as sole owner of key chords
- Keep `modules/flake/pins.json` as the sole release/extension pin lockfile, written in its final format (sorted keys, 4-space indent) by `modules/flake/update-pins.py` (Python 3.15, zero `nvfetcher`)
- Never use `|>` inside `flake.nix`
- Use `makeBinaryWrapper` for static binary wrappers (`makeShellWrapper` only when `--run` is required), `pkgs.writeShellApplication` for scripts with runtime dependencies, and `pkgs.writeShellScriptBin` for closure-free one-liners

## [02]-[LOCAL_PACKAGES]

`modules/flake/_overlay.nix` builds `pkgs.local` through `lib.makeScope prev.newScope`, combining binary release recipes with `lib.filesystem.packagesFromDirectoryRecursive` over `packages/` (injecting `mkPackageOverride` via `callPackage`, never `packages/_lib.nix`).

Every file in `packages/` is evaluated with `self.callPackage` inside `pkgs.local`. To avoid infinite recursion, override upstream nixpkgs packages through `pkgs.<name>.overrideAttrs` (or `(pkgs.<name>.override { ... }).overrideAttrs`) and accept local sibling packages as unqualified function arguments (`whisper-cpp`, `opencolorio`, `ffmpeg-full`).

Package conventions:

| [INDEX] | [AVOID]                                                 | [USE]                                                                   |
| :-----: | :------------------------------------------------------ | :---------------------------------------------------------------------- |
|  [01]   | `<name>.overrideAttrs` on an unqualified self-name arg  | Override `pkgs.<name>.overrideAttrs` explicitly                         |
|  [02]   | Naming overrides `<name>-current` or shadowing `pkgs.*` | Export under `pkgs.local.<name>` with canonical upstream name           |
|  [03]   | Building `src`/`version` inside `mkPackageOverride`     | Keep `version` and `src` literal in `packages/<pkg>.nix` (`nix-update`) |
|  [04]   | Keeping nixpkgs `passthru.updateScript` on overrides    | Strip `updateScript` and declare `passthru.nixUpdate = [ ... ]`         |
|  [05]   | `__noChroot = true` or hand-maintained CI chain files   | Zero `__noChroot`; annotate heavy packages with `passthru.ciWeight`     |

Binary releases and extension pins read `modules/flake/pins.json` through `modules/flake/_manifest.nix` (exposed as `config.local.manifest`). `llm-agents.nix` tools (`coderabbit-cli`, `mcp-remote`, `officecli`, plus Linux-only `antigravity-cli`, `claude-code`, `codex`) substitute from `https://cache.numtide.com` (`priority=45`, declared in `local.services.caches`). `packages/zellij-statusbar` builds as a standalone Rust 2024 crate (empty `[workspace]`) with `wasm-opt -Oz`, `clippy -D warnings`, `zellij-tile == pkgs.local.zellij-unwrapped.version` parity, and `wasmtime` integration tests (`checks.zellij-statusbar`).

## [03]-[BINARY_CACHE_AND_SECRETS]

Private binary cache `https://nix-cache.parametric-arsenal.cloud?priority=50` (`niks3` + Cloudflare R2 on `Rasm` `lucky`, PostgreSQL 19.0 with `wal_compression=zstd`/`pg_stat_statements`/`pgxpool` `pool_max_conns=20`/`pool_min_conns=2`, Traefik HTTP/3, daily GC at `03:00 UTC`, queried after `cache.nixos.org` at priority `40` and `cache.numtide.com` at priority `45`) requires authentication for reads and writes (`401` unauthenticated):

- Local Nix reads authenticate through `netrc-file = ~/.local/state/op/nix-netrc` (mode `0600`) and GitHub API through `!include ~/.local/state/op/nix-tokens.conf` (mode `0600`), both written out-of-store by `secrets-refresh`
- Never write netrc credentials, API tokens, or signing keys into `/nix/store`, flake files, or git history; keep `NIX_CACHE_API_TOKEN` out of `session.sh`/GUI env
- CI cache chains are derived purely in Nix (`flake.lib.ciPlan` in `modules/flake/lib.nix`) via `builtins.genericClosure` connected components + `lib.toposort` + greedy LPT bin packing across all 3 systems (`aarch64-darwin`, `aarch64-linux`, `x86_64-linux`), where each chain is one connected component in topological order, so no chain depends on another
- `niks3` OIDC policy grants `["read", "write"]` to `bsamiee/Parametric_Forge` on `refs/heads/main` and `refs/heads/update/*`, and `["read"]` on `pull_request` (used by `build-cache.yml` `checks` on `ubuntu-26.04-arm`); `.github/actions/setup-nix` configures `Mic92/niks3-action`, whose push daemon uploads every build outside pull requests, and refreshes a `0600` OIDC `netrc` every 180s; `update-pins.yml` runs `nix run .#update-pins` with zero secrets on `macos-26` and publishes `update/pins` in an isolated `ubuntu-slim` job as the `bsamiee-pins` App (`environment: { name: pins, deployment: false }`)
- `redeploy switch` builds locally and never pushes to the binary cache; CI populates `nix-cache.parametric-arsenal.cloud`

## [04]-[COMMANDS_AND_VERIFICATION]

Run every check standalone from repository root (never chain builds/checks with `&&`):

| [INDEX] | [TASK]                             | [COMMAND]                                                                                                         |
| :-----: | :--------------------------------- | :---------------------------------------------------------------------------------------------------------------- |
|  [01]   | Format and lint repository         | `nix fmt -- --ci`                                                                                                 |
|  [02]   | Run flake checks                   | `nix flake check` (the same 10 checks on every system; `--all-systems --no-build` for cross-OS eval)              |
|  [03]   | Lint local Homebrew casks          | `brew style modules/darwin/Casks/*.rb`                                                                            |
|  [04]   | Inspect derived CI cache plan      | `nix eval --option allow-import-from-derivation false --json .#lib.ciPlan`                                        |
|  [05]   | Refactor invariance oracle         | `nix run .#drvs`                                                                                                  |
|  [06]   | Canonical shell/eval/repo bench    | `nix run .#bench -- [--suite all\|shell\|eval\|repo] [--json] [--save TAG] [--compare latest]`                    |
|  [07]   | Local package quality audit        | `nix run .#hammer` (`pkgs.nixpkgs-hammering`)                                                                     |
|  [08]   | Update all source and binary pins  | `nix run .#update-pins` (`nix-update` + `jactionlint update --apply` + `update-pins.py` + `--casks`)              |
|  [09]   | Update pins with flags             | `nix run .#update-pins -- --dry-run\|--filter\|--flake\|--actions\|--packages\|--pins\|--casks\|--verify\|--jobs` |
|  [10]   | Build host configuration           | `redeploy build`                                                                                                  |
|  [11]   | Activate host configuration        | `redeploy switch`                                                                                                 |
|  [12]   | Activate and upgrade Homebrew apps | `redeploy switch --upgrade`                                                                                       |
|  [13]   | Upgrade Homebrew apps only         | `redeploy upgrade`                                                                                                |
|  [14]   | Clean Nix, caches, and Homebrew    | `redeploy clean`                                                                                                  |
|  [15]   | Roll back, diff, or store stats    | `redeploy rollback [gen]` / `redeploy generations` / `redeploy diff` / `redeploy stats`                           |
|  [16]   | Inspect configuration in REPL      | `redeploy repl`                                                                                                   |
|  [17]   | Refresh 1Password cache and netrc  | `secrets-refresh`                                                                                                 |

Flake checks enforced by `nix flake check`, the same 10 on every system:

- `actions-lint` (`jactionlint --profile pedantic --strict-exit --no-online` + `zizmor --offline --min-severity medium` + `.github/*.jq` compile) and `activation-scripts` (`bash -n` + `shellcheck` over the nix-darwin and Home Manager activation scripts of every Darwin host)
- `eval` (toplevel `drvPath` of every Darwin and NixOS host plus the `vps`, `parallels` and `qemu` fleet probes) and `invariants` (`testRepoStructure`, `testFleetInvariants`, `testPinBijectivity`, `testZellijTileParity`, `testLocalPackageHygiene`, `testChordsCollisions`, `testApplicationsUniqueness`, `testExtensionCliUniqueness`, `testLaunchdLabelUniqueness`, `testThemeWcagContrast`)
- `luacheck`, `nix-lint` (`statix` + `deadnix -W`), `python-lint` (`ruff check` + `ty check` py315), `tombi`, `treefmt` (unified `pkgs.local.oxfmt` + `ruff-format`, zero `keep-sorted`, zero unmatched warnings), and `zellij-statusbar`

## [05]-[AGENT_TOOL_CONTRACTS]

Verified CLI and evaluation contracts for agents operating in this repo:

- **`nh 4.5+`**: single-source-of-truth `programs.nh.flake = host.flakeRoot` (`NH_FLAKE`); embedded `rom` replaces `nom` and `nix-fast-build`; `--scope=` requires `=` (use `nh search options --scope=nix-darwin` / `--scope=home-manager`, aliased to `nsd`/`nsh`); never pass `-l` to `nh search prs`/`issues`; `nh darwin build --dry` is a no-op (`nh#764`); always pass `--dry` when previewing `nh clean`
- **`dix 3+`**: uses explicit subcommands (`dix diff <old> <new>`, `dix last --output=json`, `dix snapshot`) — legacy positional `dix <old> <new>` fails
- **Offline option & function search (<20 ms)**: use `nix-search-tv print --offline --indexes <nixpkgs|home-manager|nixos|darwin|noogle> | rg ...` and `nix-search-tv preview --json --indexes <idx> <key>`
- **Native devshells & Doppler scopes (zero `.envrc` / `direnv` / repo `mise.toml`)**: `nix-devshell-env` auto-activates any consumer repo's `flake.nix` `devShells.<system>.default` on `cd` (and via `claude-env-init` in Claude Code `SessionStart`) with cached GC roots under `~/.cache/nix-devshell/`; `configureDopplerScopes` binds native Doppler directory scopes (`Parametric_Forge` -> `parametric-forge/dev_machine`, `Rasm` -> `rasm/dev`); `mise` stays quarantined strictly to repos carrying a `mise*.toml` (`Rasm`, `zirbana`)
- **Fast single-file lint & single-attr eval**: `deadnix`, `statix`, `nixf`, `nixfmt`, `ruff`, `ty`, `jactionlint`, `zizmor`, `luacheck`, `tombi`, `nixpkgs-hammer` (`nix run .#hammer`), `nix-tree`, `nurl`, `nix-init`, and `angrr` are directly on `PATH`; prefer single-attr `nix eval .#darwinConfigurations.macbook.config.<attr>` and `nix run .#drvs` over full rebuilds while iterating
- **Non-interactive safety & shell/data hygiene**: `COMMA_PICKER` fails fast with candidates on stderr in non-TTY/agent harnesses; `nix-your-shell` keeps non-TTY/agent pipes clean (no `nom`); single-version `bash` and `zsh` sit on `PATH`; `programs.jq` applies theme-derived 24-bit SGR `JQ_COLORS`; DuckDB 2.x enforces XDG hygiene (`DUCKDB_HISTORY` + `secret_directory`) with native Agent Mode; `modules/base/nix.nix` keeps `lint-*-literals = "warn"` globally (CI enforces `fatal`, `abort-on-warn`, and `allow-import-from-derivation = false`)
- **Rollback & GC roots**: `redeploy rollback [gen]` wraps `darwin-rebuild` / `nh os rollback`; `nix-maintenance` runs error-isolated `angrr` (`/etc/angrr/config.toml` build-time validated `temporary-root-policies.{result,nix-devshell}` at `3d`/`14d`) before `nh clean all` with `programs.nh.clean.extraArgs` (`--keep 3 --keep-since 3d --no-gcroots`, retaining >= 3 rollback points)

Verification checklist after edits:

- Run `nix fmt -- --ci` and `nix flake check` after every change
- Run `brew style modules/darwin/Casks/*.rb` after editing `modules/darwin/Casks/`
- Run `redeploy build` (or `redeploy switch` when applying locally) to verify full Darwin system closure
