#!/bin/zsh
# Redraws the site's product pictures from Shotski's own code, on made-up screens. Needs Google Chrome, ffmpeg and cwebp.
#   site/media/make.sh [work folder]
# It builds a throwaway copy of the app with SiteMedia.swift added. The app itself, your library and your captures aren't touched.
set -e
here=${0:A:h}; root=$here/../..; work=${1:-$(mktemp -d)}; mkdir -p $work/samples $work/raw $work/app
chrome="/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"

shot() {   # name width height [page] [scale]
  local profile=$(mktemp -d) f=$work/samples/$1.png page=${4:-$here/samples.html}; rm -f $f
  "$chrome" --headless=new --user-data-dir=$profile --no-first-run --hide-scrollbars --force-device-scale-factor=${5:-2} --default-background-color=00000000 \
    --window-size=$2,$3 --virtual-time-budget=3000 --screenshot=$f "file://$page#$1" >/dev/null 2>&1 & local p=$!
  for i in {1..80}; do kill -0 $p 2>/dev/null || break; sleep 0.25; done
  kill $p 2>/dev/null || true; rm -rf $profile; [ -s $f ] || { echo "Chrome didn't draw $1"; exit 1; }
}
echo "→ sample screens"
for s in snow:1212:590 wifi:760:830 router:960:620 chat:620:650 race:1000:470 term:980:430 receipt:700:640 mail:900:440 \
         code:940:430 map:1000:700 poster:640:900 help:900:470 bill:1052:604 \
         terms:900:2400 billdesk:1360:850 plandesk:1680:800 recdesk:1360:850; do
  shot ${(s.:.)s}
done
# The recording: the fixed page without its Cancel button, the button by itself, and where it goes.
sed 's|</style>|.cancel { visibility: hidden }</style>|' $here/plan-fixed.html > $work/dodge.html
sed 's|</style>|html, body { background: none } body * { visibility: hidden } body .cancel { visibility: visible; background: #fff }</style>|' $here/plan-fixed.html > $work/cancel.html
sed 's|</html>|<script>const r = document.querySelector(".cancel").getBoundingClientRect(); document.title = "SPOT " + [r.x, r.y, r.width, r.height].join(" ")</script></html>|' $here/plan-fixed.html > $work/spot.html
for s in fixed dodge cancel; do f=$work/$s.html; [ $s = fixed ] && f=$here/plan-fixed.html; shot $s 1000 640 $f; done
spot=($("$chrome" --headless=new --user-data-dir=$(mktemp -d) --force-device-scale-factor=2 --window-size=1000,640 --dump-dom "file://$work/spot.html" 2>/dev/null | sed -n 's|.*<title>SPOT \(.*\)</title>.*|\1|p'))
[ ${#spot} = 4 ] || { echo "Couldn't find the Cancel button"; exit 1; }
echo "$spot" > $work/samples/cancel.txt
ffmpeg -loglevel error -y -i $work/samples/cancel.png -vf "crop=$((spot[3]*2)):$((spot[4]*2)):$((spot[1]*2)):$((spot[2]*2)),format=rgba" $work/samples/cancel-cut.png && mv $work/samples/cancel-cut.png $work/samples/cancel.png

echo "→ Shotski, with made-up data"
rsync -a --delete $root/Sources $root/Package.swift $work/app/
cp $here/SiteMedia.swift $work/app/Sources/Shotski/
cd $work/app
# Only in this copy: start SiteMedia instead of the app, let it reach the controls, and keep every window off the real screen.
perl -0pi -e 's/let app = NSApplication\.shared\n/let app = NSApplication.shared\nif CommandLine.arguments.count >= 5, CommandLine.arguments[1] == "--site-media" {\n    app.setActivationPolicy(.prohibited)\n    Task { \@MainActor in await SiteMedia.run(Array(CommandLine.arguments[2...])) }\n    app.run()\n}\n/' Sources/Shotski/main.swift
perl -pi -e 's/private\(set\) //; s/private (static |let |var |func |lazy )/$1/' Sources/Shotski/{Capture,RecordSetup,ScrollCapture,Windows,Editor}.swift
perl -pi -e 's/\b\w+\.(orderFrontRegardless\(\)|makeKeyAndOrderFront\(nil\))/_ = 0/; s/NSApp\.activate\(ignoringOtherApps: true\)/_ = 0/' Sources/Shotski/{RecordSetup,ScrollCapture,Windows}.swift
# The sample screen stands in for the display, and the windows are drawn as they look in front.
perl -pi -e 's/screens: NSScreen\.screens\.map\(\\\.frame\)/screens: [screenFrame]/' Sources/Shotski/Capture.swift
perl -pi -e 's/^(final class (SetupBar: NSPanel|EditorWindow: NSWindow) \{)/$1\n    override var isKeyWindow: Bool { true }\n    override var isMainWindow: Bool { true }/' Sources/Shotski/{RecordSetup,Editor}.swift
grep -q -- --site-media Sources/Shotski/main.swift
swift build -c release 2>&1 | grep -E "error|Build|Compiling" | tail -15
[ -x .build/release/Shotski ]
pass() { .build/release/Shotski --site-media $work/samples $work/raw $1 | grep -v '/[0-9]*\.png'; }
pass bug
[ "$ONLY" = bug ] && exit 0
pass clips
[ "$ONLY" = clips ] && exit 0
# The finished recording goes into the library, as a video and as a GIF.
ffmpeg -loglevel error -y -f concat -i $work/raw/rec/list.txt -ss 2.2 -vf "crop=2000:1280:360:140,scale=1000:-2,fps=30" -pix_fmt yuv420p $work/samples/scroll.mp4
pass library
[ "$ONLY" = library ] && exit 0

echo "→ files for the site"
img=$root/site/public/img; mkdir -p $img; rm -f $img/*; cd $work/raw
webp() { local out=$1; shift; cwebp -quiet -q 86 -m 6 -sharp_yuv "$@" -o $img/$out.webp; }      # name, options, picture
clip() {   # frames, name, crop, quality, [start]
  ffmpeg -loglevel error -y -f concat -i $1/list.txt -ss ${5:-0} -vf "$3,fps=30,scale=out_color_matrix=bt709:out_range=tv,format=yuv420p" -colorspace bt709 -color_primaries bt709 -color_trc bt709 \
    -c:v libx264 -preset slow -tune animation -crf $4 -movflags +faststart -an $img/$2.mp4
}
# Phones get a closer crop of the same thing.
wide="crop=2280:1500:220:100" narrow="crop=1308:1540:1052:80"
clip hero hero $wide,scale=1680:-2 24; clip hero hero-narrow $narrow,scale=1000:-2 25
webp hero -crop 220 100 2280 1500 -resize 1800 0 hero.png; webp hero-narrow -crop 1052 80 1308 1540 -resize 1000 0 hero.png
wide="crop=2240:1580:240:60" narrow="crop=1160:1160:540:258"
clip rec rec $wide,scale=1680:-2 25; clip rec rec-narrow $narrow,scale=900:-2 26 2.2
webp rec -crop 240 60 2240 1580 -resize 1680 0 rec-setup.png; webp rec-narrow -crop 540 258 1160 1160 -resize 900 0 rec.png
webp marks marks.png; for m in hide highlight circle note; do cwebp -quiet -lossless -z 9 mark-$m.png -o $img/mark-$m.webp; done
webp bug bug.png; webp fixed -crop 200 160 1660 1000 $work/samples/fixed.png
webp long-page -resize 1400 0 long.png; webp scroll-bar scroll-bar.png
for q in wifi cancel refund all; do webp library-$q library-$q.png; webp library-$q-narrow -crop 0 0 1140 1180 library-$q-narrow.png; done
# The clip at the top of the README.
ffmpeg -loglevel error -y -f concat -i hero/list.txt -vf "crop=2280:1500:220:100,fps=12,scale=960:-1:flags=lanczos,split[a][b];[a]palettegen=max_colors=200[p];[b][p]paletteuse=dither=none:diff_mode=rectangle" $root/assets/demo.gif
shot card 1200 630 $here/og.html 1; cp $work/samples/card.png $root/site/public/og.png
shot icon 256 256 $here/og.html 1; cp $work/samples/icon.png $root/site/public/icon.png
sips -Z 64 $work/samples/icon.png --out $root/site/public/favicon.png >/dev/null
ls -la $img $root/site/public
