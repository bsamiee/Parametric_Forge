{
  flake.modules.homeManager.media =
    { pkgFor, pkgs, ... }:
    {

      # --- [PACKAGES] -------------------------------------------------------------------

      home.packages = [
        (pkgs.writeShellApplication {
          name = "video-sheets";
          runtimeInputs = [
            (pkgFor "ffmpeg-full")
            pkgs.coreutils
          ];
          text = ''
            shopt -s nullglob
            enable -f fltexpr fltexpr
            enable -f mktemp mktemp 2>/dev/null || :
            enable -f rm rm 2>/dev/null || :
            enable -f ln ln 2>/dev/null || :

            readonly usage="usage: video-sheets <video> <dir> [threshold] [gap] [floor]"

            video=''${ realpath -e -- "''${1:?$usage}"; }
            out=''${ realpath -m -- "''${2:?$usage}"; }
            out="''${out%/}/" threshold=''${3:-0.01} gap=''${4:-3} floor=''${5:-15}
            [[ $threshold =~ ^(0([.][0-9]*)?|1([.]0*)?)$ && $gap =~ ^[1-9][0-9]*$ && $floor =~ ^[1-9][0-9]*$ ]] || {
              printf '%s: threshold in [0, 1], gap and floor positive integers\n' "$usage" >&2
              exit 2
            }
            # Compare file identities so case-insensitive filesystems cannot bypass the guard.
            ancestor=$video
            while [[ -n $ancestor ]]; do
              for target in "$out"{all,keep,sheets,scores.txt}; do
                [[ ! $ancestor -ef $target ]] || {
                  printf 'input video lies in generated output paths: %s\n' "$video" >&2
                  exit 2
                }
              done
              ancestor=''${ancestor%/*}
            done

            # Generate both passes separately so a failed conversion leaves prior outputs intact.
            [[ -d $out ]] || mkdir -p -- "$out"
            work=''${ mktemp -d -- "''${out}.video-sheets.XXXXXXXX"; }
            trap 'rm -rf -- "$work"' EXIT
            cd -- "$work" || exit
            mkdir -- all keep sheets
            ffmpeg -nostdin -v error -abort_on empty_output -i "$video" -an -vf "fps=1,select='gte(scene,0)',metadata=print:key=lavfi.scene_score:file=scores.txt" \
              -fps_mode passthrough -start_number 0 -q:v 2 all/%05d.jpg
            mapfile -t metadata <scores.txt
            n=$((''${#metadata[@]} / 2)) last_kept=$((-floor)) concat=()
            for ((i = 0; i < n; i++)); do
              ((i == n - 1 || i - last_kept >= floor)) || { ((i - last_kept >= gap)) && fltexpr "''${metadata[2 * i + 1]#*=} > threshold"; } || continue
              printf -v frame 'all/%05d.jpg' "$i"
              read -r _ frame_pts _ <<<"''${metadata[2 * i]}"
              frame_pts=''${frame_pts#pts:}
              printf -v timecode '%02d_%02d_%02d' $((frame_pts / 3600)) $((frame_pts % 3600 / 60)) $((frame_pts % 60))
              ln -- "$frame" "keep/$timecode.jpg"
              concat+=("file file:keep/$timecode.jpg" "file_packet_meta label $timecode")
              last_kept=$i
            done
            ffmpeg -nostdin -v error -abort_on empty_output -f concat -safe 0 -protocol_whitelist file,pipe -i pipe: -start_number 0 -q:v 2 -vf "scale=960:-1,format=yuv444p,
              pad=iw:ih+29:color=white,drawtext=text='%{metadata\:label}':fontsize=22:x=(w-tw)/2:y=h-(29+th)/2,tile=2x2:margin=4:padding=8:color=white" \
              sheets/sheet_%03d.jpg <<<"''${ printf '%s\n' "''${concat[@]}";}"
            kept=(keep/*.jpg) sheets=(sheets/*.jpg)
            cd -- "$out" || exit
            mv -fT -- "$work/scores.txt" scores.txt
            rm -rf -- all keep sheets
            mv -- "$work"/{all,keep,sheets} .
            printf '%d frames kept, %d sheets\n' "''${#kept[@]}" "''${#sheets[@]}"
          '';
        })
      ];
    };
}
