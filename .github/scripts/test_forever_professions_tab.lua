#!/usr/bin/env lua5.1
--[[
    The retail Professions tab on WoW Forever (ProfessionsUI.lua FOREVER_COLUMNS branch).

    Forever saves the classic skill ladder only (SV, 2026-12-07):
      professionExpansions.Mining = { {skillLineID=2946, 28/75}, {skillLineID=2916, 0/0} }
      systems.recipes[186]        = { recipes = {...}, known = n }   (base skillLine)
    The tab must:
      - pick 2946 (28/75), never the empty Midnight line 2916 that retail's filter prefers
      - read Recipes known / total from the saved recipe list
      - count skill-ups (learned recipes below grey, difficulty < 3) and print them as "(n)" after the skill
      - read each secondary skill (cooking, firstAid, fishing) for its own column
      - hide the info (?) column (the Open button covers it) and build the profession tooltip
        (skill, recipes, skill-up recipes by difficulty with their grey-at level)
      - keep only Skill, Recipes and the three secondary columns among the toggleable ones, also in the picker
    and on retail keep the Midnight behaviour and never show the Forever-only columns.

    Loads the shipped Modules/UI/ProfessionsUI.lua over an inert global stub (the same approach as
    test_forever_toc_load.lua) and reaches its file-local PUI table through an exported closure.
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

local ROOT = os.getenv("WN_ROOT") or "."
local loadstring = loadstring or load

local auto
auto = setmetatable({}, {
    __index = function() return auto end,
    __newindex = function() end,
    __call = function() return auto end,
    __concat = function() return "" end,
    __add = function() return 0 end, __sub = function() return 0 end,
    __mul = function() return 0 end, __div = function() return 0 end,
    __unm = function() return 0 end, __lt = function() return false end,
    __le = function() return false end, __len = function() return 0 end,
})

local function Load(forever)
    local env = {}
    for _, k in ipairs({ "string", "table", "math", "pairs", "ipairs", "type", "tostring", "tonumber",
        "select", "next", "pcall", "xpcall", "error", "assert", "setmetatable", "getmetatable", "rawget",
        "rawset", "rawequal", "unpack", "print", "coroutine", "os", "debug" }) do
        env[k] = _G[k]
    end
    env.unpack = env.unpack or table.unpack
    env.format = string.format
    env.issecretvalue = function() return false end
    env._G = env
    setmetatable(env, { __index = function() return auto end })

    local recipes = {
        -- Lodestone (grey, 3) and Smelt Copper (medium, 1) learned; the unlearned one saves difficulty 0.
        ["A"] = { [186] = { recipes = { { name = "Lodestone", learned = true, difficulty = 3, maxTrivialLevel = 20 },
            { name = "Smelt Copper", learned = true, difficulty = 1, maxTrivialLevel = 70 },
            { name = "Smelt Tin", learned = false, difficulty = 0 } }, known = 2 } },
    }
    local WN = setmetatable({
        db = { profile = {} },
        GetProfessionRecipes = function(_, key, sl)
            local e = recipes[key] and recipes[key][sl]
            if e and #e.recipes > 0 then return e end
            return nil
        end,
    }, { __index = function() return auto end })
    env.WarbandNexus = WN
    local ns = setmetatable({
        WarbandNexus = WN,
        Constants = { IS_FOREVER_BUILD = forever, EVENTS = setmetatable({}, { __index = function() return "WN_X" end }) },
        UI_GetCharKey = function(char) return char._key end,
        ProfessionsUI = {},
        ColumnOrder = false, -- default toggleable order (the merge helper is not under test)
        UI_GetTextRoleHex = function() return "|cffaaaaaa" end,
        L = {}, -- fallback (English) strings
    }, { __index = function() return auto end })

    local rel = "Modules/UI/ProfessionsUI.lua"
    local fh = assert(io.open(ROOT .. "/" .. rel, "rb"), "missing " .. rel)
    local src = fh:read("*a"):gsub("^\239\187\191", "")
    fh:close()
    local chunk = assert(loadstring(src, "@" .. rel))
    setfenv(chunk, env)
    local ok, err = pcall(chunk, "WarbandNexus", ns)
    assert(ok, "load failed: " .. tostring(err))

    -- PUI is file-local: find it as an upvalue of an exported ns.ProfessionsUI closure.
    for _, fn in pairs(rawget(ns, "ProfessionsUI") or {}) do
        if type(fn) == "function" then
            for i = 1, 200 do
                local name, val = debug.getupvalue(fn, i)
                if not name then break end
                if name == "PUI" and type(val) == "table" then return val, WN end
            end
        end
    end
    error("PUI not reachable from ns.ProfessionsUI")
end

local char = {
    _key = "A",
    professions = {
        [1] = { name = "Mining", skillLine = 186, skill = 28, maxSkill = 75 },
        fishing = { name = "Fishing", skill = 1, maxSkill = 75, icon = 136245 },
        cooking = { name = "Cooking", skill = 2, maxSkill = 75, icon = 133971 },
        firstAid = { name = "First Aid", skill = 19, maxSkill = 75, icon = 135966 },
    },
    professionExpansions = {
        Mining = {
            { skillLineID = 2916, name = "Midnight Mining", skillLevel = 0, maxSkillLevel = 0 },
            { skillLineID = 2946, name = "Mining", skillLevel = 28, maxSkillLevel = 75 },
        },
    },
}

-- Forever
local PUI = Load(true)
assert_eq(PUI.IS_FOREVER, true, "forever: flag on")
assert_eq(PUI.GetSkillLineIDForFilter(char, "Mining"), 2946, "forever: own child line, not Midnight 2916")
local cur, max = PUI.GetCurrentExpansionSkill(char, "Mining")
assert_eq(cur, 28, "forever: skill 28")
assert_eq(max, 75, "forever: cap 75")
local known, total = PUI.GetForeverRecipeCounts("A", char.professions[1])
assert_eq(known, 2, "forever: known recipes")
assert_eq(total, 3, "forever: total recipes")
local nk, nt = PUI.GetForeverRecipeCounts("A", { skillLine = 185 })
assert_eq(nt, nil, "forever: unscanned profession has no recipe counts")
assert_eq(PUI.GetForeverSkillUpCount("A", char.professions[1]), 1, "forever: one learned recipe still gives skill")
assert_eq(PUI.GetForeverSkillUpCount("A", { skillLine = 185 }), nil, "forever: unscanned profession has no skill-up count")
local secText = {}
for _, key in ipairs({ "cooking", "firstAid", "fishing" }) do
    local cur, cap = PUI.GetForeverSecondarySkill(char, key)
    secText[#secText + 1] = key .. "=" .. tostring(cur) .. "/" .. tostring(cap)
end
assert_eq(table.concat(secText, ","), "cooking=2/75,firstAid=19/75,fishing=1/75", "forever: each secondary skill read")
assert_eq((PUI.GetForeverSecondarySkill({ professions = { [1] = char.professions[1] } }, "cooking")), nil, "forever: unlearned secondary is nil")
assert_eq((PUI.GetForeverSecondarySkill(char, 1)), nil, "forever: primary slot is not a secondary column")
assert_eq(PUI.GetCharSortValue(char, "firstAid"), 19, "forever: secondary column sorts by skill")
local withUps = PUI.FormatForeverSkill(28, 75, 1)
assert_eq(withUps:sub(-5), "(1)|r", "forever: skill text ends with the skill-up count")
assert_eq(PUI.FormatForeverSkill(28, 75, nil):find("(", 1, true), nil, "forever: no suffix without a recipe scan")
local function indexOf(list, key)
    for i = 1, #list do if list[i] == key then return i end end
    return nil
end
assert_eq(PUI.IsColumnVisible("info"), false, "forever: info (?) column hidden")
local tip = PUI.BuildForeverProfessionTooltip("A", { name = "Mining", skillLine = 186, icon = 136248 }, 28, 75)
assert_eq(tip.title, "Mining", "forever tooltip: profession title")
assert_eq(tip.icon, 136248, "forever tooltip: profession icon, not the question mark")
local tipText = {}
for i = 1, #tip.lines do
    local ln = tip.lines[i]
    tipText[#tipText + 1] = ln.type or ((ln.left or "") .. "=" .. tostring(ln.right))
end
assert_eq(table.concat(tipText, "|"),
    "Skill=28 / 75|Recipes=2 / 3|Recipes that still give skill=1|divider|Smelt Copper=grey at 70",
    "forever tooltip: skill, recipes, skill-up recipe with grey-at level")
local noScan = PUI.BuildForeverProfessionTooltip("A", { name = "Cooking", skillLine = 185 }, 2, 75)
assert_eq(noScan.lines[#noScan.lines].wrap, true, "forever tooltip: unscanned profession ends with the open-once hint")
for _, key in ipairs({ "cooking", "firstAid", "fishing" }) do
    assert_eq(PUI.IsColumnVisible(key), true, "forever: " .. key .. " column shown")
end
assert_eq(PUI.IsColumnVisible("skill"), true, "forever: skill column shown")
assert_eq(PUI.IsColumnVisible("recipes"), true, "forever: recipes column shown")
for _, k in ipairs({ "conc", "recharge", "knowledge", "firstCraft", "uniques", "treatise", "weeklyQuest",
    "treasure", "gathering", "catchUp", "moxie", "equipment", "cooldowns" }) do
    assert_eq(PUI.IsColumnVisible(k), false, "forever: " .. k .. " column hidden")
end
assert_eq(PUI.IsColumnVisible("name"), true, "forever: identity columns untouched")
local picker = PUI.GetToggleableColumnsInPickerOrder({})
local pickerKeys = {}
for i = 1, #picker do pickerKeys[#pickerKeys + 1] = picker[i].key end
table.sort(pickerKeys)
assert_eq(table.concat(pickerKeys, ","), "cooking,firstAid,fishing,recipes,skill", "forever: picker offers only the Forever columns")

-- Retail keeps the Midnight line and every column
local RPUI = Load(false)
assert_eq(RPUI.GetSkillLineIDForFilter(char, "Mining"), 2916, "retail: Midnight line preferred")
assert_eq(RPUI.IsColumnVisible("conc"), true, "retail: conc column shown")
assert_eq(RPUI.IsColumnVisible("info"), true, "retail: info (?) column kept")
for _, key in ipairs({ "cooking", "firstAid", "fishing" }) do
    assert_eq(RPUI.IsColumnVisible(key), false, "retail: " .. key .. " column hidden")
end
local rPicker = RPUI.GetToggleableColumnsInPickerOrder({})
local rHasForeverOnly = false
for i = 1, #rPicker do
    if rPicker[i].key == "cooking" or rPicker[i].key == "firstAid" or rPicker[i].key == "fishing" then rHasForeverOnly = true end
end
assert_eq(rHasForeverOnly, false, "retail: picker never offers Forever-only columns")

print(string.format("\ntest_forever_professions_tab: %d passed, %d failed", passed, failed))
if failed > 0 then os.exit(1) end
