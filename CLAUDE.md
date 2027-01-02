# [CLAUDE]

Repository conventions for agents. `AGENTS.md` points to this file. Use the [README](README.md) for consumer setup and host operations.

## [01]-[MODULE_OWNERSHIP]

Keep `modules/` and `packages/` as the visible root directories. The root flake loads the module tree with `import-tree`, which skips paths beginning with `_`. [Flake](flake.nix)

| [INDEX] | [DIRECTORY]                              | [OWNER]                                          |
| :-----: | :--------------------------------------- | :----------------------------------------------- |
|  [01]   | [`modules/hosts/`](modules/hosts/)       | Host schema, compositions, and VPS install       |
|  [02]   | [`modules/system/`](modules/system/)     | OS and Home Manager, networking, and redeploy    |
|  [03]   | [`modules/services/`](modules/services/) | NixOS services                                   |
|  [04]   | [`modules/macos/`](modules/macos/)       | App catalog, Homebrew, and desktop preferences   |
|  [05]   | [`modules/windows/`](modules/windows/)   | Windows converge script, its data, and the VM    |
|  [06]   | [`modules/apps/`](modules/apps/)         | Application-specific integrations and settings   |
|  [07]   | [`modules/dev/`](modules/dev/)           | Toolchains and project development environments  |
|  [08]   | [`modules/cli/`](modules/cli/)           | Command-line tools and wrappers                  |
|  [09]   | [`modules/media/`](modules/media/)       | Media tools and wrappers                         |
|  [10]   | [`modules/shell/`](modules/shell/)       | Shell initialization, prompt, and completion     |
|  [11]   | [`modules/terminal/`](modules/terminal/) | Terminal profiles, key chords, and multiplexers  |
|  [12]   | [`modules/theme/`](modules/theme/)       | Theme colors and fonts                           |
|  [13]   | [`modules/packages/`](modules/packages/) | Package sets, overlays, manifest, and pins       |
|  [14]   | [`modules/repo/`](modules/repo/)         | Outputs, formatter, inventory, and CI            |
|  [15]   | [`packages/`](packages/)                 | Local recipes and their sources                  |

- Keep one subject per module. Declare typed `local` options in the scope of their consumer
- Place contributions under the appropriate `flake.modules` class or `local.wrappers`
- Keep flake modules and overlays independent of any host, and hide host aspects through flake-parts `touchup`. [Exports](modules/repo/exports.nix)
- Read site data from `config.local.site` in OS and Home Manager modules. Every host receives the same value
- Derive OS, Home Manager, SSH, and inventory data from the resolved host. [Hosts](modules/hosts/hosts.nix)
- Declare each socket under `local.listeners` with its address, port, transport and public reachability. [Network](modules/system/network.nix)
- Derive client endpoints and Traefik routes from the effective service configuration
- List host classes and Debian hostnames under `capabilities`, and MCP servers under `agents.mcp.requires`. [Site](modules/hosts/site.toml)
- Keep app identity and installation in the [catalog](modules/macos/catalog.nix). Put app policy in its native module or supported interface
- Keep personal and account-synced preferences editable. Seed defaults once when required and preserve existing profiles and later edits
- Name files for their subject. Keep product identifiers in the data rows consumed by reusable code
- Keep data that Debian or Windows converge reads in JSON, TOML or jq files beside its Nix owner, and import it there
- Keep the repo free of `.envrc` and `default.nix`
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
- Give each aspect key a subsection in a shared file. Keep declaration groups inside their `mkIf` or `mkMerge`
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
- Delete a recipe or override once nixpkgs-unstable ships its version, and keep only the patches and features nixpkgs lacks
- Keep `version` and `src` literal in `nix-update` recipes, flags in `passthru.updateScript = nix-update-script { extraArgs = [ ... ]; }`
- Give every pin an update path: a manifest row for release assets, `passthru.updateScript` for recipes, a lock file for tool bundles
- Weekly pin updates run on Linux, Homebrew casks included. Run `nix run .#update-pins` on a Mac to move recipes macOS alone builds
- Read the Node major through `pkgs.local.nodejs` and `pkgs.local.nodejs-slim`, which take the highest `nodejs_N` in nixpkgs
- Use `meta.hydraPlatforms = [ ]` to keep a build out of the cache plan when it matches nixpkgs, copies one fetched file or exceeds CI runner limits
- Use `makeBinaryWrapper` for static wrappers and `makeShellWrapper` for wrappers with `--run`
- Use `writeShellApplication` for scripts with runtime inputs and `writeShellScriptBin` for a raw script
- Keep the flakenv crate free of a local `.cargo/` directory. Match the status bar's Zellij crates to the packaged Zellij release

## [04]-[RUNTIME_CONTRACTS]

- Declare tools, variables, folders, and explicit setup in the project flake. [Development shells](modules/dev/envs/shells.nix)
- Keep tools with state on the machine (`flakenv`, `sccache`) in Home Manager modules, out of project shells
- Put project-specific shell dependencies under `perSystem.devShellInputs`: `read` for contents, `find` for existence, `list` for directory membership
- Keep toolchain inputs with the tool that reads them
- Use `redeploy switch` for this host, named hosts for a subset and `--all` for the fleet
- Use `redeploy boot HOST` to stage NixOS for a later boot
- Keep upgrades, `redeploy pins` and maintenance explicit
- Keep daemon settings and `flake.lib.ciNixConf` in the Nix module. Derive remote builders from declared capabilities. [Nix](modules/system/nix.nix)
- Inspect the effective daemon and worker configuration when changing build behavior
- Keep cache and GitHub credentials out of the store, source, and general session environment. [Secrets](modules/system/secrets.nix)
- Keep CI target selection in the Nix plan. Pushes build Linux outputs and Mac packages the cache lacks. [CI plan](modules/repo/ci.nix)
- Include installer closures with `ci-plan --include-recovery`
- Omit git hooks and local-equivalent CI lint, format, type, unit, or validation gates; keep CI strictly for builds, releases, and remote hosts
- Keep runner behavior in the released action. [Action](.github/actions/nix-env/action.yml)
- Use `nh search options --scope=nix-darwin` or `nh search options --scope=home-manager` for option discovery

## [05]-[COMMANDS]

Run each build, install, cleanup, and prune in its own background terminal.

| [INDEX] | [PURPOSE]            | [COMMAND]                                                                                             |
| :-----: | :------------------- | :---------------------------------------------------------------------------------------------------- |
|  [01]   | Format changed files | `nix fmt -- $(git diff --name-only --diff-filter=d HEAD) $(git ls-files --others --exclude-standard)` |
|  [02]   | Effective option     | `nix eval .#darwinConfigurations.macbook.config.<attr>`                                               |
|  [03]   | CI jobs and cache    | `nix run .#ci-plan`                                                                                   |
|  [04]   | Preview pin updates  | `nix run .#update-pins -- --dry-run`                                                                  |
|  [05]   | Input's store path   | `nix flake metadata --inputs-from . nixpkgs --json \| jq -r .path`                                    |

Name a checkout `git+file://$PWD` in `builtins.getFlake`. A bare path (`toString ./.`) copies ignored files into the store too.

`nix run .#blender-sdk-reference -- <directory>` replaces the Blender reference on macOS and x86-64 Linux. It runs `make python_stubs` with the pinned daily and its Git LFS checkout. `nix run .#rhino-sdk-reference -- <directory>` replaces the Rhino reference on macOS with the managed assemblies from the pinned disk image and the pinned C++ SDK.

`runners` of the [CI plan](modules/repo/ci.nix) names each system's runner. Job `build` takes its row from that plan. Jobs `plan`, `release` and `update` read repository variable `CI_RUNNERS`, which the cloud stack writes from `lib.infrastructure` at its own pin of this flake.
