# Guild Blacklist

Shared guild blacklist addon for WoW Forever. It syncs automatically to every guildmate who has the addon, and banned players' names show in black.

## Commands (all act on your current target)
- `/gban <reason>`: ban the player.
- `/gwarn <reason>`: warn about the player (no black name).
- `/gabsolve [reason]`: clear the player.
- `/blacklist` or `/sgbl`: open the list.

You can also right-click a player, or add players by name in the list window.

## Features
- Each report stores the reporter, the player, the reason, and the date and time.
- Banned players have black names on nameplates and unit frames.
- When you meet a banned or warned player, a popup shows the latest reason, at most once a day per player.
- Nothing is deleted. Absolving adds a new entry, so the full history stays visible.
- Names without a surname are saved as warnings only.
- Guild members can't be blacklisted.
- The list syncs automatically, and only from guild members.
- Minimap button. The list window has search and filters.

## Starting list
Put a guild's existing list in `SupGuildBlacklist/SeedData.lua` (gitignored):

```lua
local _, ns = ...
ns.SeedData = {
    { at = 1794500000, by = "Reporter", t = "Name Surname", r = "reason" },
}
```

## Development
`test.bat SupGuildBlacklist [deploy]` runs syntax, lint and offline tests. See `CLAUDE.md`.
