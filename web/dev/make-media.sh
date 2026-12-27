#!/bin/bash
# Makes the mock's media: a 2-minute test video that looks like a screen
# recording (seekable: a keyframe every second, moov first), and one
# thumbnail per colour scheme. Needs ffmpeg. The output is committed, so the
# mock and the screenshots work without ffmpeg; run this again only to
# change them:  bash dev/make-media.sh
set -euo pipefail
cd "$(dirname "$0")/media"

# scene <c0> <c1> <window> <bar> <accent>: a desktop gradient, a window with a
# title bar, a sidebar and lines of "text", and a cursor that moves.
scene() {
  local c0=$1 c1=$2 win=$3 bar=$4 acc=$5
  echo "gradients=s=640x360:c0=$c0:c1=$c1:x0=0:y0=0:x1=640:y1=360:speed=0.004:r=15,format=yuv420p,\
drawbox=x=64:y=40:w=512:h=290:color=$win:t=fill,\
drawbox=x=64:y=40:w=512:h=26:color=$bar:t=fill,\
drawbox=x=76:y=49:w=8:h=8:color=0xff5f57:t=fill,\
drawbox=x=90:y=49:w=8:h=8:color=0xfebc2e:t=fill,\
drawbox=x=104:y=49:w=8:h=8:color=0x28c840:t=fill,\
drawbox=x=64:y=66:w=118:h=264:color=$bar@0.55:t=fill,\
drawbox=x=78:y=84:w=86:h=8:color=$acc:t=fill,\
drawbox=x=78:y=102:w=70:h=6:color=gray@0.5:t=fill,\
drawbox=x=78:y=116:w=78:h=6:color=gray@0.5:t=fill,\
drawbox=x=78:y=130:w=60:h=6:color=gray@0.5:t=fill,\
drawbox=x=200:y=86:w=260:h=14:color=gray@0.7:t=fill,\
drawbox=x=200:y=112:w=356:h=8:color=gray@0.4:t=fill,\
drawbox=x=200:y=128:w=330:h=8:color=gray@0.4:t=fill,\
drawbox=x=200:y=144:w=345:h=8:color=gray@0.4:t=fill,\
drawbox=x=200:y=172:w=170:h=110:color=$acc@0.35:t=fill,\
drawbox=x=386:y=172:w=170:h=110:color=$acc@0.2:t=fill,\
drawbox=x=200:y=298:w=356:h=6:color=gray@0.3:t=fill,drawbox=x='200+mod(t,120)/120*346':y=296:w=10:h=10:color=$acc:t=fill,\
drawbox=x='300+170*sin(t/2.1)':y='210+70*cos(t/1.7)':w=7:h=11:color=white:t=fill"
}

ffmpeg -y -loglevel error \
  -f lavfi -i "$(scene 0x1f3b73 0x6d3a8f 0xf6f7f9 0xe4e7ec 0x2f7bf6)" \
  -f lavfi -i "sine=f=220:sample_rate=44100,volume=0.04" \
  -t 120 -r 10 -c:v libx264 -preset veryslow -crf 36 -g 10 -pix_fmt yuv420p -movflags +faststart \
  -c:a aac -b:a 32k sample.mp4

i=1
for s in "0x1f3b73 0x6d3a8f 0xf6f7f9 0xe4e7ec 0x2f7bf6" \
         "0x0f5132 0x1c7c54 0xffffff 0xe8efe9 0x14a76c" \
         "0x7a2e0e 0xc2410c 0xfffaf5 0xf1e4d8 0xea580c" \
         "0x111827 0x374151 0x1f2937 0x111827 0x38bdf8" \
         "0x4c1d95 0xbe185d 0xfdf4ff 0xf0e1f5 0xc026d3" \
         "0x0c4a6e 0x0e7490 0x0b1220 0x0f1b2d 0x22d3ee"; do
  set -- $s
  ffmpeg -y -loglevel error -f lavfi -i "$(scene "$@")" -ss 4 -frames:v 1 -q:v 5 "thumb-$i.jpg"
  i=$((i + 1))
done
ls -la
