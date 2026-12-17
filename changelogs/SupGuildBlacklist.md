# SupGuildBlacklist changelog

## Unreleased

## 0.2.0
- First version: shared guild blacklist that syncs automatically with guildmates who have the addon.
- Reports keep the reporter, the player, the reason ("No reason given" if empty) and the date and time.
- Absolve a player, or undo a single report, without deleting anything: the full history stays visible.
- Blacklisted players are shown with a black name on nameplates, party/raid frames and target/focus frames, get a tooltip warning, and trigger a warning when they join your group.
- /gban <reason> blacklists your target; /gwarn <reason> adds a warning on your target (no black name).
- Meeting a banned or warned player (target, mouseover, group) shows a popup with the latest reason, at most once a day per player (a new report shows it again).
- Reports without a surname are always warnings (no black name), and their reason starts with "Surname missing, so this match is not certain."
- /gabsolve [reason] absolves your target (the history is kept).
- Includes the existing Discord blacklist (44 players) with its original reporters and dates.
- Minimap button: click to open the list, drag to move it; /sgbl minimap hides it.
- The list shows each player's latest reason, with Bans / Warnings / Absolved filters.
- Window (/sgbl or /blacklist), right-click "Blacklist..." on players, and slash commands.
