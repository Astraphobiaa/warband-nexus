--[[
    Warband Nexus - Character Service
    Manages character tracking, favorites, and character-specific operations
    Extracted from Core.lua for proper separation of concerns

    Tracking dialogs: Modules/UI/CharacterTrackingDialog.lua (view layer).
]]

local ADDON_NAME, ns = ...
local issecretvalue = issecretvalue
local E = ns.Constants.EVENTS
local tremove = table.remove
local wipe = table.wipe

-- Debug print helper
local DebugPrint = ns.DebugPrint
---@class CharacterService
local CharacterService = {}
ns.CharacterService = CharacterService

--- Canonical storage key for an inbound character key; falls back to the raw key when the roster
--- cannot resolve it. `GetCanonicalCharacterKey` is a `:` method - calling it as a plain function
--- passes the key as `self` and silently returns nil, which used to defeat every canonical lookup.
local function CanonCharKey(charKey)
    if not charKey or charKey == "" then return charKey end
    local U = ns.Utilities
    if not U or not U.GetCanonicalCharacterKey then return charKey end
    local canon = U:GetCanonicalCharacterKey(charKey)
    if canon and canon ~= "" then
        return canon
    end
    return charKey
end

--- Key used in `profile.characterGroupAssignments` (canonical when Utilities is available).
local function AssignKeyFromCharKey(charKey)
    if not charKey or charKey == "" then return nil end
    return CanonCharKey(charKey)
end

--- Clear every assignment alias for `charKey` (raw, canonical, and any legacy key that resolves to
--- the same character) so an unfavorite later cannot resurrect a stale section.
local function ClearBothAssignKeys(assign, charKey)
    if not assign or not charKey or charKey == "" then return end
    local k1 = charKey
    local k2 = AssignKeyFromCharKey(charKey)
    assign[k1] = nil
    if k2 and k2 ~= k1 then
        assign[k2] = nil
    end
    local canon = k2 or k1
    for k in pairs(assign) do
        if k ~= k1 and k ~= k2 and CanonCharKey(k) == canon then
            assign[k] = nil
        end
    end
end

--- Remove every stored favorite alias of `charKey` (exact or resolving to the same character).
---@return boolean removed
local function RemoveFavoriteAliases(favorites, charKey)
    if not favorites or not charKey or charKey == "" then return false end
    local removed = false
    for i = #favorites, 1, -1 do
        local favKey = favorites[i]
        if favKey == charKey or (favKey and favKey ~= "" and CanonCharKey(favKey) == charKey) then
            tremove(favorites, i)
            removed = true
        end
    end
    return removed
end

--- Favorites and custom sections are mutually exclusive: drop the section assignment and the
--- per-character section lock so the character renders in the Favorites block.
local function ClearSectionForFavorite(profile, charKey)
    if not profile or not charKey or charKey == "" then return end
    if profile.characterGroupAssignments then
        ClearBothAssignKeys(profile.characterGroupAssignments, charKey)
    end
    local locked = profile.characterLockedAssignments
    if type(locked) == "table" then
        locked[charKey] = nil
        local storeKey = AssignKeyFromCharKey(charKey)
        if storeKey then locked[storeKey] = nil end
    end
end

-- Profiles already healed this session (weak keys: profile switches drop out on their own).
local favoriteSectionHealed = setmetatable({}, { __mode = "k" })

--- Legacy data (v3.x "section outranks favorite") can hold a favorite that is also assigned to a
--- section. Favorites win: clear those assignments once per profile per session so every tab that
--- buckets through GetCharacterCustomSectionId sees mutually exclusive data.
local function HealFavoriteSectionOverlap(addon, profile)
    if favoriteSectionHealed[profile] then return end
    favoriteSectionHealed[profile] = true
    local favorites = addon.db and addon.db.global and addon.db.global.favoriteCharacters
    if not favorites or #favorites == 0 then return end
    if not profile.characterGroupAssignments or not next(profile.characterGroupAssignments) then return end
    for i = 1, #favorites do
        local favKey = favorites[i]
        if favKey and favKey ~= "" then
            ClearSectionForFavorite(profile, CanonCharKey(favKey))
            if CanonCharKey(favKey) ~= favKey then
                ClearSectionForFavorite(profile, favKey)
            end
        end
    end
end

-- CHARACTER TRACKING

--- WoW Forever game rules are per character (ruleset, Self-Found), but the client only answers
--- for the one logged in -- so they are persisted on that character's row and every row reads
--- its own. Called on tracking confirm and on every character save (DataService), so a row
--- created before the ruleset could be read picks it up on the next login.
--- C_PlayerInfo.IsSelfFoundActive() -> active:bool (client APIDocumentation, Forever build).
---@param entry table characters row of the LOGGED-IN character
function CharacterService:CaptureGameRules(entry)
    if type(entry) ~= "table" then return end
    if not (ns.Capabilities and ns.Capabilities.IsForeverClient and ns.Capabilities.IsForeverClient()) then
        return
    end
    local rules = {}
    -- Live ruleset (Hardcore / PvP / RP / PvE) first, else the type encoded in a stored realm
    -- name (rows saved while Forever still returned realm names, e.g. "CAMWOWEU4Realm5PvE").
    local U = ns.Utilities
    local realmNow = GetNormalizedRealmName and GetNormalizedRealmName()
    if issecretvalue and issecretvalue(realmNow) then realmNow = nil end
    if realmNow == "" then realmNow = nil end
    rules.ruleset = U and U.GetRealmTypeLabel and U:GetRealmTypeLabel(realmNow or entry.realm) or nil
    if type(C_PlayerInfo) == "table" and type(C_PlayerInfo.IsSelfFoundActive) == "function" then
        local okSF, sf = pcall(C_PlayerInfo.IsSelfFoundActive)
        if okSF and not (issecretvalue and issecretvalue(sf)) then
            rules.selfFound = sf and true or false
        end
    end
    entry.gameRules = rules
end

---Confirm character tracking status and update database
---@param addon table The WarbandNexus addon instance
---@param charKey string Character key ("Name-Realm")
---@param isTracked boolean Whether to track this character
function CharacterService:ConfirmCharacterTracking(addon, charKey, isTracked)
    if not addon.db or not addon.db.global then return end
    
    -- Initialize character entry if it doesn't exist
    if not addon.db.global.characters then
        addon.db.global.characters = {}
    end

    local chars = addon.db.global.characters

    -- One row per character before flipping a flag: with a GUID row and its Name-Realm copy both
    -- present, only one was flipped and the roster merge ("tracked wins") put the other's back --
    -- untracking looked like it did nothing.
    if addon.CollapseCharacterRosterDuplicates then addon:CollapseCharacterRosterDuplicates() end

    -- Another character's row (the Characters-tab toggle and right-click menu work on every row):
    -- flip that row's flags only. GetCharactersTablePersistKey below always resolves to the LOGGED-IN
    -- player, so an alt key routed through it merged the alt row into the current one, deleted the
    -- alt row, and untracked the current character; next login CleanupOrphanedData then purged every
    -- GUID-keyed bucket the alt owned. (fixed 2026-10-21)
    local otherKey = self:ResolveOtherCharacterRowKey(addon, charKey)
    if otherKey then
        local row = chars[otherKey]
        row.isTracked = isTracked
        row.trackingConfirmed = true
        if ns.Utilities and ns.Utilities.InvalidateCharacterKeyIndex then
            ns.Utilities:InvalidateCharacterKeyIndex()
        end
        -- Re-tracked alt: fold its Name-Realm buckets back onto the row key (see the self path below).
        if isTracked and row.name and row.realm then
            local U = ns.Utilities
            local MS = ns.MigrationService
            local legacyKey = U and U.GetCharacterKey and U:GetCharacterKey(row.name, row.realm, row.surname)
            if legacyKey and MS and MS.FoldLegacySubsidiaryBuckets then
                MS:FoldLegacySubsidiaryBuckets(addon.db, legacyKey, otherKey)
            end
        end
        addon:SendMessage(E.CHARACTER_TRACKING_CHANGED, {
            charKey = otherKey,
            isTracked = isTracked
        })
        return
    end

    local persistKey = self:GetCharactersTablePersistKey(addon, charKey) or charKey
    if not persistKey then return end

    -- Collapse legacy Name-Realm slot into GUID (or other canonical) slot without dropping fields.
    if persistKey ~= charKey and chars[charKey] and not chars[persistKey] then
        chars[persistKey] = chars[charKey]
        chars[charKey] = nil
    elseif persistKey ~= charKey and chars[charKey] and chars[persistKey] then
        local src, dst = chars[charKey], chars[persistKey]
        for k, v in pairs(src) do
            if dst[k] == nil then dst[k] = v end
        end
        chars[charKey] = nil
    end

    if not chars[persistKey] then
        chars[persistKey] = {}
    end
    local entry = chars[persistKey]
    -- WoW Forever gives characters a surname, and UnitName returns it as the SECOND value
    -- (where retail puts the realm). Captured every pass, not only on first sight: rows
    -- created before this existed still carry only the first word.
    local uName, uSecond = UnitName("player")
    -- Retail puts the REALM in that second slot (nil for the player's own realm), so this is
    -- read as a surname only where surnames exist.
    local foreverNames = ns.Capabilities and ns.Capabilities.IsForeverClient
        and ns.Capabilities.IsForeverClient()
    if foreverNames and not (issecretvalue and issecretvalue(uSecond))
        and type(uSecond) == "string" and uSecond ~= "" then
        entry.surname = uSecond
    end
    if foreverNames then self:CaptureGameRules(entry) end
    local UID = ns.Utilities
    if UID and UID.IsGuidKeySplitArtifact and UID:IsGuidKeySplitArtifact(persistKey, entry) then
        entry.name, entry.realm = nil, nil
    end
    if not entry.name or not entry.realm then
        local un = uName
        if un and type(un) == "string" and not (issecretvalue and issecretvalue(un)) then
            entry.name = un
        end
        local realm = GetNormalizedRealmName and GetNormalizedRealmName()
        if not realm or (issecretvalue and issecretvalue(realm)) then
            realm = GetRealmName and GetRealmName()
        end
        if not (issecretvalue and issecretvalue(realm)) and realm then
            entry.realm = realm
        end
    end
    entry.isTracked = isTracked
    entry.lastSeen = time()
    entry.trackingConfirmed = true  -- User made a choice, don't ask again

    -- Player GUID: capture only when user opts into tracking (avoid UnitGUID on every minimal save / tab draw).
    if isTracked then
        if ns.Utilities and ns.Utilities.SafeGuid then
            local g = ns.Utilities:SafeGuid("player")
            if type(g) == "string" and not (issecretvalue and issecretvalue(g)) and g ~= "" then
                entry.guid = g
            end
        end
    else
        entry.guid = nil
    end

    -- Row key just changed shape (guid gained/dropped, legacy slot collapsed) — drop the cached roster index.
    if ns.Utilities and ns.Utilities.InvalidateCharacterKeyIndex then
        ns.Utilities:InvalidateCharacterKeyIndex()
    end

    -- Re-tracked: while untracked (no guid) the alias migrations moved this character's buckets to its
    -- Name-Realm key. Readers use persistKey now, so fold them back instead of orphaning them forever.
    -- (2026-10-22)
    if isTracked and entry.name and entry.realm then
        local U = ns.Utilities
        local MS = ns.MigrationService
        local legacyKey = U and U.GetCharacterKey and U:GetCharacterKey(entry.name, entry.realm, entry.surname)
        if legacyKey and MS and MS.FoldLegacySubsidiaryBuckets then
            MS:FoldLegacySubsidiaryBuckets(addon.db, legacyKey, persistKey)
        end
    end

    -- HYBRID: Broadcast event for modules to react (event-driven component)
    addon:SendMessage(E.CHARACTER_TRACKING_CHANGED, {
        charKey = persistKey,
        isTracked = isTracked
    })
    
    if isTracked then
        addon:Print("|cff00ff00" .. ((ns.L and ns.L["TRACKING_ENABLED_CHAT"]) or "Character tracking enabled. Data collection will begin.") .. "|r")
        
        -- Register loading tracker for post-confirmation data collection.
        -- Account-wide ops (collections, trycounts) are already registered/completed.
        -- These are character-specific operations that were skipped during init.
        local LT = ns.LoadingTracker
        if LT then
            LT:Register("character", (ns.L and ns.L["LT_CHARACTER_DATA"]) or "Character Data")
            LT:Register("caches", (ns.L and ns.L["LT_CURRENCY_CACHES"]) or "Currency & Caches")
            LT:Register("reputations", (ns.L and ns.L["LT_REPUTATIONS"]) or "Reputations")
            LT:Register("professions", (ns.L and ns.L["LT_PROFESSIONS"]) or "Professions")
            LT:Register("pve", (ns.L and ns.L["LT_PVE_DATA"]) or "PvE Data")
        end
        
        -- Reset characterSaved flag (in case of DB wipe without reload)
        addon.characterSaved = false

        -- Ensure combat-safety frame exists before any SafeInit (tracking dialog can confirm before init drain).
        local InitSvc = ns.InitializationService
        if InitSvc and InitSvc.SetupCombatSafety then
            InitSvc:SetupCombatSafety()
        end
        local SafeInit = InitSvc and InitSvc.SafeInit
        
        -- Register event listeners + character cache (skipped during init)
        -- Wrapped in SafeInit: user may confirm tracking while in combat
        C_Timer.After(0.05, function()
            local function doStep1()
                local addonInstance = _G.WarbandNexus or addon
                local ok, err = pcall(function()
                    -- Character cache (was skipped in InitializationService P3 because not tracked)
                    if addonInstance and addonInstance.RegisterCharacterCacheEvents then
                        addonInstance:RegisterCharacterCacheEvents()
                    end
                    if addonInstance and addonInstance.GetCharacterData then
                        addonInstance:GetCharacterData(true)
                    end
                    -- Items Cache events (BAG_UPDATE, BANKFRAME_OPENED, etc.)
                    if addonInstance and addonInstance.InitializeItemsCache then
                        addonInstance:InitializeItemsCache()
                    end
                    -- Currency Cache (handles event registration internally, guarded)
                    if addonInstance and addonInstance.InitializeCurrencyCache then
                        addonInstance:InitializeCurrencyCache()
                    end
                    -- PvE Cache events (M+, Vault, etc.)
                    if addonInstance and addonInstance.RegisterPvECacheEvents then
                        addonInstance:RegisterPvECacheEvents()
                    end
                end)
                if not ok and DebugPrint then
                    DebugPrint("|cffff4444[WN CharacterService]|r PostConfirm cache init failed: " .. tostring(err))
                end
                -- Always clear "caches" loading step (combat-deferred SafeInit or pcall failure must not leave UI stuck)
                local LT = ns.LoadingTracker
                if LT then LT:Complete("caches") end
            end
            if SafeInit then SafeInit(doStep1, "PostConfirm:EventListeners") else doStep1() end
        end)
        
        -- Initial character data save (basic info)
        C_Timer.After(0.1, function()
            local function step2()
                local addonInstance = _G.WarbandNexus or addon
                if addonInstance and addonInstance.SaveCharacter then
                    addonInstance:SaveCharacter()
                end
            end
            if SafeInit then SafeInit(step2, "PostConfirm:SaveCharacterInitial") else step2() end
        end)
        
        -- Trigger items scan (fixes ItemsUI empty on first tracking)
        C_Timer.After(0.2, function()
            local function step3()
                local addonInstance = _G.WarbandNexus or addon
                if addonInstance and addonInstance.ScanInventoryBags then
                    local cKey = ns.CharacterService and ns.CharacterService.ResolveCharactersTableKey
                        and ns.CharacterService:ResolveCharactersTableKey(addonInstance)
                    if not cKey and ns.Utilities.GetCharacterStorageKey then
                        cKey = ns.Utilities:GetCharacterStorageKey(addonInstance)
                    end
                    if not cKey and ns.Utilities.GetCharacterStorageKey then
                        cKey = ns.Utilities:GetCharacterStorageKey(addonInstance)
                    end
                    addonInstance:ScanInventoryBags(cKey)
                    if ns.ItemsLoadingState then
                        ns.ItemsLoadingState.isLoading = false
                        ns.ItemsLoadingState.scanProgress = 100
                        ns.ItemsLoadingState.loadingProgress = 100
                        ns.ItemsLoadingState.currentStage = nil
                    end
                end
            end
            if SafeInit then SafeInit(step3, "PostConfirm:ScanInventoryBags") else step3() end
        end)
        
        -- Trigger reputation scan (bypass throttle — post-confirm must not leave sync bar stuck)
        C_Timer.After(1, function()
            local function step4()
                local addonInstance = _G.WarbandNexus or addon
                if addonInstance and addonInstance.ScanReputations then
                    addonInstance:ScanReputations(true)
                end
                -- LT:Complete("reputations") normally from PerformFullScan; safety net for deferred SafeInit
                C_Timer.After(90, function()
                    local LT = ns.LoadingTracker
                    if LT and LT.IsPending and LT:IsPending("reputations") then
                        LT:Complete("reputations")
                    end
                end)
            end
            if SafeInit then SafeInit(step4, "PostConfirm:ScanReputations") else step4() end
        end)
        
        -- Trigger currency scan
        C_Timer.After(1.5, function()
            local function step5()
                if ns.CurrencyCache and ns.CurrencyCache.PerformFullScan then
                    ns.CurrencyCache:PerformFullScan(true)
                end
            end
            if SafeInit then SafeInit(step5, "PostConfirm:CurrencyPerformFullScan") else step5() end
        end)
        
        -- Force item level update
        C_Timer.After(1.2, function()
            local function step6()
                local addonInstance = _G.WarbandNexus or addon
                if addonInstance and addonInstance.UpdateCharacterCache then
                    addonInstance:UpdateCharacterCache("itemLevel")
                end
            end
            if SafeInit then SafeInit(step6, "PostConfirm:UpdateCharacterCacheIlvl") else step6() end
        end)
        
        -- Re-save character data (ensures all data is fresh)
        C_Timer.After(1.8, function()
            local function step7()
                local addonInstance = _G.WarbandNexus or addon
                if addonInstance then
                    addonInstance.characterSaved = false
                    if addonInstance.SaveCharacter then
                        addonInstance:SaveCharacter()
                    end
                end
                local LT = ns.LoadingTracker
                if LT then LT:Complete("character") end
            end
            if SafeInit then SafeInit(step7, "PostConfirm:SaveCharacterFinal") else step7() end
        end)
        
        -- Notify UI to refresh (event-driven; UI listens for WN_CHARACTER_UPDATED)
        C_Timer.After(2.2, function()
            local function doStep8()
                local addonInstance = _G.WarbandNexus or addon
                if addonInstance and addonInstance.SendMessage then
                    local ev = E.CHARACTER_UPDATED
                    local msgKey = persistKey or charKey
                    addonInstance:SendMessage(ev, { charKey = msgKey })
                end
            end
            if SafeInit then SafeInit(doStep8, "PostConfirm:UIRefresh") else doStep8() end
        end)
        
        -- Profession data collection
        -- Core.lua timers (T+4-5s from login) may have already fired before user confirmed.
        -- These functions are safe to call multiple times (idempotent overwrites).
        C_Timer.After(3, function()
            local function step9()
                local addonInstance = _G.WarbandNexus or addon
                if addonInstance and addonInstance._coreStartupPhasesPending then
                    return
                end
                if addonInstance then
                    if addonInstance.CollectConcentrationOnLogin
                        and not (addonInstance.IsConcentrationPersistedWarm and addonInstance:IsConcentrationPersistedWarm()) then
                        addonInstance:CollectConcentrationOnLogin()
                    end
                    if addonInstance.CollectEquipmentOnLogin
                        and not (addonInstance.IsProfessionEquipmentPersistedWarm and addonInstance:IsProfessionEquipmentPersistedWarm()) then
                        addonInstance:CollectEquipmentOnLogin()
                    end
                end
            end
            if SafeInit then SafeInit(step9, "PostConfirm:ProfessionsCollectLogin") else step9() end
        end)
        C_Timer.After(4, function()
            local function step9b()
                local addonInstance = _G.WarbandNexus or addon
                if addonInstance and addonInstance._coreStartupPhasesPending then
                    return
                end
                if addonInstance and addonInstance.CollectExpansionProfessionsOnLogin
                    and not (addonInstance.IsExpansionProfessionsPersistedWarm and addonInstance:IsExpansionProfessionsPersistedWarm()) then
                    addonInstance:CollectExpansionProfessionsOnLogin()
                end
                local LT = ns.LoadingTracker
                if LT then LT:Complete("professions") end
            end
            if SafeInit then SafeInit(step9b, "PostConfirm:ProfessionsExpansion") else step9b() end
        end)
        
        -- PvE data + Knowledge collection
        C_Timer.After(4.5, function()
            local function step10()
                local addonInstance = _G.WarbandNexus or addon
                if addonInstance and addonInstance._coreStartupPhasesPending then
                    return
                end
                if addonInstance then
                    -- Same producer gate as Core.lua P2 / UpdatePvEData: Plans and the vault button read
                    -- this data with the PvE tab off (was modulesEnabled.pve only, 2026-10-22).
                    if ns.Utilities and ns.Utilities.IsPvEVaultConsumerEnabled
                        and ns.Utilities:IsPvEVaultConsumerEnabled() then
                        if addonInstance.UpdatePvEData
                            and not (addonInstance.IsPvERowPersistedWarm and addonInstance:IsPvERowPersistedWarm()) then
                            addonInstance:UpdatePvEData()
                        end
                    end
                    if addonInstance.CollectKnowledgeOnLogin
                        and not (addonInstance.IsKnowledgePersistedWarm and addonInstance:IsKnowledgePersistedWarm()) then
                        addonInstance:CollectKnowledgeOnLogin()
                    end
                end
                local LT = ns.LoadingTracker
                if LT then LT:Complete("pve") end
            end
            if SafeInit then SafeInit(step10, "PostConfirm:PvEAndKnowledge") else step10() end
        end)
        
        -- Played time + profession recharge timer
        -- These were gated on tracking in Core.lua/EventManager.lua
        C_Timer.After(2, function()
            local function step11()
                local addonInstance = _G.WarbandNexus or addon
                if addonInstance and addonInstance._coreStartupPhasesPending then
                    return
                end
                if addonInstance and addonInstance.db and addonInstance.db.profile
                    and addonInstance.db.profile.requestPlayedTimeOnLogin ~= false
                    and addonInstance.RequestPlayedTime then
                    addonInstance:RequestPlayedTime()
                end
                if addonInstance and addonInstance.StartRechargeTimer then
                    addonInstance:StartRechargeTimer()
                end
            end
            if SafeInit then SafeInit(step11, "PostConfirm:PlayedTimeRecharge") else step11() end
        end)
        
        -- What's New notification
        C_Timer.After(0.5, function()
            local function step12()
                local addonInstance = _G.WarbandNexus or addon
                if addonInstance and addonInstance.CheckNotificationsOnLogin then
                    addonInstance:CheckNotificationsOnLogin()
                end
            end
            if SafeInit then SafeInit(step12, "PostConfirm:WhatsNew") else step12() end
        end)
    else
        addon:Print("|cffff8800" .. ((ns.L and ns.L["TRACKING_DISABLED_CHAT"]) or "Character tracking disabled. Running in read-only mode.") .. "|r")
        
        -- Save minimal character data for untracked characters
        addon.characterSaved = false  -- Reset flag
        C_Timer.After(0.1, function()
            local addonInstance = _G.WarbandNexus or addon
            if addonInstance and addonInstance.SaveCharacter then
                addonInstance:SaveCharacter()  -- Will call SaveMinimalCharacterData
            end
            
            -- Notify UI to refresh (event-driven; UI listens for WN_CHARACTER_UPDATED)
            C_Timer.After(0.5, function()
                if addonInstance and addonInstance.SendMessage then
                    local ev = E.CHARACTER_UPDATED
                    local msgKey = ns.Utilities.GetCharacterStorageKey and ns.Utilities:GetCharacterStorageKey(addonInstance)
                    if msgKey and ns.Utilities.GetCanonicalCharacterKey then
                        msgKey = ns.Utilities:GetCanonicalCharacterKey(msgKey) or msgKey
                    end
                    addonInstance:SendMessage(ev, { charKey = msgKey })
                end
            end)
        end)
        
        -- Show What's New notification even for untracked characters (addon version info)
        -- For first-time installs who chose Untrack: show What's New after popup closes
        C_Timer.After(0.5, function()
            local addonInstance = _G.WarbandNexus or addon
            if addonInstance and addonInstance.CheckNotificationsOnLogin then
                addonInstance:CheckNotificationsOnLogin()
            end
        end)
    end
    
end

---Find db.global.characters index for the logged-in player (raw vs canonical key mismatch breaks lookups).
---@param addon table WarbandNexus
---@return string|nil actualKey Key present in db.global.characters, or nil
function CharacterService:ResolveCharactersTableKey(addon)
    if not addon or not addon.db or not addon.db.global or not addon.db.global.characters then
        return nil
    end
    local chars = addon.db.global.characters
    local U = ns.Utilities
    -- Canonical slot for current session (guid when available — matches NEW writes / migrated rows).
    local storageKey = U and U.GetCharacterStorageKey and U:GetCharacterStorageKey(addon)
    if storageKey and storageKey ~= "" and chars[storageKey] then
        return storageKey
    end
    local rawKey = U and U.GetCharacterKey and U:GetCharacterKey()
    if not rawKey or rawKey == "" then
        return nil
    end
    --[[
        A Name-Realm match is only the player's row when that row's GUID is the player's GUID (or
        the row has none yet). WoW Forever first names are not unique on a realm ("Elementalist
        Vhorzen" / "Elementalist Ashford" are both Elementalist-<realm>): without this check a new
        character resolved to the other one's row and overwrote its name, gold, bags and currencies,
        so only the last-played character remained.
    ]]
    local liveGuid = U and U.SafeGuid and U:SafeGuid("player")
    if issecretvalue and issecretvalue(liveGuid) then liveGuid = nil end
    local function OwnedByLivePlayer(row)
        if type(row) ~= "table" then return false end
        local g = row.guid
        if not liveGuid or (issecretvalue and issecretvalue(g)) or type(g) ~= "string" or g == "" then
            return true
        end
        return g == liveGuid
    end
    if chars[rawKey] and OwnedByLivePlayer(chars[rawKey]) then
        return rawKey
    end
    if U and U.GetCanonicalCharacterKey then
        local canon = U:GetCanonicalCharacterKey(rawKey)
        if canon and canon ~= "" and canon ~= rawKey and chars[canon] and OwnedByLivePlayer(chars[canon]) then
            return canon
        end
    end
    -- Stale row key after a rename: same player GUID under a legacy table key.
    if U and U.SafeGuid then
        local pg = U:SafeGuid("player")
        if not (issecretvalue and issecretvalue(pg)) and pg then
            local bestKey, bestSeen = nil, -1
            for k, v in pairs(chars) do
                if type(v) == "table" then
                    local g = v.guid
                    if type(g) == "string" and not (issecretvalue and issecretvalue(g)) and g ~= "" and g == pg then
                        local seen = (type(v.lastSeen) == "number") and v.lastSeen or 0
                        if seen > bestSeen then
                            bestSeen = seen
                            bestKey = k
                        end
                    end
                end
            end
            if bestKey then
                return bestKey
            end
        end
    end
    return nil
end

--- True when `subsidiaryKey` belongs to a row in `db.global.characters` (GUID vs Name-Realm index safe).
--- Used by orphan cleanup so per-character currency/PvE buckets are not deleted after GUID migration.
--- @param addon table WarbandNexus
--- @param subsidiaryKey string Storage key from currencyData / pveCache / etc.
--- @return boolean
function CharacterService:CharacterOwnsSubsidiaryKey(addon, subsidiaryKey)
    if issecretvalue and issecretvalue(subsidiaryKey) then return false end
    if not subsidiaryKey or subsidiaryKey == "" then return false end
    if not addon or not addon.db or not addon.db.global then return false end
    local chars = addon.db.global.characters
    if type(chars) ~= "table" then return false end

    if chars[subsidiaryKey] then return true end

    local U = ns.Utilities
    local canon = U and U.GetCanonicalCharacterKey and U:GetCanonicalCharacterKey(subsidiaryKey) or subsidiaryKey
    if canon and canon ~= "" and chars[canon] then return true end

    for key, row in pairs(chars) do
        if type(row) == "table" then
            if key == subsidiaryKey or (canon and key == canon) then return true end
            if U and U.ResolveCharacterRowKey then
                local rowKey = U:ResolveCharacterRowKey(row)
                if rowKey == subsidiaryKey or (canon and rowKey == canon) then return true end
            end
            if not (U and U.IsGuidOnlySubsidiaryReads and U:IsGuidOnlySubsidiaryReads(addon.db)) then
                if ns.VaultCharKeysMatch and (ns.VaultCharKeysMatch(key, subsidiaryKey) or (canon and ns.VaultCharKeysMatch(key, canon))) then
                    return true
                end
            end
        end
    end
    return false
end

--- Remove all matching keys (exact + alias) from a char-keyed subsidiary table.
---@param tbl table|nil
---@param charKey string
---@return number removed
local function PurgeCharKeyedEntries(tbl, charKey)
    if type(tbl) ~= "table" or not charKey or charKey == "" then return 0 end
    local removed = 0
    local toNil = {}
    for k in pairs(tbl) do
        if k == charKey or (ns.VaultCharKeysMatch and ns.VaultCharKeysMatch(k, charKey)) then
            toNil[#toNil + 1] = k
        end
    end
    for i = 1, #toNil do
        tbl[toNil[i]] = nil
        removed = removed + 1
    end
    return removed
end

--- Drop every profile / favorites reference to a roster row that is being deleted: favorites,
--- section assignments, section locks and every characterOrder list, under any alias that resolves
--- to this row (exact key, GUID, unambiguous Name-Realm). DeleteCharacter removed exact matches only,
--- so a stale "Name-Realm" favorite or assignment survived the delete (2026-10-22).
--- Call BEFORE the row is removed: alias resolution needs it.
---@param addon table WarbandNexus
---@param charKey string Exact roster row key
---@return number removed
function CharacterService:RemoveCharacterProfileAliases(addon, charKey)
    if not addon or not addon.db or not addon.db.global or not charKey or charKey == "" then return 0 end
    local g, profile = addon.db.global, addon.db.profile
    local chars = g.characters or {}
    local U = ns.Utilities
    local aliases = { [charKey] = true }
    local row = chars[charKey]
    if type(row) == "table" then
        local guid = row.guid
        if type(guid) == "string" and not (issecretvalue and issecretvalue(guid)) and guid ~= "" then
            aliases[guid] = true
        end
        if row.name and row.realm and U and U.GetCharacterKey then
            local shared = false
            for key, other in pairs(chars) do
                if key ~= charKey and type(other) == "table" and other.name == row.name and other.realm == row.realm then
                    shared = true
                    break
                end
            end
            -- A same-name copy owns the Name-Realm key too: never strip the other row's entries.
            if not shared then
                local nk = U:GetCharacterKey(row.name, row.realm, row.surname)
                if nk then aliases[nk] = true end
            end
        end
    end
    local function isAlias(k)
        if type(k) ~= "string" or (issecretvalue and issecretvalue(k)) or k == "" then return false end
        if aliases[k] then return true end
        return CanonCharKey(k) == charKey
    end

    local removed = 0
    local favs = g.favoriteCharacters
    if type(favs) == "table" then
        for i = #favs, 1, -1 do
            if isAlias(favs[i]) then
                tremove(favs, i)
                removed = removed + 1
            end
        end
    end
    if type(profile) == "table" then
        local maps = { profile.characterGroupAssignments, profile.characterLockedAssignments }
        for m = 1, 2 do
            local map = maps[m]
            if type(map) == "table" then
                local drop = {}
                for k in pairs(map) do
                    if isAlias(k) then drop[#drop + 1] = k end
                end
                for i = 1, #drop do
                    map[drop[i]] = nil
                    removed = removed + 1
                end
            end
        end
        if type(profile.characterOrder) == "table" then
            for _, list in pairs(profile.characterOrder) do
                if type(list) == "table" then
                    for i = #list, 1, -1 do
                        if isAlias(list[i]) then
                            tremove(list, i)
                            removed = removed + 1
                        end
                    end
                end
            end
        end
    end
    return removed
end

--- Every db.global table keyed by roster row key. Delete, limit prune, stale prune and the orphan
--- sweep all walk this one list; each kept its own copy before and the copies drifted (PvP, weekly
--- currency / M+ stamps and statistic seed stamps orphaned after a stale prune; 2026-10-22).
---@param addon table WarbandNexus
---@return table[] tables
function CharacterService:GetCharacterKeyedTables(addon)
    local out = {}
    local g = addon and addon.db and addon.db.global
    if not g then return out end
    local function add(t)
        if type(t) == "table" then out[#out + 1] = t end
    end
    local cd = g.currencyData
    if type(cd) == "table" then
        add(cd.currencies)
        add(cd.totalEarned)
        add(cd.currencyProgressWeek)
        add(cd.weeklyEarnedThisWeek)
    end
    add(g.gearData)
    add(g.pveProgress)
    add(g.statisticSnapshots)
    add(g.personalBanks)
    add(g.itemStorage)
    add(g.pvpProgress)
    add(g.pvpMatches)
    add(g.tryCounterStatSeedAt)
    local pc = g.pveCache
    if type(pc) == "table" then
        local mp = pc.mythicPlus
        if type(mp) == "table" then
            add(mp.keystones)
            add(mp.bestRuns)
            add(mp.dungeonScores)
            add(mp.runHistory)
            add(mp.runHistoryWeek)
        end
        local gv = pc.greatVault
        if type(gv) == "table" then
            add(gv.activities)
            add(gv.rewards)
        end
        local lo = pc.lockouts
        if type(lo) == "table" then
            add(lo.raids)
            add(lo.dungeons)
            add(lo.worldBosses)
        end
        if type(pc.delves) == "table" then add(pc.delves.characters) end
    end
    for _, repData in pairs(g.reputations or {}) do
        if type(repData) == "table" then add(repData.chars) end
    end
    if type(g.reputationData) == "table" then add(g.reputationData.characters) end
    return out
end

--- Drop per-character subsidiary storage when a roster row is deleted or pruned.
---@param addon table WarbandNexus
---@param charKey string
---@return number removed Key buckets cleared
function CharacterService:RemoveCharacterSubsidiaryKeys(addon, charKey)
    if not addon or not addon.db or not addon.db.global or not charKey or charKey == "" then
        return 0
    end
    local removed = 0
    local tables = self:GetCharacterKeyedTables(addon)
    for i = 1, #tables do
        removed = removed + PurgeCharKeyedEntries(tables[i], charKey)
    end

    if removed > 0 and DebugPrint then
        DebugPrint(string.format("|cffff8000[WN Char]|r Subsidiary purge %s: %d bucket(s)", tostring(charKey), removed))
    end
    return removed
end

--- Remove one roster row and everything that belongs only to it: profile aliases, subsidiary
--- tables, character-bound plans (weekly vault / daily quests) and the guild bank cache when no
--- other row is in that guild. Shared by DeleteCharacter, EnforceCharacterLimit and
--- CleanupStaleCharacters; the caller sends its own CHARACTER_UPDATED.
---@param addon table WarbandNexus
---@param charKey string Exact roster row key
---@return boolean removed
function CharacterService:PurgeCharacterRow(addon, charKey)
    local chars = addon and addon.db and addon.db.global and addon.db.global.characters
    if type(chars) ~= "table" or not charKey or chars[charKey] == nil then return false end
    local row = chars[charKey]
    local guildName = type(row) == "table" and row.guildName or nil
    -- Aliases and plans resolve through the row: both run before it is removed.
    self:RemoveCharacterProfileAliases(addon, charKey)
    if type(row) == "table" and addon.RemovePlansForCharacter and row.name and row.realm then
        local shared = false
        for key, other in pairs(chars) do
            if key ~= charKey and type(other) == "table" and other.name == row.name and other.realm == row.realm then
                shared = true
                break
            end
        end
        -- A same-name copy owns the Name-Realm plans too.
        if not shared then addon:RemovePlansForCharacter(row.name, row.realm) end
    end
    self:RemoveCharacterSubsidiaryKeys(addon, charKey)
    chars[charKey] = nil
    if type(guildName) == "string" and guildName ~= "" and addon.MaybeRemoveGuildBankCache then
        addon:MaybeRemoveGuildBankCache(guildName, charKey)
    end
    return true
end

--- Canonical key for subsidiary globals (`db.global.currencies`, etc.) — same namespace rules as `characters`.
--- @param addon table|nil WarbandNexus
--- @param optionalCharKey string|nil Explicit character (UI / roster); nil = logged-in player
--- @return string|nil
function CharacterService:ResolveSubsidiaryCharacterKey(addon, optionalCharKey)
    if optionalCharKey and optionalCharKey ~= "" then
        local U = ns.Utilities
        if U and U.GetCanonicalCharacterKey then
            return U:GetCanonicalCharacterKey(optionalCharKey) or optionalCharKey
        end
        return optionalCharKey
    end
    local r = addon and self:ResolveCharactersTableKey(addon)
    if r then return r end
    local U = ns.Utilities
    if U and U.GetCharacterStorageKey then
        local sk = addon and U:GetCharacterStorageKey(addon) or nil
        if sk and sk ~= "" then
            if U.GetCanonicalCharacterKey then
                return U:GetCanonicalCharacterKey(sk) or sk
            end
            return sk
        end
    end
    return addon and U and U.GetCharacterStorageKey and U:GetCharacterStorageKey(addon) or nil
end

--- Row key of an EXISTING character row that is not the logged-in player, or nil (self / unknown row).
--- A row's own guid decides first: a same-name copy with a different GUID is another character.
--- @param addon table WarbandNexus
--- @param charKey string|nil Row key from the UI (GUID or Name-Realm)
--- @return string|nil
function CharacterService:ResolveOtherCharacterRowKey(addon, charKey)
    if not charKey or (issecretvalue and issecretvalue(charKey)) or charKey == "" then return nil end
    local chars = addon and addon.db and addon.db.global and addon.db.global.characters
    if not chars then return nil end
    -- Self entry points (login dialog, badge, /wn track) pass ResolveCharactersTableKey() itself, which
    -- can be a same-name stale row before the live character has one: that is always the self path.
    if charKey == self:ResolveCharactersTableKey(addon) then return nil end
    local U = ns.Utilities
    local rowKey = chars[charKey] and charKey or nil
    if not rowKey and U and U.GetCanonicalCharacterKey then
        local canon = U:GetCanonicalCharacterKey(charKey)
        if canon and chars[canon] then rowKey = canon end
    end
    -- Untracked rows drop their guid, so a UI key can be Name-Realm while the row stays GUID-indexed.
    -- Accept a name+realm match only when exactly one row has it (a stale same-name copy is ambiguous).
    if not rowKey and U and U.SplitCharacterKey and U.GetCharacterKey then
        local n, r = U:SplitCharacterKey(charKey)
        local want = n and r and U:GetCharacterKey(n, r)
        if want then
            local hit
            for k, row in pairs(chars) do
                if type(row) == "table" and type(row.name) == "string" and type(row.realm) == "string"
                    and not (issecretvalue and (issecretvalue(row.name) or issecretvalue(row.realm)))
                    and U:GetCharacterKey(row.name, row.realm, row.surname) == want then
                    if hit then hit = false break end
                    hit = k
                end
            end
            if hit then rowKey = hit end
        end
    end
    if not rowKey or type(chars[rowKey]) ~= "table" then return nil end

    local row = chars[rowKey]
    local playerGuid = U and U.SafeGuid and U:SafeGuid("player")
    local rowGuid = row.guid
    if type(rowGuid) ~= "string" or (issecretvalue and issecretvalue(rowGuid)) or rowGuid == "" then
        rowGuid = (type(rowKey) == "string" and rowKey:find("^Player%-")) and rowKey or nil
    end
    if playerGuid and rowGuid then
        if rowGuid == playerGuid then return nil end
        return rowKey
    end

    if rowKey == self:ResolveCharactersTableKey(addon) then return nil end
    local legacy = U and U.GetCharacterKey and U:GetCharacterKey()
    if legacy and (legacy == charKey or legacy == rowKey) then return nil end
    return rowKey
end

--- Table index for `db.global.characters` writes (tracking dialog, etc.): existing row, else GUID bucket for current player.
--- @param addon table WarbandNexus
--- @param incomingUIKey string|nil Selector from UI (often Name-Realm for self)
--- @return string|nil
function CharacterService:GetCharactersTablePersistKey(addon, incomingUIKey)
    local resolved = addon and self:ResolveCharactersTableKey(addon)
    if resolved then return resolved end
    local U = ns.Utilities
    if not U then return incomingUIKey end
    local legacy = U.GetCharacterKey and U:GetCharacterKey()
    local sk = addon and U.GetCharacterStorageKey and U:GetCharacterStorageKey(addon) or nil
    if incomingUIKey and legacy and incomingUIKey == legacy and sk and sk ~= "" then
        if U.GetCanonicalCharacterKey then
            return U:GetCanonicalCharacterKey(sk) or sk
        end
        return sk
    end
    if incomingUIKey and U.GetCanonicalCharacterKey then
        return U:GetCanonicalCharacterKey(incomingUIKey) or incomingUIKey
    end
    if sk and sk ~= "" and U.GetCanonicalCharacterKey then
        return U:GetCanonicalCharacterKey(sk) or sk
    end
    return incomingUIKey
end

---Check if current character is tracked
---@param addon table The WarbandNexus addon instance
---@return boolean true if tracked, false if untracked or not found
function CharacterService:IsCharacterTracked(addon)
    -- Safety check: addon must exist
    if not addon then
        return false
    end
    
    if not addon.db or not addon.db.global or not addon.db.global.characters then
        return false
    end
    
    local charKey = self:ResolveCharactersTableKey(addon)
    local charData = charKey and addon.db.global.characters[charKey]
    
    -- Default to false for new characters (require explicit opt-in)
    if not charData then
        return false
    end
    
    -- Explicit true check - only track if user explicitly enabled tracking
    -- nil or false = not tracked (requires user action to enable)
    return charData.isTracked == true
end

---Show character tracking confirmation dialog (delegates to CharacterTrackingDialog view).
---@param addon table The WarbandNexus addon instance
---@param charKey string Character key ("Name-Realm")
function CharacterService:ShowCharacterTrackingConfirmation(addon, charKey)
    local ev = E and E.CHARACTER_TRACKING_DIALOG_REQUESTED
    if ev and addon and addon.SendMessage then
        addon:SendMessage(ev, { mode = "initial", charKey = charKey })
    end
    -- No direct ns.CharacterTrackingDialog fallback: the dialog registers this message at file load and a
    -- service must not call the view (2026-10-22).
end

---Show tracking change confirmation (delegates to CharacterTrackingDialog view).
---@param addon table The WarbandNexus addon instance
---@param charKey string Character key ("Name-Realm")
---@param charName string Character name (for display)
---@param enableTracking boolean True to enable, False to disable
function CharacterService:ShowTrackingChangeConfirmation(addon, charKey, charName, enableTracking)
    local ev = E and E.CHARACTER_TRACKING_DIALOG_REQUESTED
    if ev and addon and addon.SendMessage then
        addon:SendMessage(ev, {
            mode = "change",
            charKey = charKey,
            charName = charName,
            enableTracking = enableTracking == true,
        })
    end
end

---Other roster rows that share the logged-in character name but use a different storage key (realm transfer / faction copy leftovers).
---@param addon table WarbandNexus
---@return table[] copies { key, name, realm, lastSeen }
function CharacterService:FindProbableStaleCharacterCopies(addon)
    if not addon or not addon.db or not addon.db.global or not addon.db.global.characters then
        return {}
    end
    local U = ns.Utilities
    local currentKey = self:ResolveCharactersTableKey(addon)
    if not currentKey and U and U.GetCharacterStorageKey then
        currentKey = U:GetCharacterStorageKey(addon)
    end
    local playerName, second = UnitName("player")
    if not playerName or (issecretvalue and issecretvalue(playerName)) or playerName == "" then
        return {}
    end
    local nameLower = playerName:lower()
    -- WoW Forever: the second value is the surname and first names repeat ("Elementalist Vhorzen"
    -- vs "Elementalist Ashford"), so a row with another surname is another character, never a copy
    -- to offer for deletion.
    local surnameLower
    if addon.SupportsFeature and addon:SupportsFeature("realmTypeTag")
        and type(second) == "string" and not (issecretvalue and issecretvalue(second)) and second ~= "" then
        surnameLower = second:lower()
    end
    local copies = {}
    local chars = addon.db.global.characters
    for key, row in pairs(chars) do
        if key ~= currentKey and type(row) == "table" then
            local n = row.name
            if type(n) == "string" and not (issecretvalue and issecretvalue(n)) and n ~= "" then
                local rs = row.surname
                local otherSurname = surnameLower and type(rs) == "string"
                    and not (issecretvalue and issecretvalue(rs)) and rs ~= "" and rs:lower() ~= surnameLower
                if n:lower() == nameLower and not otherSurname then
                    copies[#copies + 1] = {
                        key = key,
                        name = n,
                        realm = row.realm,
                        lastSeen = row.lastSeen,
                    }
                end
            end
        end
    end
    return copies
end

-- FAVORITE CHARACTERS

---Check if a character is marked as favorite.
---Stored entries may be aliases (a row favorited as "Name-Realm" before the GUID re-key), so an
---exact miss falls back to a canonical comparison. Characters / PvE / PvP / Professions all route
---through here and must return the same answer for the same character.
---@param addon table The WarbandNexus addon instance
---@param characterKey string Character key (GUID or "Name-Realm")
---@return boolean Whether the character is a favorite
function CharacterService:IsFavoriteCharacter(addon, characterKey)
    if not addon or not addon.db or not addon.db.global or not addon.db.global.favoriteCharacters then
        return false
    end
    if not characterKey or characterKey == "" then
        return false
    end

    local favs = addon.db.global.favoriteCharacters
    for fi = 1, #favs do
        local favKey = favs[fi]
        if favKey == characterKey then
            return true
        end
    end

    local canon = CanonCharKey(characterKey)
    if not canon or canon == "" then
        return false
    end
    for fi = 1, #favs do
        local favKey = favs[fi]
        if favKey and favKey ~= "" and CanonCharKey(favKey) == canon then
            return true
        end
    end

    return false
end

---Build a set of favorite keys for O(1) lookups during roster paint (raw + canonical aliases).
---@param addon table WarbandNexus
---@return table<string, boolean>
function CharacterService:BuildFavoriteKeySet(addon)
    local set = {}
    if not addon or not addon.db or not addon.db.global or not addon.db.global.favoriteCharacters then
        return set
    end
    local favs = addon.db.global.favoriteCharacters
    local GetCanon = ns.Utilities and ns.Utilities.GetCanonicalCharacterKey
    for fi = 1, #favs do
        local k = favs[fi]
        if k and k ~= "" then
            set[k] = true
            if GetCanon then
                local c = ns.Utilities:GetCanonicalCharacterKey(k)
                if c and c ~= "" then
                    set[c] = true
                end
            end
        end
    end
    return set
end

---True if characterKey is favorite using a set from BuildFavoriteKeySet (matches alias normalization).
---@param favoriteSet table<string, boolean>|nil
---@param characterKey string|nil
---@return boolean
function CharacterService:IsFavoriteFromKeySet(favoriteSet, characterKey)
    if not favoriteSet or not characterKey or characterKey == "" then
        return false
    end
    if favoriteSet[characterKey] then
        return true
    end
    local GetCanon = ns.Utilities and ns.Utilities.GetCanonicalCharacterKey
    if GetCanon then
        local c = ns.Utilities:GetCanonicalCharacterKey(characterKey)
        if c and favoriteSet[c] then
            return true
        end
    end
    return false
end

---Toggle favorite status for a character
---@param addon table The WarbandNexus addon instance
---@param characterKey string Character key (GUID or "Name-Realm")
---@return boolean New favorite status
function CharacterService:ToggleFavoriteCharacter(addon, characterKey)
    if not addon.db or not addon.db.global then
        return false
    end

    if not characterKey or characterKey == "" then
        return false
    end
    characterKey = CanonCharKey(characterKey)

    -- Initialize if needed
    if not addon.db.global.favoriteCharacters then
        addon.db.global.favoriteCharacters = {}
    end

    local favorites = addon.db.global.favoriteCharacters
    if addon.db.profile then
        HealFavoriteSectionOverlap(addon, addon.db.profile)
    end
    local isFavorite = self:IsFavoriteCharacter(addon, characterKey)

    if isFavorite then
        -- Drop every stored alias for this character, not just an exact match: a stale "Name-Realm"
        -- entry left behind by an exact-match removal kept the row pinned to Favorites forever while
        -- the star appeared to do nothing.
        local removed = RemoveFavoriteAliases(favorites, characterKey)
        if removed then
            addon:Print("|cffffff00" .. ((ns.L and ns.L["REMOVED_FROM_FAVORITES"]) or "Removed from favorites:") .. "|r " .. characterKey)
            if addon.SendMessage then
                addon:SendMessage(E.CHARACTER_UPDATED, { charKey = characterKey, dataType = "favorite" })
            end
        end
        return false
    else
        -- Add to favorites. Favorites and custom sections are mutually exclusive: the star moves the
        -- character out of its section into the Favorites block (unfavorite returns it to Characters).
        table.insert(favorites, characterKey)
        local oldSectionId
        if addon.db.profile then
            oldSectionId = self:GetCharacterCustomSectionId(addon, characterKey)
            ClearSectionForFavorite(addon.db.profile, characterKey)
        end
        addon:Print("|cffffd700" .. ((ns.L and ns.L["ADDED_TO_FAVORITES"]) or "Added to favorites:") .. "|r " .. characterKey)
        if addon.SendMessage then
            addon:SendMessage(E.CHARACTER_UPDATED, { charKey = characterKey, dataType = "favorite" })
        end
        -- Leaving a section can change which gold settings the logged-in character uses.
        self:NotifyGoldIfCurrentCharacterMoved(addon, characterKey, oldSectionId, nil)
        return true
    end
end

-- CUSTOM CHARACTER SECTIONS (profile: user-defined headers / buckets)
-- A tracked character sits in Favorites OR one custom section, never both: favoriting clears the
-- section, assigning a section clears the favorite (latest action wins); see ResolveRosterBucket.

local CUSTOM_GROUP_LIST_KEY_PREFIX = "group_"

function CharacterService:GetCustomGroupListKey(groupId)
    if not groupId or groupId == "" then return nil end
    return CUSTOM_GROUP_LIST_KEY_PREFIX .. tostring(groupId)
end

function CharacterService:ParseCustomGroupIdFromListKey(listKey)
    if type(listKey) ~= "string" then return nil end
    if listKey:sub(1, #CUSTOM_GROUP_LIST_KEY_PREFIX) ~= CUSTOM_GROUP_LIST_KEY_PREFIX then return nil end
    return listKey:sub(#CUSTOM_GROUP_LIST_KEY_PREFIX + 1)
end

function CharacterService:EnsureCustomCharacterSectionsProfile(profile)
    if not profile then return end
    if type(profile.characterCustomGroups) ~= "table" then
        profile.characterCustomGroups = {}
    end
    if type(profile.characterGroupAssignments) ~= "table" then
        profile.characterGroupAssignments = {}
    end
    if type(profile.characterGroupExpanded) ~= "table" then
        profile.characterGroupExpanded = {}
    end
    if type(profile.characterSectionFilter) ~= "table" then
        profile.characterSectionFilter = { sectionKey = "all" }
    end
    if profile.characterSectionFilter.sectionKey == nil or profile.characterSectionFilter.sectionKey == "" then
        profile.characterSectionFilter.sectionKey = "all"
    end
    -- Gold-style highlights for any number of custom headers: set[groupId] = true
    if type(profile.characterFavoriteCustomGroupIds) ~= "table" then
        profile.characterFavoriteCustomGroupIds = {}
    end
    -- Locked custom headers: set[groupId] = true
    if type(profile.characterLockedCustomGroupIds) ~= "table" then
        profile.characterLockedCustomGroupIds = {}
    end
    -- Locked character assignments: set[charKey] = true
    if type(profile.characterLockedAssignments) ~= "table" then
        profile.characterLockedAssignments = {}
    end
    -- Per-section gold management: map[groupId] = { enabled, mode, targetAmount }
    if type(profile.characterGroupGoldManagement) ~= "table" then
        profile.characterGroupGoldManagement = {}
    end
    local legacy = profile.characterFavoriteCustomGroupId
    if legacy and legacy ~= "" and not profile.characterFavoriteCustomGroupIds[legacy] then
        profile.characterFavoriteCustomGroupIds[legacy] = true
    end
    profile.characterFavoriteCustomGroupId = nil
    local groups = profile.characterCustomGroups or {}
    local valid = {}
    for i = 1, #groups do
        local gid = groups[i].id
        if gid then valid[gid] = true end
    end
    for gid, _ in pairs(profile.characterFavoriteCustomGroupIds) do
        if not valid[gid] then
            profile.characterFavoriteCustomGroupIds[gid] = nil
        end
    end
    for gid, _ in pairs(profile.characterLockedCustomGroupIds) do
        if not valid[gid] then
            profile.characterLockedCustomGroupIds[gid] = nil
        end
    end
    for gid, _ in pairs(profile.characterGroupGoldManagement) do
        if not valid[gid] then
            profile.characterGroupGoldManagement[gid] = nil
        end
    end
end

--- Whether a custom section uses the gold header preset (Characters / Professions).
function CharacterService:IsProfileCustomSectionHighlighted(profile, groupId)
    if not profile or not groupId or groupId == "" then return false end
    if type(profile.characterFavoriteCustomGroupIds) == "table" and profile.characterFavoriteCustomGroupIds[groupId] then
        return true
    end
    return profile.characterFavoriteCustomGroupId == groupId
end

--- Toggle gold highlight for one custom section. Returns new highlighted state, or nil if groupId is invalid.
function CharacterService:ToggleFavoriteCustomHeaderHighlight(addon, groupId)
    if not addon or not addon.db or not addon.db.profile or not groupId or groupId == "" then return nil end
    local profile = addon.db.profile
    self:EnsureCustomCharacterSectionsProfile(profile)
    local groups = profile.characterCustomGroups or {}
    local found = false
    for i = 1, #groups do
        if groups[i].id == groupId then found = true break end
    end
    if not found then return nil end
    local set = profile.characterFavoriteCustomGroupIds
    local now = not (set[groupId] and true or false)
    if now then
        set[groupId] = true
    else
        set[groupId] = nil
    end
    profile.characterFavoriteCustomGroupId = nil
    if addon.SendMessage then
        addon:SendMessage(E.CHARACTER_UPDATED, { charKey = nil, dataType = "customSections" })
    end
    return now
end

--- Clear all gold highlights, or toggle one section (compat: non-nil groupId calls toggle).
function CharacterService:SetFavoriteCustomSectionGroupId(addon, groupId)
    if not addon or not addon.db or not addon.db.profile then return false end
    local profile = addon.db.profile
    self:EnsureCustomCharacterSectionsProfile(profile)
    if groupId == nil or groupId == "" then
        wipe(profile.characterFavoriteCustomGroupIds)
        profile.characterFavoriteCustomGroupId = nil
        if addon.SendMessage then
            addon:SendMessage(E.CHARACTER_UPDATED, { charKey = nil, dataType = "customSections" })
        end
        return true
    end
    return self:ToggleFavoriteCustomHeaderHighlight(addon, groupId) ~= nil
end

--- Get display name for a custom section.
function CharacterService:GetCustomSectionName(addon, groupId)
    if not addon or not addon.db or not addon.db.profile or not groupId or groupId == "" then return nil end
    local profile = addon.db.profile
    self:EnsureCustomCharacterSectionsProfile(profile)
    local groups = profile.characterCustomGroups or {}
    for i = 1, #groups do
        if groups[i].id == groupId then
            return groups[i].name or groups[i].id
        end
    end
    return nil
end

--- Whether a custom section is locked against accidental reassignment.
function CharacterService:IsCustomSectionLocked(addon, groupId)
    if not addon or not addon.db or not addon.db.profile or not groupId or groupId == "" then return false end
    local profile = addon.db.profile
    self:EnsureCustomCharacterSectionsProfile(profile)
    if type(profile.characterLockedCustomGroupIds) == "table" and profile.characterLockedCustomGroupIds[groupId] then
        return true
    end
    return false
end

--- Toggle locked status for one custom section. Returns new locked state, or nil if groupId is invalid.
function CharacterService:ToggleCustomSectionLock(addon, groupId)
    if not addon or not addon.db or not addon.db.profile or not groupId or groupId == "" then return nil end
    local profile = addon.db.profile
    self:EnsureCustomCharacterSectionsProfile(profile)
    local groups = profile.characterCustomGroups or {}
    local found = false
    for i = 1, #groups do
        if groups[i].id == groupId then found = true break end
    end
    if not found then return nil end
    local set = profile.characterLockedCustomGroupIds
    local now = not (set[groupId] and true or false)
    if now then
        set[groupId] = true
    else
        set[groupId] = nil
    end
    if addon.SendMessage then
        addon:SendMessage(E.CHARACTER_UPDATED, { charKey = nil, dataType = "customSections" })
    end
    return now
end

--- Whether a character is locked to its custom section (either via individual lock or section lock).
function CharacterService:IsCharacterSectionLocked(addon, charKey)
    if not addon or not addon.db or not addon.db.profile or not charKey or charKey == "" then return false end
    local profile = addon.db.profile
    self:EnsureCustomCharacterSectionsProfile(profile)
    local storeKey = AssignKeyFromCharKey(charKey)
    if type(profile.characterLockedAssignments) == "table" then
        if storeKey and profile.characterLockedAssignments[storeKey] then
            return true
        end
        if profile.characterLockedAssignments[charKey] then
            return true
        end
    end
    local gid = self:GetCharacterCustomSectionId(addon, charKey)
    if gid and self:IsCustomSectionLocked(addon, gid) then
        return true
    end
    return false
end

--- Toggle per-character lock to its current custom section.
function CharacterService:ToggleCharacterSectionLock(addon, charKey)
    if not addon or not addon.db or not addon.db.profile or not charKey or charKey == "" then return nil end
    local profile = addon.db.profile
    self:EnsureCustomCharacterSectionsProfile(profile)
    local storeKey = AssignKeyFromCharKey(charKey) or charKey
    local set = profile.characterLockedAssignments
    local now = not (set[storeKey] and true or false)
    if now then
        set[storeKey] = true
    else
        set[storeKey] = nil
        set[charKey] = nil
    end
    if addon.SendMessage then
        addon:SendMessage(E.CHARACTER_UPDATED, { charKey = storeKey, dataType = "customSection" })
    end
    return now
end

--- Ordered custom groups. Sections always render in profile array order — the exact order the
--- header up/down arrows edit — regardless of the tab sort key (which orders characters *within* a
--- section, not the sections themselves). This keeps the arrows predictable in every sort mode.
--- The gold-star highlight is now purely cosmetic (bar styling); it no longer floats a section up.
function CharacterService:BuildOrderedCustomCharacterGroups(profile, sortKey)
    if not profile then return {} end
    self:EnsureCustomCharacterSectionsProfile(profile)
    local raw = profile.characterCustomGroups or {}
    local out = {}
    for i = 1, #raw do
        out[i] = raw[i]
    end
    return out
end

function CharacterService:GenerateCustomGroupId(profile)
    self:EnsureCustomCharacterSectionsProfile(profile)
    local n = tonumber(profile._characterCustomGroupSeq) or 0
    n = n + 1
    profile._characterCustomGroupSeq = n
    return "cgh" .. tostring(n)
end

function CharacterService:AddCustomCharacterSection(addon, displayName)
    if not addon or not addon.db or not addon.db.profile then return nil end
    local profile = addon.db.profile
    self:EnsureCustomCharacterSectionsProfile(profile)
    local name = displayName
    if type(name) ~= "string" then return nil end
    if issecretvalue and issecretvalue(name) then return nil end
    name = name:match("^%s*(.-)%s*$") or ""
    if name == "" then return nil end
    local id = self:GenerateCustomGroupId(profile)
    profile.characterCustomGroups[#profile.characterCustomGroups + 1] = { id = id, name = name }
    local lk = self:GetCustomGroupListKey(id)
    if lk and not profile.characterOrder then
        profile.characterOrder = { favorites = {}, regular = {}, untracked = {} }
    end
    if lk and profile.characterOrder and not profile.characterOrder[lk] then
        profile.characterOrder[lk] = {}
    end
    if addon.SendMessage then
        addon:SendMessage(E.CHARACTER_UPDATED, { charKey = nil, dataType = "customSections" })
    end
    return id
end

function CharacterService:RenameCustomCharacterSection(addon, groupId, displayName)
    if not addon or not addon.db or not addon.db.profile or not groupId then return false end
    local profile = addon.db.profile
    self:EnsureCustomCharacterSectionsProfile(profile)
    local name = displayName
    if type(name) ~= "string" then return false end
    if issecretvalue and issecretvalue(name) then return false end
    name = name:match("^%s*(.-)%s*$") or ""
    if name == "" then return false end
    local groups = profile.characterCustomGroups
    for i = 1, #groups do
        if groups[i].id == groupId then
            groups[i].name = name
            if addon.SendMessage then
                addon:SendMessage(E.CHARACTER_UPDATED, { charKey = nil, dataType = "customSections" })
            end
            return true
        end
    end
    return false
end

function CharacterService:RemoveCustomCharacterSection(addon, groupId)
    if not addon or not addon.db or not addon.db.profile or not groupId then return false end
    local profile = addon.db.profile
    self:EnsureCustomCharacterSectionsProfile(profile)
    local groups = profile.characterCustomGroups
    local lk = self:GetCustomGroupListKey(groupId)
    for i = #groups, 1, -1 do
        if groups[i].id == groupId then
            tremove(groups, i)
            break
        end
    end
    local assign = profile.characterGroupAssignments
    if assign then
        for k, gid in pairs(assign) do
            if gid == groupId then
                assign[k] = nil
            end
        end
    end
    profile.characterGroupExpanded[groupId] = nil
    if profile.characterFavoriteCustomGroupIds then
        profile.characterFavoriteCustomGroupIds[groupId] = nil
    end
    if profile.characterLockedCustomGroupIds then
        profile.characterLockedCustomGroupIds[groupId] = nil
    end
    local hadGoldSettings = profile.characterGroupGoldManagement
        and profile.characterGroupGoldManagement[groupId] ~= nil
    if hadGoldSettings then
        profile.characterGroupGoldManagement[groupId] = nil
    end
    if profile.characterFavoriteCustomGroupId == groupId then
        profile.characterFavoriteCustomGroupId = nil
    end
    if profile.characterOrder and lk then
        profile.characterOrder[lk] = nil
    end
    local sf = profile.characterSectionFilter
    if sf and sf.sectionKey == lk then
        sf.sectionKey = "all"
    end
    local psf = profile.professionSectionFilter
    if psf and psf.sectionKey == lk then
        psf.sectionKey = "all"
    end
    local pveSf = profile.pveSectionFilter
    if pveSf and pveSf.sectionKey == lk then
        pveSf.sectionKey = "all"
    end
    local pvpSf = profile.pvpSectionFilter
    if pvpSf and pvpSf.sectionKey == lk then
        pvpSf.sectionKey = "all"
    end
    if addon.SendMessage then
        addon:SendMessage(E.CHARACTER_UPDATED, { charKey = nil, dataType = "customSections" })
        -- Its members fall back to the profile gold settings now.
        if hadGoldSettings then
            addon:SendMessage(E.GOLD_MANAGEMENT_CHANGED)
        end
    end
    return true
end

--- Assign a tracked character to a custom section (groupId nil = ungrouped / main list).
--- Favorites are eligible: the section wins over the Favorites block, see ResolveRosterBucket.
---@param force boolean If true, ignore locks (e.g. user confirmed action)
function CharacterService:SetCharacterCustomSection(addon, charKey, groupId, force)
    if not addon or not addon.db or not addon.db.profile or not charKey or charKey == "" then return false end
    local profile = addon.db.profile
    self:EnsureCustomCharacterSectionsProfile(profile)
    if not force and self:IsCharacterSectionLocked(addon, charKey) then
        local currentGid = self:GetCharacterCustomSectionId(addon, charKey)
        if currentGid ~= groupId then
            return false
        end
    end
    local assign = profile.characterGroupAssignments
    local storeKey = AssignKeyFromCharKey(charKey)
    if not storeKey then return false end
    local oldSectionId = self:GetCharacterCustomSectionId(addon, charKey)
    if groupId and groupId ~= "" then
        local found = false
        local groups = profile.characterCustomGroups
        for i = 1, #groups do
            if groups[i].id == groupId then found = true break end
        end
        if not found then return false end
        -- Latest action wins: moving a favorite into a section takes it out of Favorites.
        local favorites = addon.db.global and addon.db.global.favoriteCharacters
        if favorites and RemoveFavoriteAliases(favorites, CanonCharKey(charKey)) and addon.SendMessage then
            addon:SendMessage(E.CHARACTER_UPDATED, { charKey = storeKey, dataType = "favorite" })
        end
        assign[storeKey] = groupId
        if charKey ~= storeKey then
            assign[charKey] = nil
        end
    else
        ClearBothAssignKeys(assign, charKey)
        if profile.characterLockedAssignments then
            profile.characterLockedAssignments[storeKey] = nil
            profile.characterLockedAssignments[charKey] = nil
        end
    end
    if addon.SendMessage then
        addon:SendMessage(E.CHARACTER_UPDATED, { charKey = storeKey, dataType = "customSection" })
    end
    -- Moving the logged-in character can change which gold settings apply (re-run while bank is open).
    self:NotifyGoldIfCurrentCharacterMoved(addon, charKey, oldSectionId, groupId)
    return true
end

function CharacterService:GetCharacterCustomSectionId(addon, charKey)
    if not addon or not addon.db or not addon.db.profile or not charKey then return nil end
    local profile = addon.db.profile
    self:EnsureCustomCharacterSectionsProfile(profile)
    HealFavoriteSectionOverlap(addon, profile)
    local assign = profile.characterGroupAssignments
    if not assign then return nil end
    local storeKey = AssignKeyFromCharKey(charKey)
    local gid = assign[storeKey]
    if gid then return gid end
    return assign[charKey]
end

-- PER-SECTION GOLD MANAGEMENT
-- profile.characterGroupGoldManagement[groupId] = { enabled, mode, targetAmount }.
-- GoldManagementService resolves: per-character override > section > profile.

local GOLD_MODES = { deposit = true, withdraw = true, both = true }

---True when charKey is the logged-in character's row (any alias of it).
---@param addon table WarbandNexus
---@param charKey string
---@return boolean
function CharacterService:IsCurrentCharacterKey(addon, charKey)
    if issecretvalue and issecretvalue(charKey) then return false end
    if not charKey or charKey == "" then return false end
    local current = self:ResolveCharactersTableKey(addon)
    if not current and ns.Utilities and ns.Utilities.GetCharacterStorageKey then
        current = ns.Utilities:GetCharacterStorageKey(addon)
    end
    if issecretvalue and issecretvalue(current) then return false end
    if not current or current == "" then return false end
    return CanonCharKey(current) == CanonCharKey(charKey)
end

---Emit WN_GOLD_MANAGEMENT_CHANGED when the logged-in character changed section, so the gold
---target re-resolves (and re-applies while the bank is open). Other characters' moves are silent.
---@param addon table WarbandNexus
---@param charKey string
---@param oldGroupId string|nil
---@param newGroupId string|nil
function CharacterService:NotifyGoldIfCurrentCharacterMoved(addon, charKey, oldGroupId, newGroupId)
    if oldGroupId == "" then oldGroupId = nil end
    if newGroupId == "" then newGroupId = nil end
    if oldGroupId == newGroupId then return end
    if not addon or not addon.SendMessage then return end
    if not self:IsCurrentCharacterKey(addon, charKey) then return end
    addon:SendMessage(E.GOLD_MANAGEMENT_CHANGED)
end

---Gold settings of one custom section, or nil when the section has none.
---@param addon table WarbandNexus
---@param groupId string
---@return table|nil settings
function CharacterService:GetCustomSectionGoldSettings(addon, groupId)
    if not addon or not addon.db or not addon.db.profile or not groupId or groupId == "" then return nil end
    local map = addon.db.profile.characterGroupGoldManagement
    local settings = (type(map) == "table") and map[groupId] or nil
    if type(settings) ~= "table" or settings.enabled == nil then return nil end
    return settings
end

---Write a custom section's gold settings; nil clears them. Emits WN_GOLD_MANAGEMENT_CHANGED.
---@param addon table WarbandNexus
---@param groupId string
---@param settings table|nil { enabled, mode, targetAmount (copper) }
---@return boolean ok
function CharacterService:SetCustomSectionGoldSettings(addon, groupId, settings)
    if not addon or not addon.db or not addon.db.profile or not groupId or groupId == "" then return false end
    local profile = addon.db.profile
    self:EnsureCustomCharacterSectionsProfile(profile)
    local found = false
    local groups = profile.characterCustomGroups
    for i = 1, #groups do
        if groups[i].id == groupId then found = true break end
    end
    if not found then return false end
    local map = profile.characterGroupGoldManagement
    if settings == nil then
        map[groupId] = nil
    else
        if type(settings) ~= "table" then return false end
        local amount = tonumber(settings.targetAmount)
        if not amount or amount < 0 then amount = 0 end
        map[groupId] = {
            enabled = settings.enabled == true,
            mode = GOLD_MODES[settings.mode] and settings.mode or "both",
            targetAmount = math.floor(amount),
        }
    end
    if addon.SendMessage then
        addon:SendMessage(E.GOLD_MANAGEMENT_CHANGED)
    end
    return true
end

---Gold settings of the section a character is assigned to.
---@param addon table WarbandNexus
---@param charKey string
---@return table|nil settings, string|nil groupId
function CharacterService:GetCustomSectionGoldSettingsForChar(addon, charKey)
    if not charKey or charKey == "" then return nil, nil end
    local gid = self:GetCharacterCustomSectionId(addon, charKey)
    if not gid then return nil, nil end
    local settings = self:GetCustomSectionGoldSettings(addon, gid)
    if not settings then return nil, nil end
    return settings, gid
end

--- Move a custom section one slot up (delta -1) or down (delta +1) in the profile order.
--- `BuildOrderedCustomCharacterGroups` only honours this array order while the tab sort is
--- "manual", which is why the header arrows are drawn in that mode only.
---@param addon table WarbandNexus
---@param groupId string
---@param delta number -1 or 1
---@return boolean moved
function CharacterService:MoveCustomCharacterSection(addon, groupId, delta)
    if not addon or not addon.db or not addon.db.profile or not groupId or groupId == "" then return false end
    delta = tonumber(delta)
    if delta ~= 1 and delta ~= -1 then return false end
    local profile = addon.db.profile
    self:EnsureCustomCharacterSectionsProfile(profile)
    local groups = profile.characterCustomGroups
    local from
    for i = 1, #groups do
        if groups[i].id == groupId then from = i break end
    end
    if not from then return false end
    local to = from + delta
    if to < 1 or to > #groups then return false end
    groups[from], groups[to] = groups[to], groups[from]
    if addon.SendMessage then
        addon:SendMessage(E.CHARACTER_UPDATED, { charKey = nil, dataType = "customSections" })
    end
    return true
end

--- Summed money (in copper) across a character list; used for the per-section header total.
--- Money is stored split as gold/silver/copper to dodge the 32-bit SavedVariables ceiling, so this
--- must resolve each row through GetCharTotalCopper (gold*10000 + silver*100 + copper) rather than
--- read the `gold` field, which holds only the gold-unit part. Values are the last recorded amount
--- per character, not live: a character not played since install contributes nothing.
---@param list table Character rows
---@return number copper
function CharacterService:SumCharacterListGold(list)
    if type(list) ~= "table" then return 0 end
    local U = ns.Utilities
    local total = 0
    for i = 1, #list do
        local char = list[i]
        if type(char) == "table" then
            local copper = (U and U.GetCharTotalCopper) and U:GetCharTotalCopper(char) or 0
            if type(copper) == "number" and copper > 0 then
                total = total + copper
            end
        end
    end
    return total
end

--- Roster bucket for one tracked character. Favorites and sections are mutually exclusive (the
--- toggle / assign paths keep them so); a favorite always renders in the Favorites block, even for
--- legacy data that still carries a section. Every tab must bucket through this.
--- Callers must not write `local gid = cond and CharacterService:ResolveRosterBucket(...)` - that
--- truncates the second return.
---@param addon table WarbandNexus
---@param charKey string|nil
---@return string|nil groupId Custom section to render under; nil = Favorites block or main list
---@return boolean isFavorite
function CharacterService:ResolveRosterBucket(addon, charKey)
    if addon and addon.db and addon.db.profile then
        HealFavoriteSectionOverlap(addon, addon.db.profile)
    end
    local isFavorite = self:IsFavoriteCharacter(addon, charKey) and true or false
    local groupId = nil
    if not isFavorite then
        groupId = self:GetCharacterCustomSectionId(addon, charKey)
        if groupId == "" then groupId = nil end
    end
    return groupId, isFavorite
end

--- Lift favorites to the front of a custom section bucket, keeping the caller's sort order inside
--- each half (stable, no table.sort). Used after a section list is sorted.
---@param addon table WarbandNexus
---@param list table Sorted list of character rows, reordered in place
---@param getCharKeyFn fun(entry: table): string|nil
---@return table list
function CharacterService:PartitionFavoritesFirst(addon, list, getCharKeyFn)
    if not list or #list < 2 or not getCharKeyFn then return list end
    local favorites, rest = {}, {}
    for i = 1, #list do
        local entry = list[i]
        local charKey = getCharKeyFn(entry)
        if charKey and self:IsFavoriteCharacter(addon, charKey) then
            favorites[#favorites + 1] = entry
        else
            rest[#rest + 1] = entry
        end
    end
    if #favorites == 0 or #rest == 0 then return list end
    for i = 1, #favorites do
        list[i] = favorites[i]
    end
    for i = 1, #rest do
        list[#favorites + i] = rest[i]
    end
    return list
end

-- CHARACTER LIST SORT (shared by Characters / Professions / PvE / Storage)

CharacterService.VALID_CHARACTER_SORT_KEYS = {
    default = true,
    manual = true,
    name = true,
    class = true,
    level = true,
    ilvl = true,
    gold = true,
    realm = true,
    guild = true,
    pvpRating = true,
    pvpRank = true,
}

local function CharSortSafeLower(s)
    if issecretvalue and issecretvalue(s) then return "" end
    if not s or s == "" then return "" end
    return string.lower(tostring(s))
end

function CharacterService:NormalizeCharacterSortKey(key, fallback)
    fallback = fallback or "default"
    if type(key) == "string" and key ~= "" and self.VALID_CHARACTER_SORT_KEYS[key] then
        return key
    end
    return fallback
end

function CharacterService:GetCharacterClassSortName(char)
    if not char then return "\255" end
    local cls = char.class
    if not (issecretvalue and issecretvalue(cls)) and cls and cls ~= "" then
        return CharSortSafeLower(cls)
    end
    local classFile = char.classFile
    if not (issecretvalue and issecretvalue(classFile)) and classFile and classFile ~= "" then
        if LOCALIZED_CLASS_NAMES_MALE and LOCALIZED_CLASS_NAMES_MALE[classFile] then
            return CharSortSafeLower(LOCALIZED_CLASS_NAMES_MALE[classFile])
        end
        return CharSortSafeLower(classFile)
    end
    return "\255"
end

--- Lua table.sort comparator: true when `a` should appear before `b`.
function CharacterService:CompareCharactersBySortKey(a, b, sortKey, opts)
    opts = opts or {}
    local compareName = opts.compareNameFn
    if not compareName then
        compareName = function(x, y)
            return CharSortSafeLower(x and x.name) < CharSortSafeLower(y and y.name)
        end
    end
    if not a or not b then return false end

    sortKey = self:NormalizeCharacterSortKey(sortKey, "default")

    if sortKey == "name" then
        return compareName(a, b)
    elseif sortKey == "class" then
        local ca = self:GetCharacterClassSortName(a)
        local cb = self:GetCharacterClassSortName(b)
        if ca ~= cb then
            return ca < cb
        end
        return compareName(a, b)
    elseif sortKey == "level" then
        if (a.level or 0) ~= (b.level or 0) then
            return (a.level or 0) > (b.level or 0)
        end
        return compareName(a, b)
    elseif sortKey == "ilvl" then
        if (a.itemLevel or 0) ~= (b.itemLevel or 0) then
            return (a.itemLevel or 0) > (b.itemLevel or 0)
        end
        return compareName(a, b)
    elseif sortKey == "gold" then
        local Utilities = ns.Utilities
        local goldA = Utilities and Utilities.GetCharTotalCopper and Utilities:GetCharTotalCopper(a) or 0
        local goldB = Utilities and Utilities.GetCharTotalCopper and Utilities:GetCharTotalCopper(b) or 0
        if goldA ~= goldB then
            return goldA > goldB
        end
        return compareName(a, b)
    elseif sortKey == "realm" then
        local ra = CharSortSafeLower(a.realm)
        local rb = CharSortSafeLower(b.realm)
        if ra ~= rb then
            return ra < rb
        end
        return compareName(a, b)
    elseif sortKey == "guild" then
        local ga = CharSortSafeLower(a.guildName)
        local gb = CharSortSafeLower(b.guildName)
        -- Guildless characters go to the end instead of leading the list with blank names.
        local aNoGuild = (ga == "")
        local bNoGuild = (gb == "")
        if aNoGuild ~= bNoGuild then
            return bNoGuild
        end
        if ga ~= gb then
            return ga < gb
        end
        return compareName(a, b)
    elseif sortKey == "pvpRank" then
        -- WoW Forever honor ladder: rank, then progress toward the next one.
        local la, lb = a.rankLadder or {}, b.rankLadder or {}
        if (la.rank or 0) ~= (lb.rank or 0) then return (la.rank or 0) > (lb.rank or 0) end
        if (la.earned or 0) ~= (lb.earned or 0) then return (la.earned or 0) > (lb.earned or 0) end
        return compareName(a, b)
    elseif sortKey == "pvpRating" then
        if (a.bestRating or 0) ~= (b.bestRating or 0) then
            return (a.bestRating or 0) > (b.bestRating or 0)
        end
        return compareName(a, b)
    elseif sortKey == "default" then
        local isLoggedIn = opts.isLoggedInFn
        if isLoggedIn then
            local aOn = isLoggedIn(a)
            local bOn = isLoggedIn(b)
            if aOn ~= bOn then
                return aOn
            end
        end
        if (a.level or 0) ~= (b.level or 0) then
            return (a.level or 0) > (b.level or 0)
        end
        return compareName(a, b)
    end

    if (a.level or 0) ~= (b.level or 0) then
        return (a.level or 0) > (b.level or 0)
    end
    return compareName(a, b)
end

--- Per-tab roster sort profile keys (`db.profile.*`).
CharacterService.TAB_SORT_DB_KEYS = {
    characters = "characterSort",
    professions = "professionSort",
    pve = "pveSort",
    pvp = "pvpSort",
    storage = "storageSort",
}

function CharacterService:GetTabSortTable(profile, tabId)
    local field = self.TAB_SORT_DB_KEYS[tabId]
    if not profile or not field then return nil end
    profile[field] = profile[field] or {}
    return profile[field]
end

function CharacterService:GetTabSortKey(profile, tabId)
    local tbl = self:GetTabSortTable(profile, tabId)
    return self:NormalizeCharacterSortKey(tbl and tbl.key, "default")
end

function CharacterService:SetTabSortKey(profile, tabId, key)
    local tbl = self:GetTabSortTable(profile, tabId)
    if not tbl then return end
    tbl.key = self:NormalizeCharacterSortKey(key, "default")
    if tabId == "professions" and tbl.key ~= "manual" and profile.professionColumnSort then
        profile.professionColumnSort = nil
    end
end

--- True when `rowKey` is the logged-in session character (GUID / roster index parity).
function CharacterService:IsLoggedInCharacterRow(addon, rowKey)
    if not rowKey then return false end
    if issecretvalue and issecretvalue(rowKey) then return false end
    local Utils = ns.Utilities
    local storage = Utils and Utils.GetCharacterStorageKey and Utils:GetCharacterStorageKey(addon)
    if storage and rowKey == storage then return true end
    local resolved = self.ResolveCharactersTableKey and self:ResolveCharactersTableKey(addon)
    if resolved and rowKey == resolved then return true end
    if Utils and Utils.GetCanonicalCharacterKey then
        local canonRow = Utils:GetCanonicalCharacterKey(rowKey)
        if storage and canonRow == storage then return true end
        if resolved and canonRow == resolved then return true end
    end
    return false
end

--- Sort a character list in-place; `orderKey` is the manual-order bucket (favorites / regular / group_*).
function CharacterService:SortCharacterRosterList(list, profile, orderKey, opts)
    opts = opts or {}
    if not list or #list == 0 then return list end

    local compareName = opts.compareNameFn
    if not compareName then
        compareName = function(a, b)
            return CharSortSafeLower(a and a.name) < CharSortSafeLower(b and b.name)
        end
    end

    if not profile then
        table.sort(list, function(a, b)
            return self:CompareCharactersBySortKey(a, b, "default", { compareNameFn = compareName })
        end)
        return list
    end

    local sortMode = opts.sortKey
    if not sortMode and opts.tabId then
        sortMode = self:GetTabSortKey(profile, opts.tabId)
    elseif not sortMode then
        sortMode = self:GetTabSortKey(profile, "characters")
    end
    -- One opts table per sort, not per comparison (the comparator runs O(n log n) times).
    local cmpOpts = { compareNameFn = compareName, isLoggedInFn = opts.isLoggedInFn }
    if sortMode ~= "manual" then
        table.sort(list, function(a, b)
            return self:CompareCharactersBySortKey(a, b, sortMode, cmpOpts)
        end)
        return list
    end

    profile.characterOrder = profile.characterOrder or {
        favorites = {},
        regular = {},
        untracked = {},
    }
    local getCharKey = opts.getCharKeyFn
    local customOrder = profile.characterOrder[orderKey] or {}
    if #customOrder > 0 and getCharKey then
        local ordered = {}
        local charMap = {}
        for i = 1, #list do
            local char = list[i]
            local ck = getCharKey(char)
            if ck then charMap[ck] = char end
        end
        -- Order entries are stored under whatever key the row had when it was ordered (an older
        -- Name-Realm), while the UI key is now the GUID row key: those entries never matched, so
        -- the character fell to the unordered tail and a reorder appended a second entry. Rewrite
        -- each entry to the key the roster uses now, dropping repeats, so ReorderCharacter's exact
        -- match holds too.
        -- Matched by canonical identity onto THIS caller's key form: tabs key rows differently (PvE
        -- uses the canonical key, Characters the row key), and both read the same list.
        local U = ns.Utilities
        local seenKey = {}
        if U and U.GetCanonicalCharacterKey then
            local byCanon = {}
            for ck in pairs(charMap) do
                if type(ck) == "string" and not (issecretvalue and issecretvalue(ck)) then
                    byCanon[U:GetCanonicalCharacterKey(ck) or ck] = ck
                end
            end
            for i = 1, #customOrder do
                local entry = customOrder[i]
                if not charMap[entry] and type(entry) == "string" and not (issecretvalue and issecretvalue(entry)) then
                    local hit = byCanon[U:GetCanonicalCharacterKey(entry) or entry]
                    if hit then customOrder[i] = hit end
                end
            end
        end
        for i = 1, #customOrder do
            local k = customOrder[i]
            if seenKey[k] then customOrder[i] = false else seenKey[k] = true end
        end
        for i = #customOrder, 1, -1 do
            if customOrder[i] == false then table.remove(customOrder, i) end
        end
        for i = 1, #customOrder do
            local charKey = customOrder[i]
            if charMap[charKey] then
                table.insert(ordered, charMap[charKey])
                charMap[charKey] = nil
            end
        end
        local remaining = {}
        for _, char in pairs(charMap) do
            table.insert(remaining, char)
        end
        table.sort(remaining, function(a, b)
            return self:CompareCharactersBySortKey(a, b, "default", cmpOpts)
        end)
        for i = 1, #remaining do
            table.insert(ordered, remaining[i])
        end
        for i = 1, #ordered do
            list[i] = ordered[i]
        end
        for i = #ordered + 1, #list do
            list[i] = nil
        end
        return list
    end

    table.sort(list, function(a, b)
        return self:CompareCharactersBySortKey(a, b, "default", {
            compareNameFn = compareName,
            isLoggedInFn = opts.isLoggedInFn,
        })
    end)
    return list
end

--- Get persisted location for a specific character.
--- @param addon table WarbandNexus addon instance
--- @param charKey string Character GUID or Name-Realm key
--- @return table|nil { uiMapID, zoneName, mapX, mapY, isResting, savedAt }
function CharacterService:GetCharacterLocation(addon, charKey)
    if not addon or not addon.db or not addon.db.global or not addon.db.global.characters then return nil end
    local chars = addon.db.global.characters
    local entry = chars[charKey]
    if not entry and ns.Utilities and ns.Utilities.GetCanonicalCharacterKey then
        local canon = ns.Utilities:GetCanonicalCharacterKey(charKey)
        entry = chars[canon]
    end
    if not entry then return nil end

    if entry.uiMapID or entry.zoneName then
        return {
            uiMapID = entry.uiMapID,
            zoneName = entry.zoneName or "",
            mapX = entry.mapX,
            mapY = entry.mapY,
            isResting = entry.isResting or false,
            savedAt = entry.locationSavedAt or entry.lastSeen or 0,
        }
    end
    return nil
end

--- Get all characters' persisted locations across the Warband.
--- @param addon table WarbandNexus addon instance
--- @return table { [charKey] = locationTable }
function CharacterService:GetAllCharacterLocations(addon)
    local result = {}
    if not addon or not addon.db or not addon.db.global or not addon.db.global.characters then return result end
    for charKey, entry in pairs(addon.db.global.characters) do
        if entry.uiMapID or entry.zoneName then
            result[charKey] = {
                uiMapID = entry.uiMapID,
                zoneName = entry.zoneName or "",
                mapX = entry.mapX,
                mapY = entry.mapY,
                isResting = entry.isResting or false,
                savedAt = entry.locationSavedAt or entry.lastSeen or 0,
                charName = ns.CharDisplayName(entry, charKey),
                classFile = entry.classFile or "PRIEST",
            }
        end
    end
    return result
end

-- EXPORT

return CharacterService