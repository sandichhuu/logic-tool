module platform.execution;

version (Windows)
{
    import platform.windows;
    private __gshared Handle supervisor;
    private __gshared void function() request;

    private extern(Windows) void execute(void*)
    {
        request();
        SwitchToFiber(supervisor);
    }

    bool runRequest(void function() action)
    {
        if (!supervisor) supervisor = ConvertThreadToFiber(null);
        if (!supervisor) return false;
        auto fiber = CreateFiber(0, &execute, null);
        if (!fiber) return false;
        request = action;
        SwitchToFiber(fiber);
        DeleteFiber(fiber);
        return true;
    }

    noreturn abortRequest()
    {
        SwitchToFiber(supervisor);
        for (;;) {}
    }

    noreturn exitProcess(int code)
    {
        ExitProcess(code);
        for (;;) {}
    }

    ubyte* reserveMemory(size_t size) { return cast(ubyte*)VirtualAlloc(null, size, 0x2000, 4); }
    bool commitMemory(void* address, size_t size) { return VirtualAlloc(address, size, 0x1000, 4) !is null; }
    bool discardMemory(void* address, size_t size) { return VirtualFree(address, size, 0x4000) != 0; }
}
else
{
    import platform.posix;

    private __gshared void function() request;

    private extern(C) void* execute(void*)
    {
        request();
        return null;
    }

    bool runRequest(void function() action)
    {
        request = action;
        size_t thread;
        if (pthread_create(&thread, null, &execute, null)) return false;
        if (pthread_join(thread, null)) exitProcess(5);
        return true;
    }

    noreturn abortRequest() { pthread_exit(null); }
    noreturn exitProcess(int code) { _exit(code); }

    ubyte* reserveMemory(size_t size)
    {
        auto address = mmap(null, size, 0, mapPrivate | mapAnonymous, -1, 0);
        return address == mapFailed ? null : cast(ubyte*)address;
    }
    bool commitMemory(void* address, size_t size) { return mprotect(address, size, 3) == 0; }
    bool discardMemory(void* address, size_t size)
    {
        if (mprotect(address, size, 0)) return false;
        madvise(address, size, 4);
        return true;
    }
}
