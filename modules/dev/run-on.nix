{ lib, ... }:
let

  # --- [REMOTE_SCRIPT] ------------------------------------------------------------------

  body = ''
    set -euo pipefail
    shopt -s nullglob
    repository=$1 ref=$2 pool=$3 directory=$4 slots=$5
    shift 5

    # --- [CHECKOUT]

    mkdir -p "$pool"
    claim() { exec {held}>>"$1" && /usr/bin/lockf -s -t 0 "$held"; }
    checkout=""
    for lock in $(grep -lx -- "$BUILD_CALLER" /dev/null "$pool"/*.lock || :) $(ls -tr -- /dev/null "$pool"/*.lock) "$pool"/{1..99}.lock; do
      [[ $lock != /dev/null ]] && claim "$lock" && checkout=''${lock%.lock} && break
    done
    printf '%s\n' "$BUILD_CALLER" >"$checkout.lock"
    cd "$repository"
    [[ -e $checkout/.git ]] || git worktree add --quiet --force --detach --no-checkout "$checkout" "$ref"
    ! git merge-base --is-ancestor refs/remotes/origin/HEAD "$ref-base" || git update-ref refs/remotes/origin/HEAD "$ref-base"
    cd "$checkout"
    git checkout --quiet --force --detach "$ref"
    git clean -fdq
    git update-ref -d "$ref"
    echo "run-on: $HOSTNAME:$checkout" >&2

    # --- [COMMAND]

    export BOATPARTY=1 FLAKENV_CURRENT=true
    ready=$(git rev-parse --git-path run-on-setup)
    inputs=$(git ls-files --stage -- '*.lock' '*-lock.*' .config flake.nix | git hash-object --stdin)
    [[ $(cat "$ready" 2>/dev/null) == "$inputs" ]] || {
      flakenv exec -- sh -c 'command -v dev-setup >/dev/null || exit 0; exec dev-setup' >&2 {held}>&-
      printf '%s\n' "$inputs" >"$ready"
    }
    git update-ref -d "$ref-base"
    cd "$checkout/$directory"
    status=0
    caffeinate -i flakenv exec -- env NX_PARALLEL="$slots" "$@" {held}>&- || status=$?

    # --- [EDITS]

    cd "$checkout"
    git add --all
    git diff --cached --quiet || git update-ref "$ref" "$(git commit-tree "$(git write-tree)" -p HEAD -m run-on)"
    exit "$status"
  '';

  remote = ''
    set -euo pipefail
    exec 3<&0
    set -m
    BUILD_LABEL="run-on ''${*:6}" build-lock bash -c ${lib.escapeShellArg body} run-on "$@" </dev/null 3<&- &
    command=$!
    { cat; kill -TERM -- "-$command"; } <&3 >/dev/null 2>&1 &
    watcher=$!
    disown "$watcher"
    status=0
    wait "$command" || status=$?
    kill -KILL -- "-$watcher" 2>/dev/null || :
    exit "$status"
  '';
in
{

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
          system: peer: "[${system}]=${lib.escapeShellArg (toString peer.${field})}"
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
            pkgs.openssh
          ];
          text = ''
            declare -Ar machines=(${table "name"}) folders=(${table "devRoot"}) slots=(${table "cores"})
            system=''${1:-none}
            [[ -v machines[$system] && $# -gt 1 ]] || { echo "usage: run-on {${lib.concatStringsSep "|" (lib.attrNames machines)}} <command> [args]" >&2; exit 2; }
            machine=''${machines[$system]} folder=''${folders[$system]}
            shift
            root=$(git rev-parse --show-toplevel)
            directory=$(git rev-parse --show-prefix)
            common=$(git rev-parse --path-format=absolute --git-common-dir)
            repository=$(basename "''${common%/.git}")
            index=$(mktemp)
            ref=""
            trap 'rm -f "$index"; [[ -z $ref ]] || git push --quiet --no-verify "$remote" ":$ref" ":$ref-base" 2>/dev/null || :' EXIT
            cp "$(git rev-parse --path-format=absolute --git-path index)" "$index"
            cd "$root"
            GIT_INDEX_FILE=$index git add --all
            sent=$(git commit-tree "$(GIT_INDEX_FILE=$index git write-tree)" -p HEAD -m "$root")
            remote=$machine:$folder/$repository ref=refs/run-on/$sent-$$
            git push --quiet --no-verify "$remote" "$sent:$ref" "refs/remotes/origin/HEAD:$ref-base"

            script=${lib.escapeShellArg remote}
            arguments=("$folder/$repository" "$ref" "$folder/.worktrees/${host.name}/$repository-checkouts" "$directory" "''${slots[$system]}" "$@")
            exec 3<> <(:)
            status=0
            ssh -o ControlMaster=no -o ControlPath=none "$machine" "exec env BUILD_CALLER=''${HOSTNAME@Q}:''${root@Q} bash -c ''${script@Q} run-on ''${arguments[*]@Q}" <&3 || status=$?
            left=$(git ls-remote "$remote" "$ref" "$ref-base") || status=255
            case "$status $left" in
              255\ * | *"$ref-base"*)
                echo "run-on: $machine gave no result, as the connection, its build lock or the checkout's setup failed first (status $status)" >&2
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
