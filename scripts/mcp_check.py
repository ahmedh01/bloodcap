"""Drives `bloodcap mcp` like an agent would. Usage: mcp_check.py BINARY LIBRARY"""
import base64, json, os, shutil, subprocess, sys

p = subprocess.Popen([sys.argv[1], "mcp"], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True,
                     env={**os.environ, "BLOODCAP_HOME": sys.argv[2]})
n = 0

def rpc(method, params=None):
    global n
    n += 1
    p.stdin.write(json.dumps({"jsonrpc": "2.0", "id": n, "method": method, "params": params or {}}) + "\n")
    p.stdin.flush()
    m = json.loads(p.stdout.readline())
    assert m["id"] == n, m
    return m

def tool(name, /, bad=False, **args):
    r = rpc("tools/call", {"name": name, "arguments": args})["result"]
    assert r["isError"] == bad, (name, r["content"])
    return r["content"][0]

def timeline(): return json.loads(tool("get_timeline", project=pid)["text"])

hello = rpc("initialize", {"protocolVersion": "2025-06-18", "capabilities": {}, "clientInfo": {"name": "check", "version": "1"}})
assert hello["result"]["protocolVersion"] == "2025-06-18"
p.stdin.write('{"jsonrpc":"2.0","method":"notifications/initialized"}\n')
listed = rpc("tools/list")["result"]["tools"]
for t in listed: assert set(t["inputSchema"]["required"]) <= set(t["inputSchema"]["properties"]), t["name"]
pid = json.loads(tool("list_projects")["text"])[0]["project"]
start = timeline()
# The made-up recording has no camera, so another recording stands in for one.
tool("set_clip", bad=True, project=pid, clip=start["clips"][0]["clip"], camera="full")
home = os.path.join(sys.argv[2], pid)
shutil.copy(os.path.join(home, "takes/take-2/screen.mov"), os.path.join(home, "takes/take-1/camera.mov"))
raw = json.load(open(os.path.join(home, "project.json")))
raw["takes"][0]["camera"] = "camera.mov"
json.dump(raw, open(os.path.join(home, "project.json"), "w"))
faces = []
for where in ("corner", "full", "hidden"):
    tool("set_clip", project=pid, clip=start["clips"][0]["clip"], camera=where)
    assert timeline()["clips"][0]["camera"] == where
    faces.append(tool("look", project=pid, seconds=1)["data"])
assert len(set(faces)) == 3
tool("set_clip", bad=True, project=pid, clip=start["clips"][0]["clip"], camera="left")
tool("split_clip", project=pid, seconds=2)
tool("cut_range", project=pid, **{"from": 3, "to": 4})
t = timeline()
assert abs(t["seconds"] - (start["seconds"] - 1)) < 0.01, t["seconds"]
last = t["clips"][-1]["clip"]
tool("move_clip", project=pid, clip=last, position=0)
tool("set_clip", project=pid, clip=last, speed=2)
assert timeline()["clips"][0]["clip"] == last
for z in timeline()["zooms"]:
    if z["zoom"] in {x["zoom"] for x in timeline()["zooms"]}: tool("delete_zoom", project=pid, zoom=z["zoom"])
tool("add_zoom", project=pid, **{"from": 2, "to": 2.8, "scale": 2.5, "x": 0.1, "y": 0.1})
# Crops: every clip, some clips, one put back, and refusals that change nothing.
crops = lambda: [(c["crop"]["x"], c["crop"]["w"]) for c in timeline()["clips"]]
whole_look = tool("look", project=pid, seconds=0.5)["data"]
tool("set_crop", project=pid, x=0.25, y=0.2, width=0.5, height=0.6)
assert set(crops()) == {(0.25, 0.5)}, crops()
assert tool("look", project=pid, seconds=0.5)["data"] != whole_look
tool("set_crop", project=pid, clips=[last])
assert crops()[0] == (0, 1) and set(crops()[1:]) == {(0.25, 0.5)}, crops()
tool("set_crop", bad=True, project=pid, x=0.5)
tool("set_crop", bad=True, project=pid, clips=[last, 9999], x=0, y=0, width=0.5, height=0.5)
tool("set_crop", bad=True, project=pid, clips="all", x=0, y=0, width=0.5, height=0.5)
assert crops()[0] == (0, 1), crops()
tool("set_crop", project=pid)
assert set(crops()) == {(0, 1)}, crops()
# One video from two projects: it looks as it does there, and nothing there changes.
other = os.path.join(sys.argv[2], pid, "project.json")
was = open(other).read()
both = "Both-Demos"
tool("create_project", name="Both Demos")
tool("add_from_project", project=both, from_project=pid)
end = json.loads(tool("get_timeline", project=both)["text"])
here = timeline()
assert abs(end["seconds"] - here["seconds"]) < 0.01 and len(end["clips"]) == len(here["clips"]) and len(end["zooms"]) == len(here["zooms"])
assert tool("look", project=both, seconds=2.4)["data"] == tool("look", project=pid, seconds=2.4)["data"]
tool("add_from_project", project=both, from_project=pid, takes=["take-2"], at=0)
end = json.loads(tool("get_timeline", project=both)["text"])
assert end["clips"][0]["take"] == "take-3" and len(end["takes"]) == 3, end
tool("add_from_project", bad=True, project=both, from_project=both)
tool("add_from_project", bad=True, project=both, from_project="Nothing")
tool("add_from_project", bad=True, project=both, from_project=pid, takes=["take-9"])
assert len(os.listdir(os.path.join(sys.argv[2], both, "takes"))) == 3
assert open(other).read() == was
# A narration from a file.
sound = os.path.join(sys.argv[2], "say.wav")
subprocess.run(["ffmpeg", "-v", "error", "-y", "-f", "lavfi", "-i", "sine=440:duration=2", sound], check=True)
tool("add_voice", project=pid, path=sound, at=1.5, volume=0.5)
v = timeline()["voices"]
assert len(v) == 1 and abs(v[0]["from"] - 1.5) < 0.01 and abs(v[0]["to"] - 3.5) < 0.05 and v[0]["volume"] == 0.5 and v[0]["turns_video_down"], v
on = next(c["take"] for c in timeline()["clips"] if c["from"] <= 1.5 < c["to"])
tool("add_from_project", project=both, from_project=pid, takes=[on])
assert len(json.loads(tool("get_timeline", project=both)["text"])["voices"]) == 1
assert len(os.listdir(os.path.join(sys.argv[2], both, "voices"))) == 1
tool("delete_voice", project=pid, voice=v[0]["voice"])
assert timeline()["voices"] == []
tool("delete_voice", bad=True, project=pid, voice=v[0]["voice"])
tool("add_voice", bad=True, project=pid, path="/etc/hosts", at=0)
# Hold the picture still: it shows that very moment all the while, then carries on from there.
def shown(t):
    path = os.path.join(sys.argv[2], f"at-{t}.jpg")
    open(path, "wb").write(base64.b64decode(tool("look", project=pid, seconds=t)["data"]))
    return path


def same(a, b):
    """Whether two pictures are alike but for the noise of saving them, also in the corner where the made-up
    recording shows its own time."""
    def noise(part):
        look = f"[0]{part}[a];[1]{part}[b];[a][b]psnr"
        r = subprocess.run(["ffmpeg", "-v", "info", "-i", a, "-i", b, "-lavfi", look, "-f", "null", "-"], capture_output=True, text=True).stderr
        return float(r.rsplit("average:", 1)[1].split()[0])
    return noise("null") > 42 and noise("crop=iw/4:ih/8:0:0") > 38


seconds = timeline()["seconds"]
moment, later = shown(5.4), shown(5.9)  # no zoom or key is on its way in or out here
assert not same(moment, later)
tool("freeze", project=pid, seconds=5.4, hold=3)
t = timeline()
cold = next(c for c in t["clips"] if c["frozen"])
assert abs(cold["from"] - 5.4) < 0.01 and abs(cold["to"] - 8.4) < 0.01 and abs(t["seconds"] - seconds - 3) < 0.01, t
assert same(moment, shown(5.6)) and same(moment, shown(6.9)) and same(moment, shown(8.3)) and same(later, shown(8.9))
tool("set_clip", project=pid, clip=cold["clip"], hold=1)
assert abs(timeline()["seconds"] - seconds - 1) < 0.01
tool("set_clip", bad=True, project=pid, clip=cold["clip"], speed=2)
tool("freeze", bad=True, project=pid, seconds=5.6)
tool("freeze", bad=True, project=pid, seconds=999)
tool("delete_clip", project=pid, clip=cold["clip"])
assert abs(timeline()["seconds"] - seconds) < 0.01
tool("freeze", project=pid, seconds=seconds, hold=2)
assert same(shown(seconds + 1.4), shown(seconds + 1.9)) and same(shown(seconds - 0.01), shown(seconds + 0.2)), "the last picture holds too"
tool("delete_clip", project=pid, clip=timeline()["clips"][-1]["clip"])
# Words on screen.
words = lambda: timeline()["words_on_screen"]
tool("add_text", project=pid, **{"from": 0, "to": 1.2, "text": "Made by *an agent*", "place": "title"})
tool("add_text", bad=True, project=pid, **{"from": 0.5, "to": 2, "text": "On top of it"})
tool("add_text", bad=True, project=pid, **{"from": 1.4, "to": 2, "text": "Nowhere", "place": "left"})
assert [(w["text"], w["place"]) for w in words()] == [("Made by *an agent*", "title")], words()
tool("delete_text", project=pid, id=words()[0]["id"])
assert words() == []
tool("mouse_to", bad=True, x=0.5, y=0.5)  # the app is not open
tool("cut_waits", project=pid)
tool("set_style", project=pid, aspect="9:16", framing="fill", background="midnight")
tool("set_style", bad=True, project=pid, keys_place="middle")
tool("set_style", project=pid, keys_place="top-right", keys_size=9)
assert (timeline()["style"]["keys_place"], timeline()["style"]["keys_size"]) == ("top-right", 0.12)
png = base64.b64decode(tool("look", project=pid, seconds=2.4)["data"])
assert png[:4] == b"\x89PNG" and int.from_bytes(png[16:20], "big") < int.from_bytes(png[20:24], "big"), "expected a tall picture"
open(os.path.join(sys.argv[2], "look.png"), "wb").write(png)
# Mistakes come back as readable errors, not crashes.
tool("delete_clip", bad=True, project=pid, clip=9999)
tool("get_timeline", bad=True, project="../../etc")
tool("split_clip", bad=True, project=pid)
tool("cut_silence", bad=True, project=pid)
tool("record_start", bad=True, project=pid)  # the app is not open
tool("nonsense", bad=True)
assert rpc("nope")["error"]["code"] == -32601
p.stdin.write("not json\n"); p.stdin.flush()
assert json.loads(p.stdout.readline())["error"]["code"] == -32700
out = tool("export_video", project=pid, size=720)["text"]
assert out.startswith("Exported to "), out
assert os.path.getsize(out.split("to ", 1)[1]) > 10000
# The movie, brought back in, is as long as the timeline said, with one clip at double speed.
want = timeline()["seconds"]
tool("import_video", project=pid, path=out.split("to ", 1)[1])
got = timeline()["takes"][-1]
assert abs(got["seconds"] - want) < 0.1 and (got["width"], got["height"]) == (720, 1280), got
# Several shapes in one go, without changing the project.
tool("export_video", bad=True, project=pid, shapes="16:9,3:2")
style = timeline()["style"]
outs = tool("export_video", project=pid, size=240, shapes="16:9, 1:1")["text"].split("to ", 1)[1].split("\n")
assert [o.rsplit("-", 1)[1] for o in outs] == ["16x9.mp4", "1x1.mp4"] and all(os.path.getsize(o) > 5000 for o in outs), outs
assert timeline()["style"] == style
p.stdin.close()
assert p.wait(10) == 0
print(f"ok   an agent edited and exported with {len(listed)} tools")
