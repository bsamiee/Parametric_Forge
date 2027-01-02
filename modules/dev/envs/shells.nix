{
  cargoHome,
  config,
  dockerDaemon,
  inputs,
  lib,
  nixFor,
  site,
  ...
}:
let
  inherit (lib) mkOption types;
  inherit (config.flake.lib.ciNixConf) base;
  inherit (config.local) sandboxServices sandboxVariables;
  option = type: default: mkOption { inherit type default; };

  # --- [MERGE] --------------------------------------------------------------------------

  merge = lib.zipAttrsWith (
    _: stated:
    let
      values = lib.remove null stated;
      last = if values == [ ] then null else lib.last values;
    in
    {
      list = lib.unique (lib.concatLists values);
      bool = lib.any lib.id values;
      set = if lib.isDerivation last then last else merge values;
    }
    .${builtins.typeOf last} or last
  );

  # --- [FLAKE_MODULE] -------------------------------------------------------------------

  inherit (site.workspace) setup headless;
  envs =
    {
      flake-parts-lib,
      self,
      withSystem,
      ...
    }:
    let
      relative = path: lib.removePrefix "/" (toString (/. + "/${path}"));
      exists = path: builtins.pathExists "${self}/${path}";
      text = path: lib.optionalString (exists path) (builtins.readFile "${self}/${path}");
    in
    {
      key = "platform:flakeModules.envs";
      options.perSystem = flake-parts-lib.mkPerSystemOption (
        {
          config,
          options,
          pkgs,
          ...
        }:
        let
          cfg = config.devEnvs;
          inherit (config) devShellInputs;
          projects =
            tool:
            cfg
            |> lib.attrValues
            |> lib.catAttrs tool
            |> lib.remove null
            |> map (spec: spec.project or ".")
            |> lib.unique;
          toml = pkgs.formats.toml { };
          program = package: package.meta.mainProgram or package;
          sandboxProfilePath = ".cache/${pkgs.local.navgan.pname}/profile.toml";
          concat = field: lib.concatMap (part: part.${field} or [ ]);
          merged = field: parts: lib.mergeAttrsList (map (part: part.${field} or { }) parts);
          out = placeholder "out";
          without = directory: ''
            PATH=:$PATH:
            until [[ $PATH != *:${directory}:* ]]; do PATH=''${PATH//:${directory}:/:}; done
            PATH=''${PATH#:}
            PATH=''${PATH%:}
          '';
          file = path: text: ''
            mkdir -p "$out/${dirOf path}"
            printf '%s\n' ${lib.escapeShellArg text} >"$out/${path}"
            ${lib.optionalString (lib.hasPrefix "#!" text) ''chmod +x "$out/${path}"''}
          '';
          rows = import ./_toolchains.nix {
            inherit
              cargoHome
              exists
              inputs
              lib
              pkgs
              projects
              relative
              text
              ;
          };
          environment = types.submodule {
            options = {
              requires = option (types.listOf types.str) [ ];
              folders = option (types.listOf types.str) [ ];
              packages = option (types.listOf types.package) [ ];
              libraries = option (types.listOf types.package) [ ];
              variables = option (types.attrsOf (types.nullOr types.str)) { };
              links = option (types.attrsOf types.str) { };
              setup = option (types.attrsOf (
                types.coercedTo types.str (run: { inherit run; }) (
                  types.submodule {
                    options = {
                      dir = option types.str ".";
                      needs = option (types.listOf types.str) [ ];
                      editor = option types.bool false;
                      run = mkOption { type = types.lines; };
                    };
                  }
                )
              )) { };
            }
            // lib.mapAttrs (_: _: option (types.nullOr (types.attrsOf types.raw)) null) rows;
          };

          # --- [ENVIRONMENT]

          mkShell =
            name: _:
            let
              closure = member: lib.concatMap closure cfg.${member}.requires ++ [ member ];
              members = map (member: cfg.${member}) (lib.unique (closure name));
              specs = lib.concatMapAttrs (
                tool: row:
                let
                  stated = lib.remove null (lib.catAttrs tool members);
                in
                lib.optionalAttrs (stated != [ ]) {
                  ${tool} = merge (map (spec: row.defaults spec // spec) stated);
                }
              ) rows;
              tools = lib.mapAttrs (tool: rows.${tool}.render) specs;
              needs = lib.mapAttrsToList (tool: rows.${tool}.sandbox or (_: { })) specs;
              parts = lib.attrValues tools ++ members;
              all = field: concat field parts;
              sources = field: if sandbox.enable then concat field profileShells else all field;
              every = field: merged field parts;
              packages = lib.unique (all "packages");
              libraries = lib.unique (all "libraries");
              variables =
                every "variables"
                // lib.optionalAttrs (libraries != [ ]) {
                  NIX_LD = pkgs.stdenv.cc.bintools.dynamicLinker;
                  NIX_LD_LIBRARY_PATH = "${lib.makeLibraryPath libraries}\${NIX_LD_LIBRARY_PATH:+:$NIX_LD_LIBRARY_PATH}";
                };
              links =
                every "links"
                // lib.optionalAttrs (name == "default") { ".cache/editor-tools" = "${profile}/editor-tools"; }
                // lib.optionalAttrs sandbox.enable { ${sandboxProfilePath} = toString sandboxProfile; };
              steps = every "setup";
              launchers = lib.concatMap (launchers: launchers pkgs.stdenv.hostPlatform) (
                lib.catAttrs "launchers" (lib.attrValues (lib.intersectAttrs tools rows))
              );
              programs = lib.optionals sandbox.enable (
                lib.unique (
                  sandbox.programs
                  ++ concat "programs" needs
                  ++ lib.optional sandbox.docker (program pkgs.local.docker-client)
                  ++ lib.optionals sandbox.drivers (
                    map program (all "drivers" ++ lib.intersectLists (concat "checkers" needs) packages) ++ [ setup ]
                  )
                )
              );
              profile = pkgs.buildEnv {
                name = "${name}-profile";
                paths = packages;
                ignoreCollisions = true;
                pathsToLink = [
                  "/bin"
                  "/share/aclocal"
                  "/share/cmake"
                  "/share/pkgconfig"
                  "/share/zsh"
                ];
                derivationArgs = {
                  allowSubstitutes = true;
                  preferLocalBuild = false;
                };
                postBuild = ''
                  shopt -s nullglob
                  ${file "editor-tools/dev-exec" ''
                    #!${pkgs.runtimeShell}
                    root=$(CDPATH="" cd -- "''${0%/*}" && pwd)
                    ${without ''"$root"''}
                    until [[ -f $root/flake.lock || -z $root ]]; do root=''${root%/*}; done
                    tool=(${pkgs.runtimeShell} -c ${lib.escapeShellArg ''
                      unset VIRTUAL_ENV
                      ${without ''"${out}/sandbox/bin"''}
                      exec "$@"
                    ''} "$0" "''${0##*/}" "$@")
                    type -P flakenv >/dev/null && exec flakenv exec --root "$root" --dev-shell ${name} -- "''${tool[@]}"
                    exec nix develop "$root#${name}" --command "''${tool[@]}"
                  ''}
                  mkdir -p "$out/editor-tools/bin" "$out/sandbox/bin"
                  for path in "$out"/bin/*; do ln -s ../dev-exec "$out/editor-tools/bin/''${path##*/}"; done
                  for called in ${lib.escapeShellArgs programs}; do ln -s ${pkgs.local.navgan.systemExecutable} "$out/sandbox/bin/$called"; done
                '';
              };
              sorted = lib.toposort (
                a: b:
                a.name != b.name && builtins.match ".*\\$(\\{[!#]?)?${a.name}([^A-Za-z0-9_].*)?" b.value != null
              ) (lib.attrsToList (lib.filterAttrs (_: value: value != null) variables));
              ordered =
                sorted.result or (throw "devEnvs.${name}: cyclic variable reference: ${
                  lib.concatMapStringsSep " -> " (variable: variable.name) sorted.cycle
                }");
              activation = pkgs.runCommand "${name}-activation" { } (
                file "activate" ''
                  PRJ_ROOT=$PWD
                  until [[ -f $PRJ_ROOT/flake.lock || -z $PRJ_ROOT ]]; do PRJ_ROOT=''${PRJ_ROOT%/*}; done
                  PRJ_ROOT=''${PRJ_ROOT:-$PWD} XDG_CACHE_HOME=''${XDG_CACHE_HOME:-$HOME/.cache}
                  export PRJ_ROOT XDG_CACHE_HOME PATH="${
                    lib.concatMapStrings (path: "${path}:") (all "path")
                  }${profile}/bin''${PATH:+:$PATH}"
                  ${lib.concatMapStrings (key: "unset ${key}\n") (
                    lib.attrNames (lib.filterAttrs (_: v: v == null) variables)
                  )}
                  ${lib.concatMapStrings (variable: ''
                    ${variable.name}="${variable.value}"; [[ -n ''$${variable.name} ]] && export ${variable.name} || unset ${variable.name}
                  '') ordered}
                  ${lib.optionalString (launchers != [ ]) ''
                    if type -P sccache >/dev/null; then
                      export ${lib.concatMapStringsSep " " (key: "${key}=sccache") launchers} SCCACHE_BASEDIRS="${
                        lib.concatStringsSep ":" (all "basedirs" ++ [ "$PRJ_ROOT" ])
                      }"
                    else
                      unset ${toString launchers} SCCACHE_BASEDIRS
                    fi
                  ''}
                  ${lib.optionalString sandbox.enable ''
                    [[ -e "$PRJ_ROOT/${dirOf sandboxProfilePath}/.gitignore" ]] || {
                      mkdir -p -- "$PRJ_ROOT/${dirOf sandboxProfilePath}" &&
                        printf '%s\n' '*' >"$PRJ_ROOT/${dirOf sandboxProfilePath}/.gitignore"
                    }
                  ''}
                  ${lib.optionalString (links != { }) ''
                    link() { [[ -z $2 || $1 -ef $2 ]] || { mkdir -p -- "''${1%/*}" && ${lib.getExe' pkgs.coreutils "ln"} -sfT -- "$2" "$1"; }; }
                    ${lib.concatMapAttrsStringSep "\n" (link: target: ''link "$PRJ_ROOT/${link}" "${target}"'') links}
                    unset -f link
                  ''}
                  ${lib.optionalString (!sandbox.enable) ''
                    [[ ! -L "$PRJ_ROOT/${sandboxProfilePath}" ]] || rm -f -- "$PRJ_ROOT/${sandboxProfilePath}"
                  ''}
                ''
                + file "entry" ''
                  source ${out}/activate
                  export PATH="${profile}/sandbox/bin:${out}/bin:$PATH"
                ''
                + file "bin/${setup}" ''
                  #!${pkgs.runtimeShell}
                  source ${out}/activate
                  PATH+=:${lib.getBin pkgs.coreutils}/bin
                  SETUP_LOGS=$(mktemp -d) && export SETUP_LOGS
                  trap 'rm -rf -- "$SETUP_LOGS"' EXIT
                  ${lib.getExe pkgs.gnumake} --jobs --no-builtin-rules --no-print-directory --file=${out}/setup.mk "$@" || {
                    status=$? failed=("$SETUP_LOGS"/*)
                    [[ ! -e ''${failed[0]} ]] || tail --lines=20 -- "''${failed[@]}" >&2
                    exit "$status"
                  }
                ''
                + file "setup.mk" (
                  let
                    headlessSteps = lib.attrNames (lib.filterAttrs (_: row: !(row.editor or false)) steps);
                  in
                  ''
                    SHELL := ${pkgs.runtimeShell}
                    .SHELLFLAGS := -o pipefail -c
                    .SILENT:
                    .PHONY: all headless ${toString (lib.attrNames steps)}
                    all: ${toString (lib.attrNames steps)}
                    headless: ${toString headlessSteps}
                  ''
                  + lib.concatMapAttrsStringSep "\n" (
                    step: row:
                    "${step}: ${
                      toString (lib.filter (need: steps ? ${need}) (row.needs or [ ]))
                    }\n\t${out}/steps/${step} 2>&1 | tee \"$$SETUP_LOGS/${step}\" && rm -- \"$$SETUP_LOGS/${step}\""
                  ) steps
                )
                + lib.concatMapAttrsStringSep "" (
                  step: row:
                  file "steps/${step}" ''
                    #!${pkgs.runtimeShell}
                    set -Eeuo pipefail
                    trap 'status=$?; (( status == 0 )) || printf "%s: exit status %s at: %s\n" "$0" "$status" "$BASH_COMMAND" >&2' EXIT
                    unset -v MAKEFLAGS MAKELEVEL MFLAGS
                    cd -- "$PRJ_ROOT/${row.dir or "."}"
                    ${row.run}
                  ''
                ) steps
                + file "flakenv.json" (
                  builtins.toJSON {
                    inherit enter;
                    inherit (devShellInputs) list;
                    read =
                      map
                        (
                          input:
                          {
                            path = relative (input.path or input);
                            keys = input.keys or [ ];
                          }
                          // lib.optionalAttrs (input ? pattern) { inherit (input) pattern; }
                        )
                        (
                          lib.unique (
                            devShellInputs.read
                            ++ definitions
                            ++ sources "read"
                            ++ routeInputs
                            ++ [
                              "flake.nix"
                              "flake.lock"
                            ]
                          )
                        );
                    find = map relative (
                      lib.unique (
                        devShellInputs.find
                        ++ sources "find"
                        ++ lib.optionals (options.devEnvs.highestPrio == (lib.mkOptionDefault null).priority) (
                          lib.concatMap (row: row.manifests) (lib.attrValues rows)
                        )
                      )
                    );
                  }
                )
              );
            in
            builtins.derivation {
              inherit name;
              inherit (pkgs.stdenv.hostPlatform) system;
              builder = lib.getExe pkgs.bashInteractive;
              args = [
                "-c"
                ''enable ln && ln -s ${activation} "$out"''
              ];
              outputs = [ "out" ];
              shellHook = ''
                PATH=$nix_saved_PATH
                [[ ''${NIX_BUILD_TOP-} != */nix-shell.* ]] || { rmdir -- "$NIX_BUILD_TOP"; export TMPDIR=''${NIX_BUILD_TOP%/*}; }
                unset NIX_BUILD_CORES NIX_BUILD_TOP NIX_STORE TEMP TEMPDIR TMP builder dontAddDisableDepTrack name out outputs system
                source ${activation}/entry
                (( SHLVL > 1 )) || SHLVL=2
              '';
            }
            // {
              inherit
                activation
                needs
                profile
                programs
                steps
                ;
              read = all "read";
              find = all "find";
              stores = lib.catAttrs "store" packages;
              editorTools = "${profile}/editor-tools";
              setup = "${activation}/bin/${setup}";
              versions = lib.listToAttrs (
                map (p: lib.nameValuePair (p.meta.mainProgram or (lib.getName p)) (p.versions or p.version)) (
                  lib.filter (p: p ? version) packages
                )
              );
            };

          # --- [SANDBOX]

          sandbox = config.devSandbox;
          target = withSystem "x86_64-linux" (
            { config, pkgs, ... }:
            {
              inherit pkgs;
              inherit (pkgs.local) docker flakenv sccache;
              inherit (pkgs.stdenv.hostPlatform) system;
              inherit (nixFor pkgs) version;
              shells = config.devShells;
            }
          );
          profileShells =
            lib.attrValues config.devShells
            ++ lib.optionals (pkgs.stdenv.hostPlatform.system != target.system) (lib.attrValues target.shells);
          sandboxProfile =
            let
              named = package: builtins.unsafeDiscardStringContext "${package}";
              stored = if pkgs.stdenv.hostPlatform.system == target.system then toString else named;
              shell = named target.shells.default.profile;
              installed = [
                target.flakenv
                target.sccache
              ]
              ++ lib.optional sandbox.docker target.docker;
              paths = map stored installed;
              image = "$HOME/.local/nix/store.sqsh";
              layer = "/var/tmp${builtins.storeDir}";
              store = {
                name = "store";
                check = ''test ! -e "${image}" || mountpoint -q /nix/store'';
                run = ''
                  sudo rm -rf ${layer} /nix/var
                  sudo mkdir -p /run/bp/nix-ro
                  mkdir -p ${layer}/upper ${layer}/work /nix/store /nix/var/nix
                  mountpoint -q /run/bp/nix-ro || sudo mount -t squashfs -o loop,ro,threads=multi "${image}" /run/bp/nix-ro
                  sudo mount -t overlay overlay -o lowerdir=/run/bp/nix-ro,upperdir=${layer}/upper,workdir=${layer}/work /nix/store
                  nix-store --load-db < /nix/store/nix-path-registration
                '';
              };
              nix = {
                name = "nix";
                check = ''test -f /etc/nix/nix.conf -a "$(nix --version 2>/dev/null)" = "nix (Nix) ${target.version}"'';
                run = ''
                  sudo install -d -o "$(id -u)" -g "$(id -g)" /nix /nix/var /nix/var/nix
                  printf '%s\n' '*' '!.boatignore' > /nix/.boatignore
                  curl -fsSL https://releases.nixos.org/nix/nix-${target.version}/nix-static-${target.system} |
                    install -D -m 0755 /dev/stdin ~/.local/bin/nix
                  ln -sf nix ~/.local/bin/nix-store
                  sudo install -D -m 0644 /dev/stdin /etc/nix/nix.conf <<'END'
                  ${base}
                  END
                '';
              };
              tools = {
                name = "tools";
                check = "test ${lib.concatMapStringsSep " -a " (path: "-e ${path}") paths}";
                run = ''
                  nix build --no-link ${toString paths}
                  nix profile remove ${toString (map lib.getName installed)}
                  nix profile add ${toString paths}
                  nix-store --realise --ignore-unknown ${shell}
                '';
              };
              engine = {
                name = lib.getName target.docker;
                check = ''test "$(docker version --format '{{.Server.Version}}' 2>/dev/null)" = ${target.docker.version}'';
                run = ''
                  printf '%s\n' '${builtins.toJSON dockerDaemon}' | sudo install -D -m 0644 /dev/stdin /etc/docker/daemon.json
                  printf '%s\n' '[Service]' 'ExecStart=' 'ExecStart=${stored target.docker}/bin/dockerd -H fd:// --containerd=/run/containerd/containerd.sock' |
                    sudo install -D -m 0644 /dev/stdin /etc/systemd/system/docker.service.d/engine.conf
                  sudo systemctl daemon-reload
                  sudo systemctl reset-failed docker.service docker.socket
                  sudo systemctl restart docker.socket docker.service
                '';
              };
              parts = shell: map (part: part // { inherit shell; }) target.shells.${shell}.needs;
              shared = parts "default";
              needs =
                shared
                ++ lib.filter (part: lib.subtractLists (concat "setup" shared) (part.setup or [ ]) != [ ]) (
                  lib.concatMap parts (lib.unique (lib.attrValues enter))
                );
              every = field: merged field needs;
              stores = lib.unique (concat "stores" needs ++ target.shells.default.stores);
              outputs = lib.unique (concat "outputs" needs);
              discards = lib.unique (concat "discards" needs);
              each = roots: command: ''
                for root in ${lib.concatMapStringsSep " " (root: ''"${root}"'') roots}; do
                  esc=$(systemd-escape -p "$root")
                  image="$HOME/.local/images/$esc.sqsh"
                  mount="/run/bp/mounts/$esc"
                  ${command}
                done
              '';
              eachImage = each (stores ++ outputs);
              mounted = ''test ! -e "$image" || { mountpoint -q "$mount" && test "$(readlink "$root" 2>/dev/null)" = "$mount"; } || exit 1'';
              mount = ''
                lower="/run/images/$esc" upper="/var/tmp/images/$esc"
                sudo mkdir -p "$lower" "$upper/upper" "$upper/work" "$mount"
                mountpoint -q "$lower" || sudo mount -t squashfs -o loop,ro,threads=multi "$image" "$lower"
                sudo chown --reference="$lower" "$upper/upper"
                sudo chmod --reference="$lower" "$upper/upper"
                layers="lowerdir=$lower,upperdir=$upper/upper,workdir=$upper/work"
                mountpoint -q "$mount" || sudo mount -t overlay overlay -o "''${layers//[\\:]/\\&}" "$mount"
                if test "$(readlink "$root" 2>/dev/null)" != "$mount"; then
                  case "$root" in
                    "$HOME"/*) rm -rf "$root" && mkdir -p "$(dirname "$root")" && ln -sfn "$mount" "$root" ;;
                    *) sudo rm -rf "$root" && sudo mkdir -p "$(dirname "$root")" && sudo ln -sfn "$mount" "$root" ;;
                  esac
                fi
              '';
              images = {
                name = "images";
                check = eachImage mounted;
                run = ''
                  set -eu
                  ${eachImage ''
                    if test -e "$image" && { ! mountpoint -q "$mount" || test "$(readlink "$root" 2>/dev/null)" != "$mount"; }; then
                      ${mount}
                    fi
                  ''}
                '';
              };
              renew = {
                name = "outputs";
                key_checkout = true;
                key_env = [ ];
                check = each outputs mounted;
                run = ''
                  set -eu
                  ${each (outputs ++ discards) ''
                    layer="/var/tmp/images/$esc"
                    mountpoint -q "$mount" && sudo umount -l "$mount"
                    test ! -d "$layer" || { sudo mv "$layer" "$layer.$$" && setsid -f sudo rm -rf "$layer.$$"; }
                    if test -L "$root"; then
                      rm -f "$root"
                    elif test -d "$root"; then
                      mv "$root" "$root.$$" && setsid -f rm -rf "$root.$$"
                    fi
                    if test -e "$image"; then
                      ${mount}
                    fi
                  ''}
                '';
              };
              disk = {
                name = "disk";
                check = "findmnt -no OPTIONS / | grep -qw nobarrier";
                run = "sudo mount -o remount,barrier=0,lazytime /";
              };
              kernel = {
                name = "sysctl";
                run = "sudo sysctl -qw ${
                  toString (lib.mapAttrsToList (key: value: "${key}=${toString value}") sandbox.sysctl)
                }";
              };
              identity = {
                name = "machine-id";
                check = ''cmp -s "$HOME/.local/state/machine-id" /etc/machine-id'';
                run = ''
                  set -eu
                  kept="$HOME/.local/state/machine-id"
                  test -s "$kept" || install -D -m 444 /etc/machine-id "$kept"
                  sudo install -D -m 444 "$kept" /run/bp/machine-id
                  sudo mount --bind /run/bp/machine-id /etc/machine-id
                '';
              };
              scope = {
                name = "snapshot-scope";
                check = ''test -f "$HOME/.boatignore"'';
                run = ''
                  set -eu
                  {
                    ${eachImage ''
                      case "$root" in
                        "$HOME"/*) printf '%s/\n' "''${root#"$HOME"}" ;;
                        *) sudo install -d -o "$(id -u)" -g "$(id -g)" "$root" ;;
                      esac
                    ''}
                    ${lib.concatMapStrings (folder: ''
                      folder="${folder}" && printf '%s/\n' "''${folder#"$HOME"}"
                    '') discards}
                  } > "$HOME/.boatignore"
                '';
              };
              groups =
                let
                  locked = map (
                    part:
                    part
                    // {
                      name = lib.head part.setup;
                      steps = lib.filterAttrs (
                        name: step: lib.intersectLists part.setup ([ name ] ++ step.needs or [ ]) != [ ]
                      ) target.shells.${part.shell}.steps;
                    }
                  ) (lib.filter (part: part ? locks) needs);
                in
                locked
                ++ [
                  {
                    name = setup;
                    shell = "default";
                    steps = lib.filterAttrs (_: step: !(step.editor or false)) (
                      removeAttrs target.shells.default.steps (lib.concatMap (part: lib.attrNames part.steps) locked)
                    );
                  }
                ];
              prepare =
                part:
                lib.optional (part.steps != { }) (
                  {
                    inherit (part) name;
                    run = ''
                      ${lib.optionalString (part ? repair) ''[ "''${NAVGAN_ENSURE_REPAIR:-0}" = 0 ] || ${part.repair}''}
                      : ${builtins.hashString "sha256" (builtins.unsafeDiscardStringContext (builtins.toJSON part.steps))}
                      flakenv exec ${
                        lib.optionalString (part.shell != "default") "--dev-shell ${part.shell} "
                      }-- ${setup} ${toString (lib.attrNames part.steps)}
                    '';
                  }
                  // lib.optionalAttrs (part ? locks) {
                    key_files = part.locks;
                    key_env = lib.attrNames (session // (part.variables or { }));
                    timeout_seconds = 3600;
                  }
                  // lib.optionalAttrs (part ? check) { inherit (part) check; }
                );
              session = {
                FLAKENV_CURRENT = "true";
                PATH = "$HOME/.nix-profile/bin:$HOME/.local/bin:$PATH";
                SHLVL = "2";
                XDG_CACHE_HOME = "$HOME/.cache";
              };
              stated = lib.recursiveUpdate {
                base.max_age_hours = 24;
                run = {
                  env = sandboxVariables target.pkgs // every "variables" // session;
                  script = "flakenv exec --";
                  shards = every "shards";
                };
              } sandbox.definition;
              cache = stated.run.env.XDG_CACHE_HOME;
              linked = concat "programs" (lib.attrValues config.devShells);
              sourceCalls =
                merged "local" (lib.attrValues rows)
                |> lib.filterAttrs (driver: _: lib.elem driver linked)
                |> lib.mapAttrsToList (
                  driver: calls:
                  map (call: "${driver} ${call}") (
                    calls
                    ++ [
                      "--help"
                      "--version"
                    ]
                  )
                )
                |> lib.concatLists;
              warm = ''
                set -eu
                ${lib.concatMapAttrsStringSep "\n" (name: value: "export ${name}=${value}") (every "warmVariables")}
                ${lib.concatMapStrings (command: "flakenv exec -- ${command}\n") (
                  concat "warm" needs ++ sandbox.warm
                )}
                ${stated.base.warm or ""}
                mkdir -p "$HOME/.local/images"
                ${eachImage ''
                  if test -d "$root"; then
                    real=$(readlink -f "$root")
                    find "$real" -type d -name incremental -path "$PWD/*" -prune -exec rm -rf {} +
                    sudo mksquashfs "$real" "$image.new" -comp zstd -Xcompression-level 3 -b 1M -noappend -no-progress -quiet
                    sudo chown "$(id -u):$(id -g)" "$image.new"
                    mv "$image.new" "$image"
                    mountpoint -q "$real" || sudo find "$real" -mindepth 1 -delete
                  fi
                ''}
              '';
              pack = ''
                install -D -m 0644 "$(nix build --impure --no-link --print-out-paths --argstr paths "$(
                  readlink -f ~/.nix-profile .cache/${lib.getName target.flakenv}/*/shell ${builtins.storeDir}/*-source
                )" --expr '
                  { paths }:
                  with import ${inputs.nixpkgs} { system = "${target.system}"; config = { }; overlays = [ ]; };
                  callPackage ${inputs.nixpkgs}/nixos/lib/make-squashfs.nix {
                    comp = "zstd -Xcompression-level 3";
                    storeContents = map builtins.storePath (lib.splitString "\n" paths);
                  }
                ')" "${image}.new"
                mv "${image}.new" "${image}"
              '';
            in
            toml.generate (baseNameOf sandboxProfilePath) (
              stated
              // {
                run = stated.run // {
                  env = lib.mapAttrs (
                    _: lib.replaceStrings [ "$XDG_CACHE_HOME" "\${XDG_CACHE_HOME}" ] [ cache cache ]
                  ) stated.run.env;
                  local = sourceCalls ++ stated.run.local or [ ];
                  own = lib.optional sandbox.docker (program pkgs.local.docker-client) ++ stated.run.own or [ ];
                };
                setup = [
                  store
                  images
                ]
                ++ lib.optional sandbox.docker disk
                ++ lib.optional (sandbox.sysctl != { }) kernel
                ++ [ identity ]
                ++ (stated.setup or [ ]);
                ensure = [
                  nix
                  tools
                ]
                ++ lib.optional sandbox.docker engine
                ++ [ scope ]
                ++ lib.optional (outputs != [ ]) renew
                ++ lib.concatMap prepare groups
                ++ (stated.ensure or [ ]);
                service = sandboxServices target.pkgs ++ (stated.service or [ ]);
                base = stated.base // {
                  warm = "${warm}\n${pack}";
                };
              }
            );

          # --- [FOLDERS]

          enter = lib.concatMapAttrs (name: environment: lib.genAttrs (foldersOf environment) (_: name)) cfg;
          routeInputs =
            projects "python" |> lib.remove "." |> map (project: (rows.python.pyproject project).input);
          members =
            project:
            map (member: lib.head (lib.splitString "/*" "${project}/${member}"))
              (rows.python.pyproject project).value.tool.uv.workspace.members or [ ];
          definitions =
            options.devEnvs.files ++ lib.concatMap (option: option.files) (lib.attrValues options.devSandbox)
            |> map builtins.unsafeDiscardStringContext
            |> lib.concatMap (
              file:
              lib.defaultTo [ ] (
                builtins.match "${lib.escapeRegex (builtins.unsafeDiscardStringContext "${self}/")}([^,]+\\.nix).*" file
              )
            );
          foldersOf =
            environment:
            let
              pythonProject = environment.python.project or ".";
            in
            lib.attrValues (lib.getAttrs (lib.attrNames rows) environment)
            |> map (tool: tool.project or ".")
            |> lib.remove "."
            |> (
              folders:
              map relative (
                folders ++ lib.optionals (pythonProject != ".") (members pythonProject) ++ environment.folders
              )
            );
        in
        {
          options.devShellInputs = lib.genAttrs [ "read" "list" "find" ] (
            _: option (types.listOf types.str) [ ]
          );
          options.devSandbox = {
            enable = option types.bool (sandbox.definition != { });
            definition = option toml.type { };
            programs = option (types.listOf (types.coercedTo types.package program types.str)) [ ];
            drivers = option types.bool pkgs.stdenv.hostPlatform.isLinux;
            docker = option types.bool false;
            sysctl = option (types.attrsOf (types.either types.int types.str)) { };
            warm = option (types.listOf types.str) [ ];
          };
          options.devEnvs = option (types.lazyAttrsOf environment) {
            default = lib.concatMapAttrs (
              tool: row: lib.optionalAttrs (lib.any exists row.manifests) { ${tool} = { }; }
            ) rows;
          };
          config =
            let
              shells = lib.mapAttrs mkShell cfg;
            in
            {
              devSandbox.sysctl = lib.mkIf sandbox.docker {
                "fs.inotify.max_user_instances" = 524288;
                "fs.inotify.max_user_watches" = 524288;
              };
              devShells = shells;
              apps = lib.mapAttrs' (name: shell: {
                name = if name == "default" then "setup" else "${name}-setup";
                value = {
                  program = shell.setup;
                  meta.description = "Set the ${name} environment's checkout up";
                };
              }) shells;
            };
        }
      );
    };
in
{
  imports = [ envs ];

  # --- [OPTIONS] ------------------------------------------------------------------------

  options.local = {
    sandboxVariables = option (types.functionTo (types.attrsOf types.str)) (_: { });
    sandboxServices = option (types.functionTo (types.listOf (types.attrsOf types.anything))) (_: [ ]);
  };

  # --- [MODULE_ARGUMENTS] ---------------------------------------------------------------

  config._module.args.setupCheckout =
    {
      flakenv ? true,
      windows ? false,
      navgan ? null,
    }:
    let
      local = lib.optionalString (navgan != null) ''[ "$entry" -ef ${navgan} ] || '';
    in
    if windows then
      ''pwsh -NoProfile -Command "if (Get-Command ${setup} -ErrorAction Ignore) { ${setup} headless }"''
    else
      lib.optionalString flakenv "flakenv exec -- "
      + "sh -c "
      + lib.escapeShellArg (lib.replaceStrings [ "{setup}" "{guard}" ] [ setup local ] headless);

  config._module.args.toolchainsFor =
    pkgs:
    import ./_toolchains.nix {
      inherit
        cargoHome
        inputs
        lib
        pkgs
        ;
    };

  # --- [OUTPUTS] ------------------------------------------------------------------------

  config.flake.flakeModules = { inherit envs; };
}
