{
  config,
  inputs,
  lib,
  ...
}:
let
  inherit (lib) mkOption types;
  inherit (config.local) users;
  flakeSystems = config.systems;

  # --- [ENV_SCHEMA] ---------------------------------------------------------------------

  # path, variables, and setup take { pkgs, root }, root marking the worktree a shell resolves at entry
  rootMarker = "@root@";
  commandType = types.submodule { options.command = mkOption { type = types.str; }; };
  valueType = types.either types.str commandType;
  stepType = types.submodule {
    options = {
      # Worktree-relative directory the step runs in
      dir = mkOption {
        type = types.str;
        default = ".";
      };
      run = mkOption { type = types.str; };
    };
  };
  envType = types.submodule {
    options = {
      repository = mkOption {
        type = types.enum (lib.concatMap (user: lib.attrNames user.repositories) (lib.attrValues users));
      };
      # Worktree-relative case patterns, the row covering every directory below one; none covers the worktree
      subpaths = mkOption {
        type = types.listOf (types.strMatching "[A-Za-z0-9._/*-]+");
        default = [ ];
      };
      # Hooks enter rows that set it, and every other directory keeps mise
      activate = mkOption {
        type = types.bool;
        default = false;
      };
      systems = mkOption {
        type = types.listOf (types.enum flakeSystems);
        default = flakeSystems;
      };
      packages = mkOption {
        type = types.functionTo (types.listOf types.package);
        default = _: [ ];
      };
      # A rustup toolchain file, or its [toolchain] table
      rust = mkOption {
        type = types.nullOr (types.either types.path (types.attrsOf types.anything));
        default = null;
      };
      # PATH entries ahead of the row's tools
      path = mkOption {
        type = types.functionTo (types.listOf valueType);
        default = _: [ ];
      };
      # A null value unsets the variable
      variables = mkOption {
        type = types.functionTo (types.attrsOf (types.nullOr valueType));
        default = _: { };
      };
      # Idempotent steps that write into the worktree, which `<name>-setup` runs and no hook does
      setup = mkOption {
        type = types.functionTo (types.listOf stepType);
        default = _: [ ];
      };
    };
  };

  # --- [SHELL_CODE] ---------------------------------------------------------------------

  # Sets __forge_root to the worktree holding $1 and __forge_repo to the main checkout of its repository
  rootFunction = ''
    __forge_env_root() {
      __forge_root=$1 __forge_repo=
      while :; do
        if [ -d "$__forge_root/.git" ]; then
          __forge_repo=$__forge_root
          return 0
        elif [ -f "$__forge_root/.git" ]; then
          read -r __forge_repo <"$__forge_root/.git" || :
          __forge_repo=''${__forge_repo#gitdir: }
          case $__forge_repo in
            /*) ;;
            *) __forge_repo=$__forge_root/$__forge_repo ;;
          esac
          case $__forge_repo in
            */worktrees/*)
              __forge_repo=''${__forge_repo%/worktrees/*}
              __forge_repo=''${__forge_repo%/.git}
              return 0
              ;;
          esac
          __forge_repo=
        fi
        [ -n "$__forge_root" ] || return 1
        __forge_root=''${__forge_root%/*}
      done
    }
  '';
  # Strings and setup steps read the root inside double quotes, commands as one shell word
  atRoot = lib.replaceStrings [ rootMarker ] [ "\${__forge_root}" ];
  shellValue =
    value:
    if lib.isAttrs value then
      ''"$(${lib.replaceStrings [ rootMarker ] [ ''"$__forge_root"'' ] value.command})"''
    else
      ''"${atRoot (lib.escape [ "\\" "\"" "$" "`" ] value)}"'';

  # --- [ENV_BUILDER] --------------------------------------------------------------------

  mkRustToolchain =
    pkgs: spec:
    let
      rustBin = inputs.rust-overlay.lib.mkRustBin { } pkgs;
    in
    if builtins.isPath spec then
      rustBin.fromRustupToolchainFile spec
    else
      rustBin.fromRustupToolchain spec;
  mkEnv =
    pkgs: name: row:
    let
      args = {
        inherit pkgs;
        root = rootMarker;
      };
      variables = row.variables args;
      steps = row.setup args;
      packages = row.packages pkgs ++ lib.optional (row.rust != null) (mkRustToolchain pkgs row.rust);
      set = lib.filterAttrs (_: value: value != null) variables;
      # Assigns PATH entries ahead of the shell words `tail` and the variables, then exports them, so substitutions keep their status (SC2155)
      enter =
        tail:
        lib.concatLines (
          [
            (lib.concatStringsSep " " (
              [ "PATH=${lib.concatStringsSep ":" (map shellValue (row.path args) ++ tail)}" ]
              ++ lib.mapAttrsToList (name: value: "${name}=${shellValue value}") set
            ))
            "export ${toString ([ "PATH" ] ++ lib.attrNames set)}"
          ]
          ++ lib.optional (
            set != variables
          ) "unset ${toString (lib.attrNames (removeAttrs variables (lib.attrNames set)))}"
        );
      resolve = ''
        ${rootFunction}
        __forge_env_root "$PWD" || __forge_root=$PWD
      '';
      setup = pkgs.writeShellApplication {
        name = "${name}-setup";
        runtimeInputs = packages;
        text = ''
          ${resolve}
          ${enter [ ''"$PATH"'' ]}
          ${lib.concatMapStrings (step: ''
            (cd ${shellValue "${rootMarker}/${step.dir}"} && ${atRoot step.run})
          '') steps}
        '';
      };
      tools = pkgs.buildEnv {
        name = "${name}-env";
        paths = packages ++ lib.optional (steps != [ ]) setup;
        pathsToLink = [
          "/bin"
          "/share"
        ];
      };
    in
    {
      inherit tools;
      enter = enter [
        ''"${tools}/bin"''
        ''"$PATH"''
      ];
      names = [ "PATH" ] ++ lib.attrNames variables;
      shell = pkgs.mkShellNoCC {
        inherit name;
        packages = [ tools ];
        shellHook = ''
          ${resolve}
          ${enter [ ''"$PATH"'' ]}
          unset __forge_root __forge_repo
          unset -f __forge_env_root
        '';
        passthru = { inherit tools; };
      };
    };
  # The hook text of the rows a user's repositories under devRoot activate: one resolver for zsh and bash
  mkEnvHook =
    {
      pkgs,
      devRoot,
      repositories,
    }:
    let
      inherit (pkgs.stdenv.hostPlatform) system;
      rows = lib.filterAttrs (
        _: row: row.activate && lib.elem system row.systems && lib.elem row.repository repositories
      ) config.local.envs;
      built = lib.mapAttrs (mkEnv pkgs) rows;
      # Each row covers its subpaths, or with none the whole worktree
      coverage = lib.concatLists (
        lib.mapAttrsToList (
          name: row:
          map (subpath: {
            inherit name subpath;
            inherit (row) repository;
          }) (if row.subpaths == [ ] then [ "" ] else row.subpaths)
        ) rows
      );
      arms = map (
        {
          name,
          subpath,
          repository,
        }:
        let
          repo = lib.escapeShellArg "${devRoot}/${repository}:";
        in
        if subpath == "" then
          "${repo}*) _e=${name} ;;"
        else
          "${repo}/${subpath}|${repo}/${subpath}/*) _e=${name} ;;"
      ) (lib.sort (a: b: lib.stringLength a.subpath > lib.stringLength b.subpath) coverage);
    in
    assert lib.assertMsg (lib.allUnique (
      map (arm: "${arm.repository}/${arm.subpath}") coverage
    )) "local.envs: activated rows cover one directory twice";
    ''
      ${rootFunction}
      __forge_env_keep() {
        local _n _v
        for _n in "$@"; do
          if eval "[ -n \"\''${$_n+x}\" ]"; then
            eval "_v=\$$_n"
            printf -v _v %q "$_v"
            __FORGE_ENV_UNDO="$__FORGE_ENV_UNDO export $_n=$_v;"
          else
            __FORGE_ENV_UNDO="$__FORGE_ENV_UNDO unset $_n;"
          fi
        done
      }
      __forge_env_leave() {
        [ -n "''${__FORGE_ENV-}" ] || return 0
        eval "$__FORGE_ENV_UNDO"
        unset __FORGE_ENV __FORGE_ENV_UNDO
      }
      __forge_env_hook() {
        local _e=
        if __forge_env_root "$PWD"; then
          case "$__forge_repo:''${PWD#"$__forge_root"}" in
            ${lib.concatLines arms}
          esac
        fi
        if [ "$_e|$__forge_root" != "''${__FORGE_ENV-}" ]; then
          __forge_env_leave
          case $_e in
            ${lib.concatMapAttrsStringSep "\n" (name: env: ''
              ${name})
                __FORGE_ENV_UNDO=
                __forge_env_keep ${toString env.names}
                ${env.enter}
                export __FORGE_ENV="$_e|$__forge_root" __FORGE_ENV_UNDO
                ;;
            '') built}
          esac
        fi
        unset __forge_root __forge_repo
      }
    '';
in
{

  # --- [OPTIONS] ------------------------------------------------------------------------

  options.local.envs = mkOption {
    type = types.attrsOf envType;
    default = { };
  };

  # --- [MODULE_ARGUMENTS] ---------------------------------------------------------------

  config._module.args = { inherit mkEnvHook mkRustToolchain; };

  # --- [DEFINITIONS] --------------------------------------------------------------------

  config.local.envs.zellij-statusbar = {
    repository = lib.head (lib.unique (lib.mapAttrsToList (_: user: user.flakeRepository) users));
    subpaths = [ "packages/zellij-statusbar" ];
    activate = true;
    rust = ../../../packages/zellij-statusbar/rust-toolchain.toml;
    # .cargo/config.toml runs wasm32-wasip1 tests through it
    packages = pkgs: [ pkgs.wasmtime ];
  };

  # --- [OUTPUTS] ------------------------------------------------------------------------

  config.perSystem =
    { pkgs, system, ... }:
    {
      devShells = lib.mapAttrs (name: row: (mkEnv pkgs name row).shell) (
        lib.filterAttrs (_: row: lib.elem system row.systems) config.local.envs
      );
    };
}
