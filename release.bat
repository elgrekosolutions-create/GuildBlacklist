@echo off
rem Builds release zips for one addon. Two modes:
rem   release.bat <Addon> [snapshot]       run by deploy.bat on every deploy: overwrites releases\<Addon>\next\ with a
rem                                        zip of the current code (current .toc version + build id) and the
rem                                        changelog's "## Unreleased" section. Gitignored, never uploaded as is.
rem   release.bat <Addon> bump [patch^|minor^|major]
rem                                        ONLY when uploading to CurseForge: bumps "## Version:" in the .toc (default
rem                                        minor), renames "## Unreleased" in changelogs\<Addon>.md to "## <version>",
rem                                        runs test.bat, writes releases\<Addon>\<version>\ (zip, changelog, manifest).
rem                                        Released folders are never overwritten. Then commit, git tag
rem                                        <Addon>-v<version>, add a fresh "## Unreleased", upload the zip.
setlocal EnableDelayedExpansion
cd /d "%~dp0"
if "%~1"=="" ( echo Usage: release.bat AddonName [snapshot ^| bump [patch^|minor^|major]] & exit /b 1 )
set "NAME=%~1"
set "TOC=%NAME%\%NAME%.toc"
set "CL=changelogs\%NAME%.md"
if not exist "%TOC%" ( echo No addon "%NAME%" here. & exit /b 1 )
set "MODE=%~2"
if "%MODE%"=="" set "MODE=snapshot"
if /i not "%MODE%"=="snapshot" if /i not "%MODE%"=="bump" (
    echo Usage: release.bat AddonName [snapshot ^| bump [patch^|minor^|major]]
    exit /b 1
)

if /i "%MODE%"=="bump" (
    findstr /b /c:"## Unreleased" "%CL%" >nul || ( echo %CL% has no "## Unreleased" section to release. & exit /b 1 )
    set "PART=%~3"
    if "!PART!"=="" set "PART=minor"
    powershell -NoProfile -Command ^
      "$t='%TOC%'; $s=Get-Content -Encoding UTF8 $t; $line=@($s | Where-Object { $_ -match '^## Version:' })[0];" ^
      "$v=[version]($line -replace '^## Version:\s*',''); switch('!PART!'){ 'major'{$n=[version]::new($v.Major+1,0,0)} 'patch'{$n=[version]::new($v.Major,$v.Minor,$v.Build+1)} default{$n=[version]::new($v.Major,$v.Minor+1,0)} };" ^
      "if(Test-Path ('releases\%NAME%\'+$n)){ Write-Host ('releases\%NAME%\'+$n+' already exists'); exit 1 };" ^
      "$s=$s -replace '^## Version:.*',('## Version: '+$n); [IO.File]::WriteAllLines((Resolve-Path $t), $s);" ^
      "$c=Get-Content -Encoding UTF8 '%CL%'; $done=$false; $c=$c | ForEach-Object { if(-not $done -and $_ -eq '## Unreleased'){ $done=$true; '## '+$n } else { $_ } };" ^
      "[IO.File]::WriteAllLines((Resolve-Path '%CL%'), $c); Write-Host ('Version '+$v+' -> '+$n)" || exit /b 1
)

for /f "tokens=3" %%v in ('findstr /b /c:"## Version:" "%TOC%"') do set "VERSION=%%v"
if "%VERSION%"=="" ( echo Could not read version from the .toc & exit /b 1 )
for /f %%i in ('powershell -NoProfile -Command "Get-Date -Format yyyyMMdd-HHmmss"') do set "BUILD=%%i"
for /f %%i in ('git rev-parse --short HEAD 2^>nul') do set "COMMIT=%%i"

if /i "%MODE%"=="bump" (
    set "OUT=releases\%NAME%\%VERSION%"
    set "SECTION=## %VERSION%"
    set "ZIP=%NAME%-%VERSION%.zip"
    if exist "!OUT!" ( echo !OUT! already exists - released versions are never overwritten. & exit /b 1 )
    call "%~dp0test.bat" %NAME% || ( echo Tests failed - not releasing. & exit /b 1 )
) else (
    set "OUT=releases\%NAME%\next"
    set "SECTION=## Unreleased"
    set "ZIP=%NAME%-%VERSION%-dev-%BUILD%.zip"
    if exist "!OUT!" rmdir /s /q "!OUT!"
)

set "STAGE=%TEMP%\%NAME%-release-%BUILD%"
mkdir "%STAGE%\%NAME%" || exit /b 1
robocopy "%NAME%" "%STAGE%\%NAME%" /MIR /NFL /NDL /NJH /NJS /NP
if !errorlevel! geq 8 ( echo Copy failed & exit /b 1 )
if exist LICENSE copy /Y LICENSE "%STAGE%\%NAME%\LICENSE" >nul
> "%STAGE%\%NAME%\Build.lua" echo local _, ns = ...; ns.build = "%BUILD%"

mkdir "%OUT%"
rem Windows' own bsdtar: Git's GNU tar ignores -a and writes a tar named .zip
"%SystemRoot%\System32\tar.exe" -a -c -f "%OUT%\%ZIP%" -C "%STAGE%" %NAME% || exit /b 1

rem changelog section for this release only (read as UTF-8: PowerShell 5.1 defaults to the ANSI codepage)
powershell -NoProfile -Command "$o=@(); $in=$false; foreach($l in Get-Content -Encoding UTF8 '%CL%'){ if($l -match '^## '){ $in=($l -eq '%SECTION%') }; if($in){$o+=$l} }; $o | Set-Content -Encoding utf8 '%OUT%\CHANGELOG.md'"

> "%OUT%\manifest.txt" (
    echo version: %VERSION%
    echo build:   %BUILD%
    echo commit:  %COMMIT%
    echo mode:    %MODE%
    echo.
    rem paths relative to the stage dir: absolute ones would leak the local user name
    pushd "%STAGE%" && forfiles /s /c "cmd /c echo @relpath" & popd
)
rmdir /s /q "%STAGE%"
if /i "%MODE%"=="bump" (
    echo Released %NAME% v%VERSION% build %BUILD% -^> %OUT%\%ZIP%
    echo Commit releases\%NAME%\%VERSION%, then: git tag %NAME%-v%VERSION%
) else (
    echo Snapshot %NAME% v%VERSION% build %BUILD% -^> %OUT%\%ZIP%
)
exit /b 0
