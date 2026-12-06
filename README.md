# [PARAMETRIC_FORGE]

Declarative `nix-darwin` and Home Manager flake for `macbook` (`aarch64-darwin`). Manages macOS defaults, GUI apps, CLI tools, fonts, package overrides, secret caching, SSH, tailnet routing, and private binary caching. Consumer repositories expect tools on `PATH` and never import `Parametric_Forge`.

## [01]-[LAYOUT]

Repository tree organized by evaluation scope (`flake/`, `darwin/`, and `home/` load automatically through `import-tree`):

```text
Parametric_Forge/
├── .config/                 # Repo mise Doppler env and nvfetcher configuration
├── .github/workflows/       # macos-26 CI flake checks and staged binary cache pushes
├── .vscode/                 # Editor formatting and nixd language server settings
├── darwin/                  # System-scope nix-darwin modules
│   ├── Casks/               # Vendor GUI casks for Homebrew tap local/casks
│   ├── environment.nix      # Shared PATH vector and cross-process environment variables
│   ├── homebrew.nix         # Brewfile, Homebrew env, local tap mount, and brew-update agent
│   ├── nix.nix              # Upstream Nix 2.36.0, cache policy, APFS boot mount, maintenance
│   ├── security.nix         # SSH client and daemon, sudoers, developer mode, Gatekeeper
│   ├── spotlight.nix        # Background Spotlight Privacy exclusion daemon
│   └── system.nix           # macOS system defaults, power, newsyslog, menu-record agent
├── flake/                   # Flake-parts modules
│   ├── checks.nix           # darwin-eval, statix, nixf, and actionlint checks
│   ├── formatting.nix       # treefmt-nix formatters and linters
│   ├── hosts.nix            # Host registry and darwinConfigurations builder
│   ├── nixpkgs.nix          # Per-system nixpkgs instance with overlay and unfree packages
│   └── packages.nix         # Exported packages, sqlite-extended app, and update-pins app
├── home/                    # User-scope Home Manager modules
│   ├── apps/                # Blender, Unreal Engine, and VS Code configurations
│   ├── cli/                 # CLI tools, 1Password secrets cache, SSH, and redeploy
│   ├── dev/                 # Language tools, uv/npm/dotnet installers, git, gh, and nix tools
│   ├── macos/               # App Store installs, default handlers, and user macOS defaults
│   ├── media/               # Media, font, 3D, and speech model packages and configs
│   ├── profile/             # XDG layout, GUI launchd env, fonts, and color theme
│   ├── shell/               # Zsh, completions, aliases, atuin, carapace, fzf, mise, starship, zoxide
│   └── terminal/            # Chords, Karabiner, WezTerm, Zellij, and tmux
├── overlays/                # Scoped pkgs.local binary releases, manifest, and generated.json pins
├── packages/                # Source-built and patched local derivations updated via nix-update
├── CLAUDE.md                # Agent conventions and verification commands (AGENTS.md symlink)
├── flake.nix                # Flake inputs and flake-parts entrypoint
└── flake.lock               # Locked flake inputs
```

## [02]-[NIX_AND_BINARY_CACHE]

System runs official upstream Nix `2.36.0` (`pkgs.nixVersions.nix_2_36`) managed directly by `nix-darwin` (`nix.enable = true` default, `channel.enable = false`, `/etc/nix/nix.conf` owned by activation). Builds omit `darwin-uninstaller` (`system.tools.darwin-uninstaller.enable = false`).

Core Nix settings declared in `darwin/nix.nix`:

| [INDEX] | [SETTING]                                        | [VALUE]                                   |
| :-----: | :----------------------------------------------- | :---------------------------------------- |
|  [01]   | `experimental-features`                          | `nix-command`, `flakes`, `pipe-operators` |
|  [02]   | `sandbox`                                        | `"relaxed"` (`sandbox-fallback = false`)  |
|  [03]   | `max-jobs` / `cores`                             | `2` / `12`                                |
|  [04]   | `http3` / `http-connections`                     | `true` / `50`                             |
|  [05]   | `fallback` / `narinfo-cache-negative-ttl`        | `true` / `60`                             |
|  [06]   | `keep-going` / `keep-outputs`                    | `true` / `true`                           |
|  [07]   | `show-trace` / `log-lines`                       | `true` / `100`                            |
|  [08]   | `use-xdg-base-directories`                       | `true`                                    |
|  [09]   | `warn-dirty` / `accept-flake-config`             | `false` / `true`                          |
|  [10]   | `lint-url-literals` / `lint-short-path-literals` | `"warn"` / `"warn"`                       |

Boot mount, private binary cache, and scheduled maintenance:

- Boot daemon `org.nixos.darwin-store` runs `/usr/local/libexec/nix-store-mount` (synced on `preActivation`) to mount `/nix` via System Keychain
- Substituters resolve in order: `cache.nixos.org`, `nix-cache.parametric-arsenal.cloud` (`niks3` v1.19.0 + Cloudflare R2), and `nix-community`
- Local cache reads authenticate through `netrc-file = ~/.local/state/op/nix-netrc` (mode `0600`, written by `secrets-refresh`, outside `/nix/store`)
- `.github/workflows/build-cache.yml` runs on `macos-26` (pushes to `main`, Monday 06:00 UTC, manual dispatch) to build and push `packages` via OIDC
- CI runs flake checks then builds `packages.aarch64-darwin` in staged dependency order, authenticating to `niks3` with `Mic92/niks3-action@v1`
- Root daemon `dev.bsamiee.nix-maintenance` runs daily at 03:15 (`nh clean all --keep 3 --keep-since 3d` and Sunday `nix store optimise`)
- User agent `dev.bsamiee.workstation-maintenance` prunes `eval-cache-v6` databases older than 14 days and runs `secrets-refresh` daily at 04:30

## [03]-[PACKAGES_AND_OVERLAYS]

Local packages belong to scoped attribute set `pkgs.local` (`lib.makeScope prev.newScope` in `overlays/releases.nix`) under canonical upstream names, leaving nixpkgs packages substitutable from `cache.nixos.org`:

- `packages/` holds source-built and patched derivations auto-imported into `pkgs.local`, exposed as `packages.<system>.<name>`
- Source packages update via `nix-update` (`nix run .#update-pins -- --packages`) and include Rust `zellij-statusbar` (`wasm32-wasip1`)
- Patched overrides cover `atuin`, `ffmpeg-full`, `gdal`, `lldb`, `mise`, `zellij`, `zsh-you-should-use`, and media/font libraries
- `overlays/releases.nix` builds prebuilt binaries, fonts, and `/opt` runtimes (`energyplus`, `openstudio`, `bottom` nightly, `duckdb`, `oxfmt`, `uv`)
- `overlays/generated.json` stores `nvfetcher` pins updated by `nix run .#update-pins -- --nvfetcher` and formatted with `oxfmt`
- `overlays/manifest.nix` pins extensions (`uv-tools`, `npm-tools`, `dotnet-tools`, `models`, `duckdb-extensions`, `zellij-plugins`, `debugpy`)
- Home Manager installs missing or changed extension rows using hash or entrypoint fast paths and removes unlisted entries

## [04]-[DEPLOY_AND_HOMEBREW]

`redeploy` (`home/cli/redeploy.nix`) wraps `nh 4.5.2` (`nh darwin`) with passwordless sudo elevation (`NH_ELEVATION_STRATEGY = "passwordless"`):

| [INDEX] | [COMMAND]                   | [ACTION]                                                                  |
| :-----: | :-------------------------- | :------------------------------------------------------------------------ |
|  [01]   | `redeploy build [nh args]`  | Builds host toplevel and prints `dix` diff against active generation      |
|  [02]   | `redeploy switch [nh args]` | Builds and activates host configuration without running Homebrew upgrades |
|  [03]   | `redeploy switch --upgrade` | Activates host configuration, then runs `redeploy upgrade`                |
|  [04]   | `redeploy repl [nh args]`   | Opens `nh darwin repl` against host configuration                         |
|  [05]   | `redeploy upgrade`          | Updates Homebrew, upgrades Brewfile casks, prunes caches, restarts apps   |

Homebrew, app bundles, and Spotlight reconciliation:

- `darwin/homebrew.nix` mounts tap `local/casks` at `/etc/homebrew/tap` (`darwin/Casks/`: `blender@daily`, `f3d-app`, `mrv2`, `voicebox`)
- Activation sets `onActivation.upgrade = false` and `cleanup = "uninstall"`; agent `dev.bsamiee.brew-update` runs `brew update --quiet` hourly
- Greedy upgrades cover `wezterm@nightly`, `orcaslicer@nightly`, and `local/casks/blender@daily`
- `redeploy upgrade` compares running app `CDHash` values against disk bundles, restarting stale apps and notifying for the active terminal host
- `home/macos/applications.nix` declares bundle IDs, bundled CLI wrappers (Tailscale, slicers, Adobe, Rasad, Rhino MCP, Unreal), and handlers
- `default-applications` reconciles extensions and URL schemes via `pkgs.local.utiluti` behind a stamp gate
- `home/macos/app-store.nix` installs absent Mac App Store apps (`mas` with 60-minute timeout) and selects Xcode developer directory
- `darwin/spotlight.nix` reconciles Spotlight Privacy exclusions in background daemon `dev.bsamiee.spotlight-exclusions` every 6 hours

## [05]-[ENVIRONMENT_SECRETS_AND_SSH]

System environment, secrets caching, SSH, and background services:

- `darwin/environment.nix` exports one `PATH` vector and shared environment to nix-darwin, `/etc/paths`, `launchctl`, `zsh`, and `dev.bsamiee.gui-env`
- `home/cli/1password.nix` writes mode-`0600` `session.sh` and `nix-netrc` under `~/.local/state/op/` via `secrets-refresh` using `service-account`
- Activation skips `op run` when `session.sh.manifest` matches `manifestHash`; interactive `zsh` reloads `session.sh` via `zstat` on prompt
- Doppler reads `~/.doppler` symlinked to `~/.config/doppler`; `.config/mise.toml` binds `parametric-forge/dev_machine`
- Rasm `infra/repository-stack.ts` manages GitHub repository settings and the Doppler project
- `darwin/security.nix` and `home/cli/ssh.nix` configure 1Password SSH agent, `/etc/ssh/ssh_config.d/000-client.conf`, and tailnet-only Remote Login
- `darwin/security.nix` enables `DevToolsSecurity`, Adobe UXP/Beta developer markers, `GKAutoRearm = false`, and unified-log private-data profile
- Background jobs use `dev.bsamiee.<name>` labels (except `org.nixos.darwin-store`), with `newsyslog` rotation derived from `StandardOutPath`
- Managed agents: `menu-record`, `gui-env`, `atuin-daemon` (`programs.atuin.daemon`), and `otel-desktop-viewer` (OTLP `:4317`/`:4318`, CLI `:4319`)

## [06]-[SHELL_AND_TERMINAL]

Shell, toolchain delegation, visual tokens, and terminal multiplexer:

- Login shell is `/run/current-system/sw/bin/zsh` (`pkgs.zsh`) with build-time `.zwc` wordcode compilation (`zshCompiled`)
- Interactive shell combines `fzf-tab`, `carapace`, `starship`, `zoxide`, and `atuin` (`pty-proxy`, sync to `atuin.parametric-arsenal.cloud`)
- Global `mise` (`activate_aggressive = true`) holds settings only; each project `mise.toml` owns project language toolchains
- `home/profile/theme.nix` owns the `dracula` palette and build-time `bat` syntax cache shared with `delta`
- `home/profile/fonts.nix` configures `Geist Mono`, `Geist`, `Symbols Nerd Font Mono`, `Scheherazade New`, `Noto Naskh Arabic`, and `Noto Sans Arabic`
- `home/terminal/chords.nix` projects non-colliding modifier layers into Karabiner-Elements, WezTerm (`wezterm@nightly`, WebGPU), and Zellij
- Zellij runs `zellij-statusbar` (`wasm32-wasip1`) and `zellij-agent-resume` for Claude Code, Codex `--no-daemon`, and Antigravity
- Private `tmux -L <name>` clears `ZELLIJ*` variables for headless TUI automation

## [07]-[QUALITY_AND_MAINTENANCE]

`treefmt-nix` (`flake/formatting.nix`) runs `nixfmt`, `deadnix`, `statix`, `nixf-diagnose`, `rustfmt`, `tombi`, `shellcheck`, `shfmt`, `stylua`, and `oxfmt`. Verification and update commands run from repository root:

| [INDEX] | [TASK]          | [COMMAND]                      | [SCOPE]                                                                              |
| :-----: | :-------------- | :----------------------------- | :----------------------------------------------------------------------------------- |
|  [01]   | Format and lint | `nix fmt -- --ci`              | All `treefmt-nix` formatters and linters with zero excluded files                    |
|  [02]   | Flake checks    | `nix flake check`              | `treefmt`, `darwin-eval`, `statix check`, `nixf-tidy`, `actionlint` (`shellcheck`)   |
|  [03]   | Local casks     | `brew style darwin/Casks/*.rb` | RuboCop style check on tap `local/casks`                                             |
|  [04]   | Update pins     | `nix run .#update-pins`        | `nix-update` over `packages/` and `nvfetcher` with `oxfmt` over `generated.json`     |
|  [05]   | Update inputs   | `nix flake update`             | Updates `flake.lock` inputs (`nixpkgs`, `nix-darwin`, `home-manager`, `flake-parts`) |
|  [06]   | Deploy machine  | `redeploy switch --upgrade`    | Rebuilds and activates configuration, then upgrades Brewfile casks                   |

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

5. Read encrypted `Nix Store` APFS volume UUID and update `nixStoreMount` in `darwin/nix.nix` for `org.nixos.darwin-store` boot mounting:

```bash
diskutil info -plist /nix | plutil -extract VolumeUUID raw -
```

6. Grant Terminal Full Disk Access in System Settings -> Privacy & Security (`universalaccess` writes fail without it)

Move grant to WezTerm after first switch and verify `head -c 15 ~/Library/Messages/chat.db` prints `SQLite format 3`.

7. Move installer `/etc` collisions aside (`*.before-nix-darwin` for `nix/nix.conf`, `zshrc`, `zprofile`, `bashrc`), then run first switch:

```bash
sudo nix --extra-experimental-features 'nix-command flakes pipe-operators' run nix-darwin/master#darwin-rebuild -- switch --flake ~/Developer/Parametric_Forge#macbook
```

Verify `redeploy build` exits 0 and `~/.local/state/op/nix-netrc` exists with mode `0600`.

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
