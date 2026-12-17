-- Seed: the blacklist carried over from Discord. Every copy of the addon adds these with the same ids,
-- so they merge into one history guild-wide. Absolving a seeded player is a normal absolve entry.
-- Format: { at = epoch (server time), by = "Reporter", t = "Target or Target-Surname", r = "reason" }
local _, ns = ...

--- Add seed rows; reports without a surname become warnings with the uncertainty note (see Data).
function ns.LoadSeed(rows)
    local list = {}
    for _, s in ipairs(rows) do
        local t, by = ns.Data.Key(s.t), ns.Data.Key(s.by)
        if t and by then
            list[#list + 1] = { id = "seed#" .. t .. "#" .. s.at, k = "report", t = t, by = by,
                r = ns.Data.ReportReason(t, s.r), at = s.at }
        end
    end
    return ns.Data.Merge(list, true)
end

-- SeedData.lua holds the actual list; it is kept out of the public repo (the game skips a missing file).
ns:On("ID_LOADED", function() ns.LoadSeed(ns.SeedData or {}) end)
