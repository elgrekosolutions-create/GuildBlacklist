-- Options: a panel in Esc > Options > AddOns (also /sgbl options).
local _, ns = ...

local Options = {}
ns.Options = Options

local ITEMS = {
    { header = "Alerts" },
    { key = "alerts", label = "Enable alert popups", tip = "Master switch for the popup and sound." },
    { key = "alertGroup", label = "In my group or raid", indent = true },
    { key = "alertWhisper", label = "Whispers (sent or received)", indent = true },
    { key = "alertInvite", label = "Group invites I receive", indent = true },
    { key = "alertTrade", label = "Trade window opens", indent = true },
    { key = "alertAlways", label = "Anywhere (target or mouseover)", indent = true,
        tip = "Also alert for listed players you target or hover anywhere, e.g. in a city." },
    { header = "Display" },
    { key = "markNames", label = "Black names for blacklisted players", after = function() ns.Mark.Refresh() end },
    { key = "tooltip", label = "Tooltip line" },
    { key = "minimapShown", label = "Minimap button",
        get = function() return not ns.db.minimap.hide end,
        set = function(v) ns.db.minimap.hide = not v; ns.Minimap.Update() end },
}

local panel, checks, category

local function refresh()
    for _, c in ipairs(checks) do
        local it = c.item
        c:SetChecked(it.get and it.get() or (not it.get and ns.db[it.key]) or false)
    end
end

local function build()
    panel = CreateFrame("Frame")
    panel.name = "Guild Blacklist"
    local title = panel:CreateFontString(nil, "ARTWORK", "GameFontNormalLarge")
    title:SetPoint("TOPLEFT", 16, -16)
    title:SetText("Guild Blacklist")
    checks = {}
    local y = -50
    for _, it in ipairs(ITEMS) do
        if it.header then
            local h = panel:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
            h:SetPoint("TOPLEFT", 16, y - 6)
            h:SetText(it.header)
            y = y - 28
        else
            local c = CreateFrame("CheckButton", nil, panel, "UICheckButtonTemplate")
            c:SetPoint("TOPLEFT", it.indent and 40 or 20, y)
            local text = c.Text or c.text
            if text then text:SetText(it.label) end
            c.item = it
            c:SetScript("OnClick", function(self)
                local v = self:GetChecked() and true or false
                if it.set then it.set(v) else ns.db[it.key] = v end
                if it.after then it.after() end
            end)
            if it.tip then
                c:SetScript("OnEnter", function(self)
                    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
                    GameTooltip:SetText(it.tip, 1, 1, 1, 1, true)
                    GameTooltip:Show()
                end)
                c:SetScript("OnLeave", GameTooltip_Hide)
            end
            checks[#checks + 1] = c
            y = y - 28
        end
    end
    panel:SetScript("OnShow", refresh)
    if Settings and Settings.RegisterCanvasLayoutCategory then
        category = Settings.RegisterCanvasLayoutCategory(panel, panel.name)
        Settings.RegisterAddOnCategory(category)
    end
end

function Options.Open()
    if not panel then build() end
    if category and Settings.OpenToCategory then Settings.OpenToCategory(category:GetID()) end
end

ns:On("ID_LOADED", function() if CreateFrame then build() end end)
