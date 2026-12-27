"""Lets a copy of BloodCap update itself from made-up releases. Usage: self_update_check.py FOLDER
Needs any code signing identity; without one there is nothing to check a download against."""
import json, os, plistlib, re, shutil, subprocess, sys
from concurrent.futures import ThreadPoolExecutor

root = os.path.abspath(sys.argv[1])
os.makedirs(root)
ids = re.findall(r'\d+\) ([0-9A-F]{40}) "', subprocess.run(["security", "find-identity", "-v", "-p", "codesigning"], capture_output=True, text=True).stdout)
if not ids:
    print("skip a copy updates itself: this Mac has no certificate to sign with")
    sys.exit()


def app(path, version, signer):
    os.makedirs(f"{path}/Contents/MacOS")
    shutil.copy("build/bloodcap", f"{path}/Contents/MacOS/bloodcap")
    with open(f"{path}/Contents/Info.plist", "wb") as f:
        plistlib.dump({"CFBundleIdentifier": "app.bloodcap.BloodCap", "CFBundleExecutable": "bloodcap", "CFBundlePackageType": "APPL", "CFBundleShortVersionString": version}, f)
    subprocess.run(["codesign", "--force", "--options", "runtime", "--sign", signer, path], check=True, capture_output=True)


def version(path):
    return plistlib.load(open(f"{path}/Contents/Info.plist", "rb"))["CFBundleShortVersionString"]


def case(name, want, now="1.9.0", tag="v1.10.0", inside=None, signer=None, spoil=None, asset=None, me=None):
    """Offers `tag` to an app of version `now` and expects an answer that starts with `want`."""
    here = os.path.join(root, name)
    mine, new = f"{here}/BloodCap.app", f"{here}/new/BloodCap.app"
    app(mine, now, me or ids[0])
    app(new, inside or tag[1:], signer or ids[0])
    if spoil:
        spoil(new)
    zip = f"{here}/{asset or f'BloodCap-{tag[1:]}.zip'}"
    subprocess.run(["ditto", "-c", "-k", "--keepParent", new, zip], check=True)
    feed = f"{here}/feed.json"
    json.dump({"tag_name": tag, "assets": [{"name": os.path.basename(zip), "browser_download_url": "file://" + zip}]}, open(feed, "w"))
    env = {**os.environ, "BLOODCAP_FEED": "file://" + feed, "BLOODCAP_HOME": f"{here}/home"}
    said = subprocess.run([f"{mine}/Contents/MacOS/bloodcap", "self-update"], env=env, capture_output=True, text=True, timeout=60).stderr.strip()
    assert said.startswith(want), (name, said)
    assert version(mine) == (tag[1:] if want == "installed" else now), (name, said)
    assert not os.path.exists(f"{here}/.BloodCap-update"), (name, "left something behind")
    subprocess.run(["codesign", "--verify", "--strict", mine], check=True)


def add_a_byte(path):
    with open(f"{path}/Contents/MacOS/bloodcap", "r+b") as f:
        f.seek(200000)
        b = f.read(1)
        f.seek(200000)
        f.write(bytes([b[0] ^ 1]))


def claim_newer(path):
    p = plistlib.load(open(f"{path}/Contents/Info.plist", "rb"))
    plistlib.dump({**p, "CFBundleShortVersionString": "1.10.0"}, open(f"{path}/Contents/Info.plist", "wb"))


not_ours = "failed: The download is not signed"
with ThreadPoolExecutor(4) as pool:
    for f in [
        pool.submit(case, "newer", "installed"),
        pool.submit(case, "same", "none", tag="v1.9.0"),
        pool.submit(case, "older", "none", tag="v1.8.9"),
        pool.submit(case, "unsigned", not_ours, signer="-"),
        pool.submit(case, "changed", not_ours, spoil=add_a_byte),
        pool.submit(case, "relabelled", not_ours, inside="1.0.0", spoil=claim_newer),
        pool.submit(case, "old posing as new", "failed: The download is not the version", inside="1.0.0"),
        pool.submit(case, "no download", "failed: The new version has no download", asset="Something.zip"),
        pool.submit(case, "built by hand", "cannot", me="-"),
    ]:
        f.result()
print("ok   a copy updates itself, and refuses a version that is changed, unsigned, older or mislabelled")
