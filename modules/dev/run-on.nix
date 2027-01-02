{ lib, setupCheckout, ... }:
let

  # --- [REMOTE_SCRIPT] ------------------------------------------------------------------

  body = ''
    set -euo pipefail
    shopt -s nullglob
    repository=$1 ref=$2 pool=$3 directory=$4 caller=$5 detached=$6
    shift 6

    # --- [CHECKOUT]

    mkdir -p "$pool"
    enable stat
    GLOBSORT=-mtime
    claim() { exec {held}>>"$1" && /usr/bin/lockf -s -t 0 "$held"; }
    checkout=""
    mapfile -t owned < <(grep -lxF -- "$caller" /dev/null "$pool"/*.lock || :)
    for lock in "''${owned[@]}" "$pool"/*.lock "$pool"/{1..99}.lock; do
      [[ $lock != /dev/null ]] && claim "$lock" && checkout=''${lock%.lock} && break
    done
    [[ -n $checkout ]] || exit 125
    printf '%s\n' "$caller" "$ref" >"$checkout.lock"
    [[ -z $detached ]] || {
      output=$pool/''${ref##*/}
      echo 125 >"$output.status"
      trap 'echo "$?" >"$output.status"' EXIT
      echo "$checkout"
      exec >"$output.log" 2>&1
    }
    cd "$repository"
    [[ -e $checkout/.git ]] || git worktree add --quiet --force --detach --no-checkout "$checkout" "$ref"
    ! git merge-base --is-ancestor refs/remotes/origin/HEAD "$ref-base" || git update-ref refs/remotes/origin/HEAD "$ref-base"
    cd "$checkout"
    git checkout --quiet --force --detach "$ref"
    git clean -fdq
    git update-ref -d "$ref"
    echo "run-on: $HOSTNAME:$checkout" >&2

    # --- [COMMAND]

    export NAVGAN=1 FLAKENV_CURRENT=true
    ready=$(git rev-parse --path-format=absolute --git-path run-on-setup)
    inputs=$directory:$(git ls-files --stage -- '*.lock' '*-lock.*' .config flake.nix ':(glob)**/package.json' pnpm-workspace.yaml ':(glob)**/pyproject.toml' ':(glob)**/.python-version' ':(glob)**/rust-toolchain.toml' | git hash-object --stdin)
    cd "$checkout/$directory"
    [[ $(cat "$ready" 2>/dev/null) == "$inputs" ]] || {
      rm -f -- "$ready"
      ${setupCheckout null} >&2 {held}>&-
      printf '%s\n' "$inputs" >"$ready"
    }
    git update-ref -d "$ref-base"
    status=0
    caffeinate -i flakenv exec -- "$@" {held}>&- || status=$?

    # --- [EDITS]

    cd "$checkout"
    git add --all
    git diff --cached --quiet || git update-ref "$ref" "$(git commit-tree "$(git write-tree)" -p HEAD -m run-on)"

    # --- [IDLE_CHECKOUTS]

    cd "$repository"
    kept=1
    declare -A st=()
    for lock in "$pool"/*.lock; do
      idle=''${lock%.lock}
      [[ $idle == "$checkout" ]] && continue
      ( claim "$lock" ) || continue
      stat -A st "$lock" || continue
      (( kept >= 2 || EPOCHSECONDS - st[mtime] > 10800 )) || { (( kept += 1 )); continue; }
      ( claim "$lock" && { [[ -e $idle/.git ]] && git worktree remove --force "$idle" || rm -rf -- "$idle"; } && rm -f -- "$lock" ) || :
    done
    git worktree prune
    exit "$status"
  '';

  attached = ''
    set -euo pipefail
    exec 3<&0
    set -m
    bash -c ${lib.escapeShellArg body} run-on "$@" </dev/null 3<&- &
    command=$!
    { cat; kill -TERM -- "-$command"; } <&3 >/dev/null 2>&1 &
    watcher=$!
    disown "$watcher"
    status=0
    wait "$command" || status=$?
    kill -KILL -- "-$watcher" 2>/dev/null || :
    exit "$status"
  '';

  detached = ''
    set -euo pipefail
    read -r checkout < <(exec bash -c ${lib.escapeShellArg body} run-on "$@" </dev/null)
    echo "run-on: $HOSTNAME:$checkout runs detached" >&2
  '';

  result = ''
    set -euo pipefail
    shopt -s nullglob
    output=$1/''${2##*/}
    exec 4<"$output.log"
    cat <&4
    for lock in $(grep -lxF -- "$2" /dev/null "$1"/*.lock || :); do
      /usr/bin/lockf -kn "$lock" /usr/bin/true
    done
    cat <&4
    status=$(<"$output.status")
    rm -- "$output.log" "$output.status"
    exit "$status"
  '';

  receive = ''
    common=$(git -C "$1" rev-parse --path-format=absolute --git-common-dir) &&
      exec /usr/bin/lockf -kn "$common" git receive-pack "$1"
  '';
in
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
      inherit (config.local) host;
    in
    {
      local.redeploy.cleaners.run-on = ''
        shopt -s nullglob
        declare -A repos=()
        for lock in ${lib.escapeShellArg "${host.devRoot}/.worktrees"}/*/*-checkouts/*.lock; do
          idle=''${lock%.lock}
          pool=''${lock%/*}
          name=''${pool##*/}
          repo=${lib.escapeShellArg "${host.devRoot}/"}''${name%-checkouts}
          ( exec {held}>>"$lock" && /usr/bin/lockf -s -t 0 "$held" && { [[ -e $idle/.git ]] && ${lib.getExe pkgs.git} -C "$repo" worktree remove --force "$idle" || rm -rf -- "$idle"; } && rm -f -- "$lock" ) || continue
          [[ ! -d $repo/.git ]] || repos[$repo]=1
        done
        for repo in "''${!repos[@]}"; do
          ${lib.getExe pkgs.git} -C "$repo" worktree prune
        done
      '';
    };

  # --- [AGENT_HOST] ---------------------------------------------------------------------

  flake.modules.homeManager.role-agent-host =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (config.local) host;
      machines =
        lib.attrValues config.local.site.hosts
        |> lib.filter (peer: peer.class == "darwin" && peer.name != host.name)
        |> map (peer: lib.nameValuePair (lib.systems.elaborate peer.system).node.platform peer)
        |> lib.listToAttrs;
      table =
        field:
        lib.concatMapAttrsStringSep " " (
          system: peer: "[${system}]=${lib.escapeShellArg peer.${field}}"
        ) machines;
    in
    {

      # --- [SESSION_VARIABLES]

      home.sessionVariables.REMOTE_PLATFORMS = toString (lib.attrNames machines);

      # --- [PACKAGES]

      home.packages = [
        (pkgs.writeShellApplication {
          name = "run-on";
          meta.description = "Run a command in this checkout's files on a machine of another system";
          excludeShellChecks = [
            "SC1003"
            "SC2016"
            "SC2029"
          ];
          runtimeInputs = [
            pkgs.coreutils
            pkgs.git
            pkgs.gnused
            pkgs.openssh
          ];
          text = ''
            declare -Ar machines=(${table "name"}) folders=(${table "devRoot"})
            system=''${1:-none}
            usage() { echo "usage: run-on {${lib.concatStringsSep "|" (lib.attrNames machines)}} [--detach] <command> [args], or without a command for the result of this checkout's oldest detached one" >&2; exit 2; }
            [[ -v machines[$system] ]] || usage
            machine=''${machines[$system]} folder=''${folders[$system]}
            shift
            root=$(git rev-parse --show-toplevel)
            directory=$(git rev-parse --show-prefix)
            common=$(git rev-parse --path-format=absolute --git-common-dir)
            repository=$(basename "''${common%/.git}")
            record=$(git rev-parse --path-format=absolute --git-path "run-on-$system")
            remote=$machine:$folder/$repository pool=$folder/.worktrees/${host.name}/$repository-checkouts
            publish_snapshot() {
              git push --quiet --no-verify --no-follow-tags --receive-pack=${lib.escapeShellArg "sh -c ${lib.escapeShellArg receive} run-on"} "$remote" "$@"
            }
            trap 'rm -f "''${index-}"; [[ -z ''${ref-} ]] || publish_snapshot ":$ref" ":$ref-base" 2>/dev/null || :' EXIT
            reach() { ssh "$machine" "exec sudo -nE launchctl asuser \$UID sudo -nEu \$USER env BASH_ENV=\$BASH_ENV bash -c ''${1@Q} run-on ''${*:2}"; }
            send() {
              index=$(mktemp)
              cp "$(git rev-parse --path-format=absolute --git-path index)" "$index"
              cd "$root"
              GIT_INDEX_FILE=$index git add --all
              sent=$(git commit-tree "$(GIT_INDEX_FILE=$index git write-tree)" -p HEAD -m "$root")
              ref=refs/run-on/$sent-$$
              publish_snapshot "$sent:$ref" "refs/remotes/origin/HEAD:$ref-base" || exit 125
              arguments=("$folder/$repository" "$ref" "$pool" "$directory" "$HOSTNAME:$root" "$1" "''${@:2}")
            }
            status=0
            case $#,''${1-} in
              0,)
                read -r kept sent 2>/dev/null <"$record" || { echo "run-on: this checkout left no detached command on $machine" >&2; exit 2; }
                reach ${lib.escapeShellArg result} "''${pool@Q}" "''${kept@Q}" || status=$?
                (( status != 255 )) || { echo "run-on: $machine gave no result, as the connection failed" >&2; exit 125; }
                sed -i 1d "$record"
                ref=$kept
                ;;
              1,--detach) usage ;;
              *,--detach)
                send 1 "''${@:2}"
                reach ${lib.escapeShellArg detached} "''${arguments[*]@Q}"
                printf '%s %s\n' "$ref" "$sent" >>"$record"
                ref=""
                exit
                ;;
              *)
                send "" "$@"
                exec 3<> <(:)
                reach ${lib.escapeShellArg attached} "''${arguments[*]@Q}" <&3 || status=$?
                ;;
            esac
            left=$(git ls-remote "$remote" "$ref" "$ref-base") || status=255
            case "$status $left" in
              255\ * | *"$ref-base"*)
                echo "run-on: $machine gave no result, as the connection or the checkout's setup failed first (status $status)" >&2
                exit 125
                ;;
            esac
            [[ -z $left ]] || {
              git fetch --quiet --no-write-fetch-head "$remote" "$ref"
              git diff --binary "$sent" "''${left%%$'\t'*}" | git apply || status=$((status ? status : 122))
            }
            exit "$status"
          '';
        })
      ];
    };
}
