module platform.posix;

static assert(size_t.sizeof == 8);

enum mapPrivate = 2;
enum mapFailed = cast(void*)-1;
enum missing = 2, interrupted = 4, exists = 17, notDirectory = 20;

struct Timespec { long seconds, nanoseconds; }
struct PollFd { int fd; short events, returned; }

version (OSX)
{
    enum mapAnonymous = 0x1000;
    enum createFlag = 0x200, exclusive = 0x800, noFollow = 0x100, closeOnExec = 0x1000000;
    enum nonblocking = 4, wouldBlock = 35, monotonic = 6;

    struct Stat
    {
        int device;
        ushort mode, links;
        ulong inode;
        uint uid, gid;
        int specialDevice;
        Timespec access, modified, change, birth;
        long length, blocks;
        int blockSize;
        uint flags, generation;
        int reserved;
        long[2] spare;
    }
    static assert(Stat.sizeof == 144);

    version (X86_64)
    {
        pragma(mangle, "fstat$INODE64") extern(C) int fstat(int, Stat*);
        pragma(mangle, "lstat$INODE64") extern(C) int lstat(const(char)*, Stat*);
    }
    else
    {
        extern(C) int fstat(int, Stat*);
        extern(C) int lstat(const(char)*, Stat*);
    }
    extern(C) int* __error();
    int errorNumber() { return *__error(); }
    const(char)** environment() { return *_NSGetEnviron(); }
    extern(C) const(char)*** _NSGetEnviron();
    alias PollCount = uint;
    alias SpawnActions = void*;
}
else version (linux)
{
    enum mapAnonymous = 0x20;
    enum createFlag = 0x40, exclusive = 0x80, noFollow = 0x20000, closeOnExec = 0x80000;
    enum nonblocking = 0x800, wouldBlock = 11, monotonic = 1;

    struct Stat
    {
        ulong device, inode;
        version (X86_64)
        {
            ulong links;
            uint mode, uid, gid;
        }
        else version (AArch64)
        {
            uint mode, links, uid, gid;
        }
        else static assert(0, "Unsupported Linux architecture.");
        version (X86_64) uint padding;
        ulong specialDevice;
        version (AArch64) ulong reservedDevice;
        long length;
        version (AArch64) int blockSize, reservedBlock;
        else long blockSize;
        long blocks;
        Timespec access, modified, change;
        version (AArch64) uint[2] reserved;
        else long[3] reserved;
    }
    version (AArch64)
    {
        static assert(Stat.sizeof == 128);
        static assert(Stat.length.offsetof == 48);
    }
    else static assert(Stat.sizeof == 144);
    extern(C) int fstat(int, Stat*);
    extern(C) int lstat(const(char)*, Stat*);
    extern(C) int* __errno_location();
    int errorNumber() { return *__errno_location(); }
    extern(C) extern __gshared const(char)** environ;
    const(char)** environment() { return environ; }
    alias PollCount = size_t;

    struct SpawnActions
    {
        int allocated, used;
        void* actions;
        int[16] reserved;
    }
}
else static assert(0, "Unsupported POSIX system.");

extern(C)
{
    noreturn _exit(int);
    int pthread_create(size_t*, const(void)*, void* function(void*), void*);
    int pthread_join(size_t, void**);
    noreturn pthread_exit(void*);
    void* mmap(void*, size_t, int, int, int, long);
    int munmap(void*, size_t);
    int mprotect(void*, size_t, int);
    int madvise(void*, size_t, int);
    int open(const(char)*, int, ...);
    int close(int);
    int fcntl(int, int, ...);
    int flock(int, int);
    long lseek(int, long, int);
    long read(int, void*, size_t);
    long write(int, const(void)*, size_t);
    int fsync(int);
    int mkdir(const(char)*, uint);
    int unlink(const(char)*);
    int rmdir(const(char)*);
    int rename(const(char)*, const(char)*);
    char* realpath(const(char)*, char*);
    int getpid();
    int clock_gettime(int, Timespec*);
    const(char)* getenv(const(char)*);
    int pipe(int*);
    int poll(PollFd*, PollCount, int);
    int waitpid(int, int*, int);
    int kill(int, int);
    int posix_spawnp(int*, const(char)*, const(SpawnActions)*, const(void)*, const(char)**, const(char)**);
    int posix_spawn_file_actions_init(SpawnActions*);
    int posix_spawn_file_actions_destroy(SpawnActions*);
    int posix_spawn_file_actions_adddup2(SpawnActions*, int, int);
    int posix_spawn_file_actions_addclose(SpawnActions*, int);
    int posix_spawn_file_actions_addopen(SpawnActions*, int, const(char)*, int, uint);
}
