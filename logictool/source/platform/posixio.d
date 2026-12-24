module platform.posixio;
import memory;
import platform.paths;
import native = platform.posix;

alias Handle = int;

private enum directoryFlag = 16, linkFlag = 1024;
private enum fileType = 0xf000, regularType = 0x8000, directoryType = 0x4000;
private struct Mapping { void* address; size_t length; }
private __gshared Vec!Handle handles;
private __gshared Vec!(const(char)*) scratch;
private __gshared Vec!Mapping views;

void unmapLastFile()
{
    auto view = views.data[--views.length];
    native.munmap(view.address, view.length);
}
private __gshared const(char)* stagePath;
private __gshared string stage;
private __gshared int gitChild;
__gshared string root;

string cString(const(char)* value)
{
    size_t size;
    while (value[size]) size++;
    return cast(string)value[0 .. size];
}

private const(char)* nativePath(string path)
{
    auto value = alloc!char(path.length + 1);
    value[0 .. path.length] = path;
    value[path.length] = 0;
    return value.ptr;
}

private bool absent(int code) { return code == native.missing || code == native.notDirectory; }

private Handle own(int fd)
{
    handles.add(fd + 1);
    return fd + 1;
}

void close(Handle handle)
{
    foreach_reverse (i; 0 .. handles.length)
        if (handles.data[i] == handle)
        {
            native.close(handle - 1);
            handles.data[i] = handles.data[--handles.length];
            return;
        }
}

void cleanup()
{
    if (gitChild)
    {
        native.kill(gitChild, 9);
        while (native.waitpid(gitChild, null, 0) < 0 && native.errorNumber() == native.interrupted) {}
        gitChild = 0;
    }
    foreach (view; views.items) native.munmap(view.address, view.length);
    foreach (handle; handles.items) native.close(handle - 1);
    foreach (path; scratch.items) native.unlink(path);
    if (stagePath) native.rmdir(stagePath);
    handles = handles.init;
    scratch = scratch.init;
    views = views.init;
    stage = null;
    stagePath = null;
}

string absolute(string path)
{
    auto buffer = alloc!char(4096);
    if (!native.realpath(nativePath(path), buffer.ptr)) invalidInput("Invalid root directory.");
    return cString(buffer.ptr);
}

string local(string path) { return join(root, root[$-1] == '/' ? "" : "/", path); }

uint attributes(string path)
{
    auto mark = used;
    native.Stat stat;
    auto rc = native.lstat(nativePath(path), &stat);
    auto code = native.errorNumber();
    used = mark;
    if (rc)
    {
        if (absent(code)) return uint.max;
        fail("IO_ERROR", join("Cannot inspect ", path, " (", decimal(code), ")."));
    }
    auto type = stat.mode & fileType;
    if (type == directoryType) return directoryFlag;
    if (type == regularType) return 0;
    return linkFlag;
}

uint namedAttributes(string path, out string spelling)
{
    auto flags = attributes(path);
    if (flags == uint.max || (flags & linkFlag)) return flags;
    version (OSX)
    {
        auto mark = used;
        auto fd = native.open(nativePath(path), native.closeOnExec | native.noFollow | native.nonblocking);
        if (fd < 0) fail("IO_ERROR", join("Cannot open ", path));
        char[1024] resolved = void;
        auto status = native.fcntl(fd, 50, resolved.ptr);
        native.close(fd);
        used = mark;
        if (status < 0) fail("IO_ERROR", join("Cannot find the name of ", path));
        auto actual = cString(resolved.ptr);
        size_t start = actual.length;
        while (start && actual[start-1] != '/') start--;
        spelling = join(actual[start .. $]);
    }
    else
    {
        size_t start = path.length;
        while (start && path[start-1] != '/') start--;
        spelling = path[start .. $];
    }
    return flags;
}

void directory(string path)
{
    if (native.mkdir(nativePath(path), 0x1ff) && native.errorNumber() != native.exists)
        fail("IO_ERROR", join("Cannot create ", path));
    if (attributes(path) != directoryFlag) fail("IO_ERROR", join("Unsafe directory ", path));
}

string uniqueRun(string parent, string prefix = "")
{
    auto name = join(parent, "/", prefix, decimal(native.getpid()), "-", decimal(microseconds()));
    foreach (i; 0 .. 1024)
    {
        auto path = i ? join(name, "-", decimal(i)) : name;
        if (!native.mkdir(nativePath(local(path)), 0x1c0)) return path;
        if (native.errorNumber() != native.exists) break;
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
    if (native.rename(nativePath(from), nativePath(to)))
        fail("IO_ERROR", join("Cannot atomically publish ", to));
    auto parent = parentPath(to);
    auto fd = native.open(nativePath(parent), native.closeOnExec | native.noFollow | native.nonblocking);
    if (fd < 0) fail("IO_ERROR", join("Cannot open directory ", parent));
    auto handle = own(fd);
    flush(handle);
    close(handle);
}

void lockWriter()
{
    directory(local("temp"));
    directory(local("temp/logictool"));
    auto fd = native.open(nativePath(local("temp/logictool/index.lock")),
        2 | native.createFlag | native.noFollow | native.closeOnExec | native.nonblocking, 0x1b6);
    if (fd < 0) fail("IO_ERROR", "Cannot open the index lock.");
    info(own(fd));
    for (;;)
    {
        if (!native.flock(fd, 2 | 4)) return;
        auto code = native.errorNumber();
        if (code == native.wouldBlock) fail("BUSY", "Another writer holds the index lock.");
        if (code != native.interrupted) fail("IO_ERROR", "Cannot lock the index.");
    }
}

Handle openFile(string path, bool write = false, bool create = false, bool optional = false)
{
    auto flags = (write ? 2 : 0) | native.noFollow | native.closeOnExec | native.nonblocking;
    if (create) flags |= native.createFlag | native.exclusive;
    auto fd = native.open(nativePath(path), flags, 0x1b6);
    if (fd < 0)
    {
        auto code = native.errorNumber();
        if (optional && absent(code)) return Handle.init;
        fail("IO_ERROR", join("Cannot open ", path, " (", decimal(code), ")."));
    }
    auto handle = own(fd);
    info(handle);
    return handle;
}

struct FileInfo { ulong length, stamp; }

FileInfo info(Handle handle)
{
    native.Stat stat;
    if (native.fstat(handle - 1, &stat) || (stat.mode & fileType) != regularType || stat.length < 0)
        fail("IO_ERROR", "Expected a regular file.");
    return FileInfo(stat.length, cast(ulong)stat.modified.seconds * 1_000_000_000 + stat.modified.nanoseconds);
}

string mapFile(Handle handle)
{
    auto length = info(handle).length;
    if (!length) return null;
    auto address = native.mmap(null, length, 1, native.mapPrivate, handle - 1, 0);
    if (address == native.mapFailed) fail("IO_ERROR", "Cannot map index.");
    views.add(Mapping(address, length));
    return (cast(immutable(char)*)address)[0 .. length];
}

void seek(Handle handle, ulong offset)
{
    if (offset > long.max || native.lseek(handle - 1, cast(long)offset, 0) < 0)
        fail("IO_ERROR", "Cannot seek in index.");
}

void flush(Handle handle)
{
    while (native.fsync(handle - 1))
        if (native.errorNumber() != native.interrupted) fail("IO_ERROR", "Cannot flush file.");
}

private long readFd(int fd, char[] dest)
{
    long count;
    do count = native.read(fd, dest.ptr, dest.length);
    while (count < 0 && native.errorNumber() == native.interrupted);
    return count;
}

uint read(Handle handle, char[] dest)
{
    auto count = readFd(handle - 1, dest);
    if (count < 0) fail("IO_ERROR", "Cannot read input.");
    return cast(uint)count;
}

void write(Handle handle, string data)
{
    while (data.length)
    {
        auto count = native.write(handle - 1, data.ptr, data.length);
        if (count < 0 && native.errorNumber() == native.interrupted) continue;
        if (count <= 0) fail("IO_ERROR", "Cannot write output.");
        data = data[count .. $];
    }
}

Handle standardInput() { return 1; }

bool readInput(char[] dest, out uint count)
{
    auto size = readFd(0, dest);
    if (size < 0) return false;
    count = cast(uint)size;
    return true;
}

void print(string data, bool diagnostic = false) { write(diagnostic ? 3 : 2, data); }

long microseconds()
{
    native.Timespec time;
    if (native.clock_gettime(native.monotonic, &time)) return 0;
    return time.seconds * 1_000_000 + time.nanoseconds / 1000;
}

bool profiling()
{
    auto value = native.getenv("LOGICTOOL_PROFILE");
    return value && value[0] == '1' && !value[1];
}

private void gitPipe(ref int[2] fds)
{
    if (native.pipe(fds.ptr)) fail("GIT_ERROR", "Cannot open Git pipe.");
    foreach (ref fd; fds)
    {
        auto safe = native.fcntl(fd, 0, 3);
        native.close(fd);
        fd = safe;
    }
    foreach (fd; fds) if (fd >= 0) own(fd);
    foreach (fd; fds)
        if (fd < 0 || native.fcntl(fd, 2, 1) < 0) fail("GIT_ERROR", "Cannot configure Git pipe.");
}

Output runGit(string[] args...)
{
    auto argv = alloc!(const(char)*)(args.length + 6);
    argv[0] = "git";
    argv[1] = "--no-optional-locks";
    argv[2] = "--literal-pathspecs";
    argv[3] = "-C";
    argv[4] = nativePath(root);
    foreach (i, arg; args) argv[i+5] = nativePath(arg);

    int[2] output, diagnostics;
    gitPipe(output);
    gitPipe(diagnostics);
    native.SpawnActions actions;
    if (native.posix_spawn_file_actions_init(&actions)) fail("GIT_ERROR", "Cannot prepare Git process.");
    auto code = native.posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", 0, 0) ||
                native.posix_spawn_file_actions_adddup2(&actions, output[1], 1) ||
                native.posix_spawn_file_actions_adddup2(&actions, diagnostics[1], 2) ||
                native.posix_spawn_file_actions_addclose(&actions, output[0]) ||
                native.posix_spawn_file_actions_addclose(&actions, diagnostics[0]);
    int child;
    auto result = code ? -1 : native.posix_spawnp(&child, "git", &actions, null, argv.ptr, native.environment());
    native.posix_spawn_file_actions_destroy(&actions);
    if (code) fail("GIT_ERROR", "Cannot configure Git process.");
    if (result) fail("GIT_UNAVAILABLE", "Cannot start Git.");
    gitChild = child;
    close(output[1] + 1);
    close(diagnostics[1] + 1);

    native.PollFd[2] pipes = [native.PollFd(output[0], 1, 0), native.PollFd(diagnostics[0], 1, 0)];
    Buffer[2] buffers;
    uint remaining = 2;
    while (remaining)
    {
        if (native.poll(pipes.ptr, pipes.length, -1) < 0)
        {
            if (native.errorNumber() == native.interrupted) continue;
            fail("GIT_ERROR", "Cannot poll Git output.");
        }
        foreach (i, ref pipe; pipes)
        {
            if (!pipe.returned) continue;
            char[65536] chunk = void;
            auto count = readFd(pipe.fd, chunk[]);
            if (count < 0) fail("GIT_ERROR", "Cannot read Git output.");
            if (!count)
            {
                close(pipe.fd + 1);
                pipe.fd = -1;
                remaining--;
                continue;
            }
            auto limit = i ? MiB : 128*MiB;
            if (!i && buffers[i].length + count > limit) fail("GIT_ERROR", "Git output exceeds the scan limit.");
            auto capacity = limit - buffers[i].length;
            buffers[i].add(cast(string)chunk[0 .. count > capacity ? capacity : count]);
        }
    }
    int status;
    while (native.waitpid(child, &status, 0) < 0)
        if (native.errorNumber() != native.interrupted) fail("GIT_ERROR", "Cannot wait for Git.");
    gitChild = 0;
    auto signal = status & 127;
    uint exitCode = signal ? 128 + signal : (status >> 8) & 255;
    if (exitCode == 127 && !buffers[1].length) fail("GIT_UNAVAILABLE", "Cannot start Git.");
    return Output(exitCode, buffers[0].str, buffers[1].str);
}
