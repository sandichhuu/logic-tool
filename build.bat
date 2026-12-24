@echo off
setlocal EnableExtensions DisableDelayedExpansion
set "target=%~1"
if not defined target set "target=windows_x64"
if /i "%target%"=="arm64" set "target=windows_arm64"
if "%target%"=="windows_x64" goto configure
if "%target%"=="windows_arm64" goto configure
if "%target%"=="linux_x64" goto configure
if "%target%"=="linux_arm64" goto configure
echo Usage: build.bat [windows_x64^|windows_arm64^|arm64^|linux_x64^|linux_arm64] 1>&2
exit /b 2

:configure
set "root=%~dp0"
set "source=%root%logictool\source"
set "output=%root%dist\%target%"
set "work=%root%temp\build\%target%"
set "binary=logictool.exe"
if "%target%"=="windows_arm64" set "triple=aarch64-pc-windows-msvc"
if "%target%"=="linux_x64" set "triple=x86_64-unknown-linux-gnu"
if "%target%"=="linux_arm64" set "triple=aarch64-unknown-linux-gnu"
if "%target:~0,5%"=="linux" set "binary=logictool"
if not exist "%work%\" mkdir "%work%"
if not exist "%work%\" exit /b 1
set "TEMP=%work%"
set "TMP=%work%"
pushd "%work%" || exit /b 1
if not "%target%"=="windows_x64" goto cross
where dmd.exe >nul 2>&1 || goto missingDmd
dmd.exe -m64 -betterC -O -release -inline -i -L/ENTRY:logicMain -L/SUBSYSTEM:CONSOLE -L/OPT:REF "-I=%source%" "-J=%root%skills" "-of=%binary%" "%source%\app.d"
goto publish

:cross
where ldc2.exe >nul 2>&1 || goto missingLdc
if "%target%"=="windows_arm64" goto windowsArm
if not defined LOGICTOOL_LINUX_CC goto missingLinuxLinker
ldc2.exe -betterC -O3 -release -i "-gcc=%LOGICTOOL_LINUX_CC%" -L-lpthread "-I=%source%" "-J=%root%skills" "-mtriple=%triple%" "-of=%binary%" "%source%\app.d"
goto publish

:windowsArm
ldc2.exe -betterC -O3 -release -i -Llibucrt.lib -L/ENTRY:logicMain -L/SUBSYSTEM:CONSOLE -L/OPT:REF "-I=%source%" "-J=%root%skills" "-mtriple=%triple%" "-of=%binary%" "%source%\app.d"

:publish
if errorlevel 1 goto failed
if not exist "%output%\" mkdir "%output%"
if not exist "%output%\" goto failed
copy /y "%binary%" "%output%\%binary%" >nul || goto failed
popd
echo Built "%output%\%binary%"
exit /b 0

:missingDmd
echo Install DMD and the Windows x64 linker to build %target%. 1>&2
goto failed

:missingLdc
echo Install LDC and configure a linker and system files for %triple%. 1>&2
goto failed

:missingLinuxLinker
echo Set LOGICTOOL_LINUX_CC to a C compiler driver with the Linux target linker and sysroot. 1>&2

:failed
popd
exit /b 1
