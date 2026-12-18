#!/bin/sh
# Renders banner.html to .github/images/banner.webp, the picture at the top of the README.
# Needs Google Chrome and cwebp (brew install webp). Run it from anywhere.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
chrome="/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
mkdir -p "$root/.build"
png="$root/.build/readme-banner.png"  # kept: .build is git-ignored

"$chrome" --headless=new --disable-gpu --hide-scrollbars --force-device-scale-factor=2 \
  --default-background-color=00000000 --window-size=1280,720 \
  --screenshot="$png" "file://$here/banner.html" >/dev/null 2>&1
cwebp -quiet -q 86 -alpha_q 100 "$png" -o "$root/.github/images/banner.webp"
echo "Wrote .github/images/banner.webp"
