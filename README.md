# [PARAMETRIC_FORGE]

Nix platform for macOS and NixOS hosts, reusable packages, and project development environments.

## [01]-[PROJECT_ENVIRONMENTS]

Start with the [default template](modules/_templates/default/flake.nix) for a flake-parts project, the [Rust polyglot template](modules/_templates/rust-polyglot/flake.nix) for composable tool sets, or the [devShell template](modules/_templates/devshell/flake.nix) for a standalone shell. Set the platform input to the Forge flake and run `nix flake lock` in the project. The templates omit unused fleet inputs.

Define shared tool sets in `devEnvs.slices` and select them with `devEnvs.shells`. `flakeModules.default` supplies the supported systems, the overlay on the project’s own Nixpkgs, the environment builder, the formatter and a lock check. Projects can override `systems`, `perSystem._module.args.pkgs` or `perSystem.formatter`. Set `devEnvs.allowUnfree` when a tool needs it. Import `flakeModules.envs` for environments alone or `overlays.default` for packages and wrappers. [Environment module](modules/dev/envs/builders.nix) · [Flake exports](modules/repo/exports.nix)

Run `nix develop .#<shell>` to enter a shell or add `--command <command>` for one command. For a project with setup steps, run `dev-setup <step>…` in that shell or `nix run .#<shell>-setup -- <step>…` from outside it. Omit the steps to run them all. In a managed shell, use `flakenv status` to see the selected project and `flakenv allow` to trust a new checkout. `flakenv exec -- <command>` uses the same directory selection for a single process. Each checkout keeps one current output per shell and system. An open shell or command holds its selected output until it leaves or exits. [CLI source](packages/flakenv/main.rs)

## [02]-[HOSTS]

| [INDEX] | [HOST]                                         | [ROLE]                      | [ENTRY_POINT]                  |
| :-----: | :--------------------------------------------- | :-------------------------- | :----------------------------- |
|  [01]   | [`macbook`](modules/hosts/macbook.nix)         | Apple Silicon workstation   | `darwinConfigurations.macbook` |
|  [02]   | [`sandbox`](modules/hosts/sandbox.nix)         | Disposable Linux guest      | `nix run .#vm-sandbox`         |
|  [03]   | [`workstation`](modules/hosts/workstation.nix) | Persistent Linux guest      | `nix run .#vm-workstation`     |
|  [04]   | [`derby`](modules/hosts/derby.nix)             | Storage and CI              | `nixosConfigurations.derby`    |
|  [05]   | [`lucky`](modules/hosts/lucky.nix)             | Shell history and Nix cache | `nixosConfigurations.lucky`    |

For an isolated sandbox with a read-only project, run `VZVM_SSH_PORT=auto VZVM_WORKSPACE="$PWD" VZVM_WORKSPACE_RO=1 nix run .#vm-sandbox`. Use the reported port with `ssh -p "$port" sandbox`. The guest mounts the share at `/workspace` on first access. Each run has its own state unless you set `VZVM_STATE_DIR` or `VZVM_PERSIST_STATE=1`.

Run `nix run .#install-workstation -- --unattended` to create a fresh Tart guest. Start it with `nix run .#vm-workstation`, then use `ssh workstation` over its local VM socket. For a stopped guest, `nix run .#install-workstation -- --recover` opens the installer console. The `workstation-iso` package also boots on a matching EFI hypervisor. [VM and installer module](modules/system/vm.nix)

Run `nix eval --json .#lib.inventory` for host identities and service addresses. Use `nix eval --json .#lib.nixosInventory` for the NixOS service and storage configuration. Lucky serves Atuin and the authenticated Niks3 binary cache, with PostgreSQL for both. Derby serves Nx Cache and RustFS and runs the dedicated GitHub Actions runner. [Inventory](modules/repo/drvs.nix) · [Endpoints and substituters](modules/system/network.nix)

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

| [INDEX] | [COMMAND]                              | [PURPOSE]                                    |
| :-----: | :------------------------------------- | :------------------------------------------- |
|  [01]   | `redeploy build`                       | Build the local host configuration           |
|  [02]   | `redeploy switch`                      | Build and activate the local host            |
|  [03]   | `redeploy switch --upgrade`            | Activate macOS and then update Homebrew apps |
|  [04]   | `redeploy upgrade`                     | Update Homebrew apps on macOS                |
|  [05]   | `redeploy clean --dry`                 | Preview store, generation, and cache cleanup |
|  [06]   | `redeploy clean`                       | Apply the cleanup                            |
|  [07]   | `redeploy generations`                 | List local system generations                |
|  [08]   | `redeploy diff`                        | Compare system generations                   |
|  [09]   | `redeploy rollback [generation]`       | Select a retained local generation           |
|  [10]   | `redeploy deploy --flake-ref REF HOST` | Deploy a locked candidate through deploy-rs  |
|  [11]   | `redeploy health [HOST]`               | Check service readiness                      |
|  [12]   | `redeploy install HOST`                | Install or resume a VPS                      |
|  [13]   | `redeploy repl`                        | Inspect the local host configuration         |
|  [14]   | `redeploy stats`                       | Inspect store and build statistics           |

A successful switch keeps only the selected generation. `redeploy switch --clean` also collects unused store paths and runs the fast cleaners. `redeploy clean` includes the full cache cleanup and store optimization. A rollback requires a generation that still exists. To restore an earlier configuration after cleanup, deploy its Git revision.

Fleet deployments use binary substitutes by default. Use `--local` to let the operator’s builders compile missing paths or `--target-build` to compile on the destination. `redeploy rollback HOST [generation]` selects a retained remote generation. VPS installation can repartition the target disk. [Deploy command](modules/system/redeploy.nix) · [Installer](modules/hosts/install.nix)

## [05]-[CONTRIBUTING]

Use [CLAUDE.md](CLAUDE.md) for module ownership, focused checks, formatting, and cross-system verification.
