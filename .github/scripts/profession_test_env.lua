--[[
    Shared set-up of the profession behaviour tests: loads the shipped Midnight data, the
    ProfessionService files and the migrations under wow_stub.lua. Files that an older checkout
    (WN_ROOT) does not have are skipped, so the same test can be run against old code.
]]
local M = { passed = 0, failed = 0 }

local ROOT = os.getenv("WN_ROOT") or "."
M.stub = dofile(".github/scripts/wow_stub.lua")
M.KEY = "Player-01"
M.WEEK = 7 * 86400
M.RESET = 1791950400 -- 2026-10-14 04:00:00 UTC
M.now = M.RESET + 2 * 86400

function M.eq(actual, expected, msg)
    if actual == expected then
        M.passed = M.passed + 1
        print("  ok   " .. msg)
    else
        M.failed = M.failed + 1
        print(string.format("  FAIL %s: expected %s, got %s", msg, tostring(expected), tostring(actual)))
    end
end

--- "current/total", or "unknown".
function M.pair(entry)
    if type(entry) ~= "table" then return "unknown" end
    return tostring(entry.current) .. "/" .. tostring(entry.total)
end

--- One phase; an error in it is one failure, the others still run.
function M.phase(name, fn)
    print(name)
    local ok, err = pcall(fn)
    if not ok then M.eq(tostring(err), "no error", "phase runs") end
end

function M.finish(name)
    print(string.format("\nTotal Checks: %d | Failures: %d", M.passed + M.failed, M.failed))
    if M.failed > 0 then error(name .. " failed with " .. M.failed .. " failure(s).") end
    print(name .. ": ALL TESTS PASSED.")
end

local realTime = os.time
time = function(t) return t and realTime(t) or math.floor(M.now) end
GetServerTime = function() return math.floor(M.now) end
C_DateAndTime = { GetSecondsUntilWeeklyReset = function() return M.WEEK - (M.now - M.RESET) % M.WEEK end }
C_Item = C_Item or {}

--- A fresh session (module state of its own) over `characters`.
function M.session(characters)
    local addon = {
        db = { profile = { modulesEnabled = { professions = true } }, global = { characters = characters }, char = {} },
        RegisterMessage = function() end, RegisterEvent = function() end, SendMessage = function() end,
        Print = function() end, Debug = function() end, HookScript = function() end,
    }
    local ns = {
        WarbandNexus = addon,
        CharDisplayName = function(c, fallback) return c and c.name or fallback end,
        DebugPrint = function() end, DebugVerbosePrint = function() end, IsDebugModeEnabled = function() return false end,
        IsForeignTradeSkillWindow = function() return false end,
        Utilities = {
            GetCharacterStorageKey = function() return M.KEY end,
            GetCharacterKey = function() return M.KEY end,
            IsModuleEnabled = function() return true end,
        },
        CharacterService = {
            IsCharacterTracked = function() return true end,
            ResolveCharactersTableKey = function() return M.KEY end,
        },
    }
    local function Load(rel)
        local fh = io.open(ROOT .. "/" .. rel, "rb")
        if not fh then return end
        local src = fh:read("*a"):gsub("^\239\187\191", "")
        fh:close()
        assert(loadstring(src, "@" .. rel))("WarbandNexus", ns)
    end
    Load("Locales/enUS.lua")
    ns.L = ns.LOCALES and ns.LOCALES.enUS
    Load("Modules/Constants.lua")
    Load("Modules/MigrationService.lua")
    Load("Modules/MigrationService_Professions.lua")
    Load("Modules/Data/ProfessionFirstCraftData.lua")
    Load("Modules/ProfessionService.lua")
    for _, part in ipairs({ "Readings", "Cooldowns", "Orders", "WeeklyKnowledge", "Login", "Queries" }) do
        Load("Modules/ProfessionService_" .. part .. ".lua")
    end
    ns.IsForeignTradeSkillWindow = function() return false end
    ns.ProfessionServiceShared.IsForeignTradeSkillWindow = ns.IsForeignTradeSkillWindow
    return addon, ns
end

--- The open window of `skillLineID` with `recipes` ([recipeID] = info).
function M.window(skillLineID, recipes, cooldowns)
    local ids = {}
    for id in pairs(recipes) do ids[#ids + 1] = id end
    table.sort(ids)
    C_TradeSkillUI = {
        IsTradeSkillReady = function() return true end,
        GetProfessionChildSkillLineID = function() return skillLineID end,
        GetAllRecipeIDs = function() return ids end,
        GetRecipeInfo = function(id)
            local info = recipes[id]
            if info == "unreadable" then return nil end
            info.recipeID, info.name = id, info.name or ("Recipe " .. id)
            return info
        end,
        IsRecipeInSkillLine = function(id, line)
            local info = recipes[id]
            return (type(info) == "table" and info.line or skillLineID) == line
        end,
        GetRecipeCooldown = function(id)
            local cd = cooldowns and cooldowns[id]
            if not cd then return nil, false, 0, 0 end
            return cd.seconds, cd.isDay or false, cd.charges or 0, cd.maxCharges or 0
        end,
        GetProfessionInfoBySkillLineID = function()
            return { professionName = "Midnight Test", parentProfessionName = "Test", skillLevel = 1, maxSkillLevel = 100 }
        end,
        GetBaseProfessionInfo = function() return { professionName = "Test" } end,
    }
end

--- Runs the recipe scan the way the window does: open, then the debounced collectors.
function M.scan(addon)
    addon:OnTradeSkillShow()
    M.stub.Advance(2)
end

M.quests = {}
C_QuestLog = {
    IsQuestFlaggedCompleted = function(id)
        local v = M.quests[id]
        if v == "unreadable" then error("not ready") end
        return v == true
    end,
    IsComplete = function(id) return M.readyToTurnIn == id end,
    ReadyForTurnIn = function(id) return M.readyToTurnIn == id end,
}

return M
