# WoW Forever addons — working notes

One repo, many addons. Each addon is a top-level folder `<Addon>/` (only that folder ships).
Keep this file for shared knowledge; put per-addon notes in `notes/<Addon>.md` and link them here.

## Layout
- `<Addon>/` addon source (`<Addon>.toc`, `Core.lua`, `Build.lua`, `Util/Secret.lua`, `Libs/`).
- `tests/<Addon>/run.lua` offline scenarios on the mock client. `changelogs/<Addon>.md`. `releases/<Addon>/<version>/`.
- `logs/<Addon>/`, `data/<Addon>/` (SavedVariables backups) — gitignored.
- `_template/` copied by `new-addon.bat <Name>` (renames `AddonName`, adds the .luacheckrc entry).
- `tools/bin/` Lua 5.1.5, luac, luacheck. `tools/sim/wowmock.lua` mock client (virtual clock, C_Timer, frames/events,
  units, secret values that error on compare/math/concat). It only knows what we taught it; confirm in game.
- `reference/forever/` game data (see below).

## Scripts (all take the addon name)
- `test.bat <Addon> [deploy]`: luac syntax check, luacheck, `tests/<Addon>/run.lua`; deploys if all pass.
  **After every change run `test.bat <Addon> deploy`**, then the user does /reload.
- `deploy.bat <Addon> [link]`: backs up SavedVariables to `data/<Addon>/`, robocopy /MIR into the game, writes
  `Build.lua` with `ns.devInstall = true` and `logs/<Addon>/CURRENT_BUILD.txt`, then runs `release.bat <Addon> snapshot`.
- **Changelog as we go**: every user-visible change gets a line under `## Unreleased` at the top of
  `changelogs/<Addon>.md` in the same turn (player-facing wording).
- `release.bat <Addon> snapshot` (every deploy): rebuilds `releases/<Addon>/next/` (gitignored) = zip of the deployed
  code at the CURRENT version + the Unreleased section. Always ready to upload if the user asks.
- `release.bat <Addon> bump [patch|minor|major]` ONLY when the user is uploading: bumps `## Version:` (default minor),
  renames `## Unreleased` to `## <version>`, runs tests, writes `releases/<Addon>/<version>/` (zip, changelog,
  manifest); refuses if it exists. Then commit, `git tag <Addon>-v<version>`, push the tag, add a fresh
  `## Unreleased`. Never overwrite a released folder. Uses Windows' `tar.exe` (Git's GNU tar writes a tar named .zip).

## Source of truth for abilities (check FIRST, never guess)
- `reference/forever/spells.tsv` = every Forever ability/talent: ID, name, class, tree, kind, rank, tooltip text.
  `reference/forever/classes/*.md` per class. Grep before assuming how a spell works; only then search the web.
  Parts are gitignored (no license): on a fresh clone re-download them (URLs in its README).

## Target client
- WoW Forever runs on the **modern Retail (Midnight) client**, API one-for-one with Mainline. Classic addons won't load.
- Confirmed: install `E:\World of Warcraft\_forever_\`, `## Interface: 16001`. Re-check after each client patch
  (`/dump select(4, GetBuildInfo())`).
- AddOns: `E:\World of Warcraft\_forever_\Interface\AddOns\`. SavedVariables:
  `E:\World of Warcraft\_forever_\WTF\Account\*\SavedVariables\<Addon>.lua` (read it directly; written on /reload/logout).

## Addon restrictions (Midnight secret values)
- Combat-relevant data is a **secret value**: can be passed to Blizzard widgets (`StatusBar:SetValue`, `FontString:SetText`)
  but not read, compared, used in math, concatenated or stored.
- No `COMBAT_LOG_EVENT_UNFILTERED`. Use `C_DamageMeter` (sanctioned; Details uses it) for post-combat totals.
- Secret in combat (observed): unit health, names, GUIDs, `UnitIsUnit` (instances), enemy cast spell/target,
  `UnitArmor`, dodge/parry/block, `GetShieldBlock`, talents, weapon damage. Aura reads on others refused while tainted.
- Readable in combat: `GetShapeshiftForm`/`GetShapeshiftFormInfo`, `UNIT_COMBAT` action/flag, own `UNIT_SPELLCAST_*`
  payloads, `C_Item.IsEquippedItemType`. Events like `UNIT_HEALTH` still FIRE (timing is usable).
- Missing on Forever: `GetShapeshiftFormID`, global `IsEquippedItemType`, `LEARNED_SPELL_IN_TAB`.
- Nameplate frames (`C_NamePlate`) are comparable even when GUIDs are secret.
- Names: the "realm" part is the character's surname; use `ns.Util.FullName(unit)`.
- Rule: route every possibly-secret read through `ns.Secret` (Util/Secret.lua); never `if hp < x` on raw values.
  Find an EVENT (timing) or an out-of-combat cache instead. Unrestricted: quest/map/bag/UI addons, anything out of combat.

## Conventions
- Module pattern: `local _, ns = ...`; events via `ns:On/ns:Fire` (internal ones prefixed `ID_`).
- Post-combat work via `ns.Util.Queue`; timers via `ns.Util.Ticker`; no per-event string/table garbage in hot paths.
- Keep math modules free of WoW globals so they can be tested offline.
- Learned data in SavedVariables is never deleted except by explicit, versioned migrations (tell the user).
- Fresh installs start at the current schema so migrations only run for existing installs.
- Only files inside `<Addon>/` ship; dev data stays outside. Released builds have `devMode` off.

## Lessons from shipped addons
- **Targeting from a list**: only a secure button can target. `SecureActionButtonTemplate`, `type1="macro"`,
  `macrotext1="/targetexact Name Surname"`, `RegisterForClicks("AnyUp","AnyDown")` (the ActionButtonUseKeyDown
  CVar fires on down). No `SetAttribute` in combat: set it on refresh out of combat.
- **Names for the game** (whisper, invite, /target, UnitPopup menus) use the space form "Name Surname"; keep
  "Name-Surname" only as your own storage key.
- **Players nearby**: there is no list API. Addons see only nameplates (`nameplate1..40`), target, mouseover,
  focus and group units. Enumerate `nameplate1..40` (and `C_NamePlate.GetNamePlates()`) each step; the
  `NAME_PLATE_UNIT_ADDED` events miss plates already shown at load. Friendly plates are off by default
  (`nameplateShowFriends` CVar, not settable in combat).
- **Shared throttled readers** (inspect, achievement comparison): the call must return whether it really went out,
  so callers retry instead of marking the target done. Hovering will otherwise starve a background scan.
- **Other players' Statistics**: `SetAchievementComparisonUnit(unit)` -> `INSPECT_ACHIEVEMENT_READY` ->
  `GetComparisonStatistic(id)`; one at a time, needs inspect range (`CanInspect`).
- **Frames**: `Hide()` on a shown frame fires OnHide, so hook OnHide after the build-time Hide. Use
  `WowScrollBoxList` + `CreateScrollBoxListLinearView` for long lists; `UISpecialFrames` for Esc-to-close.
- **Expensive recalcs** triggered by background reads: batch them (`C_Timer.After` a few seconds), never per read.
- **Debugging in game**: log to a ring buffer in SavedVariables (`ns.Log(area, fmt, ...)`), and for silent
  features log a periodic count summary (e.g. "N tokens, N exist, N players"). After /reload, read the file.
- **Scripts**: PowerShell 5.1 `Get-Content` reads ANSI unless `-Encoding UTF8`. Lightweight git tags are not pushed
  by `--follow-tags`: `git push origin <tag>`. Run .bat from bash as `cmd.exe //c "path\\to\\x.bat args"`.
- **Naming**: check CurseForge for the name before the first release; a rename touches SavedVariables, slash
  commands, comm prefix, folders and changelogs (copy players' SavedVariables to the new names once).

## Tooling
- VS Code + Ketho's *WoW API* extension (Mainline flavor), LuaLS (Lua 5.1).
- Libraries in `_template/AddonName/Libs` (LibStub, CallbackHandler, LibDataBroker, AceGUI, AceConfig, AceComm,
  LibSerialize, LibDeflate). Remove unused ones from `Libs/embeds.xml` per addon.
- In game: `/dump`, `/fstack`, `/etrace`, `/tinspect`, BugSack, `/console scriptErrors 1`, `/api`.
- API reference: warcraft.wiki.gg (Mainline + Patch 12.0 secret values pages).
- Publish on CurseForge/Wago with game version **WoW Forever**.
