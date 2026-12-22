import argparse
import json
import os
import subprocess
from pathlib import Path
import tempfile

from acceptance import block, call, exe, files, git, inspect_png, project


def revision(root):
    return str(call(root,"status")["revision"])


def write_blocks(root, blocks, inspected=None, code=0):
    args = ["upsert","--file","-","--if-revision",revision(root)]
    if inspected:
        path = root/"temp"/"inspected.jsonl"
        path.write_text("".join(json.dumps(row)+"\n" for row in inspected),encoding="utf8")
        args.extend(["--inspected",path])
    return call(root,*args,rows=blocks,code=code)


def review(root, rows, code=0):
    return call(root,"review","--file","-","--if-revision",revision(root),rows=rows,code=code)


def ready(root):
    scan = call(root,"changes")
    assert not scan["files"],scan
    result = call(root,"checkpoint","--if-revision",str(scan["revision"]))
    assert result["state"] == "ready"


def fixture(root, path="Item.txt", reviewed=True):
    source = root/path
    source.parent.mkdir(parents=True,exist_ok=True)
    source.write_text("Alpha")
    rows = files(call(root,"changes"))
    item = dict(block("items",[path]),description=source.read_text())
    assert write_blocks(root,[item])["inserted"] == 1
    if reviewed:
        review(root,rows)
        ready(root)
    return source,item


def check_pending(root, path):
    for flags in [[],["--full"]]:
        scan = call(root,"changes",*flags)
        assert any(row["path"] == path for row in scan["files"]),scan
    result = call(root,"checkpoint","--if-revision",revision(root),code=4)
    assert result["error"]["code"] == "FILES_CHANGED"
    assert call(root,"show","items")["status"] == "deprecated"
    hit = call(root,"search","items")["hits"][0]
    assert hit["status"] == "deprecated" and "summary" not in hit


def refresh(root, source, item):
    rows = files(call(root,"changes"))
    item = dict(item,description=source.read_text(),scripts=[source.relative_to(root).as_posix()])
    write_blocks(root,[item],rows)
    review(root,rows)
    ready(root)
    assert call(root,"show","items")["status"] == "verified"
    hit = call(root,"search","items")["hits"][0]
    assert hit["status"] == "verified" and hit["summary"] == source.read_text()


def interrupted(root):
    source,item = fixture(root)
    source.write_text("Beta")
    rows = files(call(root,"changes"))
    write_blocks(root,[dict(item,description=source.read_text())],rows)
    source.write_text("Alpha")
    check_pending(root,source.name)
    review(root,files(call(root,"changes")),code=4)
    refresh(root,source,item)


def overwritten(root):
    source,item = fixture(root)
    source.write_text("Beta")
    rows = files(call(root,"changes"))
    write_blocks(root,[dict(item,description=source.read_text())],rows)
    call(root,"compact")
    write_blocks(root,[item])
    call(root,"compact")
    review(root,rows,code=4)
    check_pending(root,source.name)
    refresh(root,source,item)


def initial(root):
    source,item = fixture(root,reviewed=False)
    source.write_text("Beta")
    review(root,files(call(root,"changes")),code=4)
    check_pending(root,source.name)
    refresh(root,source,item)


def case_only(root):
    source,item = fixture(root,"Folder/Item.txt")
    for old,new in [("Folder/Item.txt","Folder/item.txt"),("Folder/item.txt","folder/item.txt")]:
        if Path(old).parent == Path(new).parent and Path(old).name != Path(new).name:
            source.rename(root/new)
        else:
            source.parent.rename((root/new).parent)
        source = root/new
        check_pending(root,old)
        for flags in [[],["--full"]]:
            rows = call(root,"changes",*flags)["files"]
            mapping = {row["path"]:(row["kind"],row["blockIds"]) for row in rows}
            assert mapping == {old:("deleted",["items"]),new:("added",[])},mapping
        write_blocks(root,[dict(item,scripts=[old])],code=2)
        refresh(root,source,item)
        assert call(root,"related",old)["ids"] == []
        assert call(root,"related",new)["ids"] == ["items"]


def tracked_case(root):
    git(root,"init","-q")
    git(root,"fetch","-q",str(project),"HEAD")
    git(root,"switch","--quiet","--detach","FETCH_HEAD")
    call(root,"init")
    rows = files(call(root,"changes"))
    for row in rows:
        (root/row["path"]).read_bytes()
    item = block("items",["README.md"])
    write_blocks(root,[item])
    review(root,rows)
    ready(root)
    source = root/"readme.md"
    (root/"README.md").rename(source)
    check_pending(root,"README.md")
    item["scripts"] = [source.name]
    rows = files(call(root,"changes"))
    assert {row["path"] for row in rows} == {"README.md","readme.md"}
    source.read_bytes()
    write_blocks(root,[item],rows)
    review(root,rows)
    ready(root)
    source.write_text("Updated after rename")
    check_pending(root,source.name)
    refresh(root,source,item)


def git_paths(root):
    folder = root/"nested"
    folder.mkdir()
    git(folder,"init","-q")
    (folder/"ignored.txt").write_text("child")
    (root/"temp").rename(root/"Temp")
    (root/"dist").write_text("ordinary source")
    (root/"src").mkdir()
    (root/"src"/".dub").write_text("file")
    (root/"src"/"temp").mkdir()
    (root/"src"/"temp"/"ok.txt").write_text("nested directory")
    for flags in [[],["--full"]]:
        env = dict(os.environ,GIT_TRACE="1",GIT_TRACE_PERFORMANCE="1")
        rows = call(root,"changes",*flags,env=env)["files"]
        assert [f["path"] for f in rows] == ["dist","src/.dub","src/temp/ok.txt"],rows
    review(root,files({"files":rows}))
    ready(root)
    call(root,"debug")
    assert not call(root,"changes")["files"]


def damaged(root):
    (root.parent/".git"/"index").write_bytes(b"broken")
    assert call(root,"init",code=6)["error"]["code"] == "GIT_ERROR"
    assert call(root,"status")["state"] == "missing"
    assert not (root/".git").exists()


def long_paths(root):
    folder = root/("Đ" + "x"*(221-len(str(root))))
    folder.mkdir()
    assert call(folder,"init")["revision"] == 1
    fixture(folder,"source-code-with-a-long-name.txt")
    call(folder,"compact")
    result = call(folder,"debug")
    assert (folder/result["images"][0]).is_file()
    assert [p.name for p in (folder/"temp"/"logictool").iterdir()] == ["index.lock"]


def graph_routes(root):
    _,item = fixture(root)
    write_blocks(root,[dict(item,id="other",feature="Demo")])
    result = call(root,"debug")
    assert result["nodeCount"] == 3 and result["edgeCount"] == 2
    w,h,pixels = inspect_png(root/result["images"][0])
    stride = w*3+1
    def rgb(x,y):
        i = y*stride+1+x*3
        return pixels[i:i+3]
    teal = bytes.fromhex("076f6a")
    left = 752
    right = w-768
    assert right > left+194
    assert any(rgb(left,y) == rgb(right-1,y) == teal and rgb((left+right)//2,y-10) == teal
               for y in range(125,h))
    scripts = [f"file-{n}.txt" for n in range(12)]
    for name in scripts:
        (root/name).write_text(name)
    rows = files(call(root,"changes"))
    write_blocks(root,[dict(item,id="other",feature="A",scripts=scripts),
                       dict(item,id="middle",feature="B",scripts=["Item.txt"]),
                       dict(item,id="items",feature="C",scripts=scripts[::-1])])
    review(root,rows)
    ready(root)
    result = call(root,"debug")
    assert result["nodeCount"] == 15 and result["edgeCount"] == 24
    w,h,pixels = inspect_png(root/result["images"][0])
    stride = w*3+1
    bridges = [y for y in range(90,165) if rgb(w//2,y) != bytes.fromhex("eff3f7")]
    assert len(bridges) == 24


def diagnostics(root):
    too_many = call(root,"upsert","--file","-",raw=b"{}\n"*1001,code=2)
    assert too_many["error"]["line"] == 1001,too_many
    assert too_many["error"]["code"] == "BATCH_TOO_LARGE"
    first = json.dumps(block("ok",["a"])).encode()
    bad = b'{"id":8,"method":"upsert","params":{"blocks":[' + first + b',{"id":"a","id":"b"}]}}'
    invalid = b'{"id":"x","method":"review","params":{"files":[{"path":"\xff"}]}}'
    over = b'{"id":10,"method":"upsert","params":{"blocks":[' + b'{} ,'*1000 + b'{}]}}'
    good = b'{"id":11,"method":"status","params":{}}'
    result = subprocess.run([exe,"serve","--stdio","--root",root],check=True,capture_output=True,
                            input=b"\n".join([bad,invalid,over,good]),timeout=20)
    a,b,c,d = map(json.loads,result.stdout.splitlines())
    assert (a["id"],a["error"]["index"]) == (8,1)
    assert (b["id"],b["error"]["index"]) == ("x",0)
    assert (c["id"],c["error"]["index"]) == (10,1000)
    assert d["id"] == 11 and d["result"]["revision"] == 1


def dense(root):
    path = root/"a.txt"
    path.write_text("dataset")
    assert path.read_text() == "dataset"
    review(root,files(call(root,"changes")))
    alphabet = "0123456789abcdefghijklmnopqrstuvwxyz"

    def token(n):
        return "".join(alphabet[n//(36**power)%36] for power in (3,2,1,0))

    def make(i):
        words = " ".join(token(j) for j in range(i*1600,(i+1)*1600))
        return dict(block("a."+str(i),[path.name]),description=words)

    rows = [make(i) for i in range(1000)]
    raw = b"".join(json.dumps(row,separators=(",",":")).encode()+b"\n" for row in rows)
    assert len(raw) == 8115890
    before = int(revision(root))
    result = call(root,"upsert","--file","-",raw=raw)
    assert result["inserted"] == 1000 and result["revision"] == before+1
    ready(root)
    previous = revision(root)
    assert call(root,"compact")["revision"] == int(previous)
    renamed = call(root,"rename","a","b","--scope","namespace","--if-revision",previous)
    assert renamed["renamed"] == 1000 and renamed["revision"] == int(previous)+1
    for i in (0,81,499,999):
        hits = call(root,"search",token(i*1600+400))["hits"]
        assert [hit["id"] for hit in hits] == ["b."+str(i)],hits
        assert call(root,"show","b."+str(i))["block"]["description"] == rows[i]["description"]
    call(root,"show","a.999",code=3)
    assert [p.name for p in (root/"temp"/"logictool").iterdir()] == ["index.lock"]


def exercise(check):
    with tempfile.TemporaryDirectory(dir=project/"temp",prefix="regression-") as folder:
        repo = Path(folder)
        git(repo,"init","-q")
        root = repo/"Example"
        root.mkdir()
        if check not in (damaged,tracked_case):
            call(root,"init")
        check(root)
        print(check.__name__,"passed",flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("checks",nargs="*")
    args = parser.parse_args()
    for check in [interrupted,overwritten,initial,case_only,tracked_case,git_paths,
                  damaged,long_paths,graph_routes,diagnostics,dense]:
        if not args.checks or check.__name__ in args.checks:
            exercise(check)
