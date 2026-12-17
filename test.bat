@echo off
rem Offline checks for one addon: syntax (luac), lint (luacheck), tests\<Addon>\run.lua if present.
rem Usage: test.bat AddonName [deploy]
setlocal
cd /d "%~dp0"
if "%~1"=="" ( echo Usage: test.bat AddonName [deploy] & exit /b 1 )
set "NAME=%~1"
if not exist "%NAME%\%NAME%.toc" ( echo No addon "%NAME%" here. & exit /b 1 )
set "BIN=%~dp0tools\bin"
set FAIL=0

echo == syntax ==
for /r "%NAME%" %%f in (*.lua) do ( "%BIN%\luac5.1.exe" -p "%%f" || set FAIL=1 )

echo == luacheck ==
"%BIN%\luacheck.exe" "%NAME%" -q || set FAIL=1

if exist "tests\%NAME%\run.lua" (
    echo == simulation ==
    "%BIN%\lua5.1.exe" "tests\%NAME%\run.lua" || set FAIL=1
)

if %FAIL%==1 (
    echo.
    echo TESTS FAILED
    exit /b 1
)
echo.
echo ALL OK
if /i "%~2"=="deploy" call "%~dp0deploy.bat" %NAME%
