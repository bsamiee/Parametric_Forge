# [PARAMETRIC_FORGE]

Declarative `nix-darwin` and Home Manager flake for `macbook` (`aarch64-darwin`). Manages macOS defaults, GUI apps, CLI tools, fonts, package overrides, secret caching, SSH, tailnet routing, and private binary caching. Consumer repositories expect tools on `PATH` and never import `Parametric_Forge`.

## [01]-[LAYOUT]

Repository tree organized by evaluation scope (`flake/`, `darwin/`, and `home/` load automatically through `import-tree`; zero `default.nix` files, max directory depth 3):

```text
Parametric_Forge/
├── .config/                       # Repo mise Doppler env and nvfetcher configuration
├── .github/
│   ├── workflows/                 # Flake checks, LPT chain cache builds, and weekly update-pins PRs
│   ├── cache.jq                   # jq module planning cache misses and rendering plan and push summaries
│   ├── chains.json                # LPT package chains read by the cache planner and invariants check
│   ├── format.jq                  # jq module formatting step-summary tables, IEC sizes, durations, and timestamps
│   └── pins.jq                    # jq module rendering pin move tables for update-pins
├── .vscode/                       # Editor formatting and git+file:// nixd LSP settings
├── darwin/                        # System-scope nix-darwin modules
│   ├── Casks/                     # Vendor GUI casks for Homebrew tap local/casks
│   ├── environment.nix            # options.local.env (sole PATH and shared env owner)
│   ├── homebrew.nix               # Stamp-gated Brewfile, local tap mount, brew-update agent
│   ├── nix.nix                    # Upstream Nix 2.36.0, cache policy, APFS boot mount, angrr, nh, maintenance
│   ├── security.nix               # programs.ssh.extraConfig, sudoers, developer mode, Gatekeeper
│   ├── spotlight.nix              # Case-insensitive Spotlight Privacy exclusion daemon
│   └── system.nix                 # Stamp-gated power/firewall, newsyslog (stdout+stderr), menu-record
├── flake/                         # Flake-parts modules
│   ├── checks.nix                 # 11 static, eval, invariant (incl. testRepoStructure/badCiChainDeps), activation, CI, and WASM checks
│   ├── formatting.nix             # Prioritized treefmt-nix formatters and linters
│   ├── hosts.nix                  # Host registry (incl. nixStoreUuid) and darwinConfigurations
│   ├── nixpkgs.nix                # Per-system nixpkgs instance and overlays.default
│   └── packages.nix               # Exported packages, sqlite-extended, drvs oracle, hammer, update-pins
├── home/                          # User-scope Home Manager modules
│   ├── apps/                      # Blender, Unreal Engine (engineCli dispatcher), VS Code (argv.json)
│   ├── cli/                       # CLI tools (awscli, programs.jq, ripgrep, DuckDB 2.0.1, fastfetch-unwrapped), 1Password, SSH, redeploy
│   ├── dev/                       # uv-tools symlink farm, pnpm npm-tools, pure .nupkg dotnet, git, gh, nix
│   ├── macos/                     # App Store installs, options.local.applications, stamp-gated defaults/copyApps
│   ├── media/                     # Media, font, 3D, and speech model packages and makeBinaryWrapper tools
│   ├── profile/                   # XDG layout, GUI launchd env, options.local.{typography,theme}
│   ├── shell/                     # Zsh (zshInit/zshOrder), completions, aliases, atuin, carapace, fzf, mise, starship, zoxide
│   └── terminal/                  # Chords, Karabiner, tmux, wezterm/{wezterm.nix,runtime.lua}, zellij/{zellij.nix,_config.nix}
├── overlays/                      # Scoped pkgs.local binary releases, normalized manifest, generated.json pins
├── packages/                      # Source-built and patched derivations (incl. Rust 2024 zellij-statusbar/{src/,tests/})
├── CLAUDE.md                      # Agent conventions, contracts, and verification commands (AGENTS.md symlink)
├── flake.nix                      # 1-expression import-tree flake-parts bootstrap (debug = builtins ? currentSystem)
└── flake.lock                     # Locked flake inputs
```

## [02]-[NIX_AND_BINARY_CACHE]

System runs official upstream Nix (`pkgs.nixVersions.latest`, currently `2.36.0`, lockstep with `nixd`) managed directly by `nix-darwin` (`nix.enable = true`, `channel.enable = false`, `nix.daemonProcessType = "Interactive"`). Builds omit `darwin-uninstaller`, `darwin-option`, and `programs.info`.

Core Nix settings declared in `darwin/nix.nix`:

| [INDEX] | [SETTING]                                        | [VALUE]                                                  |
| :-----: | :----------------------------------------------- | :------------------------------------------------------- |
|  [01]   | `experimental-features`                          | `nix-command`, `flakes`, `pipe-operators`                |
|  [02]   | `sandbox`                                        | `"relaxed"` (`sandbox-fallback = false`)                 |
|  [03]   | `max-jobs` / `cores`                             | `4` / `12`                                               |
|  [04]   | `min-free` / `max-free`                          | `"10G"` / `"30G"`                                        |
|  [05]   | `max-silent-time` / `flake-registry`             | `1800` / `""`                                            |
|  [06]   | `http3` / `http-connections`                     | `true` / `50`                                            |
|  [07]   | `fallback` / `narinfo-cache-negative-ttl`        | `true` / `60`                                            |
|  [08]   | `keep-going` / `keep-derivations`                | `true` / `true` (`keep-outputs` left at default `false`) |
|  [09]   | `show-trace` / `log-lines`                       | `true` / `100`                                           |
|  [10]   | `use-xdg-base-directories`                       | `true`                                                   |
|  [11]   | `trace-import-from-derivation` / large-path warn | `true` / `"64M"`                                         |
|  [12]   | `lint-url-literals` / `lint-short-path-literals` | `"warn"` locally (`"fatal"` in CI `nix.conf`)            |

Boot mount, private binary cache, and scheduled maintenance:

- Boot daemon `org.nixos.darwin-store` runs `/usr/local/libexec/nix-store-mount` (`KeepAlive.SuccessfulExit = false`, `ThrottleInterval = 10`, self-healing `/etc/synthetic.conf` and `/etc/fstab` `nodev` with ISO-8601 logs) using `host.nixStoreUuid` from `flake/hosts.nix`
- Substituters query Fastly `cache.nixos.org` (priority `40`) first, then `https://nix-cache.parametric-arsenal.cloud?priority=50` (`niks3` v1.19.0 + Cloudflare R2 on `Rasm` `lucky` with tuned Postgres `shared_buffers=256MB`/`effective_cache_size=4GB`/`work_mem=16MB`/`max_connections=100` and pgxpool `pool_max_conns=20`; daily GC at `03:00 UTC`)
- Local cache reads authenticate via `netrc-file = ~/.local/state/op/nix-netrc` (mode `0600`) and GitHub API rate limits via `!include ~/.local/state/op/nix-tokens.conf` (mode `0600`), both written out-of-store by `secrets-refresh`
- `.github/workflows/build-cache.yml` runs on `push` to `main` and `update/*`, `pull_request`, Monday 06:00 `America/Chicago`, and dispatch of one package or every uncached package
- `macos-26` `Run flake checks` runs `brew style darwin/Casks/*.rb` with `background: true` while installing Nix, then `nix flake check --no-build` and the 11 checks through `nix-fast-build` under strict `nix.conf` settings (`allow-import-from-derivation = false`, `abort-on-warn`, fatal `lint-*-literals`), substituting from and pushing check outputs to `niks3` on `main` and `update/*`
- `plan` on `ubuntu-24.04-arm` evaluates each package's `outputsToInstall` paths and sends one OIDC `POST /api/closures/exists` (touching hits to renew retention); `build` runs the misses of `.github/chains.json` across up to 7 self-contained LPT chains (`nix build --keep-going`, then 1 `niks3 push` of every built path), and an `ubuntu-slim` `CI` job annotates each failed job
- `.github/workflows/update-pins.yml` runs weekly (Monday 05:00 `America/Chicago`) on `macos-26`, updating flake inputs, action pins (`jactionlint update --apply --freeze`), package sources, `nvfetcher` pins, and local casks in separate steps, then pushes `update/pins` with the `bsamiee-pins` App token and opens or edits its PR with a table of each moved pin; that push pre-warms `niks3` through `build-cache.yml`'s `update/*` trigger under OIDC before merge
- Root daemon `dev.bsamiee.nix-maintenance` runs daily at 03:15: executes error-isolated `angrr` (`/etc/angrr/config.toml` build-time validated via `angrr validate` for `temporary-root-policies.{result,direnv}` at `3d`/`14d`) before `nh clean all --keep 3 --keep-since 3d` (adding `--optimise` on Sundays), plus root eval-cache, temproot, and broken-gcroot pruning
- User agent `dev.bsamiee.workstation-maintenance` runs daily at 04:30: daily sweep repacks `tarball-cache-v2` multi-pack-index, prunes `eval-cache-v6`/`fetcher-locks`/`uv`/`npm`/`pnpm` stores and `~/.cache` broken symlinks/empty orphan dirs (excluding `fontconfig`/`aube`/`huggingface`/`nix`), warms `nix-search-tv`, and runs `secrets-refresh`; weekly Sunday sweep adds `mise cache clear`, `jdupes -r --dedupe` on `conda-clang*`, `cargo +<nightly> -Zgc clean gc --max-src-age="7 days"`, `dotnet nuget locals http-cache --clear`, transient Xcode `DerivedData` (`>7d` when Xcode is closed, preserving `Rasm-*`/`CompilationCache.noindex`), `brew cleanup -s --prune=7`, and `~/Library/{Logs,Caches}` (`>14d`) pruning

## [03]-[PACKAGES_AND_OVERLAYS]

Local packages live in scoped attribute set `pkgs.local` (`lib.makeScope prev.newScope` in `overlays/releases.nix`) under canonical upstream names, keeping nixpkgs closures substitutable from `cache.nixos.org`:

- `packages/` holds source-built and patched derivations auto-imported with injected `mkPackageOverride`, exposed as `packages.<system>.<name>`
- `packages/zellij-statusbar/` is a standalone Rust 2024 crate (`src/` + `tests/`, empty `[workspace]`, `wasm-opt -Oz`, `clippy -D warnings`, and `wasmtime` integration tests via `checks.zellij-statusbar`)
- Patched/trimmed overrides cover `atuin`, `ffmpeg-full`, `gdal`, `lldb`, `manim` (deduped `pyglet` on local `ffmpeg-full`), `mise`, `ocrmypdf`, `sqlite-extended` (pre-generated `.sql` init files), `svgo` (`nodejs_latest`), `tesseract` (`eng`/`fas`/`ara`/`osd`), `zellij`, `zsh-you-should-use`, and media/font libraries
- `overlays/releases.nix` uses `makeBinaryWrapper` on all static binary wrappers (`optRuntime` selective runtime copy, `powershell`, `chrome-devtools-mcp`) and narrows `coderabbit` to `sandboxProfile` (zero `__noChroot` derivations)
- `overlays/generated.json` stores `nvfetcher 0.8.1` pins (using native `src.webpage` + `src.regex` for PowerShell Gallery modules and `coderabbit`) updated via `nix run .#update-pins -- --nvfetcher` (mode-`0600` GitHub `-k` keyfile) and formatted with `oxfmt`
- `overlays/manifest.nix` pins extensions (`uv-tools`, `npm-tools`, `dotnet-tools`, `duckdb-extensions`, `zellij-plugins`, `unreal-modules`) injected once via `extraSpecialArgs.manifest`
- `home/dev/python.nix` exposes `uv-tools` via one `~/.local/bin` symlink farm (auto-running `uv cache prune --ci` on install/prune); `home/dev/node.nix` installs `npm-tools` with `pnpm` and wraps them in one `makeBinaryWrapper` derivation (auto-running `pnpm store prune` on install/prune); `home/dev/dotnet.nix` packages `.NET` MCP servers as pure `stdenvNoCC` `.nupkg` derivations

## [04]-[DEPLOY_AND_HOMEBREW]

`redeploy` (`home/cli/redeploy.nix`) wraps `nh 4.5.2` (`nh darwin`, with `programs.nh.flake = host.flakeRoot` as single-source-of-truth propagated to `NH_FLAKE`) with passwordless sudo elevation (`NH_ELEVATION_STRATEGY = "passwordless"`, `NH_NO_CHECKS = "1"`) and `/usr/bin/lockf` serialization on mutating commands:

| [INDEX] | [COMMAND]                   | [ACTION]                                                                                                            |
| :-----: | :-------------------------- | :------------------------------------------------------------------------------------------------------------------ |
|  [01]   | `redeploy build [nh args]`  | Builds host toplevel and prints `dix` diff against active generation                                                |
|  [02]   | `redeploy switch [nh args]` | Builds and activates host configuration without running Homebrew upgrades                                           |
|  [03]   | `redeploy switch --upgrade` | Activates host configuration, then runs `redeploy upgrade` (skipped `-n`)                                           |
|  [04]   | `redeploy upgrade`          | Updates Homebrew, upgrades Brewfile casks, runs `brew cleanup -s --prune=7`, restarts apps                          |
|  [05]   | `redeploy clean`            | Runs `nh clean all --keep 3 --keep-since 3d --optimise`, `workstation-maintenance`, and `brew cleanup -s --prune=7` |
|  [06]   | `redeploy rollback [gen]`   | Rolls back or switches to a specific `nix-darwin` generation                                                        |
|  [07]   | `redeploy generations`      | Lists `nix-darwin` generations                                                                                      |
|  [08]   | `redeploy diff`             | Prints `dix last` (or `dix diff` with explicit paths)                                                               |
|  [09]   | `redeploy repl [nh args]`   | Opens `nh darwin repl` against host configuration                                                                   |

Warm switches stamp-gate `homebrew`, `users`, `power`, `system.checks`, `applications`, `setDarwinDefaults` (Dock-normalized), `copyApps`, and `setCreativeDeveloperPrefs` with full drift healing, avoiding false `nix-daemon` SIGHUP reloads and `killall Dock` restarts (`<2s` warm switch).

Homebrew, app bundles, and Spotlight reconciliation:

- `darwin/homebrew.nix` mounts tap `local/casks` at `/etc/homebrew/tap` (`darwin/Casks/`: `blender@daily`, `f3d-app`, `mrv2`, `voicebox`)
- Activation keeps `cleanup = "uninstall"` with stamp keyed on `Brewfile` + `${./Casks}` + Homebrew dirs; agent `dev.bsamiee.brew-update` runs hourly with `LowPriorityBackgroundIO`
- Greedy upgrades cover `wezterm@nightly`, `orcaslicer@nightly`, and `local/casks/blender@daily`; `redeploy upgrade` compares running app `CDHash` values against disk bundles
- `home/macos/applications.nix` declares `options.local.applications`, `bundled-cli` (1 derivation), and stamp-gated `default-applications` (`pkgs.local.utiluti`); `home/apps/unreal.nix` owns the 1-dispatcher `unreal-engine-cli` symlink farm
- `home/macos/app-store.nix` installs absent Mac App Store apps (`mas` with 60-minute timeout) and selects Xcode developer directory
- `darwin/spotlight.nix` reconciles Spotlight Privacy exclusions in background daemon `dev.bsamiee.spotlight-exclusions` every 6 hours using case-insensitive `fd --exclude` globs

## [05]-[ENVIRONMENT_SECRETS_AND_SSH]

System environment, typed `options.local.*`, secrets caching, SSH, and background services:

- `darwin/environment.nix` declares `options.local.env` as sole owner of `PATH`, shared environment variables (consuming `config.programs.nh.flake` for `NH_FLAKE` and XDG history paths incl. `DUCKDB_HISTORY`), and the 1Password SSH socket path (consumed by Darwin modules and HM via `osConfig.local.env`)
- `home/cli/1password.nix` declares `options.local.secrets` and writes mode-`0600` `session.sh`, `nix-netrc`, and `nix-tokens.conf` under `~/.local/state/op/` via `secrets-refresh` (`cmp -s` guarded, 3-attempt wake backoff, `--reauth`)
- `NIX_CACHE_API_TOKEN` stays strictly in `nix-netrc` (never exported to shell/GUI env); `seen-names` retires removed variables with plain `unset`
- Doppler reads `~/.doppler` symlinked to `~/.config/doppler`; `.config/mise.toml` binds `parametric-forge/dev_machine`
- `darwin/security.nix` configures `programs.ssh.extraConfig` with `Match host * exec "test -z $SSH_TTY"` guarding 1Password `IdentityAgent` (preserving Tailscale SSH `-A` forwarding), disables empty `sudo_local`, and sets `DevToolsSecurity`, Adobe developer markers, `GKAutoRearm = false`, and unified-log private-data profile
- Background jobs use `dev.bsamiee.<name>` labels (except `org.nixos.darwin-store`), with `newsyslog` rotation auto-derived from both `StandardOutPath` and `StandardErrorPath`
- Managed agents: `menu-record`, `gui-env` (exports expanded `osConfig.environment` vars + `NIX_PROFILES` with `waitForNixStore = true`), `atuin-daemon`, and `otel-desktop-viewer` (OTLP `:4317`/`:4318`, CLI `:4319`)

## [06]-[SHELL_AND_TERMINAL]

Shell, toolchain delegation, visual tokens, and terminal multiplexer:

- Login shell is single-version `/run/current-system/sw/bin/zsh` (`pkgs.zsh` 5.9.2, `histSize = 50000`) paired with single-version `/run/current-system/sw/bin/bash` (`pkgs.bashInteractive` 5.3p20), with centralized `home.shell.enableShellIntegration = false`, `ulimit -n 65536`, static `TERMINFO_DIRS`, and build-time `.zwc` wordcode compilation (`zshCompiled` / `zshInit` + explicit `zshOrder` phase constants)
- Interactive shell combines `fzf-tab`, `carapace`, `starship`, `zoxide`, `nix-your-shell` (`--nom` intentionally off to keep non-TTY/agent pipes clean), and `atuin` (`pty-proxy`, sync to `atuin.parametric-arsenal.cloud`)
- Global `mise` (`activate_aggressive = true`) holds settings only while preserving leading `/nix/store/*/(bin|sbin)` segments across `nix shell`/`nix develop` and emitting non-fatal warnings in `.zshenv`
- Nix tooling on `PATH`: `nix-index-with-small-db` (`symlinkToCacheHome = false`, `<20ms`), TTY-aware fail-fast `COMMA_PICKER`, `nix-search-tv` (`nixpkgs`/`home-manager`/`darwin`/`noogle`), `angrr` (CLI + validated `/etc/angrr/config.toml`), `nix-init` (`programs.nix-init` with `builtins.getFlake "nixpkgs"` + `gh auth token` runtime command), `nix-output-monitor` (`nom` directly on `PATH`), `deadnix`, `statix`, `nixf`, `nixd`, `nixfmt`, `dix`, `nix-diff`, `nix-fast-build`, `nix-tree`, `nix-update`, `nixpkgs-hammering` (`nixpkgs-hammer`), `nurl`
- `home/profile/theme.nix` (`options.local.theme`) owns the `dracula` palette, build-time `bat` cache, and theme-derived 24-bit SGR `JQ_COLORS` (`programs.jq`); `home/profile/fonts.nix` (`options.local.typography`) owns font stacks
- DuckDB 2.0.1 (`pkgs.local.duckdb`) enforces XDG hygiene (`DUCKDB_HISTORY` under `$XDG_STATE_HOME`, `temp_directory` under `$XDG_CACHE_HOME`, `secret_directory` under `$XDG_DATA_HOME/duckdb/stored_secrets`) and uses native Agent Mode
- `home/terminal/chords.nix` projects non-colliding modifier layers into Karabiner-Elements, WezTerm (`home/terminal/wezterm/{wezterm.nix,runtime.lua}` — 2 deployed files, `luac -p` verified), and Zellij (`home/terminal/zellij/{zellij.nix,_config.nix}`, `options.local.zellij`)
- Zellij runs Rust 2024 `zellij-statusbar` (`wasm32-wasip1`) and `zellij-agent-resume` for Claude Code, Codex `--no-daemon`, and Antigravity; private `tmux -L <name>` clears `ZELLIJ*` variables

## [07]-[QUALITY_AND_MAINTENANCE]

Prioritized `treefmt-nix` (`flake/formatting.nix`, `on-unmatched = "warn"`) runs `keep-sorted`, `deadnix`, `statix`, `nixf-diagnose`, `nixfmt`, `rustfmt`, `tombi`, `shfmt`, `shellcheck` (with 7 extra-checks), `stylua`, and `oxfmt`. Verification and update commands run standalone from repository root:

| [INDEX] | [TASK]          | [COMMAND]                      | [SCOPE]                                                                                                                                                                                                                                                                         |
| :-----: | :-------------- | :----------------------------- | :------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
|  [01]   | Format and lint | `nix fmt -- --ci`              | All prioritized `treefmt-nix` formatters and linters with zero excluded files                                                                                                                                                                                                   |
|  [02]   | Flake checks    | `nix flake check`              | All 11 checks (`activation-scripts`, `darwin-eval`, `deadnix-underscore`, `invariants` incl. `testRepoStructure`/`badCiChainDeps`, `jactionlint --profile default --strict-exit`, `luacheck`, `statix`, `tombi`, `treefmt`, `zellij-statusbar`, `zizmor --min-severity medium`) |
|  [03]   | Local casks     | `brew style darwin/Casks/*.rb` | RuboCop style check on tap `local/casks` (runs in CI with `background: true`)                                                                                                                                                                                                   |
|  [04]   | Refactor oracle | `nix run .#drvs`               | Emits JSON of host toplevel and all 31 local package `drvPath`s                                                                                                                                                                                                                 |
|  [05]   | Package audit   | `nix run .#hammer`             | Runs `nixpkgs-hammering` across all `pkgs.local` derivations, failing on real local findings                                                                                                                                                                                    |
|  [06]   | Update pins     | `nix run .#update-pins`        | Wave-parallel `nix-update`, `jactionlint update --apply` (replacing `pinact`), `nvfetcher 0.8.1`, and `darwin/Casks/` livecheck (`--dry-run`, `--filter`, `--flake`, `--actions`, `--casks`, `--verify`)                                                                        |
|  [07]   | Update inputs   | `nix flake update`             | Updates `flake.lock` inputs (`nixpkgs`, `nix-darwin`, `home-manager`, `flake-parts`, etc.)                                                                                                                                                                                      |
|  [08]   | Deploy machine  | `redeploy switch --upgrade`    | Rebuilds and activates configuration, then upgrades Brewfile casks                                                                                                                                                                                                              |

## [08]-[FRESH_MACHINE_BOOTSTRAP]

Manual steps on a fresh Apple Silicon Mac before `redeploy switch` takes over:

1. Install upstream Nix with FileVault APFS encryption enabled (`NixOS/nix-installer#270` skips encryption without `--encrypt true` on `macos`):

```bash
curl -sSfL https://channels.nixos.org/nix-latest/nix-installer | sh -s -- install macos --enable-flakes --encrypt true
```

Verify `nix --version` prints upstream Nix and `diskutil info /nix` reports `FileVault: Yes`.

2. Install Xcode Command Line Tools and Homebrew:

```bash
xcode-select --install
curl -sSfL https://github.com/Homebrew/brew/releases/latest/download/Homebrew.pkg -o Homebrew.pkg && sudo installer -pkg Homebrew.pkg -target /
```

Verify `/opt/homebrew/bin/brew --version` prints the installed release.

3. Sign in to 1Password app and enable Settings -> Developer -> SSH Agent and CLI integration

Verify `SSH_AUTH_SOCK=~/Library/Group\ Containers/2BUA8C4S2C.com.1password/t/agent.sock ssh-add -L` lists the SSH key.

4. Clone repository to `~/Developer/Parametric_Forge`:

```bash
SSH_AUTH_SOCK=~/Library/Group\ Containers/2BUA8C4S2C.com.1password/t/agent.sock git clone git@github.com:bsamiee/Parametric_Forge.git ~/Developer/Parametric_Forge
```

5. Read encrypted `Nix Store` APFS volume UUID and update `nixStoreUuid` in `flake/hosts.nix` for `org.nixos.darwin-store` boot mounting:

```bash
diskutil info -plist /nix | plutil -extract VolumeUUID raw -
```

6. Grant Terminal Full Disk Access in System Settings -> Privacy & Security (`universalaccess` writes fail without it)

Move grant to WezTerm after first switch and verify `head -c 15 ~/Library/Messages/chat.db` prints `SQLite format 3`.

7. Move installer `/etc` collisions aside (`*.before-nix-darwin` for `nix/nix.conf`, `zshrc`, `zprofile`, `bashrc`), then run first switch:

```bash
sudo nix --extra-experimental-features 'nix-command flakes pipe-operators' run nix-darwin/master#darwin-rebuild -- switch --flake ~/Developer/Parametric_Forge#macbook
```

Verify `redeploy build` exits 0 and `~/.local/state/op/{nix-netrc,nix-tokens.conf}` exist with mode `0600`.

8. Sign in to Doppler (`doppler login`, verify `doppler me`) and AWS (`aws login --region us-east-1 --profile bsamiee`)

Verify `aws sts get-caller-identity --profile bsamiee`.

9. Disable Gatekeeper assessments (`sudo spctl --global-disable`), confirm Privacy & Security -> Allow applications from -> Anywhere

Verify `spctl --status` prints `assessments disabled`.

10. Grant manual TCC permissions, System Extensions, and profiles in System Settings -> Privacy & Security unless noted:

| [INDEX] | [TARGET]                           | [GRANT]                                                                                       |
| :-----: | :--------------------------------- | :-------------------------------------------------------------------------------------------- |
|  [01]   | WezTerm                            | Full Disk Access, Accessibility, Input Monitoring, Screen Recording, DevTools, App Management |
|  [02]   | `/bin/zsh`                         | Full Disk Access (`menu-record` reads Biome MenuItem streams)                                 |
|  [03]   | Remote Login                       | Sharing -> Remote Login -> Allow full disk access for remote users                            |
|  [04]   | Tailscale                          | Sign in as tailnet owner, approve VPN configuration and system extension                      |
|  [05]   | App Store                          | Sign in before switch installs `mas` apps                                                     |
|  [06]   | Karabiner-Elements                 | Login Items daemons and agents, VirtualHIDDevice driver extension, Accessibility              |
|  [07]   | 1Password, Raycast, CleanShot X    | Accessibility, Screen Recording for CleanShot X, AutoFill for 1Password                       |
|  [08]   | Claude, Codex, VS Code             | Accessibility, Input Monitoring, Developer Tools, Screen Recording, Full Disk Access          |
|  [09]   | Atelier, Rasad                     | Accessibility, Screen Recording, Automation for target apps                                   |
|  [10]   | Chrome, Arc, Blender, Rhino, Adobe | Screen Recording on first capture, default browser confirm for Chrome                         |
|  [11]   | Unified log private data           | Open `/etc/mobileconfig/unified-log-private-data.mobileconfig` and install profile            |

Verify `systemextensionsctl list` shows Karabiner `[activated enabled]` and `sudo log config --status` shows `PRIVATE_DATA`. Day-2 switches run `redeploy switch`.
