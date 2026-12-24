#!/bin/sh
# Draws the Flutter app's icons from the site's favicon, as staged. Run by the pre-commit hook.
set -eu
cd "$(git rev-parse --show-toplevel)"

for tool in rsvg-convert magick; do
    command -v "$tool" >/dev/null || {
        echo "app-icons: $tool is missing (brew install librsvg imagemagick)" >&2
        exit 1
    }
done

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
git show :frontend/src/assets/favicon.svg >"$tmp/icon.svg"

# size, output
plain() {
    rsvg-convert -w "$1" -h "$1" "$tmp/icon.svg" -o "$2"
}

# size, art size, background, output. The margin keeps the art whole when a launcher crops to a circle.
padded() {
    rsvg-convert -w "$2" -h "$2" "$tmp/icon.svg" -o "$tmp/art.png"
    magick -size "$1x$1" "xc:$3" "$tmp/art.png" -gravity center -composite -strip "PNG32:$4"
}

web=mobile/web
plain 32 $web/favicon.png
plain 192 $web/icons/Icon-192.png
plain 512 $web/icons/Icon-512.png
padded 192 108 white $web/icons/Icon-maskable-192.png
padded 512 288 white $web/icons/Icon-maskable-512.png

res=mobile/android/app/src/main/res
for density in mdpi:2 hdpi:3 xhdpi:4 xxhdpi:6 xxxhdpi:8; do
    dir=$res/mipmap-${density%:*}
    scale=${density#*:}
    plain $((24 * scale)) "$dir/ic_launcher.png"
    padded $((54 * scale)) $((25 * scale)) none "$dir/ic_launcher_foreground.png"
done

git add $web/favicon.png $web/icons $res/mipmap-*/ic_launcher*.png
