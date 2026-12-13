# [PARAMETRIC_FORGE]

Nix platform for macOS and NixOS hosts, reusable packages, and project development environments.

## [01]-[PROJECT_ENVIRONMENTS]

A project's `flake.nix` imports the platform's flake module and names its shells. Run `nix flake lock` after writing it.

```nix
{
  inputs = {
    platform.url = "github:bsamiee/Parametric_Forge";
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

Define tool sets in `devEnvs.slices`, each also a `ci-<slice>` shell, and combine them with `devEnvs.shells`. A slice's `rust`, `python`, `node`, `java`, `dotnet`, `cpp` or `swift` attribute takes its toolchain from `rust-toolchain.toml`, `.python-version` or the `pyproject.toml` `requires-python`, the major in `package.json` (`devEngines`, `engines`, `packageManager`), `global.json`, and `CMakePresets.json`, `vcpkg.json` and `Package.swift`. Within a shell, slices merge per language: lists join and switches such as `python.sync` and `cpp.vcpkg` turn on when any slice sets them. A variable is a string, `null`, or `{ command = …; }`, whose output in the checkout root sets it and whose empty output leaves it unset. `devEnvs.routes` gives a folder, and the folders its uv workspace members name, a shell other than `default`. A project `hk.pkl` adds hk, pkl and the hook install to every shell and narrows `nix fmt` to Nix files, and an `sgconfig.yml` builds its custom-language grammars for shells holding ast-grep. The default shell's `editor` step links its executables, wrapped in the shell environment, at `.cache/editor-tools/bin`. Each shell's `versions` maps its executables to their releases for runners outside Nix. `flakeModules.default` supplies the supported systems, Forge's package set, the environment builder and the formatter. Projects can override `systems`, `perSystem._module.args.pkgs` or `perSystem.formatter`. Import `flakeModules.envs` for environments alone or `overlays.default` for packages and wrappers. [Environment module](modules/dev/envs/shells.nix) · [Toolchains](modules/dev/envs/_toolchains.nix) · [Tools](modules/dev/envs/_tools.nix) · [Flake exports](modules/repo/exports.nix)

Run `nix develop .#<shell>` to enter a shell or add `--command <command>` for one command. For a project with setup steps, run `dev-setup <step>…` in that shell or `nix run .#<shell>-setup -- <step>…` from outside it. Omit the steps to run them all. Shells and agents under the development folder enter their folder's environment without waiting on Nix: `flakenv` serves the captured environment, refreshes a stale one in the background, and builds a missing one there while the shell goes on with its own tools. `flakenv exec -- <command>` waits for a missing environment, `flakenv reload` captures it again, and `flakenv status` shows its state. A replaced environment stays rooted for two days, and one unused for two weeks goes at `redeploy clean`. [CLI source](packages/flakenv/main.rs)

## [02]-[HOSTS]

| [INDEX] | [HOST]                                 | [ROLE]                    | [ENTRY_POINT]                  |
| :-----: | :------------------------------------- | :------------------------ | :----------------------------- |
|  [01]   | [`macbook`](modules/hosts/macbook.nix) | Apple Silicon workstation | `darwinConfigurations.macbook` |
|  [02]   | [`sandbox`](modules/hosts/sandbox.nix) | Disposable Linux guest    | `nix run .#vm-sandbox`         |
|  [03]   | [`derby`](modules/hosts/derby.nix)     | Services, CI and builds   | `nixosConfigurations.derby`    |

For an isolated sandbox with a read-only project, run `VZVM_SSH_PORT=auto VZVM_WORKSPACE="$PWD" VZVM_WORKSPACE_RO=1 nix run .#vm-sandbox`. Use the reported port with `ssh -p "$port" sandbox`. The guest mounts the share at `/workspace` on first access. Each run has its own state unless you set `VZVM_STATE_DIR` or `VZVM_PERSIST_STATE=1`.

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

Successful switches keep only the selected generation. `redeploy switch --clean` also collects unused store paths and runs the fast cleaners. `redeploy clean` includes the full cache cleanup and store optimization. A rollback requires a generation that still exists. To restore an earlier configuration after cleanup, deploy its Git revision.

Fleet deployments use binary substitutes by default. Use `--local` to let the operator’s builders compile missing paths or `--target-build` to compile on the destination. `redeploy rollback HOST [generation]` selects a retained remote generation. VPS installation can repartition the target disk. [Deploy command](modules/system/redeploy.nix) · [Installer](modules/hosts/install.nix)

## [05]-[CONTRIBUTING]

Use [CLAUDE.md](CLAUDE.md) for module ownership, focused checks, formatting, and cross-system verification.
