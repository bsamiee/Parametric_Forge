# [CLAUDE]

Agent conventions and verification commands for `Parametric_Forge`, a `nix-darwin` and Home Manager flake for `macbook` (`aarch64-darwin`).

## [01]-[FOLDER_BOUNDARIES]

Each top-level directory owns one evaluation scope (`flake/`, `darwin/`, and `home/` load automatically via `import-tree`):

| [INDEX] | [DIRECTORY]          | [OWNERSHIP]                                                                          |
| :-----: | :------------------- | :----------------------------------------------------------------------------------- |
|  [01]   | `flake/`             | Flake-parts modules (`hosts`, `nixpkgs`, `packages`, `checks`, `formatting`)         |
|  [02]   | `darwin/`            | System-scope `nix-darwin` modules (`nix`, `homebrew`, `environment`, `security`)     |
|  [03]   | `darwin/Casks/`      | Local Homebrew tap `local/casks` cask files                                          |
|  [04]   | `home/`              | User-scope Home Manager modules (`apps`, `cli`, `dev`, `macos`, `media`, `terminal`) |
|  [05]   | `packages/`          | Source-built and patched derivations auto-imported into `pkgs.local`                 |
|  [06]   | `overlays/`          | Binary releases (`releases.nix`), metadata (`manifest.nix`), pins (`generated.json`) |
|  [07]   | `.config/`           | Repo `mise.toml` (Doppler env) and `nvfetcher.toml`                                  |
|  [08]   | `.github/workflows/` | `macos-26` CI flake checks and staged `niks3` binary cache builds                    |

Structural rules:

- Keep system-scope declarations in `darwin/` and user-scope declarations in `home/`; never mix scopes in one module
- Stage new files with `git add` before evaluating, formatting, or building (Nix flakes ignore untracked files)
- Keep `darwin/environment.nix` as sole owner of `PATH` and shared environment variables
- Keep `home/profile/theme.nix` as sole owner of palette tokens and `home/terminal/chords.nix` as sole owner of key chords
- Keep `overlays/generated.json` as the sole `nvfetcher` output; never recreate `overlays/generated.nix` or add linter excludes
- Use `pkgs.writeShellApplication` for scripts with runtime dependencies and `pkgs.writeShellScriptBin` for closure-free one-liners

## [02]-[LOCAL_PACKAGES]

`overlays/releases.nix` builds `pkgs.local` through `lib.makeScope prev.newScope`, combining binary release recipes with `lib.filesystem.packagesFromDirectoryRecursive` over `packages/`.

Every file in `packages/` is evaluated with `self.callPackage` inside `pkgs.local`. To avoid infinite recursion, override upstream nixpkgs packages through `pkgs.<name>.overrideAttrs` (or `(pkgs.<name>.override { ... }).overrideAttrs`) and accept local sibling packages as unqualified function arguments (`whisper-cpp`, `openexr`, `opencolorio`, `ffmpeg-full`).

Package conventions:

| [INDEX] | [AVOID]                                                 | [USE]                                                                  |
| :-----: | :------------------------------------------------------ | :--------------------------------------------------------------------- |
|  [01]   | `<name>.overrideAttrs` on an unqualified self-name arg  | Override `pkgs.<name>.overrideAttrs` explicitly                        |
|  [02]   | Naming overrides `<name>-current` or shadowing `pkgs.*` | Export under `pkgs.local.<name>` with canonical upstream name          |
|  [03]   | Hardcoding host paths under `sandbox = "relaxed"`       | Use Nix store inputs (`config.programs.zsh.package`, `darwin.sigtool`) |
|  [04]   | Keeping nixpkgs `passthru.updateScript` on overrides    | Remove `updateScript` and declare `passthru.nixUpdate = [ ... ]`       |

Binary releases and extension pins read `overlays/generated.json` through `overlays/manifest.nix`. Reserve `__noChroot = true` for derivations that must read macOS host data (`coderabbit`).

## [03]-[BINARY_CACHE_AND_SECRETS]

Private binary cache `https://nix-cache.parametric-arsenal.cloud` (`niks3` v1.19.0 backed by Cloudflare R2) requires authentication for reads and writes (`401` unauthenticated):

- Local Nix reads authenticate through `netrc-file = ~/.local/state/op/nix-netrc` (mode `0600`), written out-of-store by `secrets-refresh`
- Never write netrc credentials, API tokens, or signing keys into `/nix/store`, flake files, or git history
- GitHub Actions (`macos-26` in `.github/workflows/build-cache.yml`) authenticates via OIDC (`id-token: write`, `Mic92/niks3-action@v1`)
- `niks3` OIDC policy restricts push access to `bsamiee/Parametric_Forge` on `refs/heads/main`; keep workflow `permissions` least-privilege
- `redeploy switch` builds locally and never pushes to the binary cache; CI populates `nix-cache.parametric-arsenal.cloud`

## [04]-[COMMANDS_AND_VERIFICATION]

Run every check standalone from repository root:

| [INDEX] | [TASK]                             | [COMMAND]                                               |
| :-----: | :--------------------------------- | :------------------------------------------------------ |
|  [01]   | Format and lint repository         | `nix fmt -- --ci`                                       |
|  [02]   | Run flake eval and static checks   | `nix flake check`                                       |
|  [03]   | Lint local Homebrew casks          | `brew style darwin/Casks/*.rb`                          |
|  [04]   | Update all source and binary pins  | `nix run .#update-pins`                                 |
|  [05]   | Update `packages/` or one package  | `nix run .#update-pins -- --packages` or `... -- <pkg>` |
|  [06]   | Update `nvfetcher` pins only       | `nix run .#update-pins -- --nvfetcher`                  |
|  [07]   | Build host configuration           | `redeploy build`                                        |
|  [08]   | Activate host configuration        | `redeploy switch`                                       |
|  [09]   | Activate and upgrade Homebrew apps | `redeploy switch --upgrade`                             |
|  [10]   | Upgrade Homebrew apps only         | `redeploy upgrade`                                      |
|  [11]   | Inspect configuration in REPL      | `redeploy repl`                                         |
|  [12]   | Refresh 1Password cache and netrc  | `secrets-refresh`                                       |

Verification checklist after edits:

- Run `nix fmt -- --ci` and `nix flake check` after every change
- Run `brew style darwin/Casks/*.rb` after editing `darwin/Casks/`
- Run `redeploy build` (or `redeploy switch` when applying locally) to verify full Darwin system closure
