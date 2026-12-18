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
    local T = 1765800000
    local function deliver(op, p, dist, sender) M.deliver("SGBL2", encode(op, p), dist, sender); M.advance(0.2) end
    local function rep(id, t, by, at, k) return { id = id, k = k or "report", t = t, by = by, r = "", at = at or T } end
    deliver("N", { rep("Bob-Builder#1#1", "Evil", "Bob-Builder") }, "GUILD", "Bob-Builder")
    check(D.IsListed("Evil"), "sync N: author's entry merged")
    deliver("N", { rep("Alice-Wonder#1#1", "Framed", "Alice-Wonder") }, "GUILD", "Bob-Builder")
    check(not D.IsListed("Framed"), "sync N: entry by someone else rejected")
    deliver("E", { rep("Alice-Wonder#1#2", "Other", "Alice-Wonder") }, "WHISPER", "Stranger-Out")
    check(not D.IsListed("Other"), "sync: whisper from non-guild ignored")

    M.comm.sent = {}
    deliver("H", "deadbeef:9", "GUILD", "Alice-Wonder")
    M.advance(8)
    local s = M.comm.sent[1]
    check(s and s.dist == "WHISPER" and s.target == "Alice-Wonder" and decode(s.text).op == "B"
        and #decode(s.text).p == D.BUCKETS, "sync H: answered with bucket fingerprints")

    -- Alice has one entry we lack, and none of ours: we send our ids for the buckets that differ
    local theirId = "Alice-Wonder#9#1"
    local evilId = "Bob-Builder#1#1"
    local theirB = {}
    for b = 1, D.BUCKETS do theirB[b] = 0 end
    theirB[D.Bucket(theirId)] = D.IdHash(theirId) .. ":1"
    M.comm.sent = {}
    deliver("B", theirB, "WHISPER", "Alice-Wonder")
    M.advance(1)
    local sentIds = {}
    for _, m in ipairs(M.comm.sent) do
        local d = decode(m.text)
        if d.op == "I" then for _, part in ipairs(d.p) do for _, id in ipairs(part[2]) do sentIds[id] = part[1] end end end
    end
    check(sentIds[evilId] == D.Bucket(evilId), "sync B: our ids sent for differing buckets")
    -- their I for the bucket holding their entry (and Evil's bucket, empty): we send Evil, ask for theirs
    M.comm.sent = {}
    local parts = { { D.Bucket(theirId), { theirId } } }
    if D.Bucket(evilId) ~= D.Bucket(theirId) then parts[2] = { D.Bucket(evilId), {} } end
    deliver("I", parts, "WHISPER", "Alice-Wonder")
    M.advance(1)
    local ops = {}
    for _, m in ipairs(M.comm.sent) do ops[decode(m.text).op] = decode(m.text).p end
    local hasEvil = false
    for _, e in ipairs(ops.E or {}) do if e.t == "Evil" then hasEvil = true end end
    check(hasEvil, "sync I: sends what they lack")
    check(ops.W and ops.W[1] == theirId, "sync I: asks for what we lack")
    ns.LoadSeed({ { at = 1, by = "Rep", t = "Seedy Guy", r = "x" }, { at = 2, by = "Rep", t = "Loner", r = "" } })
    check(ns.Data.IsBanned("Seedy Guy") and not ns.Data.IsBanned("Loner") and ns.Data.IsListed("Loner"),
        "seed: loaded, no-surname as warning")
    check(select(2, ns.Data.Lookup("Loner-Any"))[1].r:find("^Surname missing"), "seed: no-surname reason prefixed")
    check(#ns.LoadSeed({ { at = 1, by = "Rep", t = "Seedy Guy", r = "x" } }) == 0, "seed: loading twice adds nothing")
    local abs = rep("Alice-Wonder#9#1", "Evil", "Alice-Wonder", T + 9, "absolve")
    deliver("E", { abs }, "WHISPER", "Alice-Wonder")
    M.advance(3)
    check(not D.IsListed("Evil"), "sync E: absolve merged")
    local before = D.Hash()
    deliver("E", { abs }, "WHISPER", "Alice-Wonder")
    check(D.Hash() == before, "sync E: duplicate is a no-op")

    -- validation of shared data
    deliver("E", { rep("Alice-Wonder#2#1", "Bob-Builder", "Alice-Wonder") }, "WHISPER", "Alice-Wonder")
    -- kept (every copy must hold the same log or sync never settles) but never shown or alerted
    local function shown(key) for _, t in ipairs(D.Targets()) do if t.key == key then return true end end end
    check(D.Get("Alice-Wonder#2#1") and not shown("Bob-Builder") and not ns.Mark.Alert("Bob-Builder", true),
        "validate: report on a guild member kept but hidden")
    deliver("E", { rep("Alice-Wonder#2#2", "Bob", "Alice-Wonder") }, "WHISPER", "Alice-Wonder")
    check(D.Get("Alice-Wonder#2#2") and not shown("Bob"),
        "validate: no-surname report matching a guild first name kept but hidden")
    deliver("E", { rep("Someone-Else#2#3", "Forged-Id", "Alice-Wonder") }, "WHISPER", "Alice-Wonder")
    check(not D.IsListed("Forged-Id"), "validate: id not matching author dropped")
    deliver("E", { rep("Alice-Wonder#2#4", "Old-Time", "Alice-Wonder", 5) }, "WHISPER", "Alice-Wonder")
    check(not D.IsListed("Old-Time"), "validate: impossible date dropped")
    deliver("E", { rep("Alice-Wonder#2#5", "Future-Time", "Alice-Wonder", T + 10 ^ 7) }, "WHISPER", "Alice-Wonder")
    check(not D.IsListed("Future-Time"), "validate: future date dropped")
    deliver("E", { rep("Alice-Wonder#2#6", "Pipe|cffff0000-X", "Alice-Wonder") }, "WHISPER", "Alice-Wonder")
    check(not D.IsListed("Pipe|cffff0000-X"), "validate: escape codes in names dropped")
    local esc = rep("Alice-Wonder#2#7", "Linky-Guy", "Alice-Wonder"); esc.r = "see |Hitem:1|h[x]|h"
    deliver("E", { esc }, "WHISPER", "Alice-Wonder")
    check(D.Get("Alice-Wonder#2#7") and not D.Get("Alice-Wonder#2#7").r:find("|", 1, true),
        "validate: escape codes stripped from reasons")
    deliver("E", { rep("seed#Fake#1", "Fake-Seed", "Alice-Wonder") }, "WHISPER", "Alice-Wonder")
    check(not D.IsListed("Fake-Seed"), "validate: seed entries are never taken from others")
    deliver("E", { rep("Bob-Builder#3#1", "Unasked-For", "Bob-Builder") }, "WHISPER", "Bob-Builder")
    check(not D.IsListed("Unasked-For"), "validate: entries from someone we are not syncing with dropped")
    check(#M.errors == 0, "sync: no Lua errors " .. table.concat(M.errors, "; "))
end

do -- anti-spam
    local M, ns = setup()
    local D = ns.Data
    local L = ns.Sync.LIMITS
    local T = 1765800000
    -- too many live reports from one author
    local list = {}
    for i = 1, L.SENDER_NEW + 5 do
        list[i] = { id = "Bob-Builder#s#" .. i, k = "report", t = "Spam" .. i .. "-X", by = "Bob-Builder", r = "", at = T + i }
    end
    M.deliver("SGBL2", encode("N", list), "GUILD", "Bob-Builder"); M.advance(0.2)
    check(D.IsListed("Spam1-X") and not D.IsListed("Spam" .. (L.SENDER_NEW + 1) .. "-X"),
        "spam: new reports per author capped")
    -- message flood blocks the sender for the session
    for i = 1, L.SENDER_MSGS + 2 do M.deliver("SGBL2", encode("H", "x" .. i), "GUILD", "Alice-Wonder") end
    M.advance(1)
    M.deliver("SGBL2", encode("N", { { id = "Alice-Wonder#f#1", k = "report", t = "After-Flood", by = "Alice-Wonder",
        r = "", at = T } }), "GUILD", "Alice-Wonder"); M.advance(1)
    check(not D.IsListed("After-Flood"), "spam: flooding sender blocked")
    M.advance(700)
    M.deliver("SGBL2", encode("N", { { id = "Alice-Wonder#f#2", k = "report", t = "Later-On", by = "Alice-Wonder",
        r = "", at = T } }), "GUILD", "Alice-Wonder"); M.advance(1)
    check(not D.IsListed("Later-On"), "spam: block lasts until reload")
    -- oversized message
    M.deliver("SGBL2", string.rep("a", L.MAX_BYTES + 1), "GUILD", "Bob-Builder")
    check(#M.errors == 0, "spam: oversized message ignored quietly")
    -- in combat: held, decoded after
    M.setCombat(true)
    M.deliver("SGBL2", encode("N", { { id = "Bob-Builder#c#1", k = "report", t = "Combat-Guy", by = "Bob-Builder",
        r = "", at = T } }), "GUILD", "Bob-Builder"); M.advance(1)
    check(not D.IsListed("Combat-Guy"), "spam: not decoded in combat")
    M.setCombat(false); M.advance(1)
    check(D.IsListed("Combat-Guy"), "spam: decoded after combat")
    -- garbage
    M.deliver("SGBL2", "garbage!!", "GUILD", "Bob-Builder"); M.advance(1)
    M.deliver("SGBL2", encode("E", "notatable"), "WHISPER", "Bob-Builder"); M.advance(1)
    M.deliver("SGBL2", encode("I", { 1, {}, true }), "WHISPER", "Bob-Builder"); M.advance(1)
    check(#M.errors == 0, "spam: garbage causes no errors " .. table.concat(M.errors, "; "))
end

do -- a big guild: only ~3 members answer a differing hash
    local M, ns = setup()
    local orig, origRandom = GetGuildRosterInfo, math.random
    local n0 = #guild
    for i = 1, 97 do guild[#guild + 1] = "Member" .. i .. "-Big" end
    GetGuildRosterInfo = function(i) return guild[i], nil, nil, nil, nil, nil, nil, nil, true end
    M.fire("GUILD_ROSTER_UPDATE")
    check(ns.Guild.Online() == 100, "big guild: 100 online")
    check(math.abs(ns.Sync.AnswerChance() - 3 / 99) < 1e-9, "big guild: answer chance 3/99")
    local function asks(roll, who)
        math.random = function(a) if a then return origRandom(a) end return roll end
        M.comm.sent = {}
        M.deliver("SGBL2", encode("H", "other:1"), "GUILD", who); M.advance(8)
        math.random = origRandom
        local b = 0
        for _, m in ipairs(M.comm.sent) do if m.dist == "WHISPER" and m.target == who then b = b + 1 end end
        return b
    end
    check(asks(0.5, "Member1-Big") == 0, "big guild: most members stay quiet")
    local got = asks(0.01, "Member2-Big")
    check(got == 1, "big guild: the lucky few answer " .. got .. " " .. table.concat(M.errors, "; "))
    -- expected answers per ask across the guild
    check(99 * ns.Sync.AnswerChance() == 3, "big guild: ~3 answers per ask")
    for _ = n0 + 1, #guild do table.remove(guild) end
    GetGuildRosterInfo = orig
end

do -- reports always check the current guild list
    local M, ns = setup()
    check(ns.Report("Bob", "x") == nil, "guild check: no-surname name of a guild member's first name refused")
    check(ns.Report("Alice Wonder", "x", true) == nil, "guild check: warning on guildmate refused")
    guild[#guild + 1] = "New-Member"
    M.fire("GUILD_ROSTER_UPDATE")
    check(ns.Report("New-Member", "x") == nil, "guild check: new member refused after roster update")
    local _, err = ns.Report("Stranger-Danger", "x")
    check(err == nil, "guild check: outsider allowed")
    -- a member listed before joining is not marked
    check(ns.Data.IsListed("Stranger-Danger"), "guild check: listed")
    guild[#guild + 1] = "Stranger-Danger"
    M.fire("GUILD_ROSTER_UPDATE")
    check(not ns.Mark.Alert("Stranger-Danger", true), "guild check: no popup once they joined")
    table.remove(guild); table.remove(guild)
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
    check(shown[1] and shown[1][2]:find("talks a lot", 1, true) and shown[1][2]:find("|cffffa000Shady Dealer", 1, true), "alert: warning text")
    check(not ns.Mark.Alert("Shady-Dealer"), "alert: cooldown blocks repeat")
    GetServerTime = function() return 1765900000 + 86401 end
    check(ns.Mark.Alert("Shady-Dealer"), "alert: shown again after a day")
    ns.UI.Ban("ninja looted")
    check(D.IsBanned("Shady-Dealer"), "gban: banned")
    check(ns.Mark.Alert("Shady-Dealer"), "alert: new report bypasses cooldown")
    check(shown[#shown][2]:find("ninja looted", 1, true) and shown[#shown][2]:find("|cffff4040Shady Dealer", 1, true),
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

do -- alert triggers: group/whisper/invite/trade on, anywhere off by default
    local M, ns = setup()
    UnitFullName = function(u) local x = M.units[u]; if x then return x.name, x.realm end end
    M.unit("target", { name = "Shady", realm = "Dealer", guid = "Player-1-0009", level = 60, health = 1, max = 1, isPlayer = true })
    ns.UI.Ban("scammer")
    local shown = 0
    StaticPopup_Show = function() shown = shown + 1 end
    check(ns.db.alertAlways == false and ns.db.alertWhisper and ns.db.alertGroup, "triggers: defaults")
    M.fire("PLAYER_TARGET_CHANGED"); M.fire("UPDATE_MOUSEOVER_UNIT")
    check(shown == 0, "triggers: no popup for target/mouseover by default (city)")
    M.fire("CHAT_MSG_WHISPER", "hi", "Shady-Dealer")
    check(shown == 1, "triggers: whisper received alerts")
    SupGuildBlacklistDB.alerted = {}
    ns.db.alertWhisper = false
    M.fire("CHAT_MSG_WHISPER_INFORM", "hi", "Shady-Dealer")
    check(shown == 1, "triggers: whisper setting off")
    M.fire("PARTY_INVITE_REQUEST", "Shady-Dealer")
    check(shown == 2, "triggers: invite alerts")
    SupGuildBlacklistDB.alerted = {}
    M.unit("NPC", M.units.target)
    M.fire("TRADE_SHOW")
    check(shown == 3, "triggers: trade alerts")
    SupGuildBlacklistDB.alerted = {}
    ns.db.alertAlways = true
    M.fire("PLAYER_TARGET_CHANGED")
    check(shown == 4, "triggers: anywhere when enabled")
    ns.UI.Slash("options")
    StaticPopup_Show = nil
    check(#M.errors == 0, "triggers: no Lua errors " .. table.concat(M.errors, "; "))
end

do -- minimap button
    local M, ns = setup()
    check(_G.SupGuildBlacklistMinimapButton ~= nil, "minimap: button created")
    ns.UI.Slash("minimap")
    check(ns.db.minimap.hide == true and not _G.SupGuildBlacklistMinimapButton:IsShown(), "minimap: hidden by /sgbl minimap")
    check(#M.errors == 0, "minimap: no Lua errors " .. table.concat(M.errors, "; "))
end

do -- new protocol through the real addon: S -> T answer, G -> E, own entries offered
    local M, ns = setup()
    local D = ns.Data
    local e = ns.Report("Kadoghan Forjasombra", "ninja")
    check(e and D.Digest(0) ~= nil, "tree: own report in the tree")
    M.comm.sent = {}
    M.deliver("SGBL2", encode("S", { r = "", y = {} }), "GUILD", "Alice-Wonder"); M.advance(8)
    local t
    for _, m in ipairs(M.comm.sent) do if m.target == "Alice-Wonder" then t = decode(m.text) end end
    check(t and t.op == "T" and t.p.s == 1 and #t.p.have == 1 and t.p.have[1] == math.floor(D.DayKey(e.at) / 10000),
        "S: answered with the year they lack")
    M.comm.sent = {}
    M.deliver("SGBL2", encode("G", { math.floor(D.DayKey(e.at) / 10000) }), "WHISPER", "Alice-Wonder"); M.advance(1)
    local got = M.comm.sent[1] and decode(M.comm.sent[1].text)
    check(got and got.op == "E" and got.p[1].id == e.id, "G: whole year sent")
    -- their answer the other way: they hold an entry we lack, we ask with G and take the E
    M.comm.sent = {}
    local theirs = { id = "Alice-Wonder#1797600000#1", k = "report", t = "Far-Away", by = "Alice-Wonder", r = "x",
        at = 1765800000 }
    local year = math.floor(D.DayKey(theirs.at) / 10000)
    M.deliver("SGBL2", encode("T", { s = 1, have = { year } }), "WHISPER", "Alice-Wonder"); M.advance(1)
    local g = M.comm.sent[1] and decode(M.comm.sent[1].text)
    check(g and g.op == "G" and g.p[1] == year, "T have: asked with G")
    M.deliver("SGBL2", encode("E", { theirs }), "WHISPER", "Alice-Wonder"); M.advance(3)
    check(D.IsListed("Far-Away"), "E after our G: merged")
    check(#M.errors == 0, "new sync: no Lua errors " .. table.concat(M.errors, "; "))
end

do -- no sync work in instances or combat; one job per frame in the world
    local M, ns = setup()
    local D = ns.Data
    local orig = IsInInstance
    IsInInstance = function() return true, "party" end
    local function msg(i) return encode("N", { { id = "Bob-Builder#p#" .. i, k = "report", t = "Inst" .. i .. "-X",
        by = "Bob-Builder", r = "", at = 1765800000 } }) end
    for i = 1, 5 do M.deliver("SGBL2", msg(i), "GUILD", "Bob-Builder") end
    M.comm.sent = {}
    M.advance(120)
    check(not D.IsListed("Inst1-X"), "instance: messages held")
    check(#M.comm.sent == 0, "instance: heartbeat and answers held")
    IsInInstance = orig
    M.fire("PLAYER_ENTERING_WORLD")
    M.advance(2 / 60 + 0.001) -- two frames
    local n = 0
    for i = 1, 5 do if D.IsListed("Inst" .. i .. "-X") then n = n + 1 end end
    check(n >= 1 and n <= 2, "world: one message per frame (" .. n .. " after 2 frames)")
    M.advance(1)
    check(D.IsListed("Inst5-X"), "world: all handled after leaving")
    M.setCombat(true)
    ns.Sync.Hello()
    check(#M.comm.sent == 0, "combat: no hello")
    M.setCombat(false)
    check(#M.errors == 0, "pause: no Lua errors " .. table.concat(M.errors, "; "))
end

do -- dev rewind / restore
    local M, ns = setup()
    local D = ns.Data
    ns.Report("Recent-Guy", "x")
    local n = D.TreeCount()
    ns.devInstall = true
    ns.UI.Slash("dev rewind 1")
    check(D.TreeCount() == n - 1 and not D.IsListed("Recent-Guy"), "dev rewind: recent entry removed")
    ns.UI.Slash("dev restore")
    check(D.TreeCount() == n and D.IsListed("Recent-Guy"), "dev restore: back")
    -- alone: rewind, start the test peer, sync brings everything back (also outside a guild)
    for i = 1, 30 do ns.Report("Old" .. i .. "-Guy", "x") end
    local full = D.TreeCount()
    ns.UI.Slash("dev rewind 1")
    check(D.TreeCount() == 0, "dev solo: rewound to empty")
    M.guild = false
    local origIG = IsInGuild
    IsInGuild = function() return false end
    ns.UI.Slash("dev peer")
    M.advance(5)
    ns.UI.Slash("sync")
    M.advance(30)
    check(D.TreeCount() == full, "dev solo: peer gave everything back (" .. D.TreeCount() .. "/" .. full .. ")")
    -- and the other way: an entry only we have reaches the peer
    ns.Report("Solo-Only", "x")
    ns.UI.Slash("sync")
    M.advance(30)
    ns.UI.Slash("dev")
    IsInGuild = origIG
    ns.UI.Slash("dev peer off")
    check(#M.errors == 0, "dev: no Lua errors " .. table.concat(M.errors, "; "))
end

do -- sync between many copies over a simulated network (tests/SupGuildBlacklist/net.lua)
    setup()
    local t0 = os.clock()
    dofile("tests/SupGuildBlacklist/net.lua")(check, { LS = LibStub("LibSerialize"), LD = LibStub("LibDeflate") })
    print(string.format("  network simulation: %.1f s", os.clock() - t0))
end

print(string.format("%d passed, %d failed", passed, failures))
if failures > 0 then os.exit(1) end
