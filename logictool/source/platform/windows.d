module platform.windows;

pragma(lib, "kernel32.lib");
pragma(lib, "shell32.lib");
pragma(lib, "gdi32.lib");

alias Handle = void*;
alias Wide = const(wchar)*;
enum invalid = cast(Handle)(-1);
struct Security
{
    uint size = Security.sizeof;
    void* descriptor;
    int inherit = 1;
}
struct Startup
{
    uint size = Startup.sizeof;
    wchar* reserved, desktop, title;
    uint x, y, width, height, columns, rows, color, flags = 256;
    ushort show, extra;
    ubyte* data;
    Handle input, output, error;
}
struct Process
{
    Handle process, thread;
    uint pid, tid;
}
struct FindData
{
    uint flags;
    uint[10] metadata;
    wchar[260] name;
    wchar[14] alternate;
}
struct FileInfo
{
    uint flags;
    uint[2] created, accessed, modified;
    uint volume, high, low, links, idHigh, idLow;
    ulong length() const { return (cast(ulong)high << 32) | low; }
    ulong stamp() const { return (cast(ulong)modified[1] << 32) | modified[0]; }
}
extern(Windows)
{
    void* VirtualAlloc(void*, size_t, uint, uint);
    int VirtualFree(void*, size_t, uint);
    Handle ConvertThreadToFiber(void*);
    Handle CreateFiber(size_t, void function(void*), void*);
    void SwitchToFiber(Handle);
    void DeleteFiber(Handle);
    uint GetLastError();
    uint GetCurrentProcessId();
    ulong GetTickCount64();
    int QueryPerformanceCounter(long*);
    int QueryPerformanceFrequency(long*);
    void ExitProcess(uint);
    Handle GetStdHandle(int);
    int GetConsoleMode(Handle, uint*);
    int WriteConsoleW(Handle, Wide, uint, uint*, void*);
    Wide GetCommandLineW();
    wchar** CommandLineToArgvW(Wide, int*);
    Handle LocalFree(Handle);
    int WideCharToMultiByte(uint, uint, Wide, int, char*, int, char*, int*);
    int MultiByteToWideChar(uint, uint, const(char)*, int, wchar*, int);
    uint GetFullPathNameW(Wide, uint, wchar*, wchar**);
    uint GetFileAttributesW(Wide);
    Handle FindFirstFileW(Wide, FindData*);
    int FindClose(Handle);
    int CreateDirectoryW(Wide, Security*);
    int RemoveDirectoryW(Wide);
    int DeleteFileW(Wide);
    int MoveFileExW(Wide, Wide, uint);
    int SetFileInformationByHandle(Handle, uint, void*, uint);
    Handle CreateFileW(Wide, uint, uint, Security*, uint, uint, Handle);
    int ReadFile(Handle, void*, uint, uint*, void*);
    int WriteFile(Handle, const(void)*, uint, uint*, void*);
    int FlushFileBuffers(Handle);
    int GetFileInformationByHandle(Handle, FileInfo*);
    int SetFilePointerEx(Handle, long, long*, uint);
    int CloseHandle(Handle);
    Handle CreateFileMappingW(Handle, Security*, uint, uint, uint, Wide);
    void* MapViewOfFile(Handle, uint, uint, uint, size_t);
    int UnmapViewOfFile(void*);
    int CreatePipe(Handle*, Handle*, Security*, uint);
    int PeekNamedPipe(Handle, void*, uint, uint*, uint*, uint*);
    int SetHandleInformation(Handle, uint, uint);
    int CreateProcessW(Wide, wchar*, Security*, Security*, int, uint, void*, Wide, Startup*, Process*);
    uint WaitForSingleObject(Handle, uint);
    int GetExitCodeProcess(Handle, uint*);
    uint SearchPathW(Wide, Wide, Wide, uint, wchar*, wchar**);
    uint GetEnvironmentVariableW(Wide, wchar*, uint);
}
