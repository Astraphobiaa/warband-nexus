--[[
    Warband Nexus - Main shell WN_* message listeners (PopulateContent coalescing).
    Split from Modules/UI.lua CreateMainWindow closure.
    Loaded from WarbandNexus.toc immediately before Modules/UI.lua.
]]

local _, ns = ...
-- Pixel-perfect frames (SharedWidgets_Pixel: SetPoint/SetSize snap to whole physical pixels).
local CreateFrame = function(...) return (ns.UI_CreateFrame or _G.CreateFrame)(...) end

ns.UI_RefreshRouter = ns.UI_RefreshRouter or {}

function ns.UI_RefreshRouter.RegisterMainShellListeners(ctx)
    if not ctx or not ctx.addon or not ctx.frame or not ctx.eventsSelf or not ctx.constants or not ctx.state then
        return
    end
    local UIEvents = ctx.eventsSelf
    if UIEvents._wnMainShellListenersRegistered then
        return
    end
    UIEvents._wnMainShellListenersRegistered = true
    local WarbandNexus = ctx.addon
    local f = ctx.frame
    local Constants = ctx.constants
    local st = ctx.state
    local SchedulePopulateContent = ctx.schedulePopulate
    local ScheduleGearTabInventoryNarrowRefresh = ctx.scheduleGearInvNarrow
    local ThrottledScheduleGearAsyncRepaint = ctx.throttledGearAsyncRepaint
    local IsGearTabPopulateQuiet = ctx.isGearTabQuiet
    local UpdateTabVisibility = ctx.updateTabVisibility
    local ScrollMainNavEnsureTabVisible = ctx.scrollNavEnsureTabVisible
    local UpdateTabButtonStates = ctx.updateTabButtonStates
    local GEAR_STORAGE_REC_REFRESH_DEBOUNCE = ctx.gearStorageRecRefreshDebounce or 0.06

    -- Tab-leave paint cancel (gear draw gen, plans browse pump, pve/items chunk gens): UI.lua
    -- ActivateMainTab calls ns.UI_CancelLeavingTabStagedPaint before staged detach/populate.
    -- update arrived so the master OnShow hook (UI.lua CreateMainWindow) can repaint
    -- once on reopen; without this, events during combat-hide or a manual close leave
    -- stale tab content until the user switches tabs.
    local function HiddenOrMissing()
        if not f then return true end
        if not f:IsShown() then
            st.dirtyWhileHidden = true
            return true
        end
        return false
    end
    -- Items > Bags / Bank (flat list): a bag change only needs the stats line + results list
    -- (TryRefreshItemsResultsForBagUpdate), not a full PopulateContent of the tab chrome (2026-10-22).
    -- ITEMS_UPDATED + BAGS_UPDATED arrive together: coalesce with the shell's 100ms POPULATE_DEBOUNCE.
    local ITEMS_RESULTS_REFRESH_DEBOUNCE = 0.1
    local function runItemsResultsRefresh()
        st.itemsResultsRefreshTimer = nil
        if HiddenOrMissing() or f.currentTab ~= "items" then return end
        if WarbandNexus.TryRefreshItemsResultsForBagUpdate and WarbandNexus:TryRefreshItemsResultsForBagUpdate() then
            return
        end
        SchedulePopulateContent()
    end
    local function scheduleItemsResultsRefresh()
        if st.itemsResultsRefreshTimer then
            st.itemsResultsRefreshTimer:Cancel()
        end
        st.itemsResultsRefreshTimer = C_Timer.NewTimer(ITEMS_RESULTS_REFRESH_DEBOUNCE, runItemsResultsRefresh)
    end

    -- NOTE: All RegisterMessage calls use UIEvents as the 'self' key to avoid
    -- overwriting other modules' handlers for the same AceEvent message.
    -- AceEvent allows only ONE handler per (event, self) pair.
    local function onItemsOrBagsInventoryUpdated(event, payload)
        if not HiddenOrMissing() and (f.currentTab == "items" or f.currentTab == "gear") then
            -- Guild Bank reads only the guild bank cache: character bag / bank scans (ITEMS_UPDATED with a
            -- charKey, personal-bank BAGS_UPDATED) used to rebuild its whole storage tree on every loot.
            -- GuildBankScanner sends ITEMS_UPDATED without a payload.
            if f.currentTab == "items" and ns.UI_GetItemsSubTab and ns.UI_GetItemsSubTab() == "guild"
                and (event == Constants.EVENTS.BAGS_UPDATED or (type(payload) == "table" and payload.charKey)) then
                return
            end
            -- Bank > Warband aggregate can sit on this tab while cache finishes; 800ms POPULATE_COOLDOWN
            -- otherwise drops the follow-up populate and the list looks empty until a tab switch.
            local itemsSub = f.currentTab == "items" and ns.UI_GetItemsSubTab and ns.UI_GetItemsSubTab()
            if itemsSub == "warband" then
                SchedulePopulateContent(true)
            elseif f.currentTab == "gear" then
                ScheduleGearTabInventoryNarrowRefresh()
            elseif itemsSub == "mail" or itemsSub == "bagsizes" then
                -- Bank > Mail / Bag Sizes read their own snapshots; item updates do not change them.
                return
            elseif itemsSub == "inventory" or itemsSub == "personal" then
                -- A scan run by the paint itself (before it read the bank) is already on screen.
                if itemsSub == "personal" and type(payload) == "table" and payload.fromDisplay then
                    return
                end
                scheduleItemsResultsRefresh()
            else
                -- Guild: Storage tree (staged chunked paint) keeps the full PopulateContent.
                SchedulePopulateContent()
            end
        end
    end
    WarbandNexus.RegisterMessage(UIEvents, Constants.EVENTS.ITEMS_UPDATED, onItemsOrBagsInventoryUpdated)

    WarbandNexus.RegisterMessage(UIEvents, Constants.EVENTS.GEAR_UPDATED, function(_, payload)
        if not HiddenOrMissing() and f.currentTab == "gear" then
            local gearQuiet = IsGearTabPopulateQuiet()
            -- ScanEquippedGear always reports the logged-in character. If the Gear tab is showing
            -- another roster entry (offline alt), a full PopulateContent here only bumps drawGen,
            -- aborts in-flight storage Find, and leaves recommendations / loading veil stuck.
            local gearCanon = f._gearPopulateCanonKey
            if gearCanon and payload and payload.charKey then
                local U = ns.Utilities
                local pCanon = U and U.GetCanonicalCharacterKey and U:GetCanonicalCharacterKey(payload.charKey) or payload.charKey
                local gCanon = U and U.GetCanonicalCharacterKey and U:GetCanonicalCharacterKey(gearCanon) or gearCanon
                if pCanon and gCanon and pCanon ~= gCanon then
                    return
                end
            end
            -- Stats / crests card follows equip and upgrade changes (slot-only refreshes skip it).
            if WarbandNexus.ScheduleGearSideCardRefresh then
                WarbandNexus:ScheduleGearSideCardRefresh()
            end
            local function runGearStorageRecRefreshNow()
                local equipOnly = st.gearStorageRecRefreshEquipOnly == true
                st.gearStorageRecRefreshEquipOnly = false
                st.gearStorageRecRefreshTimer = nil
                if HiddenOrMissing() or f.currentTab ~= "gear" then return end
                local gearCanon = f._gearPopulateCanonKey
                if not gearCanon then return end
                local gen = ns._gearTabDrawGen or 0
                if equipOnly then
                    if WarbandNexus.NotifyGearStorageEquipChanged then
                        WarbandNexus:NotifyGearStorageEquipChanged(gearCanon)
                    end
                    if WarbandNexus.IsGearStorageScanInFlightForCanon
                        and WarbandNexus:IsGearStorageScanInFlightForCanon(gearCanon) then
                        return
                    end
                    if WarbandNexus.TryRedrawGearStorageRecAfterEquipChange
                        and WarbandNexus:TryRedrawGearStorageRecAfterEquipChange(gearCanon, gen) then
                        return
                    end
                end
                if WarbandNexus.InvalidateGearStorageFindingsCacheForCanon then
                    WarbandNexus:InvalidateGearStorageFindingsCacheForCanon(gearCanon)
                end
                if WarbandNexus.IsGearStorageScanInFlightForCanon
                    and WarbandNexus:IsGearStorageScanInFlightForCanon(gearCanon) then
                    return
                end
                if WarbandNexus.ScheduleGearStorageFindingsResolve then
                    WarbandNexus:ScheduleGearStorageFindingsResolve(gearCanon, gen, function()
                        C_Timer.After(0, function()
                            if HiddenOrMissing() or f.currentTab ~= "gear" then return end
                            if WarbandNexus.RedrawGearStorageRecommendationsOnly then
                                ns._gearStorageAllowEquipSigInvBypass = true
                                WarbandNexus:RedrawGearStorageRecommendationsOnly(gearCanon, ns._gearTabDrawGen or 0, true)
                                ns._gearStorageAllowEquipSigInvBypass = false
                            end
                        end)
                    end)
                elseif WarbandNexus.TryGearStorageRedrawOnly then
                    WarbandNexus:TryGearStorageRedrawOnly()
                end
            end
            local function refreshStorageRec(equipOnly)
                st.gearStorageRecRefreshEquipOnly = equipOnly == true
                if st.gearStorageRecRefreshTimer and st.gearStorageRecRefreshTimer.Cancel then
                    st.gearStorageRecRefreshTimer:Cancel()
                end
                st.gearStorageRecRefreshTimer = nil
                local h = C_Timer.NewTimer(GEAR_STORAGE_REC_REFRESH_DEBOUNCE, runGearStorageRecRefreshNow)
                if type(h) == "table" and h.Cancel then
                    st.gearStorageRecRefreshTimer = h
                else
                    runGearStorageRecRefreshNow()
                end
            end
            local recEnabled = WarbandNexus.IsGearStorageRecommendationsEnabled
                and WarbandNexus:IsGearStorageRecommendationsEnabled()
            local function redrawStorageRecAfterEquipChange()
                -- Unequip-to-bag / new loot: persisted itemStorage can lag; live scan needs a full Find.
                if recEnabled then
                    ScheduleGearTabInventoryNarrowRefresh()
                end
            end
            local function trySlotRefresh(pl)
                if WarbandNexus.TryRefreshGearEquipSlotsOnly and WarbandNexus:TryRefreshGearEquipSlotsOnly(pl) then
                    if recEnabled then
                        redrawStorageRecAfterEquipChange()
                    end
                    return true
                end
                if f._gearDeferChainActive and WarbandNexus.TryRefreshGearEquipSlotsOnly then
                    C_Timer.After(0.15, function()
                        if HiddenOrMissing() or f.currentTab ~= "gear" then return end
                        if WarbandNexus:TryRefreshGearEquipSlotsOnly(pl) then
                            if recEnabled then
                                redrawStorageRecAfterEquipChange()
                            end
                        else
                            SchedulePopulateContent(true)
                        end
                    end)
                    return true
                end
                return false
            end
            if trySlotRefresh(payload) then
                return
            end
            if gearQuiet then
                if recEnabled then
                    redrawStorageRecAfterEquipChange()
                end
                return
            end
            SchedulePopulateContent(true)
        end
    end)
    
    WarbandNexus.RegisterMessage(UIEvents, Constants.EVENTS.PVE_UPDATED, function()
        local VB = ns.VaultButton
        if VB and VB.ScheduleDataRefresh then
            VB.ScheduleDataRefresh()
        end
        if HiddenOrMissing() then return end
        -- PvE tab only. Characters reads the keystone from its character row; the mirror write sends
        -- CHARACTER_UPDATED{ dataType = "mythicKey" } itself, so a second chars repaint here was a double paint.
        if f.currentTab == "pve" then
            if ns.PvE_ClearVaultStatusScratch then
                ns.PvE_ClearVaultStatusScratch()
            end
            -- Cell values (keystone, bounty, delve weeklies) are outside the draw sig: force a full paint.
            if ns.PvEUI and ns.PvEUI.MarkDataDirty then ns.PvEUI.MarkDataDirty() end
            -- Vault data arrives asynchronously via WEEKLY_REWARDS_UPDATE.
            -- Reset cooldown so this event is never silently dropped.
            st.lastEventPopulateTime = 0
            SchedulePopulateContent(true)
        end
    end)
    
    local tryProfessionsIncrementalRefresh -- defined with the profession listeners below

    -- REMOVED: WARBAND_CURRENCIES_UPDATED — no SendMessage exists for this string; dead handler.

    WarbandNexus.RegisterMessage(UIEvents, Constants.EVENTS.CURRENCY_UPDATED, function(_, currencyID)
        if HiddenOrMissing() then return end
        -- 2026-10-22: every currency drain (any loot tick) rebuilt the whole Gear tab and the
        -- Characters tab without the 800ms cooldown. A crest or a batch (nil) still repaints the Gear
        -- tab fully: its bottom crest / gold panel is only drawn by a full paint. Any other single
        -- currency only needs the in-place upgrade economy refresh.
        if f.currentTab == "gear" then
            if WarbandNexus.ScheduleGearSideCardRefresh then
                WarbandNexus:ScheduleGearSideCardRefresh()
            end
            local GT = ns.GearUpgradeTracks
            local crestSet = GT and GT.UPGRADE_CURRENCY_ID_SET_EARLY
            local isCrestOrBatch = type(currencyID) ~= "number" or not crestSet or crestSet[currencyID]
            if not isCrestOrBatch and WarbandNexus.TryRefreshGearUpgradeEconomy
                and WarbandNexus:TryRefreshGearUpgradeEconomy() then
                return
            end
            SchedulePopulateContent(true)
        elseif f.currentTab == "currency" then
            SchedulePopulateContent()
        elseif f.currentTab == "chars" then
            -- Total Gold / WoW Token card: coalesce with the standard cooldown.
            SchedulePopulateContent()
        elseif f.currentTab == "pve" then
            -- Restored Key / crest columns: vault open grants currency before hover tooltip refresh.
            -- Only currencies a PvE cell shows (or a batch) matter; they must also leave the fast
            -- path, which kept the old cell values (2026-10-22).
            local shownCur = ns.PvEUI and ns.PvEUI._shownCurrencyIDs
            if type(currencyID) == "number" and shownCur and not shownCur[currencyID] then return end
            if ns.PvEUI and ns.PvEUI.MarkDataDirty then ns.PvEUI.MarkDataDirty() end
            st.lastEventPopulateTime = 0
            SchedulePopulateContent(true)
        else
            WarbandNexus:UpdateTabCountBadges("currency")
            -- Moxie column; the other currency messages always come together with this one.
            local ProfUI = f.currentTab == "professions" and ns.ProfessionsUI
            if ProfUI and (type(currencyID) ~= "number" or ProfUI.IsMoxieCurrency(currencyID)) then
                tryProfessionsIncrementalRefresh(ns.CharacterService:ResolveCharactersTableKey(WarbandNexus))
            end
        end
    end)

    -- Reputation tab content: ReputationUI.lua registers DrawReputationTab for many WN_REPUTATION_* events.
    -- Tab badge count: refresh cheaply when cache updates without full PopulateContent if user is elsewhere.
    -- ReputationUI.lua redraws the tab on these when active; only refresh the tab button badge when elsewhere.
    WarbandNexus.RegisterMessage(UIEvents, Constants.EVENTS.REPUTATION_UPDATED, function()
        if HiddenOrMissing() then return end
        if f.currentTab ~= "reputations" then
            WarbandNexus:UpdateTabCountBadges("reputations")
        end
    end)

    WarbandNexus.RegisterMessage(UIEvents, Constants.EVENTS.REPUTATION_CACHE_READY, function()
        if HiddenOrMissing() then return end
        if f.currentTab ~= "reputations" then
            WarbandNexus:UpdateTabCountBadges("reputations")
        end
    end)
    
    -- WN_REPUTATION_* refresh: ReputationUI.lua registers DrawReputationTab (avoid double PopulateContent here)
    
    -- Plans / To-Do: add/remove/complete need immediate redraw (skip POPULATE_COOLDOWN).
    -- try_count_set / statistic reseeds can storm during farms — coalesce via debounce + 800ms cooldown.
    WarbandNexus.RegisterMessage(UIEvents, Constants.EVENTS.PLANS_UPDATED, function(_, payload)
        if HiddenOrMissing() or f.currentTab ~= "plans" then return end
        local action = payload and payload.action
        local tryCountBurst = action == "try_count_set" or action == "statistics_reseeded"
            or action == "statistics_seeded"
        local plansCoalesce = tryCountBurst or action == "reminder_changed"
            or action == "criteria_update"
        if plansCoalesce then
            SchedulePopulateContent()
            return
        end
        -- Single-plan deltas (added / removed / progress_changed) repaint only what the plan touches.
        -- This used to full-repopulate the tab (~1-2s on the Achievements tree); the earlier attempt at
        -- an incremental path left stale section layout behind, which the flat browse model fixed --
        -- sections now reflow from their own layout model, so the delta path is safe.
        local planID = payload and payload.planID
        if planID ~= nil and ns.PlansUI_ApplyPlanDelta and ns.PlansUI_ApplyPlanDelta(planID, action) then
            return
        end
        -- daily_plan_updated is a background quest-log rescan, not a click: when the delta path declines
        -- (Weekly Progress cards are not virtualized) coalesce it instead of a cooldown-skipping repaint
        -- on every wave (2026-10-22).
        if action == "daily_plan_updated" then
            SchedulePopulateContent()
            return
        end
        SchedulePopulateContent(true)
    end)
    
    -- Collection scan complete: plans browse coalesces (avoid redraw loop). Collections tab is owned by
    -- CollectionsUI.lua (invalidate caches + sub-tab redraw); a shell PopulateContent here doubled it.
    -- Browse categories share the scan category names: a toy scan finishing does not touch the mount browse.
    -- Active / Weekly views and "all" (or payload-less) completions still repaint.
    local PLANS_SCAN_BROWSE_CATEGORIES = {
        mount = true, pet = true, toy = true, achievement = true, illusion = true, title = true,
    }
    WarbandNexus.RegisterMessage(UIEvents, Constants.EVENTS.COLLECTION_SCAN_COMPLETE, function(_, payload)
        if HiddenOrMissing() then return end
        local tab = f.currentTab
        if tab == "plans" then
            local scanCat = type(payload) == "table" and payload.category or nil
            local viewCat = ns.PlansUI_GetCurrentCategory and ns.PlansUI_GetCurrentCategory()
            if scanCat and viewCat and scanCat ~= viewCat
                and PLANS_SCAN_BROWSE_CATEGORIES[scanCat] and PLANS_SCAN_BROWSE_CATEGORIES[viewCat] then
                return
            end
            SchedulePopulateContent()
        end
    end)
    
    -- Profession tab: deduplicated listeners (ops-022); chars tab still updates on concentration/knowledge/equipment
    local professionStormTimer = nil
    local professionStormNeedsChars = false
    local PROFESSION_STORM_DEBOUNCE = 0.28
    local PROFESSION_STORM_DEBOUNCE_WINDOW_OPEN = 0.85

    local function getProfessionStormDebounce()
        if WarbandNexus.IsProfessionTradeWindowUiCoalesce
            and WarbandNexus:IsProfessionTradeWindowUiCoalesce() then
            return PROFESSION_STORM_DEBOUNCE_WINDOW_OPEN
        end
        return PROFESSION_STORM_DEBOUNCE
    end

    local function professionStormSkipCooldown()
        return WarbandNexus.IsProfessionTradeWindowUiCoalesce
            and WarbandNexus:IsProfessionTradeWindowUiCoalesce() == true
    end

    local function flushProfessionStormRefresh()
        professionStormTimer = nil
        if HiddenOrMissing() then return end
        local needChars = professionStormNeedsChars
        professionStormNeedsChars = false
        if needChars and f.currentTab == "chars" then
            SchedulePopulateContent()
        elseif not needChars and f.currentTab == "professions" and professionStormSkipCooldown() then
            SchedulePopulateContent(true)
        end
    end

    local function scheduleProfessionStormRefresh(alsoChars)
        if alsoChars then professionStormNeedsChars = true end
        if professionStormTimer and professionStormTimer.Cancel then
            professionStormTimer:Cancel()
            professionStormTimer = nil
        end
        if C_Timer and C_Timer.NewTimer then
            professionStormTimer = C_Timer.NewTimer(getProfessionStormDebounce(), flushProfessionStormRefresh)
        else
            C_Timer.After(getProfessionStormDebounce(), flushProfessionStormRefresh)
        end
    end

    local function professionsChunkPaintActive()
        local sc = f.scrollChild
        return sc and sc._wnProfChunkPending == true
    end

    --- Logged-in row repaint only (no full PopulateContent). During chunked first paint, defer row refresh:
    --- _professionDeferredRows[charKey] = "full" or "concentration".
    function tryProfessionsIncrementalRefresh(charKey, concentrationOnly)
        if not charKey or charKey == "all" then return false end
        if professionsChunkPaintActive() then
            local deferred = f._professionDeferredRows or {}
            f._professionDeferredRows = deferred
            deferred[charKey] = concentrationOnly and deferred[charKey] or concentrationOnly and "concentration" or "full"
            return true
        end
        if WarbandNexus.TryRefreshProfessionsLoggedInRow then
            return WarbandNexus:TryRefreshProfessionsLoggedInRow(charKey, concentrationOnly) == true
        end
        return false
    end

    local function flushDeferredProfessionStorm()
        if HiddenOrMissing() or f.currentTab ~= "professions" then
            f._professionDeferredRows = nil
            return
        end
        if f._professionDeferredRows then
            local defRows = f._professionDeferredRows
            f._professionDeferredRows = nil
            for rowKey, kind in pairs(defRows) do
                if WarbandNexus.TryRefreshProfessionsLoggedInRow then
                    WarbandNexus:TryRefreshProfessionsLoggedInRow(rowKey, kind == "concentration")
                end
            end
        end
    end

    local ProfUI = ns.ProfessionsUI
    if ProfUI then
        ProfUI.FlushDeferredShellRefresh = flushDeferredProfessionStorm
    end

    local function onProfessionsTabRefresh(_, charKey)
        if HiddenOrMissing() then return end
        if f.currentTab == "professions" then
            if tryProfessionsIncrementalRefresh(charKey) then return end
            if professionStormSkipCooldown() then
                scheduleProfessionStormRefresh(false)
            end
        end
    end

    local function onProfessionsOrCharsRefresh(_, charKey)
        if HiddenOrMissing() then return end
        if f.currentTab == "professions" then
            if tryProfessionsIncrementalRefresh(charKey) then return end
            if professionStormSkipCooldown() then
                scheduleProfessionStormRefresh(false)
            end
        elseif f.currentTab == "chars" then
            scheduleProfessionStormRefresh(true)
        end
    end

    --- Concentration ticks (passive regen / 60s estimate): row-only when idle; full storm only with trade window open.
    local function onConcentrationUpdated(_, charKey)
        if HiddenOrMissing() then return end
        if f.currentTab == "professions" then
            if tryProfessionsIncrementalRefresh(charKey, true) then
                return
            end
            if professionStormSkipCooldown() then
                scheduleProfessionStormRefresh(false)
            end
            return
        end
        if f.currentTab == "chars" then
            scheduleProfessionStormRefresh(true)
        end
    end

    WarbandNexus.RegisterMessage(UIEvents, Constants.EVENTS.CONCENTRATION_UPDATED, onConcentrationUpdated)
    WarbandNexus.RegisterMessage(UIEvents, Constants.EVENTS.KNOWLEDGE_UPDATED, onProfessionsOrCharsRefresh)
    WarbandNexus.RegisterMessage(UIEvents, Constants.EVENTS.PROFESSION_EQUIPMENT_UPDATED, onProfessionsOrCharsRefresh)
    WarbandNexus.RegisterMessage(UIEvents, Constants.EVENTS.RECIPE_DATA_UPDATED, onProfessionsTabRefresh)
    WarbandNexus.RegisterMessage(UIEvents, Constants.EVENTS.CRAFTING_ORDERS_UPDATED, onProfessionsTabRefresh)
    WarbandNexus.RegisterMessage(UIEvents, Constants.EVENTS.PROFESSION_DATA_UPDATED, onProfessionsTabRefresh)
    WarbandNexus.RegisterMessage(UIEvents, Constants.EVENTS.PROFESSION_COOLDOWNS_UPDATED, onProfessionsTabRefresh)

    -- Professions tab: only roster/profession payloads — gold/ilvl/zone CHARACTER_UPDATED must not full redraw.
    local PROFESSION_CHAR_UPD_TYPES = {
        professions = true,
        customSections = true,
        customSection = true,
        favorite = true,
        rosterPrune = true,
    }

    local function onProfessionsCharacterUpdated(payload)
        if WarbandNexus.IsProfessionTradeWindowUiCoalesce
            and WarbandNexus:IsProfessionTradeWindowUiCoalesce() then
            local ProfUI = ns.ProfessionsUI
            if ProfUI and ProfUI.InvalidateTradeSessionCaches then
                ProfUI.InvalidateTradeSessionCaches()
            end
            return
        end
        local dataType = payload and payload.dataType
        if not dataType or not PROFESSION_CHAR_UPD_TYPES[dataType] then
            return
        end
        if dataType == "professions" then
            local ProfUI = ns.ProfessionsUI
            if ProfUI and ProfUI.InvalidateTradeSessionCaches then
                ProfUI.InvalidateTradeSessionCaches()
            end
        end
        local charKey = payload and payload.charKey
        if tryProfessionsIncrementalRefresh(charKey) then return end
        if professionStormSkipCooldown() then
            scheduleProfessionStormRefresh(false)
        end
    end

    -- Must bypass POPULATE_COOLDOWN: after login/alt switch, ITEMS_UPDATED etc. can set st.lastEventPopulateTime
    -- and this refresh would be dropped — leaving Character tab layout stale or visually broken.
    -- Gear tab rebuilds 3D paperdoll + full card — avoid skipCooldown (full populate every ~0.1s) on
    -- rapid WN_CHARACTER_UPDATED (e.g. item level ticks at 0.3s, DataService) or models appear to "flicker".
    WarbandNexus.RegisterMessage(UIEvents, Constants.EVENTS.CHARACTER_UPDATED, function(_, payload)
        if HiddenOrMissing() then return end
        local tab = f.currentTab
        if tab == "professions" then
            onProfessionsCharacterUpdated(payload)
            return
        end
        if tab ~= "chars" and tab ~= "stats" and tab ~= "gear" then return end
        if payload and payload.dataType == "bagLayout" then return end -- shown on Bank > Bag Sizes only
        if payload and payload.dataType == "pastExpansions" then return end -- shown on the Legacy tab only
        -- Character sheet saved (DataService "stats"): only the Gear stats card shows it.
        if payload and payload.dataType == "stats" then
            if tab == "gear" and WarbandNexus.ScheduleGearSideCardRefresh then
                WarbandNexus:ScheduleGearSideCardRefresh()
            end
            return
        end
        -- Characters tab: avoid skipCooldown here — ilvl/zone/gold batching fires this often and full
        -- PopulateContent every ~100ms feels like a constant refresh (virtual rows make it more noticeable).
        if tab == "chars" then
            if payload and payload.dataType == "mythicKey" then
                SchedulePopulateContent(true)
            else
                SchedulePopulateContent()
            end
        elseif tab == "stats" then
            -- Stats reads only roster rows (name / class / tracking), gold and timePlayed. Gold has its own
            -- listener in StatisticsUI; roster and played-time updates carry no dataType. Zone, rested,
            -- mail, item level, favorite... repainted the whole tab for nothing (2026-10-22).
            local dataType = payload and payload.dataType
            if dataType == nil or dataType == "rosterPrune" then
                SchedulePopulateContent(true)
            end
        elseif tab == "gear" then
            if payload and payload.dataType == "itemLevel" and payload.charKey
                and WarbandNexus.TryRefreshGearTabItemLevelOnly
                and WarbandNexus:TryRefreshGearTabItemLevelOnly(payload.charKey) then
                return
            end
            if f._gearCharUpdSuppressUntil and GetTime() < f._gearCharUpdSuppressUntil then
                return
            end
            if IsGearTabPopulateQuiet() then
                return
            end
            SchedulePopulateContent()
        end
    end)
    
    -- BAGS_UPDATED also feeds the gear-tab recommendation scan (cross-character bag items
    -- are candidates) so newly looted BoEs surface without a manual reopen.
    WarbandNexus.RegisterMessage(UIEvents, Constants.EVENTS.BAGS_UPDATED, onItemsOrBagsInventoryUpdated)

    -- Money: chars Total Gold card, gear-tab affordability (gold-only upgrades).
    WarbandNexus.RegisterMessage(UIEvents, Constants.EVENTS.MONEY_UPDATED, function()
        if HiddenOrMissing() then return end
        if f.currentTab == "gear" then
            if WarbandNexus.TryRefreshGearUpgradeEconomy and WarbandNexus:TryRefreshGearUpgradeEconomy() then
                return
            end
            SchedulePopulateContent(true)
        elseif f.currentTab == "chars" then
            -- Gold cards: coalesce loot / vendor bursts with the standard cooldown (trailing edge keeps
            -- the last value) instead of a full roster rebuild per money tick.
            SchedulePopulateContent()
        end
    end)

    -- Currency variants: gear upgrade panel + currency tab depend on full currency state.
    local function refreshCurrency()
        if HiddenOrMissing() then return end
        if f.currentTab == "gear" then
            if WarbandNexus.TryRefreshGearUpgradeEconomy and WarbandNexus:TryRefreshGearUpgradeEconomy() then
                return
            end
            SchedulePopulateContent(true)
        elseif f.currentTab == "currency" then
            SchedulePopulateContent()
        elseif f.currentTab == "chars" then
            -- Token card on Characters: coalesce with standard cooldown (was skipCooldown → rapid rebuilds).
            SchedulePopulateContent()
        else
            WarbandNexus:UpdateTabCountBadges("currency")
        end
    end
    WarbandNexus.RegisterMessage(UIEvents, Constants.EVENTS.CURRENCIES_UPDATED, refreshCurrency)
    WarbandNexus.RegisterMessage(UIEvents, Constants.EVENTS.CURRENCY_GAINED, refreshCurrency)
    -- Currency tab: this router is the single redraw owner. FullScan sends CACHE_READY then
    -- CURRENCY_UPDATED back-to-back; both land on the same populate debounce = one rebuild per burst.
    -- skipCooldown: CACHE_READY must never be dropped (it ends the tab's loading state).
    WarbandNexus.RegisterMessage(UIEvents, Constants.EVENTS.CURRENCY_CACHE_READY, function()
        if HiddenOrMissing() then return end
        if f.currentTab == "currency" then
            SchedulePopulateContent(true)
            return
        end
        refreshCurrency()
    end)

    -- Collections: obtained/scan results + achievement tracking flips need to redraw cards.
    -- Plans tab also reads obtained state for try-counter rows; Statistics tab shows collection counts.
    -- Collections tab: CollectionsUI.lua owns its coalesced sub-tab redraw (ScheduleCoalescedCollectionRedraw);
    -- a shell PopulateContent here rebuilt the same sub-tab a second time.
    local function refreshCollection()
        if HiddenOrMissing() then return end
        if f.currentTab == "collections" then return end
        if f.currentTab == "plans" or f.currentTab == "stats" then
            -- Plans browse: coalesce COLLECTION_UPDATED storms during background scans (skipCooldown rebuild loop).
            if f.currentTab == "plans" then
                SchedulePopulateContent()
            else
                SchedulePopulateContent(true)
            end
        elseif f.currentTab == "chars" then
            WarbandNexus:UpdateTabCountBadges("collections")
        end
    end
    WarbandNexus.RegisterMessage(UIEvents, Constants.EVENTS.COLLECTIBLE_OBTAINED, refreshCollection)
    WarbandNexus.RegisterMessage(UIEvents, Constants.EVENTS.COLLECTION_UPDATED, refreshCollection)
    WarbandNexus.RegisterMessage(UIEvents, Constants.EVENTS.ACHIEVEMENT_TRACKING_UPDATED, refreshCollection)

    -- Vault: slot/plan completion repaints PvE rows; reward availability uses PVE_UPDATED (no double populate).
    local function refreshVaultBadge()
        local VB = ns.VaultButton
        if VB and VB.ScheduleDataRefresh then
            VB.ScheduleDataRefresh()
        end
    end
    local function refreshVaultSlots()
        refreshVaultBadge()
        if HiddenOrMissing() then return end
        if f.currentTab == "pve" then
            if ns.PvE_ClearVaultStatusScratch then
                ns.PvE_ClearVaultStatusScratch()
            end
            st.lastEventPopulateTime = 0
            SchedulePopulateContent(true)
        end
    end
    WarbandNexus.RegisterMessage(UIEvents, Constants.EVENTS.VAULT_CHECKPOINT_COMPLETED, refreshVaultSlots)
    WarbandNexus.RegisterMessage(UIEvents, Constants.EVENTS.VAULT_SLOT_COMPLETED, refreshVaultSlots)
    WarbandNexus.RegisterMessage(UIEvents, Constants.EVENTS.VAULT_PLAN_COMPLETED, refreshVaultSlots)
    WarbandNexus.RegisterMessage(UIEvents, Constants.EVENTS.VAULT_REWARD_AVAILABLE, refreshVaultBadge)

    -- Tracking toggle changes the visible character roster on every tab that lists chars.
    WarbandNexus.RegisterMessage(UIEvents, Constants.EVENTS.CHARACTER_TRACKING_CHANGED, function()
        if HiddenOrMissing() then return end
        ns._gearStorageInvGen = (ns._gearStorageInvGen or 0) + 1
        SchedulePopulateContent(true)
    end)

    -- Pure UI state (sub-tab switches, expand/collapse, column pickers, theme accent): coalesced rebuild.
    WarbandNexus.RegisterMessage(UIEvents, Constants.EVENTS.UI_MAIN_REFRESH_REQUESTED, function(_, payload)
        if HiddenOrMissing() then return end
        local tab = payload and payload.tab
        if tab and f.currentTab ~= tab then return end
        local skipCooldown = true
        if payload and payload.skipCooldown == false then
            skipCooldown = false
        end
        -- Bypass POPULATE_DEBOUNCE for explicit UI gestures (e.g. Storage section expand/collapse).
        if payload and payload.instantPopulate then
            if st.pendingPopulateTimer then
                if st.pendingPopulateTimer.Cancel then
                    st.pendingPopulateTimer:Cancel()
                end
            end
            st.pendingPopulateTimer = nil
            st.populateDebounceGen = st.populateDebounceGen + 1
            st.pendingPopulateSkipCooldown = false
            if HiddenOrMissing() then return end
            st.lastEventPopulateTime = GetTime()
            local P = ns.Profiler
            local mlab = P and P.enabled and P.SliceLabel and P:SliceLabel(P.CAT.MSG, "UI_MAIN_REFRESH_instant")
            if mlab then P:Start(mlab) end
            WarbandNexus:PopulateContent(true)
            if mlab then P:Stop(mlab) end
            return
        end
        SchedulePopulateContent(skipCooldown)
    end)

    -- Gold management edits + bank money log: chars tab gold cards / popup.
    WarbandNexus.RegisterMessage(UIEvents, Constants.EVENTS.GOLD_MANAGEMENT_CHANGED, function()
        if not HiddenOrMissing() and f.currentTab == "chars" then
            SchedulePopulateContent(true)
        end
    end)
    WarbandNexus.RegisterMessage(UIEvents, Constants.EVENTS.CHARACTER_BANK_MONEY_LOG_UPDATED, function()
        if not HiddenOrMissing() and f.currentTab == "chars" then
            SchedulePopulateContent(true)
        end
    end)

    -- Item metadata async warm-up: cross-character SV links are often cold on login.
    -- Gear tab storage recommendations rely on link-based ilvl (e.g. WuE 253 vs template 233);
    -- when the warm-up completes, re-scan so previously-skipped candidates surface.
    -- A payload means an achievement reward item resolved (CollectionService_Achievements), not the Items
    -- metadata batch: the Gear tab has nothing to re-read (2026-10-22).
    WarbandNexus.RegisterMessage(UIEvents, Constants.EVENTS.ITEM_METADATA_READY, function(_, achievementID)
        if achievementID ~= nil then return end
        if not HiddenOrMissing() and f.currentTab == "gear" then
            if WarbandNexus.TryRefreshAllGearEquipSlotIcons then
                WarbandNexus:TryRefreshAllGearEquipSlotIcons()
            end
            if WarbandNexus.IsGearStorageRecommendationsEnabled
                and WarbandNexus:IsGearStorageRecommendationsEnabled() then
                -- Do not call TryGearStorageRedrawOnly first: a strict cache hit would skip the
                -- Invalidate + narrow refresh pipeline while SV items just gained resolved ilvl data.
                -- ItemsCacheService no longer bumps `_gearStorageInvGen` per metadata batch; this path
                -- soft-invalidates stash findings and coalesces a single ScheduleResolve (debounced).
                ScheduleGearTabInventoryNarrowRefresh()
            end
        end
    end)

    -- Achievement To-Do cards read criteria straight from the API at paint time and nothing
    -- persists them, so a completed step produced no WN_* message: the cached card (and the
    -- session-cached criteria text) stayed put until /reload. Coalesce the CRITERIA_UPDATE burst
    -- (Blizzard fires it several times per change), always drop the caches, and repaint only when
    -- a To-Do surface is actually on screen.
    if not UIEvents._criteriaFrame then
        -- Intentionally raw: `CRITERIA_UPDATE` coalesce host — no visuals (WN_FACTORY inventory).
        local critFrame = CreateFrame("Frame")
        UIEvents._criteriaFrame = critFrame
        critFrame:RegisterEvent("CRITERIA_UPDATE")
        -- A criterion can be another achievement (meta rows); earning it may not tick CRITERIA_UPDATE.
        critFrame:RegisterEvent("ACHIEVEMENT_EARNED")
        critFrame:SetScript("OnEvent", function()
            if UIEvents._criteriaHandler then
                UIEvents._criteriaHandler()
            end
        end)
    end
    do
        local CRITERIA_COALESCE_SEC = 1.0
        local function anyAchievementTodoVisible()
            local tracker = _G.WarbandNexus_PlansTracker
            if tracker and tracker:IsShown() then return true end
            return not HiddenOrMissing() and f.currentTab == "plans"
        end
        UIEvents._criteriaHandler = function()
            local pc = WarbandNexus.planCache
            if not pc or type(pc.achievementIDs) ~= "table" or not next(pc.achievementIDs) then return end
            if UIEvents._criteriaTimer then
                UIEvents._criteriaTimer:Cancel()
            end
            UIEvents._criteriaTimer = C_Timer.NewTimer(CRITERIA_COALESCE_SEC, function()
                UIEvents._criteriaTimer = nil
                -- Invalidate unconditionally: a step completed with the window closed must not
                -- survive as a cached card when the user opens the To-Do later.
                if ns.UI_MarkPlansAchievementCardsDirty then
                    ns.UI_MarkPlansAchievementCardsDirty()
                end
                if not anyAchievementTodoVisible() then return end
                -- Repaint only: nothing was written, so no WN_PLANS_UPDATED (it also woke the daily-quest
                -- index rebuild, reminder cache and Collections redraw ~1/s). Main tab + tracker (2026-10-22).
                WarbandNexus:SendMessage(Constants.EVENTS.UI_MAIN_REFRESH_REQUESTED, { tab = "plans", skipCooldown = false })
                local tracker = _G.WarbandNexus_PlansTracker
                local PTW = ns.PlansTrackerWindow
                if tracker and tracker:IsShown() and PTW and PTW.SchedulePlansUpdatedRefresh then
                    PTW.SchedulePlansUpdatedRefresh({ action = "criteria_update" })
                end
            end)
        end
    end

    -- Blizzard fires GET_ITEM_INFO_RECEIVED whenever a cold-cache hyperlink finishes
    -- async resolution. ResolveStorageItemIlvl bails out (returns 0) on cold links,
    -- so we must re-run the gear scan once the client cache warms — otherwise the
    -- recommendation list stays empty for the entire session.
    if not UIEvents._itemInfoFrame then
        -- Intentionally raw: `GET_ITEM_INFO_RECEIVED` coalesce host — no visuals (WN_FACTORY inventory).
        local infoFrame = CreateFrame("Frame")
        UIEvents._itemInfoFrame = infoFrame
        infoFrame:RegisterEvent("GET_ITEM_INFO_RECEIVED")
        infoFrame:SetScript("OnEvent", function(_, _, itemID, success)
            if UIEvents._itemInfoHandler then
                UIEvents._itemInfoHandler(itemID, success)
            end
        end)
    end
    -- Handler is re-assigned on every registration so it closes over the current f/st;
    -- the frame and its script above are created only once.
    do
        local handler = function(itemID, success)
            if not success then return end
            if HiddenOrMissing() then return end
            if f.currentTab ~= "gear" then return end
            st.gearItemInfoCoalesceGen = st.gearItemInfoCoalesceGen + 1
            local myGen = st.gearItemInfoCoalesceGen
            local snapGearDrawGen = ns._gearTabDrawGen or 0
            if st.gearItemInfoCoalesceTimer and st.gearItemInfoCoalesceTimer.Cancel then
                st.gearItemInfoCoalesceTimer:Cancel()
                st.gearItemInfoCoalesceTimer = nil
            end
            local function runGearItemInfoBatch()
                st.gearItemInfoCoalesceTimer = nil
                if myGen ~= st.gearItemInfoCoalesceGen then return end
                if snapGearDrawGen ~= (ns._gearTabDrawGen or 0) then return end
                if HiddenOrMissing() or f.currentTab ~= "gear" then return end
                local recOn = WarbandNexus.IsGearStorageRecommendationsEnabled
                    and WarbandNexus:IsGearStorageRecommendationsEnabled()
                local gearCanon = f._gearPopulateCanonKey
                if WarbandNexus.TryRefreshAllGearEquipSlotIcons then
                    WarbandNexus:TryRefreshAllGearEquipSlotIcons()
                end
                if not recOn or not gearCanon then return end
                -- Hyperlink warm-up storms during a yielded Find are expected; invalidating/deferring here
                -- produced scan-complete -> deferred invalidate -> immediate rescan loops ("Scanning…" flash).
                if WarbandNexus.IsGearStorageScanInFlightForCanon
                    and WarbandNexus:IsGearStorageScanInFlightForCanon(gearCanon) then
                    return
                end
                if WarbandNexus.ShouldSkipGearStorageNarrowInvalidateForRapidRescan
                    and WarbandNexus:ShouldSkipGearStorageNarrowInvalidateForRapidRescan(gearCanon) then
                    ns._gearStorageAllowEquipSigInvBypass = true
                    local quickOk = WarbandNexus.TryGearStorageRedrawOnly
                        and WarbandNexus:TryGearStorageRedrawOnly()
                    ns._gearStorageAllowEquipSigInvBypass = false
                    -- Redraw misses when equipment moved since the cached scan; rescan instead of
                    -- returning with a stale panel (this branch used to return unconditionally).
                    if not quickOk then ThrottledScheduleGearAsyncRepaint() end
                    return
                end
                -- Prefer committed stash findings; full Invalidate only when the redraw misses.
                ns._gearStorageAllowEquipSigInvBypass = true
                local redrawOk = WarbandNexus.TryGearStorageRedrawOnly
                    and WarbandNexus:TryGearStorageRedrawOnly()
                ns._gearStorageAllowEquipSigInvBypass = false
                if redrawOk then return end
                ThrottledScheduleGearAsyncRepaint()
            end
            local infoDelay = IsGearTabPopulateQuiet() and 0.38 or 0.08
            if C_Timer and C_Timer.NewTimer then
                st.gearItemInfoCoalesceTimer = C_Timer.NewTimer(infoDelay, runGearItemInfoBatch)
            else
                C_Timer.After(infoDelay, runGearItemInfoBatch)
            end
        end
        UIEvents._itemInfoHandler = handler
    end

    -- Live character stats (Gear tab stats card): rating / mastery / primary stat changes. Events per Blizzard
    -- APIDocumentationGenerated 12.1.5 (checked 2026-11-04): COMBAT_RATING_UPDATE and MASTERY_UPDATE carry no
    -- payload, UNIT_STATS carries unitTarget (registered for "player" only). Nothing is persisted, so this is a
    -- display-only repaint; ScheduleGearSideCardRefresh debounces buff / combat storms.
    if not UIEvents._statFrame then
        -- Intentionally raw: stat-event coalesce host — no visuals (WN_FACTORY inventory).
        local statFrame = CreateFrame("Frame")
        UIEvents._statFrame = statFrame
        statFrame:RegisterEvent("COMBAT_RATING_UPDATE")
        statFrame:RegisterEvent("MASTERY_UPDATE")
        statFrame:RegisterUnitEvent("UNIT_STATS", "player")
        statFrame:SetScript("OnEvent", function()
            if UIEvents._statHandler then
                UIEvents._statHandler()
            end
        end)
    end
    UIEvents._statHandler = function()
        -- Not HiddenOrMissing(): stats tick constantly (buffs); a hidden window must not be marked dirty
        -- for a repaint on every open. The next Gear paint reads live stats anyway.
        if not f or not f:IsShown() or f.currentTab ~= "gear" then return end
        if WarbandNexus.ScheduleGearSideCardRefresh then
            WarbandNexus:ScheduleGearSideCardRefresh()
        end
    end

    WarbandNexus.RegisterMessage(UIEvents, Constants.EVENTS.MODULE_TOGGLED, function(_, moduleName, enabled)
        -- Module off = its external windows close too (runs even while the main window is hidden).
        if enabled == false then
            if moduleName == "professions" then
                if ns.RecipeCompanionWindow and ns.RecipeCompanionWindow.Hide then
                    ns.RecipeCompanionWindow.Hide()
                end
                -- Same path as the window's own close button (CreateContainer global name).
                local profInfo = _G.WarbandNexus_ProfessionInfo
                if profInfo and profInfo:IsShown() then profInfo:Hide() end
            elseif moduleName == "plans" then
                local tracker = _G.WarbandNexus_PlansTracker
                if tracker and tracker:IsShown() and WarbandNexus.TogglePlansTrackerWindow then
                    WarbandNexus:TogglePlansTrackerWindow()
                end
            end
        end
        if HiddenOrMissing() or not f.tabButtons then return end
        -- Map module name to tab key (currencies -> currency; others same)
        local tabKey = (moduleName == "currencies") and "currency" or moduleName
        UpdateTabVisibility(f)
        if f.currentTab then
            ScrollMainNavEnsureTabVisible(f, f.currentTab)
        end
        -- Only leave the tab when the module is turned off (enabling must not bounce to Characters).
        if enabled == false and f.currentTab == tabKey then
            f.currentTab = "chars"
            if WarbandNexus.db and WarbandNexus.db.profile then
                WarbandNexus.db.profile.lastTab = "chars"
            end
            UpdateTabButtonStates(f)
            ScrollMainNavEnsureTabVisible(f, f.currentTab)
            SchedulePopulateContent()
        elseif f.currentTab == "items" and ns.UI_GetItemsSubTab and ns.UI_GetItemsSubTab() == "warband"
            and (moduleName == "items" or moduleName == "storage") then
            SchedulePopulateContent(true)
        end
    end)

    WarbandNexus.RegisterMessage(UIEvents, Constants.EVENTS.FONT_CHANGED, function()
        if ns.UI_RefreshExternalFloatingWindows then
            ns.UI_RefreshExternalFloatingWindows()
        end
        if not HiddenOrMissing() then
            SchedulePopulateContent()
        end
    end)
end

--- Shell OnShow dirty-repaint + debug header sync (ops-039 slice).
function ns.UI_RefreshRouter.RegisterShellLifecycleHooks(ctx)
    if not ctx or not ctx.addon or not ctx.frame or not ctx.state or not ctx.schedulePopulate then
        return
    end
    local f = ctx.frame
    if f._wnShellLifecycleHooksRegistered then
        return
    end
    f._wnShellLifecycleHooksRegistered = true
    local WarbandNexus = ctx.addon
    local st = ctx.state
    local SchedulePopulateContent = ctx.schedulePopulate

    f:HookScript("OnShow", function(self)
        ns._wnMainWindowVisible = true
        if not st.dirtyWhileHidden then return end
        st.lastEventPopulateTime = 0
        C_Timer.After(0.2, function()
            if not self:IsShown() then return end
            if st.dirtyWhileHidden then
                SchedulePopulateContent(true)
            end
        end)
    end)

    if ctx.syncDebugHeader then
        local shellEv = ns.Constants and ns.Constants.EVENTS
        if WarbandNexus.RegisterMessage and shellEv and shellEv.UI_DEBUG_HEADER_SYNC then
            if not ns._uiDebugHeaderSyncListener then
                ns._uiDebugHeaderSyncListener = {}
                WarbandNexus.RegisterMessage(ns._uiDebugHeaderSyncListener, shellEv.UI_DEBUG_HEADER_SYNC, function()
                    if f.SyncMainHeaderDebugReloadLayout then
                        f:SyncMainHeaderDebugReloadLayout()
                    end
                end)
            end
        end
    end
end
