-- Network simulation for SyncCore: many independent copies (each its own Data store) talking over a
-- fake guild channel with delays, reordering, loss, logouts, clock skew and alts outside the guild.
-- The claim under test: once nobody adds anything and everyone is online for a while, every copy
-- holds the same entries and the traffic settles to the heartbeats. Run from run.lua.
-- Returns function(check).
local ADDON = "SupGuildBlacklist"
local DIR = ADDON .. "/"

wipe = wipe or function(t) for k in pairs(t) do t[k] = nil end return t end

local EPOCH = 1797600000 -- 2026-12-18 12:00 UTC

---------------------------------------------------------------- scheduler

local function newSim(seed, opts)
    opts = opts or {}
    local sim = { t = 0, q = {}, seq = 0, nodes = {}, byName = {}, log = {}, sent = {}, maxBytes = 0,
        loss = opts.loss or 0, measure = opts.measure, delay = opts.delay or { 0.05, 1.5 }, jitter = opts.jitter or 0 }
    local rng = seed
    function sim.random() -- small LCG, independent of math.random so runs are reproducible
        rng = (rng * 1103515245 + 12345) % 2147483648
        return rng / 2147483648
    end
    -- binary heap ordered by (time, insertion order)
    local function less(a, b) return a.t < b.t or (a.t == b.t and a.s < b.s) end
    function sim.at(t, fn)
        sim.seq = sim.seq + 1
        local q = sim.q
        local i = #q + 1
        q[i] = { t = t, s = sim.seq, fn = fn }
        while i > 1 do
            local p = math.floor(i / 2)
            if not less(q[i], q[p]) then break end
            q[i], q[p] = q[p], q[i]; i = p
        end
    end
    local function pop()
        local q = sim.q
        local top, n = q[1], #q
        q[1] = q[n]; q[n] = nil; n = n - 1
        local i = 1
        while true do
            local l, r, m = 2 * i, 2 * i + 1, i
            if l <= n and less(q[l], q[m]) then m = l end
            if r <= n and less(q[r], q[m]) then m = r end
            if m == i then break end
            q[i], q[m] = q[m], q[i]; i = m
        end
        return top
    end
    function sim.run(untilT)
        while sim.q[1] and sim.q[1].t <= untilT do
            local ev = pop()
            sim.t = ev.t
            ev.fn()
        end
        sim.t = untilT
    end
    return sim
end

---------------------------------------------------------------- nodes

local function deepCopy(v)
    if type(v) ~= "table" then return v end
    local t = {}
    for k, x in pairs(v) do t[deepCopy(k)] = deepCopy(x) end
    return t
end

local function loadModule(file, ns)
    local chunk = assert(loadfile(DIR .. file))
    chunk(ADDON, ns)
end

local encodeSize -- set when the real libraries are loaded (byte size of an encoded message)

local function addNode(sim, name, opts)
    opts = opts or {}
    local ns = {}
    loadModule("Data.lua", ns)
    loadModule("SyncCore.lua", ns)
    local store = {}
    ns.Data.Attach(store)
    local node = { name = name, ns = ns, D = ns.Data, store = store, online = false, inGuild = opts.inGuild ~= false,
        gen = 0, skew = opts.skew or 0, legacyBad = opts.bad }
    sim.nodes[#sim.nodes + 1] = node
    sim.byName[name] = node
    return node
end

local function onlineCount(sim)
    local n = 0
    for _, x in ipairs(sim.nodes) do if x.online and x.inGuild then n = n + 1 end end
    return n
end

local function deliver(sim, to, op, payload, from)
    local d = sim.delay[1] + sim.random() * (sim.delay[2] - sim.delay[1])
    if sim.jitter > 0 and sim.random() < 0.1 then d = d + sim.random() * sim.jitter end -- combat, lag
    local copy = deepCopy(payload)
    sim.at(sim.t + d, function()
        if to.online and to.core then to.core.Receive(op, copy, from.name) end
    end)
end

local function login(sim, node)
    node.online = true
    node.gen = node.gen + 1
    local gen = node.gen
    local function alive() return node.online and node.gen == gen end
    local paced = 0
    local env = {
        send = function(op, payload, dist, target)
            if not alive() then return end
            sim.sent[op] = (sim.sent[op] or 0) + 1
            if encodeSize and sim.measure and op ~= "S" and op ~= "N" then sim.maxBytes = math.max(sim.maxBytes, encodeSize(op, payload)) end
            if dist == "GUILD" then
                if not node.inGuild then return end
                for _, x in ipairs(sim.nodes) do
                    if x ~= node and x.inGuild and sim.random() >= sim.loss then deliver(sim, x, op, payload, node) end
                end
            else
                local to = sim.byName[target]
                if to and sim.random() >= sim.loss then deliver(sim, to, op, payload, node) end
            end
        end,
        later = function(fn)
            paced = math.max(paced, sim.t) + 0.02 -- one per frame
            sim.at(paced, function() if alive() then fn() end end)
        end,
        after = function(sec, fn) sim.at(sim.t + sec, function() if alive() then fn() end end) end,
        now = function() return sim.t end,
        time = function() return EPOCH + math.floor(sim.t) + node.skew end,
        random = sim.random,
        online = function() return onlineCount(sim) end,
    }
    node.core = node.ns.SyncCore.New(node.D, env)
    if node.inGuild then
        env.after(15, node.core.Hello)
        env.after(75, node.core.Hello)
        local function beat() node.core.Hello(); env.after(900, beat) end
        env.after(900, beat)
    end
end

local function logout(node)
    node.online = false
    node.core = nil
end

--- A player makes a report (live: broadcast when in a guild and online).
local function author(sim, node, target, opts)
    opts = opts or {}
    local at = opts.at or (EPOCH + math.floor(sim.t) + node.skew)
    local e = node.D.Make(opts.kind or "report", target, node.name, opts.reason or "x", at, opts.ref)
    node.D.Merge({ e }, true)
    if node.online and node.inGuild and node.core and not opts.quiet then node.core.Broadcast({ e }) end
    return e
end

--- Ids every node should end with: everything held anywhere that a peer would accept.
local function expected(sim)
    local all = {}
    for _, x in ipairs(sim.nodes) do
        for id, e in pairs(x.store) do
            if x.D.InTree(id) and x.D.Shareable(e) then all[id] = true end
        end
    end
    return all
end

--- Nodes whose synced ids differ from the expected set: list of "name: missing n, extra n".
local function differences(sim, want)
    want = want or expected(sim)
    local bad = {}
    for _, x in ipairs(sim.nodes) do
        local missing, extra = 0, 0
        for id in pairs(want) do if not x.store[id] then missing = missing + 1 end end
        for id, e in pairs(x.store) do if x.D.InTree(id) and x.D.Shareable(e) and not want[id] then extra = extra + 1 end end
        if missing > 0 or extra > 0 then bad[#bad + 1] = string.format("%s: missing %d, extra %d", x.name, missing, extra) end
    end
    return bad
end

local function allOnline(sim) for _, x in ipairs(sim.nodes) do if not x.online then login(sim, x) end end end

local function count(t) local n = 0 for _ in pairs(t) do n = n + 1 end return n end

---------------------------------------------------------------- scenarios

return function(check, libs)
    if libs then
        encodeSize = function(op, p)
            local s = libs.LS:Serialize({ op = op, p = p })
            return #libs.LD:EncodeForWoWAddonChannel(libs.LD:CompressDeflate(s))
        end
    end

    do -- tree keys and digests
        local sim = newSim(1)
        local a = addNode(sim, "Ann-A")
        local D = a.D
        check(D.DayKey(0) == 19700101, "tree: epoch day")
        check(D.DayKey(1797600000) == 20261218, "tree: day key " .. D.DayKey(1797600000))
        check(D.DayKey(951782400) == 20000229, "tree: leap day")
        check(D.Parent(20261217) == 202612 and D.Parent(202612) == 2026 and D.Parent(2026) == 0, "tree: parents")
        check(D.Level(0) == 0 and D.Level(2026) == 1 and D.Level(202612) == 2 and D.Level(20261217) == 3, "tree: levels")
        check(D.Level(99) == nil and D.Level(2026.5) == nil and D.Level("2026") == nil and D.Level(-1) == nil,
            "tree: junk keys refused")
        check(D.Digest(0) == nil, "tree: empty root")
        author(sim, a, "Bad-Guy")
        local b = addNode(sim, "Bob-B")
        b.D.Merge({ a.D.GetShared(next(a.store)) }, true)
        check(D.Digest(0) == b.D.Digest(0) and D.Digest(20261218) == b.D.Digest(20261218), "tree: same ids, same digests")
        a.D.Merge({ { id = "seed#X-Y#1", k = "report", t = "X-Y", by = "Z", r = "", at = EPOCH } }, true)
        check(D.Digest(0) == b.D.Digest(0), "tree: seed entries are not in the tree")
        author(sim, b, "Other-Guy", { at = EPOCH - 400 * 86400 })
        check(D.Digest(0) ~= b.D.Digest(0) and D.Digest(2026) == b.D.Digest(2026), "tree: difference stays in its year")
    end

    do -- empty newcomer gets everything from a peer (whole years by G)
        local sim = newSim(2)
        local a, b = addNode(sim, "Ann-A"), addNode(sim, "Bob-B")
        for i = 1, 300 do author(sim, a, "Target" .. i .. "-X", { at = EPOCH - i * 3 * 86400 }) end
        login(sim, a); login(sim, b)
        sim.run(200)
        local d = differences(sim)
        check(#d == 0, "newcomer: synced in one round " .. table.concat(d, "; "))
        check((sim.sent.X or 0) == 0 and (sim.sent.W or 0) == 0, "newcomer: no id lists needed (G only)")
    end

    do -- both sides hold different entries on the same days: ids swapped both ways
        local sim = newSim(3)
        local a, b = addNode(sim, "Ann-A"), addNode(sim, "Bob-B")
        for i = 1, 20 do
            local e = author(sim, a, "Shared" .. i .. "-X", { at = EPOCH - i * 86400 })
            b.D.Merge({ e }, true)
        end
        for i = 1, 5 do author(sim, a, "OnlyA" .. i .. "-X", { at = EPOCH - i * 86400 }) end
        for i = 1, 5 do author(sim, b, "OnlyB" .. i .. "-X", { at = EPOCH - i * 86400 + 60 }) end
        login(sim, a); login(sim, b)
        sim.run(200)
        local d = differences(sim)
        check(#d == 0, "same days: both directions " .. table.concat(d, "; "))
        check((sim.sent.X or 0) > 0 and (sim.sent.G or 0) == 0, "same days: settled with id lists")
    end

    do -- the alt case: reports made outside the guild reach everyone once that player is back in it
        local sim = newSim(4)
        local nodes = {}
        for i = 1, 6 do nodes[i] = addNode(sim, "P" .. i .. "-G") end
        local alt = nodes[1]
        alt.inGuild = false
        for i = 1, 6 do login(sim, nodes[i]) end
        sim.run(100)
        author(sim, alt, "Kadoghan-Forjasombra")
        author(sim, alt, "Acho-Andrés")
        sim.run(1000)
        check(#differences(sim) == 5, "alt: not shared while outside the guild")
        logout(alt); alt.inGuild = true; sim.run(1100); login(sim, alt)
        sim.run(1100 + 200)
        local d = differences(sim)
        -- the login S reaches everyone; every peer that answers pulls the two entries (union)
        check(#d <= 4, "alt: at least one guildmate has them right after login")
        sim.run(1100 + 2 * 3600)
        d = differences(sim)
        check(#d == 0, "alt: whole guild has them within heartbeats " .. table.concat(d, "; "))
    end

    do -- two groups never online together, bridged by one player who overlaps both
        local sim = newSim(5)
        local morning, evening = {}, {}
        for i = 1, 4 do morning[i] = addNode(sim, "M" .. i .. "-G") end
        for i = 1, 4 do evening[i] = addNode(sim, "E" .. i .. "-G") end
        local bridge = addNode(sim, "Bridge-G")
        local day = 0
        for d = 1, 4 do
            for _, x in ipairs(morning) do login(sim, x) end
            login(sim, bridge)
            if d == 1 then for i, x in ipairs(morning) do author(sim, x, "Morn" .. i .. "-X") end end
            sim.run(day + 3 * 3600)
            for _, x in ipairs(morning) do logout(x) end
            for _, x in ipairs(evening) do login(sim, x) end
            if d == 1 then for i, x in ipairs(evening) do author(sim, x, "Eve" .. i .. "-X") end end
            sim.run(day + 6 * 3600)
            for _, x in ipairs(evening) do logout(x) end
            logout(bridge)
            day = day + 86400
            sim.run(day)
        end
        local d = differences(sim)
        check(#d == 0, "bridge: both groups converge through one player " .. table.concat(d, "; "))
    end

    do -- whisper partner logs out mid-sync; busy lock expires; next heartbeat completes it
        local sim = newSim(6)
        local a, b, c = addNode(sim, "Ann-A"), addNode(sim, "Bob-B"), addNode(sim, "Cat-C")
        for i = 1, 400 do author(sim, b, "Bulk" .. i .. "-X", { at = EPOCH - i * 86400 }) end
        for i = 1, 400 do c.D.Merge({ b.D.GetShared((next(b.store))) }, true) end
        for id, e in pairs(b.store) do c.D.Merge({ e }, true); local _ = id end
        login(sim, b); login(sim, c); login(sim, a)
        sim.run(17.5) -- a's S went out; answers on the way
        logout(b)
        sim.run(18)
        sim.run(3 * 3600)
        local d = differences(sim)
        check(#d == 0, "partner gone: recovered by later rounds " .. table.concat(d, "; "))
    end

    do -- refused entries (an old client accepted something we never will): asked once, not forever
        local sim = newSim(7)
        local a, b = addNode(sim, "Ann-A"), addNode(sim, "Bob-B")
        author(sim, a, "Fine-Guy")
        -- forged: id says Mallory, author says Ann (an old version let it in)
        a.D.Merge({ { id = "Mallory-M#1#1", k = "report", t = "Framed-Guy", by = "Ann-A", r = "", at = EPOCH } }, true)
        login(sim, a); login(sim, b)
        sim.run(2 * 3600)
        check(b.store["Mallory-M#1#1"] == nil and b.D.GetShared(next(b.store)) ~= nil, "refused: valid entry synced, forged one not")
        local before = deepCopy(sim.sent)
        sim.run(2 * 3600 + 3 * 900)
        local e, w = (sim.sent.E or 0) - (before.E or 0), (sim.sent.W or 0) - (before.W or 0)
        check(w == 0 and e == 0, "refused: no repeated requests within the hour (W " .. w .. ", E " .. e .. ")")
        sim.run(10 * 3600)
        check(#differences(sim, { [next(b.store)] = true }) <= 1, "refused: no errors over time")
    end

    do -- answers to one S: only the first is worked through (the others would repeat the same data)
        local sim = newSim(8)
        local nodes = {}
        for i = 1, 5 do nodes[i] = addNode(sim, "P" .. i .. "-G") end
        for j = 1, 30 do
            local e = author(sim, nodes[2], "Many" .. j .. "-X", { at = EPOCH - j * 86400 })
            for i = 3, 5 do nodes[i].D.Merge({ e }, true) end
        end
        for i = 2, 5 do login(sim, nodes[i]) end
        sim.run(500)
        login(sim, nodes[1])
        sim.run(500 + 15 + 10)
        local e1 = (nodes[1].core.stats.recv.E or 0)
        check(e1 > 0 and nodes[1].core.stats.recv.T >= 1, "busy: answers arrive")
        sim.run(500 + 300)
        check(nodes[1].core.stats.added == 30, "busy: each entry received once (" .. nodes[1].core.stats.added .. ")")
    end

    do -- future-dated entry (author's clock ahead) is refused, then accepted once time catches up
        local sim = newSim(9)
        local a, b = addNode(sim, "Ann-A", { skew = 3600 }), addNode(sim, "Bob-B")
        login(sim, a); login(sim, b)
        sim.run(100)
        author(sim, a, "Early-Bird")
        sim.run(200)
        check(#differences(sim) == 1, "skew: refused while 1 h ahead")
        sim.run(4 * 3600)
        check(#differences(sim) == 0, "skew: accepted later " .. table.concat(differences(sim), "; "))
    end

    -- randomized: churn, loss, delays, alts, backdated entries; then everyone online and quiet
    local function chaos(seed, n, hours, loss, measure)
        local sim = newSim(seed, { loss = loss, delay = { 0.05, 3 }, jitter = 60, measure = measure })
        local nodes = {}
        for i = 1, n do nodes[i] = addNode(sim, "N" .. i .. "-G", { skew = math.floor((sim.random() - 0.5) * 300) }) end
        for i = 1, n do if sim.random() < 0.5 then login(sim, nodes[i]) end end
        local targets = 0
        local t = 0
        while t < hours * 3600 do
            t = t + 60 + sim.random() * 600
            sim.run(t)
            local x = nodes[1 + math.floor(sim.random() * n)]
            local r = sim.random()
            if r < 0.30 then
                if x.online then logout(x) else login(sim, x) end
            elseif r < 0.40 then
                x.inGuild = not x.inGuild -- alt outside the guild (or back)
                if x.online then logout(x); login(sim, x) end
            elseif r < 0.85 then
                targets = targets + 1
                local opts = {}
                if sim.random() < 0.2 then opts.at = EPOCH - math.floor(sim.random() * 900 * 86400) end -- backdated
                if sim.random() < 0.3 then
                    local any = next(x.store)
                    if any then opts.kind = "absolve"; opts.ref = any end
                end
                author(sim, x, "T" .. targets .. "-X", opts)
            else
                -- burst: one player makes several at once
                for _ = 1, 5 do targets = targets + 1; author(sim, x, "T" .. targets .. "-X") end
            end
        end
        for _, x in ipairs(nodes) do x.inGuild = true; if x.online then logout(x) end end
        local want = expected(sim)
        allOnline(sim)
        local settle = t + 3 * 3600
        sim.run(settle)
        local d = differences(sim, want)
        check(#d == 0, string.format("chaos %d (%d nodes, %d h, loss %.0f%%): converged; %s", seed, n, hours,
            loss * 100, table.concat(d, "; ")))
        local before = deepCopy(sim.sent)
        sim.run(settle + 2 * 3600)
        local extra = 0
        for op, c in pairs(sim.sent) do if op ~= "S" then extra = extra + c - (before[op] or 0) end end
        check(extra == 0, string.format("chaos %d: quiet once equal (%d non-heartbeat messages)", seed, extra))
        return count(want), sim
    end

    local total = 0
    for seed = 101, 120 do total = total + chaos(seed, 8, 12, 0.05) end
    for seed = 201, 205 do total = total + chaos(seed, 20, 24, 0.15) end
    local _, big = chaos(301, 30, 48, 0.02, true)
    check(total > 500, "chaos: scenarios carried data (" .. total .. " entries)")
    if encodeSize then
        check(big.maxBytes < 32000, "chaos: largest message " .. big.maxBytes .. " bytes, under the 32 KB limit")
    end

    do -- large log: a newcomer and a peer with 5000 entries; message sizes stay under the limit
        local sim = newSim(10, { measure = true })
        local a, b = addNode(sim, "Ann-A"), addNode(sim, "Bob-B")
        for i = 1, 5000 do author(sim, a, "Big" .. i .. "-X", { at = EPOCH - (i % 700) * 86400 - i }) end
        for i = 1, 4000 do local e = author(sim, b, "Big" .. (5000 + i) .. "-X", { at = EPOCH - (i % 700) * 86400 }); local _ = e end
        login(sim, a); login(sim, b)
        sim.run(3600)
        local d = differences(sim)
        check(#d == 0, "large: 9000 entries converged " .. table.concat(d, "; "))
        if encodeSize then check(sim.maxBytes < 32000, "large: largest message " .. sim.maxBytes .. " bytes") end
    end
end
