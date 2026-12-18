-- Data: the shared blacklist as an append-only log of entries. Nothing is ever deleted.
--   report  : { id, k = "report",  t = target, by = reporter, r = reason, at = epoch, s = "warn" or nil }
--             s = "warn": a warning only (popup, no black name); nil: a ban (blacklist).
--   absolve : { id, k = "absolve", t = target, by = who,      r = reason, at = epoch, ref = reportId or nil }
-- An absolve with ref clears that one report; without ref it clears every report of the target made
-- at or before it. A later report blacklists the player again. Merging two logs is a union by id,
-- so sync can never conflict. No WoW globals here (tested offline).
local _, ns = ...

--- A separate store (the dev test peer has its own); ns.Data is the addon's.
function ns.NewData()
local D = {}

local MAX_NAME, MAX_REASON = 60, 250
D.NO_REASON = "No reason given"
-- Reports without a surname could be anyone with that first name: they are only warnings, and say so.
D.NO_SURNAME = "Surname missing, so this match is not certain."

--- A name without a surname ("Jack", not "Jack-Smith").
function D.NoSurname(key) return key ~= nil and not key:find("-", 1, true) end

--- Reason for a report on target key: no-surname reports start with the uncertainty note.
function D.ReportReason(key, reason)
    reason = D.Reason(reason)
    if D.NoSurname(key) and reason:sub(1, #D.NO_SURNAME) ~= D.NO_SURNAME then
        reason = (D.NO_SURNAME .. " " .. reason):sub(1, MAX_REASON)
    end
    return reason
end

local entries = {}      -- [id] = entry (the SavedVariables table, set by D.Attach)
local byTarget = {}     -- [key] = { entries sorted by time }
local hashCache, countCache
local listeners = {}

local function trim(s) return (s:gsub("^%s+", ""):gsub("%s+$", "")) end

local function capWord(w)
    local first = w:sub(1, 1)
    if first:byte() and first:byte() < 128 then return first:upper() .. w:sub(2):lower() end
    return w -- leave names that start with an accented letter alone (byte-level upper is unsafe)
end

--- "jack smith" / "Jack-Smith" / "JACK" -> "Jack-Smith" / "Jack". nil when empty.
function D.Key(name)
    if type(name) ~= "string" then return nil end
    name = trim(name):gsub("%s+", "-")
    if name == "" then return nil end
    local first, rest = name:match("^([^-]+)%-?(.*)$")
    if not first then return nil end
    rest = rest:gsub("%-", "")
    if rest == "" then return capWord(first) end
    return capWord(first) .. "-" .. capWord(rest)
end

--- "Jack-Smith" -> "Jack"
function D.Short(key) return key and key:match("^[^-]+") end

--- "Jack-Smith" -> "Jack Smith" (how the game wants names for /target, whisper, invite)
function D.Display(key) return key and (key:gsub("%-", " ")) end

-- Status is shown by name colour only: red = blacklisted, yellow = warning, green = cleared.
D.RED, D.YELLOW, D.GREEN = "ff4040", "ffa000", "40ff40"

--- A name coloured by its current status (white if never listed).
function D.Colored(name)
    local key, _, banned = D.Lookup(name)
    local color = banned and D.RED or key and D.YELLOW or (#D.History(name or "") > 0 and D.GREEN) or "ffffff"
    return string.format("|cff%s%s|r", color, D.Display(key or D.Key(name) or name))
end

function D.Reason(r)
    r = type(r) == "string" and trim(r) or ""
    r = trim(r:gsub("|", "")) -- no chat escape codes (links, textures, colours) from anyone
    if r == "" then return D.NO_REASON end
    return r:sub(1, MAX_REASON)
end

local function valid(e)
    if type(e) ~= "table" or type(e.id) ~= "string" or #e.id > 120 then return false end
    if e.k ~= "report" and e.k ~= "absolve" then return false end
    if type(e.t) ~= "string" or e.t == "" or #e.t > MAX_NAME then return false end
    if type(e.by) ~= "string" or e.by == "" or #e.by > MAX_NAME then return false end
    if type(e.r) ~= "string" or #e.r > MAX_REASON then return false end
    if type(e.at) ~= "number" then return false end
    if e.ref ~= nil and type(e.ref) ~= "string" then return false end
    if e.s ~= nil and e.s ~= "warn" then return false end
    if e.t:find("|", 1, true) or e.by:find("|", 1, true) or e.id:find("|", 1, true) then return false end
    if e.ref and (#e.ref > 120 or e.ref:find("|", 1, true)) then return false end
    return true
end
D.Valid = valid

local function sortByTime(a, b)
    if a.at ~= b.at then return a.at < b.at end
    if a.k ~= b.k then return a.k == "report" end -- same second: report first, so an absolve covers it
    return a.id < b.id
end

local function index(e)
    local list = byTarget[e.t]
    if not list then list = {}; byTarget[e.t] = list end
    list[#list + 1] = e
    table.sort(list, sortByTime)
end

-- Fingerprints for sync, kept up to date as entries arrive (never recomputed over the whole log).
-- Ids fall into BUCKETS buckets; two logs with equal bucket sums hold the same ids (with near certainty).
D.BUCKETS = 256
local bucketSum, bucketCount, total = {}, {}, 0
local tree, kids, dayIds = {}, {}, {} -- time tree (see below)
local function idHash(id)
    local x = 5381
    for i = 1, #id do x = (x * 33 + id:byte(i)) % 4294967296 end
    return x
end
D.IdHash = idHash
function D.Bucket(id) return idHash(id) % D.BUCKETS + 1 end
local function resetSums()
    total = 0
    wipe(tree); wipe(kids); wipe(dayIds)
    for b = 1, D.BUCKETS do bucketSum[b], bucketCount[b] = 0, 0 end
end
resetSums()
-- Time tree for sync: every shared entry (not the built-in seed) sits in a day node under its month and
-- year (UTC, by its time "at"). A node's digest is the sum of two 32-bit hashes of its ids plus a count,
-- so it is updated per entry and two peers find where they differ by walking down from the years.
-- Keys: 0 = root, 2026 = year, 202612 = month, 20261218 = day.
local function idHash2(id)
    local x = 0
    for i = 1, #id do x = (x * 65599 + id:byte(i)) % 4294967296 end
    return x
end
local function civil(days) -- days since 1970-01-01 -> y, m, d (proleptic Gregorian)
    local z = days + 719468
    local era = math.floor(z / 146097)
    local doe = z - era * 146097
    local yoe = math.floor((doe - math.floor(doe / 1460) + math.floor(doe / 36524) - math.floor(doe / 146096)) / 365)
    local doy = doe - (365 * yoe + math.floor(yoe / 4) - math.floor(yoe / 100))
    local mp = math.floor((5 * doy + 2) / 153)
    local d = doy - math.floor((153 * mp + 2) / 5) + 1
    local m = mp < 10 and mp + 3 or mp - 9
    local y = yoe + era * 400
    if m <= 2 then y = y + 1 end
    return y, m, d
end
--- Day key (yyyymmdd) of an epoch time.
function D.DayKey(at)
    local y, m, d = civil(math.floor(math.max(0, math.min(at, 4e9)) / 86400))
    return y * 10000 + m * 100 + d
end
--- Parent of a tree key (day -> month -> year -> 0).
function D.Parent(key)
    if key == 0 then return nil end
    if key < 10000 then return 0 end
    return math.floor(key / 100)
end
--- 0 root, 1 year, 2 month, 3 day; nil for anything else (validates keys from peers).
function D.Level(key)
    if type(key) ~= "number" or key ~= math.floor(key) or key < 0 then return nil end
    if key == 0 then return 0 end
    if key >= 1970 and key <= 2200 then return 1 end
    if key >= 197001 and key <= 220012 then return 2 end
    if key >= 19700101 and key <= 22001231 then return 3 end
end
--- Built-in seed entries are not synced (every copy has them), so they stay out of the tree.
function D.InTree(id) return id:sub(1, 5) ~= "seed#" end
local shareable -- set below (D.Shareable)
local function treeAdd(id, at)
    local a, b = idHash(id), idHash2(id)
    local key = D.DayKey(at)
    local l = dayIds[key]
    if not l then l = {}; dayIds[key] = l end
    l[#l + 1] = id
    while key do
        local n = tree[key]
        if not n then
            n = { 0, 0, 0 }; tree[key] = n
            local p = D.Parent(key)
            if p then kids[p] = kids[p] or {}; kids[p][key] = true end
        end
        n[1], n[2], n[3] = (n[1] + a) % 4294967296, (n[2] + b) % 4294967296, n[3] + 1
        key = D.Parent(key)
    end
end
--- Digest of a tree node ("hash.hash.count"), or nil when we hold nothing there.
function D.Digest(key)
    local n = tree[key]
    if not n or n[3] == 0 then return nil end
    return string.format("%x.%x.%d", n[1], n[2], n[3])
end
--- { [childKey] = digest } of a node.
function D.Children(key)
    local out = {}
    for c in pairs(kids[key] or {}) do out[c] = D.Digest(c) end
    return out
end
--- Shared ids under a tree node (any level).
function D.IdsInNode(key, out)
    out = out or {}
    if D.Level(key) == 3 then
        local l = dayIds[key]
        if l then for i = 1, #l do out[#out + 1] = l[i] end end
    else
        for c in pairs(kids[key] or {}) do D.IdsInNode(c, out) end
    end
    return out
end
--- Number of shared (synced) entries.
function D.TreeCount() local n = tree[0]; return n and n[3] or 0 end

-- In the tree: what every peer would accept. Anything else (the seed, or entries an older version let
-- in) is kept locally but never offered, so it cannot keep two peers different.
local function addSum(id, e)
    if e and D.InTree(id) and shareable(e) then treeAdd(id, e.at) end
    local x = idHash(id)
    local b = x % D.BUCKETS + 1
    bucketSum[b] = (bucketSum[b] + x) % 4294967296
    bucketCount[b] = bucketCount[b] + 1
    total = (total + x) % 4294967296
end

--- Bind to the SavedVariables table and build the index.
function D.Attach(store)
    entries = store
    wipe(byTarget)
    resetSums()
    local lists = {}
    for id, e in pairs(entries) do
        if valid(e) and e.id == id then
            local list = byTarget[e.t]
            if not list then list = {}; byTarget[e.t] = list; lists[#lists + 1] = list end
            list[#list + 1] = e
            addSum(id, e)
        else
            entries[id] = nil
        end
    end
    for i = 1, #lists do table.sort(lists[i], sortByTime) end -- once per player, not per entry
    hashCache, countCache = nil, nil
end

--- { "sum:count", ... } per bucket: what a peer compares to find which buckets differ.
function D.Buckets()
    local out = {}
    for b = 1, D.BUCKETS do out[b] = bucketCount[b] > 0 and (bucketSum[b] .. ":" .. bucketCount[b]) or 0 end
    return out
end

--- Our shared ids in the given buckets: { [bucket] = { id, ... } }.
function D.IdsIn(buckets)
    local want, out = {}, {}
    for i = 1, #buckets do want[buckets[i]] = true; out[buckets[i]] = {} end
    for id in pairs(entries) do
        local b = D.Bucket(id)
        if want[b] then local l = out[b]; l[#l + 1] = id end
    end
    return out
end

function D.OnChange(fn) listeners[#listeners + 1] = fn end
--- Tell listeners after silent merges (bulk sync).
function D.Notify() for i = 1, #listeners do listeners[i]({}) end end
local function changed(list)
    for i = 1, #listeners do listeners[i](list) end
end

--- Insert entries we do not have yet. Returns the list of new ones (empty when nothing changed).
function D.Merge(list, silent)
    local added = {}
    for i = 1, #list do
        local e = list[i]
        if valid(e) and not entries[e.id] then
            local copy = { id = e.id, k = e.k, t = D.Key(e.t), by = D.Key(e.by), r = D.Reason(e.r), at = e.at, ref = e.ref,
                s = e.k == "report" and e.s or nil }
            if copy.k == "report" and D.NoSurname(copy.t) then copy.s = "warn" end -- never a ban without a surname
            if copy.t and copy.by then
                entries[copy.id] = copy
                addSum(copy.id, copy)
                hashCache, countCache = nil, nil
                index(copy)
                added[#added + 1] = copy
            end
        end
    end
    if #added > 0 and not silent then changed(added) end
    return added
end

--- Extra checks for entries received from other players (on top of the basic shape check).
--- Returns true, or false and why.
D.MIN_TIME = 1704067200 -- 2024-01-01: nothing real is older
--- Checks with the same answer on every client, forever (so they decide what is synced at all).
function D.Shareable(e)
    if not valid(e) then return false, "malformed" end
    if e.at ~= e.at or e.at < D.MIN_TIME then return false, "bad time" end
    local t, by = D.Key(e.t), D.Key(e.by)
    if not t or not by then return false, "bad name" end
    if t == by or D.Short(t) == D.Short(by) and D.NoSurname(t) then return false, "self report" end
    -- ids are "<author>#..."; the seed list is built in, so nobody needs to send it
    if e.id:sub(1, #by + 1) ~= by .. "#" then return false, "id does not match author" end
    -- Only checks that give every client the same answer forever belong here: a refusal that depends on
    -- local state (what we hold, who is in the guild now) would leave peers different and resyncing
    -- forever. An absolve whose ref names another player's report simply clears nothing (see ActiveReports).
    return true
end
shareable = D.Shareable
function D.ValidRemote(e, now)
    local ok, why = D.Shareable(e)
    if not ok then return false, why end
    -- from a clock ahead of ours: refused for now, accepted once our time catches up
    if e.at > now + 600 then return false, "bad time" end
    return true
end

local seq = 0
function D.NewId(by, at)
    seq = seq + 1
    return string.format("%s#%d#%d%03d", by, at, math.random(0, 99999), seq % 1000)
end

--- Build a new entry (not stored). kind = "report" | "absolve".
function D.Make(kind, target, by, reason, at, ref, severity)
    local t, b = D.Key(target), D.Key(by)
    if not t or not b then return nil, "missing name" end
    if #t > MAX_NAME then return nil, "name too long" end
    -- keep a player's history strictly ordered even when two actions happen in the same second
    local list = byTarget[t]
    if list and #list > 0 and list[#list].at >= at then at = list[#list].at + 1 end
    local r = kind == "report" and D.ReportReason(t, reason) or D.Reason(reason)
    if kind == "report" and D.NoSurname(t) then severity = "warn" end
    return { id = D.NewId(b, at), k = kind, t = t, by = b, r = r, at = at, ref = ref, s = severity }
end

-- Test entries (developer /gbantest etc.): in memory only, never synced or saved, removed after a while.
local temp = {}

function D.Get(id) return entries[id] or temp[id] end

--- Only real (shared) entries: what sync may send.
function D.GetShared(id) return entries[id] end

function D.AddTemp(e)
    if not valid(e) or entries[e.id] or temp[e.id] then return nil end
    e.temp = true
    temp[e.id] = e
    index(e)
    changed({ e })
    return e
end

function D.RemoveTemp(id)
    local e = temp[id]
    if not e then return end
    temp[id] = nil
    local list = byTarget[e.t]
    for i = #list, 1, -1 do if list[i] == e then table.remove(list, i) end end
    if #list == 0 then byTarget[e.t] = nil end
    changed({})
end

--- Full history of one target (oldest first), or an empty table.
function D.History(key) return byTarget[key] or {} end

--- Reports of a target still in force: { report, ... } (oldest first).
function D.ActiveReports(key)
    local list = byTarget[key]
    if not list then return {} end
    local open, order = {}, {}
    for i = 1, #list do
        local e = list[i]
        if e.k == "report" then
            open[e.id] = e; order[#order + 1] = e
        elseif e.ref then
            open[e.ref] = nil
        else
            wipe(open)
        end
    end
    local out = {}
    for i = 1, #order do if open[order[i].id] then out[#out + 1] = order[i] end end
    return out
end

--- Is a report still in force (not absolved)?
function D.IsOpen(report)
    local active = D.ActiveReports(report.t)
    for i = 1, #active do if active[i].id == report.id then return true end end
    return false
end

--- Latest active ban (not warning) among active reports, or nil.
function D.LatestBan(active)
    for i = #active, 1, -1 do if active[i].s ~= "warn" then return active[i] end end
end

--- Look a player up. Entries saved without a surname match any surname.
--- Returns the key holding active reports (bans or warnings), those reports, and whether any is a ban; or nil.
function D.Lookup(name)
    local key = D.Key(name)
    if not key then return nil end
    local active = D.ActiveReports(key)
    if #active > 0 then return key, active, D.LatestBan(active) ~= nil end
    local short = D.Short(key)
    if short ~= key then
        active = D.ActiveReports(short)
        if #active > 0 then return short, active, D.LatestBan(active) ~= nil end
    end
    return nil
end

--- Has any active report (ban or warning).
function D.IsListed(name) return D.Lookup(name) ~= nil end

--- Has an active ban (black name).
function D.IsBanned(name) local _, _, banned = D.Lookup(name); return banned == true end

--- Optional predicate: targets not to show (guildmates). Their entries are kept and synced.
D.Hidden = nil

--- Every target with a summary, for lists: { key, active = n, reports = n, last = entry }
function D.Targets()
    local out = {}
    for key, list in pairs(byTarget) do
        if not (D.Hidden and D.Hidden(key)) then
            local reports = 0
            for i = 1, #list do if list[i].k == "report" then reports = reports + 1 end end
            local active = D.ActiveReports(key)
            out[#out + 1] = { key = key, active = #active, banned = D.LatestBan(active) ~= nil, reports = reports,
                last = list[#list] }
        end
    end
    return out
end

function D.Count()
    if not countCache then
        local n = 0
        for _ in pairs(entries) do n = n + 1 end
        countCache = n
    end
    return countCache
end

function D.Ids()
    local ids = {}
    for id in pairs(entries) do ids[#ids + 1] = id end
    table.sort(ids)
    return ids
end

--- Order-independent fingerprint of the whole log (equal logs => equal hash).
function D.Hash()
    if not hashCache then hashCache = string.format("%08x:%d", total, D.Count()) end
    return hashCache
end

return D
end

ns.Data = ns.NewData()
