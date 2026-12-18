-- Sync: wires SyncCore (the protocol, see there) to the addon channel. Here: encoding, per-sender rate
-- limits, holding messages during combat, paced sending, heartbeats, and the public Report/Absolve.
-- Anyone can send addon messages, so assume a bad actor: messages are size- and rate-limited per sender
-- and overall, decoded a few per frame (after combat), and every received entry is validated before merge.
local _, ns = ...

local PREFIX = "SGBL2" -- unchanged since 0.2: new message types ride along, old clients ignore them
local Sync = {}
ns.Sync = Sync

local LibSerialize = LibStub("LibSerialize")
local LibDeflate = LibStub("LibDeflate")
local D = ns.Data
local C = ns.SyncCore

local comm = {}

-- Receive limits
local MAX_BYTES = 32000         -- encoded size of one message we are willing to decode
local MAX_PENDING, MAX_PENDING_BYTES = 256, 1024000 -- messages waiting (held while paused)
local WINDOW = 600              -- s: rate window
local SENDER_MSGS, SENDER_BYTES = 30, 200000   -- per sender per window, unsolicited
local PEER_MSGS, PEER_BYTES = 2000, 12000000   -- per sender per window while we sync with them
local ALL_MSGS = 4000           -- every sender together per window
Sync.LIMITS = { MAX_BYTES = MAX_BYTES, SENDER_MSGS = SENDER_MSGS, SENDER_NEW = C.SENDER_NEW,
    CHUNK_IDS = C.CHUNK_IDS, CHUNK_ENTRIES = C.CHUNK_ENTRIES, PEER_MSGS = PEER_MSGS }
Sync.ANSWERS = C.ANSWERS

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

local devPeer -- dev test peer (see Sync.Dev), reached by GUILD messages and whispers to its name
local DEV_PEER = "Testpeer-Dev"

local function wireSend(op, payload, dist, target)
    if devPeer and (dist == "GUILD" or target == DEV_PEER) then devPeer.deliver(encode(op, payload)) end
    if target == DEV_PEER then return end
    if dist == "GUILD" and not (IsInGuild and IsInGuild()) then
        ns.Log("sync", "send %s skipped: not in a guild", op); return
    end
    local text = encode(op, payload)
    ns.Log("sync", "send %s to %s%s (%d bytes)", op, dist, target and (" " .. target) or "", #text)
    comm:SendCommMessage(PREFIX, text, dist, target, "BULK")
end

-- Nothing runs in combat or inside an instance (dungeon, raid, battleground): received messages wait,
-- sends wait, heartbeats are skipped (the next one catches up). In the open world all sync work is one
-- job per frame: decoding one message, handling it, or encoding one outgoing chunk. The comm library
-- then trickles messages out at the server's addon bandwidth.
local function paused()
    if InCombatLockdown and InCombatLockdown() then return true end
    if IsInInstance then local inside = IsInInstance(); if inside then return true end end
    return false
end
Sync.Paused = paused
local jobs, jobFrame = {}, CreateFrame("Frame")
jobFrame:Hide()
jobFrame:SetScript("OnUpdate", function(self)
    if paused() then return end
    local job = table.remove(jobs, 1)
    if not job then self:Hide(); return end
    xpcall(job, ns.OnError)
end)
local function later(fn) jobs[#jobs + 1] = fn; jobFrame:Show() end

local warned = {}
local function refuse(sender, why)
    ns.Log("sync", "refused %s: %s", tostring(sender), tostring(why))
    if warned[sender .. why] then return end
    warned[sender .. why] = true
    ns.Print("Ignoring blacklist data from %s: %s.", D.Display(D.Key(sender)) or tostring(sender), why)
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

local core = C.New(D, {
    send = wireSend,
    later = later,
    after = function(sec, fn) C_Timer.After(sec, function() later(fn) end) end,
    now = GetTime,
    time = function() return ns.Util.Now() end,
    random = function() return math.random() end,
    online = function() return ns.Guild.Online() end,
    log = function(...) ns.Log(...) end,
    announce = function(e) Sync.Announce(e) end,
    synced = notifySoon,
    refused = refuse,
})
Sync.core = core
function Sync.AnswerChance() return core.AnswerChance() end

-- rate state: [sender] = { t0, msgs, bytes, blocked }; all = { t0, msgs }
local rate, all = {}, { t0 = 0, msgs = 0 }
local function senderState(sender)
    local now = GetTime()
    local r = rate[sender]
    if not r or (now - r.t0 > WINDOW and not r.blocked) then
        r = { t0 = now, msgs = 0, bytes = 0 }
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
    if core.IsPartner(sender) then maxMsgs, maxBytes = PEER_MSGS, PEER_BYTES end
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

local function isMe(sender)
    local k = D.Key(sender)
    return ns.me ~= nil and (k == ns.me or k == D.Short(ns.me))
end

local pending = { bytes = 0 } -- bytes held while paused

local function handle(text, sender)
    local msg = decode(text)
    local p = msg and msg.p
    ns.Log("sync", "recv %s from %s (%s)", msg and msg.op or "undecodable", tostring(sender),
        type(p) == "table" and (#p .. " items") or type(p))
    if msg then core.Receive(msg.op, msg.p, sender) end
end

local function onComm(_, text, dist, sender)
    if not sender or isMe(sender) then return end
    if dist ~= "GUILD" and dist ~= "WHISPER" then return end
    if type(text) ~= "string" or #text > MAX_BYTES then
        refuse(sender, "message too large"); return
    end
    -- only guildmates, checked against the current roster (GUILD messages are guildmates by definition)
    if dist == "WHISPER" and not (ns.Guild.Known() and ns.Guild.IsMember(sender)) then
        ns.Log("sync", "ignored whisper from non-guildmate %s", tostring(sender)); return
    end
    if not Sync.Allow(sender, #text) then ns.Log("sync", "rate-limited %s", tostring(sender)); return end
    -- decode later, one message per frame; while paused only hold a bounded amount (anything dropped is
    -- found again by the next heartbeat)
    if #jobs >= MAX_PENDING or (paused() and pending.bytes + #text > MAX_PENDING_BYTES) then
        ns.Log("sync", "busy, dropped a message from %s", tostring(sender)); return
    end
    if paused() then pending.bytes = pending.bytes + #text end
    later(function() handle(text, sender) end)
end
Sync.OnComm = onComm

local function resume() if not paused() then pending.bytes = 0 end end
ns:On("PLAYER_REGEN_ENABLED", resume)
ns:On("PLAYER_ENTERING_WORLD", resume)

--- Chat line for an entry someone else added.
function Sync.Announce(e)
    if e.k == "report" then
        ns.Print("%s added %s: %s", D.Display(e.by), D.Colored(e.t), e.r)
    else
        ns.Print("%s absolved %s: %s", D.Display(e.by), D.Colored(e.t), e.r)
    end
end

function Sync.Broadcast(list) core.Broadcast(list) end

function Sync.Hello()
    if paused() then ns.Log("sync", "hello skipped: combat or instance"); return end
    core.Hello()
end

ns:On("ID_LOADED", function()
    LibStub("AceComm-3.0"):Embed(comm)
    comm:RegisterComm(PREFIX, onComm)
end)

ns:On("PLAYER_LOGIN", function()
    core.ExpectLegacy() -- until we know nobody runs an old version, speak both
    C_Timer.After(15, Sync.Hello)
    C_Timer.After(75, Sync.Hello) -- second try: answers are random, see SyncCore handlers.S
    ns.Util.Ticker(900, Sync.Hello)
end)

-- Developer tools (dev installs only, /sgbl dev ...): make this copy out of date on purpose to watch sync
-- repair it. Removed entries are kept in SupGuildBlacklistDB.devRewound until "restore".
-- The test peer is a second copy of the sync engine with its own store (a copy of ours plus whatever
-- rewind removed): a guildmate who has everything. Its messages go through the same encoding, the same
-- one-job-per-frame queue and the same combat/instance pause as real ones, so sync can be watched alone.
local function startPeer()
    local db = SupGuildBlacklistDB
    local PD = ns.NewData()
    local store = {}
    for id, e in pairs(db.entries) do store[id] = ns.Util.Copy(e) end
    for id, e in pairs(db.devRewound or {}) do store[id] = ns.Util.Copy(e) end
    PD.Attach(store)
    local peer = {}
    peer.core = C.New(PD, {
        send = function(op, payload, dist, target)
            if dist == "GUILD" or D.Key(target) == ns.me then
                local text = encode(op, payload)
                ns.Log("dev", "peer sends %s (%d bytes)", op, #text)
                later(function() handle(text, DEV_PEER) end)
            end
        end,
        later = later,
        after = function(sec, fn) C_Timer.After(sec, function() later(fn) end) end,
        now = GetTime,
        time = function() return ns.Util.Now() end,
        random = function() return math.random() end,
        online = function() return 2 end,
        log = function(_, fmt, ...) ns.Log("dev", "peer " .. fmt, ...) end,
    })
    function peer.deliver(text)
        later(function()
            local msg = decode(text)
            if msg then peer.core.Receive(msg.op, msg.p, ns.me) end
        end)
    end
    peer.D = PD
    return peer
end

function Sync.Dev(args)
    local cmd, arg = (args or ""):match("^(%S*)%s*(.-)$")
    local db = SupGuildBlacklistDB
    if cmd == "peer" then
        if arg == "off" then devPeer = nil; ns.Print("Dev: test peer gone."); return end
        devPeer = startPeer()
        ns.Print("Dev: test peer online with %d synced entries (you have %d). It says hello in 3 s; /sgbl sync to ask it.",
            devPeer.D.TreeCount(), D.TreeCount())
        local p = devPeer
        C_Timer.After(3, function() if devPeer == p then later(p.core.Hello) end end)
    elseif cmd == "rewind" then
        local days = tonumber(arg) or 1
        local cut = ns.Util.Now() - days * 86400
        db.devRewound = db.devRewound or {}
        local n = 0
        for id, e in pairs(db.entries) do
            if D.InTree(id) and e.at >= cut then db.devRewound[id] = e; db.entries[id] = nil; n = n + 1 end
        end
        D.Attach(db.entries); D.Notify()
        ns.Log("dev", "rewind %d days: removed %d entries", days, n)
        ns.Print("Dev: removed %d entries newer than %d day(s) (saved; /sgbl dev restore). Now /sgbl sync.", n, days)
    elseif cmd == "restore" then
        local list = {}
        for _, e in pairs(db.devRewound or {}) do list[#list + 1] = e end
        local added = D.Merge(list)
        db.devRewound = nil
        ns.Print("Dev: restored %d entries (%d were back already from sync).", #added, #list - #added)
    else
        local st = core.stats
        local parts = {}
        for op, c in pairs(st.recv) do parts[#parts + 1] = op .. "=" .. c end
        ns.Print("Dev: %d synced entries, root %s, got %d from sync this session; received %s; paused %s",
            D.TreeCount(), D.Digest(0) or "-", st.added, table.concat(parts, " "), tostring(paused()))
        if devPeer then ns.Print("Dev: test peer has %d synced entries.", devPeer.D.TreeCount()) end
        ns.Print("/sgbl dev rewind <days> | peer [off] | restore | status")
    end
end

---------------------------------------------------------------- public actions

--- Blacklist (or, with warn, only warn about) a player. Returns the entry, or nil and an error message.
Sync.TEST_LIFETIME = 300

-- Store an entry: shared (saved + sent to the guild) or, for tests, local and removed after 5 minutes.
local function store(e, test)
    ns.Log("report", "%s %s %s: %s", test and "test" or "store", e.k, tostring(e.t), tostring(e.r))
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
    if not e then ns.Log("report", "refused %s: %s", tostring(target), tostring(err)); return nil, err end
    -- always against the current guild list: refresh it, and refuse while it is unknown
    ns.Guild.Request()
    if IsInGuild and IsInGuild() and not ns.Guild.Known() then
        ns.Log("report", "refused %s: guild list not loaded", tostring(e.t))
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
    if #active == 0 then return nil, "not on the list" end
    if not test then
        local real = false
        for i = 1, #active do if not active[i].temp then real = true end end
        if not real then return nil, "only test entries; use /gabsolvetest" end
    end
    local e, err = D.Make("absolve", key, me, reason, ns.Util.Now(), ref)
    if not e then return nil, err end
    return store(e, test)
end
