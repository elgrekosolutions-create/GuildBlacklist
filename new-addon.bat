@echo off
rem Creates a new addon from _template. Usage: new-addon.bat MyAddon
setlocal
cd /d "%~dp0"
if "%~1"=="" ( echo Usage: new-addon.bat AddonName & exit /b 1 )
set "NAME=%~1"
if exist "%NAME%" ( echo %NAME% already exists. & exit /b 1 )
robocopy "_template\AddonName" "%NAME%" /E /NFL /NDL /NJH /NJS /NP >nul
robocopy "_template\tests" "tests\%NAME%" /E /NFL /NDL /NJH /NJS /NP >nul
ren "%NAME%\AddonName.toc" "%NAME%.toc"
powershell -NoProfile -Command "foreach($f in @('%NAME%\%NAME%.toc','%NAME%\Core.lua','tests\%NAME%\run.lua')){ $t=(Get-Content $f -Raw) -replace 'AddonName','%NAME%'; [IO.File]::WriteAllText((Resolve-Path $f), $t) }"
if not exist "changelogs" mkdir changelogs
> "changelogs\%NAME%.md" echo # %NAME% changelog
>> "changelogs\%NAME%.md" echo.
>> "changelogs\%NAME%.md" echo ## Unreleased
>> "changelogs\%NAME%.md" echo - First version.
>> .luacheckrc echo files["%NAME%/**"] = { globals = { "%NAME%DB", "%NAME%CharDB" } }
echo Created %NAME%\, tests\%NAME%\, changelogs\%NAME%.md and its .luacheckrc entry.
echo Next: test.bat %NAME% deploy
exit /b 0
