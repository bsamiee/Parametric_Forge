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
      state = "${config.xdg.stateHome}/build-lock";

      # --- [PROGRAM]

      build-lock = pkgs.writeShellApplication {
        name = "build-lock";
        meta.description = "Run a command with at most one long and one short build of this machine at a time, below the priority of work at its desk";
        bashOptions = [
          "errexit"
          "nounset"
        ];
        text = ''
          shopt -s extglob nullglob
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

          # --- [ANCESTORS]

          mkdir -p ${state}/seconds ${state}/queues
          holders=" $(cat /dev/null ${state}/queues/*/* | cut -d ' ' -f 1 | tr '\n' ' ') "
          ancestor=$PPID
          until ((ancestor <= 1)); do
            [[ $holders != *" $ancestor "* ]] || exec "''${command[@]}"
            ancestor=$(($(/bin/ps -o ppid= -p "$ancestor")))
          done

          # --- [QUEUES]

          caller=''${BUILD_CALLER:-$(git rev-parse --show-toplevel 2>/dev/null || pwd)}
          label="$caller: ''${BUILD_LABEL:-$PWD $name $*}"
          read -r key _ < <(cksum <<<"$label")
          read -r place _ < <(cksum <<<"$caller")
          seconds=$(cat "${state}/seconds/$key" 2>/dev/null) || seconds=60
          lane=long
          [[ -n ''${BUILD_CALLER-} ]] || ((seconds >= 30)) || lane=short

          tickets=() places=() said=""
          turn() {
            local queue=${state}/queues/$1 gate ticket each earlier
            mkdir -p "$queue"
            exec {gate}<>"${state}/queues/$1.gate"
            ${lib.getExe pkgs.flock} "$gate"
            earlier=("$queue"/*)
            each=''${earlier[*]: -1}
            each=''${each##*/}
            each=$(printf '%s/%09d' "$queue" "$((10#''${each:-0} + 1))")
            exec {ticket}>"$each"
            ${lib.getExe pkgs.flock} "$ticket"
            tickets+=("$ticket") places+=("$each")
            printf '%s %.300s\n' "$$" "''${label//$'\n'/ }" >&"$ticket"
            exec {gate}>&-
            for each in "''${earlier[@]}"; do
              { exec {ticket}<"$each"; } 2>/dev/null || continue
              ${lib.getExe pkgs.flock} -s -n "$ticket" || {
                [[ -n $said ]] || echo "build-lock: waiting for $(cut -d ' ' -f 2- "$each")" >&2
                said=1
                ${lib.getExe pkgs.flock} -s "$ticket"
              }
              exec {ticket}<&-
              rm -f "$each"
            done
          }
          turn "$lane-$place"
          turn "$lane"
          export BUILD_LOCK=$$
          began=$SECONDS

          # --- [COMMAND]

          child=""
          inner=''${tickets[0]} outer=''${tickets[1]}
          trap 'kill -TERM "$child" 2>/dev/null || :' HUP INT TERM
          /usr/bin/nice -n 10 /usr/sbin/taskpolicy -c utility "''${command[@]}" <&0 {inner}>&- {outer}>&- &
          child=$!
          status=0
          wait "$child" || status=$?
          while kill -0 "$child" 2>/dev/null; do
            status=0
            wait "$child" || status=$?
          done
          echo "$((SECONDS - began))" >"${state}/seconds/$key"
          rm -f "''${places[@]}"
          find ${state}/seconds -type f -mtime +7 -delete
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
