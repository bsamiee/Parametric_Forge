{
  flake.modules.homeManager.media =
    { pkgFor, pkgs, ... }:
    {

      # --- [VIDEO_SHEETS] ---------------------------------------------------------------

      home.packages = [
        (pkgs.writeShellApplication {
          name = "video-sheets";
          runtimeInputs = [ (pkgFor "ffmpeg-full") ];
          text = ''
            for loadable in fltexpr ln mkdir realpath rm; do enable -f "$loadable" "$loadable"; done

            readonly usage="usage: video-sheets <video> <dir> [threshold] [gap] [floor]"

            video=''${ realpath "''${1:?$usage}";}
            out=''${2:?$usage} threshold=''${3:-0.01} gap=''${4:-3} floor=''${5:-15}
            [[ $threshold =~ ^(0([.][0-9]*)?|1([.]0*)?)$ && $gap =~ ^[1-9][0-9]*$ && $floor =~ ^[1-9][0-9]*$ ]] || {
              echo "$usage: threshold in [0, 1], gap and floor positive integers" >&2
              exit 2
            }
            rm -rf "$out"/{all,keep,sheets}
            mkdir -p "$out"/{all,keep,sheets}
            cd "$out" || exit
            ffmpeg -nostdin -v error -i "$video" -an -vf "fps=1,select='gte(scene,0)',metadata=print:key=lavfi.scene_score:file=scores.txt" \
              -fps_mode passthrough -start_number 0 -q:v 2 all/%05d.jpg
            mapfile -t metadata <scores.txt
            n=$((''${#metadata[@]} / 2)) last_kept=$((-floor)) concat=()
            for ((i = 0; i < n; i++)); do
              ((i == n - 1 || i - last_kept >= floor)) || { ((i - last_kept >= gap)) && fltexpr "''${metadata[2 * i + 3]#*=} > threshold"; } || continue
              printf -v frame 'all/%05d.jpg' "$i"
              printf -v timecode '%02d_%02d_%02d' $((i / 3600)) $((i % 3600 / 60)) $((i % 60))
              ln "$frame" "keep/$timecode.jpg"
              concat+=("file file:keep/$timecode.jpg" "file_packet_meta label $timecode")
              last_kept=$i
            done
            ffmpeg -v error -f concat -safe 0 -protocol_whitelist file,pipe -i pipe: -start_number 0 -q:v 2 -vf "scale=960:-1,format=yuv444p,
              pad=iw:ih+29:color=white,drawtext=text='%{metadata\:label}':fontsize=22:x=(w-tw)/2:y=h-(29+th)/2,tile=2x2:margin=4:padding=8:color=white" \
              sheets/sheet_%03d.jpg <<<"''${ printf '%s\n' "''${concat[@]}";}"
            kept=(keep/*.jpg) sheets=(sheets/*.jpg)
            printf '%d frames kept, %d sheets\n' "''${#kept[@]}" "''${#sheets[@]}"
          '';
        })
      ];
    };
}
