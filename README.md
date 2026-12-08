# [PARAMETRIC_FORGE]

Declarative `nix-darwin`, NixOS, and Home Manager flake for `aarch64-darwin`, `aarch64-linux`, and `x86_64-linux` with hosts `macbook` and `sandbox`. Manages macOS defaults, GUI apps, CLI tools, fonts, package overrides, secret caching, SSH, tailnet routing, and private binary caching. Consumer repositories expect tools on `PATH` and never import `Parametric_Forge`.

## [01]-[LAYOUT]

`modules/` and `packages/` are the only non-dot root directories. `inputs.import-tree ./modules` loads every `.nix` file under `modules/` and skips `_`-prefixed files, and paths stay within 5 segments with no `default.nix` file or single-child directory:

```text
Parametric_Forge/
├── .github/
│   ├── actions/setup-nix/         # Composite action: upstream Nix at the hosts' version, optional niks3 substituter, push daemon, 0600 OIDC netrc
│   ├── workflows/                 # build-cache.yml (flake checks, cask lint, cache builds) and update-pins.yml (weekly update/pins pull request)
│   ├── cache.jq                   # Cache-miss planning with plan and build summaries
│   ├── format.jq                  # Tables, IEC sizes, durations, and timestamps for cache.jq and pins.jq
│   └── pins.jq                    # Pin move tables and filtered dix derivation deltas
├── .vscode/                       # Workspace settings (nixd reading this flake over git+file://) and extension recommendations
├── modules/
│   ├── flake/                     # Users, network, services, CI plan, checks, drvPaths oracle, formatter, bench with bench.py
│   │   └── packages/              # Package set, overlay, package outputs, release manifest, pins.json, hammer, and update-pins
│   ├── hosts/                     # Host schema and builder (hosts.nix), probes, macbook, sandbox, and tailnet peers derby and lucky
│   ├── base/                      # generic.base cross-OS system modules (environment, nix, security, users)
│   ├── darwin/                    # nix-darwin modules (adobe, environment, homebrew, nix, security, spotlight with spotlight.js, system) and Casks/
│   ├── nixos/                     # NixOS modules (environment, nix, secrets, security, server, system, tailscale, users, vm-guest) and services
│   └── home/                      # Home Manager groups (apps, cli, dev, macos, media, shell, terminal, theme), environment, home-manager, maintenance, redeploy
├── packages/                      # Source-built and patched derivations, with the Rust zellij-statusbar crate
├── CLAUDE.md                      # Agent conventions, contracts, and verification commands (AGENTS.md symlink)
├── flake.nix                      # flake-parts bootstrap importing modules/ through import-tree
├── flake.lock                     # Locked flake inputs
├── ruff.toml                      # ruff target, line length, and rule set for every Python file
└── ty.toml                        # ty environment for every Python file
```

`modules/hosts/hosts.nix` builds each `local.hosts.<name>` entry from its kind and profile:

| [INDEX] | [HOST]           | [KIND]      | [PROFILE]     | [OUTPUT]                                                            |
| :-----: | :--------------- | :---------- | :------------ | :------------------------------------------------------------------ |
|  [01]   | `macbook`        | `darwin`    | `workstation` | `darwinConfigurations.macbook`                                      |
|  [02]   | `sandbox`        | `nixos-vm`  | `sandbox`     | `nixosConfigurations.sandbox`, `packages.aarch64-darwin.vm-sandbox` |
|  [03]   | `derby`, `lucky` | `nixos-vps` | `server`      | `nixosConfigurations.<host>`, `deploy.nodes.<host>`                 |

VPS services, each a `flake.modules.nixos.<service>` module a host lists in `os`:

| [INDEX] | [HOST]  | [SERVICE]       | [MODULE]        | [ENDPOINT]                                                                    |
| :-----: | :------ | :-------------- | :-------------- | :---------------------------------------------------------------------------- |
|  [01]   | Both    | Reverse proxy   | `traefik`       | Ports 80 and 443 (TCP and UDP), ACME TLS, one router per `local.routes` row   |
|  [02]   | `lucky` | Shell history   | `atuin`         | `atuin.<domain>`, SQLite, closed registration, owner from `ATUIN_PASSWORD`    |
|  [03]   | `lucky` | Nix cache       | `niks3`         | `nix-cache.<domain>`, R2 bucket `nix-cache`, PostgreSQL, GitHub OIDC, 30d GC  |
|  [04]   | `derby` | Object storage  | `rustfs`        | `storage.<domain>`, tailnet port 7412, `local.storage` buckets and accounts   |
|  [05]   | `derby` | Nx remote cache | `nx-cache`      | `nx-cache.<domain>`, bucket `nx-cache` with read-write and read-only tokens   |
|  [06]   | `derby` | Actions runner  | `github-runner` | Ephemeral label `unreal` runner in group `docker`, engine images pulled ahead |

Host composition:
- Profile `workstation` adds Home Manager classes `dev` and `media`, `sandbox` adds `dev`, and `server` adds `nixos.server`
- Darwin hosts add `homeManager.darwin`, and `nixos-vm` hosts add guest driver `vm-<driver>` (`vz` by default, `parallels`, `qemu`)
- `nixos-vm` hosts forward guest SSH to host port `vm.sshPort` (`2222` by default), and `ssh <name>` reaches them on `127.0.0.1`
- `nixos-vps` hosts get Tailscale SSH and a deploy-rs node under `deploy.nodes`
- Services read 1Password items as files through input `opnix` with the `machineSecrets.opServiceAccount` token, and skip start without it
- Input `niks3` supplies the cache server module, and `local.network.services` derives each `<service>.parametric-arsenal.cloud` endpoint
- Check `eval` evaluates `local.probes` hosts `vps` with its deploy-rs profile, `parallels`, and `qemu`, covering kinds and drivers no host uses

## [02]-[NIX_AND_BINARY_CACHE]

Systems run upstream Nix (`pkgs.nixVersions.latest`, `channel.enable = false`) with every flake input in the registry. Darwin builds omit `darwin-uninstaller`, `darwin-option`, `programs.info`, and documentation.

Nix settings from `modules/{base,darwin,nixos}/nix.nix` and host files:

| [INDEX] | [SETTING]                                                    | [VALUE]                                             |
| :-----: | :----------------------------------------------------------- | :-------------------------------------------------- |
|  [01]   | `experimental-features`                                      | `nix-command`, `flakes`, `pipe-operators`           |
|  [02]   | `sandbox` / `trusted-users`                                  | `"relaxed"` / `@admin` on Darwin, `@wheel` on NixOS |
|  [03]   | `max-jobs` / `cores`                                         | Per host, `4` / `12` on `macbook`                   |
|  [04]   | `min-free` / `max-free`                                      | `"10G"` / `"30G"`                                   |
|  [05]   | `http3` / `http-connections` / `max-substitution-jobs`       | `true` / `50` / `32`                                |
|  [06]   | `connect-timeout` / `stalled-download-timeout`               | `10` / `30`                                         |
|  [07]   | `max-silent-time` / `flake-registry`                         | `1800` / `""`                                       |
|  [08]   | `narinfo-cache-negative-ttl` / `narinfo-cache-positive-ttl`  | `60` / `604800`                                     |
|  [09]   | `fallback` / `builders-use-substitutes`                      | `true` / `true`                                     |
|  [10]   | `keep-going` / `warn-dirty` / `accept-flake-config`          | `true` / `false` / `true`                           |
|  [11]   | `show-trace` / `log-lines`                                   | `true` / `100`                                      |
|  [12]   | `use-xdg-base-directories`                                   | `true`                                              |
|  [13]   | `trace-import-from-derivation` / `warn-large-path-threshold` | `true` / `"64M"`                                    |
|  [14]   | `lint-url-literals` / `lint-short-path-literals`             | `"warn"` locally, `fatal` in CI                     |
|  [15]   | `auto-allocate-uids` / `use-cgroups` / `auto-optimise-store` | `true` on NixOS, with daemon `Delegate=true`        |

Boot mount and binary caches:
- Boot daemon `org.nixos.darwin-store` runs `/usr/local/libexec/nix-store-mount` (`system.build.nixStoreMount`) until it exits 0
- `nix-store-mount` restores the `/etc/synthetic.conf` entry, unlocks volume `host.nixStoreUuid` from the System keychain, and mounts it at `/nix`
- Substituters: `cache.nixos.org` (priority `40`), `https://cache.numtide.com?priority=45` on hosts for `llm-agents`, and the private cache at `50`
- Private cache `https://nix-cache.parametric-arsenal.cloud` (`niks3` on `lucky`) requires authentication for reads and writes
- Local reads authenticate through `netrc-file = ~/.local/state/op/nix-netrc`, GitHub API calls through `!include ~/.local/state/op/nix-tokens.conf`
- `secrets-refresh` writes both files out of store with mode `0600`

`.github/workflows/build-cache.yml` runs on pushes to `main` and `update/*`, pull requests, Mondays 06:00 `America/Chicago`, and dispatch of one package:
- `misses` (`ubuntu-26.04-arm`, pushes to `main` or `update/*` and dispatch alone) evaluates `flake.lib.ciPlan` and asks niks3 which outputs it lacks
- `flake-check` (`ubuntu-26.04-arm`) runs `nix flake check --all-systems --keep-going` and builds the `aarch64-linux` checks
- `hosts` (`ubuntu-26.04`) builds each VPS deploy profile and its KVM install test after the package chains upload
- `casks` (`macos-26`) runs `brew style modules/darwin/Casks/*.rb`
- `build` runs each missing chain on its runner (`macos-26`, `ubuntu-26.04-arm`, `ubuntu-26.04`) with one topological `nix build --stdin`
- `build` deletes inactive Xcode bundles in the background on heavy Darwin chains, and the `niks3` push daemon uploads each build
- `gate` (`ubuntu-slim`) fails check `CI` when a job neither passed nor skipped
- `flake-check`, `casks`, and `gate` skip `update/*` pull requests their push run covers, and `flake-check` and `casks` skip package dispatch
- `flake-check` skips the schedule, which `build` alone serves

`.github/workflows/update-pins.yml` runs Mondays 05:00 `America/Chicago` and on dispatch, queueing overlapping runs:
- `update` (`macos-26`, `github.token` alone) runs `nix run .#update-pins` with `--actions`, `--packages`, `--pins`, and `--casks`, then `nix fmt`
- `update` adds `--flake` on schedule or dispatch input `flake`
- `update` writes pin moves and filtered `dix` derivation deltas through `.github/pins.jq` and uploads the patch as artifact `pins`
- `publish` (`ubuntu-slim`, environment `pins`) applies the patch and pushes `update/pins` as the `bsamiee-pins` App, skipped on dry runs

Scheduled maintenance:
- Darwin root daemon `dev.bsamiee.nix-maintenance` runs daily at 03:15: `angrr run`, then `nh clean all` with `programs.nh.clean.extraArgs`
- `nix-maintenance` adds `--optimise` on Sundays, then runs `nix-cache-prune` over `/var/root/.cache/nix`
- `nix-cache-prune` deletes eval-cache and fetcher-lock entries older than 14 days and runs `incremental-repack` over each `tarball-cache-v*`
- `/etc/angrr/config.toml` holds `local.nix.angrrPolicy`, validated at build time: `result` roots expire after `3d`
- NixOS runs `services.angrr` with the same policy before `programs.nh.clean` at 03:15
- User service `dev.bsamiee.workstation-maintenance` (`modules/home/maintenance.nix`) runs tool modules' `local.maintenance.tasks` daily at 04:30:
    - Runs `nix-cache-prune` over the user Nix cache, `uv cache prune`, and `pnpm store prune`
    - Deletes 14-day-old `npm` and `pnpm` caches, `atuin` logs, and Zellij session caches
    - Deletes Darwin `blender-debug` records of exited Blender processes and runs `secrets-refresh`
- Sundays or `--weekly` add `mise cache clear`, nightly `cargo` GC, NuGet HTTP cache clear, and `gh` and `swc-native` cache pruning
- Darwin weekly runs add `jdupes` over `mise` installs, idle `cycles` and `DerivedData` pruning, `brew cleanup`, `brew autoremove`, and log pruning
- Tasks from `dev` modules (`npm`, `pnpm`, `swc-native`, `uv`, NuGet) run on hosts with the `dev` class alone

## [03]-[PACKAGES_AND_OVERLAYS]

Local packages live in scope `pkgs.local` (`lib.makeScope prev.newScope` in `modules/flake/packages/_overlay.nix`) under upstream names, keeping nixpkgs closures substitutable from `cache.nixos.org`:
- `mkBinaryRelease` builds each release row of `modules/flake/packages/_manifest.nix` through the `cli` or `bundle` builder or a named recipe
- Named recipes replace the builder install (`awscli2`, `bottom`, `chrome-devtools-mcp`, `powershell`, `utiluti`, `verapdf`)
- Native release assets get `autoPatchelfHook` on Linux, and `bundle` rows wrap their binaries with `makeBinaryWrapper`
- `packages/` recipes load through `lib.filesystem.packagesFromDirectoryRecursive` with `mkPackageOverride` injected
- `packages.<system>` exports every `packages/` recipe available on the system and the local packages it depends on
- `passthru.ciWeight` sizes each package for `flake.lib.ciPlan`
- `ciPlan` leaves out packages with `meta.hydraPlatforms = [ ]` or `allowSubstitutes = false`, and their dependents keep a chain
- Recipes update, patch, or trim upstream packages (`atuin`, `ffmpeg-full`, `lldb`, `zellij-unwrapped`, media and font libraries)
- `sqlite-extended` wraps `sqlite3` with `makeBinaryWrapper` and an init file loading SQLean, sqlite-vec, and SpatiaLite
- `packages/zellij-statusbar/` is a standalone Rust 2024 crate for `wasm32-wasip1`, tested with `clippy` and `wasmtime` in `checks.zellij-statusbar`
- `modules/flake/packages/pins.json` holds release and extension pins, and `nix run .#update-pins -- --pins` rewrites it through `update-pins.py`
- `config.local.manifest` exposes `pins`, update `sources`, release `packages`, and `tools.{npm,dotnet,uv}` rows (`commands`, `headless`, `env`)
- `modules/home/dev/python.nix` installs `tools.uv` rows and links their commands into `~/.local/bin`
- `modules/home/dev/node.nix` installs `tools.npm` rows with `pnpm` and wraps their commands in one `makeBinaryWrapper` derivation
- Rows without `headless` install on Darwin alone
- `modules/home/dev/dotnet.nix` wraps `tools.dotnet` `.nupkg` files, and `modules/home/dev/packages.nix` installs `llm-agents` CLIs

## [04]-[DEPLOY_AND_HOMEBREW]

`redeploy` (`modules/home/redeploy.nix`) wraps `nh darwin` or `nh os` with passwordless elevation (`NH_ELEVATION_STRATEGY = "passwordless"`, `NH_NO_CHECKS = "1"`) and serializes runs with `/usr/bin/lockf` (`flock` on Linux):

| [INDEX] | [COMMAND]                           | [ACTION]                                                                               |
| :-----: | :---------------------------------- | :------------------------------------------------------------------------------------- |
|  [01]   | `redeploy build [nh args]`          | Builds host configuration and prints its package diff against active generation        |
|  [02]   | `redeploy switch [nh args]`         | Builds and activates host configuration without Homebrew upgrades                      |
|  [03]   | `redeploy switch --upgrade`         | Activates host configuration, then runs `redeploy upgrade` (Darwin, skipped with `-n`) |
|  [04]   | `redeploy upgrade`                  | Runs `brew update`, `bundle`, and `cleanup`, restarting apps whose `CDHash` changed    |
|  [05]   | `redeploy clean [--dry]`            | Darwin: `nix-maintenance --optimise`, weekly `workstation-maintenance`, `brew cleanup` |
|  [06]   | `redeploy clean [--dry]`            | NixOS: `angrr`, `nh clean all`, weekly `workstation-maintenance`, `journalctl` vacuum  |
|  [07]   | `redeploy rollback [gen]`           | Rolls back, or switches to generation `gen`                                            |
|  [08]   | `redeploy generations`              | Lists system generations                                                               |
|  [09]   | `redeploy diff [args]`              | Runs `dix last`, or `dix diff` given store paths                                       |
|  [10]   | `redeploy stats`                    | Queries Nix store database and `rom` build timings through DuckDB                      |
|  [11]   | `redeploy repl [nh args]`           | Opens `nh darwin repl` or `nh os repl` against host configuration                      |
|  [12]   | `redeploy boot\|test\|dry-activate` | NixOS: registers next boot generation, activates without one, or previews activation   |

Warm switches skip unchanged steps. `mkStampGate` (`modules/darwin/system.nix`) gates nix-darwin steps `checks`, `users`, `applications`, `power`, and `homebrew`, and `withStamp` (`modules/home/home-manager.nix`) gates Home Manager steps `setAdobeDeveloperPrefs`, `setParallelsServer`, `setDefaultApplications`, and `configureDopplerScopes` on a hash of their body.

Homebrew, app bundles, and Spotlight reconciliation:
- `modules/darwin/homebrew.nix` links tap `local/casks` to `/etc/homebrew/tap` and adds every file in `modules/darwin/Casks/` as a cask
- Mac App Store apps install through `homebrew.masApps`, and activation keeps `cleanup = "uninstall"` behind a stamp on the bundle command
- `/etc/homebrew/brew.env` sets `HOMEBREW_*` defaults, and `redeploy upgrade` runs `brew update` before its bundle, which activation runs without
- Greedy casks (`wezterm@nightly`, `blender@daily`, `orcaslicer@nightly`, `karabiner-elements`) upgrade through `redeploy upgrade`
- `modules/home/macos/applications.nix` declares the `local.applications` catalog, `copyAppsRoot`, and `bundled-cli`, which wraps each row's `bins`
- `modules/home/macos/handlers.nix` sets default handlers through stamp-gated `default-applications` (`utiluti manage`)
- App settings live in `modules/home/apps/` (one file per app, `blender/` for Blender), and `modules/home/apps/unreal.nix` owns `unreal-engine-cli`
- Daemon `dev.bsamiee.spotlight-exclusions` (`modules/darwin/spotlight.nix`) runs `spotlight.js` at load and every 6 hours

## [05]-[ENVIRONMENT_SECRETS_AND_SSH]

System environment, typed `options.local.*`, secrets caching, SSH, and background services:
- `modules/base/environment.nix` declares `local.env`: `systemEnv` (no home paths), `userEnv`, their union `sharedEnv`, XDG layout, and .NET SDK
- `systemEnv` becomes `environment.variables`, `modules/darwin/environment.nix` adds Darwin locale and telemetry rows and `pathEntries`
- Tool modules set their own session variables, and `modules/home/apps/vscode.nix` sets `EDITOR` and `VISUAL` to `code-wait`
- NixOS passes `sharedEnv` to the systemd user manager through Home Manager `systemd.user.sessionVariables`, since `pam_env` rejects a bare `@`
- `programs.nh.flake = host.flakeRoot` sets `NH_FLAKE`
- `modules/home/cli/1password.nix` declares `local.secrets`, and `secrets-refresh` writes `session.sh`, `nix-netrc`, and `nix-tokens.conf`
- `secrets-refresh` writes under `~/.local/state/op/` with mode `0600`, replaces only changed files, and re-authenticates only with `--reauth`
- `NIX_CACHE_API_TOKEN` stays in `nix-netrc`, out of shell and GUI environments
- Doppler reads `~/.doppler`, a link to `~/.config/doppler`, and `configureDopplerScopes` scopes each `local.users.<name>.repositories` row
- `modules/home/cli/ssh.nix` sets 1Password's `IdentityAgent` outside SSH sessions alone (`Match host * exec "test -z $SSH_TTY"`)
- `modules/darwin/security.nix` limits sshd to tailnet users, grants passwordless `sudo`, and disables `sudo_local` and the application firewall
- `modules/darwin/security.nix` enables `DevToolsSecurity` and selects `/Applications/Xcode.app` once installed
- `modules/darwin/adobe.nix` writes UXP developer mode, Illustrator third-party UXP, and After Effects `developer-mode` markers
- `modules/darwin/security.nix` sets `GKAutoRearm = false` and writes the unified-log private-data profile
- Background jobs use labels `dev.bsamiee.<name>` except `org.nixos.darwin-store`
- `/etc/newsyslog.d/launchd.conf` rotates the `StandardOutPath` and `StandardErrorPath` of every job
- `mkUserService` (`modules/flake/services.nix`) runs `workstation-maintenance` on launchd or `systemd.user`
- Darwin `gui-env` (`modules/home/environment.nix`) replays system and `$`-free Home Manager variables and cached 1Password variables into `launchd`
- `atuin-daemon` runs through `programs.atuin.daemon`, with a launchd label and `--force` override on Darwin

## [06]-[SHELL_AND_TERMINAL]

Shell, native devshells, visual tokens, and terminal multiplexer:
- Login shell `/run/current-system/sw/bin/zsh` and system `bash` come in one version each, with `home.shell.enableShellIntegration = false`
- `.zshenv` raises `ulimit -Sn` to `65536`, de-duplicates `TERMINFO_DIRS`, and orders `PATH` from `local.env.pathEntries`
- Startup files and plugin scripts compile to `.zwc` wordcode at build time (`zshCompiled`, `zshInit`), in `zshOrder` phases
- Interactive zsh loads `fzf-tab`, `carapace` (specs beside their commands), `starship`, `zoxide`, and `nix-your-shell`
- `atuin` runs `pty-proxy` and syncs to `local.network.atuin.url`
- `local.envs` rows (`modules/flake/envs/`) build `devShells.<system>.<name>`, which `nix develop .#<name>` enters on demand
- One generated hook enters rows with `activate = true` on `cd` in zsh and in Claude Code `SessionStart` through `claude-env-init`
- `mise` activates only below a directory holding a config `local.mise.configGlobs` matches, keeping leading `/nix/store` entries first
- Nix tooling on `PATH`:
    - Search: `nix-index` with `comma` (`COMMA_PICKER` fails fast without a TTY) and `nix-search-tv`
    - Inspect: `dix`, `nix-diff`, `nix-tree`, and `angrr`
    - Lint and format (`dev`): `deadnix`, `statix`, `nixf`, `nixd`, `nixfmt`, `jactionlint`, `zizmor`, `luacheck`, `tombi`, `ruff`, `ty`
    - Update (`dev`): `nix-update`, `nix-init`, `nurl`, and `nixpkgs-hammering`
- `modules/home/theme/colors.nix` (`local.theme`) owns the `dracula` palette, ANSI table, roles, and `LS_COLORS`, and each tool maps roles itself
- `modules/home/cli/bat.nix` builds the bat theme cache at build time, and `programs.jq` sets 24-bit SGR `JQ_COLORS`
- `modules/home/theme/fonts.nix` (`local.typography`) owns font stacks on Darwin
- DuckDB (`pkgs.local.duckdb`) keeps history, temp files, and secrets under XDG paths and loads pinned extensions from the store
- `modules/home/terminal/chords.nix` projects collision-free modifier layers into Karabiner-Elements, WezTerm, and Zellij
- Chord projections live in `modules/home/terminal/karabiner.nix`, `wezterm/{wezterm.nix,events.lua}` (Darwin), and `zellij/`
- Zellij runs `zellij-statusbar` and `zellij-agent-resume`, which resumes Claude Code, Codex, and Antigravity panes
- `tmux` clears inherited `ZELLIJ*` variables from its global environment

## [07]-[QUALITY_AND_MAINTENANCE]

`treefmt-nix` (`modules/flake/formatter.nix`, `on-unmatched = "fatal"`) runs `deadnix`, `statix`, and `nixf-diagnose` first, then `nixfmt`, `rustfmt`, `ruff-format`, `tombi`, `stylua`, and `pkgs.local.oxfmt`, and leaves Markdown to the `writing:prose` checker. `.editorconfig` sets indent widths, and `ruff.toml` sets the Python target and line length. Commands run standalone from repository root:

| [INDEX] | [TASK]          | [COMMAND]                              | [SCOPE]                                                                       |
| :-----: | :-------------- | :------------------------------------- | :---------------------------------------------------------------------------- |
|  [01]   | Format and lint | `nix fmt -- --ci`                      | Every formatter and linter, failing on changes                                |
|  [02]   | Flake checks    | `nix flake check`                      | Same 11 checks per system, and VPS install tests on `x86_64-linux`            |
|  [03]   | Local casks     | `brew style modules/darwin/Casks/*.rb` | RuboCop style of tap `local/casks` (CI job `casks`)                           |
|  [04]   | CI cache plan   | `nix eval --json .#lib.ciPlan`         | Pure-Nix LPT build chains for every system                                    |
|  [05]   | Refactor oracle | `nix eval --json .#lib.drvPaths`       | JSON of host, probe, and local package `drvPath`s                             |
|  [06]   | Benchmarks      | `nix run .#bench`                      | Shell startup, cold eval, `tokei` metrics, reports in `$XDG_STATE_HOME/bench` |
|  [07]   | Package audit   | `nix run .#hammer`                     | `nixpkgs-hammering` over `pkgs.local`, failing on local recipe findings       |
|  [08]   | Update pins     | `nix run .#update-pins`                | `nix-update`, `jactionlint update --apply`, `update-pins.py`, cask livecheck  |
|  [09]   | Update inputs   | `nix flake update`                     | Every `flake.lock` input                                                      |
|  [10]   | Deploy machine  | `redeploy switch --upgrade`            | Rebuilds and activates configuration, then upgrades Homebrew apps             |

`nix run .#bench` takes `--suite all|shell|eval|repo`, `--json`, `--save TAG`, and `--compare latest`. `nix run .#update-pins` takes `--packages`, `--pins`, `--actions`, `--casks`, `--flake`, `--dry-run`, `--filter`, `--verify`, `--jobs`, and package names.

## [08]-[FRESH_MACHINE_BOOTSTRAP]

Manual steps on a fresh Apple Silicon Mac before `redeploy switch` takes over:
1. Install upstream Nix on an encrypted APFS volume, which the installer creates only with `--encrypt true` on `macos`:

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

5. Read encrypted `Nix Store` APFS volume UUID and set `nixStoreUuid` in `modules/hosts/macbook.nix` for `org.nixos.darwin-store` boot mounting:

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
|  [02]   | Remote Login                       | Sharing -> Remote Login -> Allow full disk access for remote users                            |
|  [03]   | Tailscale                          | Sign in as tailnet owner, approve VPN configuration and system extension                      |
|  [04]   | App Store                          | Sign in before switch installs `mas` apps                                                     |
|  [05]   | Karabiner-Elements                 | Login Items daemons and agents, VirtualHIDDevice driver extension, Accessibility              |
|  [06]   | 1Password, Raycast, CleanShot X    | Accessibility, Screen Recording for CleanShot X, AutoFill for 1Password                       |
|  [07]   | Claude, Codex, VS Code             | Accessibility, Input Monitoring, Developer Tools, Screen Recording, Full Disk Access          |
|  [08]   | Atelier, Rasad                     | Accessibility, Screen Recording, Automation for target apps                                   |
|  [09]   | Chrome, Arc, Blender, Rhino, Adobe | Screen Recording on first capture, default browser confirm for Chrome                         |
|  [10]   | Unified log private data           | Open `/etc/mobileconfig/unified-log-private-data.mobileconfig` and install profile            |

Verify `systemextensionsctl list` shows Karabiner `[activated enabled]` and `sudo log config --status` shows `PRIVATE_DATA`. Day-2 switches run `redeploy switch`.
