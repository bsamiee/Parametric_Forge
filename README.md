# [PARAMETRIC_FORGE]

Composable Nix library, package overlay, naked dev-environment framework, and multi-OS `nix-darwin`, NixOS, and Home Manager flake for `aarch64-darwin`, `aarch64-linux`, and `x86_64-linux` with hosts `macbook`, `sandbox`, `derby`, and `lucky`. Exports `overlays.{local,wrappers,default}`, `flakeModules.{default,envs,formatter}`, `lib.{versions,ciNixConf,ciPlan,ciSystems,ciEnvRoots,checkFlakeLock,devEnvRoutes,drvPaths,envs,inventory,mkNspawnContainer,mkTreefmt,nixosInventory,oci,wrapperModules}`, `{nixos,darwin,home}Modules`, and `templates.{default,rust-polyglot,devshell}`.

## [01]-[LAYOUT]

`modules/` and `packages/` are the only non-dot root directories. `inputs.import-tree ./modules` loads every `.nix` file under `modules/` and skips `_`-prefixed paths; paths stay within 4 segments under `modules/` and 5 segments repo-wide with zero `default.nix` files or unexempted single-child directories:

```text
Parametric_Forge/
├── .github/
│   ├── actions/nix-env/           # Node 24 action: Nix 2.36.0, /api/cache-config discovery, telemetry, OIDC netrc, niks3 upload/pin
│   ├── workflows/                 # build-cache.yml (flake checks, lock drift, cask lint, cache builds, VM tests) and update-pins.yml
│   ├── actions.lock               # Pinned third-party GitHub Action references
│   ├── cache.jq                   # Cache-miss planning with plan and build summaries
│   ├── diagnostics.jq             # Nix build telemetry and failure annotation helpers
│   ├── format.jq                  # Tables, IEC sizes, durations, and timestamps for cache.jq and pins.jq
│   ├── jactionlint.yaml           # jactionlint ruleset for workflow linting
│   └── pins.jq                    # Pin move tables and filtered dix derivation deltas
├── .vscode/                       # Workspace settings (nixd reading this flake over git+file://) and extension recommendations
├── modules/
│   ├── _templates/                # Starter consumer flakes (default, rust-polyglot, devshell) auto-derived into flake.templates
│   ├── apps/                      # Desktop apps and IDEs (adobe, blender/, f3d, libreoffice, parallels, unreal, vscode)
│   ├── cli/                       # Cross-OS CLI tools and colocated local.wrappers.* (incl. rclone-mount, rsync-{local,vps}, cloud-evict)
│   ├── dev/                       # Toolchains (buildbroker, containers, dotnet, duckdb, git, github, mise [Wave F], node, python) and envs/
│   ├── hosts/                     # Orthogonal host schema (hosts), deploy/install (install), probes, macbook, sandbox, derby, lucky
│   ├── macos/                     # Darwin UX, Homebrew, local Casks/ tap (6 casks), applications, catalog, desktop, defaults.js, launchd, spotlight
│   ├── media/                     # Media tools and colocated local.wrappers.*
│   ├── packages/                  # Spliced overlay, 24 wrapperModules, package outputs, manifest, pins.json, hammer, update-pins
│   ├── repo/                      # Flat exports, checks, native treefmt formatter, CI plan, drvs/inventory, OCI builders, vm-tests, bench
│   ├── services/                  # Fleet services (atuin, github-runner, niks3, nx-cache, postgresql, rustfs, traefik)
│   ├── shell/                     # Zsh, Starship, fzf, carapace, zoxide
│   ├── system/                    # OS and HM core (darwin, environment, hardware, home-manager, network, nix, nixos, redeploy, secrets, security, server, ssh, systemd, users, vm, vps, workstation)
│   ├── terminal/                  # Key chords, Karabiner, tmux, WezTerm, Zellij
│   └── theme/                     # Flake-level Dracula theme tokens and typography
├── packages/                      # flakenv (zero-.envrc), 17 npm-tools on pkgs.nodejs_27, uv-tools, Crane zellij-statusbar, 4 patches, overrides
├── CLAUDE.md                      # Agent conventions, contracts, and verification commands (AGENTS.md symlink)
├── flake.nix                      # Single-lockfile flake-parts bootstrap (zero |>)
├── flake.lock                     # Sole lockfile repo-wide
├── ruff.toml                      # ruff target, line length, and rule set for every Python file
├── statix.toml                    # statix configuration
└── ty.toml                        # ty environment for every Python file
```

`modules/hosts/hosts.nix` composes each `local.hosts.<name>` entry from orthogonal `class`, `modalities`, `roles`, and `aspects`:

| [INDEX] | [HOST]           | [CLASS]  | [MODALITIES]           | [ROLES]         | [OUTPUT]                                                        |
| :-----: | :--------------- | :------- | :--------------------- | :-------------- | :-------------------------------------------------------------- |
|  [01]   | `macbook`        | `darwin` | —                      | `workstation`   | `darwinConfigurations.macbook`                                  |
|  [02]   | `sandbox`        | `nixos`  | `vm-vz`                | `agent-sandbox` | `nixosConfigurations.sandbox`, `apps.aarch64-darwin.vm-sandbox` |
|  [03]   | `derby`, `lucky` | `nixos`  | `vps`, `vps-hostinger` | `server`        | `nixosConfigurations.<host>`, `deploy.nodes.<host>`             |

VPS services (`flake.modules.nixos.<service>` listed in host `aspects`):

| [INDEX] | [HOST]  | [SERVICE]       | [MODULE]        | [ENDPOINT]                                                                         |
| :-----: | :------ | :-------------- | :-------------- | :--------------------------------------------------------------------------------- |
|  [01]   | Both    | Reverse proxy   | `traefik`       | Ports 80 and 443 (TCP and UDP), ACME TLS, routers and subroutes per `local.routes` |
|  [02]   | `lucky` | Shell history   | `atuin`         | `atuin.<domain>`, closed registration, owner from `ATUIN_PASSWORD`                 |
|  [03]   | `lucky` | Nix cache       | `niks3`         | `nix-cache.<domain>`, R2 bucket `nix-cache`, PostgreSQL 19, GitHub OIDC            |
|  [04]   | `derby` | Object storage  | `rustfs`        | `storage.<domain>`, tailnet port 7412, `local.storage` buckets and accounts        |
|  [05]   | `derby` | Nx remote cache | `nx-cache`      | `nx-cache.<domain>`, bucket `nx-cache` with read-write and read-only tokens        |
|  [06]   | `derby` | Actions runner  | `github-runner` | Ephemeral label `unreal` runner in group `docker`, engine images pulled ahead      |

## [02]-[NIX_AND_BINARY_CACHE]

Systems run upstream Nix `2.36.0` (`pkgs.nixVersions.latest`, `channel.enable = false`). `modules/system/nix.nix` unifies `sharedNixSettings`, `flake.lib.ciNixConf.{base,strictEval}`, host-truthful NixOS `system-features`, `role-server` `services.harmonia.gc` + GFS `angrr`, Darwin `nix.daemonIOLowPriority = true`, and role-split `nix-index-database`:

| [INDEX] | [SETTING]                                              | [VALUE]                                                                     |
| :-----: | :----------------------------------------------------- | :-------------------------------------------------------------------------- |
|  [01]   | `experimental-features`                                | `nix-command`, `flakes`, `pipe-operators`, `blake3-hashes`, `fetch-closure` |
|  [02]   | NixOS `experimental-features`                          | `auto-allocate-uids`, `cgroups`                                             |
|  [03]   | `sandbox` / `trusted-users`                            | `"relaxed"` / `@admin` on Darwin, `@wheel` on NixOS                         |
|  [04]   | `max-jobs` / `cores`                                   | `4`/`0` `macbook`, `2`/`2` `sandbox`, `2`/`4` `derby`, `1`/`0` `lucky`      |
|  [05]   | `min-free` / `max-free`                                | `"10G"` / `"30G"` (`"512M"` / `"2G"` on `sandbox`)                          |
|  [06]   | `http3` / `http-connections` / `max-substitution-jobs` | `true` / `50` / `32`                                                        |
|  [07]   | `stalled-download-timeout` / `max-silent-time`         | `30` / `1800` (`timeout = 14400` on `role-server`)                          |
|  [08]   | `narinfo-cache-{negative,positive,meta}-ttl`           | `60` / `86400` / `86400`                                                    |
|  [09]   | `fallback` / `builders-use-substitutes`                | `true` / `true` (`auto-optimise-store = true`)                              |
|  [10]   | `lint-url-literals` / `lint-short-path-literals`       | `"warn"` locally, `"fatal"` in `ciNixConf.strictEval`                       |

Substituter priorities: `cache.nixos.org` (`40`), private `nix-cache.parametric-arsenal.cloud` (`45`, `authRead = true`), and workstation-only `cache.numtide.com` (`50`, omitted from `role-server` and CI).

## [03]-[PACKAGES_AND_OVERLAYS]

Local packages live in spliced scope `pkgs.local` (`modules/packages/_overlay.nix`, fleet-input-free) and binary wrappers in `pkgs.wrapped` (`modules/packages/wrappers.nix` exports 24 `wrapperModules` via `nix-wrapper-modules`):
- `overlays.default` composes `overlays.local` and `overlays.wrappers` without fleet inputs so consumer flakes stub fleet inputs via `follows = ""`
- `packages/` builds `flakenv` (zero `.cargo/`), 17 `npm-tools` on `pkgs.nodejs_27` + `pkgs.slidev-cli`, `uv-tools`, `zellij-statusbar`, and 4 patches
- `_manifest.nix` marks `ilspycmd.any` (`local.ilspycmd`) and `dotnet-{counters,dump,stack,trace}` `envOnly = true` (omitted from HM packages)
- `modules/packages/pins.json` holds release and extension pins, rewritten by async `update-pins.py`

## [04]-[DEPLOY_AND_HOMEBREW]

`redeploy` (`modules/system/redeploy.nix`) wraps `nh darwin` or `nh os`, serializes runs with `/usr/bin/lockf` (`flock` on Linux), cleans expired build roots via validated `angrr` before `harmonia-gc`, and deploys VPS hosts through `deploy-rs`:

| [INDEX] | [COMMAND]                                   | [ACTION]                                                                               |
| :-----: | :------------------------------------------ | :------------------------------------------------------------------------------------- |
|  [01]   | `redeploy build [nh args]`                  | Builds host configuration and prints its package diff against active generation        |
|  [02]   | `redeploy switch [nh args]`                 | Builds and activates host configuration without Homebrew upgrades                      |
|  [03]   | `redeploy switch --upgrade`                 | Activates host configuration, then runs `redeploy upgrade` (Darwin, skipped with `-n`) |
|  [04]   | `redeploy upgrade`                          | Runs `brew update`, `bundle`, and `cleanup`, restarting apps whose `CDHash` changed    |
|  [05]   | `redeploy clean [--dry]`                    | Cleans tool caches, expires build roots with `angrr`, and collects the store           |
|  [06]   | `redeploy rollback [gen]`                   | Rolls back, or switches to generation `gen`                                            |
|  [07]   | `redeploy generations`                      | Lists system generations                                                               |
|  [08]   | `redeploy diff [args]`                      | Runs `dix last`, or `dix diff` given store paths                                       |
|  [09]   | `redeploy health [--json\|--quick\|--deep]` | Probes fleet endpoints, TLS expiry, units, secrets, PostgreSQL, and restic backups     |
|  [10]   | `redeploy stats`                            | Queries Nix store database, `rom` build timings, and Darwin telemetry through DuckDB   |
|  [11]   | `redeploy deploy [node...] [-- args]`       | Deploys VPS nodes through `deploy-rs` (`--remote-build` default, `--local` overrides)  |
|  [12]   | `redeploy install <host> [args]`            | Reinstalls a VPS through `nixos-anywhere`, wiping its disk                             |
|  [13]   | `redeploy repl [nh args]`                   | Opens `nh darwin repl` or `nh os repl` against host configuration                      |

Companion host utilities:
- `flakenv` activates zero-`.envrc` project devShells via `flake.lib.{devEnvRoutes,envs.fromManifests}`, keeping `direnv` for 3rd-party `.envrc`
- `rclone-mount` (`up`/`down`/`list`) uses `nfsmount` with `/sbin/umount` (`--fskit` opt-in) on macOS and `/run/wrappers/bin/fusermount3` on Linux
- `rsync-local` and `rsync-vps` guard FileProvider paths via `cloudGuard`; `cloud-evict` evicts FileProvider files back to APFS dataless
- `uaf-purge-ai` (`modules/system/security.nix`) resets macOS UAF asset sets; `buildbroker start` manages local cargo/make/ninja concurrency on Darwin
- Wave E retains `mise.nix` and `local.agentEnv` alongside `flakenv` until Wave F deletes `mise` coexistence

## [05]-[QUALITY_AND_MAINTENANCE]

Native `pkgs.treefmt.withConfig` (`modules/repo/exports.nix` + `modules/repo/formatter.nix`, `on-unmatched = "fatal"`) runs `deadnix`, `statix`, `nixf-diagnose`, `nixfmt`, `rustfmt`, `ruff`, `tombi`, `stylua`, and `oxfmt`:

| [INDEX] | [TASK]          | [COMMAND]                             | [SCOPE]                                                                       |
| :-----: | :-------------- | :------------------------------------ | :---------------------------------------------------------------------------- |
|  [01]   | Format and lint | `nix fmt -- --ci`                     | Every formatter and linter, failing on changes                                |
|  [02]   | Flake checks    | `nix flake check`                     | Full per-system checks (`flakenv-{clippy,test}` included) plus Linux VM tests |
|  [03]   | Local casks     | `brew style modules/macos/Casks/*.rb` | RuboCop style of tap `local/casks` (CI job `casks`)                           |
|  [04]   | CI cache plan   | `nix eval --json .#lib.ciPlan`        | Pure-Nix cache plan, chains, hosts, and devShell roots                        |
|  [05]   | Fleet inventory | `nix eval --json .#lib.inventory`     | Zero-OS-eval flake inventory JSON (`lib.nixosInventory` for NixOS hosts)      |
|  [06]   | Refactor oracle | `nix eval --json .#lib.drvPaths`      | JSON of host, probe, package, and devShell `drvPath`s                         |
|  [07]   | Benchmarks      | `nix run .#bench`                     | Shell startup, cold eval with Nix metadata, `tokei` metrics                   |
|  [08]   | Package audit   | `nix run .#hammer`                    | `nixpkgs-hammering` over `pkgs.local`                                         |
|  [09]   | Update pins     | `nix run .#update-pins`               | `nix-update`, `jactionlint update --apply`, `update-pins.py`, cask livecheck  |
|  [10]   | Deploy machine  | `redeploy switch --upgrade`           | Rebuilds and activates configuration, then upgrades Homebrew apps             |

## [06]-[FRESH_MACHINE_BOOTSTRAP]

Manual steps on a fresh Apple Silicon Mac before `redeploy switch` takes over:
1. Install Nix: `curl -sSfL https://channels.nixos.org/nix-latest/nix-installer | sh -s -- install macos --enable-flakes --encrypt true`
2. Install Xcode Command Line Tools (`xcode-select --install`) and Homebrew (`/opt/homebrew/bin/brew`)
3. Sign in to 1Password app and enable Settings -> Developer -> SSH Agent and CLI integration
4. Clone repository to `~/Developer/Parametric_Forge`
5. Read encrypted `/nix` `VolumeUUID` (`diskutil info -plist /nix | plutil -extract VolumeUUID raw -`) and set `local.nix.storeUuid` in `macbook.nix`
6. Grant Terminal Full Disk Access in System Settings -> Privacy & Security (move grant to WezTerm after first switch)
7. Move `/etc/*.before-nix-darwin` aside, then run `nix run nix-darwin/master#darwin-rebuild -- switch --flake ~/Developer/Parametric_Forge#macbook`
8. Sign in to Doppler (`doppler login`) and AWS (`aws login --region us-east-1 --profile bsamiee`)
9. Disable Gatekeeper (`sudo spctl --global-disable`), grant TCC/Karabiner access, install `/etc/mobileconfig/unified-log-private-data.mobileconfig`
