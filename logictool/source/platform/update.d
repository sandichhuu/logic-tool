module platform.update;
import memory;
import platform.os;

void startUpdate()
{
    version (Windows)
    {
        import platform.windows;
        enum command = "powershell.exe -NoProfile -ExecutionPolicy Bypass -Command \"Invoke-RestMethod 'https://raw.githubusercontent.com/sandichhuu/logic-tool/release/scripts/update.ps1' | Invoke-Expression\"";
        auto arguments = utf16(command);
        Startup startup;
        Process process;
        if (!CreateProcessW(null, arguments.ptr, null, null, 0, 0x00000008, null, nativePath(root), &startup, &process))
            fail("IO_ERROR", "Cannot start PowerShell update.");
        CloseHandle(process.thread);
        CloseHandle(process.process);
    }
    else fail("INVALID_INPUT", "The update command currently supports Windows only.");
}
