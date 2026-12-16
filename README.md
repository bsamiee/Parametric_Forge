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

Define tool sets in `devEnvs.slices`, each also a `ci-<slice>` shell, and combine them with `devEnvs.shells`. A slice's `rust`, `python`, `node`, `java`, `dotnet`, `cpp` or `swift` attribute takes its toolchain from `rust-toolchain.toml`, `.python-version` or the `pyproject.toml` `requires-python`, the major in `package.json` (`devEngines`, `engines`, `packageManager`), `global.json`, and `CMakePresets.json`, `vcpkg.json` and `Package.swift`. Within a shell, slices merge per language: lists join and switches such as `python.sync` and `cpp.vcpkg` turn on when any slice sets them. Variable strings expand `@root@` to the project root and `@cache@` to the user cache directory. A variable is a string, `null`, or `{ command = …; }`, whose output in the checkout root sets it and whose empty output leaves it unset. `devEnvs.routes` gives a folder, and the folders its uv workspace members name, a shell other than `default`. A project `hk.pkl` adds hk, pkl and the hook install to every shell and narrows `nix fmt` to Nix files, and an `sgconfig.yml` builds its custom-language grammars for shells holding ast-grep. A shell holding emscripten sets `EM_CACHE` to `.cache/emscripten/<store basename>`, and its setup step deletes the caches of replaced releases. A slice's `UV_CACHE_DIR` names a folder holding one uv cache per build ABI: each shell takes the child its interpreter and wheel build variables key, and its `uv-cache` setup step removes, through `uv cache clean`, every child no shell of the flake keys. Entering the default shell links its executables, wrapped in the shell environment, at `.cache/editor-tools/bin`. Each shell's `versions` maps its executables to their releases for runners outside Nix. `flakeModules.default` supplies the supported systems, Forge's package set, the environment builder and the formatter. Projects can override `systems`, `perSystem._module.args.pkgs` or `perSystem.formatter`. Import `flakeModules.envs` for environments alone or `overlays.default` for packages and wrappers. [Environment module](modules/dev/envs/shells.nix) · [Toolchains](modules/dev/envs/_toolchains.nix) · [Tools](modules/dev/envs/_tools.nix) · [Flake exports](modules/repo/exports.nix)

Run `nix develop .#<shell>` to enter a shell or add `--command <command>` for one command. For a project with setup steps, run `dev-setup <step>…` in that shell or `nix run .#<shell>-setup -- <step>…` from outside it. Omit the steps to run them all. Shells and agents under the development folder enter their folder's environment without waiting on Nix: `flakenv` serves the captured environment, refreshes a stale one in the background, and builds a missing one there while the shell goes on with its own tools. `flakenv exec -- <command>` waits for a missing environment, `flakenv reload` captures it again, and `flakenv status` shows its state. Each capture keeps only the active profile generation rooted, and an environment unused for 14 days goes at `redeploy clean`. [CLI source](packages/flakenv/main.rs)

## [02]-[HOSTS]

| [INDEX] | [HOST]                                 | [ROLE]                    | [ENTRY_POINT]                  |
| :-----: | :------------------------------------- | :------------------------ | :----------------------------- |
|  [01]   | [`macbook`](modules/hosts/macbook.nix) | Apple Silicon workstation | `darwinConfigurations.macbook` |
|  [02]   | [`sandbox`](modules/hosts/sandbox.nix) | Disposable Linux guest    | `nix run .#vm-sandbox`         |
|  [03]   | [`derby`](modules/hosts/derby.nix)     | Services, CI, builds, T3  | `nixosConfigurations.derby`    |
|  [04]   | [`lucky`](modules/hosts/lucky.nix)     | Remote agent sessions     | `nixosConfigurations.lucky`    |

Agent hosts use the [server profile](modules/dev/packages.nix) with native Codex, Claude Code and Antigravity providers, GitHub CLI and Zellij. Provider sign-ins and project files belong to the remote user. Nix reads binary caches and can send work to other hosts that declare builder capacity. Lucky can send x86_64 Linux builds to Derby. Derby publishes builds to the private cache.

### [02.1]-[REMOTE_AGENT_HOSTS]

Declare the host with the `server` and `agent-host` roles and enroll it under its Forge name in Tailscale. Forge generates an [OpenSSH alias](modules/system/ssh.nix) for the regular user at the host's MagicDNS address. The agent host alias disables SSH agent forwarding. The host's `-direct` alias remains its public root rescue route.

Routes by task:
- T3 environment -> Settings → Environments → Add environment → SSH, then the short alias (`lucky` or `derby`), and T3 reuses the host's server
- Phone access -> `t3 pair --tailscale` on the host prints a pairing code for its Serve route, which T3's user service keeps up without the desktop
- Remote terminal on the Mac -> Zellij on an agent host in the WezTerm command palette (⇧⌘P), attached over OpenSSH to the server's `main` session
- Machines from Zellij -> `zellij action new-tab --layout peers`, Enter in a suspended pane, agent hosts attaching to their `main` session
- Another terminal -> `ssh -t lucky zellij attach --create main`, after `ssh lucky zellij list-sessions` lists the sessions
- One command, a file copy, or a shell -> plain `lucky` alias, as Forge requests a remote terminal on the Zellij routes alone

Reopen the same Zellij session after an SSH disconnect to resume remote shells and running commands. Rebooting the server ends those processes. Zellij may offer its saved layout afterward. T3 threads stay in their own host's T3 state. [Zellij attach](https://zellij.dev/documentation/commands.html#attach-session-name)

New T3 threads default to a worktree under `.worktrees/t3` in the host's development root, within the project environment boundary. The agent role supplies Git LFS, `flakenv` and a Git identity scoped to this root. Use `nix develop -c <command>` when the shell has no activation hook. Private remote access is separate from a model login.

### [02.2]-[T3]

Keep Xcode and the iOS runtime on the Mac and stay signed in to its desktop. Open Device in a Mac thread, or select the Mac source in a Derby or Lucky thread. The project stays on its environment server. Give the Simulator a development URL it can reach. Use Browser for responsive layout checks. Separate SSH sessions can control the same device, so choose distinct simulators for parallel work. Simlock pools offer exclusive leases. [T3 devices](https://t3.codes/docs/devices)

Set `iosSimulator` on a Mac. Agent hosts take the only such Mac, and `iosSimulatorSsh` names one for any other client or where several exist. Forge seeds device support and the SSH source once and preserves edits and deletions. T3 runs commands as the Mac SSH user and manages its own device helpers. Use Settings → Devices → Test connection on each client and review Agents can use devices separately. [Host options](modules/hosts/hosts.nix)

Use Usage → Limits for provider windows across connected environments. Run `t3-usage --fleet --colab` for host readiness, load, provider windows and the current host’s Colab balances. For a new task, run `t3-usage --fleet place --instance <id> --model <slug> --authorized-host <host>` and repeat `--authorized-host` for each eligible machine. The command recommends a host and keeps the selected account. Existing threads stay where they started. [T3 usage](https://t3.codes/docs/usage)

Add `--start <checkout>` and supply the message on standard input to let T3 start one thread on the selected host. It uses that checkout under the host’s development root. Add `--worktree <revision>` to request a separate worktree. If a connection drops, check the chosen environment for the thread before resubmitting.

`local.t3.usagePort` enables the fleet service on one agent host. Read `/v1/snapshot` on its loopback port over SSH. Forge seeds `/v1/limits` once as the Fleet HTTP source under Settings → Providers → Usage providers on that host. Fleet and a provider’s own view can describe the same allowance. This report contains measured windows only. Colab compute units remain in the snapshot. The service never handles model requests or shares provider logins.

T3 installs and updates its own server and desktop app, and one [module](modules/dev/t3.nix) derives every other T3 value from a host's class, user, roles and port ledger. Activation gives an agent host with no T3 user service one, through T3's nightly installer and `t3 service install` in the user's systemd manager. A drop-in for `t3code.service` sets T3's listening port, turns telemetry off and has T3 publish its own Tailscale Serve route on the first of ports 443, 8443 and 10000 that no listener claims on every address. Deploys never restart the service, and T3 reads the drop-in at its next start, after a nightly update or `t3 service restart`. On the Mac, the session environment turns telemetry off, and the desktop app keeps its server on loopback and publishes the same route once reopened.

`t3-reconcile` runs on deploy, at login, before the agent host starts T3, and when a provider cache or Codex migration marker changes. It preserves settings that already match the declaration.
- Provider instances and settings -> added once to `~/.t3/userdata/settings.json`, so one deleted in T3 stays deleted
- Instance identity -> Forge restores declared drivers, provider paths and each Pi instance’s Colab slot. When an account moves to the terminal home, Forge drops only its former managed path and leaves a custom path in place
- Models -> Claude instances show their newest Fable and Opus, Codex instances their newest Astra and Sol, and managed Pi instances the model declared for Colab
- Default model -> follows the selected family or the configured Colab model once the selected instance offers it
- Agent host instructions -> Supply `~/.codex/AGENTS.md` privately. Forge links it to missing `~/.claude/CLAUDE.md` and `~/.gemini/AGENTS.md` as the operator
- Claude accounts -> Forge links missing `CLAUDE.md`, `settings.json`, `skills`, `agents`, `commands` and `plugins` from `~/.claude` into `~/.claude-t3/<account>`. Existing files, directories and links stay in place. Lucky and Derby use the terminal’s Claude home for the info account
- Codex accounts -> Each Mac instance keeps its sign-in in `~/.codex-t3/<account>`. Lucky and Derby use the terminal’s Codex home for the personal account
- Environment ID -> written from [host identities](modules/hosts/identities.json) where absent, so a reinstalled host keeps its saved environments
- Mac desktop route -> `desktop-settings.json` returns to loopback exposure and Tailscale Serve on port 443, read at the app's next start

Codex can finish its [policy migration](https://github.com/openai/codex/blob/rust-v0.177.3/codex-rs/execpolicy/src/sandbox_migration.rs) separately in two homes. [T3 refuses to replace a local file](https://github.com/pingdotgg/t3code/issues/5817) when linking shared entries. If both homes already hold identical regular `.sandbox_migration` files containing `v1` and a newline, Forge exchanges the managed shadow copy for a link. The original stays under `$XDG_STATE_HOME/t3-repair` (default `~/.local/state/t3-repair`). Missing or different markers stay untouched. Refresh only the affected instance if T3 already disabled it.

Sign in to each unauthenticated instance once per host under Settings → Providers in T3. Forge writes no credential, and each Claude account keeps its own sign-in and sessions. Read the reconcile log with `journalctl --user -u t3-reconcile` on an agent host or in `~/Library/Logs/launchd/t3-reconcile.log` on the Mac. [Remote access](https://t3.codes/docs/remote-access) · [T3 user service](https://t3.codes/docs/background-service) · [Reconcile program](modules/dev/t3-reconcile.jq)

### [02.3]-[GOOGLE_AND_COLAB]

Use `gslot open` to list browser destinations, `gslot open <service> <slot>` to select a supported account, and `gslot notebook <slot> list` to list notebooks. Run `gwscli` with its own Workspace sign-in.

Open Cloud inventory in `gslot chat` or run `gslot inventory [slot] --json` to list visible Cloud projects, billing links, enabled services, published APIs, deployments and API key metadata. Use `--traffic` for 30-day request counts. Cloud Monitoring can charge for reads. [Inventory](modules/cli/google/inventory.py)

Choose an account under This chat before sending. The conversation keeps its verified project and payer. Set default or `gslot use <slot>` sets the default for new chats and Gemini CLI calls for the calendar month.

Use Gemini jobs or `gslot route --help` to record dated balances, compare payers and reserve an estimate. Apply the reservation to a new chat or run `gslot api --job <job> <gemini-api arguments>`. Record gross cost and applied credits with `gslot route settle`. For late charges, `--used-on` records the Pacific usage date and `--posted-at` records when charges appeared. Reservations stay on the host. Google bills each project through its linked account. [Routing ledger](modules/cli/google/routing.py)

Select the `Colab · <slot>` Pi instance in T3. In a project terminal, use `gslot colab <slot> --pi` on the Mac or `GOOGLE_SLOT=<slot> pi-colab` on an agent host. Pi uses the selected slot’s Colab credentials and needs a positive compute-unit balance. Pi runs tools on the selected host and sends prompts, images and tool results to llama.cpp over SSH.

Forge packages the notebook’s serving cell for Pi and requests G4 first. H100 follows confirmed G4 unavailability or release of a G4 that fails hardware preflight. The cell picks the highest-fidelity quantization that fits and serves abliterated DeepSeek V4.1 Flash 1214 with vision and its full 1,048,576-token context. Prompts, images, reasoning and replies share the window.

Colab meters setup and idle time. Pi keeps the GPU through tool calls and requests release on cancellation, session close, a provider switch or 15 idle minutes. If release is uncertain, inspect assignments with `GOOGLE_SLOT=<slot> colab sessions`. Request release of the identified assignment with `GOOGLE_SLOT=<slot> colab stop -s <session-or-endpoint>`. [Launcher](modules/cli/google/colab.py)

`gslot colab [slot]` opens Colab in the browser and loads the Drive notebook if `$XDG_STATE_HOME/colab/notebook` holds its file ID. The Drive copy has its own revision, runtime and chat history. Save results, interrupt the cell and confirm release under Manage sessions. [Notebook source](modules/cli/google/Colab_Private_LLM.ipynb)

### [02.4]-[GUEST_SANDBOX_AND_INVENTORY]

Run `VZVM_WORKSPACE="$PWD" nix run .#vm-sandbox` and connect with `ssh sandbox`. The alias uses the [guest’s forwarded port](modules/hosts/sandbox.nix). The guest mounts the project read-only at `/workspace` on first access. Its writable filesystem lasts for the session. The [VZ runner](modules/system/vm.nix) keeps the store image under `$XDG_STATE_HOME/vzvm/sandbox` unless you set `VZVM_STATE_DIR`.

Run `nix eval --json .#lib.inventory` for host identities and service addresses. Use `nix eval --json .#lib.nixosInventory` for the NixOS service and storage configuration. Derby serves Atuin and Nx Cache and runs the Unreal GitHub Actions runner. The binary cache is an `s3://` store on Cloudflare R2. [Inventory](modules/repo/inventory.nix) · [Endpoints and substituters](modules/system/network.nix)

## [03]-[MAC_BOOTSTRAP]

1. Enable FileVault and install [upstream Nix for macOS](https://nix.dev/manual/nix/latest/installation/installing-binary#macos-installation)
2. Enable `nix-command`, `flakes`, and `pipe-operators` in the Nix configuration and open a new shell
3. Install Xcode Command Line Tools with `xcode-select --install` and install Homebrew
4. Sign in to 1Password and enable its CLI integration and SSH agent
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

Use [CLAUDE.md](CLAUDE.md) for module ownership, focused checks, formatting, and cross-system verification.
