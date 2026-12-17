-- Sync: share the log with the guild over the addon channel.
--   N  {entries}  GUILD    a player just added these (sender must be their author)
--   H  hash       GUILD    "this is what I have" (login, every 15 min, /sgbl sync)
--   I  {ids}      WHISPER  reply to a different hash: my full id list
--   W  {ids}      WHISPER  "send me these"
--   E  {entries}  WHISPER  entries the other side lacks
-- Every exchange is a union, so it does not matter who answers or in which order.
local _, ns = ...

local PREFIX = "SGBL1"
local Sync = {}
ns.Sync = Sync

local LibSerialize = LibStub("LibSerialize")
local LibDeflate = LibStub("LibDeflate")
local D = ns.Data

local comm = {}

local function encode(op, payload)
    local s = LibSerialize:Serialize({ op = op, p = payload })
    return LibDeflate:EncodeForWoWAddonChannel(LibDeflate:CompressDeflate(s))
end

local function decode(text)
    local raw = LibDeflate:DecodeForWoWAddonChannel(text)
    raw = raw and LibDeflate:DecompressDeflate(raw)
    if not raw then return nil end
    local ok, msg = LibSerialize:Deserialize(raw)
    if ok and type(msg) == "table" and type(msg.op) == "string" then return msg end
end

local function send(op, payload, dist, target)
    if dist == "GUILD" and not (IsInGuild and IsInGuild()) then return end
    comm:SendCommMessage(PREFIX, encode(op, payload), dist, target, "BULK")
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

local replied = {} -- [sender] = time we last answered their hash (one answer per minute each)

local handlers = {}

function handlers.N(p, sender)
    if type(p) ~= "table" then return end
    local sk = D.Short(D.Key(sender))
    local mine = {}
    for i = 1, #p do
        if type(p[i]) == "table" and D.Short(D.Key(p[i].by)) == sk then mine[#mine + 1] = p[i] end
    end
    local added = D.Merge(mine)
    for i = 1, #added do Sync.Announce(added[i]) end
end

function handlers.H(p, sender)
    if p == D.Hash() then return end
    local now = GetTime()
    if replied[sender] and now - replied[sender] < 60 then return end
    replied[sender] = now
    -- spread the answers out so a whole guild does not reply in the same instant
    C_Timer.After(1 + math.random() * 5, function() send("I", D.Ids(), "WHISPER", sender) end)
end

function handlers.I(p, sender)
    if type(p) ~= "table" then return end
    local theirs, want = {}, {}
    for i = 1, #p do
        if type(p[i]) == "string" then
            theirs[p[i]] = true
            if not D.Get(p[i]) then want[#want + 1] = p[i] end
        end
    end
    local give = {}
    for _, id in ipairs(D.Ids()) do if not theirs[id] then give[#give + 1] = id end end
    if #give > 0 then send("E", entriesFor(give), "WHISPER", sender) end
    if #want > 0 then send("W", want, "WHISPER", sender) end
end

function handlers.W(p, sender)
    if type(p) ~= "table" then return end
    local list = entriesFor(p)
    if #list > 0 then send("E", list, "WHISPER", sender) end
end

function handlers.E(p)
    if type(p) ~= "table" then return end
    local added = D.Merge(p)
    if #added > 0 then ns.Print("Synced %d new entr%s from the guild.", #added, #added == 1 and "y" or "ies") end
end

local function onComm(_, text, dist, sender)
    if not sender or isMe(sender) then return end
    if dist ~= "GUILD" and dist ~= "WHISPER" then return end
    -- whispers only from guildmates (GUILD messages are guildmates by definition)
    if dist == "WHISPER" and ns.Guild.Known() and not ns.Guild.IsMember(sender) then return end
    local msg = decode(text)
    local h = msg and handlers[msg.op]
    if h then h(msg.p, sender) end
end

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
    if ns.Guild.IsMember(e.t) then return nil, D.Display(e.t) .. " is in your guild" end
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
