#!/bin/zsh
# Redraws the site's product pictures from Shotski's own code, on made-up screens. Needs Google Chrome, ffmpeg and cwebp.
#   site/media/make.sh [work folder]
# It builds a throwaway copy of the app with SiteMedia.swift added. The app itself, your library and your captures aren't touched.
set -e
here=${0:A:h}; root=$here/../..; work=${1:-$(mktemp -d)}; mkdir -p $work/samples $work/raw $work/app
chrome="/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"

shot() {   # name width height [page] [scale]
  local profile=$(mktemp -d) f=$work/samples/$1.png; rm -f $f
  "$chrome" --headless=new --user-data-dir=$profile --no-first-run --hide-scrollbars --force-device-scale-factor=${5:-2} --default-background-color=00000000 \
    --window-size=$2,$3 --virtual-time-budget=3000 --screenshot=$f "file://$here/${4:-samples}.html#$1" >/dev/null 2>&1 & local p=$!
  for i in {1..80}; do kill -0 $p 2>/dev/null || break; sleep 0.25; done
  kill $p 2>/dev/null || true; rm -rf $profile; [ -s $f ] || { echo "Chrome didn't draw $1"; exit 1; }
}
echo "→ sample screens"
for s in snow:1212:590 wifi:760:830 router:960:620 chat:620:650 race:1000:470 term:980:430 receipt:700:640 mail:900:440 \
         code:940:430 sheet:960:374 plan:900:430 map:1000:700 poster:640:900 guide:900:2370 desk:1680:800; do
  shot ${(s.:.)s}
done

ffmpeg -loglevel error -y -loop 1 -t 6 -i $work/samples/guide.png -vf "crop=1800:1200:0:'min(t*300,1500)',scale=1200:800,fps=30" -pix_fmt yuv420p $work/samples/scroll.mp4

echo "→ Shotski, with made-up data"
rsync -a --delete $root/Sources $root/Package.swift $work/app/
cp $here/SiteMedia.swift $work/app/Sources/Shotski/
cd $work/app
# Only in this copy: start SiteMedia instead of the app, and let it place the selection and pick the mode.
perl -0pi -e 's/let app = NSApplication\.shared\n/let app = NSApplication.shared\nif CommandLine.arguments.count == 4, CommandLine.arguments[1] == "--site-media" {\n    app.setActivationPolicy(.prohibited)\n    Task { \@MainActor in await SiteMedia.run(Array(CommandLine.arguments[2...])) }\n    app.run()\n}\n/' Sources/Shotski/main.swift
perl -pi -e 's/private var (dragStart|dragNow): NSPoint/var $1: NSPoint/' Sources/Shotski/Capture.swift
perl -pi -e 's/private\(set\) var mode/var mode/' Sources/Shotski/Capture.swift
grep -q -- --site-media Sources/Shotski/main.swift
swift build -c release 2>&1 | grep -E "error|warning: unre|Compiling|Build" | tail -5
.build/release/Shotski --site-media $work/samples $work/raw | grep -v frames/

echo "→ files for the site"
img=$root/site/public/img; mkdir -p $img; cd $work/raw
webp() { local out=$1; shift; cwebp -quiet -q 86 -m 6 -sharp_yuv "$@" -o $img/$out.webp; }      # name, options, picture
webp editor editor.png
# Phones get two details of the same window: the tools, and the part being marked up.
narrow="split[a][b];[a]crop=870:62:150:29,scale=1000:70,pad=1000:86:0:0:0x151515[t];[b]crop=1000:1000:780:330[c];[t][c]vstack"
ffmpeg -loglevel error -y -i editor.png -vf "$narrow" editor-narrow.png; webp editor-narrow editor-narrow.png
for m in s v g l; do webp capture-$m capture-$m.png; webp capture-$m-narrow capture-$m-narrow.png; done
for q in wifi refund econnrefused all; do webp library-$q library-$q.png; webp library-$q-narrow -crop 0 0 1140 1180 library-$q-narrow.png; done
webp long-page -resize 1200 0 long.png
clip() { ffmpeg -loglevel error -y -f concat -i frames/list.txt -vf "$1fps=30,scale=out_color_matrix=bt709:out_range=tv,format=yuv420p" -colorspace bt709 -color_primaries bt709 -color_trc bt709 -c:v libx264 -preset slow -tune animation -crf $2 -movflags +faststart -an $img/$3.mp4; }
clip "" 24 editor
clip "$narrow," 23 editor-narrow
shot card 1200 630 og 1; cp $work/samples/card.png $root/site/public/og.png
shot icon 256 256 og 1; cp $work/samples/icon.png $root/site/public/icon.png
sips -Z 64 $work/samples/icon.png --out $root/site/public/favicon.png >/dev/null
ls -la $img $root/site/public
