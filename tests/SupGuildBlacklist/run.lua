-- Offline scenario tests for SupGuildBlacklist. Run by test.bat SupGuildBlacklist (from the repo root).
package.path = "tools/sim/?.lua;" .. package.path
local print = print -- wowmock replaces the global print

local failures, passed = 0, 0
local function check(cond, msg)
    if cond then passed = passed + 1 else failures = failures + 1; print("  FAIL: " .. msg) end
end

local guild = { "Me-Sup", "Bob-Builder", "Alice-Wonder" }
function GetNumGuildMembers() return #guild end
function GetGuildRosterInfo(i) return guild[i] end
function GetNormalizedRealmName() return "Sup" end
function GetServerTime() return 1765900000 end

local function setup()
    package.loaded.wowmock = nil
    SupGuildBlacklistDB, SupGuildBlacklistCharDB = nil, nil
    local M = require("wowmock")
    M.guild = true
    M.unit("player", { name = "Me", guid = "Player-1-0001", level = 60, health = 5000, max = 5000, isPlayer = true })
    local ns = M.loadAddon("SupGuildBlacklist", "SupGuildBlacklist")
    M.boot("SupGuildBlacklist")
    return M, ns
end

local function decode(text)
    local LD, LS = LibStub("LibDeflate"), LibStub("LibSerialize")
    local _, msg = LS:Deserialize(LD:DecompressDeflate(LD:DecodeForWoWAddonChannel(text)))
    return msg
end
local function encode(op, p)
    local LD, LS = LibStub("LibDeflate"), LibStub("LibSerialize")
    return LD:EncodeForWoWAddonChannel(LD:CompressDeflate(LS:Serialize({ op = op, p = p })))
end

do -- loading and names
    local M, ns = setup()
    check(#M.errors == 0, "loads: no Lua errors " .. table.concat(M.errors, "; "))
    local D = ns.Data
    check(D.Key("jack smith") == "Jack-Smith", "key: space form")
    check(D.Key(" JACK-SMITH ") == "Jack-Smith", "key: dash form")
    check(D.Key("jack") == "Jack", "key: short")
    check(D.Key("") == nil, "key: empty")
    check(ns.me == "Me-Sup", "me: " .. tostring(ns.me))
end

do -- report, absolve, history
    local M, ns = setup()
    local D = ns.Data
    local e = ns.Report("griefer smith", "")
    check(e and e.r == "No reason given", "report: default reason")
    check(e and e.by == "Me-Sup" and e.t == "Griefer-Smith" and e.at == 1765900000, "report: fields")
    check(D.IsListed("Griefer-Smith"), "report: listed")
    check(not D.IsListed("Griefer-Other"), "report: other surname not listed")
    local sent = M.comm.sent[#M.comm.sent]
    check(sent and sent.dist == "GUILD" and decode(sent.text).op == "N", "report: broadcast to guild")

    check(ns.Absolve("Griefer-Smith", "paid back"), "absolve: ok")
    check(not D.IsListed("Griefer-Smith"), "absolve: cleared")
    check(#D.History("Griefer-Smith") == 2, "absolve: history kept")
    check(D.Get(e.id) ~= nil, "absolve: original report still stored")

    GetServerTime = function() return 1765900100 end
    local e2 = ns.Report("Griefer-Smith", "again")
    ns.Report("Griefer-Smith", "and again")
    check(#D.ActiveReports("Griefer-Smith") == 2, "re-report: listed again")
    ns.Absolve("Griefer-Smith", "mistake", e2.id)
    check(#D.ActiveReports("Griefer-Smith") == 1, "undo one report: other stays")
    check(#D.History("Griefer-Smith") == 5, "undo: history has 5 entries")

    check(ns.Report("Bob Builder", "x") == nil, "guildmate cannot be reported")
    check(#M.errors == 0, "report: no Lua errors")
    GetServerTime = function() return 1765900000 end
end

do -- no-surname entry matches any surname, as an uncertain warning
    local _, ns = setup()
    local e = ns.Report("Ninja", "loot")
    check(e.s == "warn" and not ns.Data.IsBanned("Ninja-Anything"), "no surname: warning, not ban")
    check(e.r == "Surname missing, so this match is not certain. loot", "no surname: reason prefixed: " .. e.r)
    local e2 = ns.Report("Ghost", "")
    check(e2.r == "Surname missing, so this match is not certain. No reason given", "no surname: empty reason")
    ns.Data.Merge({ { id = "q#1", k = "report", t = "Synced", by = "Bob-Builder", r = "x", at = 1 } })
    check(ns.Data.IsListed("Synced") and not ns.Data.IsBanned("Synced"), "no surname via sync: warning")
    check(ns.Data.IsListed("Ninja-Anything"), "short entry matches full name")
    check(ns.Absolve("Ninja-Anything", "ok"), "absolve via full name finds short entry")
    check(not ns.Data.IsListed("Ninja"), "short entry absolved")
end

do -- sync
    local M, ns = setup()
    local D = ns.Data
    M.deliver("SGBL1", encode("N", { { id = "Bob-Builder#1#1", k = "report", t = "Evil", by = "Bob-Builder", r = "", at = 5 } }),
        "GUILD", "Bob-Builder")
    check(D.IsListed("Evil"), "sync N: author's entry merged")
    M.deliver("SGBL1", encode("N", { { id = "x#1", k = "report", t = "Framed", by = "Alice-Wonder", r = "", at = 5 } }),
        "GUILD", "Bob-Builder")
    check(not D.IsListed("Framed"), "sync N: entry by someone else rejected")
    M.deliver("SGBL1", encode("E", { { id = "y#1", k = "report", t = "Other", by = "Alice-Wonder", r = "r", at = 6 } }),
        "WHISPER", "Stranger-Out")
    check(not D.IsListed("Other"), "sync: whisper from non-guild ignored")

    M.comm.sent = {}
    M.deliver("SGBL1", encode("H", "deadbeef:9"), "GUILD", "Alice-Wonder")
    M.advance(8)
    local s = M.comm.sent[1]
    check(s and s.op == nil and s.dist == "WHISPER" and s.target == "Alice-Wonder" and decode(s.text).op == "I",
        "sync H: answered with id list")

    M.comm.sent = {}
    M.deliver("SGBL1", encode("I", { "z#1" }), "WHISPER", "Alice-Wonder")
    local ops = {}
    for _, m in ipairs(M.comm.sent) do ops[decode(m.text).op] = decode(m.text).p end
    local hasEvil = false
    for _, e in ipairs(ops.E or {}) do if e.t == "Evil" then hasEvil = true end end
    check(hasEvil, "sync I: sends what they lack")
    ns.LoadSeed({ { at = 1, by = "Rep", t = "Seedy Guy", r = "x" }, { at = 2, by = "Rep", t = "Loner", r = "" } })
    check(ns.Data.IsBanned("Seedy Guy") and not ns.Data.IsBanned("Loner") and ns.Data.IsListed("Loner"),
        "seed: loaded, no-surname as warning")
    check(select(2, ns.Data.Lookup("Loner-Any"))[1].r:find("^Surname missing"), "seed: no-surname reason prefixed")
    check(#ns.LoadSeed({ { at = 1, by = "Rep", t = "Seedy Guy", r = "x" } }) == 0, "seed: loading twice adds nothing")
    check(ops.W and ops.W[1] == "z#1", "sync I: asks for what we lack")
    M.deliver("SGBL1", encode("E", { { id = "z#1", k = "absolve", t = "Evil", by = "Alice-Wonder", r = "", at = 9 } }),
        "WHISPER", "Alice-Wonder")
    check(not D.IsListed("Evil"), "sync E: absolve merged")
    local before = D.Hash()
    M.deliver("SGBL1", encode("E", { { id = "z#1", k = "absolve", t = "Evil", by = "Alice-Wonder", r = "", at = 9 } }),
        "WHISPER", "Alice-Wonder")
    check(D.Hash() == before, "sync E: duplicate is a no-op")
    check(#M.errors == 0, "sync: no Lua errors " .. table.concat(M.errors, "; "))
end

do -- slash
    local M, ns = setup()
    ns.UI.Slash("add Rude-Guy spammed trade")
    local key, active = ns.Data.Lookup("Rude Guy")
    check(key == "Rude-Guy" and active[1].r == "spammed trade", "slash add")
    ns.UI.Slash("absolve rude-guy")
    check(not ns.Data.IsListed("Rude-Guy"), "slash absolve")
    check(#M.errors == 0, "slash: no Lua errors")
end

do -- warnings, /gban, /gwarn, alert cooldown
    local M, ns = setup()
    local D = ns.Data
    UnitFullName = function(u) local x = M.units[u]; if x then return x.name, x.realm end end
    M.unit("target", { name = "Shady", realm = "Dealer", guid = "Player-1-0009", level = 60, health = 1, max = 1, isPlayer = true })
    ns.UI.Warn("talks a lot")
    local key, active, banned = D.Lookup("Shady-Dealer")
    check(key and active[1].s == "warn" and banned == false, "gwarn: warning, not a ban")
    check(D.IsListed("Shady-Dealer") and not D.IsBanned("Shady-Dealer"), "gwarn: listed but not banned")
    local shown = {}
    StaticPopup_Show = function(which, text) shown[#shown + 1] = { which, text } end
    check(ns.Mark.Alert("Shady-Dealer"), "alert: first time shown")
    check(shown[1] and shown[1][2]:find("talks a lot", 1, true) and shown[1][2]:find("WARNING", 1, true), "alert: warning text")
    check(not ns.Mark.Alert("Shady-Dealer"), "alert: cooldown blocks repeat")
    GetServerTime = function() return 1765900000 + 86401 end
    check(ns.Mark.Alert("Shady-Dealer"), "alert: shown again after a day")
    ns.UI.Ban("ninja looted")
    check(D.IsBanned("Shady-Dealer"), "gban: banned")
    check(ns.Mark.Alert("Shady-Dealer"), "alert: new report bypasses cooldown")
    check(shown[#shown][2]:find("ninja looted", 1, true) and shown[#shown][2]:find("BLACKLISTED", 1, true),
        "alert: latest ban reason")
    ns.UI.Warn("later warning")
    ns.Mark.Alert("Shady-Dealer", true)
    check(shown[#shown][2]:find("ninja looted", 1, true), "alert: ban reason wins over a later warning")
    StaticPopup_Show = nil
    GetServerTime = function() return 1765900000 end
    check(#M.errors == 0, "warn: no Lua errors " .. table.concat(M.errors, "; "))
end

do -- dev test commands: local only, expire after 5 minutes; /gabsolve
    local M, ns = setup()
    local D = ns.Data
    UnitFullName = function(u) local x = M.units[u]; if x then return x.name, x.realm end end
    M.unit("target", { name = "Testy", realm = "Mc", guid = "Player-1-0010", level = 60, health = 1, max = 1, isPlayer = true })
    check(ns.UI.Cmd.gbantest ~= nil, "dev: test commands registered")
    M.comm.sent = {}
    local before = D.Hash()
    ns.UI.Cmd.gbantest("test ban")
    check(D.IsBanned("Testy-Mc"), "gbantest: banned locally")
    check(#M.comm.sent == 0 and D.Hash() == before, "gbantest: not sent, not saved")
    check(ns.Absolve("Testy-Mc", "x") == nil, "real absolve refuses test-only reports")
    ns.UI.Cmd.gabsolvetest("")
    check(not D.IsListed("Testy-Mc"), "gabsolvetest: cleared")
    ns.UI.Cmd.gwarntest("")
    check(D.IsListed("Testy-Mc") and not D.IsBanned("Testy-Mc"), "gwarntest: warned")
    M.advance(301)
    check(#D.History("Testy-Mc") == 0, "test entries removed after 5 minutes")
    ns.UI.Cmd.gban("real")
    ns.UI.Cmd.gabsolve("")
    check(not D.IsListed("Testy-Mc") and #D.History("Testy-Mc") == 2, "gabsolve: absolves target, keeps history")
    check(D.History("Testy-Mc")[2].r == "No reason given", "gabsolve: optional reason")
    check(#M.errors == 0, "dev: no Lua errors " .. table.concat(M.errors, "; "))
end

do -- minimap button
    local M, ns = setup()
    check(_G.SupGuildBlacklistMinimapButton ~= nil, "minimap: button created")
    ns.UI.Slash("minimap")
    check(ns.db.minimap.hide == true and not _G.SupGuildBlacklistMinimapButton:IsShown(), "minimap: hidden by /sgbl minimap")
    check(#M.errors == 0, "minimap: no Lua errors " .. table.concat(M.errors, "; "))
end

print(string.format("%d passed, %d failed", passed, failures))
if failures > 0 then os.exit(1) end
