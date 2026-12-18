-- Core: namespace, event bus, small helpers.
-- Every other file does `local _, ns = ...` and hangs its module off ns.
-- Internal events are prefixed "ID_" and never registered with the client.
local ADDON, ns = ...

ns.name = ADDON
ns.version = (C_AddOns and C_AddOns.GetAddOnMetadata(ADDON, "Version")) or "dev"

local frame = CreateFrame("Frame")
local handlers = {}

local function onError(err)
    if ns.Log then ns.Log("error", "%s", tostring(err)) end
    print("|cffff5555" .. ADDON .. " error:|r", err)
end
ns.OnError = onError

--- Subscribe to a client event or an internal "ID_" event.
function ns:On(event, fn)
    local list = handlers[event]
    if not list then
        list = {}
        handlers[event] = list
        if not event:find("^ID_") then
            local ok, err = pcall(frame.RegisterEvent, frame, event)
            if not ok then onError("cannot register " .. event .. ": " .. tostring(err)) end
        end
    end
    list[#list + 1] = fn
end

--- Dispatch to all subscribers; one failing handler never blocks the others.
function ns:Fire(event, ...)
    local list = handlers[event]
    if not list then return end
    for i = 1, #list do xpcall(list[i], onError, ...) end
end

frame:SetScript("OnEvent", function(_, event, ...) ns:Fire(event, ...) end)

ns.Util = {}

function ns.Util.Copy(src)
    if type(src) ~= "table" then return src end
    local t = {}
    for k, v in pairs(src) do t[k] = ns.Util.Copy(v) end
    return t
end

--- Fill missing keys in dst from defaults (recursively). Never overwrites user values.
function ns.Util.Merge(dst, defaults)
    for k, v in pairs(defaults) do
        if dst[k] == nil then
            dst[k] = ns.Util.Copy(v)
        elseif type(v) == "table" and type(dst[k]) == "table" then
            ns.Util.Merge(dst[k], v)
        end
    end
    return dst
end

--- Background job queue: a few jobs per frame, paused in combat.
local jobs, jobFrame = {}, CreateFrame("Frame")
jobFrame:Hide()
jobFrame:SetScript("OnUpdate", function(self)
    if InCombatLockdown() then return end
    for _ = 1, 3 do
        local job = table.remove(jobs, 1)
        if not job then self:Hide(); return end
        xpcall(job, onError)
    end
end)
function ns.Util.Queue(fn)
    jobs[#jobs + 1] = fn
    jobFrame:Show()
end

--- Error-safe C_Timer ticker.
function ns.Util.Ticker(interval, fn)
    return C_Timer.NewTicker(interval, function() xpcall(fn, onError) end)
end

--- "Name-Surname" (Forever: the realm part of a name is the surname). nil if secret.
function ns.Util.FullName(unit)
    local S = ns.Secret
    local name, realm
    if UnitFullName then name, realm = UnitFullName(unit) end
    if not S.Str(name) then name, realm = UnitName(unit) end
    name, realm = S.Str(name), S.Str(realm)
    if not name then return nil end
    if (not realm or realm == "") and unit == "player" and GetNormalizedRealmName then
        realm = S.Str(GetNormalizedRealmName())
    end
    return (realm and realm ~= "") and (name .. "-" .. realm) or name
end

--- Server time (epoch seconds) for report dates.
function ns.Util.Now()
    return (GetServerTime and GetServerTime()) or time()
end

function ns.Util.FormatTime(at)
    return date("%Y-%m-%d %H:%M", at)
end

function ns.Print(fmt, ...)
    print("|cff999999[Blacklist]|r " .. (select("#", ...) > 0 and fmt:format(...) or fmt))
end

--- Debug log: ring buffer in SavedVariables (SupGuildBlacklistDB.log), read after /reload.
local LOG_MAX = 500
function ns.Log(area, fmt, ...)
    local db = SupGuildBlacklistDB
    if not db then return end
    local log = db.log
    if type(log) ~= "table" then log = {}; db.log = log end
    local ok, text = pcall(string.format, fmt, ...)
    log[#log + 1] = date("%m-%d %H:%M:%S") .. " [" .. area .. "] " .. (ok and text or fmt)
    while #log > LOG_MAX do table.remove(log, 1) end
end

-- Guild roster cache: which players are guildmates (to trust sync and to catch reports of our own members).
local roster, rosterCount, firstNames, online = {}, 0, {}, 0
ns.Guild = {}
function ns.Guild.IsMember(name)
    local key = ns.Data.Key(name)
    if not key then return false end
    if roster[key] then return true end
    return roster[ns.Data.Short(key)] == "short" -- unique first name, stored without a surname
end
--- True when a report on this name could hit a guildmate: the exact member, or, for a name without
--- a surname, any member with that first name.
function ns.Guild.Protects(name)
    local key = ns.Data.Key(name)
    if not key then return false end
    if roster[key] then return true end
    return ns.Data.NoSurname(key) and (firstNames[key] or 0) > 0
end
function ns.Guild.Known() return rosterCount > 0 end
--- Guildmates online right now (0 when unknown).
function ns.Guild.Online() return online end
--- Ask the server for a fresh roster (GUILD_ROSTER_UPDATE follows; the server throttles repeats).
function ns.Guild.Request()
    if C_GuildInfo and C_GuildInfo.GuildRoster then C_GuildInfo.GuildRoster() end
end
local function readRoster()
    if not GetNumGuildMembers then return end
    local n = GetNumGuildMembers()
    if n == 0 and rosterCount > 0 and IsInGuild and IsInGuild() then return end -- partial update, keep the last list
    wipe(roster); wipe(firstNames); rosterCount, online = 0, 0
    for i = 1, n do
        local name, _, _, _, _, _, _, _, isOnline = GetGuildRosterInfo(i)
        if isOnline then online = online + 1 end
        local key = ns.Data.Key(name)
        if key then
            roster[key] = true; rosterCount = rosterCount + 1
            local short = ns.Data.Short(key)
            firstNames[short] = (firstNames[short] or 0) + 1
        end
    end
    for short, c in pairs(firstNames) do if c == 1 and not roster[short] then roster[short] = "short" end end
end
ns:On("GUILD_ROSTER_UPDATE", readRoster)

-- SavedVariables
ns:On("ADDON_LOADED", function(name)
    if name ~= ADDON then return end
    SupGuildBlacklistDB = ns.Util.Merge(SupGuildBlacklistDB or {}, {
        schema = 1,
        entries = {},
        alerted = {},
        profile = { alerts = true, alertAlways = false, alertGroup = true, alertWhisper = true,
            alertInvite = true, alertTrade = true, markNames = true, tooltip = true, minimap = { angle = 200 } },
    })
    SupGuildBlacklistCharDB = SupGuildBlacklistCharDB or {}
    ns.db = SupGuildBlacklistDB.profile
    ns.Data.Attach(SupGuildBlacklistDB.entries)
    -- reports on guildmates are kept (so every copy holds the same log) but never shown
    ns.Data.Hidden = function(key) return ns.Guild.IsMember(key) end
    ns:Fire("ID_LOADED")
end)

ns:On("PLAYER_LOGIN", function()
    ns.me = ns.Util.FullName("player")
    if C_GuildInfo and C_GuildInfo.GuildRoster then C_GuildInfo.GuildRoster() end
    readRoster()
    ns.Log("core", "login %s v%s, in guild %s", tostring(ns.me), ns.version, tostring(IsInGuild and IsInGuild()))
end)
