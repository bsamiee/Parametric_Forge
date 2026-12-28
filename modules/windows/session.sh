# --- [PARALLELS] ------------------------------------------------------------------------

prl() {
    case $launch in
        '') prlctl "$@" ;;
        *) jq -nr --args '"prlctl " + ($ARGS.positional | @sh)' -- "$@" | ssh "$launch" bash ;;
    esac
}
state() { prl list -aj "$vm" | jq -r '.[0].status'; }
guest() { prl exec "$vm" --current-user --resolve-paths "$@"; }
start() {
    case $(state) in
        stopped) prl start "$vm" ;;
        suspended | paused) prl resume "$vm" ;;
        running) return ;;
    esac
    until guest cmd /d /c ver >/dev/null 2>&1; do
        ((SECONDS < 600)) || exit 69
        sleep 2
    done
}

# --- [SESSION] --------------------------------------------------------------------------

action=${1:-status}
shift "$(( $# > 0 ))"
case $action in
    status) state ;;
    start) start ;;
    suspend) prl suspend "$vm" ;;
    run) guest powershell -NoProfile -File "$session" "$action" "$@" ;;
    rhino)
        start
        guest powershell -NoProfile -File "$session" "$action" "$major" "$@"
        ;;
    *) printf 'usage: %s {status|start|suspend|run directory command ...|rhino [model] [package folders ...]}\n' "$vm" >&2; exit 2 ;;
esac
