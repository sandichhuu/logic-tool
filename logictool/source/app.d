module app;
import memory;
import platform.os;
import server;

extern(C) int memcmp(const(ubyte)* a, const(ubyte)* b, size_t n)
{
    foreach (i; 0 .. n) if (a[i] != b[i]) return int(a[i]) - b[i];
    return 0;
}

extern(C) void _assert(const(char)*, const(char)*, uint)
{
    ExitProcess(5);
}

extern(C) void logicMain()
{
    startMemory();
    ExitProcess(run(arguments()));
}
