# WoW Forever reference data (dev only, never shipped)

Local lookup data for designing around Forever's classes: talent trees, abilities and spell IDs.
Rebuild the derived files with `node tools/reference/build-forever.js`.

## What's here
- `classes/<Class>.md`: each class's three talent trees, with grid position, max rank, talent node ID, spell ID, prerequisites, level and description. Also the trained abilities, with every spell ID that has that name (the ranks), the levels they're learned at, cost, cast time, cooldown, range and roles.
- `spells.tsv`: one row per spell ID (`id, name, class, tree, kind, rank, level, text`), about 3000 rows. Search it with grep, for example `grep -P "\tBloom\t" spells.tsv`.
- `raw/`: the downloaded source dumps, unchanged. The sshillyer files and everything generated are gitignored (no license). On a fresh clone, download `data/data.json`, `data/pulls/2026-11-03-talents.json` and `data/pulls/2026-11-03-tooltips.json` from https://raw.githubusercontent.com/sshillyer/forever-spellbook/main/ into `raw/` as `sshillyer-<file name>`, then rebuild.

## Key facts learned from this data
- **Talent ranks share one spell ID.** All 356 multi-rank talents use the same spell ID for every rank (Ignite is 11119 at ranks 1–5), so `IsPlayerSpell` only tells you the talent is known. The rank has to come from the talent node (`C_Traits.GetNodeInfo(configID, nodeID)`; node IDs are in `classes/*.md`).
- Forever has new talents that Classic doesn't, such as Bloom (1328621, Restoration). Some IDs in the 1.3M range are Forever-only.
- Ability ranks each have their own spell ID (Classic style). `Data/SpellRanks.lua` (from PrettyTooltip) has their coefficients.

## Sources (pulled 2026-11-30)
| File | Source | License | Notes |
|---|---|---|---|
| `raw/sshillyer-*.json` | [sshillyer/forever-spellbook](https://github.com/sshillyer/forever-spellbook): Wowhead Forever talent calculator and tooltips, pulled 2026-10-23 and 2026-11-03 | **none stated**: local reference only, don't redistribute or ship | main source: talents (per-rank text, node IDs), abilities, tooltips |
| `raw/theforeverguides-talents.json` | [theforeverguides/wow-forever-data](https://github.com/theforeverguides/wow-forever-data): client build 1.60.1.70707 | MIT | tree layout and total points |
| `raw/CKozanecki-forever-spells*.json` | [CKozanecki/FriendlyForever](https://github.com/CKozanecki/FriendlyForever): datamined from client build 1.60.1.70685 | MIT | only about 145 buff spells, but full client tables (SpellEffect, SpellMisc with missile `Speed`, SpellPower) |
| (already used) | [FallenShard/PrettyTooltip](https://github.com/FallenShard/PrettyTooltip) `Data/SpellParts.lua` | MIT | rank coefficients, imported into `Data/SpellRanks.lua` |

Other community sources not downloaded:
- [MAF2414/wow-forever-talents](https://github.com/MAF2414/wow-forever-talents): Forever vs Classic Era talent comparison viewer. Its data is embedded in an HTML page.
- foreverdiff.com, wowfdb.com and Wowhead's `/forever` pages: browsable diffs and tooltips.

All of this is pre-launch or beta data, and Blizzard is still tuning. Check numbers in game (log or probe) before relying on them.
