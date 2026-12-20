#!/usr/bin/env lua
--[[
    Regression test: Settings > Easy Access > Button Size.

    vaultButton.scale multiplies the 60 px Easy Access button (50-150%). GetSettings clamps
    whatever is stored (old profiles have no value, a hand-edited one may be out of range or not
    a number), and GetButtonPixelSize turns it into the whole-pixel edge passed to SetSize.

    Loads the shipped Modules/VaultButton_Core.lua under wow_stub.lua.
]]

local passed, failed = 0, 0
local function assert_eq(actual, expected, msg)
    if actual == expected then
        passed = passed + 1
        print("  ok   " .. msg)
    else
        failed = failed + 1
        print(string.format("  FAIL %s: expected %s, got %s", msg, tostring(expected), tostring(actual)))
    end
end

local SCRIPT_DIR = ".github/scripts"
local ROOT = os.getenv("WN_ROOT") or "."
local stub = dofile(SCRIPT_DIR .. "/wow_stub.lua")

-- Load-time icon helpers (ns.UI_GetIconFile / ns.UI_GetIconMarkup) come from SharedWidgets in
-- the game; any ns.UI_* lookup here answers with a function returning an empty string.
local ns = setmetatable({}, {
    __index = function(_, k)
        if type(k) == "string" and k:sub(1, 3) == "UI_" then
            return function() return "" end
        end
        return nil
    end,
})
ns.L = {}
local WarbandNexus = { db = { global = {}, profile = {}, char = {} } }
ns.WarbandNexus = WarbandNexus

local function LoadFile(rel)
    local fh = assert(io.open(ROOT .. "/" .. rel, "rb"), "missing file: " .. rel)
    local src = fh:read("*a")
    fh:close()
    src = src:gsub("^\239\187\191", "")
    local chunk, err = loadstring(src, "@" .. rel)
    if not chunk then error("load " .. rel .. ": " .. tostring(err), 0) end
    local ok, rerr = pcall(chunk, "WarbandNexus", ns)
    if not ok then error("run " .. rel .. ": " .. tostring(rerr), 0) end
end

LoadFile("Modules/VaultButton_Core.lua")
local M = assert(rawget(ns, "VaultButton"), "VaultButton_Core did not register ns.VaultButton")

local function PixelsFor(storedScale)
    WarbandNexus.db.profile.vaultButton = { scale = storedScale }
    return M.GetButtonPixelSize(), WarbandNexus.db.profile.vaultButton.scale
end

print("Phase 1: Button Size setting")
do
    assert_eq(M.BUTTON_SIZE, 60, "100% is the 60 px button")
    assert_eq(M.BUTTON_SCALE_MIN, 0.5, "smallest size is 50%")
    assert_eq(M.BUTTON_SCALE_MAX, 1.5, "largest size is 150%")

    WarbandNexus.db.profile.vaultButton = nil
    local settings = M.GetSettings()
    assert_eq(settings.scale, 1.0, "a profile without the setting gets 100%")
    assert_eq(M.GetButtonPixelSize(), 60, "default size is 60 px")

    local px, stored = PixelsFor(0.5)
    assert_eq(px, 30, "50% is 30 px")
    px, stored = PixelsFor(1.5)
    assert_eq(px, 90, "150% is 90 px")
    px, stored = PixelsFor(0.75)
    assert_eq(px, 45, "75% is 45 px")
    px, stored = PixelsFor(0.85)
    assert_eq(px, 51, "85% rounds to a whole pixel (51 px)")

    px, stored = PixelsFor(0.1)
    assert_eq(px, 30, "a stored value below the range is clamped to 30 px")
    assert_eq(stored, 0.5, "and saved back as 50%")
    px, stored = PixelsFor(9)
    assert_eq(px, 90, "a stored value above the range is clamped to 90 px")
    assert_eq(stored, 1.5, "and saved back as 150%")
    px, stored = PixelsFor("big")
    assert_eq(px, 60, "a non-number falls back to 60 px")
    assert_eq(stored, 1.0, "and is saved back as 100%")

    local savedDb = WarbandNexus.db
    WarbandNexus.db = nil
    local okNoDb, pxNoDb = pcall(M.GetButtonPixelSize)
    WarbandNexus.db = savedDb
    assert_eq(okNoDb, true, "works before the database is ready")
    assert_eq(pxNoDb, 60, "and uses 60 px then")
end

assert_eq(#stub.errors, 0, "no errors raised inside stubbed timers/handlers")

print(string.format("\nTotal Checks: %d | Failures: %d", passed + failed, failed))
if failed > 0 then
    error("Easy Access button size suite failed with " .. failed .. " failure(s).")
end
print("Easy Access button size suite: ALL TESTS PASSED.")
