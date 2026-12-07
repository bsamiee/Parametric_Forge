# shellcheck shell=bash
# --- [VIDEO_SHEETS] ---------------------------------------------------------------------
shopt -s nullglob
enable -f fltexpr fltexpr
usage="usage: video-sheets <video> <dir> [threshold] [gap] [floor]"
video=${ realpath "${1:?$usage}";}
out="${2:?$usage}"
threshold="${3:-0.01}" gap="${4:-3}" floor="${5:-15}"
[[ $threshold =~ ^(0([.][0-9]*)?|[.][0-9]+|1([.]0*)?)$ && $gap =~ ^[1-9][0-9]*$ && $floor =~ ^[1-9][0-9]*$ ]] || {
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
last=$((-floor))
for ((i = 0; i < n; i++)); do
  if { fltexpr "${scores[i + 1]:-0} > $threshold" && ((i - last >= gap)); } || ((i - last >= floor || i == n - 1)); then
    printf -v frame 'all/%05d.jpg' "$i"
    printf -v name 'keep/%02d_%02d_%02d.jpg' $((i / 3600)) $((i % 3600 / 60)) $((i % 60))
    ln "$frame" "$name"
    last=$i
  fi
done
magick montage -label '%t' -pointsize 22 keep/*.jpg -tile 2x2 -geometry 960x+4+4 sheets/sheet_%03d.jpg
kept=(keep/*.jpg) sheets=(sheets/*.jpg)
printf '%d frames kept, %d sheets\n' "${#kept[@]}" "${#sheets[@]}"
