cd "$(dirname "$0")"
if [ ! -f film.mkv ]; then
  python3 - <<'P'
def srt(w): return "\n".join(f"{k+1}\n00:{(k*4)//60:02}:{(k*4)%60:02},000 --> 00:{(k*4+3)//60:02}:{(k*4+3)%60:02},500\n{w} {k+1}\n" for k in range(29))
open("en.srt","w").write(srt("I kept the letter."))
P
  ffmpeg -nostdin -v error -y -f lavfi -i "gradients=s=1280x720:c0=0x14324a:c1=0xd98a3d:c2=0x5a2a55:n=3:speed=0.02:r=24:d=120" -f lavfi -i "testsrc2=s=420x236:r=24:d=120" -f lavfi -i "sine=f=220:d=120" -f lavfi -i "sine=f=440:d=120" -i en.srt \
   -filter_complex "[0][1]overlay=x='(W-w)/2+300*sin(t/2)':y='(H-h)/2+120*cos(t/3)'[v]" -map "[v]" -map 2 -map 3 -map 4 -c:v libx264 -preset veryfast -crf 23 -g 48 -pix_fmt yuv420p -c:a aac -ac 2 -b:a 96k -c:s srt \
   -metadata:s:a:0 language=eng -metadata:s:a:1 language=jpn -metadata:s:s:0 language=eng film.mkv
  mkdir -p hls; ffmpeg -nostdin -v error -y -i film.mkv -map 0:v -map 0:a:0 -c:v libx264 -preset veryfast -vf scale=854:480 -b:v 1200k -g 48 -c:a aac -f hls -hls_time 4 -hls_playlist_type vod -hls_segment_filename "hls/seg%03d.ts" hls/index.m3u8
fi
ls -la film.mkv hls | head -5
python3 - <<'P'
import subprocess,os
for port,name,sid in ((8097,"Living Room","a"*32),(8098,"Living Room","a"*32),(8099,"Cabin","b"*32),(8197,"Living Room","c"*32),(8297,"Living Room","d"*32)):
    subprocess.run(["pkill","-f",f"server.py {port} "])
    subprocess.Popen(["python3","-W","ignore","server.py",str(port),name,sid],stdout=open(f"{port}.log","w"),stderr=subprocess.STDOUT,stdin=subprocess.DEVNULL,start_new_session=True)
P
sleep 2; cat 8*.log
