module app;
import memory;
import platform.os;
import server;

version (Windows)
{
    extern(C) int memcmp(const(ubyte)* a, const(ubyte)* b, size_t n)
    {
        foreach (i; 0 .. n) if (a[i] != b[i]) return int(a[i]) - b[i];
        return 0;
    }

    extern(C) void _assert(const(char)*, const(char)*, uint)
    {
        exitProcess(5);
    }

    extern(C) void logicMain()
    {
        startMemory();
        exitProcess(run(arguments()));
    }
}
else
{
    extern(C) int main(int count, char** values)
    {
        startMemory();
        auto args = alloc!string(count - 1);
        foreach (i, ref arg; args) arg = cString(values[i+1]);
        return run(args);
    }
}
