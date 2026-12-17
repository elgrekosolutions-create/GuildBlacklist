-- Offline scenario tests for AddonName. Run by test.bat AddonName (from the repo root).
package.path = "tools/sim/?.lua;" .. package.path
local print = print -- wowmock replaces the global print

local failures, passed = 0, 0
local function check(cond, msg)
    if cond then passed = passed + 1 else failures = failures + 1; print("  FAIL: " .. msg) end
end

local function setup()
    package.loaded.wowmock = nil
    AddonNameDB, AddonNameCharDB = nil, nil
    local M = require("wowmock")
    M.unit("player", { name = "Me", guid = "Player-1-0001", level = 60, health = 5000, max = 5000, isPlayer = true })
    local ns = M.loadAddon("AddonName", "AddonName")
    M.boot("AddonName")
    return M, ns
end

do
    local M, ns = setup()
    check(ns.db ~= nil, "loads: db created")
    check(#M.errors == 0, "loads: no Lua errors")
end

print(string.format("%d passed, %d failed", passed, failures))
if failures > 0 then os.exit(1) end
