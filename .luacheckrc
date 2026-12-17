std = "lua51"
max_line_length = 140
codes = true
exclude_files = { "tools/bin/**", "**/Libs/**", "_template/**" }
ignore = { "212/self", "211/ADDON", "212/_.*", "211/_", "213" }

-- WoW API globals shared by every addon. Extend as you use more of the API.
local wow = {
    "CreateFrame", "UIParent", "LibStub", "C_Timer", "C_AddOns", "C_Spell", "C_Item", "C_UnitAuras", "C_NamePlate",
    "C_DamageMeter", "Enum", "Settings", "GameTooltip", "GetTime", "time", "date", "debugstack", "debugprofilestop",
    "strsplit", "wipe", "tinsert", "bit", "issecretvalue", "InCombatLockdown", "GetBuildInfo",
    "UnitHealth", "UnitHealthMax", "UnitName", "UnitFullName", "GetNormalizedRealmName", "UnitGUID", "UnitLevel",
    "UnitClass", "UnitExists", "UnitIsPlayer", "UnitCanAttack", "UnitAffectingCombat", "IsInGroup", "IsInRaid",
    "IsInInstance", "SlashCmdList", "RAID_CLASS_COLORS",
    -- UI / interaction (scroll lists, menus, chat, secure targeting, cvars)
    "ScrollUtil", "CreateScrollBoxListLinearView", "CreateDataProvider", "ScrollBoxConstants", "UISpecialFrames",
    "Minimap", "GetCursorPosition", "GameTooltip_Hide", "TooltipDataProcessor", "ChatFrameUtil", "ChatFrame_SendTell",
    "C_PartyInfo", "IsShiftKeyDown", "InspectUnit", "CanInspect", "UnitIsUnit", "UnitPopup_OpenMenu", "MenuUtil",
    "PlaySound", "SOUNDKIT", "UnitPosition", "UnitIsVisible", "GetCVar", "SetCVar", "GetServerTime",
}
read_globals = wow

-- One block per addon for its own writable globals (SavedVariables, SLASH_*):
-- files["MyAddon/**"] = { globals = { "MyAddonDB", "MyAddonCharDB", "SLASH_MYADDON1" } }

local testCfg = { allow_defined_top = true, globals = { "_G" }, ignore = { "111", "112", "113", "121", "122", "131", "142", "143" } }
files["tools/sim/**"] = testCfg
files["tests/**"] = testCfg
files["SupGuildBlacklist/**"] = { globals = { "SupGuildBlacklistDB", "SupGuildBlacklistCharDB", "SLASH_SUPGUILDBLACKLIST1", "SLASH_SUPGUILDBLACKLIST2", "StaticPopupDialogs", "SlashCmdList", "_G" },
    read_globals = { "GetNumGuildMembers", "GetGuildRosterInfo", "C_GuildInfo", "IsInGuild", "hooksecurefunc", "CompactUnitFrame_UpdateName", "UnitFrame_Update", "TargetFrame", "FocusFrame", "CompactRaidFrameContainer", "GetNumGroupMembers", "StaticPopup_Show", "CANCEL", "OKAY", "Minimap", "Menu", "unpack" } }
