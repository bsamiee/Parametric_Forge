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

Define tool sets in `devEnvs.slices`, each also a `ci-<slice>` shell, and combine them with `devEnvs.shells`. A slice's `rust`, `python`, `node`, `java`, `dotnet`, `cpp` or `swift` attribute takes its toolchain from `rust-toolchain.toml`, `.python-version` or the `pyproject.toml` `requires-python`, the major in `package.json` (`devEngines`, `engines`, `packageManager`), `global.json`, and `CMakePresets.json`, `vcpkg.json` and `Package.swift`. Within a shell, slices merge per language: lists join and switches such as `python.sync` and `cpp.vcpkg` turn on when any slice sets them. Variable strings expand `@root@` to the project root and `@cache@` to the user cache directory. A variable is a string, `null`, or `{ command = …; }`, whose output in the checkout root sets it and whose empty output leaves it unset. `devEnvs.routes` gives a folder, and the folders its uv workspace members name, a shell other than `default`. A project `hk.pkl` adds hk to every shell and narrows `nix fmt` to Nix files, and an `sgconfig.yml` builds its custom-language grammars for shells holding ast-grep. A shell holding emscripten sets `EM_CACHE` to `.cache/.build/emscripten/<store basename>`, and its setup step deletes the caches of replaced releases. A slice's `UV_CACHE_DIR` names a folder holding one uv cache per build ABI: each shell takes the child its interpreter and wheel build variables key, and its `uv-cache` setup step removes, through `uv cache clean`, every child no shell of the flake keys. Entering the default shell links its executables at `.cache/editor-tools/bin`, each running through `flakenv exec` in that shell's environment. Each shell's `versions` maps its executables to their releases for runners outside Nix. `flakeModules.default` supplies the supported systems, Forge's package set, the environment builder and the formatter. Projects can override `systems`, `perSystem._module.args.pkgs` or `perSystem.formatter`. Import `flakeModules.envs` for environments alone or `overlays.default` for packages and wrappers. [Environment module](modules/dev/envs/shells.nix) · [Toolchains](modules/dev/envs/_toolchains.nix) · [Tools](modules/dev/envs/_tools.nix) · [Flake exports](modules/repo/exports.nix)

Run `nix develop .#<shell>` to enter a shell or add `--command <command>` for one command. For a project with setup steps, run `dev-setup <step>…` in that shell or `nix run .#<shell>-setup -- <step>…` from outside it. Omit the steps to run them all. Shells and agents under the development folder enter their folder's environment without waiting on Nix: `flakenv` serves the captured environment, refreshes a stale one in the background, and builds a missing one there while the shell goes on with its own tools. `flakenv exec -- <command>` waits for a missing environment, `flakenv reload` captures it again, and `flakenv status` shows its state. Each capture keeps only the active profile generation rooted through `nix profile wipe-history`, and an environment unused for 14 days goes at `redeploy clean`. [CLI source](packages/flakenv/main.rs)

## [02]-[HOSTS]

| [INDEX] | [HOST]                                 | [ROLE]                    | [ENTRY_POINT]                  |
| :-----: | :------------------------------------- | :------------------------ | :----------------------------- |
|  [01]   | [`macbook`](modules/hosts/macbook.nix) | Apple Silicon workstation | `darwinConfigurations.macbook` |
|  [02]   | [`derby`](modules/hosts/derby.nix)     | Services, CI, builds, T3  | `nixosConfigurations.derby`    |
|  [03]   | [`lucky`](modules/hosts/lucky.nix)     | Remote agent sessions     | `nixosConfigurations.lucky`    |

The [development profile](modules/dev/packages.nix) supplies GitHub CLI, Zellij and Herdr Core on the Mac and the agent hosts. The servers also get Codex, Claude Code and Antigravity from Nix. Lucky can send x86_64 Linux builds to Derby. Derby publishes builds to the private cache.

### [02.1]-[REMOTE_AGENT_HOSTS]

Declare the `server` and `agent-host` roles and enroll the machine under its Forge name in Tailscale. [OpenSSH](modules/system/ssh.nix) connects each short name to the regular user over the tailnet with the calling machine's own key. The `-direct` alias reaches root at the public address.

- Run a command with `ssh lucky <command>` or copy files with `rsync` using the same alias.
- Attach to a terminal with `ssh -t lucky zellij attach --create main`. The WezTerm command palette offers the same connection. Within Zellij, open `zellij action new-tab --layout peers` and press Enter in the pane for the host.
- For a background terminal, run `hc machine add lucky` once on the calling host after both machines have the profile. Use `hc run --bg --on lucky --cwd <remote-directory> <command>`. [Herdr machines](https://github.com/herdrdev/herdr-core/blob/main/docs/machines.md)

Reopen the same Zellij session after an SSH disconnect to resume remote shells and running commands. Rebooting the server ends those processes. Zellij may offer its saved layout afterward. T3 threads stay in their own host's T3 state. [Zellij attach](https://zellij.dev/documentation/commands.html#attach-session-name)

New T3 threads default to a worktree under `.worktrees/t3` in the host's development root, within the project environment boundary. The agent role supplies Git LFS, `flakenv` and a Git identity scoped to this root. Use `nix develop -c <command>` when the shell has no activation hook. Private remote access is separate from a model login.

### [02.2]-[T3]

The [T3 service](modules/dev/t3/service.nix) runs in the user session on each host. T3 installs and updates its own runtime. The Mac desktop connects to the background service, so quit the desktop before switching an existing local environment to this setup. After activation, restart an existing service with `t3 service restart` to pick up its port and Tailscale Serve settings.

Run `t3-enroll <verified-email>` on each host to enroll it in T3 Connect, publish the environment and add the Studio project with its tracked repositories. On the Mac, run `t3-pair macbook`, `t3-pair derby` or `t3-pair lucky` to open that environment in the desktop app. The [link service](modules/dev/t3/links.nix) renews links between servers and the Mac. [Remote access](https://t3.codes/docs/remote-access)

Home Manager merges [provider instances and thread defaults](modules/dev/t3/t3.nix) into T3 settings on each switch. Change declared settings there. Sign in to each instance that needs it under Settings → Providers. On the servers, the primary Codex account and the info Claude account share their respective terminal homes. Other Codex and Claude accounts use separate homes under `~/.codex-t3` and `~/.claude-t3`. Supply `~/.codex/AGENTS.md` privately on each server for the Claude and Gemini instruction links.

Keep Xcode and the iOS runtime on the Mac and stay signed in to its desktop. Open Device in a Mac thread or select the Mac source from a remote thread. Give the Simulator a development URL it can reach. Use distinct simulators for parallel sessions. [T3 devices](https://t3.codes/docs/devices) · [Host options](modules/hosts/hosts.nix)

### [02.3]-[GOOGLE_AND_COLAB]

Run `google` to list accounts and services. Use the same name for the gcloud configuration, gog alias and NotebookLM profile. Set the email and project in gcloud before running `google <account> login`. Include a desktop OAuth client file with `google <account> login CLIENT.json` for Drive. [Account selection](modules/cli/google/accounts.py)

Sign in on one host. `google <account> login` stores that host's Google, rclone, Antigravity and T3 Antigravity profile sign-in files in the vault, as `secrets-refresh --publish` does on its own, and `secrets-refresh` on every other host writes the files it lacks. [Secret refresh](modules/system/secrets.nix)

- Run `google <account> notebooklm list` for notebooks or `google <account> open colab` for the browser. The latter opens the Drive copy when `$XDG_STATE_HOME/colab/notebook` holds its file ID.
- Run `google <account> gemini-api <arguments>` to select the payer at the [model gateway](modules/services/model-gateway.nix).
- Run `google <account> colab usage --json` for available compute units and assignments.

Select a Colab account in T3 or run `google <account> pi-colab` in a project terminal. Plain `pi-colab` looks for a funded account with a matching runtime first, then favors idle accounts and higher balances. The [notebook](modules/cli/google/Colab_Private_LLM.ipynb) defines each model and its supported GPUs. Pi runs tools on the project host and sends model requests through SSH.

**Save any open notebook work first.** The [launcher](modules/cli/google/colab.py) can reuse a matching runtime from the Colab site and request its release when Pi finishes. Setup and idle time consume units. Check Manage sessions in Colab if the connection ends unexpectedly.

### [02.4]-[INVENTORY]

Run `nix eval --json .#lib.inventory` for host identities and service addresses. Use `nix eval --json .#lib.nixosInventory` for the NixOS service and storage configuration. Derby serves Atuin, Nx Cache and the [model gateway](modules/services/model-gateway.nix) and runs the Unreal GitHub Actions runner. Bifrost holds the provider keys. Clients reach its Anthropic, OpenAI and Gemini routes over the tailnet. The binary cache is an `s3://` store on Cloudflare R2. [Inventory](modules/repo/inventory.nix) · [Endpoints and substituters](modules/system/network.nix)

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

Open a new shell and run `secrets-refresh --reauth` to initialize the managed credentials. [Secret refresh](modules/system/secrets.nix)

## [04]-[HOST_OPERATIONS]

Use `redeploy <command> --help` for options on the managed host. [Command definitions](modules/system/redeploy.nix)

| [INDEX] | [COMMAND]                   | [PURPOSE]                                    |
| :-----: | :-------------------------- | :------------------------------------------- |
|  [01]   | `redeploy build`            | Build the local host configuration           |
|  [02]   | `redeploy switch`           | Build and activate the local host            |
|  [03]   | `redeploy switch --upgrade` | Activate macOS and then update Homebrew apps |
|  [04]   | `redeploy upgrade`          | Update Homebrew apps on macOS                |
|  [05]   | `redeploy clean --dry`      | Preview store, generation, and cache cleanup |
|  [06]   | `redeploy clean`            | Apply the cleanup                            |
|  [07]   | `redeploy deploy HOST`      | Build and activate a remote host             |
|  [08]   | `redeploy health`           | Check every host and the binary cache        |
|  [09]   | `redeploy repl`             | Inspect the local host configuration         |

Each run writes its logs to `$XDG_STATE_HOME/redeploy/log/<run>/` for 14 days, and `$XDG_STATE_HOME/redeploy/latest` names the newest run. A host's summary line shows its last phase and the seconds of each phase, and a failed host adds `candidate active`, `previous <system> active`, `running <system>` or `host unreachable`. A failed host returns to the system it ran, restarting into that system's kernel if the candidate's kernel had booted. A built system that fails activation stays rooted until the next verified switch or `redeploy clean`. A failed build roots its derivations and finished outputs at the candidate until the next verified switch or `redeploy clean`. Each run roots its source and derivations under `<run>/roots` until it exits.

Successful switches release the candidate root and leave profile generations intact. The NixOS boot menu and `nh` cleanup use `local.nix.keepGenerations`, which defaults to two. Each host with Home Manager runs `redeploy clean` daily, which retires older generations, removes idle tool caches and collects the store. Use `redeploy clean --dry` to preview it. [Deploy command](modules/system/redeploy.nix) · [VPS installer](modules/hosts/install.nix)

## [05]-[CONTRIBUTING]

See [CLAUDE.md](CLAUDE.md) for module ownership, package updates and repository commands.
