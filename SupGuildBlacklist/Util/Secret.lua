-- Secret: the ONLY place that touches possibly-secret values.
-- Midnight/Forever returns "secret values" for combat data. Comparing, doing math, concatenating
-- or using them as table keys raises an error. Always run raw API results through these helpers.
local _, ns = ...

local S = {}
ns.Secret = S

local isSecret = issecretvalue or function() return false end
S.supported = issecretvalue ~= nil

function S.Is(v)
    return v ~= nil and isSecret(v) or false
end

--- number or nil
function S.Num(v)
    if v == nil or isSecret(v) then return nil end
    if type(v) == "number" then return v end
    return nil
end

--- string or nil
function S.Str(v)
    if v == nil or isSecret(v) then return nil end
    if type(v) == "string" then return v end
    return nil
end

--- true/false, or nil when secret/unknown
function S.Bool(v)
    if v == nil or isSecret(v) then return nil end
    return v and true or false
end

--- Safe printable form for logs.
function S.Describe(v)
    if v == nil then return "nil" end
    if isSecret(v) then return "<secret>" end
    if type(v) == "number" then
        if v == math.floor(v) then return tostring(v) end
        return string.format("%.2f", v)
    end
    return tostring(v)
end

--- Call fn(...) protected; returns ok plus all results.
function S.Call(fn, ...)
    if type(fn) ~= "function" then return false, "missing api" end
    return pcall(fn, ...)
end

--- Describe each of a function's return values: "a, <secret>, c"
function S.DescribeReturns(fn, ...)
    local res = { S.Call(fn, ...) }
    if not res[1] then return "ERR " .. S.Describe(res[2]) end
    local out = {}
    for i = 2, #res do out[#out + 1] = S.Describe(res[i]) end
    if #out == 0 then return "(no values)" end
    return table.concat(out, ", ")
end
