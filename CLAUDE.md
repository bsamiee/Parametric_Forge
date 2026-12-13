# [CLAUDE]

Repository conventions for agents. `AGENTS.md` points to this file. Use the [README](README.md) for consumer setup and host operations.

## [01]-[MODULE_OWNERSHIP]

Keep `modules/` and `packages/` as the visible root directories. The root flake loads the module tree with `import-tree`, which skips paths beginning with `_`. [Flake](flake.nix)

| [INDEX] | [DIRECTORY]                                  | [OWNER]                                            |
| :-----: | :------------------------------------------- | :------------------------------------------------- |
|  [01]   | [`modules/hosts/`](modules/hosts/)           | Host schema, compositions, probes, and VPS install |
|  [02]   | [`modules/system/`](modules/system/)         | OS and Home Manager, networking, and redeploy      |
|  [03]   | [`modules/services/`](modules/services/)     | NixOS services                                     |
|  [04]   | [`modules/macos/`](modules/macos/)           | App catalog, Homebrew, and desktop preferences     |
|  [05]   | [`modules/apps/`](modules/apps/)             | Application-specific integrations and settings     |
|  [06]   | [`modules/dev/`](modules/dev/)               | Toolchains and project development environments    |
|  [07]   | [`modules/cli/`](modules/cli/)               | Command-line tools and wrappers                    |
|  [08]   | [`modules/media/`](modules/media/)           | Media tools and wrappers                           |
|  [09]   | [`modules/shell/`](modules/shell/)           | Shell initialization, prompt, and completion       |
|  [10]   | [`modules/terminal/`](modules/terminal/)     | Terminal profiles, key chords, and multiplexers    |
|  [11]   | [`modules/theme/`](modules/theme/)           | Theme colors and fonts                             |
|  [12]   | [`modules/packages/`](modules/packages/)     | Package sets, overlays, manifest, and pins         |
|  [13]   | [`modules/repo/`](modules/repo/)             | Outputs, checks, formatter, inventory, and CI      |
|  [14]   | [`modules/_templates/`](modules/_templates/) | Consumer templates                                 |
|  [15]   | [`packages/`](packages/)                     | Local recipes and their sources                    |

- Keep one subject per module. Declare typed `local` options in the scope of their consumer
- Place contributions under the appropriate `flake.modules` class or `local.wrappers`
- Keep public modules and overlays fleet-independent. Export modules through `config.processedFlake`. [Exports](modules/repo/exports.nix)
- Import `siteOptions` when an OS or Home Manager module needs site data, then read `config.local.site`
- Derive OS, Home Manager, SSH, and inventory data from the resolved host. Preserve caller overrides at typed leaves. [Hosts](modules/hosts/hosts.nix)
- Use the `local.ports` and `local.servicePorts` assertions for listeners. [Network and service owners](modules/system/network.nix)
- Derive client endpoints and Traefik routes from the effective service configuration
- Keep app identity and installation in the [catalog](modules/macos/catalog.nix). Put app policy in its native module or supported interface
- Keep personal and account-synced preferences editable. Seed defaults once when required and preserve existing profiles and later edits
- Name files for their subject. Keep product identifiers in the data rows consumed by reusable code
- Follow the path and root lock rules in `testRepoHygiene`. [Checks](modules/repo/checks.nix)
- Keep the repo and templates free of `.envrc` and `default.nix`
- Stage new and removed paths before evaluating a Git-backed flake so it sees the intended source

## [02]-[FILE_ORGANIZATION]

Group declarations under section dividers. Use the language's line comment marker. End section dividers at column 90 and omit trailing dashes on subsection dividers. Put a blank line on each side where the formatter allows it.

```text
# --- [SECTION] --------------------------------------------------------------------------

  # --- [GROUP]

  <member>
```

- Begin Nix modules with their arguments, imports, and direct aliases. Order `let` sections by dependency
- Keep shared data with its owner. Move single-use bindings into their consumer when readable
- Name sections for the option, file, tool, or output they contain. Keep the same subject name across platform branches
- Give each exported module key a subsection in a shared file. Keep declaration groups inside their `mkIf` or `mkMerge`
- Write `options.*` and `config.*` with dotted paths. Group settings, environment variables, and generated files by the program consuming them
- Use `[PACKAGE]` above a package expression. Label casks `[CASK]` and group config by table or tool
- Put Rust module declarations under `[COMPOSITION]`, re-exports under `[EXPORTS]`, and implementations with their types
- Use subject labels such as `[TYPES]`, `[CONSTANTS]`, `[MODELS]`, `[ERRORS]`, and `[OPERATIONS]` for code declarations
- Use `[WORKFLOW]` or `[ACTION]` followed by the applicable `[INPUTS]`, `[JOBS]`, or `[STEPS]`. Name each job subsection for its ID

| [INDEX] | [ORDER]                      | [CONTENTS]                     |
| :-----: | :--------------------------- | :----------------------------- |
|  [01]   | `[OPTIONS]`                  | Option declarations            |
|  [02]   | `[MODULE_ARGUMENTS]`         | Module arguments               |
|  [03]   | `[DEFINITIONS]`, `[CATALOG]` | Configuration and catalog rows |
|  [04]   | `[USER_SERVICES]`            | Systemd user services          |
|  [05]   | `[PACKAGES]`, `[HOMEBREW]`   | Package declarations           |
|  [06]   | Program or service name      | Native settings                |
|  [07]   | `[CONFIG_FILES]`             | Generated and linked files     |
|  [08]   | `[ACTIVATION]`, `[LAUNCHD]`  | Activation and launchd jobs    |
|  [09]   | `[ZSH_INIT]`, `[COMPLETION]` | Shell fragments and completion |
|  [10]   | `[OUTPUTS]`                  | Flake and per-system outputs   |

## [03]-[PACKAGE_CONTRACTS]

Use the spliced scope for `pkgs.local`, the wrapper module for `pkgs.wrapped`, the manifest for release and tool rows, and the pin file for resolved releases and extensions. [Overlay](modules/packages/_overlay.nix) · [Wrappers](modules/packages/wrappers.nix) · [Manifest](modules/packages/_manifest.nix) · [Pins](modules/packages/pins.json)

- Refer to upstream packages through `pkgs.<name>` and local siblings through unqualified arguments. The current recipe's own argument recurses
- Use the upstream name for `pkgs.local` overrides and `mkPackageOverride pkgs.<name>` where appropriate
- Keep `version` and `src` literal in recipes managed by `nix-update`. Put flags in `passthru.nixUpdate`
- Use `meta.hydraPlatforms = [ ]` to exclude an upstream-identical build from the cache plan
- Use `makeBinaryWrapper` for static wrappers and `makeShellWrapper` for wrappers with `--run`
- Use `writeShellApplication` for scripts with runtime inputs and `writeShellScriptBin` for a raw script
- Keep the flakenv crate free of a local `.cargo/` directory. Match the status bar's Zellij crates to the packaged Zellij release

## [04]-[RUNTIME_CONTRACTS]

- Declare tools, variables, routes, and explicit setup in the project flake. [Development shells](modules/dev/envs/shells.nix)
- Verify selection and restoration through the actual caller. Include a second worktree for route changes. [Integration](modules/dev/envs/flakenv.nix)
- Keep daemon settings and `flake.lib.ciNixConf` in the Nix module. Derive remote builders from declared capabilities. [Nix](modules/system/nix.nix)
- Inspect the effective daemon and worker configuration when changing build behavior
- Keep cache and GitHub credentials out of the store, source, and general session environment. [Secrets](modules/system/secrets.nix)
- Keep CI target selection in the Nix plan. [CI plan](modules/repo/ci.nix)
- Keep runner behavior in the released action. [Action](.github/actions/nix-env/action.yml)
- Test the distributed entry when changing the action. Prove cache publication with a retained closure and an independent substitution
- Preserve PostgreSQL's major-version switch inhibitor and application database and role identities. [PostgreSQL](modules/services/postgresql.nix)
- Use `nh search options --scope=nix-darwin` or `nh search options --scope=home-manager` for option discovery

## [05]-[VERIFICATION]

Run each build, check, test, install, cleanup, and prune in its own background terminal. Use a focused check during edits and run the final flake checks against a stable checkout.

| [INDEX] | [PURPOSE]           | [COMMAND]                                                                  |
| :-----: | :------------------ | :------------------------------------------------------------------------- |
|  [01]   | Nix formatting      | `nixfmt --check <file>`                                                    |
|  [02]   | Format and lint     | `nix fmt -- --ci`                                                          |
|  [03]   | Native flake checks | `nix flake check`                                                          |
|  [04]   | Cross-system eval   | `nix flake check --all-systems --no-build`                                 |
|  [05]   | One flake check     | `nix build .#checks.<system>.<name>`                                       |
|  [06]   | Homebrew casks      | `brew style modules/macos/Casks/*.rb`                                      |
|  [07]   | Effective option    | `nix eval .#darwinConfigurations.macbook.config.<attr>`                    |
|  [08]   | Derivation changes  | `nix eval --json .#lib.drvPaths`                                           |
|  [09]   | CI cache plan       | `nix eval --option allow-import-from-derivation false --json .#lib.ciPlan` |
|  [10]   | Benchmark options   | `nix run .#bench -- --help`                                                |
|  [11]   | Package audit       | `nix run .#hammer`                                                         |
|  [12]   | Preview pin updates | `nix run .#update-pins -- --dry-run`                                       |

Use the [check definitions](modules/repo/checks.nix) for invariants, generated shell scripts, and consumer contracts. [VM checks](modules/repo/vm-tests.nix) require the applicable Linux runtime. The [cache workflow](.github/workflows/build-cache.yml) selects the runners for each system.
