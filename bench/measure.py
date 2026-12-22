import argparse
import ctypes
import json
import os
from pathlib import Path
import platform
import re
import statistics
import subprocess
import tempfile
import time

from acceptance import exe, project, git, encode, call, files

seed = 20261222


def record(n):
    bucket = (n*7919 + seed) % 10007
    return dict(id=f"item.{n:07}",feature="Inventory",title="Move item",
                description=f"Move object into slot {bucket}.",
                keywords=["common", f"tag{bucket}"],scripts=[f"src/{n%32}.txt"])


class Server:
    def __init__(self, path, profile=False):
        self.profile = profile
        self.times = []
        self.proc = subprocess.Popen([exe, "serve", "--stdio", "--root", path],
                                     stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                     stderr=subprocess.PIPE if profile else None,
                                     env=dict(os.environ,LOGICTOOL_PROFILE="1" if profile else "0"))
        self.index = 0

    def send(self, method, **params):
        self.index += 1
        self.proc.stdin.write(encode(dict(id=self.index,method=method,params=params))+b"\n")
        self.proc.stdin.flush()
        value = json.loads(self.proc.stdout.readline())
        assert "result" in value, value
        if self.profile and method == "search":
            pair = self.proc.stderr.readline().split()
            self.times.append([int(field.split(b"=")[1])/1000 for field in pair])
        return value["result"]

    def peak(self):
        buffer = ctypes.create_string_buffer(80)
        assert ctypes.windll.psapi.GetProcessMemoryInfo(ctypes.c_void_p(int(self.proc._handle)),buffer,80)
        return int.from_bytes(buffer[8:16],"little")

    def close(self):
        self.proc.stdin.close()
        assert self.proc.wait(timeout=30) == 0


def quantiles(samples):
    return dict(p50_ms=round(statistics.median(samples),3),
                p95_ms=round(sorted(samples)[int(.95*len(samples)-.000001)],3))


def latency(function, repeats):
    samples = []
    for _ in range(repeats):
        start = time.perf_counter()
        function()
        samples.append((time.perf_counter()-start)*1000)
    return quantiles(samples)


def reference(size, queries, updates):
    tokens = {name:set(q.split()) for name,q in queries.items()}
    hits = {name:[] for name in queries}
    word = re.compile("[a-z0-9]+")
    for i in range(1,size):
        b = updates.get(i) or record(i)
        weights = {}
        for field, weight in [("description",1),("feature",4),("keywords",6),("title",8),("id",10)]:
            value = " ".join(b[field]) if field == "keywords" else b[field]
            for token in word.findall(value.lower()):
                weights[token] = weight
        for name,terms in tokens.items():
            if all(t in weights for t in terms):
                pair = (-sum(weights[t] for t in terms),b["id"])
                best = hits[name]
                if len(best)<10 or pair < best[-1]:
                    best.append(pair)
                    best.sort()
                    del best[10:]
    return {k:[pair[1] for pair in v] for k,v in hits.items()}


def benchmark(root,size,repeats):
    git(root, "init","-q")
    src = root / "src"
    src.mkdir()
    for i in range(32):
        (src/f"{i}.txt").write_text(f"source {i}")
    server = Server(root,profile=True)
    try:
        server.send("init")
        scan = server.send("changes")
        server.send("review",files=files(scan),ifRevision=scan["revision"])
        start = time.perf_counter()
        for n in range(0,size,1000):
            result = server.send("upsert",blocks=[record(i) for i in range(n,min(size,n+1000))])
            assert result["inserted"] == min(1000,size-n)
            if (n+1000)%100000 == 0:
                print(f"Imported {n+1000} in {time.perf_counter()-start:.1f} seconds",flush=True)
        rate = size/(time.perf_counter()-start)
        updates = {i:dict(record(i),title="Common move") for i in range(1, min(101,size))}
        server.send("upsert",blocks=list(updates.values()))
        revision = server.send("remove",id=record(0)["id"])["revision"]
        server.send("checkpoint",ifRevision=revision)
        rare = record(size//2)["keywords"][1]
        queries = dict(common="common",rare=rare,mixed=f"common {rare}",miss="unmatched")
        expected = reference(size,queries,updates)
        def validate():
            for name,q in queries.items():
                found = server.send("search",query=q)
                assert not found["warnings"] and [h["id"] for h in found["hits"]] == expected[name],found
        validate()
        print(f"Verified {size} by exhaustive scan",flush=True)
        tests = dict(status=("status",{}),exact=("show",dict(id=record(size//2)["id"])),
                     reverse=("related",dict(path="src/1.txt")))
        tests.update({name:("search",dict(query=q)) for name,q in queries.items()})
        samples = {}
        for name,(method,params) in tests.items():
            def fresh():
                s = Server(root)
                try:
                    s.send(method,**params)
                finally:
                    s.close()
            server.times.clear()
            samples[name] = dict(cli=latency(lambda:call(root,method,*params.values()),repeats),
                                 new_server=latency(fresh,repeats),
                                 warm=latency(lambda:server.send(method,**params),repeats))
            if server.times:
                ranking,freshness = zip(*server.times)
                samples[name].update(ranking=quantiles(ranking),freshness=quantiles(freshness))
        start = time.perf_counter()
        compact = server.send("compact")
        seconds = time.perf_counter()-start
        validate()
        return dict(blocks=size,seed=seed,hardware=platform.processor(),cores=os.cpu_count(),
                    compiler=subprocess.check_output(["dmd","--version"],text=True).splitlines()[0],
                    flags="-m64 -betterC -O -release -inline -i",os=platform.platform(),
                    cache="OS cache retained, CLI and new server include process startup and exit",
                    runs=repeats,blocks_per_second=round(rate),peak_working_set=server.peak(),
                    bytes_per_live_block=round(compact["bytesAfter"]/(size-1),2),
                    compact_seconds=round(seconds,3),sizes=compact,latency=samples)
    finally:
        server.close()


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("sizes",nargs="*",type=int,default=[10000,100000,1000000])
    parser.add_argument("--runs",type=int,default=20)
    args = parser.parse_args()
    for size in args.sizes:
        with tempfile.TemporaryDirectory(dir=project/"temp",prefix="measure-") as directory:
            report = benchmark(Path(directory),size,args.runs)
            output = project/f"temp/benchmark-{size}.json"
            output.write_text(json.dumps(report,indent=2))
            print(output,flush=True)
