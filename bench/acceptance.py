import concurrent.futures
import json
import os
import mmap
import platform
import sys
from pathlib import Path
import struct
import subprocess
import tempfile
import zlib

project = Path(__file__).resolve().parents[1]
system = {"Windows": "windows", "Linux": "linux", "Darwin": "macos"}[platform.system()]
machine = platform.machine().lower()
arch = "arm64" if machine in {"aarch64", "arm64"} else "x64"
binary = "logictool.exe" if system == "windows" else "logictool"
exe = project / "dist" / f"{system}_{arch}" / binary
if __name__ == "__main__" and len(sys.argv) > 1:
    exe = Path(sys.argv[1]).resolve()


def encode(value):
    return json.dumps(value, ensure_ascii=False).encode()


def call(root, *args, rows=None, code=0, raw=None, env=None):
    if rows is not None:
        raw = b"".join(encode(row) + b"\n" for row in rows)
    cmd = [exe, *args, "--root", root, "--json"]
    run = subprocess.run(cmd, input=raw, capture_output=True, env=env, timeout=30)
    assert run.returncode == code, (args, run.returncode, run.stdout, run.stderr)
    data = json.loads(run.stdout)
    assert bool(code) == ("error" in data), data
    return data


def git(root, *args):
    return subprocess.check_output(["git", "-C", root, *args]).strip()


def block(name, paths, title="Move in grid", words=None):
    return dict(id=name, feature="Inventory", title=title, description="Move the item safely.",
                keywords=words or ["drag"], scripts=paths)


def files(scan):
    return [dict(path=f["path"], version=f["version"]) for f in scan["files"]]


def open_reader(path):
    if os.name != "nt":
        return path.open("rb")

    import ctypes
    import msvcrt

    create = ctypes.windll.kernel32.CreateFileW
    create.restype = ctypes.c_void_p
    handle = create(str(path),0x80000000,7,None,3,128,None)
    assert handle != ctypes.c_void_p(-1).value
    return os.fdopen(msvcrt.open_osfhandle(handle,os.O_RDONLY | os.O_BINARY),"rb")


def inspect_png(path):
    data = path.read_bytes()
    assert data[:8] == b"\x89PNG\r\n\x1a\n"
    data = data[8:]
    stream = bytearray()
    while data:
        size = int.from_bytes(data[:4], "big")
        tag, body = data[4:8], data[8:8+size]
        assert zlib.crc32(tag+body) == int.from_bytes(data[8+size:12+size], "big")
        if tag == b"IHDR":
            w, h = struct.unpack(">II", body[:8])
            assert 0 < w <= 4096 and 0 < h <= 4096
        if tag == b"IDAT":
            stream.extend(body)
        data = data[12+size:]
    assert tag == b"IEND"
    pixels = zlib.decompress(stream)
    assert len(pixels) == h*(w*3+1)
    return w,h,pixels


def exercise(root):
    def run(*args, **kwargs):
        return call(root, *args, **kwargs)

    def revision():
        return str(run("status")["revision"])

    def review(rows, code=0):
        return run("review", "--file", "-", "--if-revision", revision(), rows=rows, code=code)

    def checkpoint():
        assert not run("changes")["files"]
        assert run("checkpoint", "--if-revision", revision())["state"] == "ready"

    def upload(*rows, inspected=None, code=0):
        args = ["upsert", "--file", "-", "--if-revision", revision()]
        if inspected is not None:
            path = root / "temp/versions.jsonl"
            path.write_bytes(b"".join(encode(row) + b"\n" for row in inspected))
            args.extend(["--inspected", path])
        return run(*args, rows=rows, code=code)

    assert run("status")["state"] == "missing"
    assert not list(root.iterdir())
    lint_rows = [
        dict(block("lint.first",["one.d"], "Move item", ["Drag","drag"]),
             description="Move item after the target is verified."),
        dict(block("lint.second",["two.d"]),description="MOVE ITEM after the target is verified!"),
        dict(block("lint.third",["three.d"]),description="Move item before the target is verified."),
    ]
    lint = run("lint","--file","-",rows=lint_rows)
    assert lint["checked"] == 3
    assert {warning["code"] for warning in lint["warnings"]} == {
        "duplicate_keyword","repeated_title","duplicate_description","similar_description"
    }
    assert run("lint","--file","-",rows=[lint_rows[0],{}],code=2)["error"]["line"] == 2
    assert not list(root.iterdir())
    assert run("init",env=dict(os.environ,PATH=""),code=6)["error"]["code"] == "GIT_UNAVAILABLE"
    assert not list(root.iterdir())
    run("debug", code=3)
    assert run("init")["revision"] == 1
    assert not (root / ".git").exists()
    assert run("init")["revision"] == 1
    checkpoint()
    (root/"short.txt").write_text("fleeting")
    upload(block("transient",["short.txt"]))
    (root/"short.txt").unlink()
    assert run("changes")["files"][0]["kind"] == "deleted"
    run("checkpoint","--if-revision",revision(),code=4)
    run("remove","transient")
    checkpoint()
    early = revision()
    checkpoint()
    assert early == revision()
    print("Empty project and enclosing worktree passed", flush=True)
    (root / "src").mkdir()
    a, b = "src/Đồ dùng.txt", "src/world.txt"
    (root/a).write_text("initial")
    (root/b).write_text("world")
    first = run("changes", "--limit", "1")
    second = run("changes", "--limit", "1", "--cursor", first["nextCursor"])
    assert first["nextCursor"] and not second["nextCursor"]
    assert len(files(first) + files(second)) == 2
    pending = files(run("changes"))
    grid = block("inventory.grid", [a], words=["drag", "Kéo", "drag"])
    world = block("inventory.world-drop", [a,b], "Drop item on the map")
    extra = block("inventory_backup", [b])
    assert upload(grid, world, extra)["inserted"] == 3
    run("changes", "--limit", "1", "--cursor", first["nextCursor"], code=4)
    review(pending[:1])
    assert len(run("changes")["files"]) == 1
    review(pending[1:])
    checkpoint()
    assert len(run("search", "Inventory map")["hits"]) == 1
    assert len(run("search", "Kéo")["hits"]) == 1
    assert len(run("search", "drag", "--path", a.replace("/", "\\"))["hits"]) == 2
    assert run("search", "drag", "--feature", "Other")["hits"] == []
    assert run("search", "inventory.grid")["hits"][0]["id"] == grid["id"]
    assert run("show", grid["id"])["block"]["keywords"] == ["drag","Kéo"]
    ids = []
    args = []
    while True:
        page = run("search", "drag", "--limit", "1", *args)
        ids.extend(x["id"] for x in page["hits"])
        if not page["nextCursor"]:
            break
        args = ["--cursor", page["nextCursor"]]
    assert ids == sorted([grid["id"], world["id"], extra["id"]])
    token = run("search","drag","--limit","1")["nextCursor"]
    projected = run("search","drag","--select","id,scripts","--limit","1","--cursor",token)
    assert projected["hits"] == [{"id":ids[1],"status":"verified","scripts":[a,b]}]
    run("search","drag","--select","id,unknown",code=2)
    batch_ids = [world["id"],grid["id"]]
    batch = run("show","--ids",",".join(batch_ids))
    assert [entry["block"]["id"] for entry in batch["blocks"]] == batch_ids
    assert all(entry["status"] == "verified" for entry in batch["blocks"])
    run("show","--ids",grid["id"]+",unknown",code=3)
    assert run("search","DRAG drag","--limit","1","--cursor",token)["hits"][0]["id"] == ids[1]
    run("search","other","--limit","1","--cursor",token,code=4)
    run("search", "drag", "--cursor", "1234", code=2)
    assert upload(grid)["unchanged"] == 1
    rev = revision()
    for invalid in [dict(grid, id="Bad"), dict(grid, keywords=[None]), dict(grid, scripts=["../x"]),
                    dict(grid, scripts=["src/WORLD.txt"]), dict(grid, title=""), dict(grid, unexpected=1)]:
        error = upload(dict(grid,id="first"), invalid, code=2)
        assert error["error"]["line"] == 2
    for raw in [b'{"id":1,"id":2}', b'{"a":"\\ud801"}', b'{"a":"\xff"}', b'{"a":"\\u0000"}']:
        run("upsert","--file","-",raw=raw,code=2)
    run("upsert","--file","-",raw=b"{}\n"*1001,code=2)
    assert rev == revision()
    run("show", "first", code=3)
    print("Validation, atomic batches, search and pagination passed", flush=True)
    (root/a).write_text("edited")
    stale = run("search", "drag", "--path", a)
    assert len(stale["warnings"][0]["blockIds"]) == 2
    assert all("summary" not in hit for hit in stale["hits"])
    projected = run("search","drag","--path",a,"--select","scripts")
    assert projected["hits"] == [{"status":"deprecated","changedPaths":[a]}] * 2
    assert projected["warnings"] == stale["warnings"]
    batch = run("show","--ids",",".join(batch_ids))
    assert all(entry["changedPaths"] == [a] for entry in batch["blocks"])
    assert set(batch["warnings"][0]["blockIds"]) == set(batch_ids)
    versions = files(run("changes"))
    assert (root/a).read_text() == "edited"
    grid["description"] = "Edited placement."
    world["description"] = "Edited map drop."
    upload(grid, inspected=versions)
    review(versions, code=4)
    upload(world, inspected=versions)
    review(versions)
    checkpoint()
    assert not run("search", "drag", "--path", a)["warnings"]
    (root/a).write_text("changed twice")
    old = files(run("changes"))
    (root/a).write_text("updated placement")
    review(old,code=4)
    versions = files(run("changes"))
    assert (root/a).read_text() == "updated placement"
    upload(grid,world,inspected=versions)
    review(versions)
    checkpoint()
    print("Shared-file receipts and stale versions passed", flush=True)
    graph = run("debug","--id",grid["id"])
    assert graph["nodeCount"] == 3 and graph["edgeCount"] == 2
    inspect_png(root / graph["images"][0])
    empty = run("debug","--feature","missing")
    assert empty["nodeCount"] == 0
    inspect_png(root / empty["images"][0])
    assert str(graph["revision"]) == revision()
    long_block = dict(grid,id="long",description=("W"*31+"\n")*512)
    upload(long_block)
    large = run("debug","--id","long")
    assert len(large["images"]) >= 2
    for image in large["images"]:
        inspect_png(root / image)
    run("remove","long")
    moved = "src/moved.txt"
    (root/a).rename(root/moved)
    changes = run("changes")
    assert sorted(f["kind"] for f in changes["files"]) == ["added","deleted"]
    assert (root/moved).read_text() == "updated placement"
    grid["scripts"] = [moved]
    grid["keywords"] = ["placement"]
    world["scripts"] = [moved,b]
    versions = files(changes)
    upload(grid,world,inspected=versions)
    assert not run("related",a)["ids"]
    assert len(run("related",moved)["ids"]) == 2
    review(versions)
    checkpoint()
    assert not run("search","Kéo")["hits"]
    occupied = dict(grid,id="player.grid")
    upload(occupied)
    rev = revision()
    run("rename","inventory","player","--scope","namespace","--if-revision",rev,code=4)
    assert rev == revision()
    run("remove",occupied["id"])
    assert run("rename","inventory","player","--scope","namespace","--feature","User inventory",
               "--if-revision",revision())["renamed"] == 2
    run("show","inventory.grid",code=3)
    assert run("show","player.grid")["block"]["feature"] == "User inventory"
    assert run("show","inventory_backup")["status"] == "verified"
    checkpoint()
    print("Graph, moved paths, obsolete terms and namespace migration passed", flush=True)
    with subprocess.Popen([exe,"serve","--stdio","--root",root],stdout=subprocess.PIPE,stdin=subprocess.PIPE) as server:
        def send(line):
            server.stdin.write(line+b"\n")
            server.stdin.flush()
            return json.loads(server.stdout.readline())
        assert send(b"{")["id"] is None
        request = encode(dict(id=4,method="status",params={}))
        rev = send(request)["result"]["revision"]
        assert send(encode(dict(id=5,method="lint",params={"blocks":lint_rows})))["result"] == lint
        selected = send(encode(dict(id=6,method="search",params={"query":"inventory","select":["scripts"]})))
        assert selected["result"] == run("search","inventory","--select","scripts")
        player_ids = ["player.world-drop","player.grid"]
        shown = send(encode(dict(id=7,method="show",params={"ids":player_ids})))
        assert shown["result"] == run("show","--ids",",".join(player_ids))
        def write(i):
            cmd = [exe,"remove",["player.grid","player.world-drop"][i],"--root",root,"--json","--if-revision",str(rev)]
            return subprocess.run(cmd,capture_output=True).returncode
        with concurrent.futures.ThreadPoolExecutor(2) as workers:
            assert sorted(workers.map(write,[0,1])) == [0,4]
        before = run("search","inventory")
        assert rev+1 == send(request)["result"]["revision"]
        with open_reader(root/".logictool/index.bin") as f:
            with mmap.mmap(f.fileno(),0,access=mmap.ACCESS_READ) as pinned:
                snapshot = pinned[:]
                assert run("compact")["revision"] == rev+1
                assert pinned[:] == snapshot
        assert send(request)["result"]["revision"] == rev+1
        assert before == run("search","inventory")
        server.stdin.close()
        assert server.wait(timeout=5) == 0
    for i in range(40):
        extra["description"] = "Updated " + str(i)
        run("upsert","--file","-",rows=[extra])
    assert run("show",extra["id"])["block"] == dict(extra, memories=[])
    old = run("status")
    run("remove",extra["id"])
    path = root / ".logictool/index.bin"
    data = bytearray(path.read_bytes())
    slot = max((0,4096),key=lambda i:int.from_bytes(data[i+16:i+24],"little"))
    data[slot+12] ^= 1
    path.write_bytes(data+b"torn")
    assert run("status") == old
    data[4096-slot+12] ^= 1
    path.write_bytes(data)
    run("init",code=5)
    assert path.read_bytes() == data
    print("Concurrent writers, server recovery, compaction and torn slots passed",flush=True)


def behavior_memories(root):
    git(root, "init", "-q")
    (root/"item.d").write_text("item")
    call(root, "init")
    row = block("inventory.item", ["item.d"])
    call(root, "upsert", "--file", "-", rows=[row])
    initial = call(root, "show", row["id"])
    assert initial["block"]["memories"] == []

    memory = dict(key="DROP-KEEPS-ITEM", description="If spawning fails, keep the item.")
    saved = dict(row, memories=[memory])
    revision = str(initial["revision"])
    call(root, "upsert", "--file", "-", "--if-revision", revision, rows=[saved])
    call(root, "upsert", "--file", "-", "--if-revision", revision, rows=[row], code=4)
    call(root, "lint", "--file", "-", rows=[dict(row, memories=[memory, memory])], code=2)
    changed = dict(row, description="Spawn the item before removing it.")
    refresh = call(root, "upsert", "--file", "-", rows=[changed])
    assert call(root, "related", "item.d")["ids"] == [row["id"]]
    assert call(root, "show", "--ids", row["id"])["blocks"][0]["block"] == dict(changed, memories=[memory])

    new_id = "inventory.world-item"
    call(root, "rename", row["id"], new_id, "--if-revision", str(refresh["revision"]))
    call(root, "compact")
    opened = call(root, "show", new_id)
    assert opened["block"]["memories"] == [memory]
    edited = dict(memory, description="If spawning fails, keep the item in its original slot.")
    call(root, "upsert", "--file", "-", rows=[dict(opened["block"], memories=[edited])])
    assert call(root, "show", new_id)["block"]["memories"] == [edited]
    call(root, "upsert", "--file", "-", rows=[dict(opened["block"], memories=[])])
    assert call(root, "show", new_id)["block"]["memories"] == []
    print("Behavior memories passed", flush=True)


def history(root, source):
    def check():
        scan = call(root,"changes")
        if scan["files"]:
            for f in scan["files"]:
                if f["kind"]!="deleted":
                    (root/f["path"]).read_bytes()
            call(root,"review","--file","-","--if-revision",str(scan["revision"]),rows=files(scan))
        empty = call(root,"changes")
        assert not empty["files"]
        call(root,"checkpoint","--if-revision",str(empty["revision"]))
        return {row["path"] for row in scan["files"]}

    source.mkdir()
    root.mkdir()
    git(source,"init","-q")
    git(source,"config","user.name","LogicTool Acceptance")
    git(source,"config","user.email","acceptance@example.invalid")
    readme = source/"README.md"
    readme.write_bytes(b"Initial contents\n")
    (source/".gitignore").write_bytes(b"/.logictool/\n/temp/\n")
    git(source,"add","README.md",".gitignore")
    git(source,"commit","-qm","Add README")
    initial = git(source,"rev-parse","HEAD").decode()
    readme.write_bytes(b"Updated contents\n")
    git(source,"add","README.md")
    git(source,"commit","-qm","Update README")

    git(root,"init","-q")
    call(root,"init")
    check()
    git(root,"fetch","-q",str(source),"HEAD")
    git(root,"switch","--quiet","--detach","FETCH_HEAD")
    assert "README.md" in check()
    readme = root/"README.md"
    original = readme.read_bytes()
    readme.write_bytes(original+b"\nextra\n")
    assert check() == {"README.md"}
    readme.write_bytes(original)
    assert check() == {"README.md"}
    git(root,"switch","--quiet","--detach",initial)
    assert "README.md" in check()
    git(root,"switch","--quiet","--detach","FETCH_HEAD")
    assert "README.md" in check()
    assert not git(root,"status","--porcelain")
    print("First checkout, committed history and dirty-to-clean revert passed",flush=True)


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(dir=project/"temp",prefix="acceptance-") as folder:
        repo = Path(folder)
        git(repo, "init","-q")
        root = repo / "test project"
        root.mkdir()
        exercise(root)
    with tempfile.TemporaryDirectory(dir=project/"temp",prefix="memories-") as folder:
        behavior_memories(Path(folder))
    with tempfile.TemporaryDirectory(dir=project/"temp",prefix="history-") as folder:
        fixture = Path(folder)
        history(fixture/"checkout", fixture/"source")
