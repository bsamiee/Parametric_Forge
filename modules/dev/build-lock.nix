{

  # --- [DARWIN] -------------------------------------------------------------------------

  flake.modules.homeManager.darwin =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      lock = "${config.xdg.stateHome}/build.lock";

      # --- [PROGRAM]

      build-lock = pkgs.writeShellApplication {
        name = "build-lock";
        meta.description = "Run a command while no other build of this machine runs, below the priority of work at its desk";
        bashOptions = [
          "errexit"
          "nounset"
        ];
        text = ''
          shopt -s extglob
          name=''${0##*/} command=("$@")
          [[ $name == build-lock ]] || {
            mapfile -t found < <(type -aP "$name")
            for at in "''${!found[@]}"; do [[ ''${found[at]} != "$BUILD_PROGRAMS/$name" ]] || own=$at; done
            command=("''${found[own + 1]:?no $name on PATH}" "$@")
          }

          # --- [SELECTION]

          words=()
          for word in "$@"; do [[ $word == [-+]* ]] || words+=("$word"); done
          case "$name ''${words[*]:0:2}" in
            build-lock\ * | cmake\ * | ctest\ * | ninja\ * | swiftlint\ *) build=1 ;;
            nx\ @(show|graph|report|list|sync|sync:check|reset|daemon|serve|preview)?(\ *) | nx\ run\ *:@(serve|preview)?(:*) | nx\ ) build="" ;;
            nx\ *) build=1 ;;
            dotnet\ @(build|test|publish|restore|msbuild|pack|workload)?(\ *)) build=1 ;;
            cargo\ @(b|build|c|check|clippy|t|test|nextest|bench|doc|install|fix)?(\ *)) build=1 ;;
            swift\ @(build|test|package)?(\ *)) build=1 ;;
            pnpm\ @(i|install|add|update|up|dedupe)?(\ *) | uv\ @(sync|pip)?(\ *)) build=1 ;;
            xcodebuild\ *) [[ " $*" == *\ -@(version|list|show*|help)* ]] && build="" || build=1 ;;
            *) build="" ;;
          esac
          [[ $name == build-lock || -n ''${BOATPARTY_ROUTE-}''${BOATPARTY-}''${SSH_CONNECTION-} ]] || build=""
          [[ -n $build && -z ''${BUILD_LOCK-} ]] || exec "''${command[@]}"

          # --- [LOCK]

          exec {lock}<>${lock}
          ${lib.getExe pkgs.flock} -n "$lock" || {
            read -r holder running <${lock} || :
            ancestor=$PPID
            until ((ancestor <= 1)); do
              [[ $ancestor != "$holder" ]] || exec "''${command[@]}"
              ancestor=$(($(/bin/ps -o ppid= -p "$ancestor")))
            done
            echo "build-lock: waiting for $running" >&2
            ${lib.getExe pkgs.flock} "$lock"
          }
          printf '%s %s: %s\n' "$$" "$PWD" "$name $*" | head -c 300 >${lock}
          export BUILD_LOCK=$$

          # --- [COMMAND]

          child=""
          trap 'kill -TERM "$child" 2>/dev/null || :' HUP INT TERM
          /usr/bin/nice -n 10 /usr/sbin/taskpolicy -c utility "''${command[@]}" <&0 {lock}>&- &
          child=$!
          status=0
          wait "$child" || status=$?
          while kill -0 "$child" 2>/dev/null; do
            status=0
            wait "$child" || status=$?
          done
          exit "$status"
        '';
      };
      programs = pkgs.linkFarm "build-programs" (
        map
          (name: {
            inherit name;
            path = "${build-lock}/bin/build-lock";
          })
          [
            "cargo"
            "cmake"
            "ctest"
            "dotnet"
            "ninja"
            "nx"
            "pnpm"
            "swift"
            "swiftlint"
            "uv"
            "xcodebuild"
          ]
      );
    in
    {
      home.packages = [ build-lock ];
      home.sessionVariables.BUILD_PROGRAMS = "${programs}";
    };
}
