# [DEPLOY_ISSUES]

Standing issues of a Forge switch, each with its cause.

## [01]-[ENTRY_POINT]

`redeploy` wraps `nh -q darwin <build|switch>` over `darwin-rebuild switch --flake <root>#<host>`:

- `-q` prints no evaluation or build progress, so a stalled evaluation and a long compile show the same silence
- README [08] names `redeploy` the only activation path, and names `darwin-rebuild` only in the first-switch bootstrap of [13]

## [02]-[NIX_SETTINGS]

Determinate Nix reads these rows from `/etc/nix/nix.conf` and `nix.custom.conf`:

| [INDEX] | [SETTING]    | [VALUE] | [EFFECT]                                                                                    |
| :-----: | :----------- | :------ | :------------------------------------------------------------------------------------------ |
|  [01]   | `eval-cores` | `0`     | Parallel evaluation deadlocks on infinite recursion at 0% CPU in place of reporting it      |
|  [02]   | `eval-cache` | `false` | Every run evaluates the whole configuration again                                           |
|  [03]   | `cores`      | `0`     | Each build takes every core                                                                 |
|  [04]   | `max-jobs`   | `auto`  | One build per core runs at once, so concurrent builds oversubscribe the CPU many times over |
|  [05]   | `sandbox`    | `false` | Builds see the host system, so a build's result can depend on machine state                 |
|  [06]   | `keep-going` | `true`  | Unrelated builds finish past a failed package, and the run reports failure only at its end  |
|  [07]   | `warn-dirty` | `false` | Switches from a dirty tree build uncommitted edits of tracked files without a warning       |

Untracked files stay invisible to the flake, so a tracked file reading an untracked one fails evaluation. `--option eval-cores 1 --show-trace` turns a deadlocked evaluation into an error naming the cycle.

## [03]-[SOURCE_BUILDS]

27 `<attr>-current` rows build a release newer than nixpkgs on nixpkgs' recipe, so no binary cache holds them and each compiles on this Mac:

| [INDEX] | [ROW]                             | [BUILT_FROM_SOURCE_FOR]                                 | [COMPILE] |
| :-----: | :-------------------------------- | :------------------------------------------------------ | :-------- |
|  [01]   | `zellij-current`                  | 3 Forge patches, 4 main-branch commits                  | Rust      |
|  [02]   | `atuin-current`                   | 3 Forge patches                                         | Rust      |
|  [03]   | `mise-current`                    | 2 Forge patches                                         | Rust      |
|  [04]   | `bottom-current`                  | Nightly commit                                          | Rust      |
|  [05]   | `ffmpeg-full-current`             | Newest release, whisper filter on `whisper-cpp-current` | C         |
|  [06]   | `whisper-cpp-current`             | Newest release, recipe override                         | C++       |
|  [07]   | `openimageio-current`             | Newest release, recipe override and inputs              | C++       |
|  [08]   | `opencolorio-current`             | Newest release, recipe override and inputs              | C++       |
|  [09]   | `openexr-current`                 | Newest release                                          | C++       |
|  [10]   | `assimp-current`                  | Newest release                                          | C++       |
|  [11]   | `vips-current`                    | Newest release, inputs                                  | C         |
|  [12]   | `mupdf-current`                   | Newest release, Forge patch, no GL viewer               | C         |
|  [13]   | `mpv-current`                     | Git commit                                              | C         |
|  [14]   | `harfbuzz-current`                | Newest release, recipe override                         | C++       |
|  [15]   | `wireshark-cli-current`           | Release candidate                                       | C         |
|  [16]   | `fontforge-current`               | 2 main-branch commits                                   | C         |
|  [17]   | `jdupes-current`                  | Newest release                                          | C         |
|  [18]   | `manim-current`                   | Prerelease                                              | Python    |
|  [19]   | `yt-dlp-current`                  | Nightly, input `ffmpeg-full-current`                    | Python    |
|  [20]   | `gallery-dl-current`              | Git commit, input `yt-dlp-current`                      | Python    |
|  [21]   | `fonttools-current`               | Newest tag, prereleases included                        | Python    |
|  [22]   | `svgo-current`                    | 2 main-branch commits                                   | Node      |
|  [23]   | `powershell-current`              | Newest `osx-arm64` release archive, repackaged          | None      |
|  [24]   | `nerd-fonts-symbols-only-current` | Newest release                                          | Font      |
|  [25]   | `scheherazade-new-current`        | Newest release                                          | Font      |
|  [26]   | `zsh-you-should-use-current`      | Forge patch                                             | Script    |
|  [27]   | `nvfetcher-current`               | Forge patch                                             | Haskell   |

Forge also compiles its own Zellij status-bar plugin for `wasm32-wasip1`, and `llvmPackages_23.lldb`, which Hydra holds no `aarch64-darwin` build of.

## [04]-[RECIPE_DRIFT]

Each row reuses nixpkgs' recipe for an older release, so flags and patches written for that release break when the newer source builds:

- `ffmpeg-full-current` -> FFmpeg 9 removed `--disable-opengl`, and nixpkgs' `openapv-1.1-compat.patch` stopped applying
- `llvmPackages_23.lldb` -> `tools/driver/CMakeLists.txt` forces ad-hoc `codesign`, which the build cannot run

`nix flake check` skips the system build, so drift surfaces only during a switch.

## [05]-[BUILD_COST]

Rebuild time follows from how derivations change:

- Any attribute edit on a row (a check flag, a build profile, a patch) changes its derivation and every dependent, so each one compiles again
- Rust release profiles with `lto = true` run their final optimization on one core for the whole program, so `mise-current` overrides its `serious` profile to thin LTO
- Garbage collection keeps only the live system's runtime closure, so a rebuilt row's build-time inputs download again at the next change

## [06]-[EVAL_FETCHES]

`overlays/default.nix` passes `fetchurl`, `fetchgit`, `fetchFromGitHub`, and `dockerTools` to `_sources/generated.nix` and no `fetchTarball`, so its `fetchTarball` sources resolve to `builtins.fetchTarball`:

- Downloads run inside evaluation, one at a time, and evaluation waits on each
- Garbage collection deletes the fetched trees, as nothing roots them, so the next evaluation downloads every one again

## [07]-[ACTIVATION]

Home Manager runs 31 activation steps per switch, and these reach the network or add time to each one:

- `appStoreApps` (`mas`), `dotnetTools`, `npmTools`, and `installVSCodeExtensions` -> whenever a tool or extension is missing or its version moved
- `uvTools` -> `uv tool install` for every row on every switch, one after another
- `injectSecretsFromVault` -> `op read` against 1Password on every switch

Homebrew activation runs with `onActivation.upgrade = true` and greedy casks (`wezterm@nightly` is unpinned with `sha256 :no_check`), so each switch's duration and installed versions follow upstream releases.
