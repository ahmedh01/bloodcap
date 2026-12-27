"""Listens to a movie made after `voice-check`: a 440 Hz beep starts at every whole second that was talked
over, and the video's own sound (220 Hz) is lower meanwhile."""
import array, math, subprocess, sys

RATE = 8000
raw = subprocess.run(["ffmpeg", "-v", "error", "-i", sys.argv[1], "-ac", "1", "-ar", str(RATE), "-f", "f32le", "-"], capture_output=True, check=True).stdout
x = array.array("f", raw)


def tone(at, hz, n=160):  # 20 ms
    part = x[int(at * RATE):int(at * RATE) + n]
    a = sum(v * math.cos(2 * math.pi * hz * i / RATE) for i, v in enumerate(part))
    b = sum(v * math.sin(2 * math.pi * hz * i / RATE) for i, v in enumerate(part))
    return 2 * math.hypot(a, b) / max(1, len(part))


starts, on = [], False
for k in range(int(len(x) / RATE * 100)):
    now = tone(k / 100, 440) > 0.12
    if now and not on:
        starts.append(k / 100)
    on = now
assert {2, 3} <= {round(s) for s in starts}, starts
off = [abs(s - round(s)) for s in starts if 1.5 < s < 3.9]
assert max(off) < 0.05, f"the voice is out of step: {starts}"
loud, low = tone(0.4, 220, 800), tone(2.6, 220, 800)
assert low < loud * 0.35 and low > loud * 0.05, (loud, low)
back = tone(5.2, 220, 800)
assert back > loud * 0.8, (loud, back)
print(f"ok   a voice recorded over the video is in step to {max(off) * 1000:.0f} ms, and turns the video down")
