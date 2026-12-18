-- Longevity benchmark: how the addon behaves with years of entries. Run: tools\bin\lua tests\SupGuildBlacklist\bench.lua
package.path = "tools/sim/?.lua;" .. package.path
local print = print
local guild = { "Me-Sup", "Bob-Builder", "Alice-Wonder" }
function GetNumGuildMembers() return #guild end
function GetGuildRosterInfo(i) return guild[i] end
function GetNormalizedRealmName() return "Sup" end
local NOW = 1765900000 + 5 * 365 * 86400
function GetServerTime() return NOW end

local function setup()
    package.loaded.wowmock = nil
    SupGuildBlacklistDB, SupGuildBlacklistCharDB = nil, nil
    local M = require("wowmock")
    M.guild = true
    M.unit("player", { name = "Me", guid = "Player-1-0001", level = 60, health = 1, max = 1, isPlayer = true })
    local ns = M.loadAddon("SupGuildBlacklist", "SupGuildBlacklist")
    M.boot("SupGuildBlacklist")
    return M, ns
end
local LD, LS = LibStub and nil, nil
local function enc(op, p)
    LD, LS = LibStub("LibDeflate"), LibStub("LibSerialize")
    return LD:EncodeForWoWAddonChannel(LD:CompressDeflate(LS:Serialize({ op = op, p = p })))
end
local function ms(f) local t = os.clock(); f(); return (os.clock() - t) * 1000 end

-- realistic years: each target 1-4 entries, 20% absolved, long reasons, 40 reporters
local function generate(targets)
    local list, n = {}, 0
    local reason = "Ninja looted the boss item in a pug and left the group straight after, then insulted the raid leader"
    for i = 1, targets do
        local t = "Target" .. i .. "-Sur" .. (i % 97)
        local by = "Reporter" .. (i % 40) .. "-Guild"
        local at = 1704067200 + i * 3000
        for j = 1, 1 + i % 4 do
            n = n + 1
            list[#list + 1] = { id = by .. "#" .. (at + j) .. "#" .. n, k = "report", t = t, by = by, r = reason,
                at = at + j, s = (i % 3 == 0) and "warn" or nil }
        end
        if i % 5 == 0 then
            n = n + 1
            list[#list + 1] = { id = by .. "#" .. (at + 9) .. "#" .. n, k = "absolve", t = t, by = by, r = "sorted", at = at + 9 }
        end
    end
    return list
end

for _, targets in ipairs({ 500, 2000, 5000, 20000 }) do
    local M, ns = setup()
    local D = ns.Data
    local list = generate(targets)
    local r = {}
    r.merge = ms(function() D.Merge(list) end)
    local store = SupGuildBlacklistDB.entries
    r.attach = ms(function() D.Attach(store) end)
    local sv = LibStub("LibSerialize"):Serialize(store)
    r.lookups = ms(function() for i = 1, 1000 do D.Lookup("Target" .. (i * 7 % targets + 1) .. "-Sur1") end end)
    r.hash = ms(function() D.Hash() end)
    r.targets = ms(function() D.Targets() end)
    ScrollBoxConstants = ScrollBoxConstants or { RetainScrollPosition = true }
    CreateDataProvider = CreateDataProvider or function(t) return t end
    ns.UI.Toggle(); if not SupGuildBlacklistFrame:IsShown() then ns.UI.Toggle() end
    r.ui = ms(function() ns.UI.Refresh() end)
    -- one new report while the window is open (every change refreshes)
    r.shown = SupGuildBlacklistFrame and SupGuildBlacklistFrame:IsShown()
    r.report = ms(function() ns.Report("Fresh-Player", "x") end)
    local buckets = D.Buckets()
    -- old member answers a brand-new member: their B (empty), then their I (empty ids, all buckets)
    local empty, allEmpty = {}, {}
    for b = 1, D.BUCKETS do empty[b] = 0; allEmpty[b] = { b, {} } end
    M.comm.sent = {}
    r.answer = ms(function()
        M.deliver("SGBL2", ns.Sync.Encode("B", empty), "WHISPER", "Bob-Builder"); M.advance(0.2)
        M.deliver("SGBL2", ns.Sync.Encode("I", allEmpty), "WHISPER", "Bob-Builder")
        M.advance(60)
    end)
    local eMsgs, bytes, biggest = {}, 0, 0
    for _, m in ipairs(M.comm.sent) do
        bytes = bytes + #m.text
        if #m.text > biggest then biggest = #m.text end
        if m.text and LibStub("LibSerialize") then eMsgs[#eMsgs + 1] = m.text end
    end
    local sentCount = #M.comm.sent
    -- the new member receives everything
    local M2, ns2 = setup()
    M2.deliver("SGBL2", ns2.Sync.Encode("B", buckets), "WHISPER", "Bob-Builder"); M2.advance(1)
    r.receive = ms(function()
        for _, t in ipairs(eMsgs) do M2.deliver("SGBL2", t, "WHISPER", "Bob-Builder") end
        M2.advance(120)
    end)
    local same = ns2.Data.Hash() == ns.Data.Hash()
    print(string.format("%6d targets %6d entries | merge %4.0f ms attach %4.0f ms | 1000 lookups %3.0f ms | targets %3.0f ms"
        .. " ui %3.0f ms%s report %4.0f ms | saved ~%4.0f KB | full catch-up: %d msgs, %.0f KB, biggest %.1f KB, "
        .. "~%.0f min at 800 B/s, answer cpu %.0f ms, receive cpu %.0f ms, %s %s",
        targets, #list, r.merge, r.attach, r.lookups, r.targets, r.ui, r.shown and "" or " (hidden!)", r.report,
        #sv / 1024, sentCount, bytes / 1024, biggest / 1024, bytes / 800 / 60, r.answer, r.receive,
        same and "IN SYNC" or ("NOT IN SYNC " .. ns2.Data.Count() .. "/" .. ns.Data.Count()),
        #M.errors + #M2.errors > 0 and ("ERRORS " .. tostring(M.errors[1] or M2.errors[1])) or ""))
end
