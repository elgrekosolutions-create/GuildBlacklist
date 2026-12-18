-- UI: the blacklist window, right-click "Blacklist" on players, and slash commands.
local ADDON, ns = ...

local D = ns.Data
local UI = {}
ns.UI = UI

local frame, targetList, historyList, nameBox, reasonBox, searchBox, filters, header, absolveBtn, countText
local selected

---------------------------------------------------------------- popups

local function popupReason(dialog)
    local eb = dialog.EditBox or dialog.editBox
    return eb and eb:GetText() or ""
end

local TEST_TAG = "[TEST, not shared, gone in 5 min] "

local function report(name, reason, warn, test)
    local e, err = ns.Report(name, reason, warn, test)
    if not e then ns.Print("|cffff4040Not added:|r %s", err); return end
    ns.Print("%sAdded %s: %s", test and TEST_TAG or "", D.Colored(e.t), e.r)
    selected = e.t
    UI.Refresh()
end

local function absolve(name, reason, ref, test)
    local e, err = ns.Absolve(name, reason, ref, test)
    if not e then ns.Print("|cffff4040Not absolved:|r %s", err); return end
    ns.Print("%s%s |cffffffff%s|r: %s", e.temp and TEST_TAG or "", ref and "Undid a report of" or "Absolved", D.Display(e.t), e.r)
    UI.Refresh()
end

local function definePopups()
    StaticPopupDialogs["SGBL_REPORT"] = {
        text = "%s\nReason:", button1 = "Confirm", button2 = CANCEL or "Cancel",
        hasEditBox = true, maxLetters = 250, editBoxWidth = 260,
        OnAccept = function(self, data) report(data.name, popupReason(self), data.warn) end,
        EditBoxOnEnterPressed = function(eb)
            local p = eb:GetParent(); report(p.data.name, eb:GetText(), p.data.warn); p:Hide()
        end,
        EditBoxOnEscapePressed = function(eb) eb:GetParent():Hide() end,
        timeout = 0, whileDead = true, hideOnEscape = true,
    }
    StaticPopupDialogs["SGBL_ABSOLVE"] = {
        text = "%s\nReason (kept in the history):", button1 = "Confirm", button2 = CANCEL or "Cancel",
        hasEditBox = true, maxLetters = 250, editBoxWidth = 260,
        OnAccept = function(self, data) absolve(data.name, popupReason(self), data.ref) end,
        EditBoxOnEnterPressed = function(eb)
            local p = eb:GetParent(); absolve(p.data.name, eb:GetText(), p.data.ref); p:Hide()
        end,
        EditBoxOnEscapePressed = function(eb) eb:GetParent():Hide() end,
        timeout = 0, whileDead = true, hideOnEscape = true,
    }
end

function UI.AskReport(name, warn)
    local key = D.Key(name)
    if not key then return end
    if D.NoSurname(key) then warn = true end
    local text = (warn and "Add a warning on " or "Blacklist ") .. D.Display(key) .. "?"
    if D.NoSurname(key) then text = text .. "\n|cffffa000No surname: this will be a warning, not a ban.|r" end
    StaticPopup_Show("SGBL_REPORT", text, nil, { name = key, warn = warn })
end

function UI.AskAbsolve(name, ref)
    local text = ref and ("Undo this report of " .. D.Display(name) .. "?") or ("Absolve " .. D.Display(name) .. "?")
    StaticPopup_Show("SGBL_ABSOLVE", text, nil, { name = name, ref = ref })
end

---------------------------------------------------------------- window

local function makeList(parent, rowHeight, init, extent)
    local box = CreateFrame("Frame", nil, parent, "WowScrollBoxList")
    local bar = CreateFrame("EventFrame", nil, parent, "MinimalScrollBar")
    bar:SetPoint("TOPLEFT", box, "TOPRIGHT", 4, 0)
    bar:SetPoint("BOTTOMLEFT", box, "BOTTOMRIGHT", 4, 0)
    local view = CreateScrollBoxListLinearView()
    if extent and view.SetElementExtentCalculator then
        view:SetElementExtentCalculator(function(_, data) return extent(box, data) end)
    else
        view:SetElementExtent(rowHeight)
    end
    view:SetElementInitializer("Button", init)
    ScrollUtil.InitScrollBoxListWithScrollBar(box, bar, view)
    return box
end

local function editBox(parent, width, label)
    local eb = CreateFrame("EditBox", nil, parent, "InputBoxTemplate")
    eb:SetSize(width, 22)
    eb:SetAutoFocus(false)
    local fs = eb:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    fs:SetPoint("BOTTOMLEFT", eb, "TOPLEFT", -4, 2)
    fs:SetText(label)
    return eb
end

local function button(parent, width, text, onClick)
    local b = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
    b:SetSize(width, 22)
    b:SetText(text)
    b:SetScript("OnClick", onClick)
    return b
end

local function initTargetRow(row, item)
    if not row.text then
        row.hl = row:CreateTexture(nil, "BACKGROUND")
        row.hl:SetAllPoints()
        row.text = row:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
        row.text:SetPoint("TOPLEFT", 4, -3)
        row.text:SetPoint("TOPRIGHT", -74, -3)
        row.text:SetJustifyH("LEFT")
        row.date = row:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
        row.date:SetPoint("TOPRIGHT", -4, -4)
        row.reason = row:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
        row.reason:SetPoint("BOTTOMLEFT", 4, 4)
        row.reason:SetPoint("BOTTOMRIGHT", -4, 4)
        row.reason:SetJustifyH("LEFT")
        row.reason:SetWordWrap(false)
        row:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
    end
    local color = item.banned and D.RED or item.active > 0 and D.YELLOW or D.GREEN
    row.text:SetText(string.format("|cff%s%s|r", color, D.Display(item.key)))
    row.date:SetText(date("%Y-%m-%d", item.last.at))
    -- latest reason that matters: the ban, else the warning, else why they were absolved
    local open = D.ActiveReports(item.key)
    local shown = D.LatestBan(open) or open[#open] or item.last
    local n = #open > 1 and string.format("(%d) ", #open) or ""
    row.reason:SetText(n .. shown.r)
    row.hl:SetColorTexture(1, 1, 1, item.key == selected and 0.15 or 0)
    row:SetScript("OnClick", function() selected = item.key; UI.Refresh() end)
end

-- History rows grow with the reason (no cut-off): a small grey line (date, kind, author), then the reason.
local REASON_FONT, HIST_PAD = "GameFontHighlight", 64 -- 64 = undo button + margins
local measure

local function historyHeight(box, e)
    if not measure then
        measure = box:CreateFontString(nil, "OVERLAY", REASON_FONT)
        measure:Hide()
        measure:SetJustifyH("LEFT")
        measure:SetWordWrap(true)
    end
    measure:SetWidth(math.max(100, (box:GetWidth() or 0) - HIST_PAD))
    measure:SetText(e.r)
    return 26 + math.ceil(measure:GetStringHeight() or 14)
end

local function initHistoryRow(row, e)
    if not row.head then
        row.head = row:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        row.head:SetPoint("TOPLEFT", 4, -4)
        row.head:SetPoint("RIGHT", -HIST_PAD, 0)
        row.head:SetJustifyH("LEFT")
        row.text = row:CreateFontString(nil, "OVERLAY", REASON_FONT)
        row.text:SetPoint("TOPLEFT", row.head, "BOTTOMLEFT", 0, -4)
        row.text:SetPoint("RIGHT", -HIST_PAD, 0)
        row.text:SetJustifyH("LEFT")
        row.text:SetJustifyV("TOP")
        row.text:SetWordWrap(true)
        row.text:SetTextColor(1, 1, 1)
        row.line = row:CreateTexture(nil, "BACKGROUND")
        row.line:SetColorTexture(1, 1, 1, 0.08)
        row.line:SetPoint("BOTTOMLEFT", 0, 0)
        row.line:SetPoint("BOTTOMRIGHT", 0, 0)
        row.line:SetHeight(1)
        row.undo = CreateFrame("Button", nil, row, "UIPanelButtonTemplate")
        row.undo:SetSize(50, 18)
        row.undo:SetPoint("TOPRIGHT", -2, -2)
        row.undo:SetText("Undo")
    end
    local what
    if e.k == "report" then
        local label = e.s == "warn" and "Warning" or "Blacklist"
        what = D.IsOpen(e) and ((e.s == "warn" and "|cffffa000" or "|cffff4040") .. label .. "|r")
            or ("|cff999999" .. label:lower() .. " (cleared)|r")
    elseif e.ref then
        what = "|cff40ff40Undone|r"
    else
        what = "|cff40ff40Absolved|r"
    end
    if e.temp then what = "|cff00ccff[TEST]|r " .. what end
    row.head:SetText(string.format("|cffaaaaaa%s|r  %s  |cffaaaaaaby|r |cffffd100%s|r",
        ns.Util.FormatTime(e.at), what, D.Display(e.by)))
    row.text:SetText(e.r)
    -- only your own reports can be undone; other people's are cleared with "Absolve player"
    local canUndo = e.k == "report" and D.IsOpen(e) and e.by == ns.me
    row.undo:SetShown(canUndo)
    row.undo:SetScript("OnClick", function() UI.AskAbsolve(e.t, e.id) end)
end

local function build()
    frame = CreateFrame("Frame", "SupGuildBlacklistFrame", UIParent, "BasicFrameTemplateWithInset")
    frame:SetSize(780, 520)
    frame:SetPoint("CENTER")
    frame:SetMovable(true)
    frame:EnableMouse(true)
    frame:RegisterForDrag("LeftButton")
    frame:SetScript("OnDragStart", frame.StartMoving)
    frame:SetScript("OnDragStop", frame.StopMovingOrSizing)
    frame:SetFrameStrata("HIGH")
    frame.TitleText:SetText("Guild Blacklist")
    tinsert(UISpecialFrames, "SupGuildBlacklistFrame")

    -- add row
    nameBox = editBox(frame, 170, "Player (Name or Name Surname)")
    nameBox:SetPoint("TOPLEFT", 20, -50)
    reasonBox = editBox(frame, 230, "Reason")
    reasonBox:SetPoint("LEFT", nameBox, "RIGHT", 12, 0)
    local function add(warn)
        local name = nameBox:GetText()
        if not D.Key(name) then ns.Print("Enter a player name."); return end
        report(name, reasonBox:GetText(), warn)
        nameBox:SetText(""); reasonBox:SetText("")
        nameBox:ClearFocus(); reasonBox:ClearFocus()
    end
    nameBox:SetScript("OnEnterPressed", function() reasonBox:SetFocus() end)
    nameBox:SetScript("OnTabPressed", function() reasonBox:SetFocus() end)
    reasonBox:SetScript("OnEnterPressed", function() add(false) end)
    reasonBox:SetScript("OnTabPressed", function() nameBox:SetFocus() end)
    local addBtn = button(frame, 70, "Blacklist", function() add(false) end)
    addBtn:SetPoint("LEFT", reasonBox, "RIGHT", 8, 0)
    local warnBtn = button(frame, 60, "Warn", function() add(true) end)
    warnBtn:SetPoint("LEFT", addBtn, "RIGHT", 4, 0)
    addBtn = warnBtn
    local tgtBtn = button(frame, 80, "Use target", function()
        local name = UnitExists("target") and UnitIsPlayer("target") and ns.Util.FullName("target")
        if name then nameBox:SetText(D.Display(name)); reasonBox:SetFocus() else ns.Print("Target a player first.") end
    end)
    tgtBtn:SetPoint("LEFT", addBtn, "RIGHT", 4, 0)

    -- filter row
    searchBox = editBox(frame, 170, "Search")
    searchBox:SetPoint("TOPLEFT", nameBox, "BOTTOMLEFT", 0, -26)
    searchBox:SetScript("OnTextChanged", function() UI.Refresh() end)
    searchBox:SetScript("OnEnterPressed", searchBox.ClearFocus)
    filters = {}
    local prev = searchBox
    for _, f in ipairs({ { "bans", "|cffff4040Blacklist|r", true }, { "warns", "|cffffa000Warnings|r", true },
        { "absolved", "|cff40ff40Absolved|r", false } }) do
        local cb = CreateFrame("CheckButton", nil, frame, "UICheckButtonTemplate")
        cb:SetSize(24, 24)
        cb:SetPoint("LEFT", prev, "RIGHT", prev == searchBox and 10 or 64, 0)
        cb:SetChecked(f[3])
        cb:SetScript("OnClick", function() UI.Refresh() end)
        local t = cb:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        t:SetPoint("LEFT", cb, "RIGHT", 2, 0)
        t:SetText(f[2])
        filters[f[1]] = cb
        prev = cb
    end
    countText = frame:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    countText:SetPoint("TOPRIGHT", -20, -106)

    -- lists
    targetList = makeList(frame, 36, initTargetRow)
    targetList:SetPoint("TOPLEFT", searchBox, "BOTTOMLEFT", -6, -10)
    targetList:SetPoint("BOTTOMLEFT", 14, 14)
    targetList:SetWidth(320)

    header = frame:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    header:SetPoint("TOPLEFT", targetList, "TOPRIGHT", 24, 0)
    header:SetPoint("RIGHT", frame, "RIGHT", -34, 0)
    header:SetJustifyH("LEFT")
    header:SetWordWrap(false)
    absolveBtn = button(frame, 110, "Absolve player", function()
        if selected then UI.AskAbsolve(selected) end
    end)
    absolveBtn:SetPoint("TOPRIGHT", header, "BOTTOMRIGHT", 0, -8)
    local againBtn = button(frame, 90, "Report again", function() if selected then UI.AskReport(selected) end end)
    againBtn:SetPoint("RIGHT", absolveBtn, "LEFT", -4, 0)
    frame.againBtn = againBtn

    historyList = makeList(frame, 40, initHistoryRow, historyHeight)
    historyList:SetPoint("TOPLEFT", header, "BOTTOMLEFT", 0, -38)
    historyList:SetPoint("BOTTOMRIGHT", -34, 14)

    local optBtn = button(frame, 70, "Options", function() ns.Options.Open() end)
    optBtn:SetPoint("TOPRIGHT", -20, -28)

    frame:SetScript("OnShow", function() UI.Refresh() end)
end

function UI.Refresh()
    if not frame or not frame:IsShown() then return end
    local filter = (searchBox:GetText() or ""):lower()
    local items, bans, warns = {}, 0, 0
    for _, t in ipairs(D.Targets()) do
        local kind = t.banned and "bans" or t.active > 0 and "warns" or "absolved"
        if kind == "bans" then bans = bans + 1 elseif kind == "warns" then warns = warns + 1 end
        if filters[kind]:GetChecked() and (filter == "" or t.key:lower():find(filter, 1, true)
            or t.last.r:lower():find(filter, 1, true)) then
            items[#items + 1] = t
        end
    end
    table.sort(items, function(a, b) return a.last.at > b.last.at end)
    targetList:SetDataProvider(CreateDataProvider(items), ScrollBoxConstants.RetainScrollPosition)
    countText:SetText(string.format("%d bans, %d warnings, %d entries", bans, warns, D.Count()))

    local hist = {}
    if selected then
        local h = D.History(selected)
        for i = #h, 1, -1 do hist[#hist + 1] = h[i] end -- newest first
        local open = D.ActiveReports(selected)
        local n = #open
        header:SetText(D.Colored(selected))
        absolveBtn:SetEnabled(n > 0)
        frame.againBtn:Enable()
    else
        header:SetText("Select a player")
        absolveBtn:Disable()
        frame.againBtn:Disable()
    end
    historyList:SetDataProvider(CreateDataProvider(hist), ScrollBoxConstants.RetainScrollPosition)
end

function UI.Toggle()
    -- a frame is created shown: on the first click just show it (toggling would hide it)
    if not frame then build(); frame:Show(); UI.Refresh(); return end
    frame:SetShown(not frame:IsShown())
end

function UI.Open(name)
    if not frame then build() end
    if name then selected = D.Lookup(name) or D.Key(name); filters.absolved:SetChecked(true) end
    frame:Show()
    UI.Refresh()
end

---------------------------------------------------------------- right-click menu on players

local MENUS = { "MENU_UNIT_PLAYER", "MENU_UNIT_ENEMY_PLAYER", "MENU_UNIT_PARTY", "MENU_UNIT_RAID_PLAYER",
    "MENU_UNIT_FRIEND", "MENU_UNIT_TARGET", "MENU_UNIT_FOCUS", "MENU_UNIT_COMMUNITIES_GUILD_MEMBER",
    -- Recent Allies list (exact tag unconfirmed: unknown tags are simply never opened; /sgbl menutags finds it)
    "MENU_UNIT_RECENT_ALLY", "MENU_UNIT_RECENT_ALLIES", "MENU_RECENT_ALLY", "MENU_UNIT_RECENT_ALLY_OFFLINE",
    "MENU_UNIT_CHAT_ROSTER", "MENU_UNIT_BN_FRIEND", "MENU_UNIT_FRIEND_OFFLINE", "MENU_UNIT_OTHER_PLAYER" }

local function addMenu(_, root, ctx)
    if not ctx or type(ctx.name) ~= "string" then return end
    local name = ctx.server and ctx.server ~= "" and (ctx.name .. "-" .. ctx.server) or ctx.name
    if ctx.unit then
        -- players only (the same unit menus open on NPCs, pets and companions)
        if not ns.Secret.Bool(UnitIsPlayer(ctx.unit)) then return end
        name = ns.Util.FullName(ctx.unit) or name
    end
    local key = D.Key(name)
    if not key or key == ns.me or ns.Guild.IsMember(key) then return end -- never for yourself or guildmates
    root:CreateDivider()
    root:CreateTitle("Guild Blacklist")
    if D.IsListed(name) then
        root:CreateButton("Show blacklist entry", function() UI.Open(name) end)
        root:CreateButton("Absolve", function() UI.AskAbsolve((D.Lookup(name))) end)
    end
    if not D.IsBanned(name) then
        root:CreateButton("Blacklist...", function() UI.AskReport(name) end)
        root:CreateButton("Warn...", function() UI.AskReport(name, true) end)
    end
end

---------------------------------------------------------------- slash

local HELP = {
    "/gban <reason> - blacklist your target (black name + popup)",
    "/gwarn <reason> - add a warning on your target (popup only)",
    "/gabsolve [reason] - absolve your target (history is kept)",
    "dev: /gbantest /gwarntest /gabsolvetest - same, local only, removed after 5 minutes",
    "/sgbl - open the window",
    "/sgbl add <Name or Name-Surname> <reason> - blacklist a player",
    "/sgbl target [reason] - blacklist your target",
    "/sgbl absolve <Name or Name-Surname> [reason] - clear a player (history is kept)",
    "/sgbl check <name> - show a player's status",
    "/sgbl sync - ask the guild for missing entries",
    "/sgbl minimap - show or hide the minimap button",
    "/sgbl options - alert and display settings",
}

local function slash(msg)
    local cmd, rest = (msg or ""):match("^%s*(%S*)%s*(.-)%s*$")
    cmd = cmd:lower()
    if cmd == "" or cmd == "show" then
        UI.Toggle()
    elseif cmd == "add" then
        local name, reason = rest:match("^(%S+)%s*(.*)$")
        if not name then ns.Print("Usage: /sgbl add <name> <reason>"); return end
        report(name, reason)
    elseif cmd == "target" then
        local name = UnitExists("target") and UnitIsPlayer("target") and ns.Util.FullName("target")
        if not name then ns.Print("Target a player first."); return end
        report(name, rest)
    elseif cmd == "absolve" then
        local name, reason = rest:match("^(%S+)%s*(.*)$")
        if not name then ns.Print("Usage: /sgbl absolve <name> [reason]"); return end
        absolve(name, reason)
    elseif cmd == "check" then
        local key, active = D.Lookup(rest)
        if not key then ns.Print("%s is not on the list.", rest); return end
        ns.Print("%s (%d report%s):", D.Colored(key), #active, #active == 1 and "" or "s")
        for _, e in ipairs(active) do
            ns.Print("  %s %s - %s", ns.Util.FormatTime(e.at), D.Display(e.by), e.r)
        end
    elseif cmd == "minimap" then
        ns.Minimap.Toggle()
    elseif cmd == "options" or cmd == "config" then
        ns.Options.Open()
    elseif cmd == "menutags" then
        -- open any right-click menu within 5 s; prints the open menu's tags (to support a new menu)
        if Menu and Menu.PrintOpenMenuTags then
            ns.Print("Open the right-click menu now (5 s)...")
            C_Timer.After(5, function() Menu.PrintOpenMenuTags() end)
        else
            ns.Print("This client has no Menu.PrintOpenMenuTags.")
        end
    elseif cmd == "sync" then
        ns.Sync.Hello()
        ns.Print("Asked the guild for missing entries (%d synced entries).", D.TreeCount())
    elseif cmd == "dev" and (ns.devInstall or ns.build == "dev") then
        ns.Sync.Dev(rest)
    else
        for _, l in ipairs(HELP) do ns.Print(l) end
    end
end

ns:On("ID_LOADED", function()
    SLASH_SUPGUILDBLACKLIST1, SLASH_SUPGUILDBLACKLIST2 = "/sgbl", "/blacklist"
    SlashCmdList.SUPGUILDBLACKLIST = slash
    -- target commands: /gban /gwarn /gabsolve, and in developer installs their *test variants
    local function onTarget(cmd, action)
        return function(reason)
            local name = UnitExists("target") and UnitIsPlayer("target") and ns.Util.FullName("target")
            if not name then ns.Print("Target a player first: /%s <reason>", cmd); return end
            action(name, reason)
        end
    end
    local cmds = {
        gban = function(n, r) report(n, r, false) end,
        gwarn = function(n, r) report(n, r, true) end,
        gabsolve = function(n, r) absolve(n, r) end,
    }
    if ns.devInstall or ns.build == "dev" then
        cmds.gbantest = function(n, r) report(n, r, false, true) end
        cmds.gwarntest = function(n, r) report(n, r, true, true) end
        cmds.gabsolvetest = function(n, r) absolve(n, r, nil, true) end
    end
    UI.Cmd = {}
    for cmd, action in pairs(cmds) do
        local id = "SUPGUILDBLACKLIST_" .. cmd:upper()
        _G["SLASH_" .. id .. "1"] = "/" .. cmd
        SlashCmdList[id] = onTarget(cmd, action)
        UI.Cmd[cmd] = SlashCmdList[id]
    end
    UI.Ban, UI.Warn = UI.Cmd.gban, UI.Cmd.gwarn
    UI.Slash = slash
    if StaticPopupDialogs then definePopups() end
    if Menu and Menu.ModifyMenu then
        for _, m in ipairs(MENUS) do Menu.ModifyMenu(m, addMenu) end
    end
    -- batch refreshes: a burst of changes (sync) redraws the window once
    local due = false
    D.OnChange(function()
        if due then return end
        due = true
        C_Timer.After(0.3, function() due = false; UI.Refresh() end)
    end)
    local ldb = LibStub("LibDataBroker-1.1", true)
    if ldb then
        ldb:NewDataObject(ADDON, {
            type = "launcher", text = "Blacklist", icon = "Interface\\AddOns\\SupGuildBlacklist\\Media\\Icon",
            OnClick = function(_, mouse) if mouse == "RightButton" then ns.Options.Open() else UI.Toggle() end end,
        })
    end
end)
