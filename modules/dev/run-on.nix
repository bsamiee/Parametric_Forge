{ lib, ... }:
let

  # --- [REMOTE_SCRIPT] ------------------------------------------------------------------

  remote = ''
    set -euo pipefail
    shopt -s inherit_errexit nullglob
    repository=$1 ref=$2 pool=$3 caller=$4 directory=$5 slots=$6
    shift 6
    exec 3<&0
    claim() { exec {lock}>>"$pool/$1.lock" && /usr/bin/lockf -s -t 0 "$lock"; }

    # --- [CHECKOUT]

    mkdir -p "$pool"
    cd "$pool"
    slot=""
    for held in $(grep -lx -- "$caller" /dev/null *.lock || :) $(ls -tr -- /dev/null *.lock); do
      [[ $held != /dev/null ]] && claim "''${held%.lock}" && slot=''${held%.lock} && break
    done
    for ((next = 1; ! ''${#slot}; next++)); do claim "$next" && slot=$next; done
    checkout=$pool/$slot
    ready=$(sed -n 2p "$slot.lock")
    printf '%s\n' "$caller" "$ready" >"$slot.lock"
    cd "$repository"
    [[ -e $checkout/.git ]] || git worktree add --quiet --force --detach --no-checkout "$checkout" "$ref"
    ! git merge-base --is-ancestor refs/remotes/origin/HEAD "$ref-base" || git update-ref refs/remotes/origin/HEAD "$ref-base"
    cd "$checkout"
    git checkout --quiet --force --detach "$ref"
    git clean -fdq
    git update-ref -d "$ref"
    git update-ref -d "$ref-base"
    echo "run-on: $HOSTNAME:$checkout" >&2

    # --- [COMMAND]

    export BOATPARTY=1
    inputs=$(git ls-files --stage -- '*.lock' '*-lock.*' .config flake.nix | git hash-object --stdin)
    [[ $ready == "$inputs" ]] || {
      flakenv exec -- sh -c 'command -v dev-setup >/dev/null || exit 0; exec dev-setup' </dev/null >&2 {lock}>&-
      printf '%s\n' "$caller" "$inputs" >"$pool/$slot.lock"
    }
    cd "$checkout/$directory"
    set -m
    caffeinate -i flakenv exec -- env NX_PARALLEL="$slots" "$@" </dev/null 3<&- {lock}>&- &
    command=$!
    { cat; kill -TERM -- "-$command"; } <&3 >/dev/null 2>&1 {lock}>&- &
    watcher=$!
    disown "$watcher"
    status=0
    wait "$command" || status=$?
    kill -KILL -- "-$watcher" 2>/dev/null || :

    # --- [EDITS]

    cd "$checkout"
    git add --all
    git diff --cached --quiet || git update-ref "$ref" "$(git commit-tree "$(git write-tree)" -p HEAD -m "$caller")"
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
            system=''${1:?usage: run-on <system> <command> [args]}
            machine=''${machines[$system]} folder=''${folders[$system]}
            shift
            root=$(git rev-parse --show-toplevel)
            directory=$(git rev-parse --show-prefix)
            common=$(git rev-parse --path-format=absolute --git-common-dir)
            repository=$(basename "''${common%/.git}")
            index=$(mktemp)
            trap 'rm -f "$index"' EXIT
            cp "$(git rev-parse --path-format=absolute --git-path index)" "$index"
            cd "$root"
            GIT_INDEX_FILE=$index git add --all
            sent=$(git commit-tree "$(GIT_INDEX_FILE=$index git write-tree)" -p HEAD -m "$root")
            ref=refs/run-on/$sent-$$ remote=$machine:$folder/$repository
            git push --quiet --no-verify "$remote" "$sent:$ref" "refs/remotes/origin/HEAD:$ref-base"

            script=${lib.escapeShellArg remote}
            arguments=("$folder/$repository" "$ref" "$folder/.worktrees/${host.name}/$repository" "$root" "$directory" "''${slots[$system]}" "$@")
            exec 3<> <(:)
            status=0
            ssh "$machine" "exec bash -c ''${script@Q} run-on ''${arguments[*]@Q}" <&3 || status=$?
            ! git fetch --quiet --no-write-fetch-head "$remote" "$ref:$ref" 2>/dev/null || {
              git diff --binary "$sent" "$ref" | git apply || status=122
              git update-ref -d "$ref"
              git push --quiet --no-verify "$remote" ":$ref"
            }
            exit "$status"
          '';
        })
      ];
    };
}
