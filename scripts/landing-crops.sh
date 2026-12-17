#!/bin/zsh
# The landing's pictures, cut from the full-size demo shots (scripts/demo-shots.sh → site/assets/shots/demo/*.png, 3000 px):
# each one is cropped to the feature its text talks about, so it reads on a phone. Re-run after every reshoot:
#   scripts/demo-shots.sh && scripts/landing-crops.sh
# Out: site/assets/shots/crops/<name>.jpg, at most 1400 px wide (2× of how big it shows), JPEG q80.
# Table: name | shot | x y w h (0–1 of the shot, from the top-left) | max width (optional)
set -e
cd "$(dirname "$0")/.."
SRC=site/assets/shots/demo; OUT=site/assets/shots/crops
mkdir -p $OUT
CROPS=(
  # the hero: the whole window, a choice being made
  # the tour: one request, start to shipped (16:10 each, the board without the right column where it adds nothing)
  # how it works: the real screen next to each pixel idea
  "decide|choices|0.012 0.19 0.678 0.72"
  "how-say|request-mark|0.265 0.19 0.47 0.52"
  "how-pictures|choice-making|0.42 0.035 0.58 0.5"
  "how-build|roadmap|0.008 0.52 0.68 0.3"
  "how-sync|roadmap|0.008 0.22 0.68 0.3"
  "how-needs|sessions|0.008 0.6 0.545 0.2"
  "how-standard|test-preview|0.42 0.035 0.58 0.56"
  "how-tests|test|0.02 0.375 0.66 0.29"
  "how-lost|ready|0.01 0.2 0.68 0.245"
  "how-mac|request-mark|0.265 0.76 0.47 0.17"
  "how-tasks|tasks|0.31 0.185 0.385 0.49"
  "how-ship|ship|0.2 0.32 0.3 0.43"
  "how-feedback|report-bug|0.3 0.235 0.395 0.565"
)
for c in $CROPS; do
  IFS='|' read -r name shot box max <<< "$c"
  read -r x y w h <<< "$box"
  f=$SRC/$shot.png
  [ -f $f ] || { echo "$name  MISSING $f"; continue; }
  W=$(sips -g pixelWidth $f | awk '/pixelWidth/{print $2}'); H=$(sips -g pixelHeight $f | awk '/pixelHeight/{print $2}')
  cw=$(printf '%.0f' $((w * W))); ch=$(printf '%.0f' $((h * H))); cx=$(printf '%.0f' $((x * W))); cy=$(printf '%.0f' $((y * H)))
  magick $f -crop ${cw}x${ch}+${cx}+${cy} +repage -resize "${max:-1400}x>" -strip -quality 80 -sampling-factor 4:2:0 $OUT/$name.jpg
  echo "$name  $(sips -g pixelWidth -g pixelHeight $OUT/$name.jpg | awk '/pixel/{printf "%s ", $2}')· $(( $(stat -f%z $OUT/$name.jpg) / 1024 )) KB"
done
# hero.jpg and tour-*.jpg are the first frames of the landing clips: node scripts/landing-clips.mjs writes them.
