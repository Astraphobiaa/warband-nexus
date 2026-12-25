--[[
    Warband Nexus - Character roster cache sig + safe money + storage row helpers.
    Split from DataService.lua (Lua 5.1 local limit).
    Loaded before Modules/DataService.lua.
]]

local _, ns = ...
local issecretvalue = issecretvalue

local MERGE_GUID_PREFIX = "\001g\001"
local MERGE_NAME_PREFIX = "\001n\001"

local _allCharsRosterCache = { sig = nil, list = nil }

local function ComputeCharactersRosterSig(chars)
    if not chars then return "0:0" end
    local n, acc = 0, 0
    for _, row in pairs(chars) do
        if type(row) == "table" then
            n = n + 1
            acc = acc + (tonumber(row.lastSeen) or 0)
            acc = acc + ((tonumber(row.level) or 0) * 1315423911)
        end
    end
    return tostring(n) .. ":" .. tostring(acc)
end

local function InvalidateGetAllCharactersCache()
    _allCharsRosterCache.sig = nil
    _allCharsRosterCache.list = nil
    -- Roster rows moved/merged/dropped: Utilities' guid + Name-Realm resolution index must rebuild.
    if ns.Utilities and ns.Utilities.InvalidateCharacterKeyIndex then
        ns.Utilities:InvalidateCharacterKeyIndex()
    end
end

--- GetMoney() may return a secret value (Midnight+); math.floor/tonumber on it throws.
--- When secret, nil or not a number (unready read), fall back to the last saved gold/silver/copper
--- from existingEntry if present, so an unread balance never overwrites the stored one with 0.
--- A live 0 against a stored non-zero balance is treated the same way (see Utilities:GetLiveCharacterMoneyCopper).
local function SafeGetMoneyCopperFromEntry(existingEntry)
    local U = ns.Utilities
    if U and U.GetLiveCharacterMoneyCopper then
        local stored = 0
        if existingEntry and type(existingEntry.gold) == "number" then
            stored = math.floor((existingEntry.gold or 0) * 10000 + (existingEntry.silver or 0) * 100 + (existingEntry.copper or 0))
        end
        return U:GetLiveCharacterMoneyCopper(stored)
    end
    local m = GetMoney()
    local n = nil
    if not (issecretvalue and issecretvalue(m)) and m ~= nil then
        n = tonumber(m)
    end
    if n then return math.floor(n) end
    if existingEntry and type(existingEntry.gold) == "number" then
        return math.floor((existingEntry.gold or 0) * 10000 + (existingEntry.silver or 0) * 100 + (existingEntry.copper or 0))
    end
    return 0
end

--- Fill missing name/realm on a roster row from its table index when possible.
local function EnsureCharNameRealm(data, key)
    if type(data) ~= "table" then return nil, nil end
    local name, realm = data.name, data.realm
    if (not name or name == "") or (not realm or realm == "") then
        local U = ns.Utilities
        if key and type(key) == "string" and U and U.SplitCharacterKey then
            local n, r = U:SplitCharacterKey(key)
            if n and r then
                name, realm = n, r
                data.name = name
                data.realm = realm
            end
        end
    end
    if name and realm and name ~= "" and realm ~= "" then
        return name, realm
    end
    return nil, nil
end

--- Index Name-Realm -> guid for rows that already store guid (cross-link legacy duplicates).
local function BuildGuidByNameRealmIndex(charsTbl)
    local guidByNameRealm = {}
    if type(charsTbl) ~= "table" then return guidByNameRealm end
    local U = ns.Utilities
    for key, data in pairs(charsTbl) do
        if type(data) == "table" then
            local name, realm = EnsureCharNameRealm(data, key)
            if name and realm and U and U.GetCharacterKey then
                local g = data.guid
                if type(g) ~= "string" or (issecretvalue and issecretvalue(g)) or g == "" then
                    if type(key) == "string" and not (issecretvalue and issecretvalue(key))
                        and key:sub(1, 7) == "Player-" then
                        g = key
                    end
                end
                if type(g) == "string" and not (issecretvalue and issecretvalue(g)) and g ~= "" then
                    local normalizedKey = U:GetCharacterKey(name, realm, data.surname)
                    if normalizedKey then
                        guidByNameRealm[normalizedKey] = g
                    end
                end
            end
        end
    end
    -- Legacy rows without guid: link to a guid-shaped sibling with the same name+realm.
    for key, data in pairs(charsTbl) do
        if type(data) == "table" then
            local name, realm = EnsureCharNameRealm(data, key)
            if name and realm and U and U.GetCharacterKey then
                local normalizedKey = U:GetCharacterKey(name, realm, data.surname)
                if normalizedKey and not guidByNameRealm[normalizedKey] then
                    for k2, d2 in pairs(charsTbl) do
                        if type(d2) == "table" then
                            local n2, r2 = EnsureCharNameRealm(d2, k2)
                            if n2 == name and r2 == realm then
                                local g2 = d2.guid
                                if (type(g2) ~= "string" or (issecretvalue and issecretvalue(g2)) or g2 == "")
                                    and type(k2) == "string" and not (issecretvalue and issecretvalue(k2))
                                    and k2:sub(1, 7) == "Player-" then
                                    g2 = k2
                                end
                                if type(g2) == "string" and not (issecretvalue and issecretvalue(g2))
                                    and g2 ~= "" then
                                    guidByNameRealm[normalizedKey] = g2
                                    break
                                end
                            end
                        end
                    end
                end
            end
        end
    end
    return guidByNameRealm
end

--- Stable merge bucket for duplicate roster rows (guid + legacy Name-Realm).
local function ComputeCharacterMergeKey(data, key, guidByNameRealm)
    if type(data) ~= "table" then return nil end
    local U = ns.Utilities
    local g = data.guid
    if type(g) == "string" and not (issecretvalue and issecretvalue(g)) and g ~= "" then
        return MERGE_GUID_PREFIX .. g
    end
    if type(key) == "string" and not (issecretvalue and issecretvalue(key))
        and key:sub(1, 7) == "Player-" then
        return MERGE_GUID_PREFIX .. key
    end
    local name, realm = EnsureCharNameRealm(data, key)
    if not name or not realm then return nil end
    local normalizedKey = (U and U.GetCharacterKey and U:GetCharacterKey(name, realm, data.surname)) or key
    if normalizedKey and guidByNameRealm and guidByNameRealm[normalizedKey] then
        return MERGE_GUID_PREFIX .. guidByNameRealm[normalizedKey]
    end
    local rowStorageKey = U and U.ResolveCharacterRowKey and U:ResolveCharacterRowKey(data)
    return MERGE_NAME_PREFIX .. (rowStorageKey or normalizedKey or key)
end

--- Resolve rename chains (A->B, B->C => A->C).
local function ResolveRenameChains(renames)
    if type(renames) ~= "table" then return end
    for loserKey, survivorKey in pairs(renames) do
        local visited = { [loserKey] = true }
        while renames[survivorKey] and not visited[survivorKey] do
            visited[survivorKey] = true
            survivorKey = renames[survivorKey]
        end
        renames[loserKey] = survivorKey
    end
end

--- Display roster: mergeKey -> char row (mutates winner rows in-place for gold merge).
---@return table mergeKey -> charData
---@return number duplicates rows folded into another row's entry (still separate in the DB)
local function BuildMergedCharacterRosterView(charsTbl)
    local seen = {}
    local duplicates = 0
    if type(charsTbl) ~= "table" then return seen, duplicates end
    local guidByNameRealm = BuildGuidByNameRealmIndex(charsTbl)
    local MS = ns.MigrationService

    for key, data in pairs(charsTbl) do
        if type(data) == "table" then
            local mergeKey = ComputeCharacterMergeKey(data, key, guidByNameRealm)
            if mergeKey then
                if seen[mergeKey] then
                    duplicates = duplicates + 1
                    local existingData = seen[mergeKey]
                    local existingTime = existingData.lastSeen or 0
                    local newTime = data.lastSeen or 0
                    if MS and MS.MergeCharacterRowPreserveWinner then
                        if newTime >= existingTime then
                            MS:MergeCharacterRowPreserveWinner(data, existingData)
                            data._key = key
                            seen[mergeKey] = data
                        else
                            MS:MergeCharacterRowPreserveWinner(existingData, data)
                        end
                    elseif newTime > existingTime then
                        data._key = key
                        seen[mergeKey] = data
                    end
                else
                    data._key = key
                    seen[mergeKey] = data
                end
            end
        end
    end
    local WN = ns.WarbandNexus
    if WN and WN.HealCharacterProfessions then
        for _, charData in pairs(seen) do
            WN:HealCharacterProfessions(charData)
        end
    end
    return seen, duplicates
end

--- DB cleanup: find duplicate roster indices and produce rename/remove maps.
---@return table renames oldKey -> survivorKey
---@return table toRemove loser keys
---@return number duplicateCount
local function CollectCharacterDuplicateRenames(charsTbl)
    local renames = {}
    local toRemove = {}
    local duplicateCount = 0
    if type(charsTbl) ~= "table" then return renames, toRemove, duplicateCount end

    local guidByNameRealm = BuildGuidByNameRealmIndex(charsTbl)
    local seen = {} -- mergeKey -> survivor table key

    for charKey, charData in pairs(charsTbl) do
        if type(charData) == "table" then
            local mergeKey = ComputeCharacterMergeKey(charData, charKey, guidByNameRealm)
            if mergeKey then
                if seen[mergeKey] then
                    local existingKey = seen[mergeKey]
                    local existingData = charsTbl[existingKey]
                    local existingTime = existingData and existingData.lastSeen or 0
                    local newTime = charData.lastSeen or 0
                    duplicateCount = duplicateCount + 1
                    -- GUID-first: the GUID-indexed row survives a Name-Realm duplicate regardless of
                    -- lastSeen. A login-race Name-Realm row is the newest by construction, and a rename
                    -- drops the loser's buckets wherever the survivor already has one, so "newest wins"
                    -- discarded the GUID row's bags / bank / gear for a near-empty snapshot.
                    local newIsGuid = type(charKey) == "string" and charKey:find("^Player%-") ~= nil
                    local existingIsGuid = type(existingKey) == "string" and existingKey:find("^Player%-") ~= nil
                    local preferNew
                    if newIsGuid ~= existingIsGuid then
                        preferNew = newIsGuid
                    else
                        preferNew = newTime > existingTime
                    end
                    if preferNew then
                        renames[existingKey] = charKey
                        toRemove[existingKey] = true
                        seen[mergeKey] = charKey
                    else
                        renames[charKey] = existingKey
                        toRemove[charKey] = true
                    end
                else
                    seen[mergeKey] = charKey
                end
            end
        end
    end

    ResolveRenameChains(renames)
    return renames, toRemove, duplicateCount
end

--- Merge duplicate roster rows in DB, remap subsidiary keys, delete losers. Idempotent.
---@param db table AceDB root
---@param migrationService table|nil MigrationService for merge/remap APIs
---@return number duplicateCount
local function ApplyCharacterRosterDeduplication(db, migrationService)
    if not db or not db.global or type(db.global.characters) ~= "table" then
        return 0
    end
    local MS = migrationService or ns.MigrationService
    local renames, toRemove, duplicateCount = CollectCharacterDuplicateRenames(db.global.characters)
    if duplicateCount <= 0 or not next(toRemove) then
        return 0
    end

    if MS and MS.ApplyCharacterKeyedStorageRenames and next(renames) then
        MS:ApplyCharacterKeyedStorageRenames(db, renames)
    end

    local chars = db.global.characters
    for loserKey in pairs(toRemove) do
        local survivorKey = renames[loserKey]
        local loserData = chars[loserKey]
        local survivorData = survivorKey and chars[survivorKey]
        -- The GUID row now survives even when the loser was seen more recently: take the loser's newer
        -- scalar fields (level, guild, spec, ...) so the alt does not show stale values. Identity and
        -- tracking stay with the survivor; 0 / "" never overwrite a real value.
        if survivorData and loserData
            and (tonumber(loserData.lastSeen) or 0) > (tonumber(survivorData.lastSeen) or 0) then
            for field, value in pairs(loserData) do
                local vt = type(value)
                if field ~= "guid" and field ~= "_key" and field ~= "isTracked" and field ~= "trackingConfirmed"
                    and not (issecretvalue and issecretvalue(value))
                    and ((vt == "number" and value ~= 0) or (vt == "string" and value ~= "") or vt == "boolean") then
                    survivorData[field] = value
                end
            end
        end
        if survivorData and loserData and MS and MS.MergeCharacterRowPreserveWinner then
            MS:MergeCharacterRowPreserveWinner(survivorData, loserData)
        end
        chars[loserKey] = nil
    end

    InvalidateGetAllCharactersCache()
    return duplicateCount
end

--- After `characters` row moves from legacy Name-Realm index to guid-shaped key, remap subsidiary tables once.
local function RelocateLegacyCharacterSlot(db, newKey, legacyKey)
    if not db or not db.global or not db.global.characters then return end
    if not newKey or not legacyKey or newKey == legacyKey then return end
    local legacyRow = db.global.characters[legacyKey]
    if not legacyRow then return end
    local newRow = db.global.characters[newKey]
    if type(newRow) ~= "table" then
        db.global.characters[newKey] = legacyRow
        newRow = legacyRow
    elseif type(legacyRow) == "table" then
        local MS = ns.MigrationService
        if MS and MS.MergeCharacterRowPreserveWinner then
            MS:MergeCharacterRowPreserveWinner(newRow, legacyRow)
        end
    end
    local MS = ns.MigrationService
    if MS and MS.ApplyCharacterKeyedStorageRenames then
        MS:ApplyCharacterKeyedStorageRenames(db, { [legacyKey] = newKey })
    end
    db.global.characters[legacyKey] = nil
    InvalidateGetAllCharactersCache()
end

--- Convert bag/bank table (bagIndex -> slotID -> item) to array for ItemsCacheService (avoids full character save from scan path).
local function tableToItemArrayForStorage(tbl)
    if not tbl or type(tbl) ~= "table" then return nil end
    local arr = {}
    for bagIndex, bagData in pairs(tbl) do
        if type(bagData) == "table" then
            for slotID, item in pairs(bagData) do
                if type(item) == "table" and item.itemID then
                    arr[#arr + 1] = {
                        actualBagID = item.actualBagID or bagIndex,
                        bagID = item.actualBagID or bagIndex,
                        slotIndex = slotID,
                        slot = slotID,
                        itemID = item.itemID,
                        itemLink = item.itemLink,
                        stackCount = item.stackCount or 1,
                        quality = item.quality,
                        isBound = item.isBound or false,
                    }
                end
            end
        end
    end
    return #arr > 0 and arr or nil
end

local function ReadableText(value)
    if issecretvalue and issecretvalue(value) then return nil end
    return type(value) == "string" and value ~= "" and value or nil
end

---The base line of an entry; a slot rebuilt from the expansion list may hold a child line.
local function BaseSkillLine(entry)
    if issecretvalue and issecretvalue(entry.skillLine) then return nil end
    local line = tonumber(entry.skillLine)
    local PS = ns.ProfessionServiceShared
    return line and PS and PS.MIDNIGHT_SKILLLINE_TO_PARENT and PS.MIDNIGHT_SKILLLINE_TO_PARENT[line] or line
end

---The line only has to match different names: they are localized, and the client language can change.
---Both names must be readable.
local function IsSameProfession(a, b)
    if a.name == b.name then return true end
    local line = BaseSkillLine(a)
    return line ~= nil and line > 0 and line == BaseSkillLine(b)
end

--- Complete the primary slots of a live reading with the stored ones it misses.
--- GetProfessions() can return 1 of 2 primaries while the profession system loads, so one read missing
--- a profession proves nothing. It only counts as unlearned when two reads at least 60 s apart, both
--- taken 30 s+ into the session, miss it. A slot number is no identity: with one primary left the live
--- list may move it into slot 1, so a missing one keeps its own slot when that is free and else takes the
--- other one. Which of two missing ones was replaced is a guess then, so a read that lists fewer than two
--- marks the row (professionReadPartial) and OnProfessionChanged purges nothing by comparing names.
---@param row table character row; row.professions is the stored list
---@param newData table live list, completed in place
--- A read without any primary needs the longer gap: both professions gone is rarer than a slow client.
---@return table confirmedDrop [name] = true; also the old name of a profession listed under another one
--- (changed client language), which PurgeDroppedProfession renames instead of deleting
local function MergePrimaryProfessions(row, newData, now, sessionStartedAt)
    local confirmedDrop = {}
    row.professionReadPartial = not (newData[1] and newData[2]) or nil
    local stored = type(row.professions) == "table" and row.professions or {}
    local canJudge = next(newData) ~= nil and now - (sessionStartedAt or now) >= 30
    local dropAfter = (newData[1] or newData[2]) and 60 or 600
    for i = 1, 2 do
        if newData[i] and not ReadableText(newData[i].name) then canJudge = false end
    end
    local pending = type(row.professionDropPending) == "table" and row.professionDropPending or {}
    local stillPending = {}
    local missing = {}
    for slot = 1, 2 do
        local old = stored[slot]
        local name = type(old) == "table" and ReadableText(old.name)
        if name then
            local listed, sameName = false, false
            for i = 1, 2 do
                local liveName = newData[i] and ReadableText(newData[i].name)
                if liveName and IsSameProfession(newData[i], old) then
                    listed = true
                    sameName = sameName or liveName == name
                end
            end
            if listed then
                if not sameName then confirmedDrop[name] = true end
            else
                local firstSeen = tonumber(pending[name])
                if canJudge and firstSeen and now - firstSeen >= dropAfter then
                    confirmedDrop[name] = true
                else
                    stillPending[name] = firstSeen or canJudge and now or nil
                    missing[#missing + 1] = slot
                end
            end
        end
    end
    local homeless = {}
    for i = 1, #missing do
        local slot = missing[i]
        if newData[slot] then homeless[#homeless + 1] = stored[slot] else newData[slot] = stored[slot] end
    end
    for i = 1, #homeless do
        local slot = not newData[1] and 1 or not newData[2] and 2
        if slot then
            newData[slot] = homeless[i]
        else
            -- Both slots taken: another profession replaced it, nothing is left to wait for.
            stillPending[homeless[i].name] = nil
        end
    end
    row.professionDropPending = next(stillPending) and stillPending or nil
    return confirmedDrop
end

ns.DataServiceRoster = {
    MergePrimaryProfessions = MergePrimaryProfessions,
    cache = _allCharsRosterCache,
    ComputeCharactersRosterSig = ComputeCharactersRosterSig,
    InvalidateGetAllCharactersCache = InvalidateGetAllCharactersCache,
    SafeGetMoneyCopperFromEntry = SafeGetMoneyCopperFromEntry,
    RelocateLegacyCharacterSlot = RelocateLegacyCharacterSlot,
    tableToItemArrayForStorage = tableToItemArrayForStorage,
    BuildGuidByNameRealmIndex = BuildGuidByNameRealmIndex,
    ComputeCharacterMergeKey = ComputeCharacterMergeKey,
    BuildMergedCharacterRosterView = BuildMergedCharacterRosterView,
    CollectCharacterDuplicateRenames = CollectCharacterDuplicateRenames,
    ResolveRenameChains = ResolveRenameChains,
    ApplyCharacterRosterDeduplication = ApplyCharacterRosterDeduplication,
}
