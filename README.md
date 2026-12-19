# [PARAMETRIC_FORGE]

Nix platform for macOS and NixOS hosts, reusable packages, and project development environments.

## [01]-[PROJECT_ENVIRONMENTS]

Project flakes import the platform's flake module and name their shells. Run `nix flake lock` after writing it.

```nix
{
  inputs = {
    platform.url = "github:bsamiee/Parametric_Forge";
    nixpkgs.follows = "platform/nixpkgs";
    flake-parts.follows = "platform/flake-parts";
  };
  outputs =
    inputs:
    inputs.flake-parts.lib.mkFlake { inherit inputs; } {
      imports = [ inputs.platform.flakeModules.default ];
      perSystem.devEnvs = {
        slices.default.rust = { };
        shells.default = [ "default" ];
      };
    };
}
```

Define tool sets in `devEnvs.slices`, each also a `ci-<slice>` shell, and combine them with `devEnvs.shells`. A slice's `rust`, `python`, `node`, `java`, `dotnet`, `cpp` or `swift` attribute takes its toolchain from `rust-toolchain.toml`, `.python-version` or the `pyproject.toml` `requires-python`, the major in `package.json` (`devEngines`, `engines`, `packageManager`), `global.json`, and `CMakePresets.json`, `vcpkg.json` and `Package.swift`. Within a shell, slices merge per language: lists join and switches such as `python.sync` and `cpp.vcpkg` turn on when any slice sets them. Variable strings expand `@root@` to the project root and `@cache@` to the user cache directory. A variable is a string, `null`, or `{ command = …; }`, whose output in the checkout root sets it and whose empty output leaves it unset. `devEnvs.routes` gives a folder, and the folders its uv workspace members name, a shell other than `default`. A project `hk.pkl` adds hk to every shell and narrows `nix fmt` to Nix files, and an `sgconfig.yml` builds its custom-language grammars for shells holding ast-grep. A shell holding emscripten sets `EM_CACHE` to `.cache/.build/emscripten/<store basename>`, and entering the shell deletes the caches of replaced releases. A slice's `UV_CACHE_DIR` names a folder holding one uv cache per build ABI: each shell takes the child its wheel build variables key, as uv keys wheels by interpreter and platform itself, and entering a shell removes, through `uv cache clean`, every child no shell of the flake keys, which under `@cache@` every flake shares, so there a child goes only once no shell has entered with it for 30 days. Entering the default shell links its executables at `.cache/editor-tools/bin`, each running through `flakenv exec` in that shell's environment. Each shell's `versions` maps its executables to their releases for runners outside Nix. `flakeModules.default` supplies the supported systems, Forge's package set, the environment builder and the formatter. Projects can override `systems`, `perSystem._module.args.pkgs` or `perSystem.formatter`. Import `flakeModules.envs` for environments alone or `overlays.default` for packages and wrappers. [Environment module](modules/dev/envs/shells.nix) · [Toolchains](modules/dev/envs/_toolchains.nix) · [Tools](modules/dev/envs/_tools.nix) · [Flake exports](modules/repo/exports.nix)

Run `nix develop .#<shell>` to enter a shell or add `--command <command>` for one command. For a project with setup steps, run `dev-setup <step>…` in that shell or `nix run .#<shell>-setup -- <step>…` from outside it. Omit the steps to run them all. Shells and agents under the development folder enter their folder's environment without waiting on Nix: `flakenv` serves the captured environment, refreshes a stale one in the background, and builds a missing one there while the shell goes on with its own tools. `flakenv exec -- <command>` waits for a missing environment, `flakenv reload` captures it again, and `flakenv status` shows its state. Each capture keeps only the active profile generation rooted through `nix profile wipe-history`, and an environment unused for 14 days goes at `redeploy clean`. [CLI source](packages/flakenv/main.rs)

## [02]-[HOSTS]

| [INDEX] | [HOST]                                 | [ROLE]                    | [ENTRY_POINT]                  |
| :-----: | :------------------------------------- | :------------------------ | :----------------------------- |
|  [01]   | [`macbook`](modules/hosts/macbook.nix) | Apple Silicon workstation | `darwinConfigurations.macbook` |
|  [02]   | [`derby`](modules/hosts/derby.nix)     | Services, CI, builds, T3  | `nixosConfigurations.derby`    |
|  [03]   | [`lucky`](modules/hosts/lucky.nix)     | Remote agent sessions     | `nixosConfigurations.lucky`    |

[Development hosts](modules/dev/packages.nix) get GitHub CLI and Zellij on the Mac and the agent hosts. The servers also get Codex, Claude Code and Antigravity from Nix. Lucky can send x86_64 Linux builds to Derby. Derby publishes builds to the private cache.

### [02.1]-[REMOTE_AGENT_HOSTS]

Declare the `server` and `agent-host` roles and enroll the machine under its Forge name in Tailscale. [OpenSSH](modules/system/ssh.nix) connects each short name to the regular user over the tailnet with the calling machine's own key. The `-direct` alias reaches root at the public address.

- Run a command with `ssh lucky <command>` or copy files with `rsync` using the same alias
- Attach with `ssh -t lucky zellij attach --create main` or the WezTerm command palette
- Run `zellij action new-tab --layout peers` and press Enter in the host pane

Reopen the same Zellij session after an SSH disconnect to resume remote shells and running commands. Rebooting the server ends those processes. Zellij may offer its saved layout afterward. T3 threads stay in their own host's T3 state. [Zellij attach](https://zellij.dev/documentation/commands.html#attach-session-name)

New T3 threads default to a worktree under `.worktrees/t3` in the host's development root, within the project environment boundary. The agent role supplies Git LFS, `flakenv` and a Git identity scoped to this root. Use `nix develop -c <command>` when the shell has no activation hook. Private remote access is separate from a model login.

### [02.2]-[T3]

Forge declares only the T3 Nightly app on the Mac. On each host, install the `t3` CLI with T3's installer, then run `t3 service install` and `t3 up`. NixOS keeps `/etc` read-only, so `t3 service protect` fails there, and the agent-host role in [nixos.nix](modules/system/nixos.nix) reserves memory for SSH, Tailscale and the login session in its place. T3 keeps its runtime, service, settings and updates in `~/.t3`. Its service environment `~/.t3/service.env` holds Tailscale Serve, telemetry and the 1Password service account token for T3's 1Password provider. Agents read the other secrets from the login shell. [Background service](https://t3.codes/docs/background-service)

Run `t3 connect --for <verified-email>` and `t3 connect publish` on each host. Use `t3 pair --tailscale` to add an environment or a route to an existing environment. Link hosts under Settings → Environments → Linked environments. [Remote access](https://t3.codes/docs/remote-access)

T3 owns its settings, provider instances and sign-ins in `~/.t3/userdata`, and Forge writes none of them. Change them in the app, where Settings applies a value to one environment or to every connected one. Claude runs as T3's one default instance on the terminal home `~/.claude`, so changing its account is a new sign-in there. Supply `~/.codex/AGENTS.md` privately on each server for the Claude and Gemini instruction links.

Keep Xcode and the iOS runtime on the Mac and stay signed in to its desktop. Open Device in a Mac thread or select the Mac source from a remote thread. Give the Simulator a development URL it can reach. Use distinct simulators for parallel sessions. [T3 devices](https://t3.codes/docs/devices) · [Host options](modules/hosts/hosts.nix)

### [02.3]-[GOOGLE_AND_COLAB]

Run `google` to list accounts and services. Use the same name for the gcloud configuration, gog alias and NotebookLM profile. Set the email and project in gcloud before running `google <account> login`. Include a desktop OAuth client file with `google <account> login CLIENT.json` for Drive. [Account selection](modules/cli/google/accounts.py)

Sign in on each host: Google, rclone, Antigravity and GAM refresh their own sign-in files, so no host copies another's. [Secrets](modules/system/secrets.nix)

- List notebooks with `google <account> notebooklm list`
- Run `google <account> open colab` to open the Drive copy identified by `$XDG_STATE_HOME/colab/notebook`
- Run `gemini-api` with credentials for the intended billing project. Keep the same project when resuming a job
- Run `google <account> colab usage --json` for available compute units and assignments

Select a Colab account in T3 or run `google <account> pi-colab` in a project terminal. Plain `pi-colab` looks for a funded account with a matching runtime first, then favors idle accounts and higher balances. The [notebook](modules/cli/google/Colab_Private_LLM.ipynb) defines each model and its supported GPUs. Pi runs tools on the project host and sends model requests through SSH.

Save any open notebook work first. The [launcher](modules/cli/google/colab.py) can reuse a matching runtime from the Colab site and request its release when Pi finishes. Setup and idle time consume units. Check Manage sessions in Colab if the connection ends unexpectedly.

### [02.4]-[INVENTORY]

Run `nix eval --json .#lib.inventory` for host identities and service addresses. Use `nix eval --json .#lib.nixosInventory` for the NixOS service and storage configuration. Derby serves Atuin and Nx Cache and runs the Unreal GitHub Actions runner. The binary cache is an `s3://` store on Cloudflare R2. [Inventory](modules/repo/inventory.nix) · [Endpoints and substituters](modules/system/network.nix)

## [03]-[MAC_BOOTSTRAP]

1. Enable FileVault and install [upstream Nix for macOS](https://nix.dev/manual/nix/latest/installation/installing-binary#macos-installation)
2. Enable `nix-command`, `flakes`, and `pipe-operators` in the Nix configuration and open a new shell
3. Install Xcode Command Line Tools with `xcode-select --install` and install Homebrew
4. Sign in to 1Password and enable its CLI integration
5. Check out Forge at the location declared by the [site user](modules/system/users.nix)
6. Set `local.nix.storeUuid` in the [Mac host](modules/hosts/macbook.nix) to the encrypted store volume UUID

Get the mounted store UUID with `diskutil info -plist /nix | plutil -extract VolumeUUID raw -`. From the repository root, activate the Mac using the locked nix-darwin input. [nix-darwin installation](https://github.com/nix-darwin/nix-darwin#step-2-installing-nix-darwin)

```sh
sudo nix run --inputs-from . nix-darwin#darwin-rebuild -- switch --flake .#macbook
```

Before that first switch, write the 1Password service account token where [opnix](https://github.com/brizzbuzz/opnix) reads it with `sudo nix run --inputs-from . opnix -- token set`, then open a new shell. Each switch renders the session secrets, Nix daemon credentials and SSH key from 1Password. Run the same command after a token rotation, then switch. [Secrets](modules/system/secrets.nix)

## [04]-[HOST_OPERATIONS]

Use `redeploy --help` to list commands and `redeploy switch <host> -- --help` for NH switch options. [Command definitions](modules/system/redeploy.nix)

| [INDEX] | [COMMAND]                   | [PURPOSE]                                    |
| :-----: | :-------------------------- | :------------------------------------------- |
|  [01]   | `redeploy switch`           | Switch this host and all declared servers    |
|  [02]   | `redeploy switch HOST...`   | Switch only the named hosts                  |
|  [03]   | `redeploy switch --upgrade` | Also upgrade every Mac app after activation  |
|  [04]   | `redeploy upgrade`          | Upgrade macOS apps and clean                 |
|  [05]   | `redeploy clean --dry`      | Preview generation and cache cleanup         |
|  [06]   | `redeploy clean`            | Apply cleanup                                |
|  [07]   | `redeploy build`            | Build this host without activating it        |
|  [08]   | `redeploy repl`             | Inspect local host configuration             |

`redeploy switch` builds and activates each selected host through `nh`. From the Mac it switches the Mac, Derby and Lucky. From a server it switches the servers. Independent switches run in parallel and report failures by host. Interactive confirmations run in sequence. To switch a specific revision, set `NH_FLAKE=git+file://<checkout>?rev=<sha>`.

Derby builds both x86-64 Linux systems in one store. Lucky substitutes cached paths before copying the rest. The Mac’s Linux VM builds ARM64 paths. Reboot a server with `ssh root@<host> reboot` to start a new kernel.

A Mac switch upgrades casks that Homebrew stops by signal alone and reopens changed apps in the background. Homebrew handles cleanup during package operations.

Successful switches retire inactive profile generations, expire `result` links, clean tool caches, collect unreferenced store paths, and hard-link identical files, with `min-free` left as the backstop for builds that would fill the disk. NixOS keeps one boot menu entry. Running systems and explicit garbage collector roots keep referenced store paths in use. To restore an earlier configuration, deploy its Git revision. [Deploy command](modules/system/redeploy.nix) · [VPS installer](modules/hosts/install.nix)

## [05]-[CONTRIBUTING]

See [CLAUDE.md](CLAUDE.md) for module ownership, package updates and repository commands.
