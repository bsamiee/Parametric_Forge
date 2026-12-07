# [CLAUDE]

Agent conventions, tool contracts, and verification commands for `Parametric_Forge`, a `nix-darwin` and Home Manager flake for `macbook` (`aarch64-darwin`). `AGENTS.md` is a canonical symlink to `CLAUDE.md` so nested monorepo discovery reads one source of truth.

## [01]-[FOLDER_BOUNDARIES]

Each top-level directory owns one evaluation scope (`flake/`, `darwin/`, and `home/` load automatically via `import-tree`):

| [INDEX] | [DIRECTORY]              | [OWNERSHIP]                                                                                                   |
| :-----: | :----------------------- | :------------------------------------------------------------------------------------------------------------ |
|  [01]   | `flake/`                 | Flake-parts modules (`hosts`, `nixpkgs`, `packages`, `checks`, `formatting`)                                  |
|  [02]   | `darwin/`                | System-scope `nix-darwin` modules (`nix`, `homebrew`, `environment`, `security`, `spotlight`, `system`)       |
|  [03]   | `darwin/Casks/`          | Local Homebrew tap `local/casks` cask files                                                                   |
|  [04]   | `home/`                  | User-scope Home Manager modules (`apps`, `cli`, `dev`, `macos`, `media`, `profile`, `shell`, `terminal`)      |
|  [05]   | `home/terminal/wezterm/` | Self-contained WezTerm module (`wezterm.nix`, `runtime.lua`; `luac -p` checked, 2 deployed files)             |
|  [06]   | `home/terminal/zellij/`  | Self-contained Zellij module (`zellij.nix`, `_config.nix` skipped by `import-tree`)                           |
|  [07]   | `packages/`              | Source-built and patched derivations auto-imported into `pkgs.local` (incl. `zellij-statusbar/{src/,tests/}`) |
|  [08]   | `overlays/`              | Binary releases (`releases.nix`), normalized metadata (`manifest.nix`), pins (`generated.json`)               |
|  [09]   | `.config/`               | Repo `mise.toml` (Doppler env) and `nvfetcher.toml`                                                           |
|  [10]   | `.github/`               | `build-cache.yml` (planner, checks, 7 LPT chains), `update-pins.yml`, `chains.json`, `pins.jq`, `table.jq`    |

Structural rules:

- Keep system-scope declarations in `darwin/` and user-scope declarations in `home/`; never mix scopes in one module
- Zero `default.nix` barrels, zero single-child directories (outside `.github/`), max directory depth 3 (enforced by `testRepoStructure` in `checks.invariants`)
- Stage new/deleted files with `git add` before evaluating, formatting, or building (Nix flakes ignore untracked files)
- Typed cross-module state lives under `options.local.*` (`env`, `applications`, `secrets`, `zellij`, `typography`, `theme`), never `options.{forge,workstation,rasm}`; keep `_module.args` strictly for pure helpers (`pkgs`, `chords`, `launchdAgent`, `zshCompiled`, `zshInit`, `zshOrder`)
- Keep `darwin/environment.nix` (`options.local.env`) as sole owner of `PATH`, shared env vars (consuming `config.programs.nh.flake` for `NH_FLAKE` and setting XDG paths incl. `DUCKDB_HISTORY`), and 1Password SSH socket path
- Keep `home/profile/theme.nix` (`options.local.theme`) as sole owner of palette tokens (incl. `programs.jq` 24-bit SGR `JQ_COLORS`) and `home/terminal/chords.nix` as sole owner of key chords
- Keep `overlays/generated.json` as the sole `nvfetcher` output (using native `src.webpage` + `src.regex` for PowerShell Gallery modules and `coderabbit`); never recreate `overlays/generated.nix` or add linter excludes
- Use `makeBinaryWrapper` for static binary wrappers (`makeShellWrapper` only when `--run` is required), `pkgs.writeShellApplication` for scripts with runtime dependencies, and `pkgs.writeShellScriptBin` for closure-free one-liners

## [02]-[LOCAL_PACKAGES]

`overlays/releases.nix` builds `pkgs.local` through `lib.makeScope prev.newScope`, combining binary release recipes with `lib.filesystem.packagesFromDirectoryRecursive` over `packages/` (injecting `mkPackageOverride` via `callPackage`, never `packages/_lib.nix`).

Every file in `packages/` is evaluated with `self.callPackage` inside `pkgs.local`. To avoid infinite recursion, override upstream nixpkgs packages through `pkgs.<name>.overrideAttrs` (or `(pkgs.<name>.override { ... }).overrideAttrs`) and accept local sibling packages as unqualified function arguments (`whisper-cpp`, `openexr`, `opencolorio`, `ffmpeg-full`).

Package conventions:

| [INDEX] | [AVOID]                                                 | [USE]                                                                         |
| :-----: | :------------------------------------------------------ | :---------------------------------------------------------------------------- |
|  [01]   | `<name>.overrideAttrs` on an unqualified self-name arg  | Override `pkgs.<name>.overrideAttrs` explicitly                               |
|  [02]   | Naming overrides `<name>-current` or shadowing `pkgs.*` | Export under `pkgs.local.<name>` with canonical upstream name                 |
|  [03]   | Building `src`/`version` inside `mkPackageOverride`     | Keep `version` and `src` literal in `packages/<pkg>.nix` (`nix-update`)       |
|  [04]   | Keeping nixpkgs `passthru.updateScript` on overrides    | Strip `updateScript` and declare `passthru.nixUpdate = [ ... ]`               |
|  [05]   | `__noChroot = true` when a narrow read suffices         | Narrow `sandboxProfile` (`coderabbit` reads `/usr/share/icu`; 0 `__noChroot`) |

Binary releases and extension pins read `overlays/generated.json` through `overlays/manifest.nix` (injected once via `extraSpecialArgs.manifest`). `packages/zellij-statusbar` builds as a standalone Rust 2024 crate (empty `[workspace]`) with `wasm-opt -Oz`, `clippy -D warnings`, and `wasmtime` integration tests (`checks.zellij-statusbar`).

## [03]-[BINARY_CACHE_AND_SECRETS]

Private binary cache `https://nix-cache.parametric-arsenal.cloud?priority=50` (`niks3` v1.19.0 backed by Cloudflare R2 on `Rasm` `lucky` with tuned Postgres `shared_buffers=256MB`/`effective_cache_size=4GB`/`work_mem=16MB`/`max_connections=100` and pgxpool `pool_max_conns=20`, daily GC at `03:00 UTC`, queried after Fastly `cache.nixos.org` at priority `40`) requires authentication for reads and writes (`401` unauthenticated):

- Local Nix reads authenticate through `netrc-file = ~/.local/state/op/nix-netrc` (mode `0600`) and GitHub API through `!include ~/.local/state/op/nix-tokens.conf` (mode `0600`), both written out-of-store by `secrets-refresh`
- Never write netrc credentials, API tokens, or signing keys into `/nix/store`, flake files, or git history; keep `NIX_CACHE_API_TOKEN` out of `session.sh`/GUI env
- GitHub Actions `build-cache.yml` runs flake checks on `macos-26` (`brew style darwin/Casks/*.rb` with `background: true`, check outputs substituted from and pushed to `niks3` on `main` and `update/*`), plans misses on `ubuntu-24.04-arm` with one OIDC `POST /api/closures/exists`, builds them in up to 7 self-contained LPT chains of `.github/chains.json` (0 cross-chain deps, enforced by `badCiChainDeps`) through SHA-pinned `Mic92/niks3-action` (`skip-push: true`, `nix build --keep-going`, one final `niks3 push`), and finalizes via an `ubuntu-slim` `CI` job
- `niks3` OIDC policy restricts push access to `bsamiee/Parametric_Forge` on `refs/heads/main` and `refs/heads/update/*` (the `bsamiee-pins` App push of `update/pins` from `update-pins.yml`, synced as `PINS_APP_CLIENT_ID`/`PINS_APP_PRIVATE_KEY` from Doppler `parametric-forge` `ci` into environment `pins`; a `GITHUB_TOKEN` push starts no run); keep workflow `permissions` least-privilege
- `redeploy switch` builds locally and never pushes to the binary cache; CI populates `nix-cache.parametric-arsenal.cloud`

## [04]-[COMMANDS_AND_VERIFICATION]

Run every check standalone from repository root (never chain builds/checks with `&&`):

| [INDEX] | [TASK]                             | [COMMAND]                                                                                       |
| :-----: | :--------------------------------- | :---------------------------------------------------------------------------------------------- |
|  [01]   | Format and lint repository         | `nix fmt -- --ci`                                                                               |
|  [02]   | Run all 11 flake checks            | `nix flake check`                                                                               |
|  [03]   | Lint local Homebrew casks          | `brew style darwin/Casks/*.rb`                                                                  |
|  [04]   | Refactor invariance oracle         | `nix run .#drvs`                                                                                |
|  [05]   | Local package quality audit        | `nix run .#hammer` (`pkgs.nixpkgs-hammering`)                                                   |
|  [06]   | Update all source and binary pins  | `nix run .#update-pins` (`nix-update` + `jactionlint update --apply` + `nvfetcher` + `--casks`) |
|  [07]   | Update pins with flags             | `nix run .#update-pins -- --dry-run\|--filter\|--flake\|--actions\|--casks\|--verify`           |
|  [08]   | Build host configuration           | `redeploy build`                                                                                |
|  [09]   | Activate host configuration        | `redeploy switch`                                                                               |
|  [10]   | Activate and upgrade Homebrew apps | `redeploy switch --upgrade`                                                                     |
|  [11]   | Upgrade Homebrew apps only         | `redeploy upgrade`                                                                              |
|  [12]   | Clean Nix, caches, and Homebrew    | `redeploy clean`                                                                                |
|  [13]   | Roll back or list generations      | `redeploy rollback [gen]` / `redeploy generations` / `redeploy diff`                            |
|  [14]   | Inspect configuration in REPL      | `redeploy repl`                                                                                 |
|  [15]   | Refresh 1Password cache and netrc  | `secrets-refresh`                                                                               |

All 11 checks enforced by `nix flake check`: `activation-scripts`, `darwin-eval`, `deadnix-underscore`, `invariants` (incl. `testRepoStructure` and `badCiChainDeps`), `jactionlint` (`--profile default --strict-exit`), `luacheck`, `statix`, `tombi`, `treefmt`, `zellij-statusbar`, and `zizmor` (`--min-severity medium`).

## [05]-[AGENT_TOOL_CONTRACTS]

Verified CLI and evaluation contracts for agents operating in this repo:

- **`nh 4.5.2`**: single-source-of-truth `programs.nh.flake = host.flakeRoot` (`NH_FLAKE = config.programs.nh.flake`); `--scope=` requires `=` (use `nh search options --scope=nix-darwin` / `--scope=home-manager`, aliased to `nsd`/`nsh`); never pass `-l` to `nh search prs`/`issues`; `nh darwin build --dry` is a no-op (`nh#764`); always pass `--dry` when previewing `nh clean`
- **`dix 3.0.0`**: uses explicit subcommands (`dix diff <old> <new>`, `dix last --output=json`, `dix snapshot`) — legacy positional `dix <old> <new>` fails
- **Offline option & function search (<20 ms)**: use `nix-search-tv print --offline --indexes <nixpkgs|home-manager|darwin|noogle> | rg ...` and `nix-search-tv preview --json --indexes <idx> <key>`; for commit-exact schemas, inspect `nix-darwin` `optionsJSON` or HM `docs-json`
- **Fast single-file lint & single-attr eval**: `deadnix`, `statix`, `nixf` (`nixf-tidy`), `nixfmt`, `nixpkgs-hammer` (`pkgs.nixpkgs-hammering`, wrapped by `nix run .#hammer`), `nix-tree` (closure dependency explorer), `nurl` (fetcher expression generator), `nix-init` (`programs.nix-init` with `builtins.getFlake "nixpkgs"` + `gh auth token` runtime command), `nom` (`nix-output-monitor`), and `angrr` are directly on `PATH`; prefer single-attr `nix eval .#darwinConfigurations.macbook.config.<attr>` and `nix run .#drvs` over full rebuilds while iterating; use `jactionlint update --apply` (replacing `pinact`, `--pinact` kept as alias in `update-pins`) to freeze/update workflow SHAs and `nix run .#update-pins -- --casks` for `darwin/Casks/` livecheck updates
- **Non-interactive safety & shell/data hygiene**: `COMMA_PICKER` fails fast with candidates on stderr in non-TTY/agent harnesses instead of hanging; `nix-your-shell` keeps `--nom` off so non-TTY/agent pipes stay clean (`nom` remains directly on `PATH`); single-version `bash 5.3p20` (`/run/current-system/sw/bin/bash`) and `zsh 5.9.2` (`/run/current-system/sw/bin/zsh`) sit on `PATH`; `programs.jq` applies theme-derived 24-bit SGR `JQ_COLORS`; DuckDB 2.0.1 enforces XDG hygiene (`DUCKDB_HISTORY` + `secret_directory`) with native Agent Mode; `darwin/nix.nix` keeps `lint-*-literals = "warn"` globally (CI enforces `fatal`, `abort-on-warn`, and `allow-import-from-derivation = false`)
- **Rollback & GC roots**: `redeploy rollback [gen]` wraps `darwin-rebuild --rollback` / `--switch-generation`; `nix-maintenance` runs error-isolated `angrr` (`/etc/angrr/config.toml` build-time validated `temporary-root-policies.{result,direnv}` at `3d`/`14d`) before `nh clean all --keep 3 --keep-since 3d` (retaining >= 3 rollback points)

Verification checklist after edits:

- Run `nix fmt -- --ci` and `nix flake check` after every change
- Run `brew style darwin/Casks/*.rb` after editing `darwin/Casks/`
- Run `redeploy build` (or `redeploy switch` when applying locally) to verify full Darwin system closure
