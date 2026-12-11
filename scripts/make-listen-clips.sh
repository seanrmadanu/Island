#!/bin/zsh
# Usage: scripts/make-listen-clips.sh <dir> > <dir>/list.txt, then build/Island.app/Contents/MacOS/Island --listen-test <dir>/list.txt <out>.
# Makes name call-outs in 12 voices (normal, 22 dB quieter, across a room) plus look-alike sentences. Needs ffmpeg.
D=$1; cd $D
voices=("Samantha" "Daniel" "Karen" "Rishi" "Moira" "Fred" "Albert" "Kathy" "Ralph" "Eddy (English (US))" "Flo (English (UK))" "Reed (English (UK))")
phrases=("Sean!" "Hey Sean, come here." "Shawn, can you help me with this?" "Sean? Dinner's ready." "Yo Sean, look." "Sean, phone call for you.")
rates=(175 200 150 230 180 165)
i=0
for v in $voices; do
  for k in 1 2; do
    p=${phrases[$(( (i + k) % ${#phrases} + 1 ))]}
    r=${rates[$(( (i + k) % ${#rates} + 1 ))]}
    base=c$i-$k
    say -v "$v" -r $r -o $base.aiff "$p" 2>/dev/null || continue
    ffmpeg -loglevel error -y -i $base.aiff -ac 1 -ar 48000 -af "loudnorm=I=-23" -c:a pcm_f32le $base-normal.wav
    ffmpeg -loglevel error -y -i $base-normal.wav -af "volume=-22dB" -c:a pcm_f32le $base-quiet.wav
    ffmpeg -loglevel error -y -i $base-normal.wav -filter_complex "[0]highpass=f=250,lowpass=f=3000,aecho=0.8:0.7:60|130:0.35|0.25,volume=-16dB[s];anoisesrc=c=pink:a=0.004:d=6:r=48000[n];[s][n]amix=inputs=2:duration=first:normalize=0" -c:a pcm_f32le $base-far.wav
    for c in normal quiet far; do echo "$c|sean|$v: $p|2.5|$D/$base-$c.wav"; done
    rm $base.aiff
  done
  i=$((i+1))
done
negs=("I saw the show on TV last night." "She's going on a trip in June." "We should shop on Sunday." "The sun is shining again.")
j=0
for p in $negs; do
  say -v Samantha -o n$j.aiff "$p"; ffmpeg -loglevel error -y -i n$j.aiff -ac 1 -ar 48000 -af "loudnorm=I=-23" -c:a pcm_f32le n$j.wav; rm n$j.aiff
  echo "neg|-|$p|2.5|$D/n$j.wav"; j=$((j+1))
done
