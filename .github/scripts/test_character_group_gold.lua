#!/usr/bin/env lua
--[[
    Per-section gold management: resolution order and cleanup.

    Gold settings can live in three places. GetEffectiveGoldSettings must pick, in order:
      1. the per-character override (db.char.goldManagement with perCharacter = true)
      2. the custom section the character is assigned to (profile.characterGroupGoldManagement)
      3. the shared profile settings (profile.goldManagement)
    Removing a section, or clearing its settings, must drop its members back to the profile.

    Loads the shipped Modules/CharacterService.lua and Modules/GoldManagementService.lua under
    wow_stub.lua.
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

local GUID_A, GUID_B = "Player-3674-0000000A", "Player-3674-0000000B"
UnitGUID = function(unit) if unit == "player" then return GUID_A end end
UnitName = function() return "Alpha" end
GetNormalizedRealmName = function() return "Kazzak" end

local ns = {}
local messages = {}
local WarbandNexus = {
    db = { global = { characters = {} }, profile = {}, char = {} },
    SendMessage = function(_, msg, payload) messages[#messages + 1] = { msg = msg, payload = payload } end,
    RegisterMessage = function() end,
    RegisterEvent = function() end,
    Print = function() end,
}
ns.WarbandNexus = WarbandNexus
ns.DebugPrint = function() end
ns.DebugVerbosePrint = function() end
ns.IsDebugModeEnabled = function() return false end
ns.Profiler = { enabled = false, CAT = {}, Start = function() end, Stop = function() end, SliceLabel = function() return "" end }
ns.Utilities = {
    GetCharacterKey = function(_, name, realm) return (name or "Alpha") .. "-" .. (realm or "Kazzak") end,
    GetCharacterStorageKey = function() return GUID_A end,
    GetCanonicalCharacterKey = function(_, k)
        if k == "Alpha-Kazzak" then return GUID_A end
        return k
    end,
    SafeGuid = function(_, unit) if unit == "player" then return GUID_A end end,
    SplitCharacterKey = function(_, k)
        local n, r = tostring(k or ""):match("^([^-]+)%-(.+)$")
        return n, r
    end,
    InvalidateCharacterKeyIndex = function() end,
    IsModuleEnabled = function() return true end,
}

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

LoadFile("Locales/enUS.lua")
ns.L = ns.LOCALES and ns.LOCALES.enUS
LoadFile("Modules/Constants.lua")
LoadFile("Modules/CharacterService.lua")
LoadFile("Modules/GoldManagementService.lua")
local CS = ns.CharacterService
local GOLD_CHANGED = ns.Constants.EVENTS.GOLD_MANAGEMENT_CHANGED

WarbandNexus.db.global.characters = {
    [GUID_A] = { name = "Alpha", realm = "Kazzak", guid = GUID_A, isTracked = true },
    [GUID_B] = { name = "Bravo", realm = "Kazzak", guid = GUID_B, isTracked = true },
}
local profile = WarbandNexus.db.profile
profile.goldManagement = { enabled = true, mode = "both", targetAmount = 1000000 }

local function goldMessages()
    local n = 0
    for i = 1, #messages do
        if messages[i].msg == GOLD_CHANGED then n = n + 1 end
    end
    return n
end

local function effective()
    return WarbandNexus:GetEffectiveGoldSettings()
end

print("Phase 1: with no section settings the profile applies")
local settings, source = effective()
assert_eq(source, "profile", "no section -> profile")
assert_eq(settings, profile.goldManagement, "profile table returned")

local gid = CS:AddCustomCharacterSection(WarbandNexus, "Bank alts")
assert_eq(type(gid), "string", "section created")
assert_eq(CS:SetCharacterCustomSection(WarbandNexus, GUID_A, gid), true, "current character assigned to the section")
settings, source = effective()
assert_eq(source, "profile", "section without gold settings still -> profile")

print("Phase 2: section settings apply to its members")
messages = {}
assert_eq(CS:SetCustomSectionGoldSettings(WarbandNexus, gid,
    { enabled = true, mode = "deposit", targetAmount = 50000 }), true, "section settings written")
assert_eq(goldMessages(), 1, "write emits WN_GOLD_MANAGEMENT_CHANGED once")
local groupId
settings, source, groupId = effective()
assert_eq(source, "group", "member -> group")
assert_eq(groupId, gid, "group id reported")
assert_eq(settings and settings.mode, "deposit", "group mode used")
assert_eq(settings and settings.targetAmount, 50000, "group target used")

local other = CS:GetCustomSectionGoldSettingsForChar(WarbandNexus, GUID_B)
assert_eq(other, nil, "a character outside the section gets nothing from it")
CS:SetCharacterCustomSection(WarbandNexus, GUID_B, gid)
other = CS:GetCustomSectionGoldSettingsForChar(WarbandNexus, GUID_B)
assert_eq(other and other.targetAmount, 50000, "moving an alt into the section gives it the section target")

print("Phase 3: writes are sanitised and checked")
CS:SetCustomSectionGoldSettings(WarbandNexus, gid, { enabled = 1, mode = "bogus", targetAmount = -5 })
settings = CS:GetCustomSectionGoldSettings(WarbandNexus, gid)
assert_eq(settings.mode, "both", "unknown mode falls back to both")
assert_eq(settings.targetAmount, 0, "negative target clamps to 0")
assert_eq(settings.enabled, false, "enabled is stored as a boolean")
assert_eq(CS:SetCustomSectionGoldSettings(WarbandNexus, "cgh-missing", { enabled = true }), false,
    "unknown section is refused")
assert_eq(profile.characterGroupGoldManagement["cgh-missing"], nil, "nothing written for an unknown section")
CS:SetCustomSectionGoldSettings(WarbandNexus, gid, { enabled = true, mode = "deposit", targetAmount = 50000 })

print("Phase 4: a per-character override beats the section")
WarbandNexus.db.char.goldManagement = { perCharacter = true, enabled = true, mode = "withdraw", targetAmount = 1 }
settings, source = effective()
assert_eq(source, "character", "override -> character")
assert_eq(settings.mode, "withdraw", "override settings used")
WarbandNexus.db.char.goldManagement.perCharacter = false
settings, source = effective()
assert_eq(source, "group", "inactive override -> back to group")

print("Phase 5: clearing the section settings falls back to the profile")
messages = {}
assert_eq(CS:SetCustomSectionGoldSettings(WarbandNexus, gid, nil), true, "section settings cleared")
assert_eq(goldMessages(), 1, "clear emits WN_GOLD_MANAGEMENT_CHANGED")
settings, source = effective()
assert_eq(source, "profile", "cleared section -> profile")

print("Phase 6: removing a section prunes its settings")
CS:SetCustomSectionGoldSettings(WarbandNexus, gid, { enabled = true, mode = "both", targetAmount = 7 })
messages = {}
assert_eq(CS:RemoveCustomCharacterSection(WarbandNexus, gid), true, "section removed")
assert_eq(profile.characterGroupGoldManagement[gid], nil, "section gold settings pruned")
assert_eq(goldMessages(), 1, "removal of a section with gold settings emits WN_GOLD_MANAGEMENT_CHANGED")
settings, source = effective()
assert_eq(source, "profile", "former member -> profile")

local gid2 = CS:AddCustomCharacterSection(WarbandNexus, "Mains")
messages = {}
CS:RemoveCustomCharacterSection(WarbandNexus, gid2)
assert_eq(goldMessages(), 0, "removing a section without gold settings emits nothing extra")

print("Phase 7: the profile sweep drops settings of sections that no longer exist")
profile.characterGroupGoldManagement["cgh-orphan"] = { enabled = true, mode = "both", targetAmount = 1 }
CS:EnsureCustomCharacterSectionsProfile(profile)
assert_eq(profile.characterGroupGoldManagement["cgh-orphan"], nil, "orphaned section settings swept")

print("Phase 8: moving the logged-in character re-resolves its gold settings")
-- PerformGoldManagement only re-runs on WN_GOLD_MANAGEMENT_CHANGED while the bank is open, so a
-- section move of the current character has to emit it; other characters' moves stay silent.
local gid3 = CS:AddCustomCharacterSection(WarbandNexus, "Alts")
messages = {}
CS:SetCharacterCustomSection(WarbandNexus, GUID_A, gid3)
assert_eq(goldMessages(), 1, "current character into a section -> gold change")
messages = {}
CS:SetCharacterCustomSection(WarbandNexus, GUID_A, gid3)
assert_eq(goldMessages(), 0, "re-assigning the same section -> nothing")
CS:SetCharacterCustomSection(WarbandNexus, GUID_B, gid3)
assert_eq(goldMessages(), 0, "another character's move -> nothing")
CS:SetCharacterCustomSection(WarbandNexus, GUID_A, nil)
assert_eq(goldMessages(), 1, "current character out of its section -> gold change")
CS:SetCharacterCustomSection(WarbandNexus, GUID_A, gid3)
messages = {}
CS:ToggleFavoriteCharacter(WarbandNexus, GUID_A)
assert_eq(CS:GetCharacterCustomSectionId(WarbandNexus, GUID_A), nil, "favoriting moved the character out of the section")
assert_eq(goldMessages(), 1, "favoriting the current character out of a section -> gold change")
messages = {}
CS:ToggleFavoriteCharacter(WarbandNexus, GUID_A)
assert_eq(goldMessages(), 0, "un-favoriting (no section involved) -> nothing")

print("Phase 4: a section stored under the Name-Realm alias still applies (2026-12-14)")
-- A 10k section target and a 1k profile target: an assignment keyed by the character's
-- Name-Realm alias (while the live lookup uses the GUID) fell back to the profile, so the bank
-- visit moved the character to the profile amount instead of its section's.
CS:SetCharacterCustomSection(WarbandNexus, GUID_A, nil)
local gid4 = CS:AddCustomCharacterSection(WarbandNexus, "Mains")
CS:SetCustomSectionGoldSettings(WarbandNexus, gid4, { enabled = true, mode = "both", targetAmount = 100000000 })
profile.characterGroupAssignments["Alpha-Kazzak"] = gid4
settings, source, groupId = effective()
assert_eq(source, "group", "Name-Realm-keyed assignment -> group, not profile")
assert_eq(groupId, gid4, "the Name-Realm-keyed section is the one reported")
assert_eq(settings and settings.targetAmount, 100000000, "section target used")
profile.characterGroupAssignments["Alpha-Kazzak"] = nil

for i = 1, #(stub.errors or {}) do print("  error: " .. tostring(stub.errors[i])) end

print(string.format("\ntest_character_group_gold: %d passed, %d failed", passed, failed))
if failed > 0 then os.exit(1) end
