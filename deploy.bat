@echo off
rem Copies an addon into the WoW Forever AddOns folder and stamps a build id. Then /reload in game.
rem Usage: deploy.bat AddonName          (copy; backs up its SavedVariables first)
rem        deploy.bat AddonName link     (one-time junction; edits are live, build stays "dev")
rem Override the game path with:  set WOW_ADDONS=X:\path\to\_forever_\Interface\AddOns
setlocal
if "%~1"=="" ( echo Usage: deploy.bat AddonName [link] & exit /b 1 )
set "NAME=%~1"
set "SRC=%~dp0%NAME%"
if not exist "%SRC%\%NAME%.toc" ( echo No addon "%NAME%" here. & exit /b 1 )
if "%WOW_ADDONS%"=="" set "WOW_ADDONS=E:\World of Warcraft\_forever_\Interface\AddOns"
set "DST=%WOW_ADDONS%\%NAME%"
if not exist "%WOW_ADDONS%" ( echo AddOns folder not found: "%WOW_ADDONS%" & exit /b 1 )

if /i "%~2"=="link" (
    if exist "%DST%" rmdir /s /q "%DST%"
    mklink /J "%DST%" "%SRC%"
    exit /b %errorlevel%
)

for /f %%i in ('powershell -NoProfile -Command "Get-Date -Format yyyyMMdd-HHmmss"') do set "STAMP=%%i"

rem Back up SavedVariables (WoW writes them only on /reload, logout or a clean exit)
set "WTF=%WOW_ADDONS%\..\..\WTF\Account"
set "BK=%~dp0data\%NAME%"
if not exist "%BK%\backups" mkdir "%BK%\backups"
for /d %%a in ("%WTF%\*") do (
    if exist "%%a\SavedVariables\%NAME%.lua" (
        copy /y "%%a\SavedVariables\%NAME%.lua" "%BK%\backups\%NAME%-%STAMP%.lua" >nul
        copy /y "%%a\SavedVariables\%NAME%.lua" "%BK%\%NAME%-latest.lua" >nul
    )
)

robocopy "%SRC%" "%DST%" /MIR /NFL /NDL /NJH /NJS /NP
if %errorlevel% geq 8 ( echo Copy FAILED with code %errorlevel% & exit /b 1 )

for /f "tokens=3" %%v in ('findstr /b /c:"## Version:" "%SRC%\%NAME%.toc"') do set "VERSION=%%v"
> "%DST%\Build.lua" echo local _, ns = ...; ns.build = "%STAMP%"; ns.devInstall = true
rem Optional dev-only seed data (never in the addon folder, so it never ships)
if exist "%~dp0data\%NAME%\DevSeed.lua" type "%~dp0data\%NAME%\DevSeed.lua" >> "%DST%\Build.lua"
if not exist "%~dp0logs\%NAME%" mkdir "%~dp0logs\%NAME%"
> "%~dp0logs\%NAME%\CURRENT_BUILD.txt" echo v%VERSION% build %STAMP%
echo Deployed %NAME% v%VERSION% build %STAMP% - type /reload in game.
rem a ready-to-upload zip of exactly this code + the changelog's "## Unreleased" section in releases\%NAME%\next\
call "%~dp0release.bat" %NAME% snapshot >nul || echo Release snapshot FAILED (deploy itself is fine)
exit /b 0
