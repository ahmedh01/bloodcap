"""Installs a new version under a running helper, as scripts/install.sh does. Usage: update_check.py BINARY FOLDER LIBRARY"""
import json, os, select, shutil, subprocess, sys

binary, folder, library = sys.argv[1:]
app = os.path.join(folder, "BloodCap.app")
exe = os.path.join(app, "Contents/MacOS/bloodcap")

def install():
    """A copy is another file, so to the helper it is another version."""
    new = os.path.join(folder, "next.app")
    os.makedirs(os.path.join(new, "Contents/MacOS"))
    shutil.copy(binary, os.path.join(new, "Contents/MacOS/bloodcap"))
    if os.path.exists(app): os.rename(app, os.path.join(folder, "old.app"))
    os.rename(new, app)
    shutil.rmtree(os.path.join(folder, "old.app"), ignore_errors=True)

def line(seconds):
    assert select.select([p.stdout], [], [], seconds)[0], "the helper said nothing"
    return json.loads(p.stdout.readline())

def ask(id, method):
    p.stdin.write(json.dumps({"jsonrpc": "2.0", "id": id, "method": method}).encode() + b"\n")

install()
p = subprocess.Popen([exe, "mcp"], stdin=subprocess.PIPE, stdout=subprocess.PIPE, bufsize=0, env={**os.environ, "BLOODCAP_HOME": library})
ask(1, "initialize")
assert line(5)["result"]["capabilities"]["tools"]["listChanged"]
# While nobody asks anything.
install()
assert line(5)["method"] == "notifications/tools/list_changed"
# With requests already waiting: none is lost, and the new version answers them.
install()
ask(2, "ping"); ask(3, "tools/list")
got = [line(5) for _ in range(3)]
assert sorted(m.get("id", 0) for m in got) == [0, 2, 3], got
assert not select.select([p.stdout], [], [], 2.5)[0], "it told about the same version twice"
p.stdin.close()
assert p.wait(5) == 0
print("ok   an agent's helper moves on to a new version in the middle of a session")
