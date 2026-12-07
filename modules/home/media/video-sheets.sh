# shellcheck shell=bash
# --- [VIDEO_SHEETS] ---------------------------------------------------------------------
shopt -s nullglob
enable -f fltexpr fltexpr
usage="usage: video-sheets <video> <dir> [threshold] [gap] [floor]"
video=${ realpath "${1:?$usage}";}
out="${2:?$usage}"
threshold="${3:-0.01}" gap="${4:-3}" floor="${5:-15}"
[[ $threshold =~ ^(0([.][0-9]*)?|[.][0-9]+|1([.]0*)?)$ && $gap =~ ^[1-9][0-9]*$ && $floor =~ ^[1-9][0-9]*$ ]] ||
  {
    echo "$usage: threshold in [0, 1], gap and floor positive integers" >&2
    exit 2
  }
rm -rf "$out"/{all,keep,sheets}
mkdir -p "$out"/{all,keep,sheets}
cd "$out" || exit
ffmpeg -nostdin -v error -i "$video" -an -vf "fps=1,select='gte(scene,0)',metadata=print:key=lavfi.scene_score:file=scores.txt" \
  -fps_mode passthrough -start_number 0 -q:v 2 all/%05d.jpg
mapfile -t scores < <(rg --only-matching --pcre2 'scene_score=\K.+' scores.txt)
n=${#scores[@]}
((n > 0)) || {
  echo "video-sheets: no frames extracted from $video" >&2
  exit 1
}
seconds=()
last=$((-floor))
for ((i = 0; i < n; i++)); do
  next=${scores[i + 1]:-0}
  if { fltexpr "$next > $threshold" && ((i - last >= gap)); } || ((i - last >= floor || i == n - 1)); then
    seconds+=("$i")
    last=$i
  fi
done
for second in "${seconds[@]}"; do
  printf -v name '%02d_%02d_%02d' $((second / 3600)) $((second % 3600 / 60)) $((second % 60))
  printf -v frame '%05d' "$second"
  ln "all/$frame.jpg" "keep/$name.jpg"
done
magick montage -label '%t' -pointsize 22 keep/*.jpg -tile 2x2 -geometry 960x+4+4 sheets/sheet_%03d.jpg
sheets=(sheets/*.jpg)
printf '%d frames kept, %d sheets\n' "${#seconds[@]}" "${#sheets[@]}"
