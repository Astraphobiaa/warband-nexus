--[[
    Warband Nexus - Event Manager Module
    Centralized WoW event registration with throttle/debounce helpers.
]]

local ADDON_NAME, ns = ...
local WarbandNexus = ns.WarbandNexus
local Constants = ns.Constants
local E = Constants.EVENTS

-- Unique AceEvent handler identity for EventManager
local EventManagerEvents = {}

-- EVENT CONFIGURATION

local EVENT_CONFIG = {
    -- Throttle delays (seconds) - minimum time between processing
    THROTTLE = {
        COLLECTION_CHANGED = 0.5,    -- Debounce rapid collection additions
        PET_LIST_CHANGED = 2.0,      -- Very slow for pet caging
    },
}

local activeTimers = {}    -- Active throttle/debounce timers

-- THROTTLE & DEBOUNCE UTILITIES

local function ProfiledExec(label, fn)
    local P = ns.Profiler
    if P and P.enabled and P.RunSlice then
        return P:RunSlice(P.CAT.MSG, label, fn)
    end
    return fn()
end

local function Debounce(key, interval, func)
    -- Cancel existing timer
    if activeTimers[key] then
        activeTimers[key]:Cancel()
    end

    -- Set new timer
    activeTimers[key] = C_Timer.NewTimer(interval, function()
        activeTimers[key] = nil
        ProfiledExec("Debounce_" .. tostring(key), func)
    end)
end

-- PUBLIC API (WarbandNexus Event Handlers)

--[[
    Debounced COLLECTION_CHANGED handler
    Waits for rapid collection changes to settle
]]
function WarbandNexus:OnCollectionChangedDebounced(event, ...)
    -- TRANSMOG_COLLECTION_UPDATED: debounced illusion handling (mount/pet/toy owned by CollectionService)
    if event == "TRANSMOG_COLLECTION_UPDATED" then
        Debounce("TRANSMOG_COLLECTION", EVENT_CONFIG.THROTTLE.COLLECTION_CHANGED, function()
            self:OnTransmogCollectionUpdated(event)
        end)
        return
    end
    
    -- Invalidate collection cache for any other collection change
    self:InvalidateCollectionCache()
end

--[[
    Debounced PET_LIST_CHANGED handler
    Heavy operation, wait for changes to settle
]]
function WarbandNexus:OnPetListChangedDebounced()
    Debounce("PET_LIST_CHANGED", EVENT_CONFIG.THROTTLE.PET_LIST_CHANGED, function()
        self:OnPetListChanged()
    end)
end

--[[
    Throttled SKILL_LINES_CHANGED handler
    Updates basic profession data, expansion data, and detects profession changes.
]]
function WarbandNexus:OnSkillLinesChanged()
    -- Debounce (trailing edge): a leading-edge throttle dropped the last skill-up of a gathering burst.
    Debounce("SKILL_UPDATE", 2.0, function()
        -- Delegate to ProfessionService ONLY if module is enabled
        -- (data collection, stale data cleanup, expansion refresh)
        if ns.Utilities and ns.Utilities:IsModuleEnabled("professions") then
            if self.OnProfessionChanged then
                self:OnProfessionChanged()
            end
        end

        -- Window-open sync already emits WN_PROFESSION_* / coalesced UI refresh; skip duplicate CHARACTER_UPDATED.
        if self.IsProfessionTradeWindowUiCoalesce and self:IsProfessionTradeWindowUiCoalesce() then
            return
        end

        -- CHARACTER_UPDATED always fires (basic character data, not profession-specific)
        local msgKey = (ns.CharacterService and ns.CharacterService.ResolveSubsidiaryCharacterKey and ns.CharacterService:ResolveSubsidiaryCharacterKey(self, nil))
            or (ns.Utilities and ns.Utilities.GetCharacterStorageKey and ns.Utilities:GetCharacterStorageKey(self))
        if msgKey and ns.Utilities and ns.Utilities.GetCanonicalCharacterKey then
            msgKey = ns.Utilities:GetCanonicalCharacterKey(msgKey) or msgKey
        end
        self:SendMessage(Constants.EVENTS.CHARACTER_UPDATED, {
            charKey = msgKey,
            dataType = "professions"
        })
    end)
end

--[[
    Throttled Item Level Change handler
    Updates character's average item level when equipment changes
]]
function WarbandNexus:OnItemLevelChanged()
    -- Debounce (trailing edge): PLAYER_EQUIPMENT_CHANGED fires before GetAverageItemLevel settles and
    -- PLAYER_AVG_ITEM_LEVEL_UPDATE follows within the window. A leading-edge throttle stored the first
    -- (stale or 0) reading and dropped the settled one.
    Debounce("ITEM_LEVEL_UPDATE", 0.3, function()
        if not ns.CharacterService or not ns.CharacterService:IsCharacterTracked(WarbandNexus) then
            return
        end
        local key = (ns.CharacterService and ns.CharacterService.ResolveSubsidiaryCharacterKey)
            and ns.CharacterService:ResolveSubsidiaryCharacterKey(self, nil)
        if not key then return end
        local tableKey = key
        if ns.CharacterService and ns.CharacterService.ResolveCharactersTableKey then
            local resolved = ns.CharacterService:ResolveCharactersTableKey(self)
            if resolved then tableKey = resolved end
        end
        -- Mirror SaveCurrentCharacterData: row may still be under legacy Name-Realm briefly vs Resolve guid slot.
        local chars = self.db.global.characters
        local entry = chars and (chars[tableKey] or chars[key])
        if not entry then
            -- No row under either key (legacy/renamed slot): a light save creates/relocates
            -- it, otherwise this handler is a silent no-op and ilvl never refreshes again.
            if self.SaveCurrentCharacterData then
                self:SaveCurrentCharacterData({ lightOnly = true, bypassCombatDefer = true })
            end
            return
        end
        if entry then
            local avgItemLevelEquipped = ns.Utilities:GetEquippedItemLevel()
            if issecretvalue and issecretvalue(avgItemLevelEquipped) then return end

            -- Store the raw fractional value — the same convention SaveCurrentCharacterData
            -- writes. (Mixing floored and unfloored writes is what made ilvl displays flicker
            -- between "489" and "489.25"; consumers floor at render time instead.)
            avgItemLevelEquipped = tonumber(avgItemLevelEquipped)
            -- 0 = gear not streamed in yet (login / zoning); keep the stored value, same rule as
            -- SaveCurrentCharacterData and UpdateCharacterCache("itemLevel").
            if not avgItemLevelEquipped or avgItemLevelEquipped <= 0 then return end
            entry.itemLevel = avgItemLevelEquipped
            entry.lastSeen = time()
            
            -- Fire event for UI update (DB-First pattern)
            local msgKey = (ns.CharacterService and ns.CharacterService.ResolveSubsidiaryCharacterKey)
                and ns.CharacterService:ResolveSubsidiaryCharacterKey(self, nil) or key
            self:SendMessage(Constants.EVENTS.CHARACTER_UPDATED, {
                charKey = msgKey,
                dataType = "itemLevel"
            })
        end
    end)
end

-- REPUTATION & CURRENCY EVENT OWNERSHIP
-- UPDATE_FACTION / MAJOR_FACTION_RENOWN_LEVEL_CHANGED: owned by ReputationCacheService
-- CURRENCY_DISPLAY_UPDATE / CHAT_MSG_CURRENCY: owned by CurrencyCacheService
-- Do NOT register or handle these here — single owner prevents duplicate processing.

function WarbandNexus:OnMoneyChanged()
    local tracked = ns.CharacterService and ns.CharacterService:IsCharacterTracked(self)

    -- Cheap synchronous session snapshot (no db.global write, no message fanout).
    -- GetMoney() may be a secret value (Midnight+); never persist opaque/compare without guard.
    -- PLAYER_MONEY is the only read that may confirm a 0 balance (Utilities:GetLiveCharacterMoneyCopper).
    local m = GetMoney()
    if not (issecretvalue and issecretvalue(m)) and m ~= nil then
        local n = tonumber(m)
        if n then
            if ns.Utilities and ns.Utilities.NoteSessionMoneyCopper then
                ns.Utilities:NoteSessionMoneyCopper(n)
            end
            if tracked and self.db and self.db.char then
                self.db.char.lastKnownGold = n
            end
        end
    end

    -- Coalesce the heavy gold write + fanout. Selling a stack at a vendor or looting a chest full of
    -- coins fires PLAYER_MONEY once per item/drop; running UpdateCharacterGold (character-key resolution
    -- + db.global.characters write + roster cache invalidation + CHARACTER_UPDATED dispatch) on EVERY
    -- tick was the merchant/delve lag spike. One trailing pass reads the final balance and emits once;
    -- UpdateCharacterGold covers tracked and untracked alike. Logout still persists synchronously via
    -- FlushDataServiceOnLogout -> UpdateCharacterGold, so a pending debounce never loses the final value.
    if not self.moneyRefreshPending then
        self.moneyRefreshPending = true
        C_Timer.After(0.05, function()
            local addon = WarbandNexus
            if not addon then return end
            addon.moneyRefreshPending = false
            -- Deferred out of the ErrorHandler SafeCall that wrapped the original synchronous call,
            -- so guard it here; a gold-write fault must not surface as a Lua error mid-loot.
            if addon.UpdateCharacterGold then
                pcall(addon.UpdateCharacterGold, addon)  -- writes gold + emits CHARACTER_UPDATED{ dataType = "gold" }
            end
            if ns.CharacterService and ns.CharacterService:IsCharacterTracked(addon) then
                addon:SendMessage(E.MONEY_UPDATED)
            end
        end)
    end
end

--[[
    Called when keystone changes (picked up, upgraded, depleted, slotted)
    Delegates to PvECacheService (single source of truth for C_MythicPlus reads).
]]
function WarbandNexus:OnKeystoneChanged()
    -- Throttle keystone checks to avoid spam
    if self.keystoneCheckPending then
        return
    end

    self.keystoneCheckPending = true
    C_Timer.After(0.5, function()
        if not WarbandNexus then return end
        WarbandNexus.keystoneCheckPending = false
        if WarbandNexus.RequestKeystoneRefresh then
            WarbandNexus:RequestKeystoneRefresh("OnKeystoneChanged", true)
        end
    end)
end

-- INITIALIZATION

--[[
    UI Scale/Resolution change handler
    Resets PixelScale cache and refreshes fonts when UI scale or resolution changes
]]
function WarbandNexus:OnUIScaleChanged()
    -- Immediately clear the pixel-scale cache so stale value is not used during this frame.
    if ns.ResetPixelScale then
        ns.ResetPixelScale()
    end
    -- ResetPixelScale only clears the pixel-grid cache. The font resolution factor is cached
    -- separately in FontManager and had no invalidation path at all, so it kept the value it
    -- computed on the first login frame for the whole session -- text stayed sized for the old
    -- resolution after a UI-scale or display change.
    if ns.FontManager and ns.FontManager.ResetFontResolutionCache then
        ns.FontManager:ResetFontResolutionCache()
    end

    -- Defer the actual font refresh to the next frame.
    -- UIParent:GetEffectiveScale() is only guaranteed to reflect the new scale on the
    -- frame AFTER UI_SCALE_CHANGED / DISPLAY_SIZE_CHANGED fires.  Calling
    -- RefreshAllFonts() synchronously here would sample the old effectiveScale, cache
    -- it into `mult`, and render every FontString at the wrong size until the next
    -- manual font change.  The border-registry handler in SharedWidgets already uses
    -- C_Timer.After(0) for the same reason.
    C_Timer.After(0, function()
        -- Reset again: the deferred call may arrive after another stale cache was built.
        if ns.ResetPixelScale then
            ns.ResetPixelScale()
        end
        if ns.UI_ResetIconMarkupCache then
            ns.UI_ResetIconMarkupCache()
        end
        if ns.FontManager and ns.FontManager.ResetFontResolutionCache then
            ns.FontManager:ResetFontResolutionCache()
        end
        if ns.FontManager and ns.FontManager.RefreshAllFonts then
            ns.FontManager:RefreshAllFonts()
        end
        local LC = ns.UI_LayoutCoordinator
        local mf = WarbandNexus.UI and WarbandNexus.UI.mainFrame
        if LC and LC.OnDisplayMetricsChanged and mf and mf:IsShown() then
            LC:OnDisplayMetricsChanged(mf)
        end
    end)
end

-- Appearance + pet journal: high churn during cold login; not needed for T+0 UI/fonts/items.
-- Gated on profile `modulesEnabled.collections` and registered after COLLECTION_EM_DEFER_SEC
-- (InitializeEventManager already runs at T+0.5 from InitializationService).
local COLLECTION_EM_DEFER_SEC = 2.5

function WarbandNexus:EnsureEventManagerCollectionListeners()
    if self._wnEventMgrCollectionRegistered then return end
    if not (ns.Utilities and ns.Utilities:IsModuleEnabled("collections")) then return end
    self._wnEventMgrCollectionRegistered = true
    self:RegisterEvent("TRANSMOG_COLLECTION_UPDATED", "OnCollectionChangedDebounced")
    self:RegisterEvent("PET_JOURNAL_LIST_UPDATE", "OnPetListChangedDebounced")
end

function WarbandNexus:ClearEventManagerCollectionListeners()
    if not self._wnEventMgrCollectionRegistered then return end
    self:UnregisterEvent("TRANSMOG_COLLECTION_UPDATED")
    self:UnregisterEvent("PET_JOURNAL_LIST_UPDATE")
    self._wnEventMgrCollectionRegistered = false
end

--[[
    Initialize event manager
    Called during OnEnable
]]
function WarbandNexus:InitializeEventManager()
    -- Idempotent: InitializationService may theoretically reschedule startup; AceEvent last-register-wins
    -- would drop handlers — bail after first successful setup.
    if self._wnEventManagerInitialized then
        return
    end
    self._wnEventManagerInitialized = true

    -- WoW Forever's Legacy scan is owned by LegacyService.lua (its own LegacyEvents handler table,
    -- renown filtered to the Legacy faction). Registering ACHIEVEMENT_EARNED here on the addon
    -- object replaced CollectionService's OnAchievementEarned (AceEvent keeps one handler per
    -- event per object) and walked the Legacy tree a second time.

    -- UI Scale/Resolution Events (immediate refresh for consistent rendering)
    self:RegisterEvent("UI_SCALE_CHANGED", "OnUIScaleChanged")
    self:RegisterEvent("DISPLAY_SIZE_CHANGED", "OnUIScaleChanged")
    
    -- BAG_UPDATE: owned by ItemsCacheService (0.5s bucket, single owner)
    -- Do NOT register here — prevents duplicate scanning
    
    -- ── Collection events (single owner: CollectionService) ──
    -- NEW_MOUNT_ADDED, NEW_PET_ADDED, NEW_TOY_ADDED, ACHIEVEMENT_EARNED: always registered at file load
    -- (CollectionService_Events.lua / CollectionService.lua); toasts and Plans consume them. Handlers gate
    -- only collection store/cache writes on IsAnyModuleEnabled("collections", "plans").
    -- Each handler uses incremental updates + SendMessage(COLLECTION_UPDATED) — no EventManager routing needed.
    -- Do NOT register here — AceEvent allows only one handler per event per object,
    -- and re-registering here would OVERWRITE the CollectionService handlers.
    -- TRANSMOG + PET_JOURNAL: deferred + collections toggle — see EnsureEventManagerCollectionListeners.
    if not self._wnEventMgrCollectionMsgHooked then
        self._wnEventMgrCollectionMsgHooked = true
        self:RegisterMessage(E.MODULE_TOGGLED, function(_, moduleName, enabled)
            if moduleName ~= "collections" then return end
            if enabled then
                WarbandNexus:EnsureEventManagerCollectionListeners()
                -- Re-enable: rehydrate the owned cache (same P1 warmup as login).
                C_Timer.After(0.5, function()
                    if WarbandNexus and WarbandNexus.RunCollectionOwnedCacheWarmup
                        and ns.Utilities and ns.Utilities:IsModuleEnabled("collections") then
                        WarbandNexus:RunCollectionOwnedCacheWarmup()
                    end
                end)
            else
                WarbandNexus:ClearEventManagerCollectionListeners()
            end
        end)
    end
    C_Timer.After(COLLECTION_EM_DEFER_SEC, function()
        if WarbandNexus then
            WarbandNexus:EnsureEventManagerCollectionListeners()
        end
    end)
    -- ACHIEVEMENT_EARNED: owned by CollectionService (registered at file load, always on)
    -- TOYS_UPDATED: removed — spams on every toy use/cooldown
    
    -- PvE events are now handled by PvECacheService (RegisterPvECacheEvents)
    -- Removed duplicate registration to prevent conflicts
    
    -- Profession basic data (which professions a character has)
    self:RegisterEvent("SKILL_LINES_CHANGED", "OnSkillLinesChanged")
    
    -- Profession window events (ProfessionService + RecipeCompanionWindow)
    -- All profession events are guarded: zero processing when module is disabled
    local IsModuleEnabled = ns.Utilities and ns.Utilities.IsModuleEnabled
    
    -- Recipes are only readable while a trade skill session is open, and the Character tab needs
    -- them on WoW Forever whether or not the Professions module is on -- so this sits ahead of
    -- the module gate on both events that signal an open window. Blizzard's own profession frame
    -- renders blank on that client (confirmed with every addon disabled), which makes our copy
    -- the only place the list can be read; all the more reason not to miss the capture.
    -- One capture per open window, retried a few times: the list can still be empty (or the base
    -- profession id still 0) when the first debounced read runs, and TRADE_SKILL_LIST_UPDATE is
    -- not guaranteed to fire again afterwards. A single failed read left that character with no
    -- recipes at all, so every other character saw "open this window" for it.
    local RECIPE_SCAN_RETRY_SEC = 1.0
    local RECIPE_SCAN_MAX_TRIES = 6
    -- busy: a chunked capture is in flight (it spans frames). dirty: the list changed meanwhile,
    -- so one more capture runs once it lands.
    local recipeScanTries, recipeScanDone = 0, false
    local recipeScanBusy, recipeScanDirty = false, false
    local ScanProfessionRecipes  -- forward declare: the completion handler re-arms it

    local function OnRecipeScanDone(entry, reason)
        recipeScanBusy = false
        if entry then
            recipeScanDone = true
            -- Per-api answer counts: shows at a glance which apis are empty on this client.
            local h = entry.apiHits
            if ns.DebugPrint and type(h) == "table" then
                ns.DebugPrint(string.format("|cff9370DB[Recipes]|r %s: %d recipes, category %d, reagents %d,"
                    .. " description %d, source %d/%d unlearned, requires %d, output %d, cooldown %d, link %d,"
                    .. " tiers %d, optional %d, qualities %d, operation %d",
                    tostring(entry.name), #entry.recipes, h.category, h.reagents, h.description,
                    h.source, h.unlearned, h.requires, h.output, h.cooldown, h.link,
                    h.tiers or 0, h.optional or 0, h.qualities or 0, h.operation or 0))
            end
            if recipeScanDirty then
                recipeScanDirty, recipeScanDone = false, false
                ScanProfessionRecipes(RECIPE_SCAN_RETRY_SEC)
            end
            return
        end
        -- Someone else's list (linked, guild, NPC crafter): never this character's recipes,
        -- and waiting will not change that.
        if reason == "foreign" then
            recipeScanDone = true
            return
        end
        recipeScanTries = recipeScanTries + 1
        if recipeScanTries < RECIPE_SCAN_MAX_TRIES then
            ScanProfessionRecipes(RECIPE_SCAN_RETRY_SEC)
        elseif ns.DebugPrint then
            ns.DebugPrint("|cff9370DB[Recipes]|r capture failed after " .. recipeScanTries
                .. " tries: " .. tostring(reason))
        end
    end

    -- Wraps the handler so an error inside it (it runs from a timer, beside Blizzard's own frame)
    -- clears the busy flag instead of wedging every later capture.
    local function SafeRecipeScanDone(entry, reason)
        local ok, err = pcall(OnRecipeScanDone, entry, reason)
        if not ok then
            recipeScanBusy = false
            if ns.DebugPrint then ns.DebugPrint("|cff9370DB[Recipes]|r " .. tostring(err)) end
        end
    end

    function ScanProfessionRecipes(delay)
        Debounce("PROFESSION_RECIPES", delay or 0.5, function()
            if recipeScanDone or not WarbandNexus.ScanProfessionRecipes then return end
            if recipeScanBusy then
                recipeScanDirty = true
                return
            end
            if not (ns.CharacterService and ns.CharacterService:IsCharacterTracked(WarbandNexus)) then
                return
            end
            recipeScanBusy = true
            -- pcall: this runs in a timer alongside Blizzard's own frame, and an error escaping
            -- here would land on that frame rather than on us.
            local ok, entry, reason = pcall(WarbandNexus.ScanProfessionRecipes, WarbandNexus, SafeRecipeScanDone)
            if not ok then
                SafeRecipeScanDone(nil, entry)
            elseif reason ~= "pending" then
                SafeRecipeScanDone(entry, reason)
            end
        end)
    end

    self:RegisterEvent("TRADE_SKILL_SHOW", function()
        recipeScanTries, recipeScanDone = 0, false
        ScanProfessionRecipes()
        if not (IsModuleEnabled and ns.Utilities:IsModuleEnabled("professions")) then return end
        if WarbandNexus.OnTradeSkillShow then
            WarbandNexus:OnTradeSkillShow()
        end
    end)
    self:RegisterEvent("TRADE_SKILL_DATA_SOURCE_CHANGED", function()
        -- Same window, different profession: capture that one too.
        recipeScanTries, recipeScanDone = 0, false
        ScanProfessionRecipes()
        if not (IsModuleEnabled and ns.Utilities:IsModuleEnabled("professions")) then return end
        if WarbandNexus.OnTradeSkillDataSourceChanged then
            WarbandNexus:OnTradeSkillDataSourceChanged()
        elseif WarbandNexus.OnTradeSkillShow then
            WarbandNexus:OnTradeSkillShow()
        end
    end)
    self:RegisterEvent("TRADE_SKILL_CLOSE", function()
        -- Nothing is readable once the window is gone; stop any pending retry.
        recipeScanDone = true
        if not (IsModuleEnabled and ns.Utilities:IsModuleEnabled("professions")) then return end
        if WarbandNexus.OnTradeSkillClose then
            WarbandNexus:OnTradeSkillClose()
        end
    end)
    
    -- Recipe learned event (update recipe knowledge incrementally)
    self:RegisterEvent("NEW_RECIPE_LEARNED", function()
        if not (IsModuleEnabled and ns.Utilities:IsModuleEnabled("professions")) then return end
        if WarbandNexus.OnNewRecipeLearned then
            WarbandNexus:OnNewRecipeLearned()
        end
    end)
    
    -- Recipe list updated (fires after crafting, skill changes — refreshes firstCraft/canSkillUp)
    self:RegisterEvent("TRADE_SKILL_LIST_UPDATE", function()
        -- Recipes are only readable while this window is open, and the Character tab needs them
        -- on WoW Forever regardless of whether the Professions module is on -- so this runs
        -- before the module gate below. Debounced: the event fires repeatedly as the list fills.
        -- A list update means the content changed (recipe learned, another profession shown),
        -- so a capture already taken for this window is stale.
        recipeScanDone = false
        -- Retail fires this in bursts while the list fills; a longer debounce keeps that to one
        -- capture, and a capture already in flight just marks itself dirty.
        ScanProfessionRecipes(1.5)
        if not (IsModuleEnabled and ns.Utilities:IsModuleEnabled("professions")) then return end
        if WarbandNexus.OnTradeSkillListUpdate then
            WarbandNexus:OnTradeSkillListUpdate()
        end
    end)
    -- Crafter order page tab counts (the guild order count has no getter)
    self:RegisterEvent("CRAFTINGORDERS_UPDATE_ORDER_COUNT", function(_, orderType, numOrders)
        if not (IsModuleEnabled and ns.Utilities:IsModuleEnabled("professions")) then return end
        if WarbandNexus.OnCraftingOrdersOrderCount then
            WarbandNexus:OnCraftingOrdersOrderCount(orderType, numOrders)
        end
    end)
    self:RegisterEvent("QUEST_TURNED_IN", function(event, questID, ...)
        -- Consolidated handler: DailyQuestManager + ProfessionService + PvECacheService share this event.
        -- AceEvent allows ONE handler per (event, self) — DailyQuestManager no longer registers
        -- separately to avoid silent overwrite.
        if WarbandNexus.OnDailyQuestCompleted then
            WarbandNexus:OnDailyQuestCompleted(event, questID, ...)
        end
        if WarbandNexus.OnPvEQuestProgressChanged then WarbandNexus:OnPvEQuestProgressChanged() end
        if IsModuleEnabled and ns.Utilities:IsModuleEnabled("professions") then
            if WarbandNexus.OnProfessionQuestProgressChanged then
                WarbandNexus:OnProfessionQuestProgressChanged()
            end
        end
    end)

    -- Item-consumed quests (treatises, knowledge treasures, gathering items) complete without
    -- firing QUEST_TURNED_IN. Listen to QUEST_LOG_UPDATE and spec currency events to refresh.
    -- Consolidated owner: AceEvent keeps ONE handler per event per object, so
    -- DailyQuestManager's daily-plan refresh is dispatched from here too.
    self:RegisterEvent("QUEST_LOG_UPDATE", function()
        if WarbandNexus._dailyQuestManagerInitialized and WarbandNexus.OnDailyQuestUpdate then
            WarbandNexus:OnDailyQuestUpdate()
        end
        if WarbandNexus.OnPvEQuestProgressChanged then WarbandNexus:OnPvEQuestProgressChanged() end
        if not (IsModuleEnabled and ns.Utilities:IsModuleEnabled("professions")) then return end
        if WarbandNexus.OnProfessionQuestProgressChanged then
            WarbandNexus:OnProfessionQuestProgressChanged()
        end
    end)

    self:RegisterEvent("TRAIT_TREE_CURRENCY_INFO_UPDATED", function()
        if not (IsModuleEnabled and ns.Utilities:IsModuleEnabled("professions")) then return end
        if WarbandNexus.OnProfessionQuestProgressChanged then
            WarbandNexus:OnProfessionQuestProgressChanged()
        end
    end)

    if E and E.BAGS_UPDATED then
        WarbandNexus.RegisterMessage(EventManagerEvents, E.BAGS_UPDATED, function()
            if not (IsModuleEnabled and ns.Utilities:IsModuleEnabled("professions")) then return end
            if WarbandNexus.OnProfessionQuestProgressChanged then
                WarbandNexus:OnProfessionQuestProgressChanged()
            end
        end)
    end
    
    -- Weekly knowledge catch-up currency: piggyback on CurrencyCacheService's output
    -- WN_CURRENCY_UPDATED fires with currencyID when a single currency changes.
    -- (Concentration listens to the game's own event: ProfessionService_Readings.lua.)
    -- NOTE: Uses EventManagerEvents as 'self' key to avoid overwriting CurrencyUI's handler.
    WarbandNexus.RegisterMessage(EventManagerEvents, E.CURRENCY_UPDATED, function(_, currencyID)
        if not (IsModuleEnabled and ns.Utilities:IsModuleEnabled("professions")) then return end
        if currencyID and WarbandNexus.OnProfessionProgressCurrencyChanged then
            WarbandNexus:OnProfessionProgressCurrencyChanged(currencyID)
        end
    end)
    
    -- Centralized Reset Listeners (Event-Driven Reset Dispatch)
    if E.WEEKLY_RESET_OCCURRED then
        WarbandNexus.RegisterMessage(EventManagerEvents, E.WEEKLY_RESET_OCCURRED, function()
            -- Professions weekly knowledge & quests sweep
            if WarbandNexus.CollectMidnightKnowledgeOnLogin then
                WarbandNexus:CollectMidnightKnowledgeOnLogin()
            end
            -- Plans weekly vault reset
            if WarbandNexus.CheckWeeklyReset then
                WarbandNexus:CheckWeeklyReset()
            end
            -- Daily quest manager weekly reset
            if WarbandNexus.UpdateDailyQuestWeeklyReset then
                WarbandNexus:UpdateDailyQuestWeeklyReset()
            end
        end)
    end

    if E.DAILY_RESET_OCCURRED then
        WarbandNexus.RegisterMessage(EventManagerEvents, E.DAILY_RESET_OCCURRED, function()
            -- Recurring plans reset
            if WarbandNexus.CheckRecurringPlanResets then
                WarbandNexus:CheckRecurringPlanResets()
            end
            -- Daily quest refresh
            if WarbandNexus.RefreshDailyQuestsOnDailyReset then
                WarbandNexus:RefreshDailyQuestsOnDailyReset()
            end
        end)
    end
    
    -- Character tab Skill / Talent columns. On WoW Forever the talent tree IS the Traits system,
    -- so it moves on the same TRAIT_* events the profession specs use. AceEvent keeps one handler
    -- per event, so this rides the existing registrations instead of adding a second pair that
    -- would silently replace them. Debounced: spending several points fires one event each.
    -- Retail has neither column (classicTalentTree / trainedSpells), so the rescan is skipped there:
    -- TRAIT_* and SPELLS_CHANGED fire on every loadout or spec swap.
    local function RescanCharacterSystems()
        if WarbandNexus.SupportsFeature
            and not (WarbandNexus:SupportsFeature("classicTalentTree")
                or WarbandNexus:SupportsFeature("trainedSpells")) then
            return
        end
        Debounce("CHARACTER_SYSTEMS", 0.5, function()
            if not WarbandNexus.ScanCharacterSystems then return end
            if not (ns.CharacterService and ns.CharacterService:IsCharacterTracked(WarbandNexus)) then
                return
            end
            WarbandNexus:ScanCharacterSystems()
        end)
    end

    -- Knowledge: TRAIT_NODE_CHANGED fires when profession spec points are spent
    -- TRAIT_CONFIG_UPDATED fires when spec tree is modified
    self:RegisterEvent("TRAIT_NODE_CHANGED", function()
        RescanCharacterSystems()
        if not (IsModuleEnabled and ns.Utilities:IsModuleEnabled("professions")) then return end
        if WarbandNexus.OnKnowledgeChanged then
            WarbandNexus:OnKnowledgeChanged()
        end
    end)
    
    self:RegisterEvent("TRAIT_CONFIG_UPDATED", function()
        RescanCharacterSystems()
        if not (IsModuleEnabled and ns.Utilities:IsModuleEnabled("professions")) then return end
        if WarbandNexus.OnKnowledgeChanged then
            WarbandNexus:OnKnowledgeChanged()
        end
    end)

    -- Spellbook side: a new rank changes what the Skill column counts. PLAYER_LEVEL_UP is not
    -- registered here: DataService's RegisterCharacterCacheEvents (T+2.2s) owns it on this object
    -- and always replaced this handler, so it never ran. The Skill column's level side is
    -- TrainerService's PLAYER_LEVEL_CHANGED (own LevelUpEvents table).
    for _, evt in ipairs({ "LEARNED_SPELL_IN_TAB", "SPELLS_CHANGED" }) do
        self:RegisterEvent(evt, RescanCharacterSystems)
    end

    -- Class trainer: the only place WoW Forever publishes spells the character has NOT learned.
    -- TRAINER_UPDATE rather than TRAINER_SHOW alone, because the service list is not populated
    -- the instant the frame appears. The scan itself flips the service filters, which fires
    -- TRAINER_UPDATE again; OnTrainerUpdate skips an update that left the visible list unchanged,
    -- so the scan's own filter round-trip cannot re-arm it.
    local function ScanTrainer()
        Debounce("TRAINER_SCAN", 0.3, function()
            if not WarbandNexus.OnTrainerUpdate then return end
            WarbandNexus:OnTrainerUpdate()
        end)
    end
    self:RegisterEvent("TRAINER_SHOW", function()
        if WarbandNexus.OnTrainerVisitChanged then WarbandNexus:OnTrainerVisitChanged() end
        ScanTrainer()
    end)
    self:RegisterEvent("TRAINER_UPDATE", ScanTrainer)
    self:RegisterEvent("TRAINER_CLOSED", function()
        -- A pending scan would read the closed trainer's stale count.
        if activeTimers["TRAINER_SCAN"] then
            activeTimers["TRAINER_SCAN"]:Cancel()
            activeTimers["TRAINER_SCAN"] = nil
        end
        if WarbandNexus.OnTrainerVisitChanged then WarbandNexus:OnTrainerVisitChanged() end
    end)


    -- Periodic recharge timer: 60s tick for UI recalculation
    -- Only start if professions module is enabled AND character is tracked
    C_Timer.After(5, function()
        if not (ns.Utilities and ns.Utilities:IsModuleEnabled("professions")) then return end
        if not (ns.CharacterService and ns.CharacterService:IsCharacterTracked(WarbandNexus)) then return end
        if WarbandNexus and WarbandNexus.StartRechargeTimer then
            WarbandNexus:StartRechargeTimer()
        end
    end)
    
    -- Initialize Recipe Companion Window (deferred: UI modules must be loaded)
    C_Timer.After(0.1, function()
        if WarbandNexus and WarbandNexus.InitializeRecipeCompanion then
            WarbandNexus:InitializeRecipeCompanion()
        end
    end)
    
    -- Item Level Events (throttled to avoid spam during rapid gear swaps)
    -- PLAYER_EQUIPMENT_CHANGED: also check profession equipment slots (20, 21, 22)
    self:RegisterEvent("PLAYER_EQUIPMENT_CHANGED", function(_, slot)
        -- Item level update (existing)
        if WarbandNexus.OnItemLevelChanged then
            WarbandNexus:OnItemLevelChanged()
        end
        -- Gear cache update (equipped slots 1-17)
        if WarbandNexus.OnGearEquipmentChanged then
            WarbandNexus:OnGearEquipmentChanged(slot)
        end
        -- Profession equipment update (slot-filtered in handler)
        if IsModuleEnabled and ns.Utilities:IsModuleEnabled("professions") then
            if WarbandNexus.OnEquipmentChanged then
                WarbandNexus:OnEquipmentChanged(slot)
            end
        end
    end)
    self:RegisterEvent("PLAYER_AVG_ITEM_LEVEL_UPDATE", "OnItemLevelChanged")
    self:RegisterEvent("ITEM_UPGRADE_MASTER_UPDATE", function()
        if WarbandNexus.OnItemLevelChanged then
            WarbandNexus:OnItemLevelChanged()
        end
        if WarbandNexus.OnGearEquipmentChanged then
            WarbandNexus:OnGearEquipmentChanged()
        end
    end)
    
    -- Keystone tracking (optimized - check only keystone-related events)
    -- CHALLENGE_MODE_KEYSTONE_SLOTTED: Fired when a keystone is inserted into the pedestal
    self:RegisterEvent("CHALLENGE_MODE_KEYSTONE_SLOTTED", function()
        if WarbandNexus.OnKeystoneChanged then
            WarbandNexus:OnKeystoneChanged()
        end
    end)
    
    -- MYTHIC_PLUS_CURRENT_AFFIX_UPDATE: owned by PvECacheService (weekly reset + keystone refresh)
    
    -- BAG_UPDATE_DELAYED: owned by ItemsCacheService (single owner)
    -- Keystone detection + collectible checks are integrated there
    
    -- UPDATE_FACTION / MAJOR_FACTION_RENOWN_*: owned by ReputationCacheService (SnapshotDiff)
    -- CURRENCY_DISPLAY_UPDATE: owned by CurrencyCacheService (FIFO queue)
    -- Concentration piggyback: via WN_CURRENCY_CHANGED message (see above)
    
end

-- Export EventManager
ns.EventManager = WarbandNexus
