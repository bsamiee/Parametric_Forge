# [PARAMETRIC_FORGE]

Declarative multi-OS `nix-darwin`, NixOS, and Home Manager flake (`aarch64-darwin`, `aarch64-linux`, `x86_64-linux`; hosts `macbook` and `sandbox`). Manages macOS defaults, GUI apps, CLI tools, fonts, package overrides, secret caching, SSH, tailnet routing, and private binary caching. Consumer repositories expect tools on `PATH` and never import `Parametric_Forge`.

## [01]-[LAYOUT]

Dendritic repository layout with **exactly 2 non-dot root directories** (`modules/` and `packages/`). All Nix files under `modules/` load automatically via `inputs.import-tree ./modules` (underscore-prefixed helpers are skipped; zero `default.nix` files, zero single-child Nix directories, max 4 path segments):

```text
Parametric_Forge/
├── .github/
│   ├── actions/setup-nix/         # Composite action: Nix install, cache.numtide.com, optional niks3 + 0600 OIDC netrc
│   ├── workflows/                 # Multi-OS checks + derived LPT cache builds, weekly split update-pins PRs
│   ├── cache.jq                   # jq module planning cache misses and rendering plan/push summaries
│   ├── format.jq                  # jq module formatting tables, IEC sizes, durations, and timestamps (Rasm parity)
│   └── pins.jq                    # jq module rendering pin move tables and filtered dix derivation deltas
├── .vscode/                       # Editor formatting and git+file:// nixd LSP settings
├── modules/
│   ├── core/                      # identity, lib (flake.lib.ciPlan), hosts, nixpkgs, packages, formatting, checks, _manifest, _releases, _bench.py, _update-pins.py, pins.json
│   ├── shared/                    # Cross-OS generic.core modules (environment, nix, security, users)
│   ├── darwin/                    # System-scope nix-darwin modules (homebrew, nix, security, spotlight, system) and Casks/
│   ├── nixos/                     # System-scope NixOS modules (base, networking, server, vm-guest)
│   ├── home/                      # User-scope Home Manager modules (apps-*, cli-*, darwin-*, dev-*, media, profile-*, shell-*, terminal-*)
│   └── hosts/                     # Host definitions (macbook.nix, sandbox.nix)
├── packages/                      # Source-built and patched derivations (incl. Rust 2024 zellij-statusbar/{src/,tests/})
├── CLAUDE.md                      # Agent conventions, contracts, and verification commands (AGENTS.md symlink)
├── flake.nix                      # 1-expression import-tree flake-parts bootstrap (debug = builtins ? currentSystem)
└── flake.lock                     # Locked flake inputs
```

## [02]-[NIX_AND_BINARY_CACHE]

Systems run official upstream Nix (`pkgs.nixVersions.latest`, lockstep with `nixd`, `channel.enable = false`). Darwin builds omit `darwin-uninstaller`, `darwin-option`, and `programs.info`.

Core Nix settings declared in `modules/shared/nix.nix` and `modules/darwin/nix.nix`:

| [INDEX] | [SETTING]                                        | [VALUE]                                                  |
| :-----: | :----------------------------------------------- | :------------------------------------------------------- |
|  [01]   | `experimental-features`                          | `nix-command`, `flakes`, `pipe-operators`                |
|  [02]   | `sandbox`                                        | `"relaxed"` on Darwin (`sandbox-fallback = false`)       |
|  [03]   | `max-jobs` / `cores`                             | Host-derived (`4` / `12` on `macbook`, `"auto"` default) |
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

- Boot daemon `org.nixos.darwin-store` runs `/usr/local/libexec/nix-store-mount` (`KeepAlive.SuccessfulExit = false`, `ThrottleInterval = 10`, self-healing `/etc/synthetic.conf` and `/etc/fstab` `nodev` with ISO-8601 logs) using `host.nixStoreUuid` from `modules/hosts/macbook.nix`
- Substituters query Fastly `cache.nixos.org` (priority `40`), `https://cache.numtide.com?priority=45` (for `llm-agents.nix`, also in `flake.nix` `nixConfig`), and `https://nix-cache.parametric-arsenal.cloud?priority=50` (`niks3` + Cloudflare R2 on `Rasm` `lucky` with PostgreSQL 19.0, `wal_compression=zstd`, `pg_stat_statements`, `pgxpool` `pool_max_conns=20`/`pool_min_conns=2`, Traefik HTTP/3, daily GC at `03:00 UTC`)
- Local cache reads authenticate via `netrc-file = ~/.local/state/op/nix-netrc` (mode `0600`) and GitHub API rate limits via `!include ~/.local/state/op/nix-tokens.conf` (mode `0600`), both written out-of-store by `secrets-refresh`
- `.github/workflows/build-cache.yml` runs on `push` to `main` and `update/*`, `pull_request`, Monday 06:00 `America/Chicago`, and `workflow_dispatch`:
    - `plan` (`ubuntu-26.04-arm`) evaluates pure-Nix `flake.lib.ciPlan` across all 3 systems and sends one OIDC `POST /api/closures/exists` (renewing retention)
    - `lint` (`ubuntu-26.04-arm`) evaluates `nix flake check --all-systems --no-build` and builds all 8 cross-platform checks in one `nix build --json` (using PR OIDC `ScopeRead` on pull requests and pushing only `zellij-statusbar` on `main`/`update/*`)
    - `os-checks` (`macos-26` + `ubuntu-26.04`) overlaps `brew style modules/darwin/Casks/*.rb` (`background: true`) with `setup-nix` and builds OS-specific checks (`darwin-eval`, `activation-scripts`, `nixos-eval`) directly without `nix-fast-build`
    - `build` runs each derived LPT chain on its target runner (`macos-26`, `ubuntu-26.04-arm`, `ubuntu-26.04`) with parallel Xcode reclaim on heavy Darwin bins, 180s atomic `0600` OIDC `netrc` rotation stopped via `cancel:`, topological `nix build --keep-going`, and one `niks3 push`
    - `gate` (`ubuntu-slim`) enforces `CI` status while skipping `update/*` PRs already covered by their push run
- `.github/workflows/update-pins.yml` runs weekly (Monday 05:00 `America/Chicago`) with `concurrency.queue: max`: `update` (`macos-26`, zero secrets) builds `.#legacyPackages.aarch64-darwin.update-pins` + `dix` once, updates flake inputs, actions, packages, release pins (`--pins`), and local casks, runs full `nix fmt`, summarizes pin moves + filtered `dix` derivation deltas, and uploads the `pins` artifact; `publish` (`ubuntu-slim`, `environment: { name: pins, deployment: false }`) applies the patch and pushes `update/pins` as the `bsamiee-pins` App
- Root daemon `dev.bsamiee.nix-maintenance` runs daily at 03:15: executes error-isolated `angrr` (`/etc/angrr/config.toml` build-time validated `temporary-root-policies.{result,nix-devshell}` at `3d`/`14d`) before `nh clean all --keep 3 --keep-since 3d` (adding `--optimise` on Sundays), plus root eval-cache, temproot, and broken-gcroot pruning
- User service `dev.bsamiee.workstation-maintenance` runs daily at 04:30: daily sweep repacks `tarball-cache-v2` multi-pack-index, prunes `eval-cache-v6`/`fetcher-locks`/`uv`/`npm`/`pnpm` stores and `~/.cache` broken symlinks/empty orphan dirs, warms `nix-search-tv`, and runs `secrets-refresh`; weekly Sunday sweep adds `mise cache clear`, `jdupes -r -q --dedupe` over `$XDG_DATA_HOME/mise/installs/conda-clang*`, `cargo` GC, `dotnet nuget` cache clear, transient Xcode `DerivedData`, `brew cleanup`, and `~/Library/{Logs,Caches}` pruning

## [03]-[PACKAGES_AND_OVERLAYS]

Local packages live in scoped attribute set `pkgs.local` (`lib.makeScope prev.newScope` in `modules/core/_releases.nix`) under canonical upstream names, keeping nixpkgs closures substitutable from `cache.nixos.org`:

- `packages/` holds source-built and patched derivations auto-imported with injected `mkPackageOverride`, exposed as `packages.<system>.<name>` (with `passthru.ciWeight` driving `flake.lib.ciPlan`)
- `packages/zellij-statusbar/` is a standalone Rust 2024 crate (`src/` + `tests/`, empty `[workspace]`, `wasm-opt -Oz`, `clippy -D warnings`, `zellij-tile == pkgs.local.zellij.version`, and `wasmtime` integration tests via `checks.zellij-statusbar`)
- Patched/trimmed overrides cover `atuin`, `ffmpeg-full`, `gdal`, `lldb`, `manim`, `ocrmypdf`, `sqlite-extended`, `svgo`, `tesseract`, `zellij`, and media/font libraries (zero `__noChroot` derivations)
- `modules/core/_releases.nix` uses `makeBinaryWrapper` on static binary wrappers (`optRuntime`, `powershell`, `chrome-devtools-mcp`) and multi-OS `autoPatchelfHook` support across Darwin and Linux
- `modules/core/pins.json` stores multi-architecture binary release and extension pins updated by `modules/core/_update-pins.py` (Python 3.15, zero `nvfetcher`) via `nix run .#update-pins -- --pins` and formatted with unified `pkgs.local.oxfmt`
- `modules/core/_manifest.nix` (`config.local.manifest`) normalizes binary releases and extension pins (`uv-tools`, `npm-tools`, `dotnet-tools`, `duckdb-extensions`, `zellij-plugins`, `unreal-modules`)
- `modules/home/dev-python.nix` exposes `uv-tools` via one `~/.local/bin` symlink farm (auto-running `uv cache prune --ci`); `modules/home/dev-node.nix` installs `npm-tools` with `pnpm` and wraps them in one `makeBinaryWrapper` derivation; `modules/home/dev-diagnostics.nix` packages `.NET` MCP servers as pure `stdenvNoCC` `.nupkg` derivations and installs `llm-agents.nix` CLIs

## [04]-[DEPLOY_AND_HOMEBREW]

`redeploy` (`modules/home/cli-redeploy.nix`) wraps `nh` (`nh darwin` / `nh os`, embedded `rom`, `programs.nh.flake = host.flakeRoot`) with passwordless sudo elevation (`NH_ELEVATION_STRATEGY = "passwordless"`, `NH_NO_CHECKS = "1"`) and `/usr/bin/lockf` (or `flock` on Linux) serialization:

| [INDEX] | [COMMAND]                   | [ACTION]                                                                                                    |
| :-----: | :-------------------------- | :---------------------------------------------------------------------------------------------------------- |
|  [01]   | `redeploy build [nh args]`  | Builds host toplevel and prints `dix` diff against active generation                                        |
|  [02]   | `redeploy switch [nh args]` | Builds and activates host configuration without running Homebrew upgrades                                   |
|  [03]   | `redeploy switch --upgrade` | Activates host configuration, then runs `redeploy upgrade` (Darwin, skipped with `-n`)                      |
|  [04]   | `redeploy upgrade`          | Updates Homebrew, upgrades Brewfile casks, runs `brew cleanup`, restarts apps whose bundle `CDHash` changed |
|  [05]   | `redeploy clean [--dry]`    | Runs `nix-maintenance --optimise`, `workstation-maintenance --weekly`, and `brew cleanup`/`autoremove`      |
|  [06]   | `redeploy rollback [gen]`   | Rolls back or switches to a specific `nix-darwin` / NixOS generation                                        |
|  [07]   | `redeploy generations`      | Lists system generations                                                                                    |
|  [08]   | `redeploy diff [args]`      | Prints `dix last` (or `dix diff` with explicit paths)                                                       |
|  [09]   | `redeploy stats`            | Queries Nix store SQLite DB and `rom` build timing CSV via DuckDB                                           |
|  [10]   | `redeploy repl [nh args]`   | Opens `nh darwin repl` / `nh os repl` against host configuration                                            |

Warm switches stamp-gate `homebrew`, `users`, `power`, `system.checks`, `applications`, `setDarwinDefaults` (Python 3.15 `_apply-darwin-defaults.py`, Dock-normalized), `copyApps`, `setAdobeDeveloperPrefs`, `setLibreOfficePrefs`, and `setParallelsServer` (`modules/home/apps-desktop.nix`) with full drift healing (`<2s` warm switch).

Homebrew, app bundles, and Spotlight reconciliation:

- `modules/darwin/homebrew.nix` mounts tap `local/casks` at `/etc/homebrew/tap` (`modules/darwin/Casks/`: `blender@daily`, `f3d-app`, `mrv2`, `voicebox`)
- Activation keeps `cleanup = "uninstall"` with stamp keyed on `Brewfile` + `${./Casks}` + Homebrew dirs; agent `dev.bsamiee.brew-update` runs hourly with `LowPriorityBackgroundIO`
- Greedy upgrades cover `wezterm@nightly`, `orcaslicer@nightly`, `karabiner-elements`, and `local/casks/blender@daily`; `redeploy upgrade` compares running app `CDHash` values against disk bundles
- `modules/home/darwin-apps.nix` declares `options.local.applications`, `bundled-cli` (1 derivation), stamp-gated `default-applications` (`pkgs.local.utiluti`), and Mac App Store installs (`mas`); `modules/home/darwin-engine.nix` owns `setDarwinDefaults`, `copyApps`, `screenCaptureHints`, `gui-env`, and `withStamp`; `modules/home/apps-3d.nix` owns `unreal-engine-cli`
- `modules/darwin/spotlight.nix` reconciles Spotlight Privacy exclusions in background daemon `dev.bsamiee.spotlight-exclusions` every 6 hours using case-insensitive `fd --exclude` globs

## [05]-[ENVIRONMENT_SECRETS_AND_SSH]

System environment, typed `options.local.*`, secrets caching, SSH, and background services:

- `modules/shared/environment.nix` declares `options.local.env` as sole owner of shared environment variables (incl. `NH_FLAKE` via `programs.nh.flake` and XDG history paths incl. `DUCKDB_HISTORY`) and 1Password SSH socket path
- `modules/home/cli-secrets.nix` declares `options.local.secrets` and writes mode-`0600` `session.sh`, `nix-netrc`, and `nix-tokens.conf` under `~/.local/state/op/` via `secrets-refresh` (`cmp -s` guarded, 3-attempt wake backoff, `--reauth`)
- `NIX_CACHE_API_TOKEN` stays strictly in `nix-netrc` (never exported to shell/GUI env); `seen-names` retires removed variables with plain `unset`
- Doppler reads `~/.doppler` symlinked to `~/.config/doppler`; `configureDopplerScopes` binds native Doppler directory scopes (`Parametric_Forge` -> `parametric-forge/dev_machine`, `Rasm` -> `rasm/dev`) with zero `.envrc` or `.config/mise.toml`
- `modules/shared/security.nix` and `modules/darwin/security.nix` configure `programs.ssh.extraConfig` with `Match host * exec "test -z $SSH_TTY"` guarding 1Password `IdentityAgent` (preserving Tailscale SSH `-A` forwarding), disable empty `sudo_local`, and set `DevToolsSecurity`, Adobe developer markers, `GKAutoRearm = false`, and unified-log private-data profile
- Background jobs use `dev.bsamiee.<name>` labels (except `org.nixos.darwin-store`), with `newsyslog` rotation auto-derived from both `StandardOutPath` and `StandardErrorPath`
- Cross-OS user services (`mkUserService` across `launchd` and `systemd.user`): `workstation-maintenance` and `otel-desktop-viewer` (OTLP `:4317`/`:4318`, CLI `:4319`); Darwin-specific `menu-record` (`darwinJob`), `gui-env` (`launchd.agents.gui-env`, replaying shared env and cached 1Password session vars into `launchd`), and `atuin-daemon` (`launchd.agents.atuin-daemon` on Darwin, `programs.atuin.daemon` on Linux)

## [06]-[SHELL_AND_TERMINAL]

Shell, native devshells, visual tokens, and terminal multiplexer:

- Login shell is single-version `/run/current-system/sw/bin/zsh` paired with single-version `/run/current-system/sw/bin/bash`, with centralized `home.shell.enableShellIntegration = false`, `ulimit -n 65536`, static `TERMINFO_DIRS`, and build-time `.zwc` wordcode compilation (`zshCompiled` / `zshInit` + explicit `zshOrder` phase constants)
- Interactive shell combines `fzf-tab`, `carapace`, `starship`, `zoxide`, `nix-your-shell` (clean pipes, no `nom`), and `atuin` (`pty-proxy`, sync to `atuin.parametric-arsenal.cloud`)
- Native Nix 2.36 `nix-devshell-env` (`modules/home/shell-env.nix`) auto-activates any repo's `flake.nix` `devShells.<system>.default` on `cd` with GC-rooted profiles under `~/.cache/nix-devshell/` (and via `claude-env-init` in Claude Code `SessionStart`), completely replacing `direnv`/`.envrc`
- `mise` (`modules/home/shell-env.nix`) is quarantined strictly to repos declaring a `mise*.toml` (`Rasm`, `zirbana`) with upward-guarded `zstat` caching and leading `/nix/store/*/(bin|sbin)` preservation (zero global shims, zero overhead elsewhere)
- Nix & lint tooling on `PATH`: `nix-index-with-small-db` (`symlinkToCacheHome = false`, `<20ms`), TTY-aware fail-fast `COMMA_PICKER`, `nix-search-tv` (`nixpkgs`/`home-manager`/`nixos`/`darwin`/`noogle`), `angrr`, `nix-init`, `deadnix`, `statix`, `nixf`, `nixd`, `nixfmt`, `dix`, `nix-diff`, `nix-tree`, `nix-update`, `nixpkgs-hammering`, `nurl`, `jactionlint`, `zizmor`, `luacheck`, `tombi`, `ruff`, `ty`
- `modules/home/profile-theme.nix` (`options.local.theme`) owns the `dracula` palette, build-time `bat` cache, and theme-derived 24-bit SGR `JQ_COLORS` (`programs.jq`); `modules/home/profile-fonts.nix` (`options.local.typography`) owns font stacks (gated on `host.hasGui`)
- DuckDB 2.x (`pkgs.local.duckdb`) enforces XDG hygiene (`DUCKDB_HISTORY`, `temp_directory`, `secret_directory`) with native Agent Mode
- `modules/home/terminal-chords.nix` projects non-colliding modifier layers into Karabiner-Elements, WezTerm (`modules/home/terminal-wezterm.{nix,lua}` — `luac -p` verified, gated on `host.hasGui`), and Zellij (`modules/home/{terminal-zellij.nix,_terminal-zellij.nix}`)
- Zellij runs Rust 2024 `zellij-statusbar` (`wasm32-wasip1`) and `zellij-agent-resume` for Claude Code, Codex `--no-daemon`, and Antigravity; private `tmux -L <name>` clears `ZELLIJ*` variables

## [07]-[QUALITY_AND_MAINTENANCE]

Prioritized `treefmt-nix` (`modules/core/formatting.nix`, `on-unmatched = "warn"`, zero unmatched warnings) runs `deadnix`, `statix`, `nixf-diagnose`, `nixfmt`, `rustfmt`, `ruff-format` (`py315`, 150 cols), `tombi`, `shfmt`, `shellcheck` (with 7 extra-checks), `stylua`, and unified `pkgs.local.oxfmt`. Verification and update commands run standalone from repository root:

| [INDEX] | [TASK]          | [COMMAND]                              | [SCOPE]                                                                                                                                                                                                          |
| :-----: | :-------------- | :------------------------------------- | :--------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
|  [01]   | Format and lint | `nix fmt -- --ci`                      | All prioritized `treefmt-nix` formatters and linters with explicit non-formatted excludes and zero unmatched warnings                                                                                            |
|  [02]   | Flake checks    | `nix flake check`                      | 10 Darwin / 9 Linux checks (`actions-lint`, `invariants`, `luacheck`, `nix-lint`, `python-lint`, `tombi`, `treefmt`, `zellij-statusbar`, plus Darwin `activation-scripts`/`darwin-eval` or Linux `nixos-eval`)   |
|  [03]   | Local casks     | `brew style modules/darwin/Casks/*.rb` | RuboCop style check on tap `local/casks` (runs in CI `os-checks` with `background: true`)                                                                                                                        |
|  [04]   | CI cache plan   | `nix eval --json .#lib.ciPlan`         | Pure-Nix IFD-free LPT chains across `aarch64-darwin`, `aarch64-linux`, and `x86_64-linux`                                                                                                                        |
|  [05]   | Refactor oracle | `nix run .#drvs`                       | Emits JSON of Darwin, NixOS, and local package `drvPath`s                                                                                                                                                        |
|  [06]   | Benchmarks      | `nix run .#bench`                      | Canonical shell/PTY/Starship, cold Nix eval, and `tokei` repo metrics (`--suite all\|shell\|eval\|repo`, `--json`, `--save TAG`, `--compare latest`)                                                             |
|  [07]   | Package audit   | `nix run .#hammer`                     | Runs `nixpkgs-hammering` across all `pkgs.local` derivations, failing on real local findings                                                                                                                     |
|  [08]   | Update pins     | `nix run .#update-pins`                | Wave-parallel `nix-update`, `jactionlint update --apply`, `_update-pins.py` (`--pins`), and `modules/darwin/Casks/` livecheck (`--dry-run`, `--filter`, `--flake`, `--actions`, `--pins`, `--casks`, `--verify`) |
|  [09]   | Update inputs   | `nix flake update`                     | Updates `flake.lock` inputs (`nixpkgs`, `nix-darwin`, `home-manager`, `flake-parts`, `llm-agents`, etc.)                                                                                                         |
|  [10]   | Deploy machine  | `redeploy switch --upgrade`            | Rebuilds and activates configuration, then upgrades Brewfile casks                                                                                                                                               |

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

5. Read encrypted `Nix Store` APFS volume UUID and update `nixStoreUuid` in `modules/hosts/macbook.nix` for `org.nixos.darwin-store` boot mounting:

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
|  [02]   | `/run/current-system/sw/bin/zsh`   | Full Disk Access (`menu-record` runs `host.shell` and reads Biome MenuItem streams)           |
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
