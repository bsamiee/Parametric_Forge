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

| [INDEX] | [ATTRIBUTE] | [VALUE]                                                                            |
| :-----: | :---------- | :--------------------------------------------------------------------------------- |
|  [01]   | `<tool>`    | Toolchain from its manifest, options overriding it (`python.nativeLibs`)           |
|  [02]   | `requires`  | Environments merged into this one, lists joined and switches on when one sets them |
|  [03]   | `packages`  | Packages on `PATH`                                                                 |
|  [04]   | `variables` | Bash words expanded on entry (`$PRJ_ROOT`, `$XDG_CACHE_HOME`, `$(<command>)`)      |
|  [05]   | `links`     | Store paths linked in the checkout by path                                         |
|  [06]   | `setup`     | `dev-setup` steps, each a command or `{ run, dir, needs }`                         |
|  [07]   | `folders`   | Folders that enter this environment in place of `default`                          |

Toolchains and the files deciding them:

| [INDEX] | [TOOL]     | [SOURCE]                                                                                   |
| :-----: | :--------- | :----------------------------------------------------------------------------------------- |
|  [01]   | `ast-grep` | `sgconfig.yml`, grammars of its custom languages built from nixpkgs or `ast-grep.grammars` |
|  [02]   | `cpp`      | `CMakePresets.json`, `vcpkg.json`, and the macOS deployment target of `Package.swift`      |
|  [03]   | `dotnet`   | `global.json`                                                                              |
|  [04]   | `java`     | Newest JDK, or `java.jdk`                                                                  |
|  [05]   | `node`     | `devEngines`, `engines` and `packageManager` of `package.json`                             |
|  [06]   | `python`   | `.python-version`, `requires-python` and `[tool.uv]` of `pyproject.toml`                   |
|  [07]   | `rust`     | `rust-toolchain.toml`                                                                      |
|  [08]   | `swift`    | Swift toolchain `swift.toolchain` on macOS                                                 |

- Variables with an empty value stay unset, and `null` removes one a required environment sets
- `python.project` and `rust.project` name a folder other than the root, which enters that environment with its uv workspace members
- Native Python builds keep uv's cache per build ABI, as uv keys wheels by interpreter and platform alone
- `editorTools` of a shell holds one link per executable for editors outside any shell. Projects link it where their editor settings look
- `versions` of a shell maps executables to releases for runners outside Nix
- `flakeModules.envs` supplies environments alone, `flakeModules.default` also systems, package set and formatter
- `overlays.default` holds packages and wrappers

Projects pin what decides a result: compilers, SDKs, libraries, checkers. Tools with state on the machine come from the machine and stay out of project shells: `flakenv`, and `sccache` with its variables. Without them builds run uncached and `nix develop` enters the shells. `nix flake update platform` moves the pin, and `redeploy switch` names each project checkout with tools behind the platform it deployed. [Environment module](modules/dev/envs/shells.nix) · [Toolchains](modules/dev/envs/_toolchains.nix) · [sccache](modules/dev/sccache.nix)

Run `nix develop .#<shell>` to enter a shell or add `--command <command>` for one command. `dev-setup <step>…` runs setup steps in a shell and `nix run .#setup` those of `default` from outside it, `nix run .#<shell>-setup` those of another shell. Without a step, every step runs. Steps run in parallel behind the steps they need, and a failing step sets the exit status.

### [01.1]-[FLAKENV]

Shells and agents under the development folder enter their folder's environment without waiting on Nix. `flakenv` works with every flake and lock file: it serves the captured environment, refreshes a stale one in the background, and evaluates a missing one there while the shell keeps its own tools. [CLI source](packages/flakenv/main.rs)

| [INDEX] | [COMMAND]                     | [EFFECT]                                                                    |
| :-----: | :---------------------------- | :-------------------------------------------------------------------------- |
|  [01]   | `flakenv exec -- <command>`   | Waits for a current environment, `--dev-shell <shell>` holding for children |
|  [02]   | `flakenv reload`              | Evaluates the environment again                                             |
|  [03]   | `flakenv status`              | Shows the environment's state and its last error                            |
|  [04]   | `flakenv source`              | Prints the flake reference `nix build` takes for recipes Git does not track |
|  [05]   | `flakenv prune --days <days>` | Drops environments of deleted checkouts and those unused for that long      |

- Evaluations read a commit of the checkout as its files are, new unignored files included. No ref names it, and the index stays as it was
- Environments stay current while the files Nix read hold the same contents. Nix's log names each evaluated and copied file
- Checkouts with the contents of another enter its evaluation at once
- Submodules enter at their checked-out commit, which Nix fetches from their remote
- Failed refreshes run again once a file they read changes or Nix's `narinfo-cache-negative-ttl` passes
- `FLAKENV_STAMP` holds any text, and a change of it enters the environment again after a session exports its own variables

Nix logs neither file reads nor existence tests. A flake states them with `builtins.traceVerbose (builtins.toJSON <fact>)`, as this module does for each manifest:

| [INDEX] | [FACT]                          | [MEANING]                                                   |
| :-----: | :------------------------------ | :---------------------------------------------------------- |
|  [01]   | `{ read = [ <path> ]; }`        | File or folder with contents the evaluation depends on      |
|  [02]   | `{ find = [ <path> ]; }`        | Path the evaluation tests for                               |
|  [03]   | `{ watch = [ <path> ]; }`       | Path that runs the shell hook again when replaced (`.venv`) |
|  [04]   | `{ enter.<folder> = <shell>; }` | Shell a folder enters                                       |

## [02]-[HOSTS]

| [INDEX] | [HOST]                                 | [ROLE]                    | [ENTRY_POINT]                  |
| :-----: | :------------------------------------- | :------------------------ | :----------------------------- |
|  [01]   | [`macbook`](modules/hosts/macbook.nix) | Apple Silicon workstation | `darwinConfigurations.macbook` |
|  [02]   | [`ogden`](modules/hosts/ogden.nix)     | Agents, Docker, builds    | `nixosConfigurations.ogden`    |
|  [03]   | [`derby`](modules/hosts/derby.nix)     | Services and CI           | `nixosConfigurations.derby`    |
|  [04]   | [`windows`](modules/hosts/windows.nix) | Parallels guest           | `windows-setup`                |

[Development hosts](modules/dev/packages.nix) get GitHub CLI and Zellij on the Mac and the agent hosts. Agent hosts also get Codex, Claude Code and Antigravity from Nix.

### [02.1]-[REMOTE_AGENT_HOSTS]

Declare the `server` and `agent-host` roles and enroll the machine under its Forge name in Tailscale. [OpenSSH](modules/system/ssh.nix) lists each peer once by its MagicDNS name. Each machine signs in with its own key, and `SSH_IDENTITY_FILE` names it for tools opening their own connections.

- Run a command with `ssh <name> <command>` or copy files with `rsync` using the same name
- Use `sudo` on either server or connect with `ssh root@<name>`. During a tailnet outage use `ssh root@<public-ip>`
- Attach with `ssh -t <name> zellij attach --create main` or the WezTerm command palette
- Run `zellij action new-tab --layout peers` and press Enter in the host pane

Reopen the same Zellij session after an SSH disconnect to resume remote shells and running commands. Rebooting the server ends those processes. Zellij may offer its saved layout afterward. [Zellij attach](https://zellij.dev/documentation/commands.html#attach-session-name)

Docker on each agent host listens on its local socket and on `network.tailnet.dockerPort`, which the firewall opens to the tailnet alone. `DOCKER_HOST` on the Mac and its Windows guest names the engine of `dockerHost`, by default the agent host with the highest builder `speedFactor`, and Testcontainers reads the host of published ports from it. [Containers](modules/dev/containers.nix)

Administer that engine from the Mac or the guest with `docker --context <host>`, which connects over SSH. Each new network takes a `/24` of `172.16.0.0/12`. Existing networks keep their subnets, and `docker0` keeps its own until the next boot. A daily prune of a running engine removes stopped containers, unused networks, untagged images and build cache older than 30 days, and every unused anonymous volume. Tagged images stay until `docker image prune --all`, as Docker records when an image was built and never when it was used.

Agent hosts get Git LFS, `flakenv` and a Git identity scoped to the host's development root. Use `nix develop -c <command>` when the shell has no activation hook. `BOAT_API_KEY_FILE` names the file holding the Boat API key on Linux agent hosts, and no shell holds its value. `nix build .#nix-bootstrap` packs the fleet's Nix for a Linux guest without one: extract `result/tarball/nix-bootstrap.tar.xz` over an empty `/nix` the guest user owns with `tar --directory=/`, then run `/nix/var/nix/gcroots/nix/bin/nix-store --load-db </nix/registration`. Private remote access is separate from a model login. Supply `~/.codex/AGENTS.md` privately on each agent host for the Claude and Gemini instruction links.

### [02.2]-[T3]

Forge installs T3 Nightly on the Mac. T3 owns its service, settings and provider instances in `~/.t3` on each machine. Only the default T3 Claude and Codex instances use CLIProxyAPI. Desktop apps and terminals keep their own sign-ins. Antigravity uses one native instance per Google account.

Join each agent machine to T3 Connect and [link the environments](https://t3.codes/docs/remote-access#link-another-environment) in both directions. Open each repository once under its Git remote. In project settings, use worktrees for new threads and run `nix run .#setup` before the agent starts where the flake provides it. A linked machine has its own checkout.

Give dedicated Linux agent hosts the highest [load balancing](https://t3.codes/docs/remote-access#balance-new-threads-across-machines) preference and exclude interactive workstations from automatic placement. Choose an Apple host for work that needs its SDK or desktop. These preferences apply to new threads. Linux agent hosts run agents in systemd scopes, which `systemd-oomd` watches in place of a memory limit per agent.

Keep Xcode and the iOS runtime on the Mac and stay signed in to its desktop. Open Device in a T3 thread. Give the Simulator a development URL it can reach. Use distinct simulators for parallel sessions. [T3 devices](https://t3.codes/docs/devices) · [Host options](modules/hosts/hosts.nix)

### [02.3]-[CLIPROXYAPI]

Keep the [proxy host](modules/dev/cliproxyapi.nix) awake on a residential connection. Tailscale Serve controls access to port 8317. [CLIProxyAPI](https://github.com/router-for-me/CLIProxyAPI) keeps a session on an eligible account and favors the earliest weekly reset for new sessions.

Add accounts at `https://<host>:8317/management.html` with `op://Tokens/CLIPROXYAPI_MANAGEMENT_KEY/token`. For a terminal login on that host, run `cli-proxy-api -config ~/.cli-proxy-api/config.yaml` with `-claude-login` or `-codex-login`. Keep WebSockets and HTTP-to-WebSockets off on every Codex account. Both legs use streaming HTTP.

In Settings → Providers, keep one pooled instance per harness. Both clients send `cliproxyapi` as the bearer value. Codex uses it to discover models and service tiers at the proxy. The picker selects the model and effort. The proxy selects the account.

- Select Use existing CLI in [Codex](https://t3.codes/docs/providers-codex)
- Set Launch arguments to `-c model_provider=cliproxyapi -c features.reasoning_effort_override=false`
- In [Claude](https://t3.codes/docs/providers-claude), set `ANTHROPIC_BASE_URL=https://<host>:8317` and `ANTHROPIC_AUTH_TOKEN=cliproxyapi`
- Add the host URL and management reference under [Usage providers](https://t3.codes/docs/usage#connect-a-cliproxyapi-hub)
- Enable `T3CODE_FEATURE_FLAGS=secret_providers` in `~/.t3/service.env` for the reference

After changing the transport, let active turns finish and reopen the provider. The running Codex app server keeps its previous configuration.

To move the proxy, move the aspect, copy `~/.cli-proxy-api/{claude,codex}-*.json` with the proxy stopped and run `tailscale serve --https=8317 off` on the old host.

### [02.4]-[GOOGLE_AND_COLAB]

Run `google` to list accounts and services. Use the same name for the gcloud configuration, gog alias and NotebookLM profile. Set the email and project in gcloud before running `google <account> login`, which signs in through the desktop OAuth client stored in 1Password. [Account selection](modules/cli/google/accounts.py)

Sign in on the Mac and each agent host: Google, rclone, Antigravity and GAM refresh their own sign-in files, so no host copies another's. For a host without a browser, run `ssh -L 8085:localhost:8085 <host> DISPLAY=:0 BROWSER=echo google <account> login` on the Mac and open the link it prints. [Secrets](modules/system/secrets.nix)

- List notebooks with `google <account> notebooklm list`
- Run `google <account> colab usage --json` for available compute units and assignments
- Run `google <account> gemini-api` to pay with that account's API key, and keep the same account when resuming a job

launchd or systemd holds `127.0.0.1:7493` on the Mac and on each agent host, starts `google serve` when something connects, and the service ends after an hour without use. It serves Google's Colab, Drive, NotebookLM and Developer Knowledge MCP servers for every signed-in account at `/mcp/<server>`, leases Colab runtimes to Pi, and reports both at `GET /`. Tool lists are cached for five minutes, after which a new `google <account> login` shows its tools. Developer Knowledge uses the `personal` sign-in. [Service](modules/cli/google/gateway.py)

Select Colab in T3 or run `pi-colab` in a project terminal, or `google <account> pi-colab` to name the payer. The [service](modules/cli/google/colab.py) serves abliterated DeepSeek V4.1 Flash 1214 on Colab G4 through [server.py](modules/cli/google/server.py), reusing any warm G4 runtime across sessions and falling back across funded accounts by highest compute-unit balance. Pi runs tools on the project host and sends model requests through the service over SSH, releasing the runtime after its idle window or on explicit `google <account> colab stop`.

### [02.5]-[INVENTORY]

Use `nix eval --json .#lib.inventory` for host identities and each system's workers, `lib.nixosInventory` for routes and listeners, and `lib.infrastructure` for cloud inputs. `lib.inventory.workers` lists the machines taking each system's work: its agent hosts, or its one Mac workstation while no Mac has the `agent-host` role. Each listener records an address, transport and port. Home Manager reports user listeners separately. Public routes have one DNS owner. Tailnet Services come from each host's Tailscale Serve settings. [Inventory](modules/repo/inventory.nix) · [Network](modules/system/network.nix)

Derby exposes Atuin, Nx Cache and niks3 through public Traefik. GitHub runners reach Nx Cache and niks3 through Cloudflare, as Hostinger drops connections from some of their networks, and machines send Nx uploads past its 100 MB request limit straight to Derby. Grafana and telemetry use tailnet Services. Grafana's Build, Infrastructure and Services folders hold the [provisioned dashboards](modules/services/observability.nix). Programs send every signal to the collector of their host, which queues on disk and retries until the stores answer. It names the host on every signal, drops the metrics no panel reads, and keeps failed spans, spans with events, spans of 10 ms or more and one in 256 of the rest. Journals are stored from warning upward, and those of the cache uploader and `systemd-oomd` in full. Derby signs cache uploads and stores them in R2. Its PostgreSQL database tracks the paths that niks3 garbage collection can retire. CI pushes to niks3 with GitHub OIDC tokens bound to the owner and `main`. Hosts push with the niks3 API token through the upstream automatic uploader. Each host queues fetched sources and the outputs of derivations that neither refuse substitution nor prefer a local build, which leaves out its system, units and Home Manager files. For a build another host sent, the builder queues outputs of 64 MiB or more and the sender queues the rest.

Windows guests consume the participating repositories’ `windows-toolchain` exports. WinGet, Scoop, .NET and Cargo use the requested exact versions. Scoop selects the guest architecture and holds the pinned packages. LLVM follows the native channel. Each run finds the Dev Drive before it installs anything and formats the declared disk only while it is uninitialized. It copies the entries of an export's `folders` the guest lacks, points the machine environment variable of each name at its path, and offers those folders to `dotnet tool` as package sources. Desktop apps update independently. Repositories sharing a guest must agree on each tool's version or channel. [Windows provisioning](modules/windows/windows.nix)

## [03]-[MAC_BOOTSTRAP]

1. Enable FileVault and install [upstream Nix for macOS](https://nix.dev/manual/nix/latest/installation/installing-binary#macos-installation)
2. Enable `nix-command`, `flakes`, and `pipe-operators` in the Nix configuration and open a new shell
3. Install Xcode Command Line Tools with `xcode-select --install` and install Homebrew
4. Sign in to 1Password and enable its CLI integration
5. Check out Forge at the location declared by the [site user](modules/system/users.nix)
6. Set the Mac's Local Hostname to match its [host record](modules/hosts/macbook.nix) and enable Remote Login
7. Read the store UUID with `diskutil info -plist /nix | plutil -extract VolumeUUID raw -`
8. For a new Mac, add `modules/hosts/<name>.nix` with `system = "aarch64-darwin"`, its own state versions, cores, jobs and `local.nix.storeUuid`. Give a personal Mac the `workstation` role, and a Mac that only builds both `workstation` and `agent-host`, which moves Apple work off the personal one. Leave `builder` and `activate` unset. Keep media and the proxy on their owners. Set `local.hosts.windows.launchHost` in the [guest record](modules/hosts/windows.nix) to the Mac that owns it before adding a second Mac of the same architecture
9. Include the host file in Git, run `nix run .#identity -- "$(scutil --get LocalHostName)"` and include [the resulting public keys](modules/hosts/identities.json) in the fleet revision. [Identity provisioning](modules/hosts/install.nix) uses 1Password and GitHub CLI
10. Set the [opnix](https://github.com/brizzbuzz/opnix) service account token with `sudo nix run --inputs-from . opnix -- token set` and open a new shell

From the repository root, activate the Mac using the locked [nix-darwin input](https://github.com/nix-darwin/nix-darwin#step-2-installing-nix-darwin).

```sh
sudo nix run --inputs-from . nix-darwin#darwin-rebuild -- switch --flake ".#$(scutil --get LocalHostName)"
```

Join Tailscale under the same host name and [link the machine in T3](#022-t3). Each switch renders the [session secrets, GitHub CLI sign-in, Nix daemon credentials and SSH key](modules/system/secrets.nix) from 1Password. After a token rotation, repeat step 10 and switch.

On an Apple build host, install and select the project's full Xcode, Metal Toolchain and required simulator runtimes. Complete Xcode first launch and sign in to the desktop for Keychain, signing and UI work. Activate each Mac from its own checkout. The NixOS install and remote switch targets apply to servers.

## [04]-[HOST_OPERATIONS]

Use `redeploy --help` to list commands and `redeploy switch <host> -- --help` for NH switch options. [Command definitions](modules/system/redeploy.nix)

| [INDEX] | [COMMAND]                   | [PURPOSE]                                   |
| :-----: | :-------------------------- | :------------------------------------------ |
|  [01]   | `redeploy switch`           | Switch this host and managed peers          |
|  [02]   | `redeploy switch HOST...`   | Switch only the named hosts                 |
|  [03]   | `redeploy switch --upgrade` | Also upgrade every Mac app after activation |
|  [04]   | `redeploy upgrade`          | Upgrade macOS apps and clean                |
|  [05]   | `redeploy clean --dry`      | Preview cache and store cleanup             |
|  [06]   | `redeploy clean`            | Clean this host's caches and store          |
|  [07]   | `redeploy build`            | Build this host without activating it       |
|  [08]   | `redeploy repl`             | Inspect local host configuration            |

`redeploy switch` runs the command the checkout holds, then builds and activates each selected host through `nh`. From the Mac it switches the Mac and every server, and from an agent host it switches the servers. Independent switches run in parallel and report failures by host. Interactive confirmations run in sequence. To switch a specific revision, set `NH_FLAKE=git+file://<checkout>?rev=<sha>`. Take an agent host's one-time move of `/tmp` from memory to disk at a reboot, as a live switch unmounts `/tmp` with every file running processes keep there.

Each switch prints the activated system path, retires old profile generations and drops project environments unused for 14 days. A failure there leaves the activated system in place. Runs against one host wait for each other, whichever machine starts them. Compare the path with `nix eval --json .#lib.deployment` and the revision Grafana's Hosts dashboard lists for each machine.

Addresses, disks, drivers and microcode belong to the machine's row in `modules/hosts/<host>.nix`. Apply the cloud policy and provision cache credentials before enrollment.

Use `nix run .#install -- HOST` for first enrollment. An existing identity uses pinned SSH and propagates connection failures. The `--force-wipe` option erases the disk and all Atuin records. The installer retires the previous tailnet device after installation and before reboot. Its first activation joins the tailnet with a one-time key, and the installer empties that key once the host is online.

To recover without a builder, publish the final identity-bearing revision, run `gh workflow run build-cache.yml`, and run `nix eval --raw .#hydraJobs.<system>.recovery` from that revision. The last part of the printed path names its recovery archive, which holds the disko and system closures of every host of that system. Dispatched runs alone evaluate and export it, as each commit changes every closure, and they do so while Derby is down. Fetch it with `gh run download --name <name> --dir <store>`, or join the `<name>.zip.*` files of a release and extract them, then run `nix run .#install -- --force-wipe --from file:///absolute/path/to/store HOST`. Use `nix run .#identity -- HOST` before publishing to provision missing identities separately.

Each host sends builds of its own system to builders with a higher `speedFactor`, and builds of another system to every builder of that system. Ogden builds each x86-64 Linux system. CI builds Linux alone, and ARM64 Linux paths come from the cache its runner fills. A Mac builds and publishes its own paths, so no push starts a hosted Mac. Reboot a server with `ssh root@<host> reboot` to start a new kernel.

Mac switches upgrade casks that Homebrew stops by signal alone and reopen changed apps in the background. Homebrew handles cleanup during package operations.

`redeploy clean` also prunes the pnpm and uv caches and .NET workloads, drops uv caches of build ABIs no project environment names, drops Node compile caches older than 30 days, expires `result` links, collects unreferenced store paths, and hard-links identical files. Between cleanups `min-free` collects paths before a build fills the disk. NixOS keeps one boot menu entry. Running systems and explicit garbage collector roots keep referenced store paths in use. To restore an earlier configuration, deploy its Git revision. [Deploy command](modules/system/redeploy.nix) · [VPS installer](modules/hosts/install.nix)

## [05]-[CONTRIBUTING]

See [CLAUDE.md](CLAUDE.md) for module ownership, package updates and repository commands.
