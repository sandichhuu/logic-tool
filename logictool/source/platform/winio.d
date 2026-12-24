module platform.winio;
public import platform.windows : Handle;
import platform.windows;
import platform.paths;
import memory;

__gshared string root, stage;
__gshared Wide stagePath;
__gshared Vec!Handle handles;
__gshared Vec!Wide scratch;
private __gshared Vec!(void*) views;

void unmapLastFile() { UnmapViewOfFile(views.data[--views.length]); }

Handle own(Handle h)
{
    if (!h || h == invalid) fail("IO_ERROR", "Cannot open native handle.");
    handles.add(h);
    return h;
}
void close(Handle h)
{
    foreach_reverse (i; 0 .. handles.length)
        if (handles.data[i] == h)
        {
            CloseHandle(h);
            handles.data[i] = handles.data[--handles.length];
            return;
        }
}
void cleanup()
{
    foreach (v; views.items) UnmapViewOfFile(v);
    foreach (h; handles.items) CloseHandle(h);
    foreach (p; scratch.items) DeleteFileW(p);
    if (stagePath) RemoveDirectoryW(stagePath);
    handles = handles.init;
    scratch = scratch.init;
    views = views.init;
    stagePath = null;
    stage = gitPath = null;
}
string utf8(Wide p, int n = -1)
{
    auto len = WideCharToMultiByte(65001, 128, p, n, null, 0, null, null);
    if (!len) invalidInput("Invalid UTF-16.");
    auto data = alloc!char(len);
    WideCharToMultiByte(65001, 128, p, n, data.ptr, len, null, null);
    return cast(string)data[0 .. n == -1 ? len - 1 : len];
}
wchar[] utf16(string s)
{
    if (!s.length) return alloc!wchar(1);
    auto data = alloc!wchar(s.length+1);
    int n = MultiByteToWideChar(65001, 8, s.ptr, cast(int)s.length, data.ptr, cast(int)s.length);
    if (!n) invalidInput("Invalid UTF-8.");
    data[n] = 0;
    return data[0 .. n+1];
}
wchar* wide(string s) { return utf16(s).ptr; }
string[] arguments()
{
    int count;
    auto argv = CommandLineToArgvW(GetCommandLineW(), &count);
    if (!argv || count < 1) ExitProcess(2);
    auto args = alloc!string(count-1);
    foreach (i, ref arg; args) arg = utf8(argv[i+1]);
    LocalFree(argv);
    return args;
}
string absolute(string path)
{
    auto w = alloc!wchar(32768);
    uint n = GetFullPathNameW(wide(path), 32768, w.ptr, null);
    if (!n || n >= 32768) invalidInput("Invalid root directory.");
    auto result = slashes(utf8(w.ptr, n));
    while (result.length > 3 && result[$-1] == '/') result = result[0 .. $-1];
    return result;
}
string local(string path) { return join(root, root[$-1] == '/' ? "" : "/", path); }
wchar* nativePath(string path)
{
    if (path.length < 248) return wide(path);
    auto name = absolute(path);
    auto extended = starts(name,"//") ? join("\\\\?\\UNC\\",name[2 .. $]) : join("\\\\?\\",name);
    auto data = utf16(extended);
    foreach (ref c; data) if (c == '/') c = '\\';
    return data.ptr;
}
uint attributes(string path)
{
    auto mark = used;
    auto flags = GetFileAttributesW(nativePath(path));
    auto e = GetLastError();
    used = mark;
    if (flags == uint.max && e != 2 && e != 3)
        fail("IO_ERROR", join("Cannot inspect ", path, " (", decimal(e), ")."));
    return flags;
}
uint namedAttributes(string path, out string spelling)
{
    FindData item;
    auto h = FindFirstFileW(nativePath(path),&item);
    if (h == invalid)
    {
        auto e = GetLastError();
        if (e == 2 || e == 3 || e == 267) return uint.max;
        fail("IO_ERROR",join("Cannot inspect ",path," (",decimal(e),")."));
    }
    FindClose(h);
    spelling = utf8(item.name.ptr);
    return item.flags;
}
void directory(string path)
{
    auto p = nativePath(path);
    if (!CreateDirectoryW(p, null) && GetLastError() != 183)
        fail("IO_ERROR", join("Cannot create ", path));
    if ((attributes(path) & 0x410) != 16)
        fail("IO_ERROR", join("Unsafe directory ", path));
}
string uniqueRun(string parent, string prefix = "")
{
    auto name = join(parent, "/", prefix, decimal(GetCurrentProcessId()), "-", decimal(GetTickCount64()));
    foreach (i; 0 .. 1024)
    {
        auto path = i ? join(name, "-", decimal(i)) : name;
        if (CreateDirectoryW(nativePath(local(path)), null)) return path;
        if (GetLastError() != 183) break;
    }
    fail("IO_ERROR", "Cannot create staging directory.");
}
string staging(string name)
{
    if (!stage.length)
    {
        directory(local("temp"));
        directory(local("temp/logictool"));
        stage = local(uniqueRun("temp/logictool"));
        stagePath = nativePath(stage);
    }
    auto path = join(stage, "/", name);
    scratch.add(nativePath(path));
    return path;
}
void publish(string from, string to)
{
    auto source = nativePath(from);
    if (MoveFileExW(source, nativePath(to), 9)) return;
    auto h = own(CreateFileW(source,0x10000,7,null,3,128,null));
    auto target = utf16(to);
    foreach (ref c; target) if (c == '/') c = '\\';
    Buffer renameInfo;
    renameInfo.integer(3,8);
    renameInfo.integer(0,8);
    renameInfo.integer((target.length-1)*2);
    renameInfo.add(cast(string)target);
    renameInfo.integer(0);
    if (!SetFileInformationByHandle(h,22,renameInfo.bytes.data.ptr,cast(uint)renameInfo.length))
        fail("IO_ERROR",join("Cannot atomically publish ",to," (",decimal(GetLastError()),")."));
    close(h);
}
void lockWriter()
{
    directory(local("temp"));
    directory(local("temp/logictool"));
    auto path = local("temp/logictool/index.lock");
    auto h = CreateFileW(nativePath(path), 0xc0000000, 0, null, 4, 0x200080, null);
    if (h == invalid && GetLastError() == 32) fail("BUSY", "Another writer holds the index lock.");
    own(h);
}
Handle openFile(string path, bool write = false, bool create = false, bool optional = false)
{
    auto h = CreateFileW(nativePath(path), write ? 0xc0000000 : 0x80000000, 7, null,
                        create ? 1 : 3, 0x200080, null);
    if (h == invalid)
    {
        auto e = GetLastError();
        if (optional && (e == 2 || e == 3)) return null;
        fail("IO_ERROR", join("Cannot open ", path, " (", decimal(e), ")."));
    }
    return own(h);
}
FileInfo info(Handle h)
{
    FileInfo data;
    if (!GetFileInformationByHandle(h, &data) || (data.flags & 0x410))
        fail("IO_ERROR", "Expected a regular file.");
    return data;
}
string mapFile(Handle h)
{
    auto size = info(h).length;
    if (!size) return null;
    auto mapping = own(CreateFileMappingW(h, null, 2, 0, 0, null));
    auto p = MapViewOfFile(mapping, 4, 0, 0, size);
    if (!p) fail("IO_ERROR", "Cannot map index.");
    views.add(p);
    close(mapping);
    return (cast(immutable(char)*)p)[0 .. size];
}
void seek(Handle h, ulong offset)
{
    if (!SetFilePointerEx(h, offset, null, 0)) fail("IO_ERROR", "Cannot seek in index.");
}
void flush(Handle h)
{
    if (!FlushFileBuffers(h)) fail("IO_ERROR", "Cannot flush file.");
}
uint read(Handle h, char[] dest)
{
    uint n;
    if (!ReadFile(h, dest.ptr, cast(uint)dest.length, &n, null) && GetLastError() != 109)
        fail("IO_ERROR", "Cannot read input.");
    return n;
}
void write(Handle h, string s)
{
    while (s.length)
    {
        uint n;
        if (!WriteFile(h, s.ptr, cast(uint)s.length, &n, null) || !n)
            fail("IO_ERROR", "Cannot write output.");
        s = s[n .. $];
    }
}
void print(string s, bool diagnostic = false)
{
    auto h = GetStdHandle(diagnostic ? -12 : -11);
    uint mode;
    if (!GetConsoleMode(h, &mode)) { write(h, s); return; }
    auto data = utf16(s);
    data = data[0 .. $-1];
    while (data.length)
    {
        uint n;
        if (!WriteConsoleW(h, data.ptr, cast(uint)(data.length > 8192 ? 8192 : data.length), &n, null) || !n) return;
        data = data[n .. $];
    }
}
private void quoteArg(ref Buffer command, string arg)
{
    if (command.length) command.put(' ');
    command.put('"');
    size_t escapes;
    foreach (c; arg)
    {
        if (c == '\\') { escapes++; continue; }
        if (c == '"') escapes = escapes * 2 + 1;
        foreach (i; 0 .. escapes) command.put('\\');
        escapes = 0;
        command.put(c);
    }
    foreach (i; 0 .. escapes * 2) command.put('\\');
    command.put('"');
}
long microseconds()
{
    long value, frequency;
    if (!QueryPerformanceFrequency(&frequency) || !QueryPerformanceCounter(&value)) return 0;
    return value/frequency*1000000 + value%frequency*1000000/frequency;
}
bool profiling()
{
    wchar[2] value;
    return GetEnvironmentVariableW("LOGICTOOL_PROFILE"w.ptr,value.ptr,2) == 1 && value[0] == '1';
}
__gshared string gitPath;

private struct GitPipe
{
    Handle reader, writer;
    Buffer buffer;
    void open(ref Security security)
    {
        if (!CreatePipe(&reader,&writer,&security,65536)) fail("GIT_ERROR","Cannot open Git pipe.");
        own(reader);
        own(writer);
        if (!SetHandleInformation(reader,1,0)) fail("GIT_ERROR","Cannot configure Git pipe.");
    }
    bool drain(bool diagnostic)
    {
        uint available;
        if (!PeekNamedPipe(reader,null,0,null,&available,null))
        {
            if (GetLastError() == 109) return false;
            fail("GIT_ERROR","Cannot inspect Git pipe.");
        }
        if (!available) return false;
        char[65536] chunk = void;
        auto n = read(reader,chunk[0 .. available > chunk.length ? chunk.length : available]);
        if (diagnostic && buffer.length >= MiB) return n != 0;
        if (buffer.length+n > 128*MiB) fail("GIT_ERROR","Git output exceeds the scan limit.");
        buffer.add(cast(string)chunk[0 .. n]);
        return n != 0;
    }
}

Output runGit(string[] args...)
{
    if (!gitPath.length)
    {
        auto buffer = alloc!wchar(32768);
        auto path = alloc!wchar(32768);
        auto size = GetEnvironmentVariableW("PATH"w.ptr,path.ptr,32768);
        if (!size || size >= 32768) fail("GIT_UNAVAILABLE", "Cannot read the executable search path.");
        uint n = SearchPathW(path.ptr, "git.exe"w.ptr, null, 32768, buffer.ptr, null);
        if (!n || n >= 32768) fail("GIT_UNAVAILABLE", "Cannot find git.exe.");
        gitPath = utf8(buffer.ptr, n);
    }
    Buffer command;
    quoteArg(command, gitPath);
    quoteArg(command, "--no-optional-locks");
    quoteArg(command, "--literal-pathspecs");
    quoteArg(command, "-c");
    quoteArg(command, "core.longpaths=true");
    quoteArg(command, "-C");
    quoteArg(command, root);
    foreach (arg; args) quoteArg(command, arg);
    Security security;
    GitPipe output, diagnostics;
    output.open(security);
    diagnostics.open(security);
    Startup startup;
    startup.output = output.writer;
    startup.error = diagnostics.writer;
    Process proc;
    if (!CreateProcessW(wide(gitPath), wide(command.str), null, null, 1, 0x08000000,
                        null, null, &startup, &proc))
        fail("GIT_UNAVAILABLE", "Cannot start Git.");
    own(proc.process);
    CloseHandle(proc.thread);
    close(output.writer);
    close(diagnostics.writer);
    bool exited;
    while (true)
    {
        bool progress = output.drain(false);
        if (diagnostics.drain(true) || progress) continue;
        if (exited) break;
        auto status = WaitForSingleObject(proc.process,1);
        if (status == 0) exited = true;
        else if (status != 258) fail("GIT_ERROR","Cannot wait for Git.");
    }
    uint code;
    if (!GetExitCodeProcess(proc.process,&code)) fail("GIT_ERROR","Cannot read Git exit status.");
    close(output.reader);
    close(diagnostics.reader);
    close(proc.process);
    return Output(code,output.buffer.str,diagnostics.buffer.str);
}

Handle standardInput() { return GetStdHandle(-10); }
bool readInput(char[] dest, out uint n)
{
    return ReadFile(standardInput(), dest.ptr, cast(uint)dest.length, &n, null) || GetLastError() == 109;
}
