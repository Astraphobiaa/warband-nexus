#!/usr/bin/env lua
--[[
    Regression test: the Talents / Skills / Recipes windows (Modules/UI/CharacterSystemsPopup.lua)
    do not build new frames or FontStrings on every open or repaint.

    2026-12-11: each open called ns.UI_CreateExternalWindow without `persistent`, which builds a
    whole new dialog and parks the previous one in the recycle bin -- frames are never freed, so
    every open leaked the shell, its scroll, panes, search box and every FontString drawn into it.
    The windows now keep one persistent shell each (Shell.Acquire), build their static widgets once
    and draw per-paint labels from pools (Shell.Fs).

    Static checks on the source:
      1. no direct CreateExternalWindow call: every window comes from ns.UI_AcquirePersistentWindow;
      2. the per-paint draw functions create no FontString directly (they use Shell.Fs);
      3. the open functions do not hook OnVerticalScroll (a hook per open stacks up on a reused
         scroll) -- only Shell.BuildRecipeUI, which runs once per shell, may.
]]

local ROOT = os.getenv("WN_ROOT") or "."
local path = ROOT .. "/Modules/UI/CharacterSystemsPopup.lua"
local fh = assert(io.open(path, "r"), "cannot open " .. path)
local src = fh:read("*a")
fh:close()

local checks, failures = 0, 0
local function Check(ok, msg)
    checks = checks + 1
    if ok then
        print("  PASS " .. msg)
    else
        failures = failures + 1
        print("  FAIL " .. msg)
    end
end

--- Body of `header` up to the next top-level `end` line.
local function Body(header)
    local a = src:find(header, 1, true)
    if not a then return nil end
    local b = src:find("\nend\n", a, true)
    return src:sub(a, b or #src)
end

-- 1. Persistent shells only: every window goes through the shared helper.
local direct = 0
for _ in src:gmatch("CreateExternalWindow%(") do direct = direct + 1 end
Check(direct == 0, "no direct CreateExternalWindow call (" .. direct .. " found)")
Check(src:find("ns.UI_AcquirePersistentWindow(", 1, true) ~= nil, "windows come from ns.UI_AcquirePersistentWindow")

-- 2. Per-paint draws use pooled FontStrings.
for _, fn in ipairs({
    "local function DrawTalentTab(",
    "local function DrawSkillTree(",
    "local function DrawReadyColumn(",
}) do
    local body = Body(fn)
    Check(body ~= nil, fn .. " exists")
    if body then
        Check(not body:find("CreateFontString", 1, true), fn .. " creates no FontString per paint")
    end
end

-- 3. Opens do not stack scroll hooks; the open paths do not rebuild the shell's static widgets.
for _, fn in ipairs({
    "function WarbandNexus:ShowTalentTreePopup(",
    "function WarbandNexus:ShowSkillsPopup(",
    "function WarbandNexus:ShowProfessionRecipesPopup(",
}) do
    local body = Body(fn)
    Check(body ~= nil, fn .. " exists")
    if body then
        Check(not body:find("HookScript", 1, true), fn .. " installs no hook per open")
        Check(not body:find("CreateSearchBox", 1, true), fn .. " builds no search box per open")
        Check(not body:find("BuildScroll(content", 1, true) or body:find("if not s.scroll then", 1, true),
            fn .. " builds its scroll once per shell")
    end
end
local build = Body("function Shell.BuildRecipeUI(")
Check(build ~= nil and build:find("HookScript", 1, true) ~= nil, "Shell.BuildRecipeUI owns the one scroll hook")

print(string.format("\nTotal Checks: %d | Failures: %d", checks, failures))
if failures > 0 then os.exit(1) end
print("All tests passed.")
