-- Minimap: a round button on the minimap edge. Left-click opens the window, drag moves it around the
-- minimap (position saved), tooltip shows the counts. /sgbl minimap hides or shows it.
local _, ns = ...

local D = ns.Data
local MM = {}
ns.Minimap = MM

local button

local function place()
    local angle = math.rad(ns.db.minimap.angle or 200)
    local r = (Minimap:GetWidth() / 2) + 6
    button:ClearAllPoints()
    button:SetPoint("CENTER", Minimap, "CENTER", math.cos(angle) * r, math.sin(angle) * r)
end

local function counts()
    local bans, warns = 0, 0
    for _, t in ipairs(D.Targets()) do
        if t.banned then bans = bans + 1 elseif t.active > 0 then warns = warns + 1 end
    end
    return bans, warns
end

local function onDragUpdate()
    local mx, my = Minimap:GetCenter()
    local scale = Minimap:GetEffectiveScale()
    local cx, cy = GetCursorPosition()
    cx, cy = cx / scale, cy / scale
    ns.db.minimap.angle = math.deg(math.atan2(cy - my, cx - mx)) % 360
    place()
end

local function build()
    button = CreateFrame("Button", "SupGuildBlacklistMinimapButton", Minimap)
    button:SetSize(31, 31)
    button:SetFrameStrata("MEDIUM")
    button:SetFrameLevel(8)
    button:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    button:RegisterForDrag("LeftButton")
    button:SetHighlightTexture("Interface\\Minimap\\UI-Minimap-ZoomButton-Highlight")

    local bg = button:CreateTexture(nil, "BACKGROUND")
    bg:SetTexture("Interface\\Minimap\\UI-Minimap-Background")
    bg:SetSize(20, 20)
    bg:SetPoint("TOPLEFT", 7, -5)
    local icon = button:CreateTexture(nil, "ARTWORK")
    icon:SetTexture("Interface\\AddOns\\SupGuildBlacklist\\Media\\Icon")
    icon:SetSize(17, 17)
    icon:SetPoint("TOPLEFT", 7, -6)
    icon:SetTexCoord(0.05, 0.95, 0.05, 0.95)
    local border = button:CreateTexture(nil, "OVERLAY")
    border:SetTexture("Interface\\Minimap\\MiniMap-TrackingBorder")
    border:SetSize(53, 53)
    border:SetPoint("TOPLEFT")

    button:SetScript("OnClick", function(_, mouse)
        if mouse == "RightButton" then ns.Options.Open() else ns.UI.Toggle() end
    end)
    button:SetScript("OnDragStart", function(self) self:SetScript("OnUpdate", onDragUpdate) end)
    button:SetScript("OnDragStop", function(self) self:SetScript("OnUpdate", nil) end)
    button:SetScript("OnEnter", function(self)
        local bans, warns = counts()
        GameTooltip:SetOwner(self, "ANCHOR_LEFT")
        GameTooltip:AddLine("Guild Blacklist")
        GameTooltip:AddLine(string.format("|cffff4040%d blacklisted|r, |cffffa000%d warnings|r", bans, warns), 1, 1, 1)
        GameTooltip:AddLine("Click: open the list", 0.7, 0.7, 0.7)
        GameTooltip:AddLine("Right-click: options", 0.7, 0.7, 0.7)
        GameTooltip:Show()
    end)
    button:SetScript("OnLeave", GameTooltip_Hide)
    place()
end

function MM.Update()
    if not ns.db.minimap.hide then
        if not button then build() end
        button:Show()
    elseif button then
        button:Hide()
    end
end

function MM.Toggle()
    ns.db.minimap.hide = not ns.db.minimap.hide
    MM.Update()
    ns.Print("Minimap button %s.", ns.db.minimap.hide and "hidden (/sgbl minimap to show it)" or "shown")
end

ns:On("PLAYER_LOGIN", function()
    if not Minimap then return end
    MM.Update()
end)

