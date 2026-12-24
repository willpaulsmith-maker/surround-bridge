#!/bin/bash
# Behavioural tests of the bridge's output stream, in file mode (nothing plays on any device):
# test media -> `sbridge file` (the whole live pipeline, input ring included) -> IEC 61937 dump,
# checked with ffprobe/ffmpeg: codec/layout, burst spacing, where each test tone ends up.
#   scripts/regress.sh [sbridge]   (default build/<arch>/sbridge)
# Needs bash, ffmpeg, ffprobe, python3.
set -uo pipefail
cd "$(dirname "$0")/.."
SB="${1:-build/$(uname -m)/sbridge}"
[ -x "$SB" ] || { echo "$SB not found (run scripts/build.sh)"; exit 2; }
PY=$(command -v python3 || command -v python) || { echo "python3 not found"; exit 2; }
W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT
FAIL=0
pass() { echo "  ok    $1"; }
fail() { echo "  FAIL  $1"; FAIL=1; }
ff() { timeout 60 ffmpeg -nostdin -hide_banner -loglevel error -y "$@"; }
gen() { ff -f lavfi -i "aevalsrc=${1}:s=${3:-44100}:d=6" -t 6 -c:a flac "$W/${2}.flac"; }   # always capped at 6 s

echo "generating test media in $W"
gen "0.25*sin(2*PI*1000*t)|0" left
gen "0.25*sin(2*PI*1000*t)|0.25*sin(2*PI*1000*t)" centre
gen "0.25*sin(2*PI*1000*t)|-0.25*sin(2*PI*1000*t)" anti
# 5.1 with one tone per channel (FL 300, FR 500, FC 700, LFE 60, SL 1100, SR 1300)
ff -f lavfi -i sine=f=300:sample_rate=48000 -f lavfi -i sine=f=500:sample_rate=48000 -f lavfi -i sine=f=700:sample_rate=48000 \
   -f lavfi -i sine=f=60:sample_rate=48000 -f lavfi -i sine=f=1100:sample_rate=48000 -f lavfi -i sine=f=1300:sample_rate=48000 \
   -filter_complex "join=inputs=6:channel_layout=5.1(side):map=0.0-FL|1.0-FR|2.0-FC|3.0-LFE|4.0-SL|5.0-SR[a]" \
   -map "[a]" -t 6 -c:a flac "$W/six.flac"

cat > "$W/levels.py" <<'EOF'
# levels (dB) per channel of a 6-ch f32le decode, seconds 2..4; then a rule
import sys, math
from array import array
a = array('f'); a.frombytes(open(sys.argv[1], 'rb').read()); ch = 6; rate = 48000
seg = a[2 * rate * ch: 4 * rate * ch]
db = []
for c in range(ch):
    x = seg[c::ch]; e = math.fsum(v * v for v in x) / max(1, len(x)); db.append(10 * math.log10(e) if e > 1e-15 else -150.0)
FL, FR, FC, LFE, SL, SR = db
ok = {'left': FL > max(FR, FC, SR) + 20, 'centre': FC > FL - 6 and max(SL, SR) < FL - 30,
      'anti': min(SL, SR) > max(FL, FR, FC) + 6}[sys.argv[2]]
print(('ok ' if ok else 'BAD ') + ' '.join('%s %.1f' % (n, v) for n, v in zip(['FL', 'FR', 'FC', 'LFE', 'SL', 'SR'], db)))
EOF
cat > "$W/bursts.py" <<'EOF'
import sys
d = open(sys.argv[1], 'rb').read()
offs = [i for i in range(0, len(d) - 4, 2) if d[i:i+4] == b'\x72\xf8\x1f\x4e']
print(sorted(set(offs[i+1] - offs[i] for i in range(len(offs) - 1))) if len(offs) > 1 else [])
EOF
cat > "$W/freqs.py" <<'EOF'
import sys, wave, struct
w = wave.open(sys.argv[1]); ch = w.getnchannels(); sr = w.getframerate()
w.readframes(sr); data = w.readframes(sr * 3)
n = len(data) // (2 * ch); s = struct.unpack('<%dh' % (n * ch), data)
print(' '.join(str(round(sum(1 for i in range(1, n) if (x[i-1] < 0) != (x[i] < 0)) / 2 / (n / sr), -1))
               for x in (s[c::ch] for c in range(ch))))
EOF

run() { timeout 120 "$SB" file "$@" > "$W/log.txt" 2>&1 || { fail "sbridge file $*: $(tail -2 "$W/log.txt")"; return 1; }; }
stream() { # name dump codec layout spacing
    local info; info=$(ffprobe -v error -f spdif -i "$2" -show_entries stream=codec_name,channel_layout,sample_rate -of csv=p=0)
    [ "$info" = "$3,48000,$4" ] && pass "$1: $3 $4 48 kHz" || fail "$1: got '$info', want '$3,48000,$4'"
    local sp; sp=$("$PY" -I "$W/bursts.py" "$2")
    [ "$sp" = "[$5]" ] && pass "$1: bursts every $5 bytes" || fail "$1: burst spacing $sp"
}
place() { # name dump rule
    ff -f spdif -i "$2" -f f32le -ac 6 "$W/dec.raw"
    local r; r=$("$PY" -I "$W/levels.py" "$W/dec.raw" "$3")
    case "$r" in ok*) pass "$1: ${r#ok }";; *) fail "$1: ${r#BAD }";; esac
}

for codec in ac3 dts; do
    flag=""; spacing=6144; [ $codec = dts ] && { flag=--dts; spacing=2048; }
    echo "$codec, stereo upmixed to 5.1"
    run "$W/centre.flac" "$W/c.spdif" $flag && { stream "$codec upmix" "$W/c.spdif" $codec "5.1(side)" $spacing; place "$codec centred" "$W/c.spdif" centre; }
    run "$W/left.flac" "$W/l.spdif" $flag && place "$codec hard left" "$W/l.spdif" left
    run "$W/anti.flac" "$W/a.spdif" $flag && place "$codec ambience" "$W/a.spdif" anti
    echo "$codec, upmix off"
    run "$W/centre.flac" "$W/s.spdif" $flag --no-upmix && stream "$codec stereo" "$W/s.spdif" $codec stereo $spacing
done

echo "5.1 input stays 5.1 (no upmix), channels in place"
run "$W/six.flac" "$W/6.spdif" && {
    stream "5.1 input" "$W/6.spdif" ac3 "5.1(side)" 6144
    ff -f spdif -i "$W/6.spdif" -c:a pcm_s16le "$W/6.wav"
    f=$("$PY" -I "$W/freqs.py" "$W/6.wav")
    [ "$f" = "300.0 500.0 700.0 60.0 1100.0 1300.0" ] && pass "5.1 input: channel mapping ($f)" || fail "5.1 input: channels '$f'"
}

echo "real-time pacing (the stand-in for a device's clock)"
t0=$("$PY" -c 'import time; print(time.time())')
run "$W/left.flac" "$W/rt.spdif" --realtime && {
    dt=$("$PY" -c "import time, sys; print('%.2f' % (time.time() - float(sys.argv[1])))" "$t0")
    "$PY" -c "import sys; sys.exit(0 if 5.8 < float(sys.argv[1]) < 7.0 else 1)" "$dt" && pass "6 s file took $dt s" || fail "6 s file took $dt s"
}

cat > "$W/rawfreqs.py" <<'EOF'
# f32le file with N channels: frames, then the zero-crossing frequency of each channel (s 1..4)
import sys
from array import array
a = array('f'); a.frombytes(open(sys.argv[1], 'rb').read()); ch = int(sys.argv[2]); rate = 48000
n = len(a) // ch; seg = a[rate * ch: 4 * rate * ch]; m = len(seg) // ch
fr = []
for c in range(ch):
    x = seg[c::ch]; peak = max(abs(v) for v in x)
    fr.append('-' if peak < 1e-4 else str(round(sum(1 for i in range(1, m) if (x[i-1] < 0) != (x[i] < 0)) / 2 / (m / rate), -1)))
print(n, ' '.join(fr))
EOF
cat > "$W/tone.py" <<'EOF'
# level (dB) at given frequencies summed over the front channels (FL FR FC) of a 6-ch f32le dump
import sys, math
from array import array
a = array('f'); a.frombytes(open(sys.argv[1], 'rb').read()); ch = 6; rate = 48000
seg = a[2 * rate * ch: 4 * rate * ch]; m = len(seg) // ch
out = []
for f in map(float, sys.argv[2:]):
    w = 2 * math.pi * f / rate; e = 0.0
    for c in (0, 1, 2):
        x = seg[c::ch]
        re = math.fsum(x[i] * math.cos(w * i) for i in range(m)); im = math.fsum(x[i] * math.sin(w * i) for i in range(m))
        e += (re * re + im * im) / (m * m)
    out.append('%.2f' % (10 * math.log10(e) if e > 0 else -150))
print(' '.join(out))
EOF

echo "multichannel PCM (--pcm: no encoding, the device's layout)"
run "$W/centre.flac" "$W/pc.raw" --pcm && {
    r=$("$PY" -I "$W/levels.py" "$W/pc.raw" centre)
    case "$r" in ok*) pass "pcm upmix centred: ${r#ok }";; *) fail "pcm upmix centred: ${r#BAD }";; esac
}
run "$W/left.flac" "$W/pl.raw" --pcm && {
    r=$("$PY" -I "$W/levels.py" "$W/pl.raw" left)
    case "$r" in ok*) pass "pcm upmix hard left: ${r#ok }";; *) fail "pcm upmix hard left: ${r#BAD }";; esac
}
run "$W/anti.flac" "$W/pa.raw" --pcm && {
    r=$("$PY" -I "$W/levels.py" "$W/pa.raw" anti)
    case "$r" in ok*) pass "pcm upmix ambience: ${r#ok }";; *) fail "pcm upmix ambience: ${r#BAD }";; esac
}
run "$W/six.flac" "$W/p6.raw" --pcm && {
    r=$("$PY" -I "$W/rawfreqs.py" "$W/p6.raw" 6)
    [ "${r#* }" = "300.0 500.0 700.0 60.0 1100.0 1300.0" ] && pass "pcm 5.1 input: channels in place (${r#* })" || fail "pcm 5.1 input: '$r'"
    "$PY" -c "import sys; sys.exit(0 if abs(int(sys.argv[1]) - 288000) <= 1536 else 1)" "${r%% *}" \
        && pass "pcm 5.1 input: ${r%% *} frames (6 s at 48 kHz)" || fail "pcm 5.1 input: ${r%% *} frames, want ~288000"
}
gen "0.25*sin(2*PI*440*t)|0.25*sin(2*PI*660*t)" lr 48000
run "$W/lr.flac" "$W/p2.raw" --pcm --no-upmix && {
    r=$("$PY" -I "$W/rawfreqs.py" "$W/p2.raw" 2)
    [ "${r#* }" = "440.0 660.0" ] && pass "pcm upmix off: stereo, L/R in place (${r#* })" || fail "pcm upmix off: '$r'"
}

echo "loudness: ISO 226 compensation (front channels, PCM so no codec in the way)"
# listening 50 dB, reference 83 (the manual's table: +15.0 at 31.5 Hz, +8.9 at 125 Hz, 0 at 1 kHz, -1.3 at 4 kHz, +2.3 at 10 kHz)
LF="31.5 125 1000 4000 10000"
LT="0.05*sin(2*PI*31.5*t)+0.05*sin(2*PI*125*t)+0.05*sin(2*PI*1000*t)+0.05*sin(2*PI*4000*t)+0.05*sin(2*PI*10000*t)"
gen "$LT|$LT" tones 48000
run "$W/tones.flac" "$W/t0.raw" --pcm --upmix-set lfe=-40 && t0=$("$PY" -I "$W/tone.py" "$W/t0.raw" $LF)
run "$W/tones.flac" "$W/tt.raw" --pcm --upmix-set lfe=-40 --loudness listen=50,ref=83 && tt=$("$PY" -I "$W/tone.py" "$W/tt.raw" $LF)
run "$W/tones.flac" "$W/th.raw" --pcm --upmix-set lfe=-40 --loudness listen=50,ref=83,keep=0 && th=$("$PY" -I "$W/tone.py" "$W/th.raw" $LF)
run "$W/tones.flac" "$W/ts.raw" --pcm --upmix-set lfe=-40 --loudness listen=50,ref=83,strength=50 && ts=$("$PY" -I "$W/tone.py" "$W/ts.raw" $LF)
run "$W/tones.flac" "$W/tl.raw" --pcm --upmix-set lfe=-40 --loudness listen=50,ref=83,limit=6 && tl=$("$PY" -I "$W/tone.py" "$W/tl.raw" $LF)
loudcheck() { # name "levels" lo,hi per frequency (dB change from no loudness)
    local r; r=$("$PY" -c '
import sys
b = [float(v) for v in sys.argv[1].split()]; x = [float(v) for v in sys.argv[2].split()]
d = [xi - bi for xi, bi in zip(x, b)]
ok = all(lo <= di <= hi for di, (lo, hi) in zip(d, [tuple(map(float, r.split(","))) for r in sys.argv[3:]]))
print(("ok " if ok else "BAD ") + "31.5 Hz %+.1f, 125 Hz %+.1f, 1 kHz %+.1f, 4 kHz %+.1f, 10 kHz %+.1f dB" % tuple(d))' "$t0" "$2" $3)
    case "$r" in ok*) pass "$1: ${r#ok }";; *) fail "$1: ${r#BAD }";; esac
}
[ -n "${t0:-}" ] && {
    [ -n "${tt:-}" ] && loudcheck "listening 50 dB (the manual's table)" "$tt" "14.2,15.8 8.2,9.6 -0.5,0.5 -1.9,-0.7 1.6,3.0"
    [ -n "${th:-}" ] && loudcheck "listening 50 dB, keep level off (headroom: everything down by the largest boost)" "$th" "-1.0,0.5 -7.0,-5.4 -15.8,-14.2 -17.2,-15.9 -13.6,-12.2"
    [ -n "${ts:-}" ] && loudcheck "strength 50%: half the correction" "$ts" "6.7,8.3 3.7,5.1 -0.5,0.5 -1.2,-0.1 0.6,1.7"
    [ -n "${tl:-}" ] && loudcheck "max boost/cut 6 dB" "$tl" "5.2,6.8 5.2,6.8 -0.5,0.5 -1.9,-0.7 1.6,3.0"
}
# between the 29 table frequencies too: the fit follows the standard's curve there (a cascade fitted
# at the band centres only, Q 4.32, dipped up to 2.8 dB between them; this caught that)
BF="35.5 56 89 141 2250 4470"
BT="0.04*sin(2*PI*35.5*t)+0.04*sin(2*PI*56*t)+0.04*sin(2*PI*89*t)+0.04*sin(2*PI*141*t)+0.04*sin(2*PI*2250*t)+0.04*sin(2*PI*4470*t)"
gen "$BT|$BT" between 48000
run "$W/between.flac" "$W/b0.raw" --pcm --upmix-set lfe=-40 && b0=$("$PY" -I "$W/tone.py" "$W/b0.raw" $BF)
run "$W/between.flac" "$W/bl.raw" --pcm --upmix-set lfe=-40 --loudness listen=50,ref=83 && bl=$("$PY" -I "$W/tone.py" "$W/bl.raw" $BF)
[ -n "${b0:-}" ] && [ -n "${bl:-}" ] && {
    r=$("$PY" -c '
import sys
b = [float(v) for v in sys.argv[1].split()]; x = [float(v) for v in sys.argv[2].split()]
want = [14.74, 12.96, 10.68, 8.26, -1.06, -1.18]   # the standard, interpolated (dB over log f)
d = [xi - bi for xi, bi in zip(x, b)]
worst = max(abs(di - w) for di, w in zip(d, want))
print(("ok " if worst <= 0.6 else "BAD ") + ", ".join("%s Hz %+.1f" % (f, di) for f, di in zip(sys.argv[3].split(), d)) + " (worst %.2f dB off the curve)" % worst)' "$b0" "$bl" "$BF")
    case "$r" in ok*) pass "between the bands, listening 50 dB: ${r#ok }";; *) fail "between the bands: ${r#BAD }";; esac
}

echo "loudness without the upmix: native 5.1 and plain stereo (PCM), and encoded"
cat > "$W/tonen.py" <<'EOF'
# level (dB) at given frequencies summed over some channels of an f32le dump, seconds 2..4
import sys, math
from array import array
a = array('f'); a.frombytes(open(sys.argv[1], 'rb').read()); ch = int(sys.argv[2]); rate = 48000
chans = [int(c) for c in sys.argv[3].split(',')]
seg = a[2 * rate * ch: 4 * rate * ch]; m = len(seg) // ch
out = []
for f in map(float, sys.argv[4:]):
    w = 2 * math.pi * f / rate; e = 0.0
    for c in chans:
        x = seg[c::ch]
        re = math.fsum(x[i] * math.cos(w * i) for i in range(m)); im = math.fsum(x[i] * math.sin(w * i) for i in range(m))
        e += (re * re + im * im) / (m * m)
    out.append('%.2f' % (10 * math.log10(e) if e > 0 else -150))
print(' '.join(out))
EOF
ff -f lavfi -i "aevalsrc=$LT|$LT|$LT|$LT|$LT|$LT:s=48000:d=6:c=5.1(side)" -t 6 -c:a flac "$W/tn6.flac"
loud_set() { # label source args channel-count channels
    local base l
    run "$2" "$W/q0.raw" $3 && base=$("$PY" -I "$W/tonen.py" "$W/q0.raw" $4 $5 $LF) || return
    run "$2" "$W/ql.raw" $3 --loudness listen=50,ref=83 && l=$("$PY" -I "$W/tonen.py" "$W/ql.raw" $4 $5 $LF)
    t0=$base
    [ -n "${l:-}" ] && loudcheck "$1 listening 50 dB" "$l" "14.2,15.8 8.2,9.6 -0.5,0.5 -1.9,-0.7 1.6,3.0"
}
loud_set "native 5.1" "$W/tn6.flac" "--pcm" 6 0,1,2,4,5
loud_set "stereo, upmix off" "$W/tones.flac" "--pcm --no-upmix" 2 0,1
# off, or listening = reference (nothing to correct): bit-identical; on: no samples lost or added, channels in place
run "$W/six.flac" "$W/f0.raw" --pcm && run "$W/six.flac" "$W/f1.raw" --pcm --loudness on=0,listen=40 && {
    cmp -s "$W/f0.raw" "$W/f1.raw" && pass "loudness off: bit-identical" || fail "loudness off: output differs"
}
run "$W/six.flac" "$W/f3.raw" --pcm --loudness listen=83,ref=83 && {
    cmp -s "$W/f0.raw" "$W/f3.raw" && pass "listening = reference: bit-identical (nothing to correct)" || fail "listening = reference: output differs"
}
run "$W/six.flac" "$W/f2.raw" --pcm --loudness listen=45 && {
    [ "$(wc -c < "$W/f2.raw")" = "$(wc -c < "$W/f0.raw")" ] && pass "loudness: no samples lost or added ($(wc -c < "$W/f2.raw") bytes)" \
        || fail "loudness: $(wc -c < "$W/f2.raw") bytes, want $(wc -c < "$W/f0.raw")"
    r=$("$PY" -I "$W/rawfreqs.py" "$W/f2.raw" 6)
    [ "${r#* }" = "300.0 500.0 700.0 60.0 1100.0 1300.0" ] && pass "loudness 5.1: channels in place (${r#* })" || fail "loudness 5.1: '$r'"
}
# keep level: a loud bass tone that the boost would push past full scale goes through the limiter:
# never above -1 dBFS (0.891), and a level change rather than clipping (the old tanh soft clip put
# the 3rd harmonic at -10 dB here). Tone bursts: the onset is caught too, and the gain comes back.
ff -f lavfi -i "aevalsrc=0.9*sin(2*PI*40*t)|0.9*sin(2*PI*40*t):s=48000:d=6" -t 6 -c:a flac "$W/lb.flac"
ff -f lavfi -i "aevalsrc=if(lt(mod(t\,2)\,1)\,0.9\,0.02)*sin(2*PI*40*t)|if(lt(mod(t\,2)\,1)\,0.9\,0.02)*sin(2*PI*40*t):s=48000:d=6" -t 6 -c:a flac "$W/lc.flac"
run "$W/lb.flac" "$W/lb.raw" --pcm --no-upmix --loudness listen=30,ref=83 && run "$W/lc.flac" "$W/lc.raw" --pcm --no-upmix --loudness listen=30,ref=83 && {
    r=$("$PY" -I -c "
import sys, math
from array import array
def ld(p):
    a = array('f'); a.frombytes(open(p, 'rb').read()); return a[0::2]
x = ld(sys.argv[1]); y = ld(sys.argv[2])
pk = max(abs(v) for v in x); pk2 = max(abs(v) for v in y)
seg = x[96000:144000]; m = len(seg)
def lev(f):
    w = 2 * math.pi * f / 48000
    re = math.fsum(seg[i] * math.cos(w * i) for i in range(m)); im = math.fsum(seg[i] * math.sin(w * i) for i in range(m))
    return 10 * math.log10((re * re + im * im) / (m * m) + 1e-30)
h = max(lev(80), lev(120), lev(200)) - lev(40)
# quiet part of the bursts, one second after a loud one ended: back to the full +15 dB boost
q = max(abs(v) for v in y[int(1.6 * 48000):int(1.9 * 48000)])
ok = pk <= 0.892 and pk > 0.85 and pk2 <= 0.892 and h < -45 and q > 0.02 * 4.5
print(('ok ' if ok else 'BAD ') + 'peak %.4f, bursts %.4f, harmonics %.1f dB, quiet part after a burst %.3f (0.02 in)' % (pk, pk2, h, q))" "$W/lb.raw" "$W/lc.raw")
    case "$r" in ok*) pass "keep level: limited, ${r#ok }";; *) fail "keep level: ${r#BAD }";; esac
}
SIX="$W/six.flac"; SIXARGS="--pcm"; STARGS="--pcm --no-upmix"
echo "From the ISO 226 Loudness APO: treble above 12.5 kHz, follow volume, Vinyl feel"
# level (dB) at the given frequencies, one channel of an n-channel f32 dump, seconds 2..4
cat > "$W/lev.py" <<'PYX'
import sys, math
from array import array
a = array('f'); a.frombytes(open(sys.argv[1], 'rb').read()); ch = int(sys.argv[2]); c = int(sys.argv[3]); rate = 48000
x = a[c::ch][2 * rate:4 * rate]; m = len(x)
out = []
for f in map(float, sys.argv[4:]):
    w = 2 * math.pi * f / rate
    re = math.fsum(x[i] * math.cos(w * i) for i in range(m)); im = math.fsum(x[i] * math.sin(w * i) for i in range(m))
    out.append('%.2f' % (10 * math.log10((re * re + im * im) / (m * m) + 1e-30)))
print(' '.join(out))
PYX
# dB change per frequency against a base, each within lo,hi
within() { # name base levels lo,hi ...
    local r; r=$("$PY" -I -c '
import sys
b = [float(v) for v in sys.argv[1].split()]; x = [float(v) for v in sys.argv[2].split()]
d = [xi - bi for xi, bi in zip(x, b)]
rng = [tuple(map(float, r.split(","))) for r in sys.argv[3:]]
ok = all(lo <= di <= hi for di, (lo, hi) in zip(d, rng))
print(("ok " if ok else "BAD ") + ", ".join("%+.2f" % v for v in d))' "$2" "$3" "${@:4}")
    case "$r" in ok*) pass "$1: ${r#ok } dB";; *) fail "$1: ${r#BAD } dB";; esac
}
TF="10000 12500 16000 19000"
ff -f lavfi -i "aevalsrc=0.05*sin(2*PI*10000*t)+0.05*sin(2*PI*12500*t)+0.05*sin(2*PI*16000*t)+0.05*sin(2*PI*19000*t):s=48000:d=6:c=stereo" -t 6 -c:a flac "$W/tt.flac"
run "$W/tt.flac" "$W/tt0.raw" $STARGS && t0=$("$PY" -I "$W/lev.py" "$W/tt0.raw" 2 0 $TF)
for m in 0 1 2; do
    run "$W/tt.flac" "$W/tt$m.raw" $STARGS --loudness listen=50,ref=83,keep=1,treble=$m && eval "t$((m + 1))=\$(\"\$PY\" -I \"\$W/lev.py\" \"\$W/tt$m.raw\" 2 0 \$TF)"
done
# listening 50 / reference 83: 10 kHz +2.4, 12.5 kHz +5.3; above: fade ~+0.9 at 16 kHz, hold ~+5.2 flat, slope +8.5 at 16 kHz, ~+10.7 at 19 kHz
[ -n "${t0:-}" ] && {
    within "treble above 12.5 kHz, fade to flat" "$t0" "$t1" 1.9,2.9 4.8,5.8 0.2,1.6 -0.3,0.6
    within "treble above 12.5 kHz, hold (no dip)" "$t0" "$t2" 1.9,2.9 4.8,5.8 4.7,5.7 4.7,5.8
    within "treble above 12.5 kHz, continue the slope (capped)" "$t0" "$t3" 1.9,2.9 4.8,5.8 7.9,9.1 9.9,11.5
}
# follow volume: listening 70 at full volume, the volume at -20 dB = listening 50, exactly; and it's ignored when off
run "$W/tt.flac" "$W/fv1.raw" $STARGS --loudness listen=50,ref=83 && run "$W/tt.flac" "$W/fv2.raw" $STARGS --loudness listen=70,ref=83,follow=1,vol=-20 \
  && run "$W/tt.flac" "$W/fv3.raw" $STARGS --loudness listen=50,ref=83,follow=0,vol=-20 && {
    cmp -s "$W/fv1.raw" "$W/fv2.raw" && pass "follow volume: listening 70 at -20 dB is listening 50 (bit-identical)" || fail "follow volume: output differs from listening 50"
    cmp -s "$W/fv1.raw" "$W/fv3.raw" && pass "follow volume off: the volume is ignored" || fail "follow volume off: the volume changed the output"
}
# vinyl tone: +1 dB at 200 Hz per 100 %, the top-end cut -2.5 dB only at 300 % (-0.8 at 100 %), mids untouched at 1 kHz
VF="200 1000 15000"
ff -f lavfi -i "aevalsrc=0.1*sin(2*PI*200*t)+0.1*sin(2*PI*1000*t)+0.1*sin(2*PI*15000*t):s=48000:d=6:c=stereo" -t 6 -c:a flac "$W/vt.flac"
run "$W/vt.flac" "$W/vt0.raw" $STARGS && v0=$("$PY" -I "$W/lev.py" "$W/vt0.raw" 2 0 $VF)
run "$W/vt.flac" "$W/vt1.raw" $STARGS --loudness on=0,vinyl=1,vamount=100,vmono=0,vwarmth=0 && v1=$("$PY" -I "$W/lev.py" "$W/vt1.raw" 2 0 $VF)
run "$W/vt.flac" "$W/vt3.raw" $STARGS --loudness on=0,vinyl=1,vamount=300,vmono=0,vwarmth=0 && v3=$("$PY" -I "$W/lev.py" "$W/vt3.raw" 2 0 $VF)
[ -n "${v0:-}" ] && {
    [ -n "${v1:-}" ] && within "vinyl amount 100 %: 200 Hz, 1 kHz, 15 kHz" "$v0" "$v1" 0.75,1.25 -0.25,0.15 -1.0,-0.55
    [ -n "${v3:-}" ] && within "vinyl amount 300 %: 200 Hz, 1 kHz, 15 kHz" "$v0" "$v3" 2.7,3.3 -0.6,0.3 -2.6,-2.0
}
# mono bass: a pure side signal at 60 Hz (L = -R) goes, a mono one (L = R) stays
ff -f lavfi -i "aevalsrc=0.3*sin(2*PI*60*t)|-0.3*sin(2*PI*60*t):s=48000:d=6" -t 6 -c:a flac "$W/vs.flac"
ff -f lavfi -i "aevalsrc=0.3*sin(2*PI*60*t)|0.3*sin(2*PI*60*t):s=48000:d=6" -t 6 -c:a flac "$W/vm.flac"
run "$W/vs.flac" "$W/vs0.raw" $STARGS && run "$W/vs.flac" "$W/vs1.raw" $STARGS --loudness on=0,vinyl=1,vmono=150,vwarmth=0 \
  && run "$W/vm.flac" "$W/vm0.raw" $STARGS && run "$W/vm.flac" "$W/vm1.raw" $STARGS --loudness on=0,vinyl=1,vmono=150,vwarmth=0 && {
    within "vinyl mono bass below 150 Hz: side at 60 Hz (removed), mono at 60 Hz (kept)" \
        "$("$PY" -I "$W/lev.py" "$W/vs0.raw" 2 0 60) $("$PY" -I "$W/lev.py" "$W/vm0.raw" 2 0 60)" \
        "$("$PY" -I "$W/lev.py" "$W/vs1.raw" 2 0 60) $("$PY" -I "$W/lev.py" "$W/vm1.raw" 2 0 60)" -99,-20 -0.6,0.7
}
# warmth 100 %: 2nd harmonic of a loud tone at about -27 dB
ff -f lavfi -i "aevalsrc=0.9*sin(2*PI*1000*t):s=48000:d=6:c=stereo" -t 6 -c:a flac "$W/vw.flac"
run "$W/vw.flac" "$W/vw.raw" $STARGS --loudness on=0,vinyl=1,vamount=0,vmono=0,vwarmth=100 && {
    r=$("$PY" -I "$W/lev.py" "$W/vw.raw" 2 0 1000 2000)
    within "vinyl warmth 100 %: 2nd harmonic against the tone" "${r% *}" "${r#* }" -29,-25
}
# surface noise: none on silence (bit-exact zeros), about -52 dBFS on a whisper of a tone, different in each channel
ff -f lavfi -i "anullsrc=r=48000:cl=stereo" -t 6 -c:a flac "$W/vz.flac"
ff -f lavfi -i "aevalsrc=0.001*sin(2*PI*1000*t):s=48000:d=6:c=stereo" -t 6 -c:a flac "$W/vq.flac"
run "$W/vz.flac" "$W/vz.raw" $STARGS --loudness on=0,vinyl=1,vnoise=100 && run "$W/vq.flac" "$W/vq.raw" $STARGS --loudness on=0,vinyl=1,vamount=0,vmono=0,vwarmth=0,vnoise=100 && {
    r=$("$PY" -I -c "
import sys, math
from array import array
z = array('f'); z.frombytes(open(sys.argv[1], 'rb').read())
q = array('f'); q.frombytes(open(sys.argv[2], 'rb').read())
L = q[0::2][48000:]; R = q[1::2][48000:]
rms = 10 * math.log10(sum(v * v for v in L) / len(L))
diff = sum(abs(a - b) for a, b in zip(L, R)) / len(L)
ok = max(abs(v) for v in z) == 0 and -58 <= rms <= -46 and diff > 1e-4
print(('ok ' if ok else 'BAD ') + 'silence peak %g, whisper + noise %.1f dBFS RMS (the tone alone -63), L/R differ by %.1e' % (max(abs(v) for v in z), rms, diff))" "$W/vz.raw" "$W/vq.raw")
    case "$r" in ok*) pass "vinyl surface noise: ${r#ok }";; *) fail "vinyl surface noise: ${r#BAD }";; esac
}
# wow and flutter: a 1 kHz tone wanders by about 0.28 %, nothing lost or added
ff -f lavfi -i "aevalsrc=0.5*sin(2*PI*1000*t):s=48000:d=8:c=stereo" -t 8 -c:a flac "$W/vf.flac"
run "$W/vf.flac" "$W/vf0.raw" $STARGS && run "$W/vf.flac" "$W/vf.raw" $STARGS --loudness on=0,vinyl=1,vamount=0,vmono=0,vwarmth=0,vwow=100 && {
    r=$("$PY" -I -c "
import sys
from array import array
a = array('f'); a.frombytes(open(sys.argv[1], 'rb').read()); x = a[0::2]
zs = [i - x[i] / (x[i] - x[i - 1]) for i in range(48000, len(x)) if x[i - 1] < 0 <= x[i]]
fr = [48000 / (b - a) for a, b in zip(zs, zs[1:])]
dev = 100 * max(max(fr) - 1000, 1000 - min(fr)) / 1000
n0 = len(open(sys.argv[2], 'rb').read()); n1 = len(open(sys.argv[1], 'rb').read())
ok = 0.18 <= dev <= 0.4 and n0 == n1
print(('ok ' if ok else 'BAD ') + '%.1f - %.1f Hz (%.2f %% peak), %d bytes (want %d)' % (min(fr), max(fr), dev, n1, n0))" "$W/vf.raw" "$W/vf0.raw")
    case "$r" in ok*) pass "vinyl wow and flutter: ${r#ok }";; *) fail "vinyl wow and flutter: ${r#BAD }";; esac
}
# 5.1: the LFE is left alone (no wow), the other channels are changed
run "$SIX" "$W/v6a.raw" $SIXARGS --loudness on=0 && run "$SIX" "$W/v6b.raw" $SIXARGS --loudness on=0,vinyl=1,vamount=300,vwarmth=100 && {
    r=$("$PY" -I -c "
import sys
from array import array
a = array('f'); a.frombytes(open(sys.argv[1], 'rb').read()); b = array('f'); b.frombytes(open(sys.argv[2], 'rb').read())
same = [a[c::6] == b[c::6] for c in range(6)]
print(('ok ' if same == [False, False, False, True, False, False] else 'BAD ') + 'unchanged channels: %s' % [c for c in range(6) if same[c]])" "$W/v6a.raw" "$W/v6b.raw")
    case "$r" in ok*) pass "vinyl 5.1: LFE untouched, ${r#ok }";; *) fail "vinyl 5.1: ${r#BAD }";; esac
}
# encoded: 5.1 AC3 (planar float) and DTS (packed s32), and stereo AC3 with the upmix off
run "$W/six.flac" "$W/e1.spdif" --loudness listen=45 && stream "loudness 5.1 ac3" "$W/e1.spdif" ac3 "5.1(side)" 6144
run "$W/six.flac" "$W/e2.spdif" --dts --loudness listen=45 && stream "loudness 5.1 dts" "$W/e2.spdif" dts "5.1(side)" 2048
run "$W/centre.flac" "$W/e3.spdif" --no-upmix --loudness listen=45 && stream "loudness stereo ac3" "$W/e3.spdif" ac3 stereo 6144
# switched on and off while it runs (real-time input): no click, nothing lost
ff -f lavfi -i "aevalsrc=0.25*sin(2*PI*1000*t)|0.25*sin(2*PI*1000*t):s=48000:d=6" -t 6 -c:a flac "$W/tg.flac"
run "$W/tg.flac" "$W/tg.raw" --realtime --pcm --no-upmix --loudness listen=20,ref=83 --loud-toggle-ms 150 && {
    r=$("$PY" -I -c "
import sys
from array import array
a = array('f'); a.frombytes(open(sys.argv[1], 'rb').read()); x = a[0::2]
step = max(abs(x[i] - x[i - 1]) for i in range(1000, len(x)))
print(('ok ' if abs(len(x) - 288000) <= 1536 and step < 0.05 else 'BAD ') + '%d frames, largest step %.4f (the sine alone: 0.033)' % (len(x), step))" "$W/tg.raw")
    n=$(grep -o '^loudness toggles: [0-9]*' "$W/log.txt" | grep -o '[0-9]*$')
    case "$r" in ok*) pass "loudness toggled live ${n}x: ${r#ok }";; *) fail "loudness toggled live: ${r#BAD }";; esac
}

echo "pre-gain (headroom): the input turned down before everything"
run "$W/vt.flac" "$W/pg0.raw" $STARGS --pregain 0 && cmp -s "$W/vt0.raw" "$W/pg0.raw" \
  && pass "pre-gain 0 dB: bit-identical to none" || fail "pre-gain 0 dB changed the output"
run "$W/vt.flac" "$W/pg6.raw" $STARGS --pregain -6 && [ -n "${v0:-}" ] \
  && within "pre-gain -6 dB, stereo PCM: 200 Hz, 1 kHz, 15 kHz" "$v0" "$("$PY" -I "$W/lev.py" "$W/pg6.raw" 2 0 $VF)" -6.05,-5.95 -6.05,-5.95 -6.05,-5.95
run "$W/vt.flac" "$W/pgu0.raw" $SIXARGS && run "$W/vt.flac" "$W/pgu6.raw" $SIXARGS --pregain -6 \
  && within "pre-gain -6 dB, upmixed to 5.1: front left 200 Hz, 1 kHz" "$("$PY" -I "$W/lev.py" "$W/pgu0.raw" 6 0 200 1000)" \
       "$("$PY" -I "$W/lev.py" "$W/pgu6.raw" 6 0 200 1000)" -6.1,-5.9 -6.1,-5.9
# a 40 Hz tone at -13 dBFS with a +15 dB loudness boost (keep level on): at 0 dB the limiter holds it down; with -6 and -12 dB
# of pre-gain the boost has room, so those two differ by exactly 6 dB (the limiter idle)
ff -f lavfi -i "aevalsrc=0.224*sin(2*PI*40*t):s=48000:d=6:c=stereo" -t 6 -c:a flac "$W/pl.flac"
for g in 0 6 12; do run "$W/pl.flac" "$W/pl$g.raw" $STARGS --loudness listen=40,ref=83,keep=1 --pregain -$g; done
[ -s "$W/pl12.raw" ] && {
    p0=$("$PY" -I "$W/lev.py" "$W/pl0.raw" 2 0 40); p6=$("$PY" -I "$W/lev.py" "$W/pl6.raw" 2 0 40); p12=$("$PY" -I "$W/lev.py" "$W/pl12.raw" 2 0 40)
    within "pre-gain on a boosted 40 Hz tone: -6 to -12 dB exactly -6 (limiter idle)" "$p6" "$p12" -6.05,-5.95
    within "pre-gain on a boosted 40 Hz tone: 0 to -6 dB less than 6 (the limiter was working at 0)" "$p0" "$p6" -5.9,-0.5
}
echo "Mono to surround (as Surround Player's)"
ff -f lavfi -i "anoisesrc=c=pink:a=0.3:d=8,volume='0.3+0.7*gt(sin(2*PI*1.3*t),0)':eval=frame" -ac 1 -t 8 -c:a flac "$W/ms_mono.flac"
ff -f lavfi -i "anoisesrc=c=pink:a=0.3:d=8:seed=1" -f lavfi -i "anoisesrc=c=pink:a=0.3:d=8:seed=2" -filter_complex "[0][1]amerge=inputs=2" -t 8 -c:a flac "$W/ms_st.flac"
cat > "$W/mslev.py" <<'EOF2'
import sys, math
from array import array
a = array('f'); a.frombytes(open(sys.argv[1], 'rb').read()); ch = 6; r = 48000
seg = a[3 * r * ch: 7 * r * ch]
db = []
for c in range(ch):
    x = seg[c::ch]; e = math.fsum(v * v for v in x) / max(1, len(x)); db.append(10 * math.log10(e) if e > 1e-15 else -150.0)
lo, hi = (float(v) for v in sys.argv[2].split(','))
d = db[0] - max(db[4], db[5])
print(('ok ' if lo <= d <= hi else 'BAD ') + 'surrounds %.1f dB under the fronts' % d)
EOF2
ms() { local r; r=$("$PY" -I "$W/mslev.py" "$2" "$3"); case "$r" in ok*) pass "$1: ${r#ok }";; *) fail "$1: ${r#BAD }";; esac; }
run "$W/ms_mono.flac" "$W/ms0.raw" --pcm && ms "mono, off: silent surrounds" "$W/ms0.raw" 60,200
run "$W/ms_mono.flac" "$W/ms1.raw" --pcm --mono 1,50,0 && ms "mono, auto 50%: a room in the surrounds" "$W/ms1.raw" 9,16
run "$W/ms_mono.flac" "$W/ms2.raw" --pcm --mono 1,50,1 && ms "mono, auto 50% small room" "$W/ms2.raw" 9,18
run "$W/ms_st.flac" "$W/ms3.raw" --pcm && run "$W/ms_st.flac" "$W/ms4.raw" --pcm --mono 1,100,0 && {
    cmp -s "$W/ms3.raw" "$W/ms4.raw" && pass "stereo, auto: left exactly as it was" || fail "stereo, auto: changed"
}

echo "Headphones (SB_CODEC_HEADPHONES, the Headphone Virtualiser's engine)"
cat > "$W/hpclick.py" <<'EOF2'
import sys
from array import array
a = array('f'); a.frombytes(open(sys.argv[1], 'rb').read())
def first(c):
    x = a[c::2]; pk = max(abs(v) for v in x)
    for i, v in enumerate(x):
        if abs(v) > 0.3 * pk: return i, pk
(il, pl), (ir, pr) = first(0), first(1)
rule, base = sys.argv[2], int(sys.argv[3])
ok = {'left': il < ir and pl > pr * 1.3, 'right': ir < il and pr > pl * 1.3,
      'centre': abs(il - ir) <= 1 and abs(pl - pr) < 0.05 * pl}[rule] and min(il, ir) - base in range(0, 40)
print(('ok ' if ok else 'BAD ') + 'left ear at +%d (%.3f), right ear at +%d (%.3f)' % (il - base, pl, ir - base, pr))
EOF2
hpc() { local r; r=$("$PY" -I "$W/hpclick.py" "$2" "$3" "$4"); case "$r" in ok*) pass "$1: ${r#ok }";; *) fail "$1: ${r#BAD }";; esac; }
for c in FL SR FC; do
    e=""; for k in FL FR FC LFE SL SR; do if [ "$k" = "$c" ]; then e="$e|if(eq(n,48000),0.8,0)"; else e="$e|0"; fi; done
    ff -f lavfi -i "aevalsrc='${e#|}':c=5.1(side):s=48000:d=3" -t 3 -c:a flac "$W/hp_$c.flac"
done
"$PY" -I - "$W/brir14.wav" <<'EOF2'
import sys, struct, random, math
fs = 48000; n = int(0.3 * fs); ch = 14; random.seed(3)
ipsi = {0, 2, 4, 6, 7, 9, 11, 13}   # HeSuVi order: FL-L FL-R SL-L SL-R BL-L BL-R FC-L FR-R FR-L SR-R SR-L BR-R BR-L FC-R
data = [[0.0] * n for _ in range(ch)]
for c in range(ch):
    dl, g = (int(0.0002 * fs), 0.9) if c in ipsi else (int(0.0006 * fs), 0.45)
    if c in (6, 13): dl, g = int(0.0003 * fs), 0.7
    data[c][dl] = g
    for i in range(int(0.002 * fs), n): data[c][i] += random.gauss(0, 1) * 0.02 * math.exp(-i / (0.06 * fs))
with open(sys.argv[1], 'wb') as f:
    nb = n * ch * 4
    f.write(b'RIFF' + struct.pack('<I', 36 + nb) + b'WAVEfmt ' + struct.pack('<IHHIIHH', 16, 3, ch, fs, fs * ch * 4, ch * 4, 32) + b'data' + struct.pack('<I', nb))
    f.write(b''.join(struct.pack('<' + 'f' * ch, *[data[c][i] for c in range(ch)]) for i in range(n)))
EOF2
run "$W/hp_FL.flac" "$W/hp1.raw" --no-upmix --headphones 0 && {
    hpc "headphones, modelled: front left at the left ear" "$W/hp1.raw" left 48000
    grep -q "^output: Headphones: binaural from 5.1(side) 48 kHz" "$W/log.txt" && pass "headphones: output described" || fail "headphones: $(grep '^output' "$W/log.txt")"
}
run "$W/hp_SR.flac" "$W/hp2.raw" --headphones 0 && hpc "headphones, modelled: surround right at the right ear" "$W/hp2.raw" right 48000
run "$W/hp_FC.flac" "$W/hp3.raw" --headphones 0 && hpc "headphones, modelled: centre at both ears" "$W/hp3.raw" centre 48000
run "$W/hp_SR.flac" "$W/hp4.raw" --headphones 1 --brir "$W/brir14.wav" && {
    grep -q "^brir: loaded" "$W/log.txt" && pass "BRIR set loaded" || fail "BRIR: $(grep '^brir' "$W/log.txt")"
    hpc "headphones, BRIR: surround right, after one 1024-sample block" "$W/hp4.raw" right 49024
}
run "$W/hp_FL.flac" "$W/hp5.raw" --no-upmix --headphones 1 --brir "$W/brir14.wav" && hpc "headphones, BRIR: front left" "$W/hp5.raw" left 49024
ff -f lavfi -i "aevalsrc=0|0|0:s=48000:d=1" -t 1 -c:a pcm_f32le "$W/brir3.wav"
run "$W/hp_SR.flac" "$W/hp6.raw" --headphones 1 --brir "$W/brir3.wav" && {
    grep -q "^brir: .*3 channels" "$W/log.txt" && pass "a 3-channel file is refused as a BRIR set" || fail "bad BRIR: $(grep '^brir' "$W/log.txt")"
    hpc "refused BRIR: the modelled room instead" "$W/hp6.raw" right 48000
}
run "$W/hp_FC.flac" "$W/hp8.raw" --headphones 1 --brir "$W/brir14.wav" --hp-bypass && {
    "$PY" -I - "$W/hp8.raw" <<'EOF2' && pass "virtual surround off: the centre at -3 dB in both channels, no delay" || fail "virtual surround off: not a plain downmix"
import sys
from array import array
a = array('f'); a.frombytes(open(sys.argv[1], 'rb').read())
L, R = a[0::2], a[1::2]
pl = max(range(len(L)), key=lambda i: abs(L[i])); pr = max(range(len(R)), key=lambda i: abs(R[i]))
ok = pl == pr == 48000 and abs(abs(L[pl]) - 0.8 * 0.7071) < 0.02 and abs(abs(R[pr]) - 0.8 * 0.7071) < 0.02
print(pl, pr, L[pl], R[pr]); sys.exit(0 if ok else 1)
EOF2
}
echo "Virtual surround speakers (the binaural mix with crosstalk cancellation, pc_xtc.c, Surround Player's)"
# tones on one channel of a 5.1 file; the dumps are checked in a simulated listener with the head model the canceller assumes
spk_tone() {  # name channel
    local e=""; for k in FL FR FC LFE SL SR; do if [ "$k" = "$2" ]; then e="$e|0.2*sin(2*PI*700*t)+0.2*sin(2*PI*1500*t)+0.2*sin(2*PI*3000*t)"; else e="$e|0"; fi; done
    ff -f lavfi -i "aevalsrc='${e#|}':c=5.1(side):s=48000:d=4" -t 4 -c:a flac "$W/$1.flac"
}
spk_tone spk_sl SL; spk_tone spk_fc FC
cat > "$W/ears.py" <<'EOF2'
# The level difference between the ears for each tone: of the binaural mix itself (as headphones would play it, the
# first dump) and at the ears of a listener between two speakers at +-30 degrees (the other dumps), Brown & Duda head.
import sys, math, cmath
from array import array
fs, r, c = 48000, 0.0875, 343.0
def load(p):
    a = array('f'); a.frombytes(open(p, 'rb').read()); return a[0::2], a[1::2]
def ph(x, f):   # the tone's complex amplitude over seconds 1..3
    seg = x[fs:3 * fs]; w = 2 * math.pi * f / fs
    return sum(v * cmath.exp(-1j * w * i) for i, v in enumerate(seg)) * 2 / len(seg)
def shadow(theta, f):
    a = 1.05 + 0.95 * math.cos(theta / (150 * math.pi / 180) * math.pi); s = 2j * math.pi * f; w0 = c / r
    return (2 * w0 + a * s) / (2 * w0 + s)
def ears(Lp, Rp, f, half=math.radians(30)):
    I, C = shadow(math.pi / 2 - half, f), shadow(math.pi / 2 + half, f)
    d = cmath.exp(-2j * math.pi * f * (r / c) * (half + math.sin(half)))
    return I * Lp + C * d * Rp, I * Rp + C * d * Lp
fr = (700.0, 1500.0, 3000.0)
ild = lambda a, b: 20 * math.log10(abs(a) / abs(b))
L0, R0 = load(sys.argv[1]); out = []
want = [ild(ph(L0, f), ph(R0, f)) for f in fr]
for p in sys.argv[2:]:
    L, R = load(p); got = []
    for f in fr:
        el, er = ears(ph(L, f), ph(R, f), f); got.append(ild(el, er))
    out.append(got)
print(' '.join('%.1f' % v for v in want), '|', ' | '.join(' '.join('%.1f' % v for v in g) for g in out))
EOF2
run "$W/spk_sl.flac" "$W/spk0.raw" --no-upmix --speakers 60,0,0 && run "$W/spk_sl.flac" "$W/spk1.raw" --no-upmix --speakers 60,100,0 && \
run "$W/spk_sl.flac" "$W/spk2.raw" --no-upmix --speakers 60,60,0 && {
    grep -q "Virtual surround speakers: binaural with crosstalk cancellation from" "$W/log.txt" \
        && pass "speakers: output described" || fail "speakers: $(grep '^output' "$W/log.txt")"
    r=$("$PY" -I "$W/ears.py" "$W/spk0.raw" "$W/spk0.raw" "$W/spk1.raw" "$W/spk2.raw")
    "$PY" -I -c '
import sys
p = sys.argv[1].split("|"); want, off, full, mid = [[float(v) for v in s.split()] for s in p]
# at 100% the ears get the level difference the mix meant (within 2.5 dB) and much nearer than without cancellation
ok = all(abs(f - w) < 2.5 for f, w in zip(full, want)) and sum(abs(f - w) for f, w in zip(full, want)) < 0.5 * sum(abs(o - w) for o, w in zip(off, want))
sys.exit(0 if ok else 1)' "$r" && pass "speakers: a surround left tone reaches the ears as the binaural mix meant (dB at 700/1500/3000 Hz, meant | no cancellation | 100% | 60%: $r)" \
        || fail "speakers: ear level differences wrong ($r)"
    run "$W/spk_sl.flac" "$W/spk5.raw" --no-upmix --headphones 0,1,0 && cmp -s "$W/spk0.raw" "$W/spk5.raw" \
        && pass "speakers at 0%: bit-identical to the binaural mix" || fail "speakers at 0% differ from headphones"
    "$PY" -I - "$W/spk1.raw" <<'EOF3' && pass "speakers: stable, peaks held under -1 dBFS" || fail "speakers: unstable or clipping"
import sys
from array import array
a = array('f'); a.frombytes(open(sys.argv[1], 'rb').read())
sys.exit(0 if a and max(abs(v) for v in a) <= 0.892 and all(v == v for v in a) else 1)
EOF3
}
run "$W/spk_fc.flac" "$W/spk3.raw" --no-upmix --speakers 60,0,0 && run "$W/spk_fc.flac" "$W/spk4.raw" --no-upmix --speakers 60,100,0 && \
    "$PY" -I - "$W/spk3.raw" "$W/spk4.raw" <<'EOF3' && pass "speakers: a centre sound is left alone (same in both speakers, same level)" || fail "speakers: the centre was changed"
import sys, math
from array import array
def load(p):
    a = array('f'); a.frombytes(open(p, 'rb').read()); return a[0::2][48000:144000], a[1::2][48000:144000]
(l0, r0), (l1, r1) = load(sys.argv[1]), load(sys.argv[2])
rms = lambda x: math.sqrt(sum(v * v for v in x) / len(x))
sys.exit(0 if max(abs(a - b) for a, b in zip(l1, r1)) < 1e-6 and abs(20 * math.log10(rms(l1) / rms(l0))) < 0.3 else 1)
EOF3
run "$W/ms_st.flac" "$W/hp7.raw" --headphones 0 && {
    grep -q "^output: Headphones: binaural from 5.1(side) 48 kHz (upmixed from stereo)" "$W/log.txt" && pass "headphones: stereo upmixed to 5.1 first" || fail "headphones upmix: $(grep '^output' "$W/log.txt")"
    "$PY" -I -c "import os,sys; sys.exit(0 if os.path.getsize('$W/hp7.raw') >= 8*48000*2*4*0.95 else 1)" && pass "headphones: two channels out" || fail "headphones: dump size"
}

echo "Vocal enhancement"
VO="60 1000 3000 12000"
vl() { "$PY" -I "$W/lev.py" "$1" "$2" "$3" $VO; }
VT="(sin(2*PI*60*t)+sin(2*PI*1000*t)+sin(2*PI*3000*t)+sin(2*PI*12000*t))"
ff -f lavfi -i "aevalsrc=0.03*$VT:s=48000:d=6:c=mono" -af "pan=stereo|c0=c0|c1=c0" -t 6 -c:a flac "$W/ve_mid.flac"
ff -f lavfi -i "aevalsrc=0.03*$VT:s=48000:d=6:c=mono" -af "pan=stereo|c0=c0|c1=0*c0" -t 6 -c:a flac "$W/ve_left.flac"
# 5.1 film: voice in the centre, a quieter music bed in the fronts and rears
VB="0.02*sin(2*PI*1300*t)+0.02*sin(2*PI*2200*t)"
ff -f lavfi -i "aevalsrc=$VB|$VB|0.03*$VT|0.03*sin(2*PI*60*t)|$VB|$VB:s=48000:d=6:c=5.1(side)" -t 6 -c:a flac "$W/ve_51.flac"
# a 5.1 cable with stereo in it: sound in front left / right only
ff -f lavfi -i "aevalsrc=0.03*$VT:s=48000:d=6:c=mono" -af "pan=5.1(side)|FL=c0|FR=c0|FC=0*c0|LFE=0*c0|SL=0*c0|SR=0*c0" -t 6 -c:a flac "$W/ve_st51.flac"
run "$W/ve_mid.flac" "$W/ve0.raw" $STARGS && run "$W/ve_mid.flac" "$W/veo.raw" $STARGS --vocal 0 && { cmp -s "$W/ve0.raw" "$W/veo.raw" && pass "vocal 0%: bit-identical" || fail "vocal 0% changed the sound"; }
run "$W/ve_mid.flac" "$W/ve1.raw" $STARGS --vocal 100 && within "vocal 100%, voice in the middle (60 Hz, 1, 3, 12 kHz)" "$(vl "$W/ve0.raw" 2 0)" "$(vl "$W/ve1.raw" 2 0)" 0,1.5 7.5,10 6.5,9 0,3
run "$W/ve_mid.flac" "$W/ve5.raw" $STARGS --vocal 50 && within "vocal 50%: half the dB" "$(vl "$W/ve0.raw" 2 0)" "$(vl "$W/ve5.raw" 2 0)" 0,0.8 3.6,5 3,4.6 0,1.7
run "$W/ve_left.flac" "$W/vl0.raw" $STARGS && run "$W/ve_left.flac" "$W/vle.raw" $STARGS --vocal 100 \
  && within "vocal 100%, all on the left: stays as it is" "$(vl "$W/vl0.raw" 2 0)" "$(vl "$W/vle.raw" 2 0)" -0.1,0.1 -0.1,0.1 -0.1,0.1 -0.1,0.1
run "$W/ve_51.flac" "$W/v60.raw" $STARGS && run "$W/ve_51.flac" "$W/v61.raw" $STARGS --vocal 100 && {
    within "vocal 100%, 5.1: centre" "$(vl "$W/v60.raw" 6 2)" "$(vl "$W/v61.raw" 6 2)" -0.2,1.5 7.5,10 6.5,9 -0.2,3
    within "vocal 100%, 5.1: front left ducked under the voice" "$("$PY" -I "$W/lev.py" "$W/v60.raw" 6 0 1300 2200)" "$("$PY" -I "$W/lev.py" "$W/v61.raw" 6 0 1300 2200)" -14.5,-9 -14.5,-9
}
run "$W/ve_st51.flac" "$W/vf0.raw" $SIXARGS && run "$W/ve_st51.flac" "$W/vf1.raw" $SIXARGS --vocal 100 \
  && within "vocal 100%, stereo in a 5.1 cable, upmixed: the middle is lifted (centre)" "$(vl "$W/vf0.raw" 6 2)" "$(vl "$W/vf1.raw" 6 2)" -0.3,1.5 7.5,10 6.5,9 -0.3,3
run "$W/ve_mid.flac" "$W/vu0.raw" $SIXARGS && run "$W/ve_mid.flac" "$W/vu1.raw" $SIXARGS --vocal 100 \
  && within "vocal 100%, stereo upmixed to 5.1: centre" "$(vl "$W/vu0.raw" 6 2)" "$(vl "$W/vu1.raw" 6 2)" -0.3,1.5 7.5,10 6.5,9 -0.3,3
# 5.1 film sound, then 5 s of stereo in the same cable, then 5.1 again: both kinds lifted, and no jump where it changes over
ff -i "$W/ve_51.flac" -i "$W/ve_st51.flac" -filter_complex "[0:a]asplit[a][c];[a][1:a][c]concat=n=3:v=0:a=1" -c:a flac "$W/ve_sw.flac"
run "$W/ve_sw.flac" "$W/sw0.raw" $SIXARGS --vocal 0 && run "$W/ve_sw.flac" "$W/sw1.raw" $SIXARGS --vocal 100 && {
    r=$("$PY" -I -c '
import sys, math
from array import array
def rd(f):
    a = array("f"); a.frombytes(open(f, "rb").read()); return a
A, B = rd(sys.argv[1]), rd(sys.argv[2]); n = 48000
def seg(a, c, t0, t1): return a[c::6][int(t0 * n):int(t1 * n)]
def lev(x, f):
    w = 2 * math.pi * f / n
    return 10 * math.log10((sum(v * math.cos(w * i) for i, v in enumerate(x)) ** 2 + sum(v * math.sin(w * i) for i, v in enumerate(x)) ** 2) / len(x) ** 2 + 1e-30)
d = [lev(seg(B, c, t, t + 1), 3000) - lev(seg(A, c, t, t + 1), 3000) for c, t in ((2, 4), (2, 10.5), (2, 16))]
# how much the 3 kHz tone is lifted, in 10 ms steps across the change-over: it may only move slowly
e = []
for k in range(500):
    p = (2, 7 + k * 0.01, 7.01 + k * 0.01); a = lev(seg(A, *p), 3000); e += [lev(seg(B, *p), 3000) - a] if a > -60 else e[-1:]
j = max(abs(a - b) for a, b in zip(e, e[1:]))
ok = all(6.5 < v < 9 for v in d) and j < 1.5
print(("ok " if ok else "BAD ") + "%+.1f, %+.1f, %+.1f dB, biggest step %.2f dB per 10 ms" % (*d, j))' "$W/sw0.raw" "$W/sw1.raw")
    case "$r" in ok*) pass "vocal, 5.1 then stereo then 5.1 in one cable: ${r#ok }";; *) fail "vocal, 5.1 then stereo then 5.1: ${r#BAD }";; esac
}
run "$W/ve_mid.flac" "$W/ve2.raw" $STARGS --vocal 200 && within "vocal 200%: twice the dB" "$(vl "$W/ve0.raw" 2 0)" "$(vl "$W/ve2.raw" 2 0)" -2,3 15,20 13,18 -2,6
run "$W/ve_mid.flac" "$W/ve3.raw" $STARGS --vocal 300 && { cmp -s "$W/ve2.raw" "$W/ve3.raw" && pass "vocal 300% held to 200%" || fail "vocal 300% isn't held to 200%"; }
run "$W/ve_51.flac" "$W/v6n.raw" $STARGS --vocal 100 --vocal-no-duck && {
    within "vocal no duck, 5.1: centre lifted as with it" "$(vl "$W/v60.raw" 6 2)" "$(vl "$W/v6n.raw" 6 2)" -0.2,1.5 7.5,10 6.5,9 -0.2,3
    within "vocal no duck, 5.1: front left left as it is" "$("$PY" -I "$W/lev.py" "$W/v60.raw" 6 0 1300 2200)" "$("$PY" -I "$W/lev.py" "$W/v6n.raw" 6 0 1300 2200)" -0.1,0.1 -0.1,0.1
}
run "$W/ve_mid.flac" "$W/ved.spdif" --vocal 100 && run "$W/ve_mid.flac" "$W/vedt.spdif" --dts --vocal 100 && pass "vocal with Dolby Digital and DTS runs"

echo "more than 2 input channels pass through (upmix on, so nothing is upmixed), speakers kept"
# a file with one tone per channel: layout name, then channel=frequency pairs
tones() { # name layout CH=f ...
    local name=$1 lay=$2; shift 2
    local args=() map="" i=0
    for cf in "$@"; do args+=(-f lavfi -i "sine=f=${cf#*=}:sample_rate=48000"); map+="${map:+|}$i.0-${cf%%=*}"; i=$((i + 1)); done
    ff "${args[@]}" -filter_complex "join=inputs=$i:channel_layout=$lay:map=$map[a]" -map "[a]" -t 6 -c:a flac "$W/$name.flac"
}
passthru() { # label file want(6 ch FL FR FC LFE SL SR) [extra args]
    local label=$1 f=$2 want=$3; shift 3
    run "$W/$f.flac" "$W/pt.raw" --pcm "$@" && {
        local r; r=$("$PY" -I "$W/rawfreqs.py" "$W/pt.raw" 6)
        [ "${r#* }" = "$want" ] && pass "$label: ${r#* }" || fail "$label: '${r#* }', want '$want'"
    }
}
tones three 3.0 FL=300 FR=500 FC=700
tones quad quad FL=300 FR=500 BL=1100 BR=1300
tones five "5.0(side)" FL=300 FR=500 FC=700 SL=1100 SR=1300
tones sevenone 7.1 FL=300 FR=500 FC=700 LFE=60 BL=1500 BR=1700 SL=1100 SR=1300
passthru "3.0 input (pcm)" three "300.0 500.0 700.0 - - -"
passthru "quad input, back pair to the surrounds (pcm)" quad "300.0 500.0 - - 1100.0 1300.0"
passthru "5.0 input (pcm)" five "300.0 500.0 700.0 - 1100.0 1300.0"
passthru "5.0 input with loudness (pcm)" five "300.0 500.0 700.0 - 1100.0 1300.0" --loudness listen=45
run "$W/sevenone.flac" "$W/p8.raw" --pcm && {
    r=$("$PY" -I "$W/rawfreqs.py" "$W/p8.raw" 8)
    [ "${r#* }" = "300.0 500.0 700.0 60.0 1500.0 1700.0 1100.0 1300.0" ] && pass "7.1 input stays 7.1 (pcm): ${r#* }" || fail "7.1 input (pcm): '${r#* }'"
}
run "$W/quad.flac" "$W/q.spdif" && {
    stream "quad input (ac3)" "$W/q.spdif" ac3 "5.1(side)" 6144
    ff -f spdif -i "$W/q.spdif" -f f32le "$W/q.raw"
    r=$("$PY" -I "$W/rawfreqs.py" "$W/q.raw" 6)
    [ "${r#* }" = "300.0 500.0 - - 1100.0 1300.0" ] && pass "quad input (ac3): ${r#* }" || fail "quad input (ac3): '${r#* }'"
}

echo "auto: a 5.1 cable carrying stereo, then 5.1 (stereo is upmixed, 5.1 passes through)"
# 13 s of 5.1: one tone per channel (0-4 s), stereo only (a centred 1 kHz in FL/FR, the rest
# exact zeros, as Windows fills a 5.1 cable for a stereo app: 4-9 s), then 5.1 again (9-13 s)
B='between(t\,4\,9)'
ff -f lavfi -i "aevalsrc=0.2*if($B\,sin(2*PI*1000*t)\,sin(2*PI*300*t))|0.2*if($B\,sin(2*PI*1000*t)\,sin(2*PI*500*t))|0.2*sin(2*PI*700*t)*(1-$B)|0.2*sin(2*PI*60*t)*(1-$B)|0.2*sin(2*PI*1100*t)*(1-$B)|0.2*sin(2*PI*1300*t)*(1-$B):s=48000:d=13:c=5.1(side)" \
   -t 13 -c:a flac -sample_fmt s32 "$W/auto.flac"
cat > "$W/seg.py" <<'EOF'
# f32le, N channels, seconds t0..t1: the zero-crossing frequency of each channel ('-' = silent)
import sys
from array import array
a = array('f'); a.frombytes(open(sys.argv[1], 'rb').read()); ch = int(sys.argv[2]); rate = 48000
t0, t1 = float(sys.argv[3]), float(sys.argv[4])
seg = a[int(t0 * rate) * ch: int(t1 * rate) * ch]; m = len(seg) // ch
fr = []
for c in range(ch):
    x = seg[c::ch]; peak = max(abs(v) for v in x)
    fr.append('-' if peak < 1e-3 else str(round(sum(1 for i in range(1, m) if (x[i-1] < 0) != (x[i] < 0)) / 2 / (m / rate), -1)))
print(' '.join(fr))
EOF
cat > "$W/whole.py" <<'EOF'
# f32le, N channels: frame count and peak
import sys
from array import array
a = array('f'); a.frombytes(open(sys.argv[1], 'rb').read()); ch = int(sys.argv[2])
print(len(a) // ch, '%.3f' % max(abs(v) for v in a))
EOF
SIX="300.0 500.0 700.0 60.0 1100.0 1300.0"
auto_check() { # label raw
    local r
    r=$("$PY" -I "$W/seg.py" "$2" 6 1 3.5);    [ "$r" = "$SIX" ] && pass "$1, 5.1 at the start: passed through ($r)" || fail "$1, 5.1 at the start: '$r'"
    r=$("$PY" -I "$W/seg.py" "$2" 6 4.5 6.5);  [ "$r" = "1000.0 1000.0 - - - -" ] && pass "$1, stereo, first 3 s: still passed through ($r)" || fail "$1, stereo, first 3 s: '$r'"
    r=$("$PY" -I "$W/seg.py" "$2" 6 7.6 8.9);  case "$r" in "1000.0 1000.0 1000.0 "*) pass "$1, stereo after 3 s: upmixed, centre speaker on ($r)";; *) fail "$1, stereo after 3 s: not upmixed '$r'";; esac
    r=$("$PY" -I "$W/seg.py" "$2" 6 9.2 12.5); [ "$r" = "$SIX" ] && pass "$1, 5.1 again: passed through at once ($r)" || fail "$1, 5.1 again: '$r'"
    r=$("$PY" -I "$W/whole.py" "$2" 6)
    "$PY" -c "import sys; n, pk = int(sys.argv[1]), float(sys.argv[2]); sys.exit(0 if abs(n - 624000) <= 1536 * 2 and pk <= 1.0 else 1)" ${r} \
        && pass "$1: $r (frames, peak)" || fail "$1: frames/peak $r, want ~624000 and <= 1"
}
run "$W/auto.flac" "$W/au.raw" --pcm && auto_check "auto pcm" "$W/au.raw"
run "$W/auto.flac" "$W/au.spdif" && { ff -f spdif -i "$W/au.spdif" -f f32le "$W/au3.raw"; auto_check "auto ac3" "$W/au3.raw"; }
run "$W/auto.flac" "$W/ad.spdif" --dts && { ff -f spdif -i "$W/ad.spdif" -f f32le "$W/aud.raw"; auto_check "auto dts" "$W/aud.raw"; }
run "$W/auto.flac" "$W/at.raw" --pcm --loudness listen=45 && auto_check "auto pcm with loudness" "$W/at.raw"
ff -f lavfi -i "aevalsrc=0.2*sin(2*PI*1000*t)|0.2*sin(2*PI*1000*t)|0|0|0|0:s=48000:d=6:c=5.1(side)" -t 6 -c:a flac -sample_fmt s32 "$W/auto2.flac"
run "$W/auto2.flac" "$W/a2.raw" --pcm && {
    r=$("$PY" -I "$W/seg.py" "$W/a2.raw" 6 0.2 2)
    case "$r" in "1000.0 1000.0 1000.0 "*) pass "auto: stereo from the start is upmixed at once ($r)";; *) fail "auto: stereo from the start: '$r'";; esac
}

echo "auto stream: upmix off, a 5.1 cable: stereo goes out as a 2.0 stream (the amp can upmix it)"
cat > "$W/frames.py" <<'EOF'
# ffprobe frame lines "pts_time,channels": the channel count in each time span, '?' if mixed
import sys
spans = [tuple(map(float, a.split('-'))) for a in sys.argv[2:]]
fr = []
for line in open(sys.argv[1]):
    t, c = line.strip().split(',')[:2]
    fr.append((float(t), int(c)))
out = []
for t0, t1 in spans:
    cs = set(c for t, c in fr if t0 <= t < t1)
    out.append(str(cs.pop()) if len(cs) == 1 else '?' + ''.join(sorted(map(str, cs))))
print(' '.join(out))
EOF
for codec in ac3 dts; do
    flag=""; [ $codec = dts ] && flag=--dts
    run "$W/auto.flac" "$W/ae.spdif" $flag --no-upmix && {
        ffprobe -v error -f spdif -i "$W/ae.spdif" -show_entries frame=pts_time,channels -of csv=p=0 > "$W/fr.txt"
        r=$("$PY" -I "$W/frames.py" "$W/fr.txt" 0.2-3.9 4.5-6.5 7.2-8.9 9.1-12.8)
        [ "$r" = "6 6 2 6" ] && pass "$codec auto stream: 5.1, 5.1 (first 3 s of stereo), 2.0, 5.1 again ($r)" || fail "$codec auto stream: channels per span '$r', want '6 6 2 6'"
        ff -f spdif -i "$W/ae.spdif" -f f32le -ac 6 "$W/ae.raw"
        r=$("$PY" -I "$W/seg.py" "$W/ae.raw" 6 1 3.5);   [ "$r" = "$SIX" ] && pass "$codec auto stream: 5.1 in place ($r)" || fail "$codec auto stream, 5.1: '$r'"
        r=$("$PY" -I "$W/seg.py" "$W/ae.raw" 6 7.6 8.9); case "$r" in "1000.0 1000.0 "*) pass "$codec auto stream: 2.0 carries the stereo ($r)";; *) fail "$codec auto stream, 2.0: '$r'";; esac
        r=$("$PY" -I "$W/seg.py" "$W/ae.raw" 6 9.2 12.5); [ "$r" = "$SIX" ] && pass "$codec auto stream: 5.1 again at once ($r)" || fail "$codec auto stream, 5.1 again: '$r'"
    }
done
run "$W/auto2.flac" "$W/a2.spdif" --no-upmix && {
    ffprobe -v error -f spdif -i "$W/a2.spdif" -show_entries frame=pts_time,channels -of csv=p=0 > "$W/fr.txt"
    r=$("$PY" -I "$W/frames.py" "$W/fr.txt" 0-5.9)
    [ "$r" = "2" ] && pass "auto stream: stereo from the start is 2.0 throughout ($r)" || fail "auto stream, stereo from the start: '$r'"
}
run "$W/auto.flac" "$W/au5.spdif" && {
    ffprobe -v error -f spdif -i "$W/au5.spdif" -show_entries frame=pts_time,channels -of csv=p=0 > "$W/fr.txt"
    r=$("$PY" -I "$W/frames.py" "$W/fr.txt" 0-12.8)
    [ "$r" = "6" ] && pass "upmix on: the stream stays 5.1 throughout ($r)" || fail "upmix on, stream: '$r'"
}

echo "auto stream, PCM: upmix off, a 5.1 cable: the output reopens at 2 channels while stereo plays"
cat > "$W/pcmsegs.py" <<'EOF'
# a PCM dump whose channel count changes ("pcm format: N ch from output frame F" in the log):
# the formats with the time they start, then the zero-crossing frequencies in given time spans
import sys, re
from array import array
a = array('f'); a.frombytes(open(sys.argv[1], 'rb').read()); rate = 48000
sw = [(0, int(sys.argv[3]))] + [(int(f), int(c)) for c, f in re.findall(r'pcm format: (\d+) ch from output frame (\d+)', open(sys.argv[2]).read())]
segs, pos = [], 0   # (start frame, channels, sample offset)
for i, (f, c) in enumerate(sw):
    segs.append((f, c, pos))
    end = sw[i + 1][0] if i + 1 < len(sw) else (len(a) - pos) // c + f
    pos += (end - f) * c
print('formats:', ' '.join('%dch@%.2fs' % (c, f / rate) for f, c, _ in segs))
for span in sys.argv[4:]:
    t0, t1 = map(float, span.split('-')); f0, f1 = int(t0 * rate), int(t1 * rate)
    seg = [s for s in segs if s[0] <= f0][-1]; f, c, off = seg
    x = a[off + (f0 - f) * c: off + (f1 - f) * c]; m = len(x) // c
    fr = []
    for k in range(c):
        y = x[k::c]; pk = max(abs(v) for v in y)
        fr.append('-' if pk < 1e-3 else str(round(sum(1 for i in range(1, m) if (y[i-1] < 0) != (y[i] < 0)) / 2 / (m / rate), -1)))
    print('%s: %s' % (span, ' '.join(fr)))
EOF
run "$W/auto.flac" "$W/ap.raw" --pcm --no-upmix && {
    "$PY" -I "$W/pcmsegs.py" "$W/ap.raw" "$W/log.txt" 6 1-3.5 7.5-8.6 9.6-12.5 > "$W/ps.txt"
    f=$(sed -n 1p "$W/ps.txt")
    "$PY" -c "import re, sys; m = re.fullmatch(r'formats: 6ch@0.00s 2ch@([\d.]+)s 6ch@([\d.]+)s', sys.argv[1]); sys.exit(0 if m and 6.9 < float(m[1]) < 7.2 and 8.95 < float(m[2]) < 9.1 else 1)" "$f" \
        && pass "pcm auto stream: $f (2 channels 3 s into the stereo, 6 as soon as 5.1 is back)" || fail "pcm auto stream: $f, want 6ch, then 2ch at ~7 s, 6ch at ~9 s"
    r=$(sed -n 2p "$W/ps.txt"); [ "${r#*: }" = "$SIX" ] && pass "pcm auto stream: 5.1 in place ($r)" || fail "pcm auto stream, 5.1: '$r'"
    r=$(sed -n 3p "$W/ps.txt"); [ "${r#*: }" = "1000.0 1000.0" ] && pass "pcm auto stream: stereo as 2 channels ($r)" || fail "pcm auto stream, stereo: '$r'"
    r=$(sed -n 4p "$W/ps.txt"); [ "${r#*: }" = "$SIX" ] && pass "pcm auto stream: 5.1 again ($r)" || fail "pcm auto stream, 5.1 again: '$r'"
}
run "$W/auto2.flac" "$W/ap2.raw" --pcm --no-upmix && {
    "$PY" -I "$W/pcmsegs.py" "$W/ap2.raw" "$W/log.txt" 6 1-5 > "$W/ps.txt"
    f=$(sed -n 1p "$W/ps.txt"); r=$(sed -n 2p "$W/ps.txt")
    case "$f" in "formats: 6ch@0.00s 2ch@0."*"s") [ "${r#*: }" = "1000.0 1000.0" ] && pass "pcm auto stream: stereo from the start goes to 2 channels at once ($f; $r)" || fail "pcm, stereo from the start: '$r'";;
        *) fail "pcm, stereo from the start: $f";; esac
}
run "$W/auto.flac" "$W/apu.raw" --pcm && ! grep -q "pcm format" "$W/log.txt" && pass "pcm, upmix on: the output never reopens" || fail "pcm, upmix on: reopened"

echo "meters: the active inputs and outputs (what the flyout shows)"
meters() { # label want args...
    local label=$1 want=$2; shift 2
    run "$@" && { local r; r=$(grep -o 'in .* (.*ch)' "$W/log.txt"); [ "$r" = "$want" ] && pass "$label: $r" || fail "$label: '$r', want '$want'"; }
}
meters "stereo upmixed: 2 in, 5.1 out" "in 0x3 active 0x3 out 0x60f (6 ch)" "$W/centre.flac" "$W/m.out"
meters "stereo, upmix off: 2 in, 2 out" "in 0x3 active 0x3 out 0x3 (2 ch)" "$W/centre.flac" "$W/m.out" --no-upmix
meters "5.1: 5.1 in, 5.1 out" "in 0x60f active 0x60f out 0x60f (6 ch)" "$W/six.flac" "$W/m.out"
meters "5.1 cable with stereo, upmixed: 2 active in, 5.1 out" "in 0x60f active 0x3 out 0x60f (6 ch)" "$W/auto2.flac" "$W/m.out"
meters "5.1 cable with stereo, upmix off: 2 active in, 2 out" "in 0x60f active 0x3 out 0x3 (2 ch)" "$W/auto2.flac" "$W/m.out" --no-upmix
meters "7.1 PCM: 7.1 in, 7.1 out" "in 0x63f active 0x63f out 0x63f (8 ch)" "$W/sevenone.flac" "$W/m.out" --pcm
run "$W/six.flac" "$W/m.out" && { r=$(grep -o 'out peaks.*' "$W/log.txt"); [ "$r" = "out peaks -18 -18 -18 -18 -18 -18" ] && pass "output meters: every 5.1 channel at its level (the tones are -18 dB) ($r)" || fail "output meters: '$r'"; }

[ $FAIL = 0 ] && echo "ALL PASSED" || echo "SOME CHECKS FAILED"
exit $FAIL
