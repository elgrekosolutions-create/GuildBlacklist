# SupGuildBlacklist changelog

## Unreleased

## 0.5.0
- The minimap button (and /sgbl) now opens the list window on the first click.
- Faster, lighter guild sync: guildmates compare their lists by year, month and day and only exchange what differs. Works alongside older versions.
- Reports you make while on a character outside the guild now reach the guild once you log in on a guild character.
- Sync never runs in combat or inside dungeons, raids and battlegrounds, and in the open world it does a little work per frame so it can't cause lag.
- Reports on players who later join the guild are kept in the shared list but no longer shown.

## 0.4.2
- History entries in the list window show the full reason (no more cut-off text) in a larger, easier to read font.

- Status is now shown by name color everywhere (red = blacklisted, yellow = warning, green = cleared) instead of mixed "banned"/"blacklisted"/"warning" labels.
- Right-click the minimap button for options; the list window has an Options button.
- The Undo button only shows on your own reports (others are cleared with Absolve player).
- Fixed the player name overlapping the buttons in the list window.
- Options panel (Esc > Options > AddOns, or /sgbl options).
- Alert popups now only show when a listed player is in your group or raid, whispers you (or you whisper them), invites you or opens a trade. Alerts for anyone you target or hover (e.g. in a city) are an option, off by default.
- Blacklist and Warn options in more right-click menus (Recent Allies, chat names, Battle.net friends).
- The right-click menu entries no longer appear on NPCs, pets, yourself or guildmates.
- New icon (addon list, minimap button).

## 0.4.1
- Status is now shown by name color everywhere (red = blacklisted, yellow = warning, green = cleared) instead of mixed "banned"/"blacklisted"/"warning" labels.
- Right-click the minimap button for options; the list window has an Options button.
- The Undo button only shows on your own reports (others are cleared with Absolve player).
- Fixed the player name overlapping the buttons in the list window.
- Options panel (Esc > Options > AddOns, or /sgbl options).
- Alert popups now only show when a listed player is in your group or raid, whispers you (or you whisper them), invites you or opens a trade. Alerts for anyone you target or hover (e.g. in a city) are an option, off by default.
- Blacklist and Warn options in more right-click menus (Recent Allies, chat names, Battle.net friends).
- The right-click menu entries no longer appear on NPCs, pets, yourself or guildmates.
- New icon (addon list, minimap button).

## 0.4.0
- Right-click the minimap button for options; the list window has an Options button.
- The Undo button only shows on your own reports (others are cleared with Absolve player).
- Fixed the player name overlapping the buttons in the list window.
- Options panel (Esc > Options > AddOns, or /sgbl options).
- Alert popups now only show when a listed player is in your group or raid, whispers you (or you whisper them), invites you or opens a trade. Alerts for anyone you target or hover (e.g. in a city) are an option, off by default.
- Blacklist and Warn options in more right-click menus (Recent Allies, chat names, Battle.net friends).
- The right-click menu entries no longer appear on NPCs, pets, yourself or guildmates.
- New icon (addon list, minimap button).

## 0.3.0
- Guild members can never be blacklisted or warned: every ban and warning checks the current guild list (a name without a surname is refused if any member has that first name).
- Players who join the guild are no longer shown as blacklisted (no black name, tooltip line or popup); their history is kept.
- Shared data is checked before it is added: no reports on guild members, no impossible dates, no forged entries, no chat links or colour codes.
- Sync scales to very large lists: only the parts of the list that differ are compared, data travels in small pieces, and a new member catches up from one guildmate instead of all of them, and only about 3 guildmates answer a sync check however big the guild is. Not compatible with 0.2.0: everyone needs this version to sync.
- Spam protection on sync: size and rate limits per player, a cap on new reports per player, flooding players are ignored until /reload, and nothing is processed during combat.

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
