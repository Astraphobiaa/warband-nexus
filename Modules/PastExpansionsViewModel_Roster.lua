--[[
    PastExpansionsViewModel_Roster: the whole Retail Legacy tab as one model: sections, rows and summary.
    Rows come from PastExpansionsViewModel. Reads SavedVariables only; no frames.
]]
local _, ns = ...
local WarbandNexus = ns.WarbandNexus
local VM = assert(ns.PastExpansionsViewModel, "PastExpansionsViewModel_Roster: load Modules/PastExpansionsViewModel.lua first")
local format = string.format
local FAVORITES, REGULAR = "favorites", "regular"

local L = VM.L

-- Sections: Favorites, the user's custom sections, then everyone else (same as Professions, PvE and PvP)

local function SortSection(addon, list, orderKey)
    local CS = ns.CharacterService
    CS:SortCharacterRosterList(list, addon.db.profile, orderKey, {
        tabId = "pastExpansions",
        isLoggedInFn = function(char) return CS:IsLoggedInCharacterRow(addon, ns.UI_GetCharKey(char)) end,
        getCharKeyFn = function(char) return ns.UI_GetCharKey(char) end,
    })
end

--- Tracked characters as { { id = "favorites"|"regular"|"group_*", groupId, name, characters }, ... }.
--- Empty sections are left out, and so are those the tab's filter hides.
function VM.CollectSections(addon)
    local CS, profile = ns.CharacterService, addon.db.profile
    CS:EnsureCustomCharacterSectionsProfile(profile)
    local groups = CS:BuildOrderedCustomCharacterGroups(profile, CS:GetTabSortKey(profile, "pastExpansions"))
    local sections, byGroup = { { id = FAVORITES, characters = {} } }, {}
    for i = 1, #groups do
        local id = groups[i].id
        local section = { id = CS:GetCustomGroupListKey(id), groupId = id, name = groups[i].name, characters = {} }
        sections[#sections + 1], byGroup[id] = section, section
    end
    sections[#sections + 1] = { id = REGULAR, characters = {} }
    local all = addon:GetAllCharacters()
    for i = 1, #all do
        local char = all[i]
        if char.isTracked ~= false then
            local key = ns.UI_GetCharKey(char)
            -- A section wins over Favorites, as on every other tab.
            local section = byGroup[CS:GetCharacterCustomSectionId(addon, key) or false]
                or (CS:IsFavoriteCharacter(addon, key) and sections[1]) or sections[#sections]
            section.characters[#section.characters + 1] = char
        end
    end
    local filter = profile.pastExpansionsSectionFilter and profile.pastExpansionsSectionFilter.sectionKey or "all"
    local out = {}
    for i = 1, #sections do
        local section = sections[i]
        if #section.characters > 0 and (filter == "all" or filter == section.id) then
            SortSection(addon, section.characters, section.id)
            if section.groupId then
                CS:PartitionFavoritesFirst(addon, section.characters, ns.UI_GetCharKey)
            end
            out[#out + 1] = section
        end
    end
    return out
end

--- Characters per covenant, covenants nobody has at maximum Renown, and everything ready to collect.
function VM.Summarize(rows)
    local s = { perCovenant = {}, noCovenant = 0, unread = 0, recorded = 0, total = #rows, ready = 0, atMax = {} }
    for i = 1, #rows do
        local data = rows[i].char.pastExpansions
        local c = type(data) == "table" and data.covenant
        if c and c.active then
            s.perCovenant[c.active] = (s.perCovenant[c.active] or 0) + 1
            for id, renown in pairs(c.renown) do
                if c.renownMax[id] and renown >= c.renownMax[id] then s.atMax[id] = true end
            end
        elseif rows[i].scanned and data.noCovenant then
            s.noCovenant = s.noCovenant + 1
        end
        if rows[i].scanned then s.recorded = s.recorded + 1 else s.unread = s.unread + 1 end
        s.ready = s.ready + rows[i].ready
    end
    return s
end

--- Line under the tab title.
function VM.SubtitleText(s)
    if s.unread == 0 then return L("PASTEXP_SUBTITLE", "Past expansion progress of every character") end
    return format(L("PASTEXP_RECORDED_FMT", "%d of %d characters recorded. Log in to a character once to record it."),
        s.recorded, s.total)
end

--- Summary as two lines of text.
function VM.SummaryText(s)
    local counts, missing = {}, {}
    for _, id in ipairs(VM.COVENANT_IDS) do
        counts[#counts + 1] = format("%s %d", VM.CovenantName(id), s.perCovenant[id] or 0)
        if not s.atMax[id] then missing[#missing + 1] = VM.CovenantName(id) end
    end
    counts[#counts + 1] = format("%s %d", L("PASTEXP_NO_COVENANT", "No covenant"), s.noCovenant)
    local second = {}
    if #missing > 0 then
        second[1] = format(L("PASTEXP_NOT_MAXED_FMT", "No recorded maximum Renown: %s"), table.concat(missing, ", "))
    end
    second[#second + 1] = format(L("PASTEXP_READY_TOTAL_FMT", "Ready to collect: %d"), s.ready)
    return table.concat(counts, "  |  "), table.concat(second, "  |  ")
end

--- Everything the tab draws. `isExpanded(key, isCurrent)` is the view's UI state.
function VM.Build(isExpanded, now)
    local addon = WarbandNexus
    now = now or GetServerTime()
    local sections, rows = VM.CollectSections(addon), {}
    for i = 1, #sections do
        local section = sections[i]
        section.rows = {}
        for k = 1, #section.characters do
            local char = section.characters[k]
            local key = ns.UI_GetCharKey(char)
            local isCurrent = ns.CharacterService:IsLoggedInCharacterRow(addon, key)
            local row = VM.BuildRow(char, key, now, isExpanded(key, isCurrent), function(currencyID)
                local currency = addon:GetCurrencyData(currencyID, key)
                return currency and tonumber(currency.quantity)
            end)
            row.isFavorite = ns.CharacterService:IsFavoriteCharacter(addon, key)
            row.isCurrent = isCurrent
            section.rows[k], rows[#rows + 1] = row, row
        end
    end
    return { sections = sections, rows = rows, summary = VM.Summarize(rows) }
end
