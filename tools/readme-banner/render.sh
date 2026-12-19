#!/bin/sh
# Renders the README's two pictures: banner.html to .github/images/banner.webp (the app, at the top) and
# website-banner.html to .github/images/website.webp (the website).
# Needs Google Chrome and cwebp (brew install webp). Run it from anywhere.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
chrome="/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
mkdir -p "$root/.build"
png="$root/.build/readme-banner.png"  # kept: .build is git-ignored

# banner.html is the app banner; website-banner.html is the website's home page in a browser window.
for name in banner website; do
  html=$here/banner.html; [ "$name" = website ] && html=$here/website-banner.html
  "$chrome" --headless=new --disable-gpu --hide-scrollbars --force-device-scale-factor=2 \
    --default-background-color=00000000 --window-size=1280,720 --virtual-time-budget=6000 \
    --screenshot="$png" "file://$html" >/dev/null 2>&1
  cwebp -quiet -q 86 -alpha_q 100 "$png" -o "$root/.github/images/$name.webp"
  echo "Wrote .github/images/$name.webp"
done
