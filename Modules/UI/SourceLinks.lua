--[[
    Warband Nexus - Source links
    Turns a source line into a click target: an achievement opens in the achievement journal, a raid or
    dungeon (at the boss, when the source names one) in the Encounter Journal, a zone on the world map.
    Blizzard's source text carries names only, so names are matched exactly against the client's own
    lists; a name that matches nothing stays plain text.

    ref = { kind = "achievement", id = number|nil, name = string|nil }
        | { kind = "zone", zone = string, npc = string|nil }   raid / dungeon / zone, npc narrows the instance
        | { kind = "boss", zone = string, npc = string }       links only when npc is a boss of that instance

    API used (Gethe/wow-ui-source live 12.1.7.71586, 2026-12-28): C_Map.OpenWorldMap(uiMapID) (restricted,
    so never in combat), EncounterJournal_OpenJournal(difficultyID, instanceID, encounterID),
    EJ_GetInstanceInfo, EJ_GetEncounterInfoByIndex(index, journalInstanceID), C_Map.GetMapChildrenInfo.
]]

local _, ns = ...

local WarbandNexus = ns.WarbandNexus
local Utilities = ns.Utilities
local issecretvalue = issecretvalue

local COSMIC_MAP_ID = 946
local JOURNAL_INSTANCE_SCAN_MAX = 2600 -- same bound as TryCounterService_Instance
local MAX_ENCOUNTERS = 40
local LINK_HEX = "|cff00ff00" -- the achievement link green the source lines always used

-- Client data, fixed for the session. An empty scan is not kept: the client may still be loading.
local instancesByName, mapsByName
-- mimari-izin(bayat): pure result of the two lists above, written only once both are loaded; they are
-- client data that cannot change before a /reload, which also clears this table.
local targetCache = {}

local function CleanName(name)
    if issecretvalue and issecretvalue(name) then return nil end
    if type(name) ~= "string" then return nil end
    name = name:gsub("^%s+", ""):gsub("[%s%.]+$", "")
    if name == "" then return nil end
    return name
end

local function Key(name)
    name = CleanName(name)
    return name and name:lower() or nil
end

local function HasJournal()
    if not EJ_GetInstanceInfo then return false end
    return not WarbandNexus.SupportsFeature or WarbandNexus:SupportsFeature("encounterJournal") == true
end

local function Instances()
    if instancesByName then return instancesByName end
    if not HasJournal() then return nil end
    local index = {}
    for id = 1, JOURNAL_INSTANCE_SCAN_MAX do
        local ok, name = pcall(EJ_GetInstanceInfo, id)
        local key = ok and Key(name)
        if key then
            index[key] = index[key] or {}
            table.insert(index[key], { kind = "instance", id = id, label = CleanName(name) })
        end
    end
    if next(index) then instancesByName = index end
    return index
end

local function MapParentName(parentMapID)
    if not parentMapID or not (C_Map and C_Map.GetMapInfo) then return nil end
    local ok, info = pcall(C_Map.GetMapInfo, parentMapID)
    return ok and info and CleanName(info.name) or nil
end

--- [lower name] = { targets, dungeonOnly }. One entry per parent map: phased copies of a zone share it.
local function Maps()
    if mapsByName then return mapsByName end
    if not (C_Map and C_Map.OpenWorldMap and C_Map.GetMapChildrenInfo and Enum and Enum.UIMapType) then return nil end
    local index = {}
    local types = { Enum.UIMapType.Zone, Enum.UIMapType.Continent, Enum.UIMapType.Orphan, Enum.UIMapType.Micro,
        Enum.UIMapType.Dungeon }
    for t = 1, 5 do
        local ok, children
        if types[t] then ok, children = pcall(C_Map.GetMapChildrenInfo, COSMIC_MAP_ID, types[t], true) end
        if ok and type(children) == "table" then
            table.sort(children, function(a, b) return a.mapID < b.mapID end)
            for i = 1, #children do
                local info = children[i]
                local key = Key(info.name)
                local entry = key and index[key]
                if key and not entry then
                    entry = { type = types[t], parents = {}, targets = {} }
                    index[key] = entry
                end
                -- A better map type claimed the name already (types are in order of preference).
                if entry and entry.type == types[t] and not entry.parents[info.parentMapID or 0] then
                    entry.parents[info.parentMapID or 0] = true
                    entry.targets[#entry.targets + 1] = { kind = "map", id = info.mapID, label = CleanName(info.name),
                        parentMapID = info.parentMapID }
                end
            end
        end
    end
    if next(index) then mapsByName = index end
    return index
end

--- Journal encounter of `instanceID` with this exact name.
local function FindEncounter(instanceID, npcKey)
    if not EJ_GetEncounterInfoByIndex then return nil end
    for i = 1, MAX_ENCOUNTERS do
        local ok, name, _, encounterID = pcall(EJ_GetEncounterInfoByIndex, i, instanceID)
        if not ok then return nil end
        if issecretvalue and (issecretvalue(name) or issecretvalue(encounterID)) then return nil end
        if not name then return nil end
        if Key(name) == npcKey then return encounterID, CleanName(name) end
    end
    return nil
end

local function BossTarget(instances, npcKey)
    for i = 1, instances and npcKey and #instances or 0 do
        local encounterID, name = FindEncounter(instances[i].id, npcKey)
        if encounterID then
            return { kind = "instance", id = instances[i].id, encounterID = encounterID,
                label = instances[i].label .. " - " .. name }
        end
    end
    return nil
end

local function ResolveZoneName(zone, npcKey, bossOnly)
    local key = Key(zone)
    if not key then return nil end
    local instanceIndex = Instances()
    local instances = instanceIndex and instanceIndex[key]
    local boss = BossTarget(instances, npcKey)
    if boss then return { boss } end
    if bossOnly then return nil end
    local mapIndex = Maps()
    local maps = mapIndex and mapIndex[key]
    -- An outdoor zone can share its name with an instance (Zul'Aman): without a boss it means the zone.
    if instances and not (maps and maps.type ~= Enum.UIMapType.Dungeon) then return instances end
    return maps and maps.targets or nil
end

local function ResolveAchievement(ref)
    local id = ref.id
    if not id and ref.name and WarbandNexus.FindAchievementIDByName then
        id = WarbandNexus:FindAchievementIDByName(ref.name)
    end
    if not id then return nil end
    local name
    if GetAchievementInfo then
        local ok, _, achName = pcall(GetAchievementInfo, id)
        name = ok and CleanName(achName) or nil
    end
    return { { kind = "achievement", id = id, label = name or CleanName(ref.name) or tostring(id) } }
end

---What a click on this source opens; several targets when the name is not unique (Nagrand).
---@return table|nil targets list of { kind = "achievement"|"instance"|"map", id, label, encounterID }
function ns.UI_ResolveSourceRef(ref)
    if type(ref) ~= "table" then return nil end
    if ref.kind == "achievement" then return ResolveAchievement(ref) end
    local zone, npcKey = CleanName(ref.zone), Key(ref.npc)
    if not zone then return nil end
    local cacheKey = ref.kind .. "\0" .. zone .. "\0" .. (npcKey or "")
    local cached = targetCache[cacheKey]
    if cached ~= nil then return cached or nil end

    local targets = ResolveZoneName(zone, npcKey, ref.kind == "boss")
    if not targets and zone:find(",", 1, true) then
        -- "Zone: Icecrown, The Storm Peaks"
        targets = {}
        for part in zone:gmatch("[^,]+") do
            local found = ResolveZoneName(part, npcKey, ref.kind == "boss")
            for i = 1, found and #found or 0 do targets[#targets + 1] = found[i] end
        end
        if #targets == 0 then targets = nil end
    end
    if not targets then
        local bare = zone:match("^(.-)%s*%b()$") -- "Icecrown Citadel (25 Player)"
        targets = bare and ResolveZoneName(bare, npcKey, ref.kind == "boss") or nil
    end
    -- No answer is final before both lists are loaded: without the journal a raid resolves to its map.
    if mapsByName and (instancesByName or not HasJournal()) then
        targetCache[cacheKey] = targets or false
    end
    return targets
end

---Changes when a list that names are matched against becomes available: cached lines are then outdated.
function ns.UI_SourceLinkState()
    local achievements = WarbandNexus.HasAchievementNames and WarbandNexus:HasAchievementNames()
    return (instancesByName and 1 or 0) + (mapsByName and 2 or 0) + (achievements and 4 or 0)
end

---Link markup for a source value, or nil when nothing can be opened for it.
function ns.UI_SourceLinkText(ref, value)
    if not ns.UI_ResolveSourceRef(ref) then return nil end
    return LINK_HEX .. "[" .. tostring(value) .. "]|r"
end

local function OpenInstance(target)
    if not EncounterJournal_OpenJournal and Utilities and Utilities.SafeLoadAddOn then
        Utilities:SafeLoadAddOn("Blizzard_EncounterJournal")
    end
    if EncounterJournal_OpenJournal then
        pcall(EncounterJournal_OpenJournal, nil, target.id, target.encounterID)
    end
end

function ns.UI_OpenSourceTarget(target)
    if not target then return end
    -- Panels and the world map are protected in combat.
    if InCombatLockdown() then
        WarbandNexus:Print(ERR_NOT_IN_COMBAT or "You can't do that while in combat")
        return
    end
    if target.kind == "achievement" then
        if ns.UI_OpenAchievementInJournal then ns.UI_OpenAchievementInJournal(target.id) end
    elseif target.kind == "instance" then
        OpenInstance(target)
    elseif target.kind == "map" then
        pcall(C_Map.OpenWorldMap, target.id)
    end
end

local HINT = {
    achievement = { "SOURCE_LINK_ACHIEVEMENT", "Click to open the achievement" },
    instance = { "SOURCE_LINK_JOURNAL", "Click to open the Adventure Guide" },
    map = { "SOURCE_LINK_MAP", "Click to open the map" },
}

local function LinkOnEnter(btn)
    local targets = ns.UI_ResolveSourceRef(btn._wnRef)
    if not targets or not ns.UI_SafeSetGameTooltipOwner(btn, "ANCHOR_TOPLEFT") then return end
    local tr, tg, tb = ns.UI_GetTooltipTitleColor()
    local br, bg, bb = ns.UI_GetTooltipBodyColor()
    local dr, dg, db = ns.UI_GetTooltipDescColor()
    GameTooltip:SetText(targets[1].label, tr, tg, tb)
    if #targets > 1 then
        for i = 1, #targets do
            local parent = MapParentName(targets[i].parentMapID)
            GameTooltip:AddLine(targets[i].label .. (parent and (" (" .. parent .. ")") or ""), br, bg, bb)
        end
    end
    local hint = HINT[targets[1].kind]
    GameTooltip:AddLine((ns.L and ns.L[hint[1]]) or hint[2], dr, dg, db)
    if #targets > 1 then
        GameTooltip:AddLine((ns.L and ns.L["SOURCE_LINK_NEXT"]) or "Click again for the next one", dr, dg, db)
    end
    GameTooltip:Show()
end

local function LinkOnLeave() ns.UI_SafeHideGameTooltip() end

local function LinkOnClick(btn)
    local targets = ns.UI_ResolveSourceRef(btn._wnRef)
    if not targets then return end
    local index = (btn._wnNext or 0) % #targets + 1
    btn._wnNext = index
    ns.UI_OpenSourceTarget(targets[index])
end

--- The card below keeps its own right-click (try count popup).
local function LinkOnMouseDown(btn, button)
    if button ~= "RightButton" then return end
    local parent = btn:GetParent()
    local handler = parent and parent:GetScript("OnMouseDown")
    if handler then handler(parent, button) end
end

---Make a source FontString clickable, or remove its link (`ref` nil / nothing to open).
---Call after SetText: the button is as wide as the text. It is created once per FontString.
function ns.UI_SetSourceLink(fontString, ref)
    if not fontString then return end
    local btn = fontString._wnSourceLink
    if not ref or not ns.UI_ResolveSourceRef(ref) then
        if btn then btn._wnRef = nil; btn:Hide() end
        return
    end
    if not btn then
        btn = ns.UI.Factory:CreateButton(fontString:GetParent(), 10, 10, true)
        btn:ClearAllPoints()
        btn:SetPoint("TOPLEFT", fontString, "TOPLEFT", 0, 0)
        btn:SetPoint("BOTTOMLEFT", fontString, "BOTTOMLEFT", 0, 0)
        btn:RegisterForClicks("LeftButtonUp")
        btn:SetScript("OnEnter", LinkOnEnter)
        btn:SetScript("OnLeave", LinkOnLeave)
        btn:SetScript("OnClick", LinkOnClick)
        btn:SetScript("OnMouseDown", LinkOnMouseDown)
        fontString._wnSourceLink = btn
    end
    -- Only the text is the link: the rest of the line keeps the card's own click (expand).
    btn:SetWidth(math.max(1, fontString:GetStringWidth() or 1))
    if btn._wnRef ~= ref then btn._wnRef, btn._wnNext = ref, nil end
    btn:Show()
end

---Links for source text painted line by line ("Zone: Icecrown"): each linkable value becomes link
---markup in place.
---@param lines string[] painted lines, edited in place
---@return table refs [line index] = ref
function ns.UI_LinkSourceLines(lines)
    local refs, values = {}, {}
    local dropLabel = Key(BATTLE_PET_SOURCE_1 or "Drop")
    local achievementLabel = Key(BATTLE_PET_SOURCE_6 or "Achievement")
    local npc
    for i = 1, #lines do
        -- frFR writes a no-break space before the colon.
        local label, value = WarbandNexus:CleanSourceText(lines[i]):gsub("\194\160", " "):match("^%s*([^:]-)%s*:%s*(.-)%s*$")
        label = Key(label)
        if label and value and value ~= "" then
            values[i] = value
            if label == dropLabel then
                npc = value
                refs[i] = { kind = "boss", npc = value }
            elseif label == achievementLabel then
                refs[i] = { kind = "achievement", name = value }
            else
                refs[i] = { kind = "zone", zone = value }
            end
        end
    end
    local zone
    for i = 1, #lines do
        local ref = refs[i]
        if ref and ref.kind == "zone" then
            ref.npc = npc
            if ns.UI_ResolveSourceRef(ref) then zone = zone or ref.zone end
        end
    end
    for i = 1, #lines do
        local ref = refs[i]
        if ref and ref.kind == "boss" then ref.zone = zone end
        local link = ref and ns.UI_SourceLinkText(ref, values[i])
        local first, last
        if link then first, last = lines[i]:find(values[i], 1, true) end
        if first then
            lines[i] = lines[i]:sub(1, first - 1) .. link .. lines[i]:sub(last + 1)
        else
            refs[i] = nil
        end
    end
    return refs
end
