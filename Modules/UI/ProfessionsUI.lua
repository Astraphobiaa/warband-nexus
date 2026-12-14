--[[
    Warband Nexus - Professions Tab

    Layout: Single row per character, two profession lines stacked vertically.
    Character ordering mirrors CharactersUI (favorites, regular, untracked).
    Collapsible section headers for Favorites / Characters / Untracked.

    Column header row in scroll content (PvE parity) sits directly above sections:
        LEFT-aligned:  CHARACTER (text header)
        Icon + compact label (PvE parity): PROFESSION and all profession data columns
    Identity (name/realm) is vertically centered in the row; profession lines sit in
    symmetric upper/lower bands (ROW_HEIGHT/4 from midline). Uniform COL_SPACING (8px)
    between all columns. Vertical rules only in the profession data grid (not identity columns).

    Column grid (character row + per profession line):
        [FavIcon] [ClassIcon] [Name/Realm] [Open]  [ProfIcon] [ProfName] [Skill] [===ConcBar===] [Recharge] [Knowledge] â€¦
    Open is one control per profession line (slots 1 and 2); disabled when that slot is empty or character is not logged in.

    Default column visibility matches prior behavior (Columns toggles persist in SavedVariables).
    Skill column has a hover tooltip showing all expansion skill breakdowns.
    Icon sizes (favIcon, classIcon) match CharactersUI (33px column, visual 65%).
    All data uses "body" font (12px); frozen column headers use subtitle for readability.
    Consistent 8px spacing between all data columns; subtle vertical rules in each gap (header + rows).

    WN_FACTORY: Columns dropdown is the shared TK.ColumnPicker (SharedWidgets_TableKit.lua, same shell
    as PvE); this file only supplies the row adapter. Pooled profession rows via FramePoolFactory.
]]

local ADDON_NAME, ns = ...
-- Pixel-perfect frames (SharedWidgets_Pixel: SetPoint/SetSize snap to whole physical pixels).
local CreateFrame = function(...) return (ns.UI_CreateFrame or _G.CreateFrame)(...) end
local E = ns.Constants.EVENTS

--- Incremental professions tab paint (WN-PERF heavy tab first paint; Collections RunChunked parity).
ns.ProfessionsUI = ns.ProfessionsUI or {}
local ProfUI = ns.ProfessionsUI
ProfUI.CHUNK_SIZE = 3
ProfUI.CHUNK_MIN_CHARS = 0

local PUI = {} -- file-internal helper table (WN-CODE-lua-local-limit: keep top-level locals < 120)

local Utilities = ns.Utilities
local function SafeLower(s)
    return Utilities and Utilities.SafeLower and Utilities:SafeLower(s) or ""
end
function PUI.CompareCharNameLower(a, b)
    return SafeLower(a.name) < SafeLower(b.name)
end
local issecretvalue = issecretvalue

-- Unique AceEvent handler identity for ProfessionsUI
local ProfessionsUIEvents = {}
local WarbandNexus = ns.WarbandNexus
--- Live markup role table (`SharedWidgets_Theme.lua`). Mutated in place on theme change,
--- so this reference stays current -- never copy a role out of it into another local.
local HEX = ns.UI_HEX
local FontManager = ns.FontManager
local DebugPrint = ns.DebugPrint
local IsDebugModeEnabled = ns.IsDebugModeEnabled

-- Tooltip API
local ShowTooltip = ns.UI_ShowTooltip
local HideTooltip = ns.UI_HideTooltip

-- Shared UI
local COLORS = ns.UI_COLORS  -- initialized by SharedWidgets at parse time, always available
local CreateCard = ns.UI_CreateCard
local ApplyVisuals = ns.UI_ApplyVisuals
local HideEmptyStateCard = ns.UI_HideEmptyStateCard
local CreateIcon = ns.UI_CreateIcon
local FormatNumber = ns.UI_FormatNumber
local GetAccentHexColor = ns.UI_GetAccentHexColor
function PUI.ChromeBackdrop()
    return (ns.UI_GetControlChromeBackdrop and ns.UI_GetControlChromeBackdrop())
        or COLORS.bgCard or COLORS.bgLight or COLORS.bg
end
function PUI.ChromeBorder(alpha)
    alpha = alpha or 0.6
    return { COLORS.accent[1], COLORS.accent[2], COLORS.accent[3], alpha }
end
function PUI.MenuShellBackdrop()
    local row = COLORS.surfaceRowOdd or COLORS.bg
    return { row[1], row[2], row[3], row[4] or 0.98 }
end
function PUI.MenuShellBorder()
    local br = COLORS.accent
    return { br[1] * 0.6, br[2] * 0.6, br[3] * 0.6, 0.8 }
end
--- Skip custom ApplyVisuals on Blizzard template widgets (classic UIPanelButtonTemplate, etc.).
function PUI.ApplyProfChrome(frame, bg, border)
    if not frame or not ApplyVisuals then return end
    if ns.UI_CanApplyCustomChrome and not ns.UI_CanApplyCustomChrome(frame) then return end
    ApplyVisuals(frame, bg, border)
end
local PROFESSION_PANEL_BTN_H = 22
function PUI.ProfUseBlizzardChrome()
    return ns.UI_ShouldUseBlizzardChrome and ns.UI_ShouldUseBlizzardChrome()
end
function PUI.SetProfessionPanelButtonLabel(btn, text)
    if not btn then return end
    if btn._wnBlizzardButton then
        if btn.SetText then btn:SetText(text or "") end
    elseif btn.label then
        btn.label:SetText(text or "")
    end
end
--- Full `|cffrrggbb` prefix from theme text roles (do not prepend another `|cff`).
function PUI.TextRoleMarkup(role)
    return (ns.UI_GetTextRoleHex and ns.UI_GetTextRoleHex(role)) or (ns.UI_GetBrightHex and ns.UI_GetBrightHex()) or HEX.bright
end
function PUI.ProgressRgb(kind)
    if kind == "complete" then
        if ns.UI_IsLightMode and ns.UI_IsLightMode() then
            return 0.22, 0.55, 0.32
        end
        return 0.3, 0.9, 0.3
    end
    if kind == "partial" then
        local g = COLORS.gold
        return g[1], g[2], g[3]
    end
    local c = COLORS.textBright
    return c[1], c[2], c[3]
end
function PUI.MutedIconVertex()
    if ns.UI_GetNavTabIconMutedVertex then
        return ns.UI_GetNavTabIconMutedVertex()
    end
    return 0.58, 0.62, 0.72, 1
end
local CreateCollapsibleHeader = ns.UI_CreateCollapsibleHeader
local BuildCollapsibleSectionOpts = ns.UI_BuildCollapsibleSectionOpts
local SyncGridColumnDividers = ns.UI_SyncGridColumnDividers

-- Pooling
local AcquireProfessionRow = ns.UI_AcquireProfessionRow
local ReleaseProfessionRow = ns.UI_ReleaseProfessionRow
local ReleaseAllPooledChildren = ns.UI_ReleaseAllPooledChildren

-- Performance
local format = string.format
local min = math.min
local max = math.max
local tinsert = table.insert
local wipe = table.wipe

-- Session caches: survive across DrawProfessionsTab / PopulateContent so repeated UI gestures
-- (column sort, Columns toggle, expand/collapse) do not re-hit C_TradeSkillUI or rebuild recipe maps.
-- Invalidated on profession/recipe/equipment data messages (see bottom-of-file RegisterMessage hooks).
local profSessionIconBySkillLine = {}
local profSessionRecipeMapByCharKey = {}
-- Per-draw: equipment name fallback scan (pairs(eqByProf)) â€” at most once per char+prof per redraw.
local profEquipResolveCache = nil
local EQUIP_CACHE_MISS = {}

-- Layout
function PUI.GetLayout() return ns.UI_LAYOUT or {} end
local SIDE_MARGIN = PUI.GetLayout().SIDE_MARGIN or 10

local GetCharKey = ns.UI_GetCharKey

-- LAYOUT CONSTANTS

-- Canonical expansion ordering, newest-first, for sorting the filter dropdown
local EXPANSION_ORDER = {
    "Midnight", "Khaz Algar", "Dragon Isles", "Shadowlands",
    "Battle for Azeroth", "Legion", "Warlords of Draenor",
    "Mists of Pandaria", "Cataclysm", "Wrath of the Lich King",
    "The Burning Crusade", "Classic",
}

-- Extracts the base expansion key from an expansion-qualified name.
-- e.g. "Midnight Tailoring" â†’ "Midnight", "Khaz Algar Alchemy" â†’ "Khaz Algar"
function PUI.ExtractExpansionKey(expName)
    if issecretvalue and issecretvalue(expName) then return nil end
    if not expName or expName == "" then return nil end
    for ei = 1, #EXPANSION_ORDER do
        local known = EXPANSION_ORDER[ei]
        if expName:find(known, 1, true) == 1 then return known end
    end
    return expName:match("^(.+)%s+%u%a+$") or expName
end

-- Builds expansion filter options dynamically from all characters' discovered expansion data.
-- Always "All" first, then discovered expansions sorted newestâ†’oldest.
-- Falls back to "Midnight" when no expansion data has been collected yet.
function PUI.BuildDynamicExpansionOptions()
    local seen = {}
    local keys = {}
    local db = WarbandNexus and WarbandNexus.db
    if db and db.global and db.global.characters then
        for _, charData in pairs(db.global.characters) do
            if charData.professionExpansions then
                for _, expList in pairs(charData.professionExpansions) do
                    if type(expList) == "table" then
                        for exi = 1, #expList do
                            local exp = expList[exi]
                            local key = exp.name and PUI.ExtractExpansionKey(exp.name)
                            if key and not seen[key] then
                                seen[key] = true
                                keys[#keys + 1] = key
                            end
                        end
                    end
                end
            end
        end
    end
    table.sort(keys, function(a, b)
        local pa, pb = 99, 99
        for ei = 1, #EXPANSION_ORDER do
            local name = EXPANSION_ORDER[ei]
            if a == name then pa = ei end
            if b == name then pb = ei end
        end
        return pa < pb
    end)
    if not seen["Midnight"] then
        keys[#keys + 1] = "Midnight"
    end
    local options = {{key = "All", label = (ns.L and ns.L["PROF_FILTER_ALL"]) or "All"}}
    for ki = 1, #keys do
        local key = keys[ki]
        options[#options + 1] = {key = key, label = key}
    end
    return options
end

local ROW_HEIGHT = 52
local COL_SPACING = 8                -- Uniform gap after every column (WN-UI-layout single rhythm)
local OPEN_PROF_GAP = COL_SPACING  -- Same rhythm as other columns (no extra gap after Open)
local DATA_FONT = "body"             -- 12px - used for ALL data text

-- Column header row in scrollChild (PvE parity): 48px icons/labels + 2px before first section.
local COLUMN_HEADER_HEIGHT = 48
local COLUMN_HEADER_PAD = 2
local PROF_COL_ICON_SIZE = 22

-- Two profession bands per row: centers at +/- ROW_HEIGHT/4 from row midline (symmetric halves).
local PROF_LINE_CENTER_Y = ROW_HEIGHT / 4
local LINE1_Y = PROF_LINE_CENTER_Y
local LINE2_Y = -PROF_LINE_CENTER_Y
local PROF_BAND_HEIGHT = ROW_HEIGHT / 2

-- COLUMN DEFINITIONS
-- Each column: width, spacing (gap after this column), align for data
-- Order matters for offset calculation.

local COLUMNS = {
    favIcon     = { width = 33,  spacing = COL_SPACING },
    classIcon   = { width = 33,  spacing = COL_SPACING },
    name        = { width = 100, spacing = COL_SPACING },
    open        = { width = 46,  spacing = OPEN_PROF_GAP },
    profIcon    = { width = 20,  spacing = COL_SPACING },
    profName    = { width = 100, spacing = COL_SPACING },
    equipment   = { width = 88,  spacing = COL_SPACING },
    skill       = { width = 70,  spacing = COL_SPACING },
    conc        = { width = 120, spacing = COL_SPACING },
    recharge    = { width = 65,  spacing = COL_SPACING },
    knowledge   = { width = 82,  spacing = COL_SPACING },
    recipes     = { width = 68,  spacing = COL_SPACING },
    firstCraft  = { width = 68,  spacing = COL_SPACING },
    uniques     = { width = 68,  spacing = COL_SPACING },
    treatise    = { width = 68,  spacing = COL_SPACING },
    weeklyQuest = { width = 68,  spacing = COL_SPACING },
    treasure    = { width = 68,  spacing = COL_SPACING },
    gathering   = { width = 68,  spacing = COL_SPACING },
    catchUp     = { width = 68,  spacing = COL_SPACING },
    moxie       = { width = 56,  spacing = COL_SPACING },
    cooldowns   = { width = 68,  spacing = COL_SPACING },
    cooking     = { width = 96,  spacing = COL_SPACING },
    firstAid    = { width = 96,  spacing = COL_SPACING },
    fishing     = { width = 96,  spacing = COL_SPACING },
    info        = { width = 30,  spacing = 0 },
}

local ColumnOrder = ns.ColumnOrder

local PROF_IDENTITY_PREFIX = { "favIcon", "classIcon", "name", "open", "profIcon", "profName" }
local PROF_IDENTITY_SUFFIX = { "info" }
local PROF_TOGGLEABLE_DEFAULT_ORDER = {
    "equipment", "skill", "conc", "recharge", "knowledge",
    "recipes", "firstCraft", "uniques", "treatise", "weeklyQuest", "treasure", "gathering", "catchUp", "moxie",
    "cooldowns", "cooking", "firstAid", "fishing",
}
local PROF_TOGGLEABLE_KEY_SET = {}
for _pki = 1, #PROF_TOGGLEABLE_DEFAULT_ORDER do
    PROF_TOGGLEABLE_KEY_SET[PROF_TOGGLEABLE_DEFAULT_ORDER[_pki]] = true
end

local STATIC_COLUMN_ORDER = {
    "favIcon", "classIcon", "name", "open",
    "profIcon", "profName", "equipment", "skill", "conc", "recharge", "knowledge",
    "recipes", "firstCraft", "uniques", "treatise", "weeklyQuest", "treasure", "gathering", "catchUp", "moxie",
    "cooldowns", "cooking", "firstAid", "fishing",
    "info",
}
local columnOrder = STATIC_COLUMN_ORDER

function PUI.EnsureProfessionColumnOrder(profile)
    if not profile or not ColumnOrder then return PROF_TOGGLEABLE_DEFAULT_ORDER end
    if type(profile.professionColumnOrder) ~= "table" then
        profile.professionColumnOrder = {}
    end
    local merged = ColumnOrder.MergeOrder(
        profile.professionColumnOrder,
        PROF_TOGGLEABLE_DEFAULT_ORDER,
        PROF_TOGGLEABLE_KEY_SET
    )
    for i = #profile.professionColumnOrder, 1, -1 do
        profile.professionColumnOrder[i] = nil
    end
    for i = 1, #merged do
        profile.professionColumnOrder[i] = merged[i]
    end
    return profile.professionColumnOrder
end

function PUI.SyncProfessionColumnOrder(profile)
    PUI.InvalidateProfessionColumnLayout()
    if not ColumnOrder then
        columnOrder = STATIC_COLUMN_ORDER
        return columnOrder
    end
    local middle = PUI.EnsureProfessionColumnOrder(profile)
    local full = {}
    for pi = 1, #PROF_IDENTITY_PREFIX do full[#full + 1] = PROF_IDENTITY_PREFIX[pi] end
    for mi = 1, #middle do full[#full + 1] = middle[mi] end
    for si = 1, #PROF_IDENTITY_SUFFIX do full[#full + 1] = PROF_IDENTITY_SUFFIX[si] end
    columnOrder = full
    return columnOrder
end

local LEFT_PAD = 4                   -- In-row inset; row already anchored with SIDE_MARGIN

-- Expansion filter: dynamically built from discovered expansion data across all characters.
-- Falls back to a static list if no character data is available yet.
local EXPANSION_FILTER_STATIC_FALLBACK = {
    { key = "All",          label = (ns.L and ns.L["PROF_FILTER_ALL"]) or "All" },
    { key = "Midnight",     label = (ns.L and ns.L["CONTENT_MIDNIGHT"]) or "Midnight" },
    { key = "Khaz Algar",   label = (ns.L and ns.L["CONTENT_KHAZ_ALGAR"]) or "Khaz Algar" },
    { key = "Dragon Isles", label = (ns.L and ns.L["CONTENT_DRAGON_ISLES"]) or "Dragon Isles" },
}

-- Known expansion ordering: newest first. Expansions not in this list go after these.
local EXPANSION_SORT_ORDER = {
    ["Midnight"]     = 1,
    ["Khaz Algar"]   = 2,
    ["Dragon Isles"] = 3,
}

-- Midnight profession skillLineID -> Artisan Moxie currency ID (DB2 / Wowhead).
local MIDNIGHT_MOXIE_CURRENCY = {
    [2906] = 3256,  -- Alchemy
    [2907] = 3257,  -- Blacksmithing
    [2909] = 3258,  -- Enchanting
    [2910] = 3259,  -- Engineering
    [2912] = 3260,  -- Herbalism
    [2913] = 3261,  -- Inscription
    [2914] = 3262,  -- Jewelcrafting
    [2915] = 3263,  -- Leatherworking
    [2916] = 3264,  -- Mining
    [2917] = 3265,  -- Skinning
    [2918] = 3266,  -- Tailoring
}

local MIDNIGHT_PARENT_TO_SKILLLINE = {
    [171] = 2906,  -- Alchemy
    [164] = 2907,  -- Blacksmithing
    [333] = 2909,  -- Enchanting
    [202] = 2910,  -- Engineering
    [182] = 2912,  -- Herbalism
    [773] = 2913,  -- Inscription
    [755] = 2914,  -- Jewelcrafting
    [165] = 2915,  -- Leatherworking
    [186] = 2916,  -- Mining
    [393] = 2917,  -- Skinning
    [197] = 2918,  -- Tailoring
}

function PUI.IsMidnightSkillLineID(skillLineID)
    return type(skillLineID) == "number" and MIDNIGHT_MOXIE_CURRENCY[skillLineID] ~= nil
end

-- Columns that users can toggle on/off via the Columns button.
-- Keys match COLUMNS table; display labels shown in the dropdown.
local TOGGLEABLE_COLUMNS = {
    { key = "skill",       label = (ns.L and ns.L["SKILL"]) or "Skill" },
    { key = "conc",        label = (ns.L and ns.L["CONCENTRATION"]) or "Concentration" },
    { key = "recharge",    label = (ns.L and ns.L["RECHARGE"]) or "Recharge" },
    { key = "knowledge",   label = (ns.L and ns.L["KNOWLEDGE"]) or "Knowledge" },
    { key = "recipes",     label = (ns.L and ns.L["RECIPES"]) or "Recipes" },
    { key = "firstCraft",  label = (ns.L and ns.L["FIRST_CRAFT"]) or "First Craft" },
    { key = "uniques",     label = (ns.L and ns.L["UNIQUES"]) or "Uniques" },
    { key = "treatise",    label = (ns.L and ns.L["TREATISE"]) or "Treatise" },
    { key = "weeklyQuest", label = (ns.L and ns.L["WEEKLY_QUEST_CAT"]) or "Weekly Quest" },
    { key = "treasure",    label = (ns.L and ns.L["SOURCE_TYPE_TREASURE"]) or "Treasure" },
    { key = "gathering",   label = (ns.L and ns.L["GATHERING"]) or "Gathering" },
    { key = "catchUp",     label = (ns.L and ns.L["CATCH_UP"]) or "Catch Up" },
    { key = "moxie",       label = (ns.L and ns.L["MOXIE"]) or "Moxie" },
    { key = "cooldowns",   label = (ns.L and ns.L["COOLDOWNS"]) or "Cooldowns" },
    { key = "equipment",   label = (ns.L and ns.L["EQUIPMENT"]) or "Equipment" },
    { key = "cooking",     label = (ns.L and ns.L["PROF_COL_COOKING"]) or "Cooking" },
    { key = "firstAid",    label = (ns.L and ns.L["PROF_COL_FIRST_AID"]) or "First Aid" },
    { key = "fishing",     label = (ns.L and ns.L["FISHING"]) or "Fishing" },
}

local COLUMN_DEFAULT_VISIBLE = {
    cooldowns = false,
}

-- WoW Forever runs this same tab on the classic skill ladder (2026-12-07): no concentration,
-- knowledge, weekly sources, first craft, moxie, cooldowns or profession equipment there
-- (docs/forever-api-reference.md). Only these toggleable columns have data; the rest never show.
local IS_FOREVER = ns.Constants and ns.Constants.IS_FOREVER_BUILD
local FOREVER_COLUMNS = { skill = true, recipes = true, cooking = true, firstAid = true, fishing = true }
-- Built from Forever's saved recipe list / secondary skills; retail never shows them.
local FOREVER_ONLY_COLUMNS = { cooking = true, firstAid = true, fishing = true }
PUI.IS_FOREVER = IS_FOREVER
PUI.FOREVER_COLUMNS = FOREVER_COLUMNS
PUI.FOREVER_ONLY_COLUMNS = FOREVER_ONLY_COLUMNS
if IS_FOREVER then
    -- Skill cells carry the "(n)" skill-up suffix (2026-12-07).
    COLUMNS.skill.width = 96
end

--- Forever: learned recipes that still give skill points (relativeDifficulty below 3 = not grey),
--- easiest-to-level first. Unlearned entries are skipped: they all save canSkillUp=true and
--- difficulty 0 (SV, 2026-12-07).
---@return table|nil list of saved recipe entries, nil when the recipe list was never scanned
function PUI.GetForeverSkillUpRecipes(charKey, prof)
    local skillLine = type(prof) == "table" and tonumber(prof.skillLine)
    if not charKey or not skillLine or not WarbandNexus.GetProfessionRecipes then return nil end
    local entry = WarbandNexus:GetProfessionRecipes(charKey, skillLine)
    if type(entry) ~= "table" or type(entry.recipes) ~= "table" or #entry.recipes == 0 then return nil end
    local list = {}
    for i = 1, #entry.recipes do
        local r = entry.recipes[i]
        -- Enum.TradeskillRelativeDifficulty: 0 optimal, 1 medium, 2 easy, 3 trivial.
        local diff = type(r) == "table" and tonumber(r.difficulty)
        if r and r.learned and diff and diff < 3 then list[#list + 1] = r end
    end
    table.sort(list, function(x, y)
        local dx, dy = tonumber(x.difficulty) or 0, tonumber(y.difficulty) or 0
        if dx ~= dy then return dx < dy end
        return tostring(x.name or "") < tostring(y.name or "")
    end)
    return list
end

---@return number|nil count, nil when the recipe list was never scanned
function PUI.GetForeverSkillUpCount(charKey, prof)
    -- Same filter as GetForeverSkillUpRecipes, counted in place: this runs per profession cell
    -- per row on every paint, where the list and its sort were thrown away.
    local skillLine = type(prof) == "table" and tonumber(prof.skillLine)
    if not charKey or not skillLine or not WarbandNexus.GetProfessionRecipes then return nil end
    local entry = WarbandNexus:GetProfessionRecipes(charKey, skillLine)
    if type(entry) ~= "table" or type(entry.recipes) ~= "table" or #entry.recipes == 0 then return nil end
    local count = 0
    for i = 1, #entry.recipes do
        local r = entry.recipes[i]
        local diff = type(r) == "table" and tonumber(r.difficulty)
        if r and r.learned and diff and diff < 3 then count = count + 1 end
    end
    return count
end

-- Blizzard trade skill colours per relative difficulty (optimal / medium / easy).
local FOREVER_DIFFICULTY_RGB = {
    [0] = { 1, 0.5, 0.25 },
    [1] = { 1, 1, 0 },
    [2] = { 0.25, 0.75, 0.25 },
}
local FOREVER_TOOLTIP_RECIPE_LIMIT = 8

--- Forever: tooltip for a profession (primary band or secondary skill): skill, recipes known,
--- skill-up count and the recipes that still level it (coloured by difficulty, grey-at level).
---@return table ShowTooltip custom payload
function PUI.BuildForeverProfessionTooltip(charKey, prof, curSkill, maxSkill)
    local L = ns.L
    local muted = { COLORS.textMuted[1], COLORS.textMuted[2], COLORS.textMuted[3] }
    local bright = { COLORS.textBright[1], COLORS.textBright[2], COLORS.textBright[3] }
    local lines = {}
    curSkill, maxSkill = tonumber(curSkill), tonumber(maxSkill)
    if curSkill and maxSkill and maxSkill > 0 then
        local r, g, b = PUI.ProgressRgb(curSkill >= maxSkill and "complete" or (curSkill > 0 and "partial" or "neutral"))
        lines[#lines + 1] = { left = (L and L["SKILL"]) or "Skill", right = format("%d / %d", curSkill, maxSkill),
            leftColor = muted, rightColor = { r, g, b } }
    end
    local known, total = PUI.GetForeverRecipeCounts(charKey, prof)
    local skillUps = PUI.GetForeverSkillUpRecipes(charKey, prof)
    if not total or not skillUps then
        lines[#lines + 1] = { left = (L and L["RECIPES_OPEN_WINDOW_ONCE"]) or "Open this profession's window once to list its recipes.",
            leftColor = muted, wrap = true }
    else
        lines[#lines + 1] = { left = (L and L["RECIPES"]) or "Recipes", right = format("%d / %d", known or 0, total),
            leftColor = muted, rightColor = bright }
        local cr, cg, cb = PUI.ProgressRgb(#skillUps > 0 and "complete" or "neutral")
        lines[#lines + 1] = { left = (L and L["PROF_TIP_SKILL_UPS"]) or "Recipes that still give skill",
            right = tostring(#skillUps), leftColor = muted, rightColor = { cr, cg, cb } }
        if #skillUps > 0 then lines[#lines + 1] = { type = "divider" } end
        local greyFmt = (L and L["PROF_TIP_GREY_AT"]) or "grey at %d"
        for i = 1, math.min(#skillUps, FOREVER_TOOLTIP_RECIPE_LIMIT) do
            local rec = skillUps[i]
            local trivial = tonumber(rec.maxTrivialLevel)
            lines[#lines + 1] = {
                left = tostring(rec.name or ((L and L["UNKNOWN"]) or "Unknown")),
                right = trivial and format(greyFmt, trivial) or nil,
                leftColor = FOREVER_DIFFICULTY_RGB[tonumber(rec.difficulty) or 0] or bright,
                rightColor = muted,
            }
        end
        if #skillUps > FOREVER_TOOLTIP_RECIPE_LIMIT then
            lines[#lines + 1] = { left = format((L and L["PROF_TIP_MORE"]) or "+%d more",
                #skillUps - FOREVER_TOOLTIP_RECIPE_LIMIT), leftColor = muted }
        end
    end
    return { type = "custom", icon = prof and prof.icon, title = prof and prof.name, lines = lines }
end

--- Forever: "28 / 75" plus "(n)" learned recipes that still give skill points; green when n > 0.
--- Without a scanned recipe list the suffix is left out.
function PUI.FormatForeverSkill(curSkill, maxSkill, skillUps)
    local text = PUI.FormatSkill(curSkill, maxSkill)
    if not skillUps then return text end
    local role = PUI.TextRoleMarkup("Dim")
    if skillUps > 0 then
        local r, g, b = PUI.ProgressRgb("complete")
        role = format("|cff%02x%02x%02x", r * 255, g * 255, b * 255)
    end
    return text .. " " .. role .. "(" .. skillUps .. ")|r"
end

-- Secondary skills: one column each, keyed like char.professions.cooking / firstAid / fishing.
local FOREVER_SECONDARY_KEYS = { "cooking", "firstAid", "fishing" }
local FOREVER_SECONDARY_KEY_SET = { cooking = true, firstAid = true, fishing = true }
PUI.FOREVER_SECONDARY_KEYS = FOREVER_SECONDARY_KEYS

--- Forever: one saved secondary skill (char.professions[key]).
---@return number|nil skill, number|nil maxSkill  nil when the character never learned it
function PUI.GetForeverSecondarySkill(char, key)
    local profs = type(char) == "table" and char.professions
    local sp = type(profs) == "table" and FOREVER_SECONDARY_KEY_SET[key] and profs[key]
    local maxSkill = type(sp) == "table" and tonumber(sp.maxSkill)
    if not maxSkill or maxSkill <= 0 then return nil, nil end
    return tonumber(sp.skill) or 0, maxSkill
end

--- Forever: the profession's own child skill line. Forever saves one real line per profession
--- (Mining 2946, 28/75) next to an empty Midnight one (2916, 0/0); the Midnight id must not win.
---@param expansions table|nil char.professionExpansions[profName]
---@return table|nil expansion entry
function PUI.GetForeverSkillLineEntry(expansions)
    if type(expansions) ~= "table" then return nil end
    for i = 1, #expansions do
        local exp = expansions[i]
        if exp and exp.skillLineID and (tonumber(exp.maxSkillLevel) or 0) > 0 then return exp end
    end
    return nil
end

--- Forever: known / total from the saved recipe list (CharacterSystemsService, keyed by the base
--- profession skillLine). Retail's char.recipes summary is never written there.
---@return number|nil known, number|nil total
function PUI.GetForeverRecipeCounts(charKey, prof)
    local skillLine = type(prof) == "table" and tonumber(prof.skillLine)
    if not charKey or not skillLine or not WarbandNexus.GetProfessionRecipes then return nil, nil end
    local entry = WarbandNexus:GetProfessionRecipes(charKey, skillLine)
    if type(entry) ~= "table" or type(entry.recipes) ~= "table" or #entry.recipes == 0 then return nil, nil end
    local known = tonumber(entry.known)
    if not known then
        known = 0
        for i = 1, #entry.recipes do
            if type(entry.recipes[i]) == "table" and entry.recipes[i].learned then known = known + 1 end
        end
    end
    return known, #entry.recipes
end

function PUI.GetToggleableColumnsInPickerOrder(profile)
    local order = PUI.EnsureProfessionColumnOrder(profile)
    local byKey = {}
    for tci = 1, #TOGGLEABLE_COLUMNS do
        local tcKey = TOGGLEABLE_COLUMNS[tci].key
        if (IS_FOREVER and FOREVER_COLUMNS[tcKey]) or (not IS_FOREVER and not FOREVER_ONLY_COLUMNS[tcKey]) then
            byKey[tcKey] = TOGGLEABLE_COLUMNS[tci]
        end
    end
    local out = {}
    for oi = 1, #order do
        local tc = byKey[order[oi]]
        if tc then out[#out + 1] = tc end
    end
    return out, order
end

--- Merge toggleable keys + defaults; migrate legacy tool/acc* slots to `equipment`.
function PUI.EnsureProfessionVisibleColumns(profile)
    if not profile then return nil end
    profile.professionVisibleColumns = profile.professionVisibleColumns or {}
    local vis = profile.professionVisibleColumns
    if vis.tool == false or vis.acc1 == false or vis.acc2 == false then
        vis.equipment = false
    end
    vis.tool, vis.acc1, vis.acc2 = nil, nil, nil
    for tci = 1, #TOGGLEABLE_COLUMNS do
        local colKey = TOGGLEABLE_COLUMNS[tci].key
        if vis[colKey] == nil then
            local def = COLUMN_DEFAULT_VISIBLE[colKey]
            vis[colKey] = (def == nil)
        end
    end
    return vis
end

function PUI.IsColumnVisible(key)
    if IS_FOREVER and PROF_TOGGLEABLE_KEY_SET[key] and not FOREVER_COLUMNS[key] then return false end
    if not IS_FOREVER and FOREVER_ONLY_COLUMNS[key] then return false end
    -- Forever: no info (?) column; the Open button covers it (2026-12-07).
    if IS_FOREVER and key == "info" then return false end
    local profile = WarbandNexus and WarbandNexus.db and WarbandNexus.db.profile
    if not profile then
        local def = COLUMN_DEFAULT_VISIBLE[key]
        return def == nil
    end
    local vis = PUI.EnsureProfessionVisibleColumns(profile)
    if not vis then
        local def = COLUMN_DEFAULT_VISIBLE[key]
        return def == nil
    end
    return vis[key] ~= false
end

function PUI.RequestProfessionColumnsRefresh()
    PUI.InvalidateProfessionColumnLayout()
    WarbandNexus:SendMessage(E.UI_MAIN_REFRESH_REQUESTED, {
        tab = "professions",
        skipCooldown = true,
        instantPopulate = true,
    })
end

-- Columns dropdown: shared TK.ColumnPicker shell (SharedWidgets_TableKit.lua) + Professions row adapter.
-- Storage: profile.professionColumnOrder (order), profile.professionVisibleColumns (visibility).
local profColumnPicker

local function ProfColumnPickerProfile()
    return WarbandNexus.db and WarbandNexus.db.profile
end

function PUI.GetProfColumnPicker()
    if profColumnPicker then return profColumnPicker end
    local TK = ns.UI_TableKit
    assert(TK and TK.ColumnPicker, "ProfessionsUI column picker requires SharedWidgets_TableKit.lua")
    profColumnPicker = TK.ColumnPicker.Create({
        owner = WarbandNexus,
        menuRef = "_wnProfColumnPickerMenu",
        anchorRef = "_wnProfColumnPickerAnchorBtn",
        catcherRef = "_wnProfColumnPickerCatcher",
        getRows = function()
            local profile = ProfColumnPickerProfile()
            local vis = profile and PUI.EnsureProfessionVisibleColumns(profile)
            if not vis then return nil end
            local pickerCols = PUI.GetToggleableColumnsInPickerOrder(profile)
            local rows = {}
            for tci = 1, #pickerCols do
                local colKey = pickerCols[tci].key
                rows[tci] = {
                    key = colKey,
                    label = pickerCols[tci].label or "",
                    checked = PUI.IsColumnVisible(colKey),
                    onToggle = function(checked) vis[colKey] = checked end,
                }
            end
            return rows
        end,
        getOrder = function()
            return PUI.EnsureProfessionColumnOrder(ProfColumnPickerProfile())
        end,
        getDefaultOrder = function()
            return PROF_TOGGLEABLE_DEFAULT_ORDER, PROF_TOGGLEABLE_KEY_SET
        end,
        showAll = function()
            local vis = PUI.EnsureProfessionVisibleColumns(ProfColumnPickerProfile())
            if not vis then return end
            for ri = 1, #TOGGLEABLE_COLUMNS do
                vis[TOGGLEABLE_COLUMNS[ri].key] = true
            end
        end,
        onChange = function()
            PUI.RequestProfessionColumnsRefresh()
        end,
        isContextActive = function(picker)
            local anchor = picker:GetAnchor()
            local mf = WarbandNexus.UI and WarbandNexus.UI.mainFrame
            if not anchor or not mf or mf.currentTab ~= "professions" then return false end
            return anchor.GetTop ~= nil and anchor:GetTop() ~= nil
        end,
    })
    return profColumnPicker
end

-- Legacy entry points (ProfessionsUI_DrawTab re-opens the picker after a tab redraw through these).
function PUI.ProfColumnPickerHide()
    PUI.GetProfColumnPicker():Close()
end

function PUI.ProfColumnPickerPositionMenu(menu, anchorBtn)
    if not menu or not anchorBtn then return end
    PUI.GetProfColumnPicker():Position(anchorBtn)
end

function PUI.ProfColumnPickerShowCatcher(menu)
    if not menu then return end
    PUI.GetProfColumnPicker():ShowCatcher()
end

function PUI.ProfColumnPickerPopulateMenu(menu, anchorBtn)
    if not menu or not anchorBtn then return end
    PUI.GetProfColumnPicker():Populate()
end

function WarbandNexus:ShowProfessionColumnPicker(anchorBtn)
    if not anchorBtn then return end
    PUI.GetProfColumnPicker():Open(anchorBtn)
end

function WarbandNexus:HideProfessionColumnPicker()
    PUI.ProfColumnPickerHide()
end

-- Text columns scale with effective font size; icon/bar/button columns stay fixed
local SCALABLE_COLUMNS = {
    name = true, profName = true, skill = true, recharge = true, knowledge = true,
    recipes = true, firstCraft = true, uniques = true, treatise = true, weeklyQuest = true,
    treasure = true, gathering = true, catchUp = true, moxie = true, cooldowns = true,
    cooking = true, firstAid = true, fishing = true,
}

-- Dynamic grid width: accounts for current column visibility and font-based scaling.
-- Called every time the professions tab is drawn or the window is resized so that
-- the scrollChild is always wide enough to show all visible columns without clipping.
function ns.ComputeProfessionsGridWidth()
    PUI.SyncProfessionColumnOrder(WarbandNexus and WarbandNexus.db and WarbandNexus.db.profile)
    local fontScale = 1.0
    if FontManager and FontManager.GetFontSize then
        local actualSize = FontManager:GetFontSize(DATA_FONT)
        if actualSize and actualSize > 0 then
            fontScale = math.max(1.0, actualSize / 12)
        end
    end

    local total = 0
    for ki = 1, #columnOrder do
        local k = columnOrder[ki]
        if PUI.IsColumnVisible(k) then
            local w = COLUMNS[k].width
            if SCALABLE_COLUMNS[k] then
                w = w * fontScale
            end
            total = total + w + COLUMNS[k].spacing
        end
    end

    local sideMargin = (ns.UI_LAYOUT and ns.UI_LAYOUT.SIDE_MARGIN) or 10
    return math.ceil(2 * sideMargin + LEFT_PAD + total)
end

-- Cached row width â€” set once per DrawProfessionsTab call so columns fill available space.
local cachedRowWidth = nil

-- Scale factor considers two inputs and picks the larger:
--   1) Font-based:  actualFontSize / 12  (keeps text from overflowing when fonts grow)
--   2) Width-based:  available row width / base total  (distributes extra space to text columns)
-- This eliminates truncation at any resolution / UI-scale combination.
function PUI.GetColumnScaleFactor()
    local fontScale = 1.0
    if FontManager and FontManager.GetFontSize then
        local actualSize = FontManager:GetFontSize(DATA_FONT)
        if actualSize and actualSize > 0 then
            fontScale = max(1.0, actualSize / 12)
        end
    end

    if cachedRowWidth and cachedRowWidth > 0 then
        local baseTotal = LEFT_PAD
        local scalableBase = 0
        for ki = 1, #columnOrder do
            local k = columnOrder[ki]
            if PUI.IsColumnVisible(k) then
                baseTotal = baseTotal + COLUMNS[k].width + COLUMNS[k].spacing
                if SCALABLE_COLUMNS[k] then
                    scalableBase = scalableBase + COLUMNS[k].width
                end
            end
        end
        if scalableBase > 0 then
            local fixedTotal = baseTotal - scalableBase
            if cachedRowWidth > fixedTotal then
                local widthScale = (cachedRowWidth - fixedTotal) / scalableBase
                widthScale = min(2.0, max(1.0, widthScale))
                fontScale = max(fontScale, widthScale)
            end
        end
    end

    return fontScale
end

--- Resolved grid layout (TableKit): one width/offset set shared by the header strip and every data row.
--- cols[i] are reused per-key tables (header fields are filled by the DrawTab header paint).
PUI._colLayout = { cols = {}, widths = {}, offsets = {}, xByKey = {}, wByKey = {}, colByKey = {}, dirty = true }

--- Call when column order / visibility / scale inputs (cachedRowWidth, font) change.
function PUI.InvalidateProfessionColumnLayout()
    PUI._colLayout.dirty = true
end

function PUI.ResolveProfessionColumnLayout()
    local lay = PUI._colLayout
    if not lay.dirty then return lay end
    local TK = ns.UI_TableKit
    local cols, widths, offsets = lay.cols, lay.widths, lay.offsets
    local xByKey, wByKey = lay.xByKey, lay.wByKey
    wipe(xByKey)
    wipe(wByKey)
    local scale = PUI.GetColumnScaleFactor()
    local n = 0
    for ki = 1, #columnOrder do
        local k = columnOrder[ki]
        if PUI.IsColumnVisible(k) then
            n = n + 1
            local col = lay.colByKey[k]
            if not col then
                col = { key = k }
                lay.colByKey[k] = col
            end
            local w = (COLUMNS[k] and COLUMNS[k].width) or 60
            if SCALABLE_COLUMNS[k] then w = w * scale end
            col.width = w
            cols[n] = col
        end
    end
    for i = #cols, n + 1, -1 do cols[i] = nil end
    TK.ResolveWidths(cols, nil, widths, offsets, LEFT_PAD, COL_SPACING)
    -- Hidden keys keep the legacy ColOffset meaning: x where the next visible column starts.
    local vi, endX = 0, LEFT_PAD
    for ki = 1, #columnOrder do
        local k = columnOrder[ki]
        local nextCol = cols[vi + 1]
        if nextCol and nextCol.key == k then
            vi = vi + 1
            xByKey[k] = offsets[vi]
            wByKey[k] = widths[vi]
            endX = offsets[vi] + widths[vi] + COL_SPACING
        else
            xByKey[k] = nextCol and offsets[vi + 1] or endX
            wByKey[k] = 0
        end
    end
    lay.dirty = false
    return lay
end

function PUI.ColWidth(key)
    local w = PUI.ResolveProfessionColumnLayout().wByKey[key]
    if w then return w end
    if not PUI.IsColumnVisible(key) then return 0 end
    local base = COLUMNS[key] and COLUMNS[key].width or 60
    if SCALABLE_COLUMNS[key] then
        return base * PUI.GetColumnScaleFactor()
    end
    return base
end

function PUI.ColOffset(key)
    local x = PUI.ResolveProfessionColumnLayout().xByKey[key]
    if x then return x end
    local offset = LEFT_PAD
    local scaleFactor = PUI.GetColumnScaleFactor()
    for ki = 1, #columnOrder do
        local k = columnOrder[ki]
        if k == key then return offset end
        if PUI.IsColumnVisible(k) then
            local w = COLUMNS[k].width
            if SCALABLE_COLUMNS[k] then
                w = w * scaleFactor
            end
            offset = offset + w + COLUMNS[k].spacing
        end
    end
    return offset
end

--- Horizontal center of a column (for CENTER anchors / header alignment).
function PUI.ColCenterX(key)
    return PUI.ColOffset(key) + PUI.ColWidth(key) / 2
end

--- Center X of gaps in the profession data grid only (after Profession column â€” not identity/open).
function PUI.BuildProfessionColumnDividerXs()
    local xs = {}
    local inDataGrid = false
    for ki = 1, #columnOrder - 1 do
        local k = columnOrder[ki]
        if k == "profName" then
            inDataGrid = true
        end
        if not inDataGrid or not PUI.IsColumnVisible(k) then
            -- identity columns: no per-column dividers
        else
            local hasNextVisible = false
            for kj = ki + 1, #columnOrder do
                if PUI.IsColumnVisible(columnOrder[kj]) then
                    hasNextVisible = true
                    break
                end
            end
            if hasNextVisible then
                local nextKey
                for kj = ki + 1, #columnOrder do
                    if PUI.IsColumnVisible(columnOrder[kj]) then
                        nextKey = columnOrder[kj]
                        break
                    end
                end
                -- No rule before the info (?) column â€” too tight against the button.
                if nextKey ~= "info" then
                    local spacing = (COLUMNS[k] and COLUMNS[k].spacing) or COL_SPACING
                    xs[#xs + 1] = PUI.ColOffset(k) + PUI.ColWidth(k) + spacing * 0.5
                end
            end
        end
    end
    return xs
end

function PUI.ApplyProfessionColumnDividers(parent, height)
    if SyncGridColumnDividers and parent then
        SyncGridColumnDividers(parent, PUI.BuildProfessionColumnDividerXs(), height)
    end
end

--- Anchor a cell to its column: LEFT edge or horizontal CENTER on the row midline.
function PUI.AnchorCellInColumn(frame, colKey, row, centerY, hAlign)
    if not frame or not colKey or not row then return end
    local w = PUI.ColWidth(colKey)
    if w <= 0 then return end
    frame:ClearAllPoints()
    if hAlign == "CENTER" then
        frame:SetPoint("CENTER", row, "LEFT", PUI.ColCenterX(colKey), centerY)
    else
        frame:SetPoint("LEFT", row, "LEFT", PUI.ColOffset(colKey), centerY)
    end
end

--- Plain header text (no |c escapes â€” they wrap as stray "|..." in narrow columns).
function PUI.StripProfHeaderDisplayText(text)
    if type(text) ~= "string" then return "" end
    return text
        :gsub("|c%x%x%x%x%x%x%x%x", "")
        :gsub("|r", "")
        :gsub("|T.-|t", "")
        :gsub("^%s+", "")
        :gsub("%s+$", "")
end

local ToggleColumnSort

function PUI.ProfessionHeaderIconIsDrawn(iconTex)
    if not iconTex then return false end
    if iconTex.GetAtlas then
        local atlas = iconTex:GetAtlas()
        if atlas and atlas ~= "" then return true end
    end
    if iconTex.GetTexture then
        local tex = iconTex:GetTexture()
        if tex and tex ~= "" then return true end
    end
    return false
end

function PUI.TryApplyProfessionHeaderAtlas(iconTex, atlasName)
    if not iconTex or not iconTex.SetAtlas or not atlasName or atlasName == "" then return false end
    iconTex:SetTexture(nil)
    local modes = { false, true }
    local ign = _G.TextureKitConstants and TextureKitConstants.IgnoreAtlasSize
    if ign ~= nil then
        modes[#modes + 1] = ign
    end
    local tryNames = { atlasName, string.format("%s:%d:%d", atlasName, PROF_COL_ICON_SIZE, PROF_COL_ICON_SIZE) }
    for ni = 1, #tryNames do
        local name = tryNames[ni]
        for mi = 1, #modes do
            if pcall(iconTex.SetAtlas, iconTex, name, modes[mi]) and PUI.ProfessionHeaderIconIsDrawn(iconTex) then
                iconTex:SetSize(PROF_COL_ICON_SIZE, PROF_COL_ICON_SIZE)
                if ns.UI_EnsureTextureFullColor then
                    ns.UI_EnsureTextureFullColor(iconTex)
                else
                    iconTex:SetVertexColor(1, 1, 1, 1)
                end
                iconTex:Show()
                return true
            end
            iconTex:SetTexture(nil)
        end
    end
    return false
end

function PUI.ApplyProfessionHeaderFileIcon(iconTex, path)
    if not iconTex or not path or path == "" then return false end
    iconTex:SetTexture(nil)
    if not pcall(iconTex.SetTexture, iconTex, path) then return false end
    iconTex:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    if ns.UI_EnsureTextureFullColor then
        ns.UI_EnsureTextureFullColor(iconTex)
    else
        iconTex:SetVertexColor(1, 1, 1, 1)
    end
    iconTex:Show()
    return PUI.ProfessionHeaderIconIsDrawn(iconTex)
end

function PUI.ApplyProfessionHeaderIconTexture(iconTex, iconDef)
    if not iconTex or not iconDef then return end
    iconTex:Hide()
    iconTex:SetTexture(nil)
    if iconDef.iconKey and ns.UI_SetIcon and ns.UI_SetIcon(iconTex, iconDef.iconKey) then
        iconTex:Show()
        return
    end
    local paths = iconDef.iconPaths
    if type(paths) ~= "table" then paths = {} end
    if iconDef.iconFallback and iconDef.iconFallback ~= "" then
        local hasFallback = false
        for pi = 1, #paths do
            if paths[pi] == iconDef.iconFallback then
                hasFallback = true
                break
            end
        end
        if not hasFallback then
            paths[#paths + 1] = iconDef.iconFallback
        end
    end
    for pi = 1, #paths do
        if PUI.ApplyProfessionHeaderFileIcon(iconTex, paths[pi]) then return end
    end
    if iconDef.icon and iconDef.iconIsAtlas == false then
        if PUI.ApplyProfessionHeaderFileIcon(iconTex, iconDef.icon) then return end
    end
    if iconTex.SetAtlas and (iconDef.iconIsAtlas or type(iconDef.iconAtlases) == "table") then
        local candidates = iconDef.iconAtlases
        if type(candidates) ~= "table" or #candidates == 0 then
            candidates = iconDef.icon and { iconDef.icon } or nil
        end
        if type(candidates) == "table" then
            for ci = 1, #candidates do
                if PUI.TryApplyProfessionHeaderAtlas(iconTex, candidates[ci]) then
                    return
                end
            end
        end
    elseif iconDef.icon then
        if PUI.ApplyProfessionHeaderFileIcon(iconTex, iconDef.icon) then return end
    end
    if iconDef.iconFallback then
        PUI.ApplyProfessionHeaderFileIcon(iconTex, iconDef.iconFallback)
    end
end

--- PopulateContent parks scrollChild children in recycleBin; reattach when Professions redraws.
function PUI.ReattachProfessionColumnHeaderBar(colHeaderBar, parent)
    if not colHeaderBar or not parent then return end
    if colHeaderBar:GetParent() ~= parent then
        colHeaderBar:SetParent(parent)
    end
    colHeaderBar._wnProfColumnHeaderStrip = true
    if colHeaderBar.SetFrameStrata and parent.GetFrameStrata then
        colHeaderBar:SetFrameStrata(parent:GetFrameStrata())
    end
    if colHeaderBar.SetFrameLevel and parent.GetFrameLevel then
        colHeaderBar:SetFrameLevel(parent:GetFrameLevel() + 2)
    end
end

--- Hide profession-only column headers when another main tab is active (must not use _wnKeepOnTabSwitch).
function ns.UI_HideProfessionColumnHeaderStrip(scrollChild)
    if not scrollChild then return end
    local bar = scrollChild._wnProfColHeaderRow
    if bar then
        bar._wnKeepOnTabSwitch = nil
        bar:Hide()
        bar:ClearAllPoints()
    end
end


-- Column header definitions â€” alignment matches each column's data alignment
-- label = locale key; text = fallback if L[label] is nil; align = header text alignment
-- sortable = true means clicking the header toggles ascending/descending sort
--- Column header icons: generic columns use the addon icon registry (iconKey); columns that show a
--- game concept (concentration, knowledge, first craft, weekly quest, ...) keep the retail profession art.
--- Order: iconKey (addon icon registry) -> iconPaths (file) -> iconAtlases (C_Texture.GetAtlasInfo + SetAtlas) -> iconFallback.
--- Sources: Blizzard_ProfessionsSpecializations (knowledge ring), Blizzard_ProfessionsCurrencyTemplate (UI_Concentration).
local PROF_HEADER_ICON_BY_COL = {
    name        = { iconKey = "character" },
    profName    = { iconKey = "anvil" },
    equipment   = { iconKey = "cuirass" },
    skill       = { iconKey = "upgrade" },
    -- Concentration currency icon (ProfessionsCurrencyTemplate XML â€” file, not atlas)
    conc        = { iconPaths = { "Interface\\ICONS\\UI_Concentration" }, iconAtlases = { "Capacitance-General-32x32" }, iconFallback = "Interface\\Icons\\Spell_Nature_Manaregen" },
    recharge    = { iconKey = "clock" },
    -- Specialization knowledge: addon icon registry stack of books with the anvil emblem
    knowledge   = { iconKey = "knowledge" },
    recipes     = { iconKey = "scroll" },
    -- First-craft bonus: addon icon registry golden book
    firstCraft  = { iconKey = "first_craft" },
    -- Unique recipes: addon icon registry sparkle (ns.UI_ICONS key)
    uniques     = { iconKey = "sparkle" },
    treatise    = { iconPaths = { "Interface\\Icons\\INV_Inscription_Tradeskill01" } },
    weeklyQuest = { iconKey = "quest_weekly" },
    treasure    = { iconKey = "chest" },
    gathering   = { iconKey = "gathering" },
    catchUp     = { iconKey = "plus" },
    moxie       = { iconAtlases = { "currency-icon-moxie" }, iconIsAtlas = true, iconFallback = "Interface\\Icons\\INV_Misc_Coin_01" },
    cooldowns   = { iconKey = "clock" },
    -- Secondary skill icons as Forever saves them (SV icon fileIDs, 2026-12-07).
    cooking     = { iconPaths = { 133971 } },
    firstAid    = { iconPaths = { 135966 } },
    fishing     = { iconPaths = { 136245 } },
}

local HEADER_DEFS = {
    { col = "open",        label = "PROF_OPEN_RECIPE",       text = ns.L and ns.L["PROF_OPEN_RECIPE"],          align = "CENTER", sortable = false },
    { col = "name",        label = "MONEY_LOGS_COLUMN_CHARACTER", text = ns.L and ns.L["MONEY_LOGS_COLUMN_CHARACTER"], align = "LEFT",   sortable = true },
    { col = "profName",    label = "GROUP_PROFESSION",       text = ns.L and ns.L["GROUP_PROFESSION"],    align = "LEFT",   sortable = true },
    { col = "equipment",   label = "EQUIPMENT",              text = ns.L and ns.L["EQUIPMENT"],     align = "CENTER", sortable = false },
    { col = "skill",       label = "SKILL",                  text = ns.L and ns.L["SKILL"],         align = "CENTER", sortable = true },
    { col = "conc",        label = "CONCENTRATION",          text = ns.L and ns.L["CONCENTRATION"], align = "CENTER", sortable = true },
    { col = "recharge",    label = "RECHARGE",               text = ns.L and ns.L["RECHARGE"],      align = "CENTER", sortable = true },
    { col = "knowledge",   label = "KNOWLEDGE",              text = ns.L and ns.L["KNOWLEDGE"],     align = "CENTER", sortable = true },
    { col = "recipes",     label = "RECIPES",                text = ns.L and ns.L["RECIPES"],       align = "CENTER", sortable = true },
    { col = "firstCraft",  label = "FIRST_CRAFT",            text = ns.L and ns.L["FIRSTCRAFT"],   align = "CENTER", sortable = true },
    { col = "uniques",     label = "UNIQUES",                text = ns.L and ns.L["UNIQUES"],       align = "CENTER", sortable = true },
    { col = "treatise",    label = "TREATISE",               text = ns.L and ns.L["TREATISE"],      align = "CENTER", sortable = true },
    { col = "weeklyQuest", label = "WEEKLY_QUEST_CAT",       text = ns.L and ns.L["QUEST_TYPE_WEEKLY"],  align = "CENTER", sortable = true },
    { col = "treasure",    label = "SOURCE_TYPE_TREASURE",   text = ns.L and ns.L["SOURCE_TYPE_TREASURE"],      align = "CENTER", sortable = true },
    { col = "gathering",   label = "GATHERING",              text = ns.L and ns.L["GATHERING"],     align = "CENTER", sortable = true },
    { col = "catchUp",     label = "CATCH_UP",               text = ns.L and ns.L["CATCH_UP"],      align = "CENTER", sortable = true },
    { col = "moxie",       label = "MOXIE",                  text = ns.L and ns.L["MOXIE"],         align = "CENTER", sortable = true },
    { col = "cooldowns",   label = "COOLDOWNS",              text = ns.L and ns.L["COOLDOWNS"],     align = "CENTER", sortable = true },
    { col = "cooking",     label = "PROF_COL_COOKING",       text = ns.L and ns.L["PROF_COL_COOKING"],   align = "CENTER", sortable = true },
    { col = "firstAid",    label = "PROF_COL_FIRST_AID",     text = ns.L and ns.L["PROF_COL_FIRST_AID"], align = "CENTER", sortable = true },
    { col = "fishing",     label = "FISHING",                text = ns.L and ns.L["FISHING"],            align = "CENTER", sortable = true },
}

-- COLUMN SORT STATE & COMPARATORS
-- Stored in db.profile.professionColumnSort = { col = "skill", dir = "asc"|"desc" }

function PUI.GetColumnSortState()
    local db = WarbandNexus and WarbandNexus.db and WarbandNexus.db.profile
    return db and db.professionColumnSort
end

function PUI.SetColumnSortState(col, dir)
    if not WarbandNexus or not WarbandNexus.db or not WarbandNexus.db.profile then return end
    if not col then
        WarbandNexus.db.profile.professionColumnSort = nil
    else
        WarbandNexus.db.profile.professionColumnSort = { col = col, dir = dir }
    end
end

ToggleColumnSort = function(col)
    local profile = WarbandNexus and WarbandNexus.db and WarbandNexus.db.profile
    if profile and ns.CharacterService then
        if ns.CharacterService:GetTabSortKey(profile, "professions") ~= "manual" then
            ns.CharacterService:SetTabSortKey(profile, "professions", "manual")
        end
    end
    local state = PUI.GetColumnSortState()
    if state and state.col == col then
        if state.dir == "asc" then
            PUI.SetColumnSortState(col, "desc")
        else
            PUI.SetColumnSortState(nil)
        end
    else
        PUI.SetColumnSortState(col, "asc")
    end
    WarbandNexus:SendMessage(E.UI_MAIN_REFRESH_REQUESTED, { tab = "professions", skipCooldown = true })
end

-- CONCENTRATION BAR

local BAR_HEIGHT = 16
local BAR_BORDER = 1

--- TOPLEFT Y for concentration bar so its vertical center matches profession line centerY.
function PUI.ColBarTopY(centerY)
    return centerY + (BAR_HEIGHT / 2) - (ROW_HEIGHT / 2)
end

function PUI.UpdateConcentrationBar(parent, barKey, xOffset, yOffset, barWidth, current, maximum)
    current = current or 0
    maximum = maximum or 0
    local bar = parent[barKey]

    if not bar then
        bar = ns.UI.Factory:CreateContainer(parent, barWidth, BAR_HEIGHT, false)
        if bar then bar:SetFrameLevel(parent:GetFrameLevel() + 2) end

        -- Background
        bar.bg = bar:CreateTexture(nil, "BACKGROUND")
        bar.bg:SetAllPoints()
        local barBg = COLORS.surfaceRowOdd or COLORS.bg
        bar.bg:SetColorTexture(barBg[1], barBg[2], barBg[3], barBg[4] or 0.9)
        bar.bg:SetSnapToPixelGrid(false)
        bar.bg:SetTexelSnappingBias(0)

        -- Fill (inset by border)
        bar.fill = bar:CreateTexture(nil, "ARTWORK")
        bar.fill:SetPoint("TOPLEFT", bar, "TOPLEFT", BAR_BORDER, -BAR_BORDER)
        bar.fill:SetPoint("BOTTOMLEFT", bar, "BOTTOMLEFT", BAR_BORDER, BAR_BORDER)
        bar.fill:SetTexture("Interface\\Buttons\\WHITE8x8")
        bar.fill:SetSnapToPixelGrid(false)
        bar.fill:SetTexelSnappingBias(0)

        -- Border (OVERLAY so it always covers fill edges)
        local cr, cg, cb, ca = COLORS.accent[1], COLORS.accent[2], COLORS.accent[3], 0.22

        local function Border(p1, p2, w, h)
            local t = bar:CreateTexture(nil, "OVERLAY")
            t:SetTexture("Interface\\Buttons\\WHITE8x8")
            t:SetPoint(p1, bar, p1, 0, 0)
            t:SetPoint(p2, bar, p2, 0, 0)
            -- Whole physical pixels + grid snap (constant thickness at any offset/scale).
            local SetRule = ns.UI_SetRuleThickness
            if w then if SetRule then SetRule(t, "vertical", w) else t:SetWidth(w) end end
            if h then if SetRule then SetRule(t, "horizontal", h) else t:SetHeight(h) end end
            t:SetVertexColor(cr, cg, cb, ca)
            return t
        end

        bar.bTop   = Border("TOPLEFT", "TOPRIGHT", nil, BAR_BORDER)
        bar.bBot   = Border("BOTTOMLEFT", "BOTTOMRIGHT", nil, BAR_BORDER)
        bar.bLeft  = Border("TOPLEFT", "BOTTOMLEFT", BAR_BORDER, nil)
        bar.bRight = Border("TOPRIGHT", "BOTTOMRIGHT", BAR_BORDER, nil)

        -- Value text
        bar.valueText = FontManager:CreateBarOverlayFontString(bar, "OVERLAY")
        if not bar.valueText then
            bar.valueText = FontManager:CreateFontString(bar, "small", "OVERLAY")
            if ns.UI_ApplyFontStyleForRole then
                ns.UI_ApplyFontStyleForRole(bar.valueText, "small", { barOverlay = true })
            end
        end
        bar.valueText:SetPoint("CENTER", 0, 0)
        bar.valueText:SetJustifyH("CENTER")

        parent[barKey] = bar
    end
    if not bar then return nil end

    bar:ClearAllPoints()
    bar:SetPoint("TOPLEFT", parent, "TOPLEFT", xOffset, yOffset)
    bar:SetSize(barWidth, BAR_HEIGHT)

    if not maximum or maximum <= 0 then
        bar.fill:SetWidth(0.001)
        bar.fill:Hide()
        bar.valueText:SetText(PUI.TextRoleMarkup("Bright") .. "--|r")
        bar:Show()
        return bar
    end

    local contentWidth = barWidth - (BAR_BORDER * 2)
    local progress = min(1, max(0, current / maximum))
    local fillW = contentWidth * progress
    if fillW < 0.001 then fillW = 0.001 end
    bar.fill:SetWidth(fillW)
    bar.fill:Show()

    if current >= maximum then
        local gr, gg, gb = PUI.ProgressRgb("complete")
        bar.fill:SetVertexColor(gr, gg, gb, 1)
    elseif progress >= 0.5 then
        local yr, yg, yb = PUI.ProgressRgb("partial")
        bar.fill:SetVertexColor(yr, yg, yb, 1)
    else
        bar.fill:SetVertexColor(0.9, 0.45, 0.2, 1)
    end

    local br, bg, bb = PUI.ProgressRgb("neutral")
    bar.valueText:SetText(format("|cff%02x%02x%02x%d / %d|r", br * 255, bg * 255, bb * 255, current, maximum))
    bar:Show()
    return bar
end

-- EVENT REGISTRATION

function PUI.InvalidateProfessionsTradeSessionCaches()
    wipe(profSessionIconBySkillLine)
    wipe(profSessionRecipeMapByCharKey)
end

ProfUI.InvalidateTradeSessionCaches = PUI.InvalidateProfessionsTradeSessionCaches

function PUI.RegisterProfessionEvents(parent)
    if parent.professionUpdateHandler then return end
    parent.professionUpdateHandler = true
    -- WN_CHARACTER_UPDATED + profession WN_* tab refresh: UI_RefreshRouter (storm debounce, dataType filter).
    -- Duplicate handler here caused full skipCooldown redraw on gold/ilvl/zone ticks.
end

-- CHARACTER SORTING (mirrors CharactersUI)

function PUI.SortCharacters(list, orderKey)
    local CS = ns.CharacterService
    local profile = WarbandNexus.db and WarbandNexus.db.profile
    if CS and CS.SortCharacterRosterList then
        return CS:SortCharacterRosterList(list, profile, orderKey, {
            tabId = "professions",
            compareNameFn = PUI.CompareCharNameLower,
            isLoggedInFn = function(char)
                return CS:IsLoggedInCharacterRow(WarbandNexus, GetCharKey(char))
            end,
            getCharKeyFn = GetCharKey,
        })
    end
    table.sort(list, function(a, b)
        if (a.level or 0) ~= (b.level or 0) then return (a.level or 0) > (b.level or 0) end
        return PUI.CompareCharNameLower(a, b)
    end)
    return list
end

function PUI.CategorizeCharacters(characters)
    local favorites, regular, untracked = {}, {}, {}
    local profile = WarbandNexus.db and WarbandNexus.db.profile
    if profile and ns.CharacterService and ns.CharacterService.EnsureCustomCharacterSectionsProfile then
        ns.CharacterService:EnsureCustomCharacterSectionsProfile(profile)
    end
    local sortKey = (profile and ns.CharacterService and ns.CharacterService.GetTabSortKey)
        and ns.CharacterService:GetTabSortKey(profile, "professions") or "default"
    local customGroupsOrdered = (profile and ns.CharacterService and ns.CharacterService.BuildOrderedCustomCharacterGroups)
        and ns.CharacterService:BuildOrderedCustomCharacterGroups(profile, sortKey)
        or ((profile and profile.characterCustomGroups) or {})
    local assignments = (profile and profile.characterGroupAssignments) or {}
    local groupedById = {}
    for gi = 1, #customGroupsOrdered do
        groupedById[customGroupsOrdered[gi].id] = {}
    end
    for chi = 1, #characters do
        local char = characters[chi]
        local isTracked = char.isTracked ~= false
        local charKey = GetCharKey(char)
        if not isTracked then
            tinsert(untracked, char)
        else
            -- Section wins over Favorites: a favorited character stays in its section (star only).
            local gid = nil
            if charKey and ns.CharacterService and ns.CharacterService.GetCharacterCustomSectionId then
                gid = ns.CharacterService:GetCharacterCustomSectionId(WarbandNexus, charKey)
            elseif charKey then
                gid = assignments[charKey]
            end
            if gid and groupedById[gid] then
                tinsert(groupedById[gid], char)
            elseif ns.CharacterService and ns.CharacterService:IsFavoriteCharacter(WarbandNexus, charKey) then
                tinsert(favorites, char)
            else
                tinsert(regular, char)
            end
        end
    end
    favorites = PUI.SortCharacters(favorites, "favorites")
    for gi = 1, #customGroupsOrdered do
        local gid = customGroupsOrdered[gi].id
        local list = groupedById[gid]
        if list and #list > 0 then
            local lk = (ns.CharacterService and ns.CharacterService.GetCustomGroupListKey
                and ns.CharacterService:GetCustomGroupListKey(gid)) or ("group_" .. tostring(gid))
            PUI.SortCharacters(list, lk)
            if ns.CharacterService and ns.CharacterService.PartitionFavoritesFirst then
                ns.CharacterService:PartitionFavoritesFirst(WarbandNexus, list, GetCharKey)
            end
        end
    end
    regular = PUI.SortCharacters(regular, "regular")
    untracked = PUI.SortCharacters(untracked, "untracked")
    return favorites, groupedById, customGroupsOrdered, regular, untracked
end

-- EXPANSION FILTER HELPERS (strict: only selected expansion's data)

function PUI.GetExpansionFilter()
    return "Midnight"
end

function PUI.ExpansionNameMatchesFilter(expansionName, filterKey)
    local nameSecret = issecretvalue and issecretvalue(expansionName)
    if not nameSecret and (not expansionName or expansionName == "") then return false end
    if filterKey == "All" then return true end
    if nameSecret then return false end
    -- Match by prefix (e.g. "Midnight Tailoring" vs "Midnight") or by extracted key
    if expansionName == filterKey or expansionName:sub(1, #filterKey) == filterKey then return true end
    local key = PUI.ExtractExpansionKey(expansionName)
    return key and key == filterKey
end

-- Fallback resolver for cases where strict expansion-name matching fails
-- (e.g. localized expansion names or stale naming formats).
-- Preference order:
-- 1) Skill line with concrete profession payload (weekly/recipes/knowledge/concentration)
-- 2) Highest max skill line
-- 3) First available skill line
function PUI.GetBestAvailableSkillLineID(char, expansions)
    if not expansions or #expansions == 0 then return nil end

    local bestBySkill = nil
    local bestMaxSkill = -1
    local firstSkillLine = nil

    for i = 1, #expansions do
        local exp = expansions[i]
        local slID = exp and exp.skillLineID
        if slID and slID > 0 then
            if not firstSkillLine then firstSkillLine = slID end
            local hasPayload =
                (char.professionData and char.professionData.bySkillLine and char.professionData.bySkillLine[slID])
                or (char.recipes and char.recipes[slID])
                or (char.knowledgeData and char.knowledgeData[slID])
                or (char.concentration and char.concentration[slID])
                or (char.professionWeeklyKnowledge and char.professionWeeklyKnowledge[slID])
            if hasPayload then
                return slID
            end
            local maxSkill = exp.maxSkillLevel or 0
            if maxSkill > bestMaxSkill then
                bestMaxSkill = maxSkill
                bestBySkill = slID
            end
        end
    end

    return bestBySkill or firstSkillLine
end

---Returns the skillLineID for char+profName that matches the current expansion filter.
---Used to look up concentration and knowledge (all stored by skillLineID).
---
---Uses professionExpansions as the PRIMARY source because its names are always
---expansion-qualified (from GetChildProfessionInfos / GetProfessionInfoBySkillLineID),
---ensuring correct expansion matching.
---@param char table
---@param profName string
---@return number|nil skillLineID or nil
function PUI.GetSkillLineIDForFilter(char, profName)
    local filter = PUI.GetExpansionFilter()
    local expansions = char.professionExpansions and char.professionExpansions[profName]
    if IS_FOREVER then
        local fe = PUI.GetForeverSkillLineEntry(expansions)
        return fe and fe.skillLineID or nil
    end

    -- Primary: professionExpansions has guaranteed expansion-qualified names
    if expansions and #expansions > 0 then
        if filter == "All" then
            return expansions[1].skillLineID
        else
            -- Locale-safe fast path: Midnight skill lines are fixed IDs.
            if filter == "Midnight" then
                for exi = 1, #expansions do
                    local exp = expansions[exi]
                    if exp and exp.skillLineID and PUI.IsMidnightSkillLineID(exp.skillLineID) then
                        return exp.skillLineID
                    end
                end
            end
            for exi = 1, #expansions do
                local exp = expansions[exi]
                if exp.name and exp.skillLineID and PUI.ExpansionNameMatchesFilter(exp.name, filter) then
                    return exp.skillLineID
                end
            end
            return PUI.GetBestAvailableSkillLineID(char, expansions)
        end
    end

    -- Secondary fallback for Midnight: resolve via character's base profession
    if filter == "Midnight" and profName and char.professions then
        for _, prof in pairs(char.professions) do
            if type(prof) == "table" and prof.name == profName then
                if prof.skillLine and MIDNIGHT_PARENT_TO_SKILLLINE[prof.skillLine] then
                    return MIDNIGHT_PARENT_TO_SKILLLINE[prof.skillLine]
                end
            end
        end
    end

    return nil
end

ProfUI.GetSkillLineIDForFilter = PUI.GetSkillLineIDForFilter
ProfUI.IsMidnightSkillLineID = PUI.IsMidnightSkillLineID

---Robust concentration lookup for a character profession row across all key formats and expansion modes.
---@param char table character row
---@param profName string|nil localized profession name
---@param slID number|nil expansion-specific child skill line ID
---@param prof table|nil character.professions[i] entry
---@return table|nil concentration data table { current, max, currencyID, lastUpdate, ... }
function PUI.GetCharacterConcentration(char, profName, slID, prof)
    if not char or not char.concentration then return nil end
    local conc = char.concentration
    if slID then
        local data = conc[slID] or conc[tonumber(slID)] or conc[tostring(slID)]
        if data then return data end
    end
    if prof and prof.skillLine then
        local data = conc[prof.skillLine] or conc[tonumber(prof.skillLine)] or conc[tostring(prof.skillLine)]
        if data then return data end
    end
    if profName then
        local data = conc[profName]
        if data then return data end
        for _, entry in pairs(conc) do
            if type(entry) == "table" and entry.professionName == profName then
                return entry
            end
        end
    end
    return nil
end
PUI.GetCharacterConcentrationData = PUI.GetCharacterConcentration

-- FORMAT HELPERS (all return white text, colored where meaningful)

---Returns skill level for the expansion that matches the current expansion filter.
---When filter is "All", returns first expansion with skill; otherwise the matching expansion.
function PUI.GetCurrentExpansionSkill(char, profName)
    local expansions = char.professionExpansions and char.professionExpansions[profName]
    if not expansions or #expansions == 0 then return nil, nil, nil end
    if IS_FOREVER then
        -- nil falls back to the base prof.skill / maxSkill at the call site.
        local fe = PUI.GetForeverSkillLineEntry(expansions)
        if not fe then return nil, nil, nil end
        return fe.skillLevel or 0, fe.maxSkillLevel or 0, fe.name
    end
    local filter = PUI.GetExpansionFilter()
    if filter ~= "All" then
        if filter == "Midnight" then
            for i = 1, #expansions do
                local exp = expansions[i]
                if exp and exp.skillLineID and PUI.IsMidnightSkillLineID(exp.skillLineID) then
                    return exp.skillLevel or 0, exp.maxSkillLevel or 0, exp.name
                end
            end
        end
        for i = 1, #expansions do
            local exp = expansions[i]
            if exp and exp.name and PUI.ExpansionNameMatchesFilter(exp.name, filter) then
                return exp.skillLevel or 0, exp.maxSkillLevel or 0, exp.name
            end
        end
        -- If strict filter match is unavailable, keep overview populated with
        -- the most meaningful known skill line for this profession.
        local fallbackSkillLine = PUI.GetBestAvailableSkillLineID(char, expansions)
        if fallbackSkillLine then
            for i = 1, #expansions do
                local exp = expansions[i]
                if exp and exp.skillLineID == fallbackSkillLine then
                    return exp.skillLevel or 0, exp.maxSkillLevel or 0, exp.name
                end
            end
        end
        return nil, nil, nil
    end
    for exi = 1, #expansions do
        local exp = expansions[exi]
        if exp.skillLevel and exp.skillLevel > 0 then
            return exp.skillLevel, exp.maxSkillLevel or 0, exp.name
        end
    end
    local first = expansions[1]
    return first.skillLevel or 0, first.maxSkillLevel or 0, first.name
end

function PUI.FormatValueMax(current, maximum, color)
    if not current or not maximum or maximum <= 0 then return PUI.TextRoleMarkup("Bright") .. "--|r" end
    return format("|cff%02x%02x%02x%d|r %s/|r |cff%02x%02x%02x%d|r",
        color[1]*255, color[2]*255, color[3]*255, current,
        PUI.TextRoleMarkup("Bright"),
        color[1]*255, color[2]*255, color[3]*255, maximum)
end

function PUI.FormatSkill(curSkill, maxSkill)
    if not curSkill or not maxSkill or maxSkill <= 0 then return PUI.TextRoleMarkup("Bright") .. "--|r" end
    local r, g, b
    if curSkill >= maxSkill then
        r, g, b = PUI.ProgressRgb("complete")
    elseif curSkill > 0 then
        r, g, b = PUI.ProgressRgb("partial")
    else
        r, g, b = PUI.ProgressRgb("neutral")
    end
    return PUI.FormatValueMax(curSkill, maxSkill, { r, g, b })
end

---Format knowledge as "Current / Max". Current = spent + unspent; Max = maxPoints from spec tree.
function PUI.FormatKnowledge(kd)
    if not kd then return PUI.TextRoleMarkup("Bright") .. "--|r" end
    local spent = kd.spentPoints or 0
    local maxPts = kd.maxPoints or 0
    local unspent = kd.unspentPoints or 0
    local current = spent + unspent
    if current <= 0 and (not maxPts or maxPts <= 0) then return PUI.TextRoleMarkup("Bright") .. "--|r" end
    local displayMax = (maxPts and maxPts > 0) and maxPts or nil
    local r, g, b
    if unspent > 0 then
        r, g, b = PUI.ProgressRgb("partial")
    elseif displayMax and current >= displayMax then
        r, g, b = PUI.ProgressRgb("complete")
    else
        r, g, b = PUI.ProgressRgb("neutral")
    end
    local color = { r, g, b }
    if displayMax then
        return PUI.FormatValueMax(current, displayMax, color)
    end
    return format("|cff%02x%02x%02x%d|r %s/|r %s--|r",
        color[1]*255, color[2]*255, color[3]*255, current,
        PUI.TextRoleMarkup("Bright"), PUI.TextRoleMarkup("Dim"))
end

--- True when char.professions[1|2] has a learned primary profession (matches DrawProfessionLine / DataService).
function PUI.CharacterHasPrimaryProfession(char)
    if not char then return false end
    if char.professions then
        for pi = 1, 2 do
            local prof = char.professions[pi]
            if prof then
                local nm = prof.name
                if nm and ((issecretvalue and issecretvalue(nm)) or nm ~= "") then
                    if issecretvalue and issecretvalue(nm) then
                        if prof.skillLine or prof.skillLineID then return true end
                    else
                        return true
                    end
                elseif prof.skillLine or prof.skillLineID then
                    return true
                end
            end
        end
    end
    -- Fallback: check preserved expansion / discovered skill line data
    if char.professionExpansions then
        for profName in pairs(char.professionExpansions) do
            if profName ~= "Cooking" and profName ~= "Fishing" and profName ~= "Archaeology" and profName ~= "_legacy" then
                return true
            end
        end
    end
    if char.discoveredSkillLines then
        for profName in pairs(char.discoveredSkillLines) do
            if profName ~= "Cooking" and profName ~= "Fishing" and profName ~= "Archaeology" and profName ~= "_legacy" then
                return true
            end
        end
    end
    return false
end

--- Get or dynamically recover profession data for slot 1 or 2.
--- Handles live API queries for the current player and self-healing for alts.
function PUI.GetCharacterProfessionForSlot(char, slotIndex, isCurrent)
    if not char then return nil end
    local profs = char.professions
    if profs and profs[slotIndex] and profs[slotIndex].name and profs[slotIndex].name ~= "" then
        return profs[slotIndex]
    end

    -- 1. Live player fallback
    if isCurrent and GetProfessions and GetProfessionInfo then
        local p1, p2 = GetProfessions()
        local pIdx = (slotIndex == 1) and p1 or p2
        if pIdx then
            local name, icon, rank, maxRank, _, _, skillLine = GetProfessionInfo(pIdx)
            if name and name ~= "" then
                local liveEntry = {
                    name = name,
                    icon = icon,
                    rank = rank,
                    maxRank = maxRank,
                    skill = rank,
                    maxSkill = maxRank,
                    skillLine = skillLine,
                    index = pIdx,
                }
                if not char.professions then char.professions = {} end
                char.professions[slotIndex] = liveEntry
                return liveEntry
            end
        end
    end

    -- 2. Self-heal via WarbandNexus:HealCharacterProfessions
    if WarbandNexus and WarbandNexus.HealCharacterProfessions then
        WarbandNexus:HealCharacterProfessions(char)
        if char.professions and char.professions[slotIndex] and char.professions[slotIndex].name and char.professions[slotIndex].name ~= "" then
            return char.professions[slotIndex]
        end
    end

    return nil
end

--- Count roster entries with saved primary profession slots (subtitle / empty-state hints).
function PUI.CountCharsWithProfessionData(charLists)
    local n = 0
    if not charLists then return n end
    for li = 1, #charLists do
        local list = charLists[li]
        if list then
            for ci = 1, #list do
                if PUI.CharacterHasPrimaryProfession(list[ci]) then
                    n = n + 1
                end
            end
        end
    end
    return n
end

--- First-visit defaults: match Characters tab (Favorites + Characters open; Untracked closed).
function PUI.EnsureProfessionsSectionExpandDefaults(profile)
    if not profile then return end
    if not profile.ui then profile.ui = {} end
    if profile.ui.profFavoritesExpanded == nil then
        profile.ui.profFavoritesExpanded = true
    end
    if profile.ui.profCharactersExpanded == nil then
        profile.ui.profCharactersExpanded = true
    end
    if profile.ui.profUntrackedExpanded == nil then
        profile.ui.profUntrackedExpanded = false
    end
end

--- True when at least one Professions tab section will paint character rows this draw.
function PUI.AnyProfessionsSectionExpanded(profile, customGroupsOrdered)
    if not profile then return false end
    local ui = profile.ui or {}
    if ui.profFavoritesExpanded ~= false then return true end
    if ui.profCharactersExpanded ~= false then return true end
    if ui.profUntrackedExpanded == true then return true end
    local ge = profile.characterGroupExpanded
    if ge and customGroupsOrdered then
        for gci = 1, #customGroupsOrdered do
            local gid = customGroupsOrdered[gci] and customGroupsOrdered[gci].id
            if gid and ge[gid] == true then return true end
        end
    end
    return false
end

function PUI.ProfessionSlotCanOpen(isCurrent, prof)
    if not isCurrent or not prof then return false end
    local nm = prof.name
    if nm and ((issecretvalue and issecretvalue(nm)) or nm ~= "") then
        if issecretvalue and issecretvalue(nm) then
            return (prof.skillLine or prof.skillLineID) and true or false
        end
        return true
    end
    return (prof.skillLine or prof.skillLineID) and true or false
end

function PUI.BuildProfessionOpenTooltip(isCurrent, prof)
    if not prof or not PUI.ProfessionSlotCanOpen(isCurrent, prof) then
        if prof and prof.name and prof.name ~= "" and not isCurrent then
            return (ns.L and ns.L["GEAR_NO_PREVIEW_HINT"]) or "Log in on this character to refresh the appearance preview."
        end
        return (ns.L and ns.L["NO_PROFESSION"]) or "No Profession"
    end
    local base = (ns.L and ns.L["PROF_OPEN_RECIPE_TOOLTIP"]) or "Open this profession's recipe list"
    local nm = prof.name
    if not (issecretvalue and issecretvalue(nm)) and nm and nm ~= "" then
        return nm .. " - " .. base
    end
    return base
end

function PUI.ResolveOpenTradeSkillID(prof)
    if not prof then return nil end
    if prof.skillLine and prof.skillLine > 0 then return prof.skillLine end
    if prof.skillLineID and prof.skillLineID > 0 then return prof.skillLineID end
    return nil
end

function PUI.IsSameProfessionWindowOpen(prof)
    if not prof or not C_TradeSkillUI or not C_TradeSkillUI.IsTradeSkillReady then return false end
    local readyOk, ready = pcall(C_TradeSkillUI.IsTradeSkillReady)
    if not readyOk or not ready then return false end
    local targetID = PUI.ResolveOpenTradeSkillID(prof)
    if not targetID or not C_TradeSkillUI.GetProfessionChildSkillLineID then return false end
    local slOk, openID = pcall(C_TradeSkillUI.GetProfessionChildSkillLineID)
    if not slOk or not openID or openID <= 0 then return false end
    if openID == targetID then return true end
    -- OpenTradeSkill may use parent skill line while the window reports child line.
    if C_TradeSkillUI.GetProfessionInfoBySkillLineID then
        local piOk, profInfo = pcall(C_TradeSkillUI.GetProfessionInfoBySkillLineID, openID)
        if piOk and profInfo then
            -- ProfessionInfo: professionID = this skill line, parentProfessionID = its parent
            -- (no skillLineID / parentSkillLineID fields; Blizzard_ProfessionsFrame.lua, 12.1.5).
            local parentSL = profInfo.parentProfessionID or profInfo.professionID
            if parentSL and parentSL == targetID then return true end
        end
        local tgtOk, tgtInfo = pcall(C_TradeSkillUI.GetProfessionInfoBySkillLineID, targetID)
        if tgtOk and tgtInfo and tgtInfo.professionID and tgtInfo.professionID == openID then
            return true
        end
    end
    return false
end

function PUI.OpenProfessionSlot(prof)
    if InCombatLockdown() or not prof then return end
    if PUI.IsSameProfessionWindowOpen(prof) then return end
    if C_TradeSkillUI and C_TradeSkillUI.OpenTradeSkill then
        if prof.skillLine then
            C_TradeSkillUI.OpenTradeSkill(prof.skillLine)
        elseif prof.skillLineID then
            C_TradeSkillUI.OpenTradeSkill(prof.skillLineID)
        else
            ToggleProfessionsBook()
        end
    else
        ToggleProfessionsBook()
    end
end

-- Shared row-widget scripts: per-row data rides on the frame (_wn* fields set at paint), so each
-- repaint re-binds one function instead of allocating a closure per row.
function PUI.OnProfTooltipLeave()
    if HideTooltip then HideTooltip() end
end

function PUI.OnProfOpenButtonEnter(self)
    if ShowTooltip then ShowTooltip(self, { type = "custom", title = self._wnOpenTipTitle, lines = {} }) end
end

function PUI.OnProfFavStarClick() end

function PUI.OnProfFavStarEnter(self)
    if ShowTooltip then
        ShowTooltip(self, { type = "custom", lines = {}, title = (ns.L and ns.L["FAVORITE_EDIT_ON_CHARACTER_TAB"])
            or "Change favorites on the Character tab." })
    end
end

function PUI.OnProfRowEnter(self) self:SetAlpha(0.9) end

function PUI.OnProfRowLeave(self) self:SetAlpha(1) end

function PUI.OnProfSecondaryHitEnter(self)
    if ShowTooltip then
        ShowTooltip(self, PUI.BuildForeverProfessionTooltip(self._wnSecCharKey, self._wnSecProf, self._wnSecSkill, self._wnSecMaxSkill))
    end
end

function PUI.SetProfessionOpenButtonState(btn, enabled, tooltipTitle)
    if not btn then return end
    btn:Show()
    btn:EnableMouse(true)
    local openText = (ns.L and ns.L["PROF_OPEN_RECIPE"]) or "Open"
    PUI.SetProfessionPanelButtonLabel(btn, openText)
    if btn._wnBlizzardButton then
        if enabled then
            btn:Enable()
        else
            btn:Disable()
        end
        btn:SetAlpha(1)
    elseif enabled then
        btn:Enable()
        btn:SetAlpha(1)
        if btn.label then ns.UI_SetTextColorRole(btn.label, "Bright") end
    else
        btn:Disable()
        btn:SetAlpha(0.45)
        if btn.label then ns.UI_SetTextColorRole(btn.label, "Dim") end
    end
    btn._wnOpenTipTitle = tooltipTitle or ((ns.L and ns.L["PROF_OPEN_RECIPE_TOOLTIP"]) or "Open recipe list")
    btn:SetScript("OnEnter", PUI.OnProfOpenButtonEnter)
    btn:SetScript("OnLeave", PUI.OnProfTooltipLeave)
end

function PUI.WireProfessionLineOpenButton(row, prof, lineIndex, centerY, isCurrent)
    local p = "l" .. lineIndex
    local FactRow = ns.UI and ns.UI.Factory
    local useBlizz = PUI.ProfUseBlizzardChrome()
    local btnH = useBlizz and PROFESSION_PANEL_BTN_H or 18
    if not row[p .. "Btn"] then
        local btn = FactRow and FactRow:CreateButton(row, PUI.ColWidth("open"), btnH, not useBlizz)
        if not btn then
            btn = CreateFrame("Button", nil, row)
            btn:SetSize(PUI.ColWidth("open"), btnH)
        end
        if useBlizz then
            PUI.SetProfessionPanelButtonLabel(btn, (ns.L and ns.L["PROF_OPEN_RECIPE"]) or "Open")
        else
            if PUI.ApplyProfChrome then
                PUI.ApplyProfChrome(btn, PUI.ChromeBackdrop(), PUI.ChromeBorder(0.5))
            end
            btn.label = FontManager:CreateFontString(btn, "small", "OVERLAY")
            btn.label:SetPoint("CENTER", 0, 0)
        end
        if btn._wnBlizzardButton then
            if ns.UI_NormalizeBlizzardButtonChrome then
                ns.UI_NormalizeBlizzardButtonChrome(btn)
            end
        elseif ns.UI.Factory and ns.UI.Factory.ApplyHighlight then
            ns.UI.Factory:ApplyHighlight(btn)
        end
        row[p .. "Btn"] = btn
    end
    local btn = row[p .. "Btn"]
    PUI.AnchorCellInColumn(btn, "open", row, centerY, "CENTER")
    local canOpen = PUI.ProfessionSlotCanOpen(isCurrent, prof)
    PUI.SetProfessionOpenButtonState(btn, canOpen, PUI.BuildProfessionOpenTooltip(isCurrent, prof))
    if canOpen then
        local capturedProf = prof
        btn:SetScript("OnClick", function()
            PUI.OpenProfessionSlot(capturedProf)
        end)
    else
        btn:SetScript("OnClick", nil)
    end
    btn:Show()
end

function PUI.FormatProgressPair(entry)
    if not entry then return PUI.TextRoleMarkup("Bright") .. "--|r" end
    local current = tonumber(entry.current or 0) or 0
    local total = tonumber(entry.total or 0) or 0
    if total <= 0 then return PUI.TextRoleMarkup("Bright") .. "--|r" end
    if current > total then current = total end
    local kind = (current >= total) and "complete" or "neutral"
    local r, g, b = PUI.ProgressRgb(kind)
    return format("|cff%02x%02x%02x%d / %d|r", r * 255, g * 255, b * 255, current, total)
end

-- COLUMN SORT: FLAT LIST BUILDER & COMPARATOR
-- Placed after all helper functions to ensure PUI.GetExpansionFilter,
-- PUI.GetSkillLineIDForFilter, PUI.GetCurrentExpansionSkill are in scope.

-- Extracts the best (max across both professions) sortable numeric value for a character.
function PUI.GetCharSortValue(char, col)
    if col == "name" then return nil end
    if FOREVER_SECONDARY_KEY_SET[col] then
        return (PUI.GetForeverSecondarySkill(char, col)) or -1
    end

    local filter = PUI.GetExpansionFilter()
    local bestVal = -999999999
    local CONC_PER_SEC = 10 / 3600

    local PROGRESS_KEY_MAP = {
        firstCraft = "firstCraft", uniques = "uniques", treatise = "treatise",
        weeklyQuest = "weeklyQuest", treasure = "treasure", gathering = "gathering",
        catchUp = "catchUp",
    }

    for profIdx = 1, 2 do
        local prof = PUI.GetCharacterProfessionForSlot and PUI.GetCharacterProfessionForSlot(char, profIdx, false) or (char.professions and char.professions[profIdx])
        local profName = prof and prof.name
        if profName then
            local val = -1
            local slID = PUI.GetSkillLineIDForFilter(char, profName)

            if col == "profName" then
                if issecretvalue and issecretvalue(profName) then
                    val = 0
                else
                    val = profName:lower():byte() or 0
                end
            elseif col == "skill" then
                local cs, ms = PUI.GetCurrentExpansionSkill(char, profName)
                cs = cs or 0; ms = ms or 0
                val = ms > 0 and (cs / ms) or -1
            elseif col == "conc" or col == "recharge" then
                local concData = PUI.GetCharacterConcentration(char, profName, slID)
                if concData and concData.max and concData.max > 0 then
                    local est = concData.current or 0
                    if WarbandNexus.GetEstimatedConcentration then
                        local ok, v = pcall(WarbandNexus.GetEstimatedConcentration, WarbandNexus, concData)
                        if ok and type(v) == "number" then est = v end
                    end
                    if col == "conc" then
                        val = est / concData.max
                    elseif est >= concData.max then
                        val = 0
                    else
                        val = (concData.max - est) / CONC_PER_SEC
                    end
                else
                    val = col == "recharge" and 999999999 or -1
                end
            elseif col == "knowledge" then
                local kd = slID and char.knowledgeData and char.knowledgeData[slID]
                if not kd and filter == "All" then kd = char.knowledgeData and char.knowledgeData[profName] end
                if kd then
                    local cur = (kd.spentPoints or 0) + (kd.unspentPoints or 0)
                    local mx = kd.maxPoints or 0
                    val = mx > 0 and (cur / mx) or -1
                end
            elseif col == "moxie" then
                local charKey = GetCharKey(char)
                local moxieCurrencyID = slID and MIDNIGHT_MOXIE_CURRENCY[slID]
                if charKey and moxieCurrencyID and WarbandNexus.GetCurrencyData then
                    local moxieData = WarbandNexus:GetCurrencyData(moxieCurrencyID, charKey)
                    val = (moxieData and (moxieData.quantity or moxieData.value)) or 0
                end
            elseif col == "cooldowns" then
                local charKey = GetCharKey(char)
                if charKey and slID then
                    local charData = ns.db and ns.db.global and ns.db.global.characters and ns.db.global.characters[charKey]
                    local cdTable = charData and charData.professionCooldowns and charData.professionCooldowns[slID]
                    if cdTable then
                        local ready, total = 0, 0
                        local now = time()
                        for _, info in pairs(cdTable) do
                            total = total + 1
                            if (info.cooldownEnd or 0) <= now then ready = ready + 1 end
                        end
                        val = total > 0 and (ready / total) or -1
                    end
                end
            elseif col == "recipes" then
                local recipeData = slID and char.recipes and char.recipes[slID]
                local fk, ft
                if IS_FOREVER then fk, ft = PUI.GetForeverRecipeCounts(GetCharKey(char), prof) end
                if ft then
                    val = (fk or 0) / ft
                elseif recipeData and (recipeData.totalCount or 0) > 0 then
                    val = (recipeData.knownCount or 0) / recipeData.totalCount
                end
            elseif PROGRESS_KEY_MAP[col] then
                local progressData = ns.GetCharacterWeeklyKnowledge and ns.GetCharacterWeeklyKnowledge(char, slID)
                if not progressData then
                    if slID and char.professionData and char.professionData.bySkillLine and char.professionData.bySkillLine[slID] then
                        progressData = char.professionData.bySkillLine[slID].weeklyKnowledge
                    elseif slID and char.professionWeeklyKnowledge then
                        progressData = char.professionWeeklyKnowledge[slID]
                    end
                    if progressData and ns.ProfessionService and ns.ProfessionService.SanitizeWeeklyKnowledgeProgress then
                        progressData = ns.ProfessionService:SanitizeWeeklyKnowledgeProgress(progressData)
                    end
                end
                local pd = progressData and progressData[PROGRESS_KEY_MAP[col]]
                if pd then
                    local cur = tonumber(pd.current or 0) or 0
                    local tot = tonumber(pd.total or 0) or 0
                    val = tot > 0 and (cur / tot) or -1
                end
            end

            bestVal = max(bestVal, val)
        end
    end

    return bestVal
end

-- Returns a character comparator for sorting within sections by column header.
-- pcall-protected so table.sort never aborts on data edge cases.
function PUI.GetColumnSortCharComparator()
    local state = PUI.GetColumnSortState()
    if not state or not state.col then return nil end

    local col = state.col
    local isAsc = (state.dir == "asc")

    local function SafeCompare(a, b)
        if col == "name" then
            local nameA = SafeLower(a.name)
            local nameB = SafeLower(b.name)
            if nameA ~= nameB then
                if isAsc then return nameA < nameB else return nameA > nameB end
            end
            return false
        end

        local valA = (a._wnProfSortKey ~= nil) and a._wnProfSortKey or PUI.GetCharSortValue(a, col) or -999999999
        local valB = (b._wnProfSortKey ~= nil) and b._wnProfSortKey or PUI.GetCharSortValue(b, col) or -999999999

        if valA ~= valB then
            if isAsc then return valA < valB else return valA > valB end
        end
        if (a.level or 0) ~= (b.level or 0) then return (a.level or 0) > (b.level or 0) end
        return PUI.CompareCharNameLower(a, b)
    end

    return function(a, b)
        local ok, result = pcall(SafeCompare, a, b)
        if ok then return result end
        return false
    end
end

-- DRAW TAB

local PROF_STRETCH_RELAYOUT_OPTS = {
    rowsKey = "_wnProfNestedRows",
    rowHeight = ROW_HEIGHT,
    yOffsetKey = "_wnYOffset",
    sideMargin = 0,
}

function PUI.ProfessionStretchRelayoutOpts(scrollChild)
    local opts = PROF_STRETCH_RELAYOUT_OPTS
    if scrollChild and scrollChild._wnProfSectionContents then
        opts = {
            rowsKey = PROF_STRETCH_RELAYOUT_OPTS.rowsKey,
            sections = scrollChild._wnProfSectionContents,
            rowHeight = PROF_STRETCH_RELAYOUT_OPTS.rowHeight,
            yOffsetKey = PROF_STRETCH_RELAYOUT_OPTS.yOffsetKey,
            sideMargin = PROF_STRETCH_RELAYOUT_OPTS.sideMargin,
        }
    end
    return opts
end

function PUI.RefreshVisibleProfessionRowGradients(scrollChild)
    if scrollChild and scrollChild._wnProfNestedRows and ns.UI_RefreshRegisteredRowGradients then
        ns.UI_RefreshRegisteredRowGradients(scrollChild._wnProfNestedRows)
    end
end

--- Re-anchor section bodies under headers without inflating collapsed sections (stretch helper used full _wnSectionFullH).
function PUI.RelayoutProfessionSectionBodies(scrollChild)
    local sections = scrollChild and scrollChild._wnProfSectionContents
    if not sections then return end
    for si = 1, #sections do
        local cf = sections[si]
        local hdr = cf and cf._wnAnchorHeader
        if cf and hdr then
            cf:ClearAllPoints()
            cf:SetPoint("TOPLEFT", hdr, "BOTTOMLEFT", 0, 0)
            cf:SetPoint("TOPRIGHT", hdr, "BOTTOMRIGHT", 0, 0)
            local paintH = 0.1
            if cf._wnProfSectionPaintExpanded ~= false then
                paintH = math.max(0.1, cf._wnSectionFullH or cf._wnProfRunningYOffset or 0.1)
                cf:Show()
            else
                cf:Hide()
            end
            cf:SetHeight(paintH)
        end
    end
end

function PUI.RelayoutProfessionRowWidths(scrollChild)
    if not scrollChild then return end
    local bodyW = scrollChild._wnProfStackWidth or scrollChild._wnProfBodyWidth
    local rows = scrollChild._wnProfNestedRows
    if rows then
        local rowH = ROW_HEIGHT
        local yKey = "_wnYOffset"
        for ri = 1, #rows do
            local row = rows[ri]
            if row and row:IsShown() then
                local rowParent = row:GetParent()
                if rowParent then
                    local yOff = row[yKey] or 0
                    row:ClearAllPoints()
                    if rowH and row.SetHeight then
                        row:SetHeight(rowH)
                    end
                    row:SetPoint("TOPLEFT", rowParent, "TOPLEFT", 0, -yOff)
                    if bodyW and bodyW > 0 then
                        row:SetWidth(bodyW)
                        row._wnRowPaintWidth = bodyW
                    elseif rowParent.GetWidth then
                        local pw = rowParent:GetWidth()
                        if pw and pw > 0 then
                            row:SetWidth(pw)
                            row._wnRowPaintWidth = pw
                        end
                    end
                    if row.SetClipsChildren then
                        row:SetClipsChildren(false)
                    end
                    if row.bg and row.bg.SetAllPoints then
                        row.bg:SetAllPoints()
                    end
                    if row._wnGradientRefresh then
                        pcall(row._wnGradientRefresh)
                    end
                end
            end
        end
    end
    PUI.RelayoutProfessionSectionBodies(scrollChild)
    -- Do NOT call _wnProfRelayoutSectionStack here: UI_SyncMainTabScrollChrome -> SetHorizontalScroll
    -- re-enters UI_RelayoutProfessionRowWidths and causes stack overflow (UI.lua h-scroll hook).
end
ns.UI_RelayoutProfessionRowWidths = PUI.RelayoutProfessionRowWidths

function PUI.ResolveProfessionColumnHeaderInnerWidth(mf, scrollChild, bodyWidth)
    local w = tonumber(bodyWidth) or 0
    if mf and mf.scroll and mf.scroll.GetWidth then
        local sw = mf.scroll:GetWidth()
        if sw and sw > 1 then
            w = math.max(w, sw)
        end
    end
    if scrollChild and scrollChild.GetWidth then
        local scw = scrollChild:GetWidth()
        if scw and scw > 1 then
            w = math.max(w, scw)
        end
    end
    if ns.ComputeProfessionsGridWidth then
        w = math.max(w, ns.ComputeProfessionsGridWidth())
    end
    return math.max(1, w)
end

--- Inner stack width after symmetric tab side insets (header/sections anchor at contentSide).
function PUI.ProfessionStackBodyWidth(scrollPaintW, contentSide)
    local side = contentSide or SIDE_MARGIN
    return math.max(1, (tonumber(scrollPaintW) or 1) - 2 * side)
end

function PUI.EnsureProfessionColumnHeaderStrip(mf, scrollChild, bodyWidth)
    if not mf or not scrollChild then return end
    local clip = mf.columnHeaderClip
    if clip then
        clip:SetHeight(1)
        clip:Hide()
    end
    local colHeaderRow = scrollChild._wnProfColHeaderRow
    if not colHeaderRow then return end
    PUI.ReattachProfessionColumnHeaderBar(colHeaderRow, scrollChild)
    local stackW = bodyWidth or scrollChild._wnProfStackWidth or scrollChild._wnProfBodyWidth
    local side = scrollChild._wnProfContentSide or SIDE_MARGIN
    local paintW = PUI.ResolveProfessionColumnHeaderInnerWidth(mf, scrollChild, stackW)
    local barW = PUI.ProfessionStackBodyWidth(paintW, side)
    local scrollTopY = (ns.UI_GetTabColumnHeaderScrollTop and ns.UI_GetTabColumnHeaderScrollTop()) or 0
    colHeaderRow:ClearAllPoints()
    colHeaderRow:SetPoint("TOPLEFT", scrollChild, "TOPLEFT", side, -scrollTopY)
    if colHeaderRow.SetWidth then
        colHeaderRow:SetWidth(math.max(1, barW))
    end
end

--- Live viewport resize: stretch rows + gradients only (no PopulateContent mid-drag).
function PUI.ProfessionsBodyWidthFromViewport(contentWidth, scrollChild)
    local side = (scrollChild and scrollChild._wnProfContentSide)
        or (ns.UI_GetTabSideMargin and ns.UI_GetTabSideMargin())
        or SIDE_MARGIN
    if contentWidth and contentWidth > 0 then
        return math.max(200, contentWidth - side * 2)
    end
    return nil
end

function PUI.ScheduleProfessionViewportRelayout(mf, scrollChild, contentWidth)
    if not mf or mf.currentTab ~= "professions" or not scrollChild then return end
    local bodyW = PUI.ProfessionsBodyWidthFromViewport(contentWidth, scrollChild)
    local paintW
    if bodyW and bodyW > 0 then
        cachedRowWidth = bodyW
        PUI.InvalidateProfessionColumnLayout()
        scrollChild._wnProfBodyWidth = bodyW
        paintW = PUI.ResolveProfessionColumnHeaderInnerWidth(mf, scrollChild, bodyW)
        local side = scrollChild._wnProfContentSide or SIDE_MARGIN
        scrollChild._wnProfStackWidth = PUI.ProfessionStackBodyWidth(paintW, side)
    elseif mf and ns.UI_GetMainTabViewportWidth then
        local vp = ns.UI_GetMainTabViewportWidth(mf)
        if vp and vp > 0 then
            cachedRowWidth = vp
            PUI.InvalidateProfessionColumnLayout()
            paintW = PUI.ResolveProfessionColumnHeaderInnerWidth(mf, scrollChild, vp)
            local side = scrollChild._wnProfContentSide or SIDE_MARGIN
            scrollChild._wnProfStackWidth = PUI.ProfessionStackBodyWidth(paintW, side)
        end
    end
    PUI.EnsureProfessionColumnHeaderStrip(mf, scrollChild, bodyW)
    PUI.RelayoutProfessionRowWidths(scrollChild)
    if scrollChild._wnProfRelayoutSectionStack then
        scrollChild._wnProfRelayoutSectionStack()
    end
end

function PUI.DebounceProfessionRowGradientRefresh(mf)
    if not mf or mf.currentTab ~= "professions" then return end
    local sc = mf.scrollChild
    if not sc then return end
    -- 50ms throttle: one pending relayout at a time. C_Timer.After returned no handle, so the old
    -- cancel never ran and every scroll event queued its own full row relayout (2026-10-22); a
    -- cancel-and-restart debounce would instead leave rows unlaid out during a long drag.
    if sc._wnProfGradScrollTimer then return end
    if C_Timer and C_Timer.NewTimer then
        sc._wnProfGradScrollTimer = C_Timer.NewTimer(0.05, function()
            sc._wnProfGradScrollTimer = nil
            if mf.currentTab == "professions" then
                PUI.RelayoutProfessionRowWidths(sc)
                PUI.RefreshVisibleProfessionRowGradients(sc)
            end
        end)
    else
        PUI.RefreshVisibleProfessionRowGradients(sc)
    end
end

function PUI.EnsureProfessionRowGradientScrollHook(mf)
    if not mf or not mf.scroll or mf.scroll._wnProfGradScrollHook then return end
    mf.scroll._wnProfGradScrollHook = true
    -- ScrollFrame exposes OnVerticalScroll, not OnScroll (see UI.lua main scroll setup).
    local ok = pcall(function()
        mf.scroll:HookScript("OnVerticalScroll", function()
            PUI.DebounceProfessionRowGradientRefresh(mf)
        end)
    end)
    if not ok and IsDebugModeEnabled and IsDebugModeEnabled() then
        DebugPrint("|cffff9900[ProfessionsUI]|r OnVerticalScroll hook skipped for gradient refresh")
    end
end

ns.UI_DebounceProfessionRowGradientRefresh = PUI.DebounceProfessionRowGradientRefresh

function WarbandNexus:DrawProfessionRow(parent, char, index, width, yOffset, currentPlayerKey, existingRow)
    local row = existingRow or AcquireProfessionRow(parent)
    row._wnYOffset = yOffset
    row:ClearAllPoints()
    row:SetHeight(ROW_HEIGHT)
    -- Row chrome spans full grid width (PvE pveGridW parity); viewport narrower -> horizontal scroll.
    row:SetPoint("TOPLEFT", parent, "TOPLEFT", 0, -yOffset)
    row:SetWidth(width)
    if row.SetClipsChildren then
        row:SetClipsChildren(false)
    end
    row:EnableMouse(true)
    row:SetAlpha(1)
    if row.anim then row.anim:Stop() end
    row._wnRowPaintWidth = width
    ns.UI.Factory:ApplyRowBackground(row, index)
    if row.bg and row.bg.SetAllPoints then
        row.bg:SetAllPoints()
    end

    local charKey = GetCharKey(char)
    local isCurrent = (charKey == currentPlayerKey)
    ns.UI.Factory:ApplyOnlineCharacterHighlight(row, isCurrent)
    local isFavorite = ns.CharacterService and ns.CharacterService:IsFavoriteCharacter(WarbandNexus, charKey)

    -- FAVORITE STAR (own column, left of class icon): every row shows its star, on or off, read-only
    -- like the PvE tab; favorites change on the Character tab. Hiding non-favorites left the column
    -- empty (2026-12-07).
    local favColW = PUI.ColWidth("favIcon")
    if not row.favBtn and ns.UI_CreateFavoriteButton then
        row.favBtn = ns.UI_CreateFavoriteButton(row, charKey, isFavorite == true, favColW, "CENTER", 0, 0, function()
            return isFavorite == true
        end)
    end
    if row.favBtn then
        row.favBtn.charKey = charKey
        row.favBtn:SetSize(favColW, favColW)
        row.favBtn:SetChecked(isFavorite == true)
        row.favBtn:SetScript("OnClick", PUI.OnProfFavStarClick)
        row.favBtn:SetScript("OnEnter", PUI.OnProfFavStarEnter)
        row.favBtn:SetScript("OnLeave", PUI.OnProfTooltipLeave)
        row.favBtn:ClearAllPoints()
        row.favBtn:SetPoint("CENTER", row, "LEFT", PUI.ColCenterX("favIcon"), 0)
        row.favBtn:Show()
    end

    -- CLASS ICON (vertically centered in row, same size as Characters tab)
    local classSize = PUI.ColWidth("classIcon")
    local classCenterX = PUI.ColCenterX("classIcon")
    if not row.classIcon then
        local CreateClassIcon = ns.UI_CreateClassIcon
        if CreateClassIcon and char.classFile then
            row.classIcon = CreateClassIcon(row, char.classFile, classSize, "CENTER", classCenterX, 0)
        end
    end
    if row.classIcon then
        row.classIcon:SetSize(classSize, classSize)
        row.classIcon:ClearAllPoints()
        row.classIcon:SetPoint("CENTER", row, "LEFT", classCenterX, 0)
        if char.classFile then
            ns.UI_ApplyClassIconTexture(row.classIcon, char.classFile)
            row.classIcon:Show()
        else row.classIcon:Hide() end
    end

    -- NAME COLUMN (name + realm stacked; block vertically centered in row)
    local nameX = PUI.ColOffset("name")
    local nameW = PUI.ColWidth("name")

    -- Name + realm subline + class gradient: shared roster identity (same look as the Characters tab).
    if ns.UI_ApplyCharacterRowIdentity then
        ns.UI_ApplyCharacterRowIdentity(row, char, nameX, nameW)
    end

    if row.openBtn then
        row.openBtn:Hide()
        row.openBtn:SetScript("OnClick", nil)
        row.openBtn:SetScript("OnEnter", nil)
        row.openBtn:SetScript("OnLeave", nil)
    end

    -- Identity gradient (thunk set by UI_ApplyCharacterRowIdentity) once the row has its final width.
    if row._wnGradientRefresh then
        row._wnGradientRefresh()
    end

    -- PROFESSION LINES (per-line Open in the open column)
    local prof1 = PUI.GetCharacterProfessionForSlot and PUI.GetCharacterProfessionForSlot(char, 1, isCurrent) or (char.professions and char.professions[1])
    local prof2 = PUI.GetCharacterProfessionForSlot and PUI.GetCharacterProfessionForSlot(char, 2, isCurrent) or (char.professions and char.professions[2])
    self:DrawProfessionLine(row, char, prof1, 1, LINE1_Y, isCurrent)
    self:DrawProfessionLine(row, char, prof2, 2, LINE2_Y, isCurrent)
    PUI.DrawSecondaryProfessionCells(row, char)

    if row._wnProfMidRule then
        row._wnProfMidRule:Hide()
    end

    PUI.ApplyProfessionColumnDividers(row, ROW_HEIGHT)

    -- Row hover
    row:SetScript("OnEnter", PUI.OnProfRowEnter)
    row:SetScript("OnLeave", PUI.OnProfRowLeave)

    row._wnCharKey = charKey
    row._wnProfPaintCtx = {
        sectionParent = parent,
        yOffset = yOffset,
        rowIndex = index,
        width = width,
        currentPlayerKey = currentPlayerKey,
    }

    return yOffset + ROW_HEIGHT + (PUI.GetLayout().betweenRows or 0), row
end

--- Secondary skills (Forever): one column per skill, one cell per character on the row midline
--- (like the name / class icon), since they do not belong to either primary profession band.
function PUI.DrawSecondaryProfessionCells(row, char)
    for i = 1, #FOREVER_SECONDARY_KEYS do
        local key = FOREVER_SECONDARY_KEYS[i]
        local field = "sec_" .. key
        local fs = row[field]
        if not fs then
            fs = FontManager:CreateFontString(row, DATA_FONT, "OVERLAY")
            fs:SetJustifyH("CENTER")
            if fs.SetJustifyV then fs:SetJustifyV("MIDDLE") end
            fs:SetMaxLines(1)
            row[field] = fs
        end
        if PUI.IsColumnVisible(key) then
            local skill, maxSkill = PUI.GetForeverSecondarySkill(char, key)
            local skillUps = skill and PUI.GetForeverSkillUpCount(GetCharKey(char), char.professions[key]) or nil
            fs:SetWidth(PUI.ColWidth(key))
            PUI.AnchorCellInColumn(fs, key, row, 0, "CENTER")
            fs:SetText(skill and PUI.FormatForeverSkill(skill, maxSkill, skillUps) or (PUI.TextRoleMarkup("Dim") .. "--|r"))
            fs:Show()
            local hit = PUI.AcquireColumnHitFrame(row, field .. "Hit", key, 0)
            hit:SetHeight(ROW_HEIGHT)
            if skill then
                hit._wnSecCharKey = GetCharKey(char)
                hit._wnSecProf = char.professions[key]
                hit._wnSecSkill = skill
                hit._wnSecMaxSkill = maxSkill
                hit:SetScript("OnEnter", PUI.OnProfSecondaryHitEnter)
                hit:SetScript("OnLeave", PUI.OnProfTooltipLeave)
            else
                hit:Hide()
            end
        else
            fs:Hide()
            if row[field .. "Hit"] then row[field .. "Hit"]:Hide() end
        end
    end
end

-- COLUMN TOOLTIP HIT-FRAME HELPER
-- Creates an invisible button over a column area for mouse-over tooltips.
-- Reuses frames across redraws via row[key].

function PUI.AcquireColumnHitFrame(row, key, colKey, centerY)
    local FactHit = ns.UI and ns.UI.Factory
    local frame = row[key]
    if not frame then
        local colW = PUI.ColWidth(colKey)
        if FactHit and FactHit.CreateButton then
            frame = FactHit:CreateButton(row, colW, PROF_BAND_HEIGHT, true)
        end
        if not frame then
            frame = CreateFrame("Button", nil, row)
            frame:SetSize(colW, PROF_BAND_HEIGHT)
        end
        frame:SetFrameLevel(row:GetFrameLevel() + 3)
        frame:EnableMouse(true)
        row[key] = frame
    end
    frame:SetSize(PUI.ColWidth(colKey), PROF_BAND_HEIGHT)
    frame:ClearAllPoints()
    frame:SetPoint("LEFT", row, "LEFT", PUI.ColOffset(colKey), centerY)
    frame:SetScript("OnEnter", nil)
    frame:SetScript("OnLeave", nil)
    frame:Show()
    return frame
end

-- Sets an equipment icon cell's texture and tooltip from profession equipment data.
local SLOT_DISPLAY_NAMES = {
    tool       = "Tool",
    accessory1 = "Accessory 1",
    accessory2 = "Accessory 2",
}

function PUI.SetEquipCell(cell, eqData, slotKey)
    local item = eqData and eqData[slotKey]
    if item and item.icon then
        cell.icon:SetTexture(item.icon)
        cell.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
        cell.icon:SetDesaturated(false)
        cell.icon:SetVertexColor(1, 1, 1, 1)
        cell.icon:Show()
        if not cell.warnTex then
            cell.warnTex = cell:CreateTexture(nil, "OVERLAY")
            cell.warnTex:SetSize(12, 12)
            cell.warnTex:SetPoint("TOPRIGHT", cell.icon, "TOPRIGHT", 3, 3)
            ns.UI_SetIcon(cell.warnTex, "warning")
        end
        cell.warnTex:Hide()
        cell:SetScript("OnEnter", function(self)
            if ns.UI_SafeSetGameTooltipOwner(self, "ANCHOR_RIGHT") then
                if item.itemLink then
                    GameTooltip:SetHyperlink(item.itemLink)
                else
                    local nm = item.name
                    if issecretvalue and issecretvalue(nm) then
                        nm = nil
                    end
                    if ns.UI_GameTooltipAddRoleLine then
                        ns.UI_GameTooltipAddRoleLine(GameTooltip, nm or ((ns.L and ns.L["UNKNOWN"]) or "Unknown"), "Bright")
                    else
                        GameTooltip:AddLine(nm or ((ns.L and ns.L["UNKNOWN"]) or "Unknown"), 1, 1, 1)
                    end
                end
                GameTooltip:Show()
            end
        end)
        cell:SetScript("OnLeave", function() ns.UI_SafeHideGameTooltip() end)
    else
        cell.icon:SetTexture(nil)
        cell.icon:Hide()
        if cell.warnTex then cell.warnTex:Hide() end
        cell:SetScript("OnEnter", nil)
        cell:SetScript("OnLeave", nil)
    end
end

--- Resolve professionEquipment row for char+profName; caches pairs(eqByProf) fallback per draw.
function PUI.ResolveProfessionEquipmentData(charKey, profName)
    if issecretvalue and issecretvalue(profName) then return nil end
    if not charKey or not profName or profName == "" then return nil end
    local charData = ns.db and ns.db.global and ns.db.global.characters and ns.db.global.characters[charKey]
    local eqByProf = charData and charData.professionEquipment
    if not eqByProf then return nil end
    local cache = profEquipResolveCache
    local function NormalizeEquipmentPayload(data)
        if not data or type(data) ~= "table" then return nil end
        if data.tool or data.accessory1 or data.accessory2 then return data end
        return nil
    end

    if cache then
        local byChar = cache[charKey]
        if byChar then
            local v = byChar[profName]
            if v ~= nil then
                if v == EQUIP_CACHE_MISS then return nil end
                return NormalizeEquipmentPayload(v)
            end
        end
    end
    local eqData
    local baseName = profName:gsub("^Midnight ", ""):gsub("^Khaz Algar ", ""):gsub("^Dragon Isles ", "")
    eqData = eqByProf[profName] or eqByProf[baseName]
    if not eqData then
        local normName = baseName:gsub("%s+", ""):lower()
        for storedName, data in pairs(eqByProf) do
            if type(data) == "table" and storedName ~= "_legacy" and type(storedName) == "string"
                and not (issecretvalue and issecretvalue(storedName)) then
                local storedNorm = storedName:gsub("^Midnight ", ""):gsub("^Khaz Algar ", ""):gsub("^Dragon Isles ", ""):gsub("%s+", ""):lower()
                if storedNorm == normName then
                    eqData = data
                    break
                end
            end
        end
    end
    if cache then
        if not cache[charKey] then cache[charKey] = {} end
        cache[charKey][profName] = eqData or EQUIP_CACHE_MISS
    end
    return NormalizeEquipmentPayload(eqData)
end

-- Profession icon column: resolve stored icon, skillLineID API, or fallback (missing DB icon / bad fileID).
local PROF_EMPTY_SLOT_ICON_OPTS = { vertexColor = { 0.55, 0.56, 0.62, 1 } }

function PUI.ResolveProfessionIconForDisplay(prof)
    if not prof then return nil end
    local ic = prof.icon
    if not (issecretvalue and issecretvalue(ic)) and ic then
        if type(ic) == "number" and ic > 0 then return ic end
        if type(ic) == "string" and ic ~= "" then return ic end
    end
    local slId = prof.skillLineID or prof.skillLine
    if type(slId) ~= "number" or slId <= 0 then return nil end
    local cached = profSessionIconBySkillLine[slId]
    if cached ~= nil then
        if cached == false then return nil end
        return cached
    end
    if not (C_TradeSkillUI and C_TradeSkillUI.GetProfessionInfoBySkillLineID) then
        profSessionIconBySkillLine[slId] = false
        return nil
    end
    local ok, info = pcall(C_TradeSkillUI.GetProfessionInfoBySkillLineID, slId)
    if not ok or type(info) ~= "table" then
        profSessionIconBySkillLine[slId] = false
        return nil
    end
    local keys = { "iconFileID", "texture", "iconTexture", "fileID" }
    for ki = 1, #keys do
        local v = info[keys[ki]]
        if not (issecretvalue and issecretvalue(v)) and v then
            if type(v) == "number" and v > 0 then
                profSessionIconBySkillLine[slId] = v
                return v
            end
            if type(v) == "string" and v ~= "" then
                profSessionIconBySkillLine[slId] = v
                return v
            end
        end
    end
    profSessionIconBySkillLine[slId] = false
    return nil
end

--- "All" expansion mode: build professionName -> recipe entry once per character per tab draw (was pairs(char.recipes) per profession line).
function PUI.GetRecipeDataForProfessionAllMode(char, profName)
    if not char or not char.recipes or not profName then return nil end
    local ck = GetCharKey(char)
    if not ck then return nil end
    local m = profSessionRecipeMapByCharKey[ck]
    if not m then
        m = {}
        profSessionRecipeMapByCharKey[ck] = m
        for _, entry in pairs(char.recipes) do
            if type(entry) == "table" and entry.professionName then
                m[entry.professionName] = entry
            end
        end
    end
    return m[profName]
end

function PUI.SetProfessionLineIconTexture(tex, prof, isEmptySlot)
    if not tex then return end
    if tex.SetDesaturated then tex:SetDesaturated(false) end
    if isEmptySlot then
        ns.UI_SetIcon(tex, "question", PROF_EMPTY_SLOT_ICON_OPTS)
        tex:Show()
        return
    end
    tex:SetVertexColor(1, 1, 1, 1)
    local resolved = PUI.ResolveProfessionIconForDisplay(prof)
    local applied = false
    if resolved then
        local ok = pcall(function()
            if type(resolved) == "number" then
                tex:SetTexture(resolved)
            else
                tex:SetTexture(resolved)
            end
            applied = true
        end)
        if not ok then applied = false end
    end
    if not applied then
        -- registry file is drawn edge to edge: no icon-border crop
        ns.UI_SetIcon(tex, "question")
        tex:Show()
        return
    end
    tex:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    if ns.UI_EnsureTextureFullColor then
        ns.UI_EnsureTextureFullColor(tex)
    else
        tex:SetVertexColor(1, 1, 1, 1)
    end
    tex:Show()
end

--- Update concentration bar, recharge text and tooltip in-place on an existing row line (no frame allocations).
function PUI.UpdateProfessionLineConcentration(row, char, prof, lineIndex, centerY, passedSlID)
    if not row or not char or not prof then return end
    local p = "l" .. lineIndex
    local profName = prof.name
    if not profName then return end

    local slID = passedSlID or PUI.GetSkillLineIDForFilter(char, profName)
    local concData = PUI.GetCharacterConcentration(char, profName, slID, prof)
    local concCurrent, concMax = 0, 0
    local rechargeStr = ""
    if concData and concData.max and concData.max > 0 then
        concCurrent = concData.current or 0
        concMax = concData.max or 0
        if WarbandNexus.GetEstimatedConcentration then
            local estOk, estVal = pcall(WarbandNexus.GetEstimatedConcentration, WarbandNexus, concData)
            if estOk and type(estVal) == "number" then
                concCurrent = estVal
            end
        end
        if concCurrent >= concMax then
            local gr, gg, gb = PUI.ProgressRgb("complete")
            rechargeStr = format("|cff%02x%02x%02x%s|r", gr * 255, gg * 255, gb * 255,
                ((ns.L and ns.L["FULL"]) or "Full"))
        elseif WarbandNexus.GetConcentrationTimeToFull then
            local tsOk, ts = pcall(WarbandNexus.GetConcentrationTimeToFull, WarbandNexus, concData)
            if tsOk and ts and ts ~= "" and ts ~= "Full" then
                rechargeStr = PUI.TextRoleMarkup("Bright") .. ts .. "|r"
            end
        end
    end
    local concVisible = PUI.IsColumnVisible("conc")
    local concX = PUI.ColOffset("conc")
    if concVisible then
        PUI.UpdateConcentrationBar(row, p.."ConcBar", concX, PUI.ColBarTopY(centerY), PUI.ColWidth("conc"), concCurrent, concMax)
    elseif row[p.."ConcBar"] then
        row[p.."ConcBar"]:Hide()
    end
    local rechargeVisible = PUI.IsColumnVisible("recharge")
    if rechargeVisible and row[p.."Recharge"] then
        row[p.."Recharge"]:SetText(rechargeStr)
    end

    local rechargeHit = row[p.."RechargeHit"]
    if rechargeHit then
        if rechargeVisible and concData and concData.max and concData.max > 0 then
            local capturedConcData = concData
            rechargeHit:SetScript("OnEnter", function(self)
                local est = capturedConcData.current or 0
                if WarbandNexus.GetEstimatedConcentration then
                    local eOk, eVal = pcall(WarbandNexus.GetEstimatedConcentration, WarbandNexus, capturedConcData)
                    if eOk and type(eVal) == "number" then est = eVal end
                end
                if est >= (capturedConcData.max or 0) then return end
                if WarbandNexus.GetConcentrationTimeToFullDetailed then
                    local dOk, detailed = pcall(WarbandNexus.GetConcentrationTimeToFullDetailed, WarbandNexus, capturedConcData)
                    if dOk and detailed and detailed ~= "" and detailed ~= "Full" then
                        local lines = {
                            { left = (ns.L and ns.L["RECHARGE"]) or "Recharge", right = detailed, leftColor = {1,1,1}, rightColor = {1, 0.82, 0} },
                        }
                        if ShowTooltip then ShowTooltip(self, { type = "custom", title = (ns.L and ns.L["CONCENTRATION"]) or "Concentration", lines = lines }) end
                    end
                end
            end)
            rechargeHit:SetScript("OnLeave", function() if HideTooltip then HideTooltip() end end)
        else
            rechargeHit:SetScript("OnEnter", nil)
            rechargeHit:SetScript("OnLeave", nil)
        end
    end
end

-- DRAW PROFESSION LINE (single profession within a row)

function WarbandNexus:DrawProfessionLine(row, char, prof, lineIndex, centerY, isCurrent)
    local p = "l" .. lineIndex
    local FactRow = ns.UI and ns.UI.Factory
    local charKey = GetCharKey(char)

    PUI.WireProfessionLineOpenButton(row, prof, lineIndex, centerY, isCurrent == true)

    local iconSize = PUI.ColWidth("profIcon")

    -- ICON
    if not row[p.."Icon"] then
        row[p.."Icon"] = CreateIcon(row, nil, iconSize)
        row[p.."Icon"]:EnableMouse(true)
        row[p.."Icon"].icon = row[p.."Icon"].texture
    end
    PUI.AnchorCellInColumn(row[p.."Icon"], "profIcon", row, centerY, "CENTER")

    -- NAME
    if not row[p.."Name"] then
        row[p.."Name"] = FontManager:CreateFontString(row, DATA_FONT, "OVERLAY")
        row[p.."Name"]:SetJustifyH("LEFT")
        row[p.."Name"]:SetWordWrap(false)
        row[p.."Name"]:SetMaxLines(1)
    end
    row[p.."Name"]:SetWidth(PUI.ColWidth("profName"))
    PUI.AnchorCellInColumn(row[p.."Name"], "profName", row, centerY, "LEFT")
    if row[p.."Name"].SetJustifyV then row[p.."Name"]:SetJustifyV("MIDDLE") end

    -- SKILL
    local skillVisible = PUI.IsColumnVisible("skill")
    if not row[p.."Skill"] then
        row[p.."Skill"] = FontManager:CreateFontString(row, DATA_FONT, "OVERLAY")
        row[p.."Skill"]:SetJustifyH("CENTER")
        row[p.."Skill"]:SetMaxLines(1)
    end
    if skillVisible then
        row[p.."Skill"]:SetWidth(PUI.ColWidth("skill"))
        PUI.AnchorCellInColumn(row[p.."Skill"], "skill", row, centerY, "CENTER")
        row[p.."Skill"]:Show()
    else
        row[p.."Skill"]:Hide()
    end

    -- RECHARGE (timer text, right of bar)
    local rechargeVisible = PUI.IsColumnVisible("recharge")
    if not row[p.."Recharge"] then
        row[p.."Recharge"] = FontManager:CreateFontString(row, DATA_FONT, "OVERLAY")
        row[p.."Recharge"]:SetJustifyH("CENTER")
        row[p.."Recharge"]:SetMaxLines(1)
    end
    if rechargeVisible then
        row[p.."Recharge"]:SetWidth(PUI.ColWidth("recharge"))
        PUI.AnchorCellInColumn(row[p.."Recharge"], "recharge", row, centerY, "CENTER")
        row[p.."Recharge"]:Show()
    else
        row[p.."Recharge"]:Hide()
    end

    -- KNOWLEDGE (text + optional unspent warning triangle)
    local knowVisible = PUI.IsColumnVisible("knowledge")
    local knowW = PUI.ColWidth("knowledge")
    if not row[p.."Know"] then
        row[p.."Know"] = FontManager:CreateFontString(row, DATA_FONT, "OVERLAY")
        row[p.."Know"]:SetJustifyH("CENTER")
        row[p.."Know"]:SetMaxLines(1)
    end
    if not row[p.."KnowWarn"] then
        local warnFrame = FactRow and FactRow:CreateContainer(row, 13, 13, false)
        if not warnFrame then
            warnFrame = CreateFrame("Frame", nil, row)
            warnFrame:SetSize(13, 13)
        end
        warnFrame:EnableMouse(true)
        local tex = warnFrame:CreateTexture(nil, "OVERLAY")
        tex:SetAllPoints()
        ns.UI_SetIcon(tex, "attention")
        warnFrame.texture = tex
        row[p.."KnowWarn"] = warnFrame
    end
    if knowVisible then
        row[p.."Know"]:SetWidth(knowW)
        PUI.AnchorCellInColumn(row[p.."Know"], "knowledge", row, centerY, "CENTER")
        row[p.."Know"]:Show()
        row[p.."KnowWarn"]:Hide()
    else
        row[p.."Know"]:Hide()
        row[p.."KnowWarn"]:Hide()
    end

    local function EnsureProgressCell(fieldKey, colKey)
        local key = p .. fieldKey
        if not row[key] then
            row[key] = FontManager:CreateFontString(row, DATA_FONT, "OVERLAY")
            row[key]:SetJustifyH("CENTER")
            row[key]:SetMaxLines(1)
        end
        if PUI.IsColumnVisible(colKey) then
            row[key]:SetWidth(PUI.ColWidth(colKey))
            PUI.AnchorCellInColumn(row[key], colKey, row, centerY, "CENTER")
            row[key]:Show()
        else
            row[key]:Hide()
        end
        return row[key]
    end

    local recipesText = EnsureProgressCell("Recipes", "recipes")
    local firstCraftText = EnsureProgressCell("FirstCraft", "firstCraft")
    local uniquesText = EnsureProgressCell("Uniques", "uniques")
    local treatiseText = EnsureProgressCell("Treatise", "treatise")
    local weeklyQuestText = EnsureProgressCell("WeeklyQuest", "weeklyQuest")
    local treasureText = EnsureProgressCell("Treasure", "treasure")
    local gatheringText = EnsureProgressCell("Gathering", "gathering")
    local catchUpText = EnsureProgressCell("CatchUp", "catchUp")
    local moxieText = EnsureProgressCell("Moxie", "moxie")
    local cooldownsText = EnsureProgressCell("Cooldowns", "cooldowns")

    -- EQUIPMENT ICONS (tool + acc1 + acc2 in single "equipment" column)
    local EQUIP_ICON_SIZE = 22
    local EQUIP_ICON_GAP = 4
    local equipVisible = PUI.IsColumnVisible("equipment")
    local equipX = PUI.ColOffset("equipment")
    local equipW = PUI.ColWidth("equipment")

    local function EnsureEquipIcon(fieldKey, iconIndex)
        local key = p .. fieldKey
        if not row[key] then
            local btn = FactRow and FactRow:CreateButton(row, EQUIP_ICON_SIZE, EQUIP_ICON_SIZE, true)
            if not btn then
                btn = CreateFrame("Button", nil, row)
                btn:SetSize(EQUIP_ICON_SIZE, EQUIP_ICON_SIZE)
            end
            btn:EnableMouse(true)
            btn.icon = btn:CreateTexture(nil, "ARTWORK")
            btn.icon:SetSize(EQUIP_ICON_SIZE, EQUIP_ICON_SIZE)
            btn.icon:SetPoint("CENTER", 0, 0)
            btn.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
            row[key] = btn
        end
        local btn = row[key]
        if equipVisible then
            btn:SetSize(EQUIP_ICON_SIZE, EQUIP_ICON_SIZE)
            btn:ClearAllPoints()
            local xOff = equipX + (iconIndex - 1) * (EQUIP_ICON_SIZE + EQUIP_ICON_GAP)
            local padding = math.floor((equipW - 3 * EQUIP_ICON_SIZE - 2 * EQUIP_ICON_GAP) / 2)
            btn:SetPoint("LEFT", xOff + padding, centerY)
            btn:Show()
        else
            btn:Hide()
        end
        return btn
    end

    local toolCell = EnsureEquipIcon("Tool", 1)
    local acc1Cell = EnsureEquipIcon("Acc1", 2)
    local acc2Cell = EnsureEquipIcon("Acc2", 3)

    -- COLUMN HIT-FRAMES (interactive tooltips for skill + cooldowns + recharge)
    local skillHit = PUI.AcquireColumnHitFrame(row, p.."SkillHit", "skill", centerY)
    if skillVisible then skillHit:Show() else skillHit:Hide() end
    local cdHit = PUI.AcquireColumnHitFrame(row, p.."CdHit", "cooldowns", centerY)
    if PUI.IsColumnVisible("cooldowns") then cdHit:Show() else cdHit:Hide() end
    local rechargeHit = PUI.AcquireColumnHitFrame(row, p.."RechargeHit", "recharge", centerY)
    if rechargeVisible then rechargeHit:Show() else rechargeHit:Hide() end

    -- INFO BUTTON (read-only detail window)
    if not row[p.."InfoBtn"] then
        local useBlizz = PUI.ProfUseBlizzardChrome()
        local btnH = useBlizz and PROFESSION_PANEL_BTN_H or 18
        local ibtn = FactRow and FactRow:CreateButton(row, PUI.ColWidth("info"), btnH, not useBlizz)
        if not ibtn then
            ibtn = CreateFrame("Button", nil, row)
            ibtn:SetSize(PUI.ColWidth("info"), btnH)
        end
        if useBlizz then
            ibtn:SetText("?")
        else
            if PUI.ApplyProfChrome then
                PUI.ApplyProfChrome(ibtn, PUI.ChromeBackdrop(), PUI.ChromeBorder(0.4))
            end
            local iicon = ibtn:CreateTexture(nil, "ARTWORK")
            iicon:SetSize(14, 14)
            iicon:SetPoint("CENTER", 0, 0)
            ns.UI_SetIcon(iicon, "scroll")
            ibtn.iconTex = iicon
        end
        if ns.UI.Factory and ns.UI.Factory.ApplyHighlight then ns.UI.Factory:ApplyHighlight(ibtn) end
        row[p.."InfoBtn"] = ibtn
    end
    if row[p.."InfoBtn"] and row[p.."InfoBtn"].iconTex and PUI.ProfUseBlizzardChrome() then
        row[p.."InfoBtn"].iconTex:Hide()
    elseif row[p.."InfoBtn"] and row[p.."InfoBtn"].iconTex and not PUI.ProfUseBlizzardChrome() then
        row[p.."InfoBtn"].iconTex:Show()
    end
    PUI.AnchorCellInColumn(row[p.."InfoBtn"], "info", row, centerY, "CENTER")

    if prof and prof.name then
        if row[p .. "EquipEmpty"] then row[p .. "EquipEmpty"]:Hide() end
        local profName = prof.name
        local slID = PUI.GetSkillLineIDForFilter(char, profName)

        -- Icon (resolve fileID/path; refresh from skillLineID when DB icon missing)
        PUI.SetProfessionLineIconTexture(row[p.."Icon"].icon, prof, false)
        row[p.."Icon"]:Show()

        -- Name (secondary profession line slightly muted for hierarchy)
        local nameRole = (lineIndex == 2) and "Muted" or "Bright"
        row[p.."Name"]:SetText(PUI.TextRoleMarkup(nameRole) .. profName .. "|r")

        -- Skill: use expansion-specific data from professionExpansions.
        -- Fall back to base prof.skill when expansion rows are missing (alts not scanned this expansion).
        local curSkill, maxSkill = PUI.GetCurrentExpansionSkill(char, profName)
        local skillUps = IS_FOREVER and PUI.GetForeverSkillUpCount(charKey, prof) or nil
        if curSkill and maxSkill then
            row[p.."Skill"]:SetText(PUI.FormatForeverSkill(curSkill, maxSkill, skillUps))
        elseif prof.skill and prof.maxSkill and (prof.maxSkill or 0) > 0 then
            row[p.."Skill"]:SetText(PUI.FormatForeverSkill(prof.skill, prof.maxSkill, skillUps))
        else
            row[p.."Skill"]:SetText(PUI.TextRoleMarkup("Bright") .. "--|r")
        end

        -- Concentration: update bar, time-to-full text and hover tooltip
        PUI.UpdateProfessionLineConcentration(row, char, prof, lineIndex, centerY, slID)

        -- Knowledge: keyed by skillLineID (expansion-specific). Always show Current / Max.
        -- String-key legacy fallback only in "All" mode to prevent cross-expansion data bleed.
        local kd = slID and char.knowledgeData and char.knowledgeData[slID]
        if not kd and PUI.GetExpansionFilter() == "All" then
            kd = char.knowledgeData and char.knowledgeData[profName]
        end
        if knowVisible then
            local knowText = PUI.FormatKnowledge(kd)
            row[p.."Know"]:SetText(knowText)
            local unspent = (kd and kd.unspentPoints) and kd.unspentPoints or 0
            local colCenter = PUI.ColCenterX("knowledge")
            local knowW = PUI.ColWidth("knowledge")

            if unspent > 0 then
                local warnSize = 13
                local gap = 3
                local strW = row[p.."Know"]:GetStringWidth() or 0
                if strW <= 0 then strW = 40 end
                local totalW = strW + gap + warnSize
                local textLeft = colCenter - (totalW / 2)

                row[p.."Know"]:ClearAllPoints()
                row[p.."Know"]:SetPoint("LEFT", row, "LEFT", textLeft, centerY)
                row[p.."Know"]:SetWidth(strW + 2)
                row[p.."Know"]:SetJustifyH("LEFT")

                row[p.."KnowWarn"]:ClearAllPoints()
                row[p.."KnowWarn"]:SetPoint("LEFT", row, "LEFT", textLeft + strW + gap, centerY)
                row[p.."KnowWarn"]:SetSize(warnSize, warnSize)
                row[p.."KnowWarn"]:Show()
                row[p.."KnowWarn"]:SetScript("OnEnter", function(self)
                    local msg
                    local msgTemplate = (ns.L and ns.L["UNSPENT_KNOWLEDGE_COUNT"]) or "%d unspent knowledge points"
                    local ok, formatted = pcall(format, msgTemplate, unspent)
                    if ok and formatted and formatted ~= "" then
                        msg = formatted
                    else
                        msg = ((ns.L and ns.L["UNSPENT_KNOWLEDGE_TOOLTIP"]) or "Unspent knowledge points") .. ": " .. tostring(unspent)
                    end
                    if ShowTooltip then ShowTooltip(self, { type = "custom", title = msg, lines = {} }) end
                end)
                row[p.."KnowWarn"]:SetScript("OnLeave", function() if HideTooltip then HideTooltip() end end)
            else
                row[p.."Know"]:ClearAllPoints()
                row[p.."Know"]:SetPoint("CENTER", row, "LEFT", colCenter, centerY)
                row[p.."Know"]:SetWidth(knowW)
                row[p.."Know"]:SetJustifyH("CENTER")
                row[p.."KnowWarn"]:Hide()
                row[p.."KnowWarn"]:SetScript("OnEnter", nil)
                row[p.."KnowWarn"]:SetScript("OnLeave", nil)
            end
        else
            row[p.."Know"]:Hide()
            row[p.."KnowWarn"]:Hide()
        end

        -- Recipes summary: keyed by skillLineID; in All mode fallback to matching profession name.
        local recipeData = slID and char.recipes and char.recipes[slID]
        if not recipeData and PUI.GetExpansionFilter() == "All" and char.recipes then
            recipeData = PUI.GetRecipeDataForProfessionAllMode(char, profName)
        end
        local progressData = ns.GetCharacterWeeklyKnowledge and ns.GetCharacterWeeklyKnowledge(char, slID)
        if not progressData then
            if slID and char.professionData and char.professionData.bySkillLine and char.professionData.bySkillLine[slID] then
                progressData = char.professionData.bySkillLine[slID].weeklyKnowledge
            elseif slID and char.professionWeeklyKnowledge then
                progressData = char.professionWeeklyKnowledge[slID]
            end
            if progressData and ns.ProfessionService and ns.ProfessionService.SanitizeWeeklyKnowledgeProgress then
                progressData = ns.ProfessionService:SanitizeWeeklyKnowledgeProgress(progressData)
            end
        end

        -- First Craft: only show when data is from Midnight (avoid TWW/DF recipe counts mixing in).
        local recipeExpName = recipeData and recipeData.expansionName
        local recipeExpMidnight = recipeExpName and type(recipeExpName) == "string"
            and not (issecretvalue and issecretvalue(recipeExpName))
            and recipeExpName:find("Midnight", 1, true)
        local isMidnightRecipeData =
            (slID and PUI.IsMidnightSkillLineID(slID))
            or (recipeData and recipeData.skillLineID and PUI.IsMidnightSkillLineID(recipeData.skillLineID))
            or recipeExpMidnight
        local firstCraftProgress = progressData and progressData.firstCraft
        if isMidnightRecipeData and recipeData then
            local doneCount = recipeData.firstCraftDoneCount
            local totalBonusCount = recipeData.firstCraftTotalCount
            local recipeProgress = nil
            if totalBonusCount and totalBonusCount > 0 then
                recipeProgress = {
                    current = doneCount or 0,
                    total = totalBonusCount or 0,
                }
            end
            -- Recipe summary is authoritative; override stale weekly snapshot when they differ.
            if recipeProgress and (
                not firstCraftProgress
                or (firstCraftProgress.total or 0) <= 0
                or (firstCraftProgress.current or 0) ~= (recipeProgress.current or 0)
                or (firstCraftProgress.total or 0) ~= (recipeProgress.total or 0)
            ) then
                firstCraftProgress = recipeProgress
            end
        end

        -- Recipes: known / total (Midnight only to avoid mixing expansions).
        local foreverKnown, foreverTotal
        if IS_FOREVER then foreverKnown, foreverTotal = PUI.GetForeverRecipeCounts(GetCharKey(char), prof) end
        if foreverTotal then
            recipesText:SetText(PUI.FormatProgressPair({ current = foreverKnown, total = foreverTotal }))
        elseif isMidnightRecipeData and recipeData and recipeData.knownCount ~= nil and recipeData.totalCount and recipeData.totalCount > 0 then
            recipesText:SetText(PUI.FormatProgressPair({ current = recipeData.knownCount, total = recipeData.totalCount }))
        else
            recipesText:SetText(PUI.TextRoleMarkup("Bright") .. "--|r")
        end

        firstCraftText:SetText(PUI.FormatProgressPair(firstCraftProgress))
        uniquesText:SetText(PUI.FormatProgressPair(progressData and progressData.uniques))
        treatiseText:SetText(PUI.FormatProgressPair(progressData and progressData.treatise))
        weeklyQuestText:SetText(PUI.FormatProgressPair(progressData and progressData.weeklyQuest))
        treasureText:SetText(PUI.FormatProgressPair(progressData and progressData.treasure))
        gatheringText:SetText(PUI.FormatProgressPair(progressData and progressData.gathering))
        catchUpText:SetText(PUI.FormatProgressPair(progressData and progressData.catchUp))

        -- Moxie: Artisan Moxie currency for this profession (Midnight; from DB/currency cache).
        local moxieCurrencyID = slID and MIDNIGHT_MOXIE_CURRENCY[slID]
        if charKey and moxieCurrencyID and WarbandNexus.GetCurrencyData then
            local moxieData = WarbandNexus:GetCurrencyData(moxieCurrencyID, charKey)
            local qty = (moxieData and (moxieData.quantity or moxieData.value)) or 0
            moxieText:SetText(qty > 0 and format("%s%d|r", PUI.TextRoleMarkup("Bright"), qty) or PUI.TextRoleMarkup("Bright") .. "--|r")
        else
            moxieText:SetText(PUI.TextRoleMarkup("Bright") .. "--|r")
        end

        -- COOLDOWNS: count of ready / total recipes with cooldowns for this profession's skillLineID.
        local cdReady, cdTotal = 0, 0
        if charKey and slID then
            local charData = ns.db and ns.db.global and ns.db.global.characters and ns.db.global.characters[charKey]
            local cdTable = charData and charData.professionCooldowns and charData.professionCooldowns[slID]
            if cdTable then
                local now = time()
                for _, info in pairs(cdTable) do
                    cdTotal = cdTotal + 1
                    if (info.cooldownEnd or 0) <= now then
                        cdReady = cdReady + 1
                    end
                end
            end
        end
        if cdTotal > 0 then
            local cr, cg, cb
            if cdReady == cdTotal then
                cr, cg, cb = PUI.ProgressRgb("complete")
            elseif cdReady > 0 then
                cr, cg, cb = PUI.ProgressRgb("partial")
            else
                cr, cg, cb = 1, 0.27, 0.27
            end
            cooldownsText:SetText(format("|cff%02x%02x%02x%d / %d|r", cr * 255, cg * 255, cb * 255, cdReady, cdTotal))
        else
            cooldownsText:SetText(PUI.TextRoleMarkup("Bright") .. "--|r")
        end

        -- Cooldown tooltip: show individual recipe cooldowns when hovering.
        if cdTotal > 0 and charKey and slID then
            local capturedCharKey, capturedSlID = charKey, slID
            cdHit:SetScript("OnEnter", function(self)
                local lines = {}
                local cData = ns.db and ns.db.global and ns.db.global.characters and ns.db.global.characters[capturedCharKey]
                local tbl = cData and cData.professionCooldowns and cData.professionCooldowns[capturedSlID]
                if tbl then
                    local now = time()
                    local sorted = {}
                    for _, info in pairs(tbl) do sorted[#sorted+1] = info end
                    table.sort(sorted, function(a,b) return (a.cooldownEnd or 0) < (b.cooldownEnd or 0) end)
                    for si = 1, #sorted do
                        local info = sorted[si]
                        local remaining = (info.cooldownEnd or 0) - now
                        local iconStr = info.recipeIcon and format("|T%s:0|t ", tostring(info.recipeIcon)) or ""
                        local rName = iconStr .. (info.recipeName or "?")
                        local rStatus, rColor
                        if remaining <= 0 then
                            rStatus = "Ready"
                            rColor = {0.3, 0.9, 0.3}
                        else
                            local h = math.floor(remaining / 3600)
                            local m = math.floor((remaining % 3600) / 60)
                            rStatus = h > 0 and format("%dh %dm", h, m) or format("%dm", m)
                            rColor = {1, 0.82, 0}
                        end
                        lines[#lines+1] = { left = rName, right = rStatus, leftColor = {1,1,1}, rightColor = rColor }
                    end
                end
                if #lines > 0 and ShowTooltip then
                    ShowTooltip(self, { type = "custom", title = (ns.L and ns.L["COOLDOWNS"]) or "Cooldowns", lines = lines })
                end
            end)
            cdHit:SetScript("OnLeave", function() if HideTooltip then HideTooltip() end end)
        else
            cdHit:SetScript("OnEnter", nil)
            cdHit:SetScript("OnLeave", nil)
        end

        local eqData
        if charKey then
            eqData = PUI.ResolveProfessionEquipmentData(charKey, profName)
        end
        PUI.SetEquipCell(toolCell, eqData, "tool")
        PUI.SetEquipCell(acc1Cell, eqData, "accessory1")
        PUI.SetEquipCell(acc2Cell, eqData, "accessory2")

        skillHit:SetScript("OnEnter", function(self)
            local lines = {}
            local expansions = char.professionExpansions and char.professionExpansions[profName]
            if expansions and #expansions > 0 then
                for exi = 1, #expansions do
                    local exp = expansions[exi]
                    local maxS = exp.maxSkillLevel or 0
                    local curS = exp.skillLevel or 0
                    local sc = (maxS > 0 and curS >= maxS) and {0.3,0.9,0.3} or (curS > 0 and {1,0.82,0} or {1,1,1})
                    lines[#lines+1] = { left = exp.name or "?", right = maxS > 0 and format("%d / %d", curS, maxS) or "--", leftColor = {1,1,1}, rightColor = sc }
                end
            end
            if ShowTooltip then ShowTooltip(self, { type = "custom", title = (ns.L and ns.L["SKILL"]) or "Skill", lines = lines }) end
        end)
        skillHit:SetScript("OnLeave", function() if HideTooltip then HideTooltip() end end)

        -- Unspent knowledge badge
        if kd and kd.unspentPoints and kd.unspentPoints > 0 then
            if not row[p.."Icon"].knowledgeBadge then
                local badge = row[p.."Icon"]:CreateTexture(nil, "OVERLAY")
                badge:SetSize(10, 10)
                badge:SetPoint("TOPRIGHT", row[p.."Icon"], "TOPRIGHT", 2, 0)
                ns.UI_SetIcon(badge, "attention")
                row[p.."Icon"].knowledgeBadge = badge
            end
            row[p.."Icon"].knowledgeBadge:Show()
        elseif row[p.."Icon"].knowledgeBadge then
            row[p.."Icon"].knowledgeBadge:Hide()
        end

        -- Info button: always enabled — shows read-only DB data for any character
        local infoBtn = row[p.."InfoBtn"]
        local infoProfSlot = prof
        local infoCharKey = GetCharKey(char)
        if infoBtn._wnBlizzardButton and infoBtn.SetText then
            infoBtn:SetText("?")
        end
        infoBtn:Enable()
        infoBtn:SetAlpha(1)
        infoBtn:SetScript("OnClick", function()
            if WarbandNexus.ShowProfessionInfo then
                WarbandNexus:ShowProfessionInfo(infoCharKey, profName, infoProfSlot)
            end
        end)
        infoBtn:SetScript("OnEnter", function(self)
            if ShowTooltip then ShowTooltip(self, { type = "custom", title = (ns.L and ns.L["PROF_INFO_TOOLTIP"]) or "View profession details", lines = {} }) end
        end)
        infoBtn:SetScript("OnLeave", function() if HideTooltip then HideTooltip() end end)
        if PUI.IsColumnVisible("info") then infoBtn:Show() else infoBtn:Hide() end

        -- Icon tooltip: only when there is meaningful data (skill per expansion, knowledge, concentration, equipment).
        -- Capture this row's profession name so equipment lookup is per-profession (no cross-show).
        local rowProfName = profName
        row[p.."Icon"]:SetScript("OnEnter", function(self)
            local lines = {}
            local expansions = char.professionExpansions and char.professionExpansions[rowProfName]
            if expansions and #expansions > 0 then
                for exi = 1, #expansions do
                    local exp = expansions[exi]
                    local maxS = exp.maxSkillLevel or 0
                    local curS = exp.skillLevel or 0
                    local sc = (maxS > 0 and curS >= maxS) and {0.3,0.9,0.3} or (curS > 0 and {1,0.82,0} or {1,1,1})
                    lines[#lines+1] = { left = exp.name or "?", right = maxS > 0 and format("%d / %d", curS, maxS) or "--", leftColor = {1,1,1}, rightColor = sc }
                end
            end
            local kdT = (slID and char.knowledgeData and char.knowledgeData[slID]) or (char.knowledgeData and char.knowledgeData[rowProfName])
            if kdT then
                local unspent = kdT.unspentPoints or 0
                if unspent > 0 then lines[#lines+1] = { left = (ns.L and ns.L["UNSPENT_POINTS"]) or "Unspent", right = tostring(unspent), leftColor = {1, 0.82, 0}, rightColor = {1, 0.82, 0} } end
            end
            local concT = PUI.GetCharacterConcentration(char, rowProfName, slID)
            if concT and concT.max and concT.max > 0 then
                local est = concT.current or 0
                if WarbandNexus.GetEstimatedConcentration then
                    local estOk, estVal = pcall(WarbandNexus.GetEstimatedConcentration, WarbandNexus, concT)
                    if estOk and type(estVal) == "number" then est = estVal end
                end
                local concMax = concT.max or 0
                local cc = est >= concMax and {0.3,0.9,0.3} or (est > 0 and {1,0.82,0} or {1,1,1})
                lines[#lines+1] = { left = (ns.L and ns.L["CONCENTRATION"]) or "Concentration", right = format("%d / %d", est, concMax), leftColor = {1,1,1}, rightColor = cc }
                if est < concMax and WarbandNexus.GetConcentrationTimeToFullDetailed then
                    local tsOk, ts = pcall(WarbandNexus.GetConcentrationTimeToFullDetailed, WarbandNexus, concT)
                    if tsOk and ts and ts ~= "" and ts ~= "Full" then lines[#lines+1] = { left = (ns.L and ns.L["RECHARGE"]) or "Recharge", right = ts, leftColor = {1,1,1}, rightColor = {1,0.82,0} } end
                end
            end
            -- Equipment: show per-profession gear; fallback lookup by base name if key differs (secret-safe string ops).
            local eqByProf = char.professionEquipment
            local eqData = nil
            if eqByProf and rowProfName and type(rowProfName) == "string" and not (issecretvalue and issecretvalue(rowProfName)) then
                local eqKey = rowProfName:gsub("^Midnight ", ""):gsub("^Khaz Algar ", ""):gsub("^Dragon Isles ", "")
                eqData = eqByProf[rowProfName] or eqByProf[eqKey]
                if not eqData then
                    local rowNorm = rowProfName:gsub("^Midnight ", ""):gsub("^Khaz Algar ", ""):gsub("^Dragon Isles ", "")
                    for k, v in pairs(eqByProf) do
                        if k ~= "_legacy" and type(k) == "string" and not (issecretvalue and issecretvalue(k))
                            and type(v) == "table" and (v.tool or v.accessory1 or v.accessory2) then
                            local norm = k:gsub("^Midnight ", ""):gsub("^Khaz Algar ", ""):gsub("^Dragon Isles ", "")
                            local eqSafe = eqKey and not (issecretvalue and issecretvalue(eqKey))
                            if norm == eqKey or norm == rowNorm or (eqSafe and k:find(eqKey, 1, true)) then
                                eqData = v
                                break
                            end
                        end
                    end
                end
            end
            if eqData and (eqData.tool or eqData.accessory1 or eqData.accessory2) then
                local slotKeys = { "tool", "accessory1", "accessory2" }
                local tooltipSvc = ns.TooltipService
                for ski = 1, #slotKeys do
                    local slotKey = slotKeys[ski]
                    local item = eqData[slotKey]
                    if item then
                        local iconStr = item.icon and format("|T%s:0|t ", tostring(item.icon)) or ""
                        local statLines = tooltipSvc and tooltipSvc.GetItemTooltipSummaryLines and tooltipSvc:GetItemTooltipSummaryLines(item.itemLink, item.itemID, slotKey) or {}
                        local slotLabel = (statLines[1] and statLines[1].left) or (slotKey == "tool" and "Tool" or "Accessory")
                        lines[#lines+1] = {
                            left = iconStr .. (item.name or ((ns.L and ns.L["UNKNOWN"]) or "Unknown")),
                            right = slotLabel,
                            leftColor = {1,1,1},
                            rightColor = {0.5,0.5,0.5}
                        }
                    end
                end
            else
                local eqHint = (ns.L and ns.L["PROF_EQUIPMENT_HINT"]) or "Open profession (K) on this character to scan equipment."
                lines[#lines+1] = {
                    left = (ns.L and ns.L["EQUIPMENT"]) or "Equipment",
                    right = eqData and "--" or PUI.TextRoleMarkup("Dim") .. eqHint .. "|r",
                    leftColor = { COLORS.textMuted[1], COLORS.textMuted[2], COLORS.textMuted[3] },
                    rightColor = { COLORS.textDim[1], COLORS.textDim[2], COLORS.textDim[3] },
                }
            end
            if #lines > 0 and ShowTooltip then ShowTooltip(self, { type = "custom", icon = prof.icon, title = rowProfName, lines = lines }) end
        end)
        row[p.."Icon"]:SetScript("OnLeave", function() if HideTooltip then HideTooltip() end end)

        -- Forever: the icon, Skill and Recipes cells share one profession tooltip (2026-12-07).
        if IS_FOREVER then
            local function ShowForeverTip(self)
                local cur, mx = PUI.GetCurrentExpansionSkill(char, rowProfName)
                if not cur then cur, mx = prof.skill, prof.maxSkill end
                if ShowTooltip then ShowTooltip(self, PUI.BuildForeverProfessionTooltip(charKey, prof, cur, mx)) end
            end
            row[p.."Icon"]:SetScript("OnEnter", ShowForeverTip)
            skillHit:SetScript("OnEnter", ShowForeverTip)
            local recipesHit = PUI.AcquireColumnHitFrame(row, p.."RecipesHit", "recipes", centerY)
            recipesHit:SetScript("OnEnter", ShowForeverTip)
            recipesHit:SetScript("OnLeave", function() if HideTooltip then HideTooltip() end end)
            if not PUI.IsColumnVisible("recipes") then recipesHit:Hide() end
        end
    else
        -- Empty slot: dim placeholders; consistent gray "No Profession" + question-mark icon (symmetry with filled rows).
        local emptyCell = PUI.TextRoleMarkup("Dim") .. "--|r"
        row[p.."Icon"]:Show()
        PUI.SetProfessionLineIconTexture(row[p.."Icon"].icon, nil, true)
        local emptyLabel = (ns.L and ns.L["NO_PROFESSION"]) or "No Profession"
        row[p.."Name"]:SetText(PUI.TextRoleMarkup("Dim") .. emptyLabel .. "|r")
        if skillVisible then row[p.."Skill"]:SetText(emptyCell) end
        if rechargeVisible then row[p.."Recharge"]:SetText(emptyCell) end
        if knowVisible then row[p.."Know"]:SetText(emptyCell) end
        if row[p.."KnowWarn"] then row[p.."KnowWarn"]:Hide() end
        if PUI.IsColumnVisible("recipes") then recipesText:SetText(emptyCell) end
        if PUI.IsColumnVisible("firstCraft") then firstCraftText:SetText(emptyCell) end
        if PUI.IsColumnVisible("uniques") then uniquesText:SetText(emptyCell) end
        if PUI.IsColumnVisible("treatise") then treatiseText:SetText(emptyCell) end
        if PUI.IsColumnVisible("weeklyQuest") then weeklyQuestText:SetText(emptyCell) end
        if PUI.IsColumnVisible("treasure") then treasureText:SetText(emptyCell) end
        if PUI.IsColumnVisible("gathering") then gatheringText:SetText(emptyCell) end
        if PUI.IsColumnVisible("catchUp") then catchUpText:SetText(emptyCell) end
        if PUI.IsColumnVisible("moxie") then moxieText:SetText(emptyCell) end
        if PUI.IsColumnVisible("cooldowns") then cooldownsText:SetText(emptyCell) end
        PUI.SetEquipCell(toolCell, nil, "tool")
        PUI.SetEquipCell(acc1Cell, nil, "accessory1")
        PUI.SetEquipCell(acc2Cell, nil, "accessory2")
        if equipVisible then
            local eqEmptyKey = p .. "EquipEmpty"
            if not row[eqEmptyKey] then
                row[eqEmptyKey] = FontManager:CreateFontString(row, DATA_FONT, "OVERLAY")
                row[eqEmptyKey]:SetJustifyH("CENTER")
                row[eqEmptyKey]:SetMaxLines(1)
            end
            row[eqEmptyKey]:SetWidth(equipW)
            row[eqEmptyKey]:ClearAllPoints()
            row[eqEmptyKey]:SetPoint("CENTER", row, "LEFT", PUI.ColCenterX("equipment"), centerY)
            row[eqEmptyKey]:SetText(emptyCell)
            row[eqEmptyKey]:Show()
        elseif row[p .. "EquipEmpty"] then
            row[p .. "EquipEmpty"]:Hide()
        end
        if row[p.."InfoBtn"] then row[p.."InfoBtn"]:Hide() end
        local concX = PUI.ColOffset("conc")
        PUI.UpdateConcentrationBar(row, p.."ConcBar", concX, PUI.ColBarTopY(centerY), PUI.ColWidth("conc"), 0, 0)
        if row[p.."ConcBar"] then row[p.."ConcBar"]:Hide() end
        if row[p.."Icon"].knowledgeBadge then row[p.."Icon"].knowledgeBadge:Hide() end
        row[p.."Icon"]:SetScript("OnEnter", nil)
        row[p.."Icon"]:SetScript("OnLeave", nil)
        -- Hide hit-frames for empty slots
        skillHit:Hide()
        if row[p.."RecipesHit"] then row[p.."RecipesHit"]:Hide() end
        cdHit:Hide()
        rechargeHit:Hide()
    end
end

--- Cancel in-flight chunked row paint (tab switch / PopulateContent supersede).

-- Bind chunk symbols for ProfessionsUI_DrawTab.lua (Lua 5.1 60-upvalue limit).
do
    local c = {}
    ProfUI._drawChunk = c
    c.ChromeBackdrop = PUI.ChromeBackdrop
    c.ChromeBorder = PUI.ChromeBorder
    c.TextRoleMarkup = PUI.TextRoleMarkup
    c.TextRoleHex = PUI.TextRoleMarkup
    c.ApplyProfessionHeaderIconTexture = PUI.ApplyProfessionHeaderIconTexture
    c.ApplyProfessionColumnDividers = PUI.ApplyProfessionColumnDividers
    c.ApplyVisuals = ApplyVisuals
    c.BuildCollapsibleSectionOpts = BuildCollapsibleSectionOpts
    c.COLORS = COLORS
    c.COLUMNS = COLUMNS
    c.COLUMN_HEADER_HEIGHT = COLUMN_HEADER_HEIGHT
    c.COLUMN_HEADER_PAD = COLUMN_HEADER_PAD
    c.CategorizeCharacters = PUI.CategorizeCharacters
    c.ColCenterX = PUI.ColCenterX
    c.ColOffset = PUI.ColOffset
    c.ColWidth = PUI.ColWidth
    c.CountCharsWithProfessionData = PUI.CountCharsWithProfessionData
    c.GetCharacterProfessionForSlot = PUI.GetCharacterProfessionForSlot
    c.CreateCollapsibleHeader = CreateCollapsibleHeader
    c.DATA_FONT = DATA_FONT
    c.E = E
    c.EnsureProfessionColumnHeaderStrip = PUI.EnsureProfessionColumnHeaderStrip
    c.EnsureProfessionRowGradientScrollHook = PUI.EnsureProfessionRowGradientScrollHook
    c.EnsureProfessionsSectionExpandDefaults = PUI.EnsureProfessionsSectionExpandDefaults
    c.AnyProfessionsSectionExpanded = PUI.AnyProfessionsSectionExpanded
    c.FontManager = FontManager
    c.FormatNumber = FormatNumber
    c.GetAccentHexColor = GetAccentHexColor
    c.GetCharSortValue = PUI.GetCharSortValue
    c.GetColumnSortCharComparator = PUI.GetColumnSortCharComparator
    c.GetColumnSortState = PUI.GetColumnSortState
    c.GetLayout = PUI.GetLayout
    c.HEADER_DEFS = HEADER_DEFS
    c.HideEmptyStateCard = HideEmptyStateCard
    c.HideTooltip = HideTooltip
    c.IsColumnVisible = PUI.IsColumnVisible
    c.PROF_COL_ICON_SIZE = PROF_COL_ICON_SIZE
    c.PROF_HEADER_ICON_BY_COL = PROF_HEADER_ICON_BY_COL
    c.ProfessionHeaderIconIsDrawn = PUI.ProfessionHeaderIconIsDrawn
    c.ProfColumnPickerHide = PUI.ProfColumnPickerHide
    c.ProfColumnPickerPopulateMenu = PUI.ProfColumnPickerPopulateMenu
    c.ProfColumnPickerPositionMenu = PUI.ProfColumnPickerPositionMenu
    c.ProfColumnPickerShowCatcher = PUI.ProfColumnPickerShowCatcher
    c.ProfUI = ProfUI
    c.ProfessionStackBodyWidth = PUI.ProfessionStackBodyWidth
    c.ReattachProfessionColumnHeaderBar = PUI.ReattachProfessionColumnHeaderBar
    c.RefreshVisibleProfessionRowGradients = PUI.RefreshVisibleProfessionRowGradients
    c.ROW_HEIGHT = ROW_HEIGHT
    c.RegisterProfessionEvents = PUI.RegisterProfessionEvents
    c.RelayoutProfessionRowWidths = PUI.RelayoutProfessionRowWidths
    c.ReleaseAllPooledChildren = ReleaseAllPooledChildren
    c.ReleaseProfessionRow = ReleaseProfessionRow
    c.ResolveProfessionColumnHeaderInnerWidth = PUI.ResolveProfessionColumnHeaderInnerWidth
    c.ResolveProfessionColumnLayout = PUI.ResolveProfessionColumnLayout
    c.SIDE_MARGIN = SIDE_MARGIN
    c.ShowTooltip = ShowTooltip
    c.StripProfHeaderDisplayText = PUI.StripProfHeaderDisplayText
    c.SyncProfessionColumnOrder = PUI.SyncProfessionColumnOrder
    c.ToggleColumnSort = ToggleColumnSort
    c.Utilities = Utilities
    c.WarbandNexus = WarbandNexus
    c.cachedRowWidth = cachedRowWidth
    c.profEquipResolveCache = profEquipResolveCache
end

--- DrawTab runs in a setfenv environment: a bare `cachedRowWidth = x` there wrote into that env
--- table, never this file's local, so the first paint's column scale ignored the body width until a
--- viewport relayout (2026-10-22). DrawTab sets it through here; a changed width re-scales the
--- column layout, which ResolveProfessionColumnLayout otherwise keeps cached.
function ProfUI.SetCachedRowWidth(w)
    if cachedRowWidth == w then return end
    cachedRowWidth = w
    PUI.InvalidateProfessionColumnLayout()
end

function ProfUI.AbortChunkedRowPaint()
    ProfUI._drawGen = (ProfUI._drawGen or 0) + 1
end

--- Per-draw equipment name-resolve cache (module-local; DrawTab must call via this helper).
function ProfUI.ResetEquipResolveCache()
    if not profEquipResolveCache then
        profEquipResolveCache = {}
    else
        wipe(profEquipResolveCache)
    end
    if ProfUI._drawChunk then
        ProfUI._drawChunk.profEquipResolveCache = profEquipResolveCache
    end
end

--- Paint profession character rows across frames; generation token cancels on tab leave.
---@param addon table WarbandNexus
---@param parent Frame scrollChild
---@param queue table[] { char, sectionContent }
---@param drawGen number
---@param ctx table profStackW, currentPlayerKey, rowIndex, onComplete
function ProfUI.RunChunkedRowPaint(addon, parent, queue, drawGen, ctx)
    if not queue or #queue == 0 then
        if ctx.onComplete then ctx.onComplete() end
        return
    end
    local chunkSize = ProfUI.CHUNK_SIZE or 3
    local rowIndex = ctx.rowIndex or 0
    local rowStride = ROW_HEIGHT + ((PUI.GetLayout().betweenRows) or 0)
    local idx = 1

    local function finalizeSectionHeights()
        local touched = {}
        for qi = 1, #queue do
            local sc = queue[qi] and queue[qi].sectionContent
            if sc and not touched[sc] then
                touched[sc] = true
                local h = math.max(0.1, sc._wnProfRunningYOffset or sc._wnSectionFullH or 0.1)
                sc._wnSectionFullH = h
                if sc._wnProfSectionPaintExpanded ~= false then
                    sc:SetHeight(h)
                    sc:Show()
                else
                    sc:SetHeight(0.1)
                    sc:Hide()
                end
            end
        end
    end

    local pump, scheduleNextChunk
    pump = function()
        if ProfUI._drawGen ~= drawGen then return end
        local mf = WarbandNexus.UI and WarbandNexus.UI.mainFrame
        if not mf or not mf:IsShown() or mf.currentTab ~= "professions" then return end
        if not parent or not parent.GetParent then return end

        local fromIdx = idx
        local limit = math.min(idx + chunkSize - 1, #queue)
        for qi = fromIdx, limit do
            local job = queue[qi]
            local sectionContent = job.sectionContent
            local char = job.char
            if sectionContent and char then
                rowIndex = rowIndex + 1
                local sectionYOffset = sectionContent._wnProfRunningYOffset or 0
                local ok, nextYOffset, rowFrame = pcall(addon.DrawProfessionRow, addon, sectionContent, char, rowIndex, ctx.profStackW, sectionYOffset, ctx.currentPlayerKey)
                if ok and nextYOffset then
                    sectionContent._wnProfRunningYOffset = nextYOffset
                    if rowFrame and parent._wnProfNestedRows then
                        tinsert(parent._wnProfNestedRows, rowFrame)
                    end
                else
                    sectionContent._wnProfRunningYOffset = sectionYOffset + rowStride
                    if IsDebugModeEnabled and IsDebugModeEnabled() then
                        local who = (char and char.name) or "?"
                        DebugPrint(HEX.red .. "[ProfessionsUI] DrawProfessionRow failed for " .. tostring(who) .. ": " .. tostring(nextYOffset) .. "|r")
                    end
                end
            end
        end
        idx = limit + 1

        if idx > #queue then
            finalizeSectionHeights()
            if parent._wnProfRelayoutSectionStack then
                parent._wnProfRelayoutSectionStack()
            end
            if ctx.onComplete then ctx.onComplete() end
            if mf and mf.scroll and ns.UI.Factory and ns.UI.Factory.DeferScrollBarVisibility then
                ns.UI.Factory:DeferScrollBarVisibility(mf.scroll)
            end
            return
        end

        if mf and ns.UI_SyncMainTabScrollChrome and parent._wnProfEstimatedScrollBody then
            ns.UI_SyncMainTabScrollChrome(mf, parent, parent._wnProfEstimatedScrollBody)
        end
        scheduleNextChunk()
    end

    scheduleNextChunk = function()
        if idx <= #queue and C_Timer and C_Timer.After then
            C_Timer.After(0, pump)
        end
    end

    pump()
end

function ProfUI.UpdateRowConcentration(row, charData)
    if not row or not charData then return end
    local isCurrent = (row._wnCharKey == (ns.CharacterService and ns.CharacterService.ResolveCharactersTableKey and ns.CharacterService:ResolveCharactersTableKey(WarbandNexus)))
    local prof1 = PUI.GetCharacterProfessionForSlot and PUI.GetCharacterProfessionForSlot(charData, 1, isCurrent) or (charData.professions and charData.professions[1])
    local prof2 = PUI.GetCharacterProfessionForSlot and PUI.GetCharacterProfessionForSlot(charData, 2, isCurrent) or (charData.professions and charData.professions[2])
    if prof1 then
        PUI.UpdateProfessionLineConcentration(row, charData, prof1, 1, LINE1_Y)
    end
    if prof2 then
        PUI.UpdateProfessionLineConcentration(row, charData, prof2, 2, LINE2_Y)
    end
end

function ProfUI.TryRefreshLoggedInRow(msgCharKey, concentrationOnly)
    if not msgCharKey or not WarbandNexus then return false end
    local mf = WarbandNexus.UI and WarbandNexus.UI.mainFrame
    if not mf or not mf:IsShown() or mf.currentTab ~= "professions" then return false end
    local scrollChild = mf.scroll and mf.scroll:GetScrollChild()
    if not scrollChild or not scrollChild._wnProfNestedRows then return false end

    local U = ns.Utilities
    local canonMsgKey = (U and U.GetCanonicalCharacterKey and U:GetCanonicalCharacterKey(msgCharKey)) or msgCharKey
    local chars = ns.db and ns.db.global and ns.db.global.characters
    local charData = chars and (chars[canonMsgKey] or chars[msgCharKey])
    if not charData and chars then
        for k, v in pairs(chars) do
            if (U and U.GetCanonicalCharacterKey and U:GetCanonicalCharacterKey(k) == canonMsgKey) or k == msgCharKey then
                charData = v
                break
            end
        end
    end
    if not charData then return false end

    for ri = 1, #scrollChild._wnProfNestedRows do
        local row = scrollChild._wnProfNestedRows[ri]
        local ctx = row and row._wnProfPaintCtx
        local rowKey = row and row._wnCharKey
        local canonRowKey = (rowKey and U and U.GetCanonicalCharacterKey and U:GetCanonicalCharacterKey(rowKey)) or rowKey
        local isMatch = (rowKey and (rowKey == msgCharKey or rowKey == canonMsgKey))
            or (canonRowKey and (canonRowKey == canonMsgKey or canonRowKey == msgCharKey))
        if isMatch and ctx and ctx.sectionParent then
            if concentrationOnly then
                ProfUI.UpdateRowConcentration(row, charData)
                return true
            else
                local ok = pcall(WarbandNexus.DrawProfessionRow, WarbandNexus,
                    ctx.sectionParent, charData, ctx.rowIndex, ctx.width, ctx.yOffset, ctx.currentPlayerKey, row)
                if ok then
                    if row._wnGradientRefresh then
                        pcall(row._wnGradientRefresh)
                    end
                    return true
                end
            end
        end
    end
    return false
end

function WarbandNexus:TryRefreshProfessionsLoggedInRow(charKey, concentrationOnly)
    return ProfUI.TryRefreshLoggedInRow(charKey, concentrationOnly) == true
end

--- Tab switch (AbortTabOperations): clear session profession caches so GUID/API-heavy maps are not retained across tabs.
function WarbandNexus:AbortProfessionsTabWork()
    ProfUI.AbortChunkedRowPaint()
    PUI.InvalidateProfessionsTradeSessionCaches()
end

-- Session profession caches: register invalidation at load so data updates clear stale API/icon maps
-- even if DrawProfessionsTab has not run yet (e.g. professions module off).
do
    local Constants = ns.Constants
    local ev = Constants and Constants.EVENTS
    if ev then
        WarbandNexus.RegisterMessage(ProfessionsUIEvents, ev.RECIPE_DATA_UPDATED, PUI.InvalidateProfessionsTradeSessionCaches)
        WarbandNexus.RegisterMessage(ProfessionsUIEvents, ev.PROFESSION_DATA_UPDATED, PUI.InvalidateProfessionsTradeSessionCaches)
        WarbandNexus.RegisterMessage(ProfessionsUIEvents, ev.PROFESSION_EQUIPMENT_UPDATED, PUI.InvalidateProfessionsTradeSessionCaches)
        WarbandNexus.RegisterMessage(ProfessionsUIEvents, ev.CRAFTING_ORDERS_UPDATED, PUI.InvalidateProfessionsTradeSessionCaches)
    end
end

if ns.UI_RegisterTabViewportResize then
    ns.UI_RegisterTabViewportResize("professions", {
        mode = ns.UI_VIEWPORT_RESIZE_MODE and ns.UI_VIEWPORT_RESIZE_MODE.STRETCH_ROWS,
        tabKey = "professions",
        onLive = function(scrollChild, contentWidth, mf)
            PUI.ScheduleProfessionViewportRelayout(mf, scrollChild, contentWidth)
        end,
        stretch = PUI.ProfessionStretchRelayoutOpts,
        refreshHeader = true,
        onCommit = function(scrollChild, contentWidth, mf)
            local bodyW = PUI.ProfessionsBodyWidthFromViewport(contentWidth, scrollChild)
            local paintW
            if bodyW and bodyW > 0 then
                cachedRowWidth = bodyW
                PUI.InvalidateProfessionColumnLayout()
                scrollChild._wnProfBodyWidth = bodyW
                paintW = PUI.ResolveProfessionColumnHeaderInnerWidth(mf, scrollChild, bodyW)
                local side = scrollChild._wnProfContentSide or SIDE_MARGIN
                scrollChild._wnProfStackWidth = PUI.ProfessionStackBodyWidth(paintW, side)
            end
            PUI.EnsureProfessionColumnHeaderStrip(mf, scrollChild or mf.scrollChild, bodyW)
            PUI.RelayoutProfessionRowWidths(scrollChild or mf.scrollChild)
            local sc = scrollChild or mf.scrollChild
            if sc and sc._wnProfRelayoutSectionStack then
                sc._wnProfRelayoutSectionStack()
            end
            PUI.EnsureProfessionRowGradientScrollHook(mf)
            return true
        end,
    })
end
