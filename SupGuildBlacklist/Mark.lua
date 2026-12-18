-- Mark: paint banned players' names black on nameplates, raid/party frames and target/focus frames
-- (warnings do not change the name), add a tooltip line, and pop up an alert when you meet a listed
-- player (group, whisper, invite, trade; optionally anywhere), at most once a day each.
-- Names are secret in combat inside instances: then we simply skip (nothing is compared or stored).
local _, ns = ...

local D, S = ns.Data, ns.Secret
local Mark = {}
ns.Mark = Mark

local function listedUnit(unit)
    if not unit or not S.Bool(UnitIsPlayer(unit)) then return nil end
    local name = ns.Util.FullName(unit)
    if not name or ns.Guild.IsMember(name) then return nil end -- guildmates are never marked
    return D.Lookup(name)
end

local function paint(fs, unit)
    if not fs or not fs.SetTextColor then return end
    local hit = ns.db.markNames and select(3, listedUnit(unit))
    if hit then
        if not fs.sgblOrig then fs.sgblOrig = { fs:GetTextColor() } end
        fs:SetTextColor(0, 0, 0)
    elseif fs.sgblOrig then
        fs:SetTextColor(unpack(fs.sgblOrig))
        fs.sgblOrig = nil
    end
end

local function paintFrame(frame)
    if frame and frame.unit then pcall(paint, frame.name or frame.Name, frame.unit) end
end

local function unitFrameName(frame)
    if not frame then return nil end
    local c = frame.TargetFrameContent and frame.TargetFrameContent.TargetFrameContentMain
    return (c and c.Name) or frame.name
end

local function paintTargetFrames()
    if TargetFrame then pcall(paint, unitFrameName(TargetFrame), "target") end
    if FocusFrame then pcall(paint, unitFrameName(FocusFrame), "focus") end
end

--- Repaint everything visible (after the list changed).
function Mark.Refresh()
    if C_NamePlate and C_NamePlate.GetNamePlates then
        for _, plate in ipairs(C_NamePlate.GetNamePlates() or {}) do paintFrame(plate.UnitFrame) end
    end
    paintTargetFrames()
    if CompactRaidFrameContainer and CompactRaidFrameContainer.ApplyToFrames then
        pcall(CompactRaidFrameContainer.ApplyToFrames, CompactRaidFrameContainer, "normal", paintFrame)
    end
end

-- Alert popup: the latest ban reason (or warning note) when you meet a listed player.
-- At most once a day per player (saved, so /reload does not repeat it); a new report alerts again.
Mark.COOLDOWN = 86400

--- Show the alert for a player name if due. Returns true when shown.
function Mark.Alert(name, force)
    if ns.Guild.IsMember(name) then return false end
    local key, active, banned = D.Lookup(name)
    if not key then return false end
    local e = banned and D.LatestBan(active) or active[#active]
    local seen = SupGuildBlacklistDB.alerted[key]
    local now = ns.Util.Now()
    if not force and seen and seen.id == e.id and now - seen.at < Mark.COOLDOWN then return false end
    SupGuildBlacklistDB.alerted[key] = { at = now, id = e.id }
    local title = banned and "|cffff2020BLACKLISTED|r" or "|cffffa000WARNING|r"
    local text = string.format("%s: |cffffffff%s|r\n\n%s\n\n|cffaaaaaa%s, %s|r", title, D.Display(key), e.r,
        D.Display(e.by), ns.Util.FormatTime(e.at))
    ns.Print("%s %s: %s", title, D.Display(key), e.r)
    if StaticPopup_Show then StaticPopup_Show("SGBL_ALERT", text) end
    if PlaySound and SOUNDKIT then PlaySound(banned and SOUNDKIT.RAID_WARNING or SOUNDKIT.READY_CHECK) end
    return true
end

-- When to alert (Options): in your group/raid, whispers (either way), invites and trade are on by default;
-- "anywhere" (target/mouseover, e.g. a stranger in a capital city) is off by default.
local function alertName(name, setting)
    name = S.Str(name)
    if not ns.db.alerts or not ns.db[setting] or not name or name == "" then return end
    if not ns.Guild.IsMember(name) then Mark.Alert(name) end
end
Mark.AlertName = alertName

local function alertUnit(unit, setting)
    if not ns.db.alerts or not ns.db[setting] or not UnitExists(unit) or not S.Bool(UnitIsPlayer(unit)) then return end
    local name = ns.Util.FullName(unit)
    if name and not ns.Guild.IsMember(name) then Mark.Alert(name) end
end

local function scanGroup()
    if not IsInGroup() then return end
    local prefix, n = "party", GetNumGroupMembers() - 1
    if IsInRaid() then prefix, n = "raid", GetNumGroupMembers() end
    for i = 1, n do alertUnit(prefix .. i, "alertGroup") end
end

local function addTooltip(tooltip)
    if not ns.db.tooltip or tooltip ~= GameTooltip then return end
    local _, unit = tooltip:GetUnit()
    unit = S.Str(unit)
    if not unit then return end
    local key, active, banned = listedUnit(unit)
    if not key then return end
    tooltip:AddLine(banned and "|cffff4040GUILD BLACKLIST|r" or "|cffffa000GUILD WARNING|r")
    for i = math.max(1, #active - 2), #active do
        local e = active[i]
        tooltip:AddLine(string.format("%s - %s (%s)", ns.Util.FormatTime(e.at), e.r, D.Display(e.by)), 1, 1, 1, true)
    end
end

ns:On("ID_LOADED", function()
    if hooksecurefunc then
        if CompactUnitFrame_UpdateName then hooksecurefunc("CompactUnitFrame_UpdateName", paintFrame) end
        if UnitFrame_Update then
            hooksecurefunc("UnitFrame_Update", function(self) pcall(paint, unitFrameName(self), self.unit) end)
        end
    end
    if StaticPopupDialogs then
        StaticPopupDialogs["SGBL_ALERT"] = { text = "%s", button1 = OKAY or "OK", timeout = 0, whileDead = true,
            hideOnEscape = true, showAlert = true }
    end
    if TooltipDataProcessor and Enum and Enum.TooltipDataType then
        TooltipDataProcessor.AddTooltipPostCall(Enum.TooltipDataType.Unit, addTooltip)
    end
    D.OnChange(function()
        Mark.Refresh()
        scanGroup()
    end)
end)

ns:On("NAME_PLATE_UNIT_ADDED", function(unit)
    local plate = C_NamePlate.GetNamePlateForUnit(unit)
    if plate then paintFrame(plate.UnitFrame) end
end)
ns:On("PLAYER_TARGET_CHANGED", function() paintTargetFrames(); alertUnit("target", "alertAlways") end)
ns:On("UPDATE_MOUSEOVER_UNIT", function() alertUnit("mouseover", "alertAlways") end)
ns:On("CHAT_MSG_WHISPER", function(_, sender) alertName(sender, "alertWhisper") end)
ns:On("CHAT_MSG_WHISPER_INFORM", function(_, target) alertName(target, "alertWhisper") end)
ns:On("PARTY_INVITE_REQUEST", function(sender) alertName(sender, "alertInvite") end)
ns:On("TRADE_SHOW", function() alertUnit("NPC", "alertTrade") end)
ns:On("PLAYER_FOCUS_CHANGED", paintTargetFrames)
ns:On("GROUP_ROSTER_UPDATE", scanGroup)
