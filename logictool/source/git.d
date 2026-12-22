module git;
import memory;
import platform.os;
import block;
import json;

private string trimLine(string s)
{
    while (s.length && (s[$-1] == '\n' || s[$-1] == '\r')) s = s[0 .. $-1];
    return s;
}
private noreturn gitError(Output result)
{
    auto message = trimLine(result.diagnostic);
    fail("GIT_ERROR", message.length && validUtf8(message) ? message : "Git failed to enumerate the project.");
}
private string checkedGit(string[] args...)
{
    auto result = runGit(args);
    if (result.code) gitError(result);
    return result.data;
}
private bool contains(string s, string needle)
{
    foreach (i; 0 .. s.length) if (starts(s[i .. $],needle)) return true;
    return false;
}
void discover()
{
    auto probe = runGit("rev-parse","--show-toplevel");
    if (probe.code) initializeWorktree(probe);
    checkedGit("ls-files","--cached","-z","--",".logictool/index.bin");
    currentHead();
}
private void initializeWorktree(Output probe)
{
    if (!contains(probe.diagnostic,"not a git repository") || contains(probe.diagnostic,"Permission denied"))
        gitError(probe);
    string parent = root;
    while (parent.length >= 3)
    {
        uint attr = GetFileAttributesW(nativePath(join(parent,"/.git")));
        auto e = GetLastError();
        if (attr != uint.max || (e != 2 && e != 3)) gitError(probe);
        size_t i = parent.length;
        while (i && parent[i-1] != '/') i--;
        if (i <= 3) break;
        parent = parent[0 .. i-1];
    }
    checkedGit("init","--quiet");
    checkedGit("rev-parse","--show-toplevel");
}
string currentHead()
{
    auto head = runGit("rev-parse","--verify","--quiet","HEAD^{commit}");
    if (!head.code) return trimLine(head.data);
    if (head.code != 1) gitError(head);
    auto name = trimLine(checkedGit("symbolic-ref","-q","HEAD"));
    auto refCheck = runGit("show-ref","--verify","--quiet",name);
    if (refCheck.code != 1) gitError(refCheck);
    return "unborn";
}
string nextPath(ref string data)
{
    size_t n;
    while (n < data.length && data[n]) n++;
    if (!n || n == data.length || !validUtf8(data[0 .. n])) fail("GIT_ERROR","Invalid Git path output.");
    auto path = data[0 .. n];
    data = data[n+1 .. $];
    return path;
}
struct GitState
{
    bool dirty, conflict;
}
alias Candidates = Map!GitState;
private void includeDirty(ref Candidates paths, string path, bool conflict)
{
    auto state = &paths.entry(path);
    state.dirty = true;
    state.conflict |= conflict;
}
private void addCandidate(ref Candidates paths, string path, string prefix, bool conflict)
{
    if (!starts(path,prefix)) return;
    path = path[prefix.length .. $];
    if (!path.length || path[$-1] == '/' || excluded(path)) return;
    path = normalize(path);
    paths.includeDirty(path,conflict);
    auto actual = canonicalFile(path);
    if (actual.length && actual != path) paths.includeDirty(actual,conflict);
}
Candidates worktree()
{
    Candidates paths;
    auto prefix = trimLine(checkedGit("rev-parse","--show-prefix"));
    auto data = checkedGit("status","--porcelain=v1","-z","--untracked-files=all","--",".");
    while (data.length)
    {
        if (data.length < 4 || data[2] != ' ') fail("GIT_ERROR","Invalid Git status.");
        auto xy = data[0 .. 2];
        data = data[3 .. $];
        bool conflict = xy[0]=='U' || xy[1]=='U' || xy=="DD" || xy=="AA";
        addCandidate(paths,nextPath(data),prefix,conflict);
        if (xy[0]=='R' || xy[1]=='R' || xy[0]=='C' || xy[1]=='C')
            addCandidate(paths,nextPath(data),prefix,conflict);
    }
    return paths;
}
void includeFiles(ref Candidates paths, string oldHead, string head, ref bool full)
{
    string names;
    if (!oldHead.length) full = true;
    if (!full && oldHead != head)
    {
        if (oldHead == "unborn" || head == "unborn") full = true;
        else
        {
            auto diff = runGit("diff","--relative","--name-only","--no-renames","-z",oldHead,"HEAD","--",".");
            if (diff.code) full = true;
            else names = diff.data;
        }
    }
    if (full) names = checkedGit("ls-files","--cached","--others","--exclude-standard","-z","--",".");
    while (names.length)
    {
        auto path = nextPath(names);
        if (path[$-1] == '/' || excluded(path)) continue;
        auto name = normalize(path);
        paths.entry(name);
        auto actual = canonicalFile(name);
        if (actual.length && actual != name) paths.entry(actual);
    }
}
void pathQuery(ref Map!bool paths, bool conflicts)
{
    if (!paths.count) return;
    if (conflicts)
    {
        matchPaths(paths,checkedGit("ls-files","-z","--unmerged","--","."),true);
        return;
    }
    Vec!string args;
    args.add("ls-files");
    args.add("-z");
    args.add("--cached");
    args.add("--others");
    args.add("--exclude-standard");
    args.add("--");
    auto fixed = args.length;
    size_t bytes;
    foreach (ref e; paths.slots)
    {
        if (!e.key.length) continue;
        args.add(e.key);
        bytes += e.key.length+3;
        if (bytes >= 18000 || args.length-fixed >= 500)
        {
            matchPaths(paths,checkedGit(args.items),false);
            args.length = fixed;
            bytes = 0;
        }
    }
    if (args.length > fixed) matchPaths(paths,checkedGit(args.items),false);
    foreach (ref e; paths.slots)
    {
        if (!e.key.length || e.value || !regular(e.key)) continue;
        matchPaths(paths,checkedGit("ls-files","--cached","-z","--","."),false);
        break;
    }
}
private void matchPaths(ref Map!bool paths, string data, bool conflicts)
{
    while (data.length)
    {
        auto path = nextPath(data);
        if (conflicts)
        {
            size_t i;
            while (i < path.length && path[i] != '\t') i++;
            if (i+1 >= path.length) fail("GIT_ERROR","Invalid unmerged path.");
            path = path[i+1 .. $];
        }
        if (path[$-1] == '/' || excluded(path)) continue;
        if (conflicts)
            if (auto found = paths.get(path)) *found = true;
        auto actual = canonicalFile(normalize(path));
        if (actual.length)
            if (auto found = paths.get(actual)) *found = true;
    }
}
