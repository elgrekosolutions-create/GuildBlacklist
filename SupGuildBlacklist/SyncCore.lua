-- SyncCore: the sync protocol, free of WoW globals so many copies can be run against each other over a
-- simulated network (tests/SupGuildBlacklist/net.lua). Sync.lua wires one copy to the addon channel.
--
-- Why it converges: the log is a grow-only set (reports and absolves; nothing is ever removed), so a
-- sync is a set union. It cannot conflict, order and duplicates do not matter, and a peer with less data
-- can only add, never take away; an incomplete peer just leaves a difference that a later round finds.
-- Every peer says what it has at login and every 15 minutes; any guildmate holding something different
-- answers, and the two walk the time tree down to the days that differ and swap only those entries. Any
-- message may be lost (logout, combat, rate limits): nothing waits on an answer, the next round simply
-- finds the same difference again. Refusals must be the same on every client (see Data.ValidRemote) or
-- two peers would differ forever; entries refused anyway (other versions) are remembered for the
-- session so we stop asking for them.
--
--   S  {r = root, y = {[year] = digest}}       GUILD    what I have (login, every 15 min, /sgbl sync)
--   T  {s, d = {{key, {[child] = digest}}, ...}, have = {key, ...}}
--                                               WHISPER  my children of nodes where we differ; "have":
--                                                        nodes you hold nothing of (ask with G). s = 1
--                                                        when it answers an S.
--   X  {{day, {ids}}, ...}                      WHISPER  my ids of days where we differ (tree bottom)
--   G  {key, ...}                               WHISPER  send me everything under these nodes
--   W  {ids}                                    WHISPER  send me these
--   E  {entries}                                WHISPER  entries (only from someone we whispered first)
--   N  {entries}                                GUILD    entries a player just made (sender = author)
-- Legacy, answered so guildmates on 0.4 and older keep syncing with us (W and E are shared):
--   H  hash GUILD, B {bucket sums} WHISPER, I {{bucket, ids}, ...} WHISPER
local _, ns = ...

local Core = {}
ns.SyncCore = Core

Core.CHUNK_IDS = 600        -- ids per X/W/I message (~4 KB)
Core.CHUNK_ENTRIES = 100    -- entries per E message (~2.5 KB)
Core.CHUNK_NODES = 24       -- tree nodes per T message
Core.MAX_MSG_ENTRIES = 400  -- entries looked at per message
Core.MAX_MSG_IDS = 2000     -- ids looked at per message
Core.MAX_MSG_NODES = 200    -- tree nodes looked at per message
Core.PEER_TIME = 900        -- s: we accept entries from someone this long after we last whispered them
Core.BUSY = 120             -- s: an S answer we are working through blocks other answers this long
Core.ANSWERS = 3            -- answers wanted per S across the whole guild
Core.SENDER_NEW = 30        -- live entries one player may author per WINDOW
Core.WINDOW = 600
Core.REFUSED_TIME = 3600     -- s: we stop asking for an entry we refused this long
Core.LEGACY_TIME = 1800     -- s: keep speaking the old protocol this long after an old client spoke

--- New protocol engine over a Data module D. env:
---   send(op, payload, dist, target)  put one message on the wire (WHISPER needs target)
---   later(fn)        run fn soon (paced: one encode per frame in game)
---   after(sec, fn)   timer
---   now()            seconds (monotonic)        time()   server epoch (to validate entry times)
---   random()         [0, 1)                     online() guildmates online (0 when unknown)
---   log(area, fmt, ...), announce(entry), synced(count)
function Core.New(D, env)
    local self = { partners = {}, refused = {}, modern = {}, stats = { sent = {}, recv = {}, added = 0 } }
    local partners, refused, modern, stats = self.partners, self.refused, self.modern, self.stats
    local replied, authored = {}, {}
    local busyWith, busyUntil = nil, 0
    local legacySeen = -math.huge
    local log = env.log or function() end

    local function send(op, payload, dist, target)
        if dist == "WHISPER" then partners[target] = env.now() end
        stats.sent[op] = (stats.sent[op] or 0) + 1
        env.send(op, payload, dist, target)
    end
    local function isPartner(sender)
        return partners[sender] ~= nil and env.now() - partners[sender] < Core.PEER_TIME
    end
    self.IsPartner = isPartner
    -- a refusal can change (an entry from a clock ahead of ours becomes valid), so it is forgotten
    local function isRefused(id)
        return refused[id] ~= nil and env.now() - refused[id] < Core.REFUSED_TIME
    end
    local function throttled(key, secs)
        local now = env.now()
        if replied[key] and now - replied[key] < secs then return true end
        replied[key] = now
    end
    local function sendChunked(op, list, size, target)
        for i = 1, #list, size do
            local part = {}
            for j = i, math.min(i + size - 1, #list) do part[#part + 1] = list[j] end
            env.later(function() send(op, part, "WHISPER", target) end)
        end
    end
    local function entriesFor(ids)
        local out = {}
        for i = 1, #ids do
            local e = type(ids[i]) == "string" and D.GetShared(ids[i])
            if e then out[#out + 1] = e end
        end
        return out
    end
    local function sendEntries(ids, target)
        local list = entriesFor(ids)
        if #list > 0 then sendChunked("E", list, Core.CHUNK_ENTRIES, target) end
        return #list
    end

    --- Entries that pass every check. live: a fresh N (author must be the sender, capped per window).
    local function filterRemote(p, sender, live)
        local out, dropped = {}, {}
        local now = env.time()
        local sk = D.Short(D.Key(sender))
        local a = authored[sender]
        if not a or env.now() - a.t0 > Core.WINDOW then a = { t0 = env.now(), n = 0 }; authored[sender] = a end
        for i = 1, math.min(#p, Core.MAX_MSG_ENTRIES) do
            local e = p[i]
            local ok, why = D.ValidRemote(e, now)
            if ok and D.GetShared(e.id) then ok = false end -- already have it
            if ok and live and D.Short(D.Key(e.by)) ~= sk then ok, why = false, "sent for someone else" end
            if ok and live then
                a.n = a.n + 1
                if a.n > Core.SENDER_NEW then ok, why = false, "too many new reports" end
            end
            if ok then
                out[#out + 1] = e
            elseif why then
                dropped[why] = (dropped[why] or 0) + 1
                -- remembered so we stop asking for it (a live entry may still arrive by sync)
                if not live and type(e) == "table" and type(e.id) == "string" then refused[e.id] = env.now() end
            end
        end
        for why, n in pairs(dropped) do
            log("sync", "dropped %d from %s: %s", n, tostring(sender), why)
            if env.refused then env.refused(sender, string.format("%s (%d)", why, n)) end
        end
        return out
    end

    ------------------------------------------------------------ tree walk

    -- Compare their children of `parent` with ours. Fills: d (nodes to descend: our children of them),
    -- x (days to swap ids for), want (nodes they have and we lack: G), have (nodes we have, they lack).
    local function compareKids(parent, theirs, out)
        local mine = D.Children(parent)
        local level = D.Level(parent)
        for c, t in pairs(theirs) do
            if D.Level(c) == level + 1 and D.Parent(c) == parent and type(t) == "string" then
                local m = mine[c]
                if not m then
                    out.want[#out.want + 1] = c
                elseif m ~= t then
                    if level + 1 == 3 then out.x[#out.x + 1] = c else out.d[#out.d + 1] = c end
                end
            end
        end
        for c in pairs(mine) do
            if theirs[c] == nil then out.have[#out.have + 1] = c end
        end
    end

    local function reply(out, target, answer)
        if #out.d > 0 or #out.have > 0 then
            local d = {}
            for i = 1, #out.d do d[i] = { out.d[i], D.Children(out.d[i]) } end
            for i = 1, math.max(#d, 1), Core.CHUNK_NODES do
                local part = {}
                for j = i, math.min(i + Core.CHUNK_NODES - 1, #d) do part[#part + 1] = d[j] end
                local msg = { s = answer, d = part, have = i == 1 and out.have or nil }
                env.later(function() send("T", msg, "WHISPER", target) end)
            end
        end
        if #out.x > 0 then
            -- pack whole days into messages of about CHUNK_IDS ids (a bigger day goes alone, split)
            local msg, n = {}, 0
            local function flush()
                if #msg > 0 then local m = msg; env.later(function() send("X", m, "WHISPER", target) end) end
                msg, n = {}, 0
            end
            for _, day in ipairs(out.x) do
                local ids = D.IdsInNode(day)
                if n > 0 and n + #ids > Core.CHUNK_IDS then flush() end
                for i = 1, math.max(#ids, 1), Core.CHUNK_IDS do
                    local part = {}
                    for j = i, math.min(i + Core.CHUNK_IDS - 1, #ids) do part[#part + 1] = ids[j] end
                    msg[#msg + 1] = { day, part }
                    n = n + #part
                    if n >= Core.CHUNK_IDS then flush() end
                end
            end
            flush()
        end
        if #out.want > 0 then
            for i = 1, #out.want, Core.MAX_MSG_NODES do
                local part = {}
                for j = i, math.min(i + Core.MAX_MSG_NODES - 1, #out.want) do part[#part + 1] = out.want[j] end
                env.later(function() send("G", part, "WHISPER", target) end)
            end
        end
        log("sync", "to %s: descend %d, days %d, get %d, they lack %d", tostring(target), #out.d, #out.x,
            #out.want, #out.have)
    end

    local handlers = {}

    function self.AnswerChance()
        local others = (env.online() or 0) - 1
        if others <= Core.ANSWERS then return 1 end
        return Core.ANSWERS / others
    end

    function handlers.S(p, sender)
        if type(p) ~= "table" then return end
        modern[sender] = true
        if p.r == (D.Digest(0) or "") then return end
        if type(p.y) ~= "table" or throttled("S" .. sender, 60) then return end
        if env.random() >= self.AnswerChance() then return end
        -- spread the answers out so a whole guild does not reply in the same instant
        env.after(1 + env.random() * 5, function()
            local out = { d = {}, x = {}, want = {}, have = {} }
            compareKids(0, p.y, out)
            reply(out, sender, 1)
        end)
    end

    function handlers.T(p, sender)
        if type(p) ~= "table" then return end
        local now = env.now()
        if p.s == 1 then
            -- answers to our S: work with the first, the others would send the same entries again
            if busyWith and busyWith ~= sender and now < busyUntil then
                log("sync", "busy with %s, ignored answer from %s", busyWith, tostring(sender)); return
            end
            busyWith = sender
        end
        if sender == busyWith then busyUntil = now + Core.BUSY end
        local out = { d = {}, x = {}, want = {}, have = {} }
        local seen = 0
        if type(p.d) == "table" then
            for i = 1, math.min(#p.d, Core.CHUNK_NODES) do
                local part = p.d[i]
                local key, kids = type(part) == "table" and part[1], type(part) == "table" and part[2]
                local level = D.Level(key)
                if level and level < 3 and type(kids) == "table" then
                    local theirs = {}
                    for c, dg in pairs(kids) do
                        seen = seen + 1
                        if seen > Core.MAX_MSG_NODES then break end
                        theirs[c] = dg
                    end
                    compareKids(key, theirs, out)
                end
            end
        end
        if type(p.have) == "table" then
            for i = 1, math.min(#p.have, Core.MAX_MSG_NODES) do
                local key = p.have[i]
                local level = D.Level(key)
                if level and level > 0 then out.want[#out.want + 1] = key end
            end
        end
        reply(out, sender)
    end

    function handlers.X(p, sender)
        if type(p) ~= "table" then return end
        local give, want, seen = {}, {}, 0
        for i = 1, math.min(#p, Core.MAX_MSG_NODES) do
            local part = p[i]
            local day, list = type(part) == "table" and part[1], type(part) == "table" and part[2]
            if D.Level(day) == 3 and type(list) == "table" then
                local theirs = {}
                for j = 1, #list do
                    seen = seen + 1
                    if seen > Core.MAX_MSG_IDS then break end
                    local id = list[j]
                    if type(id) == "string" and #id <= 120 then
                        theirs[id] = true
                        if not D.GetShared(id) and not isRefused(id) then want[#want + 1] = id end
                    end
                end
                local mine = D.IdsInNode(day)
                for j = 1, #mine do if not theirs[mine[j]] then give[#give + 1] = mine[j] end end
            end
        end
        local n = #give > 0 and sendEntries(give, sender) or 0
        if #want > 0 then sendChunked("W", want, Core.CHUNK_IDS, sender) end
        log("sync", "days with %s: give %d, want %d", tostring(sender), n, #want)
    end

    function handlers.G(p, sender)
        if type(p) ~= "table" then return end
        local ids = {}
        for i = 1, math.min(#p, Core.MAX_MSG_NODES) do
            local key = p[i]
            local level = D.Level(key)
            if level and level > 0 and not throttled("G" .. sender .. key, 20) then D.IdsInNode(key, ids) end
        end
        local n = sendEntries(ids, sender)
        log("sync", "%s asked for %d nodes: sending %d", tostring(sender), #p, n)
    end

    function handlers.W(p, sender)
        if type(p) ~= "table" then return end
        local ids = {}
        for i = 1, math.min(#p, Core.MAX_MSG_IDS) do ids[i] = p[i] end
        sendEntries(ids, sender)
    end

    function handlers.E(p, sender)
        if type(p) ~= "table" then return end
        if not isPartner(sender) then
            log("sync", "refused entries from %s: not asked", tostring(sender))
            if env.refused then env.refused(sender, "entries we did not ask for") end
            return
        end
        if sender == busyWith then busyUntil = env.now() + Core.BUSY end
        local added = D.Merge(filterRemote(p, sender, false), true)
        stats.added = stats.added + #added
        log("sync", "got %d entries from %s, %d new", #p, tostring(sender), #added)
        if #added > 0 and env.synced then env.synced(#added) end
    end

    function handlers.N(p, sender)
        if type(p) ~= "table" then return end
        local added = D.Merge(filterRemote(p, sender, true))
        stats.added = stats.added + #added
        for i = 1, #added do if env.announce then env.announce(added[i]) end end
    end

    ------------------------------------------------------------ legacy (0.2 - 0.4)

    function handlers.H(p, sender)
        if modern[sender] then return end -- a new client also speaking the old protocol: S covers it
        legacySeen = env.now()
        if p == D.Hash() or throttled("H" .. sender, 60) then return end
        if env.random() >= self.AnswerChance() then return end
        env.after(1 + env.random() * 5, function() send("B", D.Buckets(), "WHISPER", sender) end)
    end

    function handlers.B(p, sender)
        if type(p) ~= "table" or throttled("B" .. sender, 30) then return end
        local now = env.now()
        if busyWith and busyWith ~= sender and now < busyUntil then return end
        local mine, diff = D.Buckets(), {}
        for b = 1, D.BUCKETS do
            if tostring(p[b] or 0) ~= tostring(mine[b]) then diff[#diff + 1] = b end
        end
        if #diff == 0 then return end
        busyWith, busyUntil = sender, now + Core.BUSY
        local ids = D.IdsIn(diff)
        local msg, n = {}, 0
        local function flush()
            if #msg > 0 then local m = msg; env.later(function() send("I", m, "WHISPER", sender) end) end
            msg, n = {}, 0
        end
        for _, b in ipairs(diff) do
            if n > 0 and n + #ids[b] > Core.CHUNK_IDS then flush() end
            msg[#msg + 1] = { b, ids[b] }
            n = n + #ids[b]
        end
        flush()
    end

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
                    if seen > Core.MAX_MSG_IDS then break end
                    local id = list[j]
                    if type(id) == "string" and #id <= 120 and D.Bucket(id) == b then
                        theirs[id] = true
                        if not D.GetShared(id) and not isRefused(id) then want[#want + 1] = id end
                    end
                end
            end
        end
        local give = {}
        for _, ids in pairs(D.IdsIn(buckets)) do
            for i = 1, #ids do if not theirs[ids[i]] then give[#give + 1] = ids[i] end end
        end
        if #give > 0 then sendEntries(give, sender) end
        if #want > 0 then sendChunked("W", want, Core.CHUNK_IDS, sender) end
    end

    ------------------------------------------------------------ public

    --- One decoded message.
    function self.Receive(op, payload, sender)
        local h = handlers[op]
        if not h then return end
        stats.recv[op] = (stats.recv[op] or 0) + 1
        h(payload, sender)
    end

    --- Say what we have (and, while old clients are around, the old way too).
    function self.Hello()
        send("S", { r = D.Digest(0) or "", y = D.Children(0) }, "GUILD")
        if env.now() - legacySeen < Core.LEGACY_TIME then send("H", D.Hash(), "GUILD") end
        log("sync", "hello: %d synced entries, root %s", D.TreeCount(), D.Digest(0) or "-")
    end

    --- Speak the old protocol too (login: we do not know yet who is old).
    function self.ExpectLegacy() legacySeen = env.now() end

    --- Live: entries we just made.
    function self.Broadcast(list) send("N", list, "GUILD") end

    return self
end
