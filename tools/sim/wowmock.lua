-- wowmock: minimal WoW client emulation for offline addon testing (Lua 5.1).
-- Provides a virtual clock, frames that record events/scripts, unit state driven by scenarios,
-- and "secret values" that ERROR on comparison/arithmetic/concat just like Midnight/Forever.
local M = {}

M.now = 1000
M.inCombat = false
M.secretHealth = false   -- true = like Forever: current HP always secret, other units' max HP secret
M.units = {}          -- [token] = { name, guid, level, classification, health, max, target, isPlayer, class, hostile, cast, auras = {harmful={},helpful={}} }
M.errors = {}
M.prints = {}

---------------------------------------------------------------- secrets
local SecretMT = {}
local function boom() error("attempt to use a secret value", 2) end
for _, mm in ipairs({ "__add", "__sub", "__mul", "__div", "__mod", "__pow", "__unm", "__concat",
    "__lt", "__le", "__len", "__call", "__index", "__newindex" }) do
    SecretMT[mm] = boom
end
SecretMT.__tostring = function() return "<secret>" end
function M.secret() return setmetatable({}, SecretMT) end
function issecretvalue(v) return type(v) == "table" and getmetatable(v) == SecretMT end

local function maybeSecret(v, secret)
    if secret then return M.secret() end
    return v
end

---------------------------------------------------------------- timers
local timers = {}
local function addTimer(delay, fn, interval)
    local t = { at = M.now + delay, fn = fn, interval = interval }
    timers[#timers + 1] = t
    return t
end
C_Timer = {
    After = function(d, fn) addTimer(d, fn) end,
    NewTicker = function(d, fn) local t = addTimer(d, fn, d); return { Cancel = function() t.cancel = true end } end,
    NewTimer = function(d, fn) local t = addTimer(d, fn); return { Cancel = function() t.cancel = true end } end,
}

local FRAME = 1 / 30 -- simulated frame time for OnUpdate scripts
M.frameCount = 0

local function runTimersUntil(target)
    while true do
        table.sort(timers, function(a, b) return a.at < b.at end)
        local t = timers[1]
        if not t or t.at > target then break end
        table.remove(timers, 1)
        M.now = t.at
        if not t.cancel then
            local ok, err = pcall(t.fn)
            if not ok then M.errors[#M.errors + 1] = "timer: " .. tostring(err) end
            if t.interval then t.at = M.now + t.interval; timers[#timers + 1] = t end
        end
    end
end

local function runOnUpdates()
    M.frameCount = M.frameCount + 1
    for _, f in ipairs(M.frames) do
        local h = f._shown and f._scripts.OnUpdate
        if h then
            local ok, err = pcall(h, f, FRAME)
            if not ok then M.errors[#M.errors + 1] = "OnUpdate: " .. tostring(err) end
        end
    end
end

function M.advance(dt)
    local target = M.now + dt
    while M.now + FRAME <= target do
        runTimersUntil(M.now + FRAME)
        M.now = M.now + FRAME
        runOnUpdates()
    end
    runTimersUntil(target)
    M.now = target
end

function GetTime() return M.now end
function debugprofilestop() return os.clock() * 1000 end
function GetFramerate() return 60 end
function GetNetStats() return 0, 0, 100, 100 end
function time() return os.time() end
date = os.date
function debugstack() return "" end
function print(...)
    local p = {}
    for i = 1, select("#", ...) do p[#p + 1] = tostring((select(i, ...))) end
    M.prints[#M.prints + 1] = table.concat(p, " ")
end

-- WoW's xpcall forwards extra args (Lua 5.1's does not)
local rawxpcall = xpcall
function xpcall(f, h, ...)
    local args, n = { ... }, select("#", ...)
    return rawxpcall(function() return f(unpack(args, 1, n)) end, h)
end

---------------------------------------------------------------- string/table helpers WoW adds
function strsplit(sep, s)
    local out = {}
    for piece in (s .. sep):gmatch("(.-)" .. sep:gsub("%p", "%%%0")) do out[#out + 1] = piece end
    return unpack(out)
end
function wipe(t) for k in pairs(t) do t[k] = nil end return t end
tinsert, tremove = table.insert, table.remove
bit = bit or {
    band = function(a, b)
        local r, p = 0, 1
        while a > 0 and b > 0 do
            if a % 2 == 1 and b % 2 == 1 then r = r + p end
            a, b, p = math.floor(a / 2), math.floor(b / 2), p * 2
        end
        return r
    end,
}
function AbbreviateNumbers(n) return tostring(math.floor(n)) end

---------------------------------------------------------------- frames
local eventFrames = {}   -- [event] = { frames }
M.frames = {}

local Frame = {}
Frame.__index = function(self, k)
    local v = rawget(Frame, k)
    if v then return v end
    if type(k) ~= "string" or not k:find("^%u") then return nil end -- methods are CamelCase; fields are not
    return function() end -- any unknown widget method is a no-op
end

local function newFrame(kind, name, parent, template)
    local f = setmetatable({ _kind = kind, _name = name, _parent = parent, _scripts = {}, _shown = true,
        _w = 200, _h = 20, _text = "", _points = {} }, Frame)
    if template and template:find("BasicFrameTemplate") then f.TitleText = newFrame("FontString") end
    if name then _G[name] = f end
    M.frames[#M.frames + 1] = f
    return f
end

function Frame:SetScript(k, fn) self._scripts[k] = fn end
function Frame:GetScript(k) return self._scripts[k] end
function Frame:HookScript(k, fn) local o = self._scripts[k]; self._scripts[k] = function(...) if o then o(...) end fn(...) end end
-- events addons may not register on Forever (confirmed in game: ADDON_ACTION_FORBIDDEN popup)
M.FORBIDDEN_EVENTS = { COMBAT_LOG_EVENT_UNFILTERED = true }
function Frame:RegisterEvent(e)
    if M.FORBIDDEN_EVENTS[e] then
        M.errors[#M.errors + 1] = "FORBIDDEN: RegisterEvent(" .. e .. ")"
        return
    end
    eventFrames[e] = eventFrames[e] or {}
    table.insert(eventFrames[e], self)
end
function Frame:RegisterUnitEvent(e) self:RegisterEvent(e) end
function Frame:UnregisterAllEvents()
    for _, list in pairs(eventFrames) do
        for i = #list, 1, -1 do if list[i] == self then table.remove(list, i) end end
    end
end
function Frame:GetName() return self._name end
local function regionOn(self, kind)
    if rawget(self, "_protected") then
        M.errors[#M.errors + 1] = "TAINT: created " .. kind .. " on protected frame " .. tostring(self._name)
    end
    return newFrame(kind, nil, self)
end
function Frame:CreateTexture() return regionOn(self, "Texture") end
function Frame:CreateFontString() return regionOn(self, "FontString") end
function Frame:GetWidth() return self._w end
function Frame:SetToplevel(v) self._toplevel = v end
function Frame:Raise() self._raised = (self._raised or 0) + 1 end
function Frame:GetHeight() return self._h end
function Frame:SetWidth(w) self._w = w end
function Frame:SetSize(w, h) self._w, self._h = w, h end
function Frame:Show() self._shown = true; if self._scripts.OnShow then self._scripts.OnShow(self) end end
function Frame:Hide() local was = self._shown; self._shown = false; if was and self._scripts.OnHide then self._scripts.OnHide(self) end end
function Frame:SetShown(v) if v then self:Show() else self:Hide() end end
function Frame:IsShown() return self._shown end
-- shown AND every parent shown (a hidden container hides its children without changing IsShown)
function Frame:IsVisible()
    local f = self
    while f do
        if not f._shown then return false end
        f = f._parent
    end
    return true
end
function Frame:SetText(t) self._text = t end
function Frame:GetText() return self._text end
function Frame:SetChecked(v) self._checked = v end
function Frame:GetChecked() return self._checked end
function Frame:HasFocus() return false end
function Frame:GetPoint() return "CENTER", nil, "CENTER", 0, 0 end
-- protection emulation: touching protected frames from addon code is recorded as an error
local function isProtected(f)
    while type(f) == "table" do
        if rawget(f, "_protected") then return true end
        f = rawget(f, "_parent") or rawget(f, "_anchoredTo")
    end
    return false
end
M.isProtected = isProtected
function Frame:SetPoint(point, rel, ...)
    if type(rel) == "table" then
        rawset(self, "_anchoredTo", rel)
        if isProtected(rel) then
            M.errors[#M.errors + 1] = "TAINT: anchored " .. tostring(self._kind) .. " to protected frame"
        end
    end
    self._points[#self._points + 1] = { point, rel, ... }
end
function Frame:GetLeft() return rawget(self, "_left") or 100 end
function Frame:GetRegions() return unpack(rawget(self, "_regions") or {}) end
function Frame:GetObjectType() return rawget(self, "_objType") or self._kind end
function Frame:CreateMaskTexture() local m = newFrame("MaskTexture", nil, self); m._objType = "MaskTexture"; return m end
function Frame:AddMaskTexture(m) local l = rawget(self, "_masks") or {}; l[#l + 1] = m; rawset(self, "_masks", l) end
function Frame:SetAtlas(a) rawset(self, "_atlas", a) end
function Frame:GetAtlas() return rawget(self, "_atlas") end
function Frame:GetBottom() return 500 end
function Frame:GetEffectiveScale() return 1 end
function Frame:ClearAllPoints() self._points = {} end
function Frame:GetVerticalScrollRange() return 0 end
function Frame:SetColorTexture(r, g, b, a) self._color = { r, g, b, a } end
function Frame:GetFrameLevel() return self._level or 1 end
function Frame:SetFrameLevel(l) self._level = l end
function Frame:SetStatusBarColor(r, g, b, a) self._color = { r, g, b, a } end
function Frame:GetStatusBarTexture()
    if not self._fill then self._fill = newFrame("Texture", nil, self) end
    return self._fill
end
function Frame:SetAlpha(a) self._alpha = a end
function Frame:GetAlpha() return self._alpha or 1 end
-- animation groups: enough for an Alpha fade (records what was asked; no real playback)
function Frame:CreateAnimationGroup()
    local g = { _anims = {}, _playing = false }
    function g:CreateAnimation(kind)
        local a = { _kind = kind }
        function a:SetFromAlpha(v) self._from = v end
        function a:SetToAlpha(v) self._to = v end
        function a:SetDuration(d) self._dur = d end
        function a:SetSmoothing(v) self._smooth = v end
        g._anims[#g._anims + 1] = a
        return a
    end
    function g:SetToFinalAlpha(v) self._final = v end
    function g:Play() self._playing = true end
    function g:Stop() self._playing = false end
    function g:IsPlaying() return self._playing end
    rawset(self, "_animGroup", g)
    return g
end
function Frame:SetMinMaxValues(lo, hi) self._min, self._max = lo, hi end -- secrets allowed
function Frame:SetValue(v) self._value = v end                             -- secrets allowed

function CreateFrame(kind, name, parent, template) return newFrame(kind, name, parent, template) end
-- scroll lists: just enough for windows to build (rows are not drawn)
local NoOp = setmetatable({}, { __index = function() return function() end end })
function CreateScrollBoxListLinearView() return NoOp end
ScrollUtil = { InitScrollBoxListWithScrollBar = function() end }
function CreateDataProvider(t) return { items = t } end

UIParent = newFrame("Frame", "UIParent")
Minimap = newFrame("Frame", "Minimap", UIParent); Minimap:SetSize(140, 140)
function Minimap:GetEffectiveScale() return 1 end
function Minimap:GetCenter() return 1000, 700 end
function GetCursorPosition() return 1100, 700 end
function IsShiftKeyDown() return M.shift == true end
GameTooltip = newFrame("GameTooltip", "GameTooltip")
function GameTooltip_Hide() end
ColorPickerFrame = newFrame("Frame", "ColorPickerFrame")
UISpecialFrames = {}
SlashCmdList = {}
Settings = {
    RegisterCanvasLayoutCategory = function(panel, name) return { GetID = function() return name end } end,
    RegisterAddOnCategory = function() end,
    RegisterCanvasLayoutSubcategory = function(parent, panel, name) return { GetID = function() return name end } end,
    OpenToCategory = function() end,
}
RAID_CLASS_COLORS = { MAGE = { r = 0.25, g = 0.78, b = 0.92 }, WARRIOR = { r = 0.78, g = 0.61, b = 0.43 } }
DebuffTypeColor = { Magic = { r = 0.2, g = 0.6, b = 1 }, Curse = { r = 0.6, g = 0, b = 1 }, none = { r = 0.8, g = 0, b = 0 } }

function M.fire(event, ...)
    local list = eventFrames[event]
    if not list then return end
    for _, f in ipairs(list) do
        local h = f._scripts.OnEvent
        if h then
            local ok, err = pcall(h, f, event, ...)
            if not ok then M.errors[#M.errors + 1] = event .. ": " .. tostring(err) end
        end
    end
end

---------------------------------------------------------------- unit API
local function U(unit)
    if not unit then return nil end
    local base, suffix = unit:match("^(.-)(target)$")
    if base and base ~= "" then
        local b = M.units[base]
        return b and b.target and M.units[b.target]
    end
    return M.units[unit]
end
local function tokenOf(u)
    for k, v in pairs(M.units) do if v == u then return k end end
end

local function healthSecret() return M.secretHealth end

function UnitExists(u) return U(u) ~= nil end
function UnitHealth(u) local x = U(u); return maybeSecret(x and x.health or 0, healthSecret()) end
function UnitHealthMax(u) local x = U(u); return maybeSecret(x and x.max or 0, M.secretHealth and x ~= M.units.player) end
function UnitName(u) local x = U(u); return x and x.name end
function UnitGUID(u) local x = U(u); return x and x.guid end
function UnitLevel(u) local x = U(u); return x and x.level or 0 end
function UnitClassification(u) local x = U(u); return x and (x.classification or "normal") end
function UnitIsPlayer(u) local x = U(u); return x and x.isPlayer or false end
function UnitPowerType(u) local x = U(u); return x and x.powerType or 0 end
function GetInventoryItemID(u, slot) local x = U(u); return x and x.items and x.items[slot] end
C_Item = C_Item or {}
M.itemInvType = {}
C_Item.GetItemInventoryTypeByID = function(id) return M.itemInvType[id] end
function UnitClass(u) local x = U(u); if x and x.class then return x.class, x.class end end
function UnitCanAttack(_, u) local x = U(u); return x and x.hostile or false end
function UnitIsFriend(_, u) local x = U(u); return x ~= nil and not x.hostile end
function UnitIsUnit(a, b) local x, y = U(a), U(b); return x ~= nil and x == y end
function UnitThreatSituation(_, u)
    local x = U(u)
    if not x or x.noThreat then return nil end
    return x.target == "player" and 3 or 0
end
function UnitIsDeadOrGhost(u) local x = U(u); return x ~= nil and (x.health or 1) <= 0 end
function UnitAffectingCombat(u) local x = U(u); return x ~= nil and (x.inCombat or false) end
function UnitAttackSpeed(u) local x = U(u); return x and x.swing or 2.0 end
-- armor/avoidance are secret in combat in game (log13/14); M.secretArmor reproduces that
M.armor, M.form = 1000, 0
function UnitArmor()
    if M.secretArmor and M.inCombat then return M.secret(), M.secret() end
    return M.armor, M.armor
end
function GetShapeshiftForm() return M.form end
local FORM_SPELL = { [1] = 5487, [3] = 768, [4] = 783 } -- druid, from log15
function GetShapeshiftFormInfo(i) return 136116, true, true, FORM_SPELL[i] or i end
M.resist = {}
function UnitResistance(_, i)
    if M.secretArmor and M.inCombat then return M.secret(), M.secret() end
    return M.resist[i] or 0, M.resist[i] or 0
end
function M.shift(form, armor)
    M.form = form
    if armor then M.armor = armor end
    M.fire("UPDATE_SHAPESHIFT_FORM")
end
function UnitGetIncomingHeals() return 0 end
function UnitGetTotalAbsorbs() return 0 end
function InCombatLockdown() return M.inCombat end
M.grouped = false
function IsInGroup(category)
    if category == LE_PARTY_CATEGORY_INSTANCE then return M.instanceGroup or false end
    if category == LE_PARTY_CATEGORY_HOME then return M.grouped end
    return M.grouped or M.instanceGroup or false
end
LE_PARTY_CATEGORY_HOME, LE_PARTY_CATEGORY_INSTANCE = 1, 2
M.raid, M.guild, M.channels = false, false, {}
function IsInRaid() return M.raid end
function IsInGuild() return M.guild end
function GetChannelName(name) return M.channels[name] or 0, name end
function Ambiguate(name) return (name:gsub("%-.*$", "")) end
function IsInInstance() return false, "none" end
function GetRealZoneText() return "Simland" end
function GetBuildInfo() return "1.60.1", "sim", "Nov 2026", 16001 end

function UnitCastingInfo(u)
    local x = U(u); local c = x and x.cast
    if not c or c.channel then return nil end
    return c.name, c.name, c.icon, c.startMs, c.endMs, false, "castguid", false, c.spellID
end
function UnitChannelInfo(u)
    local x = U(u); local c = x and x.cast
    if not c or not c.channel then return nil end
    return c.name, c.name, c.icon, c.startMs, c.endMs, false, false, c.spellID
end

C_AddOns = { GetAddOnMetadata = function(_, k) return k == "Version" and "sim" or nil end }
M.descriptions = {}
M.spellNames = {}
M.spellRanges = {}
M.currentSpells = {}
M.helpfulSpells = {}
M.aurasBlocked = false
M.sessionDuration = nil -- (tests set it; nil = the client gave none)
C_Spell = {
    GetSpellInfo = function(id)
        if type(id) == "string" then -- by name: the player's known spell of that name
            for k, n in pairs(M.spellNames) do if n == id then id = k; break end end
            if type(id) == "string" then return nil end
        end
        return { name = M.spellNames[id] or ("Spell" .. id), iconID = 1, spellID = id, maxRange = M.spellRanges[id] }
    end,
    IsCurrentSpell = function(id) return M.currentSpells[id] == true end,
    GetSpellDescription = function(id) return M.descriptions[id] or "" end,
    IsSpellHarmful = function(id) return not M.helpfulSpells[id] end,
}
M.plates = {}
C_NamePlate = {
    GetNamePlateForUnit = function(u)
        local x = U(u)
        for k, v in pairs(M.units) do
            if v == x and k:find("^nameplate") then
                if not M.plates[k] then
                    local plate = CreateFrame("Frame", nil, UIParent)
                    plate.UnitFrame = CreateFrame("Button", nil, plate)
                    plate.UnitFrame.healthBar = CreateFrame("StatusBar", nil, plate.UnitFrame)
                    M.plates[k] = plate
                end
                return M.plates[k]
            end
        end
    end,
}
C_UnitAuras = {
    GetAuraDataByIndex = function(u, i, filter)
        M.auraCalls = (M.auraCalls or 0) + 1
        if M.aurasBlocked then error("GetAuraDataByIndex(): Auras cannot be accessed when secret while tainted by an addon") end
        local x = U(u)
        if not x or not x.auras then return nil end
        local list = filter:find("HARMFUL") and x.auras.harmful or x.auras.helpful
        if filter:find("PLAYER") then
            local mine = {}
            for _, a in ipairs(list) do if a.sourceUnit == "player" then mine[#mine + 1] = a end end
            list = mine
        end
        return list and list[i]
    end,
}
Enum = { DamageMeterType = { DamageTaken = 7, DamageDone = 0, HealingDone = 2 }, DamageMeterSessionType = { Overall = 0, Current = 1 } }
M.meterSpells = {}
M.meterDone = {}
C_DamageMeter = {
    GetSessionDurationSeconds = function() return M.sessionDuration end,
    GetCombatSessionSourceFromType = function(_, dmType)
        local list = dmType == Enum.DamageMeterType.DamageTaken and M.meterSpells
            or dmType == Enum.DamageMeterType.HealingDone and M.meterHealed or M.meterDone
        local total = 0
        for _, s in ipairs(list) do total = total + s.totalAmount end
        return { totalAmount = total, maxAmount = total, combatSpells = list }
    end,
}

--- Blizzard compact party frame member (protected) showing `unit`.
function M.compactPartyFrame(i, unit)
    local f = newFrame("Button", "CompactPartyFrameMember" .. i, UIParent)
    f._protected = true
    f.unit, f.displayedUnit = unit, unit
    f.healthBar = newFrame("StatusBar", nil, f)
    f.healthBar._protected = true
    return f
end

--- Compact party pet frame; unit may be nil (frame exists before a pet is out, log19).
function M.compactPetFrame(i, unit)
    local f = newFrame("Button", "CompactPartyFramePet" .. i, UIParent)
    f._protected = true
    f.unit, f.displayedUnit = unit, unit
    f.healthBar = newFrame("StatusBar", nil, f)
    f.healthBar._protected = true
    return f
end

--- Blizzard-style protected player frame (modern layout) for taint tests.
function M.blizzardPlayerFrame()
    local pf = newFrame("Button", "PlayerFrame")
    pf._protected = true
    local hb = newFrame("StatusBar", "PlayerFrameHealthBar", pf)
    hb._protected = true
    local mask = newFrame("MaskTexture", nil, hb)
    mask._objType = "MaskTexture"
    mask._atlas = "UI-HUD-UnitFrame-Player-PortraitOn-Bar-Health-Mask"
    mask._left = 98
    hb.HealthBarMask = mask
    pf.PlayerFrameContent = { PlayerFrameContentMain = { HealthBarsContainer = { HealthBar = hb } } }
    return pf
end

---------------------------------------------------------------- scenario helpers
function M.unit(token, t)
    M.units[token] = t
    t.auras = t.auras or { harmful = {}, helpful = {} }
    if token:find("^nameplate") then M.fire("NAME_PLATE_UNIT_ADDED", token) end
    return t
end

function M.startCast(token, spellID, name, castTime, targetToken)
    local x = M.units[token]
    x.target = targetToken
    x.cast = { spellID = spellID, name = name, icon = 1, startMs = M.now * 1000, endMs = (M.now + castTime) * 1000 }
    M.fire("UNIT_SPELLCAST_START", token, "castguid", spellID)
end

function M.finishCast(token)
    local x = M.units[token]
    local id = x.cast and x.cast.spellID
    x.cast = nil
    M.fire("UNIT_SPELLCAST_SUCCEEDED", token, "castguid", id)
end

function M.damage(token, amount)
    local x = M.units[token]
    x.health = math.max(0, x.health - amount)
    M.fire("UNIT_HEALTH", token)
end

M.meterHealed = {}

function M.setTarget(token)
    M.units.target = token and M.units[token] or nil
    M.fire("PLAYER_TARGET_CHANGED")
end

function M.setCombat(v)
    M.inCombat = v
    M.fire(v and "PLAYER_REGEN_DISABLED" or "PLAYER_REGEN_ENABLED")
end

---------------------------------------------------------------- addon loading
-- .lua runs with (name, ns); .xml follows <Script file> and <Include file> relative to itself
-- GUI libraries need far more of the frame API than this mock has: they are stubbed instead
local SKIP = { "/AceGUI%-3%.0/", "/AceConfigDialog%-3%.0/", "/AceConfigCmd%-3%.0/", "/AceConfig%-3%.0%.lua$",
    "/AceComm%-3%.0/" }
local function loadFile(path, name, ns)
    for _, pat in ipairs(SKIP) do if path:find(pat) then return end end
    if path:find("%.xml$") then
        local f = assert(io.open(path, "r")); local xml = f:read("*a"); f:close()
        xml = xml:gsub("<!%-%-.-%-%->", "")
        local base = path:match("^(.*)/[^/]*$") or "."
        for tag, file in xml:gmatch("<(%a+)%s+file=\"([^\"]+)\"") do
            if tag == "Script" or tag == "Include" then loadFile(base .. "/" .. file:gsub("\\", "/"), name, ns) end
        end
        return
    end
    local probe = io.open(path, "r")
    if not probe then M.missing = M.missing or {}; M.missing[#M.missing + 1] = path; return end -- the game skips it too
    probe:close()
    local chunk, err = loadfile(path)
    if not chunk then error("load " .. path .. ": " .. err) end
    local ok, rerr = pcall(chunk, name, ns)
    if not ok then error("run " .. path .. ": " .. tostring(rerr)) end
end

function M.loadAddon(dir, name)
    local ns = {}
    local toc = assert(io.open(dir .. "/" .. name .. ".toc", "r"))
    for line in toc:lines() do
        line = line:gsub("\r", ""):gsub("^\239\187\191", "") -- strip CR and UTF-8 BOM
        if line ~= "" and not line:find("^#") then loadFile(dir .. "/" .. line:gsub("\\", "/"), name, ns) end
    end
    toc:close()
    -- AceComm: loopback stub. Sent messages are recorded (M.comm.sent); M.deliver hands one to the addon.
    if LibStub and not LibStub("AceComm-3.0", true) then
        local c = LibStub:NewLibrary("AceComm-3.0", 0)
        c.sent, c.handlers = {}, {}
        function c:Embed(t) t.RegisterComm, t.SendCommMessage = c.RegisterComm, c.SendCommMessage; return t end
        function c:RegisterComm(prefix, fn) c.handlers[prefix] = fn end
        function c:SendCommMessage(prefix, text, dist, target, _, cb, arg)
            c.sent[#c.sent + 1] = { prefix = prefix, text = text, dist = dist, target = target }
            if cb then cb(arg, #text, #text) end
        end
    end
    -- LibStub outlives one mock (it is a global): reattach the stub to this mock every load
    M.comm = LibStub and LibStub("AceComm-3.0", true)
    if M.comm then
        M.comm.sent = {}
        function M.deliver(prefix, text, dist, sender) M.comm.handlers[prefix](prefix, text, dist, sender) end
    end
    if LibStub and not LibStub("AceConfigDialog-3.0", true) then
        local d = LibStub:NewLibrary("AceConfigDialog-3.0", 0)
        d.added, d.opened = {}, {}
        function d:AddToBlizOptions(app, label) self.added[#self.added + 1] = app; return {}, label end
        d.OpenFrames = {}
        function d:Open(app) self.opened[#self.opened + 1] = app; self.OpenFrames[app] = {} end
        function d:Close(app) self.OpenFrames[app] = nil end
        function d:SetDefaultSize() end
    end
    return ns
end

function M.boot(name)
    M.fire("ADDON_LOADED", name)
    M.fire("PLAYER_LOGIN")
    M.fire("PLAYER_ENTERING_WORLD", true, false)
    for token in pairs(M.units) do
        if token:find("^nameplate") then M.fire("NAME_PLATE_UNIT_ADDED", token) end
    end
    M.advance(0.01)
end

return M
