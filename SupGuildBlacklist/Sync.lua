-- Sync: share the log with the guild over the addon channel.
--   N  {entries}            GUILD    a player just added these (sender must be their author)
--   H  hash                 GUILD    "this is what I have" (login, every 15 min, /sgbl sync)
--   B  {bucket sums}        WHISPER  reply to a different hash: a fingerprint per id bucket (256)
--   I  {{bucket, ids}, ...} WHISPER  my ids in the buckets that differ (several buckets per message)
--   W  {ids}                WHISPER  "send me these"
--   E  {entries}            WHISPER  entries the other side lacks
-- Every exchange is a union, so it does not matter who answers or in which order. Only buckets that
-- differ travel, and everything is sent in chunks, so a list of tens of thousands of entries still syncs.
-- Anyone can send addon messages, so assume a bad actor: messages are size- and rate-limited per sender
-- and overall, decoded one per frame (after combat), and every received entry is validated before merge.
-- Relayed history (E) is only taken from a player we are syncing with (we whispered them first).
local _, ns = ...

local PREFIX = "SGBL2" -- 2: bucketed sync (0.2.0 used SGBL1 with whole id lists)
local Sync = {}
ns.Sync = Sync

local LibSerialize = LibStub("LibSerialize")
local LibDeflate = LibStub("LibDeflate")
local D = ns.Data

local comm = {}

-- Send sizes
local CHUNK_IDS = 600           -- ids per I/W message (~4 KB)
local CHUNK_ENTRIES = 100       -- entries per E message (~2.5 KB, ~10 ms to encode)
-- Receive limits (same scheme as WhatTheDamage's sharing)
local MAX_BYTES = 32000         -- encoded size of one message we are willing to decode
local MAX_MSG_ENTRIES = 400     -- entries looked at per message
local MAX_MSG_IDS = 2000        -- ids looked at per message
local MAX_PENDING, MAX_PENDING_BYTES = 64, 1024000 -- messages held while in combat
local WINDOW = 600              -- s: rate window
local SENDER_MSGS, SENDER_BYTES = 30, 200000   -- per sender per window, unsolicited
local PEER_MSGS, PEER_BYTES = 2000, 12000000   -- per sender per window while we sync with them
local PEER_TIME = 900           -- s: a sync partner stays one this long after we last whispered them
local ALL_MSGS = 4000           -- every sender together per window
local SENDER_NEW = 30           -- new reports/absolves one player may AUTHOR per window (live N messages)
Sync.LIMITS = { MAX_BYTES = MAX_BYTES, SENDER_MSGS = SENDER_MSGS, SENDER_NEW = SENDER_NEW,
    CHUNK_IDS = CHUNK_IDS, CHUNK_ENTRIES = CHUNK_ENTRIES, PEER_MSGS = PEER_MSGS }

local function encode(op, payload)
    local s = LibSerialize:Serialize({ op = op, p = payload })
    return LibDeflate:EncodeForWoWAddonChannel(LibDeflate:CompressDeflate(s))
end
Sync.Encode = encode

local function decode(text)
    local raw = LibDeflate:DecodeForWoWAddonChannel(text)
    raw = raw and LibDeflate:DecompressDeflate(raw)
    if not raw then return nil end
    local ok, msg = LibSerialize:Deserialize(raw)
    if ok and type(msg) == "table" and type(msg.op) == "string" then return msg end
end

local partners = {} -- [sender] = GetTime() we last whispered them (they may answer with bulk data)
local function isPartner(sender) return partners[sender] and GetTime() - partners[sender] < PEER_TIME end

local function send(op, payload, dist, target)
    if dist == "GUILD" and not (IsInGuild and IsInGuild()) then return end
    if dist == "WHISPER" then partners[target] = GetTime() end
    comm:SendCommMessage(PREFIX, encode(op, payload), dist, target, "BULK")
end

-- Outgoing bulk work: one job per frame (each encodes one chunk), paused in combat, so a big send never
-- stutters. The comm library then trickles the messages out at the server's addon bandwidth.
local outJobs, outFrame = {}, CreateFrame("Frame")
outFrame:Hide()
outFrame:SetScript("OnUpdate", function(self)
    if InCombatLockdown and InCombatLockdown() then return end
    local job = table.remove(outJobs, 1)
    if not job then self:Hide(); return end
    job()
end)
local function later(fn) outJobs[#outJobs + 1] = fn; outFrame:Show() end

--- Send a long list in chunks.
local function sendChunked(op, list, size, target)
    for i = 1, #list, size do
        local part = {}
        for j = i, math.min(i + size - 1, #list) do part[#part + 1] = list[j] end
        later(function() send(op, part, "WHISPER", target) end)
    end
end

local function isMe(sender)
    local k = D.Key(sender)
    return ns.me ~= nil and (k == ns.me or k == D.Short(ns.me))
end

local function entriesFor(ids)
    local out = {}
    for i = 1, #ids do
        local e = type(ids[i]) == "string" and D.GetShared(ids[i])
        if e then out[#out + 1] = e end
    end
    return out
end

local replied = {} -- [op .. sender] = time we last answered (throttles repeated requests)
local function throttled(key, secs)
    local now = GetTime()
    if replied[key] and now - replied[key] < secs then return true end
    replied[key] = now
end

local handlers = {}

-- rate state: [sender] = { t0, msgs, bytes, blocked, authored }; all = { t0, msgs }
local rate, all = {}, { t0 = 0, msgs = 0 }
local warned = {}
local function refuse(sender, why)
    if warned[sender .. why] then return end
    warned[sender .. why] = true
    ns.Print("Ignoring blacklist data from %s: %s.", D.Display(D.Key(sender)) or tostring(sender), why)
end

local function senderState(sender)
    local now = GetTime()
    local r = rate[sender]
    if not r or (now - r.t0 > WINDOW and not r.blocked) then
        r = { t0 = now, msgs = 0, bytes = 0, authored = 0 }
        rate[sender] = r
    end
    return r
end

--- true when this message is within the sender's and everyone's budget
function Sync.Allow(sender, bytes)
    local r = senderState(sender)
    if r.blocked then return false end
    r.msgs, r.bytes = r.msgs + 1, r.bytes + bytes
    local maxMsgs, maxBytes = SENDER_MSGS, SENDER_BYTES
    if isPartner(sender) then maxMsgs, maxBytes = PEER_MSGS, PEER_BYTES end
    if r.msgs > maxMsgs or r.bytes > maxBytes then
        r.blocked = true
        refuse(sender, "too many messages, blocked until you reload")
        return false
    end
    local now = GetTime()
    if now - all.t0 > WINDOW then all.t0, all.msgs = now, 0 end
    all.msgs = all.msgs + 1
    return all.msgs <= ALL_MSGS
end

--- Keep the entries that pass every check; never lets a guildmate be reported.
local function filterRemote(p, sender, live)
    local out, dropped = {}, {}
    local now = ns.Util.Now()
    local r = senderState(sender)
    local sk = D.Short(D.Key(sender))
    for i = 1, math.min(#p, MAX_MSG_ENTRIES) do
        local e = p[i]
        local ok, why = D.ValidRemote(e, now)
        if ok and D.GetShared(e.id) then ok = false end -- already have it: not new, no budget used
        if ok and live and D.Short(D.Key(e.by)) ~= sk then ok, why = false, "sent for someone else" end
        if ok and e.k == "report" and ns.Guild.Protects(e.t) then ok, why = false, "reports a guild member" end
        if ok and live then
            r.authored = r.authored + 1
            if r.authored > SENDER_NEW then ok, why = false, "too many new reports" end
        end
        if ok then out[#out + 1] = e elseif why then dropped[why] = (dropped[why] or 0) + 1 end
    end
    for why, n in pairs(dropped) do refuse(sender, string.format("%s (%d)", why, n)) end
    return out
end

function handlers.N(p, sender)
    if type(p) ~= "table" then return end
    local added = D.Merge(filterRemote(p, sender, true))
    for i = 1, #added do Sync.Announce(added[i]) end
end

-- With N guildmates online, an H whose list differs would get up to N-1 answers. Each of us answers
-- with a chance of ANSWERS/(N-1), so about ANSWERS reply however big the guild is. The asker says H
-- twice at login, so the chance nobody answers both times is about e^-6 (0.25%), and the 15 min
-- heartbeat retries after that.
Sync.ANSWERS = 3
function Sync.AnswerChance()
    local others = ns.Guild.Online() - 1
    if others <= Sync.ANSWERS then return 1 end
    return Sync.ANSWERS / others
end

function handlers.H(p, sender)
    if p == D.Hash() or throttled("H" .. sender, 60) then return end
    if math.random() >= Sync.AnswerChance() then return end
    -- spread the answers out so a whole guild does not reply in the same instant
    C_Timer.After(1 + math.random() * 5, function() send("B", D.Buckets(), "WHISPER", sender) end)
end

--- Their bucket fingerprints: send our ids for every bucket that differs (they work out the rest).
-- One sync partner at a time: after our H every guildmate with a different list answers with B, but
-- only the first is asked for data (the others would send the same entries again).
local busyWith, busyUntil = nil, 0
local BUSY = 120 -- s: a catch-up counts as running while data kept arriving this recently

function handlers.B(p, sender)
    if type(p) ~= "table" or throttled("B" .. sender, 30) then return end
    if busyWith and busyWith ~= sender and GetTime() < busyUntil then return end
    local mine, diff = D.Buckets(), {}
    for b = 1, D.BUCKETS do
        if tostring(p[b] or 0) ~= tostring(mine[b]) then diff[#diff + 1] = b end
    end
    if #diff == 0 then return end
    busyWith, busyUntil = sender, GetTime() + BUSY
    local ids = D.IdsIn(diff)
    -- pack whole buckets into messages of about CHUNK_IDS ids
    local msg, n = {}, 0
    local function flush()
        if #msg > 0 then local m = msg; later(function() send("I", m, "WHISPER", sender) end) end
        msg, n = {}, 0
    end
    for _, b in ipairs(diff) do
        if n > 0 and n + #ids[b] > CHUNK_IDS then flush() end
        msg[#msg + 1] = { b, ids[b] }
        n = n + #ids[b]
    end
    flush()
end

--- Their ids in some buckets: send what they lack there, ask for what we lack.
function handlers.I(p, sender)
    if type(p) ~= "table" then return end
    local buckets, theirs, want, seen = {}, {}, {}, 0
    for i = 1, math.min(#p, D.BUCKETS) do
        local part = p[i]
        local b = type(part) == "table" and tonumber(part[1])
        if b and b >= 1 and b <= D.BUCKETS and type(part[2]) == "table" then
            buckets[#buckets + 1] = b
            local list = part[2]
            for j = 1, #list do
                seen = seen + 1
                if seen > MAX_MSG_IDS then break end
                local id = list[j]
                if type(id) == "string" and #id <= 120 and D.Bucket(id) == b then
                    theirs[id] = true
                    if not D.GetShared(id) then want[#want + 1] = id end
                end
            end
        end
    end
    local give = {}
    for _, ids in pairs(D.IdsIn(buckets)) do
        for i = 1, #ids do if not theirs[ids[i]] then give[#give + 1] = ids[i] end end
    end
    if #give > 0 then sendChunked("E", entriesFor(give), CHUNK_ENTRIES, sender) end
    if #want > 0 then sendChunked("W", want, CHUNK_IDS, sender) end
end

function handlers.W(p, sender)
    if type(p) ~= "table" then return end
    local ids = {}
    for i = 1, math.min(#p, MAX_MSG_IDS) do ids[i] = p[i] end
    local list = entriesFor(ids)
    if #list > 0 then sendChunked("E", list, CHUNK_ENTRIES, sender) end
end

-- bulk arrivals: merge silently, refresh the UI and names once when the burst is over
local notifyAt, synced = nil, 0
local function notifySoon(n)
    synced = synced + n
    local first = notifyAt == nil
    notifyAt = GetTime() + 2
    if not first then return end
    local function check()
        if GetTime() < notifyAt then C_Timer.After(notifyAt - GetTime() + 0.05, check); return end
        notifyAt = nil
        D.Notify()
        ns.Print("Synced %d new entr%s from the guild.", synced, synced == 1 and "y" or "ies")
        synced = 0
    end
    C_Timer.After(2.05, check)
end

function handlers.E(p, sender)
    if type(p) ~= "table" then return end
    if not isPartner(sender) then refuse(sender, "entries we did not ask for"); return end
    if sender == busyWith then busyUntil = GetTime() + BUSY end
    local added = D.Merge(filterRemote(p, sender, false), true)
    if #added > 0 then notifySoon(#added) end
end

local pending = { bytes = 0 }

local function handle(text, sender)
    local msg = decode(text)
    local h = msg and handlers[msg.op]
    if h then h(msg.p, sender) end
end

local function onComm(_, text, dist, sender)
    if not sender or isMe(sender) then return end
    if dist ~= "GUILD" and dist ~= "WHISPER" then return end
    if type(text) ~= "string" or #text > MAX_BYTES then
        refuse(sender, "message too large"); return
    end
    -- only guildmates, checked against the current roster (GUILD messages are guildmates by definition)
    if dist == "WHISPER" and not (ns.Guild.Known() and ns.Guild.IsMember(sender)) then return end
    if not Sync.Allow(sender, #text) then return end
    -- decode later, a few messages per frame, never in combat, so a burst can't freeze the game
    if InCombatLockdown and InCombatLockdown() then
        if #pending < MAX_PENDING and pending.bytes + #text <= MAX_PENDING_BYTES then
            pending.bytes = pending.bytes + #text
            pending[#pending + 1] = { text, sender }
        end
        return
    end
    ns.Util.Queue(function() handle(text, sender) end)
end
Sync.OnComm = onComm

ns:On("PLAYER_REGEN_ENABLED", function()
    for i = 1, #pending do
        local m = pending[i]
        ns.Util.Queue(function() handle(m[1], m[2]) end)
    end
    wipe(pending); pending.bytes = 0
end)

--- Chat line for an entry someone else added.
function Sync.Announce(e)
    if e.k == "report" and e.s == "warn" then
        ns.Print("%s added a warning on |cffffffff%s|r: %s", D.Display(e.by), D.Display(e.t), e.r)
    elseif e.k == "report" then
        ns.Print("%s blacklisted |cffffffff%s|r: %s", D.Display(e.by), D.Display(e.t), e.r)
    else
        ns.Print("%s absolved |cffffffff%s|r: %s", D.Display(e.by), D.Display(e.t), e.r)
    end
end

function Sync.Broadcast(list) send("N", list, "GUILD") end

function Sync.Hello() send("H", D.Hash(), "GUILD") end

ns:On("ID_LOADED", function()
    LibStub("AceComm-3.0"):Embed(comm)
    comm:RegisterComm(PREFIX, onComm)
end)

ns:On("PLAYER_LOGIN", function()
    C_Timer.After(15, Sync.Hello)
    C_Timer.After(75, Sync.Hello) -- second try: answers are random, see handlers.H
    ns.Util.Ticker(900, Sync.Hello)
end)

---------------------------------------------------------------- public actions

--- Blacklist (or, with warn, only warn about) a player. Returns the entry, or nil and an error message.
Sync.TEST_LIFETIME = 300

-- Store an entry: shared (saved + sent to the guild) or, for tests, local and removed after 5 minutes.
local function store(e, test)
    if test then
        D.AddTemp(e)
        C_Timer.After(Sync.TEST_LIFETIME, function() D.RemoveTemp(e.id) end)
    else
        D.Merge({ e })
        Sync.Broadcast({ e })
    end
    return D.Get(e.id)
end

function ns.Report(target, reason, warn, test)
    local me = ns.me or ns.Util.FullName("player")
    if not me then return nil, "cannot read your own name yet" end
    local e, err = D.Make("report", target, me, reason, ns.Util.Now(), nil, warn and "warn" or nil)
    if not e then return nil, err end
    -- always against the current guild list: refresh it, and refuse while it is unknown
    ns.Guild.Request()
    if IsInGuild and IsInGuild() and not ns.Guild.Known() then
        return nil, "guild list not loaded yet, try again in a few seconds"
    end
    if ns.Guild.Protects(e.t) then
        if D.NoSurname(e.t) and not ns.Guild.IsMember(e.t) then
            return nil, "a guild member is named " .. D.Display(e.t) .. "; give the surname"
        end
        return nil, D.Display(e.t) .. " is in your guild"
    end
    return store(e, test)
end

--- Absolve a player (all open reports), or one report when ref is given. History is kept.
function ns.Absolve(target, reason, ref, test)
    local me = ns.me or ns.Util.FullName("player")
    if not me then return nil, "cannot read your own name yet" end
    local key = D.Key(target)
    if ref then
        local r = D.Get(ref)
        if not r or r.k ~= "report" then return nil, "no such report" end
        if r.temp then test = true end -- undoing a test report stays a test
        key = r.t
    else
        key = D.Lookup(target) or key
    end
    local active = key and D.ActiveReports(key) or {}
    if #active == 0 then return nil, "not blacklisted" end
    if not test then
        local real = false
        for i = 1, #active do if not active[i].temp then real = true end end
        if not real then return nil, "only test entries; use /gabsolvetest" end
    end
    local e, err = D.Make("absolve", key, me, reason, ns.Util.Now(), ref)
    if not e then return nil, err end
    return store(e, test)
end
