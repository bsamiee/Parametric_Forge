# [PARAMETRIC_FORGE]

Nix platform for macOS and NixOS hosts, reusable packages, and project development environments.

## [01]-[PROJECT_ENVIRONMENTS]

Project flakes import the platform's flake module. Run `nix flake lock` after writing the flake.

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
    };
}
```

Without further declarations, `default` holds the toolchain of each manifest at the project root. Entries of `perSystem.devEnvs` replace it, each a shell of that name:

| [INDEX] | [ATTRIBUTE] | [VALUE]                                                                                                                       |
| :-----: | :---------- | :---------------------------------------------------------------------------------------------------------------------------- |
|  [01]   | `<tool>`    | Toolchain from its manifest, options overriding it (`python.nativeLibs`)                                                      |
|  [02]   | `requires`  | Environments merged into this one, lists joined and switches on when one sets them                                            |
|  [03]   | `packages`  | Packages on `PATH`                                                                                                            |
|  [04]   | `libraries` | Libraries nix-ld loads into programs built for other Linux distributions                                                      |
|  [05]   | `variables` | Bash words expanded on entry (`$PRJ_ROOT`, `$XDG_CACHE_HOME`, `$(<command>)`)                                                 |
|  [06]   | `links`     | Bash words expanded on entry and linked in the checkout by path, none when empty                                              |
|  [07]   | `setup`     | `dev-setup` steps, each a command or `{ run, dir, needs, editor }` (`editor = true` omits the step from `dev-setup headless`) |
|  [08]   | `folders`   | Folders that enter this environment in place of `default`                                                                     |

Toolchains and the files deciding them:

| [INDEX] | [TOOL]   | [SOURCE]                                                                              |
| :-----: | :------- | :------------------------------------------------------------------------------------ |
|  [01]   | `cpp`    | `CMakePresets.json`, `vcpkg.json`, and the macOS deployment target of `Package.swift` |
|  [02]   | `dotnet` | `global.json`                                                                         |
|  [03]   | `java`   | Newest JDK, or `java.jdk`                                                             |
|  [04]   | `node`   | `devEngines`, `engines` and `packageManager` of `package.json`                        |
|  [05]   | `python` | `.python-version`, `requires-python` and `[tool.uv]` of `pyproject.toml`              |
|  [06]   | `rust`   | `rust-toolchain.toml`                                                                 |
|  [07]   | `swift`  | Pinned Swift snapshot, or `swift.toolchain`                                           |

- Variables with an empty value stay unset, and `null` removes one a required environment sets
- `python.project` and `rust.project` name a folder other than the root, which enters that environment with its uv workspace members
- Native Python builds keep uv's cache per build ABI, as uv keys wheels by interpreter and platform alone
- On Linux the host Python supplies the C++ runtime and zlib to binary wheels. For a standalone script outside a checkout, `uv run --no-project --with numpy python script.py` uses that interpreter. Project dependencies belong to the checkout’s own environment
- Shells with `libraries` set `NIX_LD` to their own loader and name those libraries ahead of a host's in `NIX_LD_LIBRARY_PATH`
- On macOS, Home Manager sets `PLAYWRIGHT_BROWSERS_PATH` to `$XDG_CACHE_HOME/ms-playwright`
- Linux shells that use Playwright downloads add `playwright-nix-ld` to `libraries` and use its `variables` to isolate the browsers it patches
- On macOS, Mermaid defaults to the packaged Playwright headless shell
- `editorTools` of a shell holds one link per executable for editors outside any shell. Projects link it where their editor settings look
- `versions` of a shell maps executables to releases for runners outside Nix
- `flakeModules.envs` supplies environments alone, `flakeModules.default` also systems, package set and formatter
- `overlays.default` holds packages and wrappers

Projects pin their compilers, SDKs, libraries and checkers. The host supplies `flakenv` and `sccache`. Each compiling shell selects its launchers at entry where `sccache` is on `PATH`. The `sccache` package strips Git roots from cache keys and preserves manifest paths a Rust crate reads with `env!`. Each compiling shell names Cargo's home, its Rust toolchain and the checkout root in `SCCACHE_BASEDIRS`, as Cargo's `trim-paths` writes each into every compile. Linux builders hold Cargo's home at `/usr/local/cargo`, a directory hosts declare and `dev-setup cargo-home` makes where none exists, as a crate reading `CARGO_MANIFEST_DIR` keys on that path and a compile's working directory resolves every link in it. Hosts run the server as a user service, and Linux hosts consult Derby on local misses. Run `redeploy pins` to compare project tools with the platform checkout and `nix flake update platform` in a project to advance its pin. [Environment module](modules/dev/envs/shells.nix) · [Toolchains](modules/dev/envs/_toolchains.nix) · [sccache](modules/dev/sccache.nix)

Run `nix develop .#<shell>` to enter a shell or add `--command <command>` for one command. `dev-setup <step>…` runs setup steps in a shell and `nix run .#setup` those of `default` from outside it, `nix run .#<shell>-setup` those of another shell. Without a step, every step runs. Steps run in parallel behind the steps they need, and a failing step sets the exit status.

Python setup recreates a virtual environment when its interpreter path changes, even within one Python release. After the locked sync, `nix build --out-link .venv/.nix .venv/bin/python` registers the installed interpreter as a garbage collector root. Removing the environment releases the root.

### [01.1]-[FLAKENV]

Prompts under the development folder enter their folder's environment without waiting on Nix. `flakenv` runs the entry of the shell a checkout holds and builds stale or missing shells in the background. Agents, scripts and commands over SSH wait for the shell their files state, as a command in an older one reads other tools and feeds. Their shells enter it again after each `cd`, and a script that moves its own files keeps the shell it started in until its next command. A failed build prints its error once and leaves the held shell in use. [CLI source](packages/flakenv/main.rs)

| [INDEX] | [COMMAND]                   | [EFFECT]                                                                                 |
| :-----: | :-------------------------- | :--------------------------------------------------------------------------------------- |
|  [01]   | `flakenv exec -- <command>` | Builds a missing shell first and, with `--current` or `FLAKENV_CURRENT`, a stale one too |
|  [02]   | `flakenv reload`            | Builds the environment again                                                             |
|  [03]   | `flakenv status`            | Shows the environment's state and its last error                                         |
|  [04]   | `flakenv source`            | Prints the flake reference `nix build` takes for recipes Git does not track              |

`flakenv` selects the shell of the deepest matching folder. The first build of a checkout reads its Git revision when clean, and the working copies of tracked files and unignored new files when dirty, including those in initialized submodules. Later builds read the shell’s declared inputs and every `.nix` file Git sees. The first build and any build that changes the input list evaluate the shell again with that list. Each preserves the index.

Each shell from the environment module holds its inputs, folder routes and entry script in one output, which `flakenv` links at `.cache/flakenv/<shell>/shell` of its checkout. That link roots the shell for Nix's garbage collector, so a deleted checkout frees its shell at the next collection. Checkouts with equal inputs share one evaluation through Nix's evaluation cache. Bash runs the entry in the caller's environment at each entry, so a value read from that environment or from the checkout is current. Commands start at `SHLVL` 1 or above from `flakenv exec` and `nix develop`, as a `bash -c` at level 0 with a socket for its input reads `/etc/bashrc`, which resets `PATH` on NixOS and nix-darwin. A failed refresh keeps the last working shell. `flakenv exec` waits only where a checkout holds no shell and reports the error if that build fails. Under `--current` or `FLAKENV_CURRENT=true` it builds a stale shell first too, and commands that arrive together wait on one build. Other flakes use `nix print-dev-env`.

Toolchains declare their own inputs, and the files defining `devEnvs` and `devSandbox` join them. List each other project path a shell's evaluation reads under `perSystem.devShellInputs`, relative to the flake root.

| [INDEX] | [INPUT] | [WHAT_INVALIDATES_THE_SHELL]                                                                  |
| :-----: | :------ | :-------------------------------------------------------------------------------------------- |
|  [01]   | `read`  | File contents, the executable bit or a link target change, and for a manifest the values read |
|  [02]   | `find`  | Paths appear or disappear                                                                     |
|  [03]   | `list`  | Directory entries appear, disappear or change type                                            |

Shells pass the Home Manager generation through `FLAKENV_STAMP`. Open panes reapply their project environment when the generation changes.

### [01.2]-[SANDBOXES]

Set `perSystem.devSandbox.enable = true` to run the development shell’s toolchains on Boat. Each shell supplies a checkout profile and links the programs [Navgan](packages/navgan.nix) can run.

| [INDEX] | [ATTRIBUTE]  | [VALUE]                                                                        |
| :-----: | :----------- | :----------------------------------------------------------------------------- |
|  [01]   | `definition` | Project settings. A nonempty definition enables the profile by default         |
|  [02]   | `programs`   | Programs of `node_modules/.bin` and `.venv/bin`, as names or packages          |
|  [03]   | `drivers`    | Whether build programs and checkers of each toolchain link, Linux alone unset  |
|  [04]   | `docker`     | Whether a sandbox runs Forge's Docker engine over its stock one, `false` unset |
|  [05]   | `sysctl`     | Kernel settings of each boot, joined to those `docker` needs                   |
|  [06]   | `warm`       | Commands a base runs before its folders are packed                             |
|  [07]   | `enable`     | Explicitly enable or disable the sandbox profile and program links             |

```nix
devSandbox = {
  programs = [ "<program>" ];
  warm = [ "<command>" ];
  definition.project.name = "<project>";
};
```

- Shell entry links the immutable profile under `.cache/navgan/profile.toml`. Every shell that writes it reads the manifests used by the local and Linux shells that define it. An optional root `navgan.toml` overrides settings by key
- Linked names come first on `PATH` and point to `/run/current-system/sw/bin/navgan`
- Forge builds `navgan` from Rasm's locked Rust workspace with the `dist_fat_lto` profile. `navgan --version` reports the packaged revision
- Engine releases reach every checkout at a host's switch, and a machine without the engine runs the next program of each name
- Drivers are `cmake`, `dotnet`, `pnpm`, `uv`, `cargo` and on Linux `swift` and `swiftc`, linked in shells holding their toolchain
- `ty` and `dev-setup` link beside them
- Repositories with a pnpm lockfile link `npx`, `tsc` and, on Linux, `oxlint`. A uv lockfile adds `pytest`. Set `docker = true` for `docker`
- `bash`, `git`, `nix`, `sh` and `ssh` never run in a sandbox: the engine runs the next program of each name
- Linked names run in a sandbox for a caller with a terminal or with `NAVGAN_ROUTE`, which Claude Code, Codex and T3 receive
- `editorTools` drop linked names from `PATH`, so language servers and programs they start run real programs
- `[run] local` lists calls that run on the calling machine where it holds the program
- Listed driver calls need sources alone (`cargo fmt`, `uv lock`, `swift format`, `<driver> --version`)
- Listed Nx calls are graph queries (`nx show`, `nx graph`, `nx report`, `nx list`)
- `[run] own` holds `docker` with `docker = true`, so each `docker` call takes the sandbox holding its checkout's containers
- [Toolchains](modules/dev/envs/_toolchains.nix) state each driver's local calls, package stores, build folder, lockfiles, variables and split options
- Rows of `run.local` join a toolchain's, and keys of `run.env` and `run.shards` a repository states replace them
- `[run.env]` sets `FLAKENV_CURRENT`, so each step and command runs in the shell of the files the sandbox received
- `[run.env]` sets `SHLVL`, as Ubuntu's Bash reads Boat's `~/.bashrc` over the shell's variables at a level below 2
- Setup step `images` mounts each package store and build folder a base packed under `/run/bp/mounts` and symlinks its path, surviving lazy hydration
- Setup step `machine-id` binds a sandbox's first machine id via `/run/bp/machine-id` over each later machine's, as Boat changes it on every resume
- When a different checkout takes a sandbox, `outputs` remounts packed build folders from the base and removes unpacked build results such as Cargo’s target folder
- Each toolchain with a lockfile gets a step named for its setup step (`pnpm`, `uv`, a folder's own)
- A step runs `dev-setup <step>` when its script, lockfile or install inputs change. uv follows the project and its declared workspace members’ `pyproject.toml` files. pnpm follows `package.json` and `pnpm-workspace.yaml` at the root
- Step `dev-setup` runs once the setup steps no lockfile keys
- `snapshot-scope` excludes the unpacked copies of images and Cargo’s target folder. [Boat’s snapshot rules](https://docs.boat.dev/snapshots/whats-saved) already omit the local compiler cache under `~/.cache`
- Commands of `warm` compile with warnings allowed, so a lint finding ends no base
- `docker = true` also mounts the disk without write barriers, as its suites sync all the time and a sandbox is thrown away
- `definition.sandbox.environment` selects the Boat environment for commands. `definition.base.environment` selects it for saved base builds. Each defaults to `noEnv`. Set `definition.run.github_token = true` to supply a command-scoped GitHub credential
- Setup step `store` and ensure steps `nix` and `tools` precede a repository's own steps
- When a base has a Nix store image, `store` mounts it under `/run/bp/nix-ro` with a writable layer in `/var/tmp`
- `nix` installs the static Nix of Forge's version with Forge's settings, for one user and no daemon
- `tools` fetches `flakenv`, `sccache` and the `default` shell's profile by store path, and `flakenv` builds a shell no cache holds
- Shells linking that file on x86-64 Linux hold the packages `tools` names, so an agent host builds and uploads a package no cache holds
- `docker` adds the engine to `tools` and ensure step `docker`, which starts the sandbox's `docker.service` on it with the hosts' daemon settings
- Sandboxes mount their store at their first command, so that step starts the engine again after each boot, and no step waits on the stock engine
- Those paths are x86-64 Linux ones on every caller, so files written on a Mac and on Linux name one base
- Shell entry on x86-64 Linux builds those paths, so a host's upload puts them in the cache a sandbox reads
- `[[service]]` `sccache` starts one compiler server after the ensure steps
- `[base] warm` ends with the store image: shells `flakenv` entered, the Nix profile and flake inputs, as one squashfs file

## [02]-[HOSTS]

| [INDEX] | [HOST]                                 | [ROLE]                    | [ENTRY_POINT]                  |
| :-----: | :------------------------------------- | :------------------------ | :----------------------------- |
|  [01]   | [`macbook`](modules/hosts/macbook.nix) | Apple Silicon workstation | `darwinConfigurations.macbook` |
|  [02]   | [`ogden`](modules/hosts/ogden.nix)     | Agents, Docker, builds    | `nixosConfigurations.ogden`    |
|  [03]   | [`derby`](modules/hosts/derby.nix)     | Services and CI           | `nixosConfigurations.derby`    |
|  [04]   | [`windows`](modules/hosts/windows.nix) | Parallels guest           | `windows-setup`                |

The [CLI manifest](modules/cli/toolset.json) lists shared tools, platform packages, account names and 1Password references. Home Manager installs the Nix packages on all three Unix hosts. App modules own program settings and platform integrations. Windows and Debian project the same entries onto mise through [tools.jq](modules/cli/tools.jq). `os` limits a row's mise backend to one of them. On Debian 13 x86-64, export `OP_SERVICE_ACCOUNT_TOKEN` from `op://Tokens/OP_SERVICE_ACCOUNT_TOKEN/token` for the first run and run [`modules/cli/converge`](modules/cli/converge) as the intended user. The command installs packages through apt, mise and the repository's release pins, renders the reference template, then configures CLI accounts and agent settings. Start a new shell to use them. Rerun it to remove retired apt packages, unused mise tools and releases, and media files from the managed set. Nix and [Debian](modules/dev/agents.py) read [site.toml](modules/hosts/site.toml) directly for the host platforms, repositories, proxy, agent settings, trust rules and T3 policy. Each host resolves its own paths and commands. Project runtime secrets come from Doppler.

`capabilities` in [site.toml](modules/hosts/site.toml) lists the host classes that have each capability, and `agents.mcp.requires` lists the MCP servers that need it. Agents on other hosts turn those servers off. To run the Google gateway and the MCP muxer as systemd user services on a Debian host, add its hostname to `services`. Leave out a container without systemd.

The media plugin uses the Higgsfield CLI from the shared manifest for MCP sign-in.

Run `grok login` on each host, with `--device-auth` over SSH. Run `grok inspect` in a checkout to see its instructions, plugins and MCP servers.

### [02.1]-[REMOTE_AGENT_HOSTS]

Declare the `server` and `agent-host` roles and enroll the machine under its Forge name in Tailscale. [OpenSSH](modules/system/ssh.nix) lists each peer once by its MagicDNS name. Each machine signs in with its own key, and `SSH_IDENTITY_FILE` names it for tools opening their own connections.

- Run a command with `ssh <name> <command>` or copy files with `rsync` using the same name
- Use `sudo` on either server or connect with `ssh root@<name>`. During a tailnet outage use `ssh root@<public-ip>`
- Attach with `ssh -t <name> zellij attach --create main` or the WezTerm command palette
- Run `zellij action new-tab --layout peers` and press Enter in the host pane

Reopen the same Zellij session after an SSH disconnect to resume remote shells and running commands. After a reboot or crash, [Zellij attach](https://zellij.dev/documentation/commands.html#attach-session-name) restores tabs and panes from the layout saved every minute. Saved commands wait for Enter. Use each agent's own resume command to reopen a conversation.

Docker on each agent host listens on its local socket and on `network.tailnet.dockerPort`, which the firewall opens to the tailnet alone. `DOCKER_HOST` in a Windows guest names the engine of `dockerHost` in [site.toml](modules/hosts/site.toml), and Testcontainers reads the host of published ports from it. [Containers](modules/dev/containers.nix)

Administer that engine from the Mac or the guest with `docker --context <host>`, which connects over SSH. Each new network takes a `/24` of `172.16.0.0/12`. Existing networks keep their subnets, and `docker0` keeps its own until the next boot.

NixOS agent hosts run the Nix daemon and Docker's containers in slice `batch`, apart from system services and user sessions. Each of those slices weighs the same, so busy agents leave system services their share of every thread. Containers running at a switch stay outside `batch` until they restart. [Slices](modules/system/nixos.nix)

`run-on <system> <command>` on an agent host runs a command on the Mac in the files of the checkout it is called from, uncommitted edits included (`run-on darwin xcodebuild -list`). `REMOTE_PLATFORMS` names the systems it reaches. [Remote runs](modules/dev/run-on.nix)

- Git carries the working tree to the machine's own clone, and tracked edits of the command come back the same way
- Checkouts sit at `<devRoot>/.worktrees/<agent host>/<repository>-checkouts/<n>`, one per call running at once
- Calls take the checkout their own checkout used last, then the one used last of those idle, so a pool fills no more checkouts than run at once
- Each call that ends keeps at most 2 idle checkouts and removes checkouts idle for 3 hours
- `dev-setup headless` runs in such a checkout when a lock file, `flake.nix` or `.config` changed since its last setup
- Commands run in the login session of the Mac's user, as its keychain, pasteboard and other per-user services refuse a process SSH started
- Exit status is the command's own, and `122` where it was 0 and an edit did not apply to the caller's files
- Status `125` means the machine never ran the command to an end
- Callers that stop or lose their connection end their command on the machine
- `run-on <system> --detach <command>` leaves the command running there and returns once it holds a checkout
- `run-on <system>` alone prints the output of a checkout's oldest detached command, waits for its end, and returns its status and edits
- Results stay until such a call fetches them, whatever else that checkout runs meanwhile

Macs run the sccache server and the Nix daemon in launchd's interactive band at nice 20, as its daemon band runs the compilers they start at a quarter of the speed. [sccache](modules/dev/sccache.nix) · [Nix](modules/system/nix.nix)

Agent hosts get Git LFS, `flakenv` and a Git identity scoped to the host's development root. Use `flakenv exec -- <command>` when the shell has no activation hook. Navgan, the Boat CLI and the SDKs read `BOAT_API_KEY`. Private remote access is separate from a model login. Setup seeds a missing `~/.codex/AGENTS.md` from `op://Tokens/AGENT_INSTRUCTIONS/notesPlain` and preserves later edits. Claude, Gemini, Grok and Pi link to that file.

### [02.2]-[T3]

Forge installs the T3 Nightly CLI on each agent host and the desktop app on the Mac. [T3](modules/dev/t3.nix) writes the [managed policy](https://t3.codes/docs/managed-policy) to `/etc/t3code/policy.json` on Linux, `/Library/Application Support/T3Code/policy.json` on macOS and the `Policy` value of `HKLM\SOFTWARE\Policies\T3Tools\T3Code` on Windows. Unix hosts render `~/.t3/service.env` from 1Password with the session secrets. A switch after the project list, a checkout's presence or T3's state changed adds each `project` checkout of the [workspace](modules/hosts/site.toml) with `t3 project add`, while T3's server runs.

- Forge locks the project and worktree directories, project scripts, automatic pulls, worktree mode, storage cleanup retention, and declared providers. Set prompt suggestions, background activity and keep-awake in the app
- `local.t3.settings.<path>.value` sets a setting `t3 policy settings` lists, in a module for every machine or in a host row's `os` for one
- New settings default to `locked = false` so the app can change them, and `local.t3.limits` holds limits
- T3 reads policy at server startup. Let active work finish before `t3 service restart`. A restart interrupts running providers. [Automatic continuation](https://t3.codes/docs/updating#continue-threads-after-restarts) can start another turn in an eligible thread
- `defaultProjectScripts` lists the scripts of every project on a machine, so each command must succeed in a checkout that needs none
- T3 runs the first script marked `runOnWorktreeCreate` for a new worktree and the first marked `runOnSettle` when a worktree's last thread settles
- T3 pulls repository projects automatically. On Nix hosts its asynchronous **Setup** enters the project shell. Debian and Windows run `dev-setup headless` when the command is available. The [shell builder](modules/dev/envs/shells.nix) supplies the same headless setup command to T3 and `run-on`. Local steps run at creation. When `dev-setup` links to Navgan, the first command that needs Boat prepares the worker. A project without setup has nothing to run
- On hosts with `sandboxes`, **Release sandbox** runs `navgan release` at settle. Active commands keep their leases

Only T3's default Claude and Codex instances use CLIProxyAPI. Relay selects the account for terminal Claude. Switching it leaves T3 sessions on their own accounts. When both use the same subscription, both spend its quota. Antigravity uses one native instance per Google account. Model visibility and order, device preferences and keybindings stay in the app.

The Venice instance runs Pi on [Venice's API](modules/dev/venice.ts) with the key at `op://Tokens/VENICE_API_KEY/token`. Its picker holds the strongest unrestricted release of each model family, read from Venice's catalog every six hours. Like Colab, it registers its own Pi API name, so T3 leaves optional tools to Pi's `tool_search`.

In Settings → Providers, select each environment and sign in to Grok Build. T3's `cursor` driver uses its bundled SDK and the account's model catalog. The SDK reads local plugins from `~/.cursor/plugins/local`, which [Home Manager](modules/dev/agents.nix) links to the checkout's `sharedPlugins` directory. The standalone `grok` CLI signs in separately and reads Claude Code's installed plugins and global instructions.

Join each agent machine to T3 Connect and [link the environments](https://t3.codes/docs/remote-access#link-another-environment) in both directions. A linked machine has its own checkout.

Give dedicated Linux agent hosts the highest [load balancing](https://t3.codes/docs/remote-access#balance-new-threads-across-machines) preference and set interactive workstations to Manual only. Each client stores these preferences and applies them to threads opened in it. `delegate_task` reads none of them and starts a delegate on its lead's machine unless the call names another, so a session started on a Mac keeps its agents there. Linux agent hosts run agents in systemd scopes with no memory limit of their own. `systemd-oomd` ends the control group reclaiming most memory once every task of a slice waits on memory 80% of the time for 20 seconds. It ends a group holding over 5% of swap, largest first, once memory and swap are both 90% used.

- Start sessions on a Linux agent host, Swift, Metal and Rhino work included, and reach Mac builds and suites through `run-on`
- Start a session on a Mac where its agent drives desktop apps there

Keep Xcode and the iOS runtime on the Mac and stay signed in to its desktop. Open Device in a T3 thread. Give the Simulator a development URL it can reach. Use distinct simulators for parallel sessions. [T3 devices](https://t3.codes/docs/devices) · [Host options](modules/hosts/hosts.nix)

### [02.3]-[CLIPROXYAPI]

Keep the [proxy host](modules/dev/cliproxyapi.nix) awake on a residential connection. Its T3 server uses loopback. Other servers use [Tailscale Serve](https://tailscale.com/docs/reference/tailscale-cli/serve) over HTTPS on port 8317. The server running the thread chooses the route, even when a phone starts the thread. On macOS the app owns the tunnel and its bundled CLI runs with `TAILSCALE_BE_CLI=1` for headless sessions.

Add accounts at `https://<host>:8317/management.html` with `op://Tokens/CLIPROXYAPI_MANAGEMENT_KEY/token`. For a terminal login on that host, run `cli-proxy-api -config ~/.cli-proxy-api/config.yaml` with `-claude-login` or `-codex-login`. Keep WebSockets and HTTP-to-WebSockets off on every Codex account. Both legs use streaming HTTP.

[T3's policy](#022-t3) gives Claude and Codex the same origin on each host. Both clients send `cliproxyapi` as the bearer value. Codex uses it to discover models and service tiers.

On each T3 server, open Providers → Usage providers → [Add hub](https://t3.codes/docs/usage#connect-a-cliproxyapi-hub). Use the Claude instance's `ANTHROPIC_BASE_URL` and enter the management key from 1Password as a Value. T3 stores it locally so a service account read limit cannot interrupt usage reports. Update that value on each server when the key changes. Paired devices use the server's hub.

[Claude Seat Pacer](https://github.com/yuya-iwabuchi/cpa-plugin-claude-seat-pacer/blob/v0.10.1/docs/how-it-picks.md) chooses the Claude account with the most room for each new session and subagent, measured on its fullest limit. A session keeps that account until the account refuses it, then moves within the same request. Broken connections and server errors move nothing, and a copy forked to compact a session joins its account. [Forge's patch](packages/claude-seat-pacer/seat-until-refused.patch) adds these rules. With logging enabled, `claude-seat-pacer: session` names each start and move with the session id, reason and room left. The pacer reads response headers, refreshes usage every 5 minutes and can clear a stale quota hold after an early reset.

T3’s background activity settings control provider health and hub usage refreshes. Usage can return before the gateway retries a model after an authorization failure. See the model's retry time in `/v0/management/auth-files`.

[CLIProxyAPI](https://help.router-for.me/configuration/options) keeps Codex on round-robin routing with session affinity. Each account has its own limits.

After changing the transport, let active turns finish and reopen the provider. The running Codex app server keeps its previous configuration.

To move the proxy, move the aspect, copy `~/.cli-proxy-api/{claude,codex}-*.json` with the proxy stopped and run `tailscale serve --https=8317 off` on the old host.

### [02.4]-[GOOGLE_AND_COLAB]

Run `google` to list accounts and services. Use the same name for the gcloud configuration, gog alias and NotebookLM profile. The manifest sets each gcloud email and project. [Google sign-in](modules/cli/google/signin.py) restores profiles and gog accounts from the OAuth grants in `Tokens/GOOGLE_ACCOUNTS` and the Workspace service account. For a fresh Google grant use `google <account> login` with the desktop OAuth client stored in 1Password. [Account selection](modules/cli/google/accounts.py)

The Google gateway and gcloud use the same account credentials. For a fresh grant on a host without a browser, run `ssh -L 8085:localhost:8085 <host> DISPLAY=:0 BROWSER=echo google <account> login` on the Mac and open the link it prints. This updates the local account. The next provisioning run that reads the grants uses the copy in 1Password. Antigravity, rclone and GAM manage their own sessions. [Secrets](modules/system/secrets.nix)

- List notebooks with `google <account> notebooklm list`
- Run `google <account> colab usage --json` for available compute units and assignments
- Open Colab with `google <account> open colab` or the link in Pi's error message. Both let Google choose the browser session for that account. Passing an email directly in Colab's `authuser` parameter can cause repeated sign-in prompts
- Run `google <account> gemini-api` to pay with that account's API key, and keep the same account when resuming a job

`SCANS_DIR` names the folder of texture scans in the work account's Drive. On the Mac it is the folder Google Drive syncs, on agent hosts the read-only mount of user service `scans`. [Scans](modules/media/scans.nix)

launchd or systemd holds `127.0.0.1:7493` on the Mac and on each agent host, starts `google serve` when something connects, and the service ends after an hour without use. It serves Google's Colab, Drive, NotebookLM and Developer Knowledge MCP servers for every signed-in account at `/mcp/<server>` and reports them at `GET /`. Tool lists are cached for five minutes, after which a new `google <account> login` shows its tools. Developer Knowledge uses the `personal` sign-in. [Service](modules/cli/google/gateway.py)

Select Colab in T3 or run `pi-colab`. Pi runs tools on the project host. [Abliterated Qwen4 35B A3B](modules/cli/google/colab.nix) runs on Colab and receives prompts and tool results over SSH. The provider registers its own Pi API name, so T3 leaves optional tools to Pi's `tool_search`. On the shared `openai-completions` API it declares its whole catalog in every prompt.

Ogden runs the only [Colab broker](modules/cli/google/colab.py), as configured in [site.toml](modules/hosts/site.toml). Pi connects locally on Ogden and through Tailscale Serve on port 7493 everywhere else. Every turn asks Ogden for the current lease, so concurrent sessions and cross-host T3 delegates share one GPU, SSH tunnel and loaded model. `GET /` on Ogden reports the lease and its paying account.

When a lease ends, the broker finishes cleanup before opening the next one. It prefers an attached GPU on an account with compute units, then an idle account with the largest balance. For a new GPU it requests the type in [site.toml](modules/hosts/site.toml). To use a T4, attach it to a notebook on an eligible account before the next lease opens. Local Relay settings and `GOOGLE_ACCOUNT` have no effect on Pi billing.

A failed tunnel ends its lease. If a lease closes during setup or inference, Pi’s agent retries the turn against the current lease. The broker reports provisioning errors such as allocation refusals directly.

On a fresh VM, [server.py](modules/cli/google/server.py) downloads 30.7 GiB to Colab for [UD-IQ4_XS and the vision projector](https://huggingface.co/SC117/Qwen4-35B-A3B-abliterated-UD-GGUF). llama.cpp fits the context and layer placement to the GPU and manages concurrent slots. Pi uses the context reported by the running server. Releasing the VM discards those files. Boat runs selected build commands through Navgan and stores no model weights. In T3, the Pi status above the composer shows allocation, preparation and prompt progress.

Compute units accrue from assignment through setup and idle time. After an hour without inference the broker closes the tunnel and releases GPUs it allocated. A GPU attached through a notebook stays with the notebook. To release a runtime explicitly, use `DELETE http://127.0.0.1:7493/colab/leases/<id>` on Ogden or send the same request to the Colab tailnet endpoint.

### [02.5]-[INVENTORY]

Use `nix eval --json .#lib.inventory` for host identities, `lib.nixosInventory` for routes and listeners, and `lib.infrastructure` for cloud inputs. Each listener records an address, transport and port. Home Manager reports user listeners separately. Public routes have one DNS owner. Tailnet Services come from each host's Tailscale Serve settings. [Inventory](modules/repo/inventory.nix) · [Network](modules/system/network.nix)

Derby exposes Atuin, the cache server, niks3 and OTLP ingest through public Traefik. One cache server holds Nx results, each file of every result once, and the files of sccache, vcpkg and the clang-tidy cache under their request paths at route `compiler-cache`. Once both outgrow the free space of Derby's disk, the entries read longest ago go, whichever kind they are. Reads take no token and writes take the Nx cache token, as a bearer or as the password of any user, so a machine holding no secret still restores what others built. Linux hosts and sandboxes alone hold that token, as no other machine reads what a Mac builds. [Nx cache](modules/services/nx-cache.nix) · [Compiler cache](modules/services/compiler-cache.nix)

GitHub runners reach Nx Cache and niks3 through Cloudflare, as Hostinger drops connections from some of their networks, and machines send Nx uploads past its 100 MB request limit straight to Derby.

Grafana and the telemetry stores use tailnet Services. Grafana's Compute, Build, Infrastructure and Services folders hold the [provisioned dashboards](modules/services/observability.nix). Grafana keeps its database in its runtime directory, so each start holds the provisioned dashboards and sources alone. Boat's export and Nx in sandboxes send to route `otlp` without a token, and keep the host they state. Navgan exports its spans and metrics over OTLP under the `navgan` service name. Only launched runs contribute to run counters and duration histograms. The `navgan.run` spans also cover commands launched by `serve` and failures before launch. Fetch, sync and forwarding without a command bypass that span. Provisioning, local hand-back and sharding have their own spans. Every host reads Nix's own databases each five minutes for the lookups each binary cache answered and the paths it built or substituted. Each Linux host's collector reads the units systemd holds in their failed state. Derby reads 1Password's own count of requests against each limit every five minutes, and that read uses no request. The cache server counts its own requests by store, operation and outcome. Programs send every signal to the collector of their host, which queues on disk and retries until the stores answer. It names the host on every signal, drops the metrics no panel reads, and keeps failed spans, spans with events and spans of 10 ms or more. Journals are stored from warning upward, and those of the cache uploader and `systemd-oomd` in full.

Derby signs cache uploads and stores them in R2. Its PostgreSQL database tracks the paths that niks3 garbage collection can retire. CI pushes to niks3 with GitHub OIDC tokens bound to the owner and `main`. Hosts push with the niks3 API token through the upstream automatic uploader. Each host queues fetched sources and the outputs of derivations that neither refuse substitution nor prefer a local build, which leaves out its system, units and Home Manager files. For a build another host sent, the builder queues outputs of 64 MiB or more and the sender queues the rest.

Run `windows-setup` on the Mac to converge the VM and its guest, including the pinned Windows Rhino. It compares the VM with its declared settings and stops it only when hardware or optimization settings differ. It then runs [`converge.ps1`](modules/windows/converge.ps1) from the shared checkout over `ssh windows`. A guest without SSH first installs PowerShell, mise and the SSH server through Parallels Tools. [VM settings](modules/windows/parallels.nix) Open `windows rhino` once and sign in to the Rhino Account that holds the license before using Rhino in batch mode.

On the Mac or Ogden, `windows status` prints the guest state. `windows start` boots or resumes it headless, and `windows suspend` suspends it. `windows rhino` starts the guest and opens Rhino. Pass absolute Mac paths in shared folders for a model and any plug-in directories. The directories extend `RHINO_PACKAGE_DIRS` in that instance. `windows run DIRECTORY COMMAND ...` runs in the signed-in session of an already running guest and returns its exit status. [Guest commands](modules/windows/session.sh)

On any other Windows 11 machine, clone this repository to `Developer\Parametric_Forge` in the user's home, set `OP_SERVICE_ACCOUNT_TOKEN` for the first run and run this from an elevated prompt:

```powershell
powershell -ExecutionPolicy Bypass -File modules\windows\converge.ps1
```

WinGet installs the operating system and desktop apps, and mise installs every command-line tool from the CLI manifest and the release pins, `llvm-mingw` and the nightly .NET SDK included. [system.json](modules/windows/system.json) holds the packages, registry values, files, PowerToys settings and debloat choices. `@name@` in it and in the shared Starship, Atuin and Git settings stands for a value of the site, the [theme](modules/theme/theme.json) or the machine. Each run finds the Dev Drive by its label and formats the one raw disk of the declared size only while that label is absent.

### [02.6]-[SANDBOXES]

Set `sandboxes = { };` on a development host to install Navgan and enable linked programs. Home Manager writes the host name as `account.machine` in `~/.config/navgan/account.toml`. Override native defaults directly on the host, for example `sandboxes.defaults.spares = 2;`. Navgan keeps its pool state under `~/.local/state/navgan`.

- Waiting commands can request a worker when no ready or incoming worker can serve them
- `spares` controls how many previously used secondary workers stay available to active checkouts
- Navgan waits up to `acquire_wait_seconds` for a worker. Forge adds `commandSeconds` to that wait so a cold start leaves time for the command
- Claude Code takes that wait as `BASH_DEFAULT_TIMEOUT_MS` and Codex as `background_terminal_max_timeout`
- Antigravity has no setting for command time

## [03]-[MAC_BOOTSTRAP]

1. Install [upstream Nix for macOS](https://nix.dev/manual/nix/latest/installation/installing-binary#macos-installation)
2. Enable `nix-command`, `flakes`, and `pipe-operators` in Nix configuration and open a new shell
3. Install Xcode Command Line Tools with `xcode-select --install` and install Homebrew
4. Sign in to 1Password and enable its CLI integration
5. Check out Forge at the location declared in the [workspace](modules/hosts/site.toml)
6. Set the Mac's Local Hostname to match its [host record](modules/hosts/macbook.nix) and enable Remote Login
7. Read the store UUID with `diskutil info -plist /nix | plutil -extract VolumeUUID raw -`
8. Set `<name>.system = "aarch64-darwin"` under `[hosts]` in [site.toml](modules/hosts/site.toml) and add `modules/hosts/<name>.nix` with state versions, cores, jobs and `local.nix.storeUuid`
9. Stage both files, run `nix run .#identity -- "$(scutil --get LocalHostName)"` and stage [identities.json](modules/system/identities.json)
10. Set the [opnix](https://github.com/brizzbuzz/opnix) token with `sudo nix run --inputs-from . opnix -- token set` and open a new shell

FileVault is optional (`darwin-store` mounts both unlocked and FileVault-encrypted APFS store volumes). Give a personal Mac `workstation` alone and a dedicated Apple build host `agent-host` too. Leave `builder` and `activate` unset, keep media and the proxy on their owners, and keep the [Windows guest](modules/hosts/windows.nix) bound to its existing Mac. [Identity provisioning](modules/hosts/install.nix) uses 1Password and GitHub CLI.

From the repository root, activate the Mac using the locked [nix-darwin input](https://github.com/nix-darwin/nix-darwin#step-2-installing-nix-darwin).

```sh
sudo nix run --inputs-from . nix-darwin#darwin-rebuild -- switch --flake ".#$(scutil --get LocalHostName)"
```

Join Tailscale under the same host name and [link the machine in T3](#022-t3). Switches read the [session secrets, GitHub CLI sign-in, Nix daemon credentials and SSH key](modules/system/secrets.nix) from 1Password where a secret's declaration changed or its file is missing, as the account allows 1,000 requests a day. After a rotation in 1Password run `redeploy switch --force`, which reads every secret again, and after a rotation of the opnix token repeat step 10 first.

On an Apple build host, install and select the project's full Xcode, Metal Toolchain and required simulator runtimes. Complete Xcode first launch and sign in to the desktop for Keychain, signing and UI work. Activate each Mac from its own checkout. The NixOS install and remote switch targets apply to servers.

## [04]-[HOST_OPERATIONS]

Use `redeploy --help` to list commands and `redeploy switch <host> -- --help` for NH switch options. [Command definitions](modules/system/redeploy.nix)

| [INDEX] | [COMMAND]                   | [PURPOSE]                                   |
| :-----: | :-------------------------- | :------------------------------------------ |
|  [01]   | `redeploy switch`           | Switch this host                            |
|  [02]   | `redeploy switch HOST...`   | Switch only the named hosts                 |
|  [03]   | `redeploy switch --all`     | Switch managed peers and this host last     |
|  [04]   | `redeploy switch --force`   | Rerun local activation steps                |
|  [05]   | `redeploy switch --upgrade` | Upgrade apps after switching this Mac       |
|  [06]   | `redeploy pins`             | Compare project tools with the platform     |
|  [07]   | `redeploy upgrade`          | Upgrade macOS apps and clean                |
|  [08]   | `redeploy clean --dry`      | Preview cache and store cleanup             |
|  [09]   | `redeploy clean`            | Clean this host's caches and store          |
|  [10]   | `redeploy build`            | Build this host without activating it       |
|  [11]   | `redeploy repl`             | Inspect local host configuration            |
|  [12]   | `redeploy boot [HOST...]`   | Stage NixOS for next boot (`--all` for all) |

`redeploy switch` runs the checkout's command and selects each target through `nh`. Pass `-- --dry` to inspect a switch. Force and upgrade require the local host among the targets. Force temporarily bypasses matching stamps, leaving the stamps in place. A declined confirmation or a failed switch skips the jobs that follow activation. `redeploy pins` asks Nix to resolve the platform input and compares shell versions only when the locked inputs differ.

Each run switches peers in sequence, placing remote builders after their clients and the local host last. After activation, `redeploy switch` prints the active system path, removes all older profile generations and orphaned roots, and collects unreferenced store paths without running tool caches or full-store optimization. Run `redeploy clean` for full maintenance. A later job can fail while the system stays active. Compare the path with `nix eval --json .#lib.deployment` and the revision in Grafana's Hosts dashboard.

Set `NH_FLAKE=git+file://<checkout>?rev=<sha>` to select a compatible revision. A switch unmounts a file system with a changed device or type and mounts each new one, so stage a change to a mount in use with `redeploy boot <host>` and reboot. From a Mac, name the NixOS hosts or pass `redeploy boot --all` for all managed NixOS machines.

Addresses, disks, drivers and microcode belong to the machine's row in `modules/hosts/<host>.nix`. Apply the cloud policy and provision cache credentials before enrollment.

`install.disk` holds a BIOS boot partition, an EFI system partition at `/boot` and one Btrfs file system, with `/`, `/nix` and `/var/log` as subvolumes compressed with zstd. `install.homeDisk` names a second disk, formatted as XFS for `/home`, and a host without one keeps `/home` as a fourth subvolume. Servers hold `/tmp` in memory and empty it at boot. Agent hosts keep `/tmp` on disk, and with a second disk mount `/tmp` and `/var/tmp` from folders of `/home`, so sessions' checkouts, state and temp files share one XFS file system. They empty `/tmp` at boot and remove each day what stood unchanged for a day in `/tmp` and `/var/tmp`, so scratch a session leaves behind goes without its session. Btrfs stalls every reader of a subvolume while a delete or rename holds its tree's root, and XFS locks per inode and allocation group. Swap is zram of the memory's size, with none on disk. [Disks](modules/system/disk.nix)

Use `nix run .#install -- HOST` for first enrollment. An existing identity uses pinned SSH and propagates connection failures. The `--force-wipe` option erases every disk of the host's row and all Atuin records. The installer retires the previous tailnet device after installation and before reboot. The installer supplies a one-time key at the path declared by `services.tailscale.authKeyFile`. NixOS runs `tailscaled-autoconnect` only with a populated key and removes it after Tailscale reports Running. Later starts use the node identity in Tailscale’s state. NixOS applies routing and relay preferences with `tailscale set` and manages service advertisements with Tailscale Serve.

Pushes build missing public Linux outputs. Use `nix run .#ci-plan -- --include-recovery` to include the installer closures in the local plan. A dispatched workflow reuses a live archive only when the store path matches exactly.

To recover without a builder, publish the final identity-bearing revision, run `gh workflow run build-cache.yml`, and run `nix eval --raw .#hydraJobs.<system>.recovery` from that revision. The last part of the printed path names its recovery archive, which holds the disko and system closures of every host of that system. Dispatched runs alone evaluate and export it, as each commit changes every closure, and they do so while Derby is down. Fetch it with `gh run download --name <name> --dir <store>`, or join the `<name>.zip.*` files of a release and extract them, then run `nix run .#install -- --force-wipe --from file:///absolute/path/to/store HOST`. Use `nix run .#identity -- HOST` before publishing to provision missing identities separately.

Each host sends builds of its own system to builders with a higher `speedFactor`, and builds of another system to every builder of that system. Ogden builds each x86-64 Linux system. CI builds Linux outputs, and Mac packages and tools the cache lacks, so ARM64 Linux paths come from the cache its runner fills and a push that moves no Mac package starts no hosted Mac. A Mac builds and publishes its own configuration. Reboot a server with `ssh root@<host> reboot` to start a new kernel.

On the Mac, a switch upgrades the casks built from [pinned templates](modules/macos/homebrew.nix) and clears their Homebrew downloads. Nix keeps the active installers. Use `nix run .#update-pins -- --pins --filter '^(blender-daily|rhino-|grasshopper|rhinocommon)'` to advance the hosts and their SDKs. Blender takes the newest main alpha commit available for both platforms. Rhino uses the Mac bleeding-edge feed and the latest Windows SDKs through that build. Linux follows McNeel’s Debian feed.

The [Mac configuration](modules/hosts/macbook.nix) refreshes the generated directories in an existing `Rasm-Assets/sdks` checkout when the [generators](modules/packages/packages.nix) change. Each generator replaces its own directory, removing obsolete files. Commit the updated references in the assets repository. Each consumer selects its own build inputs through its platform lock.

Use an explicit upgrade for other Homebrew apps, App Store updates and the Xcode installer. Changed apps that Homebrew stops by signal reopen in the background. On AC power, activation keeps the Mac awake with 30-minute display sleep without changing battery display sleep. Portable hosts set `local.power.batterySleep` (15 idle minutes on `macbook`), applying battery sleep only when a battery profile exists and leaving desktops untouched. A `launchd` daemon sets the kernel parameters and `maxfiles` at activation and boot. The Parallels guest keeps `launchHost = "macbook"` when another Mac joins.

`redeploy clean` prunes pnpm, npm, Nx, Node compile, uv, Roslyn, .NET workloads, Claude, Codex, Antigravity, Pulumi, `ctcache`, `run-on`, Xcode/Clang/Metal/SwiftPM CAS/DerivedData, and Docker caches. It expires `result` links, collects unreferenced store paths and hard-links identical files. NixOS keeps one boot menu entry and enables `auto-optimise-store`. Running systems and explicit garbage collector roots keep referenced store paths in use. To restore an earlier configuration, deploy its Git revision. [Deploy command](modules/system/redeploy.nix) · [VPS installer](modules/hosts/install.nix)

Native Python shells share a wheel cache per interpreter store path. The cleaner uses `uv cache prune` for the default cache and installed interpreters. Once Nix has collected an interpreter, the next cleanup uses `uv cache clean` and removes its retired directory. Both operations take uv’s cache lock.

## [05]-[CONTRIBUTING]

See [CLAUDE.md](CLAUDE.md) for module ownership, package updates and repository commands.
