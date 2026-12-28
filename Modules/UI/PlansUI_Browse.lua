--[[
    Warband Nexus - Plans browse tab virtual list / draw slice (ops-036)
    DrawBrowser, DrawBrowserResults, achievement browse virtual list.
    Loaded after PlansUI_SourceParser.lua, before PlansUI.lua.
]]

local ADDON_NAME, ns = ...
-- Pixel-perfect frames (SharedWidgets_Pixel: SetPoint/SetSize snap to whole physical pixels).
local CreateFrame = function(...) return (ns.UI_CreateFrame or _G.CreateFrame)(...) end
local WarbandNexus = ns.WarbandNexus
--- Live markup role table (`SharedWidgets_Theme.lua`). Mutated in place on theme change,
--- so this reference stays current -- never copy a role out of it into another local.
local HEX = ns.UI_HEX
local issecretvalue = issecretvalue
local FontManager = ns.FontManager

local Browse = ns.PlansUI_Browse or {}
ns.PlansUI_Browse = Browse

local SearchStateManager = ns.SearchStateManager
local SearchResultsRenderer = ns.SearchResultsRenderer
local COLORS = ns.UI_COLORS
local CreateCard = ns.UI_CreateCard
local CreateSearchBox = ns.UI_CreateSearchBox
local CreateExpandableRow
local FormatTextNumbers = ns.UI_FormatTextNumbers
local PLAN_TYPES = ns.PLAN_TYPES
local ApplyVisuals = ns.UI_ApplyVisuals
local CreateResultsContainer = ns.UI_CreateResultsContainer
local DebugPrint = ns.DebugPrint
local IsDebugModeEnabled = ns.IsDebugModeEnabled

local TeardownPlansAchievementBrowse
local DetachOwnedPlansInnerScroll
local ProfileBool
local PlansContentPadH
local GetLayout
local getCachedCategoryTree
local setCachedCategoryTree
local PLANS_ACH_CATEGORY_CACHE_MIN_IDS

local function SafeLower(s)
    if issecretvalue and issecretvalue(s) then return "" end
    if not s or s == "" then return "" end
    return s:lower()
end

local function ResolvePlansContentWidth(parent, fallbackWidth)
    if parent and parent.GetWidth then
        local pw = parent:GetWidth()
        if pw and pw > 1 then
            return pw
        end
    end
    return fallbackWidth or 400
end

local function SchedulePlansVisibleSync(refreshFn)
    if type(refreshFn) ~= "function" then return end
    C_Timer.After(0, function()
        if (ns.PlansUI_GetCurrentCategory and ns.PlansUI_GetCurrentCategory()) ~= "achievement" then return end
        local mf = WarbandNexus.UI and WarbandNexus.UI.mainFrame
        if not mf or not mf:IsShown() or mf.currentTab ~= "plans" then return end
        refreshFn()
    end)
    C_Timer.After(0.05, function()
        if (ns.PlansUI_GetCurrentCategory and ns.PlansUI_GetCurrentCategory()) ~= "achievement" then return end
        local mf = WarbandNexus.UI and WarbandNexus.UI.mainFrame
        if not mf or not mf:IsShown() or mf.currentTab ~= "plans" then return end
        refreshFn()
    end)
end

function Browse.Install(addon, deps)
    TeardownPlansAchievementBrowse = deps.TeardownPlansAchievementBrowse
    DetachOwnedPlansInnerScroll = deps.DetachOwnedPlansInnerScroll
    ProfileBool = deps.ProfileBool
    PlansContentPadH = deps.PlansContentPadH
    GetLayout = deps.GetLayout
    getCachedCategoryTree = deps.cachedCategoryTree
    setCachedCategoryTree = deps.setCachedCategoryTree
    PLANS_ACH_CATEGORY_CACHE_MIN_IDS = deps.PLANS_ACH_CATEGORY_CACHE_MIN_IDS
    CreateExpandableRow = function(parent, width, rowHeight, data, isExpanded, onToggle)
        local fn = ns.UI_CreateExpandableRow
        if not fn then
            error("WarbandNexus: UI_CreateExpandableRow missing")
        end
        return fn(parent, width, rowHeight, data, isExpanded, onToggle)
    end
end

local function ClearPlanReminderForBrowseItem(addon, category, itemID)
    if not addon or not itemID or not addon.RemovePlanReminder then return end
    ns._plansBrowseReminderCleared = ns._plansBrowseReminderCleared or {}
    local memoKey = (category or "") .. ":" .. tostring(itemID)
    if ns._plansBrowseReminderCleared[memoKey] then return end
    local plans = addon.db and addon.db.global and addon.db.global.plans
    if not plans then return end
    for _, plan in pairs(plans) do
        if plan and plan.id and plan.type == category then
            local match = false
            if category == "mount" and plan.mountID == itemID then match = true
            elseif category == "pet" and plan.speciesID == itemID then match = true
            elseif category == "toy" and plan.itemID == itemID then match = true
            elseif category == "illusion" and (plan.illusionID == itemID or plan.sourceID == itemID) then match = true
            elseif category == "achievement" and plan.achievementID == itemID then match = true
            elseif category == "title" and plan.titleID == itemID then match = true
            end
            if match then
                local r = plan.reminder
                if r and r.enabled ~= false then
                    if addon:RemovePlanReminder(plan.id) then
                        ns._plansBrowseReminderCleared[memoKey] = true
                    end
                else
                    ns._plansBrowseReminderCleared[memoKey] = true
                end
                return
            end
        end
    end
    ns._plansBrowseReminderCleared[memoKey] = true
end

local function MergePlansBrowseResults(collectedList, uncollectedList, showPlanned, showCompleted)
    if showCompleted and showPlanned then
        local seen, out = {}, {}
        for i = 1, #(uncollectedList or {}) do
            local item = uncollectedList[i]
            local id = item and item.id
            if item and item.isPlanned and id and not seen[id] then
                seen[id] = true
                out[#out + 1] = item
            end
        end
        for i = 1, #(collectedList or {}) do
            local item = collectedList[i]
            local id = item and item.id
            if item and item.isPlanned and id and not seen[id] then
                seen[id] = true
                out[#out + 1] = item
            end
        end
        return out
    elseif showCompleted and not showPlanned then
        local out = {}
        for i = 1, #(collectedList or {}) do
            local item = collectedList[i]
            if item and item.isPlanned then
                out[#out + 1] = item
            end
        end
        return out
    elseif showPlanned and not showCompleted then
        local out = {}
        for i = 1, #(uncollectedList or {}) do
            local item = uncollectedList[i]
            if item and item.isPlanned then
                out[#out + 1] = item
            end
        end
        return out
    end
    return uncollectedList or {}
end

function WarbandNexus:DrawBrowser(parent, yOffset, width, category)
    parent._plansCardLayoutManager = nil
    if ns.UI_HideAllPlansEmptyStateCards then
        ns.UI_HideAllPlansEmptyStateCards(parent)
    elseif ns.UI_HideEmptyStateCard then
        ns.UI_HideEmptyStateCard(parent, "plans")
        ns.UI_HideEmptyStateCard(parent, "plans_browse")
    end
    if parent.emptyStateContainer then
        parent.emptyStateContainer:Hide()
    end
    -- Browse is not the To-Do List: hide the active-list virtual host so its cards don't bleed underneath.
    if parent._wnPlansActiveHost then
        parent._wnPlansActiveHost:Hide()
    end

    -- Search box lives in the fixedHeader chrome (Browse.PlaceHeaderSearch); the body starts with results.
    -- Persistent results container reused across sub-tab switches. Creating a fresh container per click
    -- (and reparenting every card into it) was the reparent storm behind the 6-7s freeze. The virtual grid
    -- keeps its pooled cards parented to this one container for the whole session.
    local padH = PlansContentPadH()
    local resultsContainer = parent._wnPlansBrowsePersistent
    if resultsContainer and resultsContainer:GetParent() ~= parent then
        resultsContainer:SetParent(parent)
    end
    if not resultsContainer then
        resultsContainer = CreateResultsContainer(parent, yOffset, padH)
        if resultsContainer then
            resultsContainer._wnPlansBrowseKeep = true
            -- Canonical persistent-host contract (parity with Collections/Gear/PvE/Items): on a MAIN tab
            -- switch the shell teardown detaches this (Hide + recycleBin) instead of running a wasteful
            -- pool-drain DFS over its cards. DrawBrowser re-adopts it on return. `_wnPlansBrowseKeep` still
            -- governs the within-Plans category-switch teardown + PrepareContainer protection.
            resultsContainer._wnKeepOnTabSwitch = true
            parent._wnPlansBrowsePersistent = resultsContainer
        end
    else
        if ns.UI_PageStack_AnchorBody then
            ns.UI_PageStack_AnchorBody(parent, resultsContainer, yOffset)
        else
            resultsContainer:ClearAllPoints()
            resultsContainer:SetPoint("TOPLEFT", padH, -yOffset)
            resultsContainer:SetPoint("TOPRIGHT", -padH, 0)
        end
        resultsContainer:SetHeight(1)
        resultsContainer:Show()
    end
    if resultsContainer then
        resultsContainer._plansBrowseTopInset = yOffset
    end
    if resultsContainer and SearchResultsRenderer and SearchResultsRenderer.PrepareContainer then
        SearchResultsRenderer:PrepareContainer(resultsContainer)
    end

    local searchId = "plans_" .. (category or "unknown"):lower()
    local initialSearchText = SearchStateManager:GetQuery(searchId)

    -- Initial draw of results
    local resultsYOffset = 0
    local actualResultsHeight = self:DrawBrowserResults(resultsContainer, resultsYOffset, width, category, initialSearchText or "")

    local measuredH = (resultsContainer and resultsContainer.GetHeight and resultsContainer:GetHeight()) or actualResultsHeight
    return yOffset + math.max(measuredH or 0, actualResultsHeight or 0, 1)
end

--- To-Do chrome search: one cached box per searchable category, placed in the fixedHeader directly
--- under the sub-tab bar (PAGE_STACK). Weekly Progress has no search. DrawPlansTab (create + cached
--- header) and RefreshPlansCategoryBodyOnly all route through here so the header never drifts.
local PLANS_HEADER_SEARCH_NONE = { daily_tasks = true }

local function ResolvePlansHeaderSearchId(category)
    if not category or PLANS_HEADER_SEARCH_NONE[category] then return nil end
    if category == "active" then return "plans_active" end
    return "plans_" .. category:lower()
end

local function CreatePlansHeaderSearchBox(headerParent, width, category, searchId)
    if searchId == "plans_active" then
        local placeholder = (ns.L and ns.L["SEARCH_PLANS"]) or "Search plans..."
        return CreateSearchBox(headerParent, width, placeholder, function(text)
            ns._plansActiveSearch = (text ~= "") and text or nil
            local E = ns.Constants and ns.Constants.EVENTS
            local function requestRefresh()
                WarbandNexus:SendMessage(E.UI_MAIN_REFRESH_REQUESTED, { tab = "plans", skipCooldown = true })
            end
            if ns.UI_ScheduleSearchRefresh then
                ns.UI_ScheduleSearchRefresh("plans_active", requestRefresh)
            else
                requestRefresh()
            end
        end, nil, ns._plansActiveSearch or "", searchId)
    end
    local placeholder = format((ns.L and ns.L["SEARCH_CATEGORY_FORMAT"]) or "Search %s...", category)
    return CreateSearchBox(headerParent, width, placeholder, function(text)
        -- Update search state via SearchStateManager (debounced at search box)
        SearchStateManager:SetSearchQuery(searchId, text)
        if (ns.PlansUI_GetCurrentCategory and ns.PlansUI_GetCurrentCategory()) ~= category then return end
        local mf = WarbandNexus.UI and WarbandNexus.UI.mainFrame
        local scrollChild = mf and mf.scrollChild
        local resultsContainer = scrollChild and scrollChild._wnPlansBrowsePersistent
        if not resultsContainer then return end
        SearchResultsRenderer:PrepareContainer(resultsContainer)
        -- Redraw only results in the persistent container
        local width2 = mf._plansContentWidth or ResolvePlansContentWidth(scrollChild, 400)
        WarbandNexus:DrawBrowserResults(resultsContainer, 0, width2, category, text)
    end, nil, SearchStateManager:GetQuery(searchId) or "", searchId)
end

---@param chrome table from ns.UI_BeginTabChromeLayout (yOffset = row under the sub-tab bar)
---@param category string|nil current Plans category; nil hides every header search box
---@return number yOffset after the search block (unchanged when the category has no search)
function Browse.PlaceHeaderSearch(chrome, category)
    if not chrome or not chrome.headerParent then return chrome and chrome.yOffset or 0 end
    local mf = chrome.mainFrame
    local hdrCache = mf and mf._plansFixedHeaderCache
    if not hdrCache then return chrome.yOffset or 0 end
    local boxes = hdrCache.searchBoxes
    if not boxes then
        boxes = {}
        hdrCache.searchBoxes = boxes
    end
    local searchId = ResolvePlansHeaderSearchId(category)
    for id, box in pairs(boxes) do
        if id ~= searchId then box:Hide() end
    end
    if not searchId then return chrome.yOffset or 0 end
    local box = boxes[searchId]
    if not box then
        local w = (chrome.metrics and chrome.metrics.contentWidth) or 400
        box = CreatePlansHeaderSearchBox(chrome.headerParent, w, category, searchId)
        boxes[searchId] = box
    end
    local ps = ns.UI_LAYOUT and ns.UI_LAYOUT.PAGE_STACK
    ns.UI_PageStack_Place(chrome, box, ps and ps.SEARCH_HEIGHT)
    box:Show()
    return chrome.yOffset
end

-- ACHIEVEMENTS BROWSE (To-Do ▸ Achievements) — Collections-parity virtual list + collapsible headers (AchievementBrowseVirtualList).

local function GetCompletedBorderColor()
    return (ns.UI_GetSemanticCompletedBorder and ns.UI_GetSemanticCompletedBorder())
        or { 0.30, 0.90, 0.30, 0.8 }
end

local function GetCollectedNameColor()
    return (ns.UI_GetSemanticGreenHex and ns.UI_GetSemanticGreenHex())
        or (ns.PLAN_UI_COLORS and ns.PLAN_UI_COLORS.completed) or HEX.green
end
local DEFAULT_ICON_PLANS_ACHIEVEMENT = "Interface\\Icons\\Achievement_General"

function WarbandNexus:DrawAchievementsTable(parent, results, yOffset, width, searchText)
    searchText = searchText or ""

    if #results == 0 then
        if parent.plansAchBrowseRoot then
            parent.plansAchBrowseRoot:Hide()
        end
        if parent._plansAchBrowseState then
            parent._plansAchBrowseState._achOuterScrollActive = false
        end
        local searchId = "plans_achievement"
        local height = SearchResultsRenderer:RenderEmptyState(self, parent, searchText, searchId)
        SearchStateManager:UpdateResults(searchId, 0)
        return height
    end

    if parent.plansAchBrowseRoot then
        parent.plansAchBrowseRoot:Show()
    end

    local treeSource = getCachedCategoryTree()
    if not treeSource then
        local allCategoryIDs = GetCategoryList() or {}
        local catData = {}
        local roots = {}
        for index = 1, #allCategoryIDs do
            local categoryID = allCategoryIDs[index]
            local categoryName, parentCategoryID = GetCategoryInfo(categoryID)
            catData[categoryID] = {
                id = categoryID,
                name = categoryName or ((ns.L and ns.L["UNKNOWN_CATEGORY"]) or "Unknown Category"),
                parentID = parentCategoryID,
                children = {},
                order = index,
            }
        end
        for ai = 1, #allCategoryIDs do
            local categoryID = allCategoryIDs[ai]
            local data = catData[categoryID]
            if data then
                if data.parentID and data.parentID > 0 then
                    if catData[data.parentID] then
                        table.insert(catData[data.parentID].children, categoryID)
                    end
                else
                    table.insert(roots, categoryID)
                end
            end
        end
        treeSource = { categoryData = catData, rootCategories = roots }
        if #allCategoryIDs >= PLANS_ACH_CATEGORY_CACHE_MIN_IDS then
            setCachedCategoryTree(treeSource)
        end
    end

    local categoryData = {}
    for catID, src in pairs(treeSource.categoryData) do
        categoryData[catID] = {
            id = src.id, name = src.name, parentID = src.parentID,
            children = src.children, order = src.order,
            achievements = {},
        }
    end
    local rootCategories = treeSource.rootCategories

    local profileAchBrowse = WarbandNexus.db and WarbandNexus.db.profile
    local showCompletedAchBrowse = ProfileBool(profileAchBrowse, "plansShowCompleted", false)
    local showPlannedAchBrowse = ProfileBool(profileAchBrowse, "plansShowPlanned", false)
    -- Plans To-Do browse: never mirror empty Blizzard journal slots — only categories with visible (filtered) rows.
    local hideEmptyAchCategories = true
    -- Full uncollected browse only: mix of planned / not — suffix helps. Any filter that restricts to "on To-Do" makes (Planned) redundant noise.
    local showAchievementPlannedSuffix = (not showCompletedAchBrowse) and (not showPlannedAchBrowse)

    for ri = 1, #results do
        local achievement = results[ri]
        local categoryID = achievement.categoryID
        if not categoryID and GetAchievementCategory then
            categoryID = GetAchievementCategory(achievement.id)
            achievement.categoryID = categoryID
        end
        if categoryID and not categoryData[categoryID] and GetCategoryInfo then
            local walked = categoryID
            for _ = 1, 12 do
                local _, parentID = GetCategoryInfo(walked)
                if not parentID or parentID <= 0 then break end
                if categoryData[parentID] then
                    categoryID = parentID
                    achievement.categoryID = categoryID
                    break
                end
                walked = parentID
            end
        end
        if categoryData[categoryID] then
            achievement.isPlanned = self:IsAchievementPlanned(achievement.id)
            table.insert(categoryData[categoryID].achievements, achievement)
        end
    end

    local expandedGroups = ns.UI_GetExpandedGroups()
    local achExpandAll = self.achievementsExpandAllActive
    local searchActive = searchText ~= ""

    local collapsedHeaders = {}
    setmetatable(collapsedHeaders, {
        __index = function(t, k)
            local r = rawget(t, k)
            if r ~= nil then return r end
            if achExpandAll or searchActive then return false end
            if expandedGroups[k] == true then return false end
            return true
        end,
        __newindex = function(t, k, v)
            rawset(t, k, v)
            expandedGroups[k] = (v == false)
        end,
    })

    local layout = GetLayout()
    local achRowScale = ns.UI_ACHIEVEMENT_BROWSE_ROW_HEIGHT_SCALE or 1.155
    local baseRowH = layout.rowHeight or layout.ROW_HEIGHT or 26
    local ROW_H = math.max(18, math.floor(baseRowH * achRowScale + 0.5))
    local innerPad = 8
    local listInnerW = math.max(40, width - innerPad * 2)

    local rootFrame = parent.plansAchBrowseRoot
    if not rootFrame then
        local rw, rh = math.max(listInnerW, 100), math.max(80, ROW_H * 14)
        rootFrame = ns.UI.Factory and ns.UI.Factory:CreateContainer(parent, rw, rh, false)
        if not rootFrame then
            rootFrame = CreateFrame("Frame", nil, parent)
            rootFrame:SetSize(rw, rh)
        end
        -- Persistent host (same contract as the To-Do List host and the browse grid): hidden in place
        -- within Plans, parked/re-adopted across main-tab switches. Rebuilding this tree per populate
        -- was the multi-second To-Do browse freeze.
        rootFrame._wnPlansBrowseKeep = true
        rootFrame._wnKeepOnTabSwitch = true
        parent.plansAchBrowseRoot = rootFrame
    end
    -- Re-adopt after a main-tab switch parked the host on the recycle bin (kept-host contract).
    if rootFrame:GetParent() ~= parent then
        rootFrame:SetParent(parent)
    end
    if not parent._plansAchBrowseState then
        parent._plansAchBrowseState = {}
    end
    local st = parent._plansAchBrowseState

    -- Do not tear down st.achievementListScrollFrame here: on outer-scroll path it is the main tab ScrollFrame.
    DetachOwnedPlansInnerScroll(st, rootFrame)
    if st.achievementListScrollFrame == st._plansAchInnerScroll then
        st.achievementListScrollFrame = nil
    end

    if not st.achievementListScrollChild or st.achievementListScrollChild:GetParent() ~= rootFrame then
        if st.achievementListScrollChild then
            st.achievementListScrollChild:SetParent(nil)
        end
        local scNew = ns.UI.Factory:CreateContainer(rootFrame, listInnerW, 1, false)
        scNew:SetWidth(listInnerW)
        st.achievementListScrollChild = scNew
    end

    local tabScrollChild = parent:GetParent()
    local mfAch = WarbandNexus.UI and WarbandNexus.UI.mainFrame
    local mainScrollAch = mfAch and mfAch.scroll
    if (not mainScrollAch) and tabScrollChild and tabScrollChild.GetParent then
        local p = tabScrollChild:GetParent()
        if p and p.GetObjectType and p:GetObjectType() == "ScrollFrame" then
            mainScrollAch = p
        end
    end

    rootFrame:ClearAllPoints()
    rootFrame:SetPoint("TOPLEFT", parent, "TOPLEFT", 0, -(yOffset or 0))
    rootFrame:SetPoint("TOPRIGHT", parent, "TOPRIGHT", 0, -(yOffset or 0))

    local scrollChild = st.achievementListScrollChild
    scrollChild:SetWidth(listInnerW)

    if mainScrollAch then
        DetachOwnedPlansInnerScroll(st, rootFrame)
        scrollChild:SetParent(rootFrame)
        scrollChild:ClearAllPoints()
        scrollChild:SetPoint("TOPLEFT", rootFrame, "TOPLEFT", 0, 0)
        st.achievementListScrollFrame = mainScrollAch
        st._achUseOuterScroll = true
        st._achOuterScrollFrame = mainScrollAch
        st._achOuterScrollChild = tabScrollChild
    else
        st._achUseOuterScroll = false
        st._achOuterScrollFrame = nil
        st._achOuterScrollChild = nil
        local sf = st._plansAchInnerScroll
        if not sf then
            sf = ns.UI.Factory:CreateScrollFrame(rootFrame, "UIPanelScrollFrameTemplate", true)
            st._plansAchInnerScroll = sf
        end
        sf:SetParent(rootFrame)
        sf:ClearAllPoints()
        sf:SetPoint("TOPLEFT", rootFrame, "TOPLEFT", 0, 0)
        sf:SetPoint("BOTTOMRIGHT", rootFrame, "BOTTOMRIGHT", 0, 0)
        sf:Show()
        scrollChild:SetParent(sf)
        sf:SetScrollChild(scrollChild)
        scrollChild:ClearAllPoints()
        scrollChild:SetPoint("TOPLEFT", sf, "TOPLEFT", 0, 0)
        st.achievementListScrollFrame = sf
    end

    local scrollFrame = st.achievementListScrollFrame

    -- Host height follows the list model — on the first paint and on every collapse/expand rebuild.
    local function applyAchBrowseContentHeight(totalH)
        local h = math.max(1, totalH or 1)
        rootFrame:SetHeight(h)
        if parent.SetHeight then
            parent:SetHeight(math.max(1, (yOffset or 0) + h + innerPad))
        end
        if ns.UI_EnsureMainScrollLayout then
            ns.UI_EnsureMainScrollLayout()
        end
    end

    local rowPool = parent._plansAchBrowseRowPool
    if not rowPool then
        rowPool = {}
        parent._plansAchBrowseRowPool = rowPool
    end

    local function releaseRowFrame(f)
        if not f then return end
        f:Hide()
        f:ClearAllPoints()
        rowPool[#rowPool + 1] = f
    end

    local Factory = ns.UI.Factory

    local function acquireRow(scChild, listW, item, selectedID, onSelect, redraw, cf)
        local ach = item.achievement
        if not ach then return nil end
        local rowParent = scChild
        if item._collSectionKey and st._achSectionBodies and st._achSectionBodies[item._collSectionKey] then
            rowParent = st._achSectionBodies[item._collSectionKey]
        end
        local indent = item.indent or 0
        local rowItem = item
        if item._collRelY then
            rowItem = {
                achievement = ach,
                rowIndex = item.rowIndex,
                yOffset = item._collRelY,
                height = item.height,
                rowPaintHeight = item.rowPaintHeight,
                indent = indent,
            }
        end

        local paintH = (rowItem.rowPaintHeight and rowItem.rowPaintHeight > 0) and rowItem.rowPaintHeight or ROW_H
        local row = table.remove(rowPool)
        if not row then
            row = Factory:CreateCollectionListRow(rowParent, paintH)
        else
            row:SetParent(rowParent)
        end
        row:ClearAllPoints()
        row:SetPoint("TOPLEFT", rowParent, "TOPLEFT", indent, -(rowItem.yOffset or 0))
        row:SetPoint("TOPRIGHT", rowParent, "TOPRIGHT", -4, -(rowItem.yOffset or 0))
        row:SetHeight(paintH)
        if row.SetClipsChildren then
            row:SetClipsChildren(true)
        end

        local title = FormatTextNumbers(ach.name or "")
        if ach.isPlanned and showAchievementPlannedSuffix then
            title = title .. " " .. HEX.gold .. "(" .. ((ns.L and ns.L["PLANNED"]) or "Planned") .. ")|r"
        end
        local pointsStr = (ach.points and ach.points > 0) and (" (" .. ach.points .. " pts)") or ""
        local nameColor = ach.isCollected and GetCollectedNameColor() or (ns.UI_GetBrightHex and ns.UI_GetBrightHex()) or (ns.UI_GetTextRoleHex and ns.UI_GetTextRoleHex("Bright")) or HEX.bright
        local labelText = nameColor .. title .. "|r" .. pointsStr
        local cui = ns.CollectionsUI
        local earnedDateRich, earnedEarnerRich
        if ach.isCollected and ach.id and cui and cui.FormatAchievementEarnedRowMetaSplit then
            earnedDateRich, earnedEarnerRich = cui.FormatAchievementEarnedRowMetaSplit(ach.id)
        end

        local function IsTracked(id)
            return WarbandNexus.IsAchievementTracked and WarbandNexus:IsAchievementTracked(id)
        end

        local applyAchRowPlanSlots
        applyAchRowPlanSlots = function()
            local L = ns.L
            local col = ach.isCollected == true
            local tracked = IsTracked(ach.id)
            local plannedNow = WarbandNexus.IsAchievementPlanned and WarbandNexus:IsAchievementPlanned(ach.id) or false
            local todoTip = plannedNow and ((L and L["TODO_SLOT_TOOLTIP_REMOVE"]) or "Click to remove from your To-Do list.")
                or (not col and ((L and L["TODO_SLOT_TOOLTIP_ADD"]) or "Click to add to your To-Do list.") or "")
            local trackTip = col and ((L and L["TRACK_SLOT_DISABLED_COMPLETED"]) or "Completed achievements cannot be tracked in objectives.")
                or (tracked and ((L and L["TRACK_SLOT_TOOLTIP_UNTRACK"]) or "Click to stop tracking in Blizzard objectives."))
                or ((L and L["TRACK_BLIZZARD_OBJECTIVES"]) or "Track in Blizzard objectives (max 10)")
            Factory:ApplyCollectionListRowContent(row, item.rowIndex or 1, ach.icon or DEFAULT_ICON_PLANS_ACHIEVEMENT, labelText, col, false, nil, earnedEarnerRich, nil, {
                onTodo = plannedNow,
                onTrack = tracked,
                achievementRow = true,
                achievementCollected = col,
                todoTooltip = todoTip,
                trackTooltip = trackTip,
                onTodoClick = (plannedNow or not col) and function()
                    if not WarbandNexus then return end
                    if WarbandNexus.IsAchievementPlanned and WarbandNexus:IsAchievementPlanned(ach.id) then
                        local plans = WarbandNexus.db and WarbandNexus.db.global and WarbandNexus.db.global.plans
                        if plans then
                            for pi = 1, #plans do
                                local p = plans[pi]
                                if p and p.id and p.type == PLAN_TYPES.ACHIEVEMENT and p.achievementID == ach.id then
                                    WarbandNexus:RemovePlan(p.id)
                                    break
                                end
                            end
                        end
                        ach.isPlanned = false
                        -- Only this row's To-Do badge changed. Re-windowing the whole list here
                        -- released and re-acquired every visible row — that was the add/remove flash.
                        applyAchRowPlanSlots()
                    elseif not col and WarbandNexus.AddPlan then
                        WarbandNexus:AddPlan({
                            type = PLAN_TYPES.ACHIEVEMENT,
                            achievementID = ach.id,
                            name = ach.name,
                            icon = ach.icon,
                            points = ach.points,
                            source = ach.source,
                        })
                        ach.isPlanned = true
                        applyAchRowPlanSlots()
                    end
                end or nil,
                onTrackClick = (not col) and function()
                    if WarbandNexus.ToggleAchievementTracking then
                        WarbandNexus:ToggleAchievementTracking(ach.id)
                    end
                    applyAchRowPlanSlots()
                end or nil,
            }, earnedDateRich)
            if row.label then
                if row.label.SetMouseClickEnabled then
                    row.label:SetMouseClickEnabled(false)
                end
                if not earnedDateRich and not earnedEarnerRich then
                    local labelPad = layout.SIDE_MARGIN or (ns.UI_LAYOUT and ns.UI_LAYOUT.SIDE_MARGIN) or 10
                    row.label:SetPoint("RIGHT", row, "RIGHT", -labelPad, 0)
                end
            end
        end
        applyAchRowPlanSlots()

        if row._wnPlansTrackBtn then
            row._wnPlansTrackBtn:Hide()
            row._wnPlansTrackBtn:SetScript("OnEnter", nil)
            row._wnPlansTrackBtn:SetScript("OnLeave", nil)
            row._wnPlansTrackBtn:SetScript("OnClick", nil)
        end
        if row._wnPlansAddBtn then
            row._wnPlansAddBtn:Hide()
        end
        if row._wnPlansAddedFs then
            row._wnPlansAddedFs:Hide()
        end

        row:SetScript("OnEnter", function(self)
            if ns.UI_SafeSetGameTooltipOwner(self, "ANCHOR_NONE") then
                GameTooltip:ClearAllPoints()
                GameTooltip:SetPoint("TOPLEFT", self, "TOPRIGHT", 6, 0)
                if GameTooltip.SetAchievementByID then
                    GameTooltip:SetAchievementByID(ach.id)
                elseif ach.name then
                    GameTooltip:SetText(ach.name, 1, 1, 1)
                end
                GameTooltip:Show()
            end
        end)
        row:SetScript("OnLeave", function()
            ns.UI_SafeHideGameTooltip()
        end)

        row:Show()
        return row
    end

    SearchStateManager:UpdateResults("plans_achievement", #results)

    ns._plansAchPopulateGen = (ns._plansAchPopulateGen or 0) + 1
    local popGen = ns._plansAchPopulateGen
    local catBodyGen = ns._plansCategoryBodyGen or 0
    st._achPopulateGen = popGen
    st._plansCategoryGen = catBodyGen
    local populateOpts = {
        state = st,
        scrollChild = scrollChild,
        listWidth = listInnerW,
        categoryData = categoryData,
        rootCategories = rootCategories,
        collapsedHeaders = collapsedHeaders,
        selectedAchievementID = nil,
        onSelectAchievement = nil,
        contentFrameForRefresh = parent,
        redrawFn = nil,
        acquireRow = acquireRow,
        releaseRowFrame = releaseRowFrame,
        scheduleVisibleSync = SchedulePlansVisibleSync,
        rowHeightScale = achRowScale,
        searchActive = searchActive,
        searchText = searchText,
        hideEmptyCategories = hideEmptyAchCategories,
        drawGen = popGen,
        plansCategoryGen = catBodyGen,
        chromeHostFrame = rootFrame,
        onContentHeight = applyAchBrowseContentHeight,
        -- Durable collapse store. `collapsedHeaders` is a per-draw view over `expandedGroups`; writing
        -- the durable value here (not via the metatable) is what makes a section survive a repopulate.
        persistCollapsed = function(key, collapsed)
            expandedGroups[key] = (not collapsed)
        end,
        onListReady = function()
            if searchActive and mainScrollAch and mainScrollAch.SetVerticalScroll then
                mainScrollAch:SetVerticalScroll(0)
            end
            if st._achListRefreshVisible then
                st._achListRefreshVisible()
            end
            if ns.UI_EnsureMainScrollLayout then
                ns.UI_EnsureMainScrollLayout()
            end
            -- Outer-scroll chrome sync intentionally not called here: this block never executed (it
            -- read a nil `mf`), and enabling it corrupted section positions on collapse/expand.
            -- Re-introduce deliberately, with its own testing, not as a side effect of a nil fix.
        end,
    }

    ns.UI_AchievementBrowse_Populate(populateOpts)
    if Factory.UpdateScrollBarVisibility and scrollFrame and not st._achUseOuterScroll then
        Factory:UpdateScrollBarVisibility(scrollFrame)
    end
    local totalHNow = st._achFlatListTotalHeight or 1
    applyAchBrowseContentHeight(totalHNow)
    -- See note above: outer-scroll chrome sync stays disabled until it is verified on its own.

    return (yOffset or 0) + totalHNow + innerPad
end

-- BROWSER RESULTS RENDERING (Separated for search refresh)

-- Phase 4.4: Performance limit for browse results rendering
local MAX_BROWSE_RESULTS = 100
-- Fetch cap for Plans browse (collected and uncollected): the queries walk the store with pairs(), so a low cap
-- (e.g. 50) returned an arbitrary subset and dropped planned rows; MAX_BROWSE_RESULTS trims after sorting.
local COLLECTED_BROWSE_FETCH_LIMIT = 99999

local PLANS_BROWSE_STORE_CATEGORIES = {
    mount = true, pet = true, toy = true, achievement = true, illusion = true, title = true,
}

--- One EnsureCollectionData request per browse category until scan completes (stops PopulateContent loops).
ns._plansBrowseCollectionEnsurePending = ns._plansBrowseCollectionEnsurePending or {}
ns._plansBrowseScanUIMilestone = ns._plansBrowseScanUIMilestone or {}

local function PlansBrowseCategoryStoreEmpty(category)
    if WarbandNexus and WarbandNexus.IsPlansBrowseCategoryStoreEmpty then
        return WarbandNexus:IsPlansBrowseCategoryStoreEmpty(category)
    end
    local db = WarbandNexus and WarbandNexus.db and WarbandNexus.db.global
    local store = db and db.collectionStore
    if not store then return true end
    local tbl = store[category]
    return not tbl or next(tbl) == nil
end

function ns.RequestPlansBrowseCollectionEnsure(category)
    if not category or not PLANS_BROWSE_STORE_CATEGORIES[category] then return end
    if ns.CollectionLoadingState and ns.CollectionLoadingState.isLoading then return end
    local cs = ns.PlansLoadingState and ns.PlansLoadingState[category]
    if cs and cs.isLoading then return end
    if not PlansBrowseCategoryStoreEmpty(category) then
        ns._plansBrowseCollectionEnsurePending[category] = nil
        return
    end
    if ns._plansBrowseCollectionEnsurePending[category] then return end
    ns._plansBrowseCollectionEnsurePending[category] = true
    if ns.ScheduleEnsureCollectionDataDeferred then
        ns.ScheduleEnsureCollectionDataDeferred()
    elseif WarbandNexus and WarbandNexus.EnsureCollectionData then
        WarbandNexus:EnsureCollectionData()
    end
end

local function DrawPlansBrowseLoadingCard(parent, yOffset, category, categoryState)
    local collLoading = ns.CollectionLoadingState and ns.CollectionLoadingState.isLoading
    local state = collLoading and ns.CollectionLoadingState or categoryState
    local loadingStateData = {
        isLoading = true,
        loadingProgress = (state and state.loadingProgress) or 0,
        currentStage = (state and state.currentStage) or ((ns.L and ns.L["REP_LOADING_PREPARING"]) or "Preparing..."),
    }
    local UI_CreateLoadingStateCard = ns.UI_CreateLoadingStateCard
    if not UI_CreateLoadingStateCard then
        return yOffset + 120
    end
    local categoryNameMap = {
        mount = (ns.L and ns.L["CATEGORY_MOUNTS"]) or "Mounts",
        pet = (ns.L and ns.L["CATEGORY_PETS"]) or "Pets",
        toy = (ns.L and ns.L["CATEGORY_TOYS"]) or "Toys",
        achievement = (ns.L and ns.L["CATEGORY_ACHIEVEMENTS"]) or "Achievements",
        illusion = (ns.L and ns.L["CATEGORY_ILLUSIONS"]) or "Illusions",
        title = (ns.L and ns.L["CATEGORY_TITLES"]) or "Titles",
    }
    local displayName = categoryNameMap[category] or (category and (category:gsub("^%l", string.upper) .. "s")) or "Items"
    return UI_CreateLoadingStateCard(
        parent,
        yOffset,
        loadingStateData,
        format((ns.L and ns.L["SCANNING_FORMAT"]) or "Scanning %s", displayName)
    )
end

local function DrawPlansBrowseEmptyCard(parent, yOffset, width, category, searchText, showPlanned, showCompleted)
    local st = searchText or ""
    if st ~= "" and SearchResultsRenderer and SearchResultsRenderer.RenderEmptyState then
        local searchId = "plans_" .. (category or "unknown"):lower()
        return SearchResultsRenderer:RenderEmptyState(WarbandNexus, parent, st, searchId)
    end
    local L = ns.L
    local labelCat = category or "item"
    local titleStr
    local descStr
    if showCompleted and showPlanned then
        titleStr = (L and L["PLANS_BROWSE_EMPTY_PLANNED_ALL_TITLE"]) or "Nothing to show"
        descStr = (L and L["PLANS_BROWSE_EMPTY_PLANNED_ALL_DESC"])
            or "No planned items in this category match these filters. Add entries to your To-Do or adjust Show Planned / Show Completed."
    elseif showCompleted and not showPlanned then
        titleStr = (L and L["PLANS_BROWSE_EMPTY_COMPLETED_PLANNED_TITLE"]) or "No completed To-Do items"
        descStr = (L and L["PLANS_BROWSE_EMPTY_COMPLETED_PLANNED_DESC"])
            or "Nothing on your To-Do List in this category is collected or completed yet. Turn off Show Completed to see entries still in progress."
    elseif showPlanned and not showCompleted then
        titleStr = (L and L["PLANS_BROWSE_EMPTY_IN_PROGRESS_TITLE"]) or "No in-progress To-Do items"
        descStr = (L and L["PLANS_BROWSE_EMPTY_IN_PROGRESS_DESC"])
            or "Nothing on your To-Do List in this category is still uncollected. Turn on Show Completed to see finished ones, or add goals from this tab."
    else
        titleStr = (L and L["ALL_COLLECTED_CATEGORY"] and format(L["ALL_COLLECTED_CATEGORY"], labelCat))
            or ("All " .. labelCat .. "s collected!")
        descStr = (L and L["COLLECTED_EVERYTHING"]) or "You've collected everything in this category!"
    end
    local tabKey = "plans_" .. (category or "mount")
    if ns.UI_ShowTabEmptyStateCard then
        return ns.UI_ShowTabEmptyStateCard(parent, tabKey, yOffset, {
            -- parent is the browse results container, already inset by PAGE_STACK.SIDE: fill it.
            fillParent = true,
            cacheKey = "plans_browse_" .. (category or "browse"),
            titleText = titleStr,
            descText = descStr,
        })
    end
    return yOffset + 200
end

-- VIRTUAL 2-COLUMN GRID (Mounts / Pets / Toys / Illusions / Titles) ----------------------------------
-- Only the cards inside the outer-scroll viewport are ever materialized. Cards live permanently in the
-- persistent results container (`_wnPlansBrowsePersistent`) and are rebound (not reparented/recreated)
-- as the window scrolls or the category changes — this is what makes sub-tab switching instant.

--- Cross-category pool of unified browse cards. Grows only to the visible+overscan count (~1-2 dozen),
--- never to the full result set, because the grid recycles by visible order.
ns._wnBrowseRowPool = ns._wnBrowseRowPool or {}
--- Single active grid descriptor (only one browse category is on screen at a time).
ns._wnBrowseGridState = ns._wnBrowseGridState or {}

local BROWSE_GRID_OVERSCAN_ROWS = 2

--- Anchor the single browse action button (Add XOR Planned) at the card's right edge. Module-level so a
--- reused Add button's onClick can re-anchor the Planned button without capturing per-render closures.
local function AnchorBrowseAction(row, control)
    if not row or not control or not row.headerFrame then return end
    local edge = row._browseActionEdge or 6
    local sz = row._browseActionSize or 24
    control:ClearAllPoints()
    if ns.UI_PlansAnchorHeaderAction then
        ns.UI_PlansAnchorHeaderAction(control, row.headerFrame, edge, sz, 0, row.iconFrame)
    else
        control:SetPoint("RIGHT", row.headerFrame, "RIGHT", -edge, 0)
    end
    -- Per-card tables filled in place: this runs on every card rebind (2026-10-22).
    local controls = row._todoActionControls or {}
    local offsets = row._todoActionOffsets or {}
    wipe(controls)
    wipe(offsets)
    controls[1] = control
    offsets[1] = edge
    row._todoActionControls = controls
    row._todoActionOffsets = offsets
    if ns.UI_PlansSyncTitleRightInset then
        ns.UI_PlansSyncTitleRightInset(row, edge + sz + (row._browseActionGap or 4))
    end
end

---- Plan field that carries the browse item's identity, per category. Mirrors the AddPlan payload built
--- in RenderPlansBrowseUnifiedRow — keep the two in sync or Planned toggles stop finding their plan.
local BROWSE_PLAN_ID_FIELDS = {
    mount = { "mountID" },
    pet = { "speciesID" },
    toy = { "itemID" },
    -- Browse writes illusionID; plans created from Collections can key on sourceID instead.
    illusion = { "illusionID", "sourceID" },
    title = { "titleID" },
    achievement = { "achievementID" },
}

--- Live planned lookup (O(1) plan cache) per browse category. `item.isPlanned` is only computed when
--- the result set is built, so any rebind after an add/remove would otherwise paint a stale badge.
local function IsBrowseItemPlanned(category, itemID)
    if itemID == nil then return false end
    local WN = WarbandNexus
    if category == "mount" then
        return WN.IsMountPlanned and WN:IsMountPlanned(itemID) or false
    elseif category == "pet" then
        return WN.IsPetPlanned and WN:IsPetPlanned(itemID) or false
    elseif category == "toy" then
        return WN.IsItemPlanned and WN:IsItemPlanned(PLAN_TYPES.TOY, itemID) or false
    elseif category == "illusion" then
        return WN.IsIllusionPlanned and WN:IsIllusionPlanned(itemID) or false
    elseif category == "title" then
        return WN.IsTitlePlanned and WN:IsTitlePlanned(itemID) or false
    elseif category == "achievement" then
        return WN.IsAchievementPlanned and WN:IsAchievementPlanned(itemID) or false
    end
    return false
end

--- Remove the plan this browse card created. Returns true when a plan was actually removed.
local function RemoveBrowseItemPlan(category, itemID)
    local fields = BROWSE_PLAN_ID_FIELDS[category]
    if not fields or itemID == nil then return false end
    local plans = WarbandNexus.db and WarbandNexus.db.global and WarbandNexus.db.global.plans
    if not plans then return false end
    for i = 1, #plans do
        local p = plans[i]
        if p and p.id and p.type == category then
            for f = 1, #fields do
                if p[fields[f]] == itemID then
                    return WarbandNexus:RemovePlan(p.id) and true or false
                end
            end
        end
    end
    return false
end

--- Repaint one browse card in place after its planned state flipped. Buttons, border and the title's
--- right inset all depend on `isPlanned`, so a button swap alone would leave the header inset stale.
--- Everything the renderer needs lives on `row._browseCtx`, refreshed on every rebind.
local function RerenderBrowseCard(addon, row)
    local ctx = row and row._browseCtx
    if not ctx or not ctx.item then return end
    -- The plan change message usually repainted this card already.
    if row._browsePaintedPlanned == IsBrowseItemPlanned(ctx.category, ctx.item.id) then return end
    addon:RenderPlansBrowseUnifiedRow(ctx.host, row, ctx.item, ctx.category, ctx.gridIndex,
        ctx.cardWidth, ctx.todoHeaderH, ctx.PCM, ctx.browseExpanded, ctx.browserTryTypes)
end

--- A plan was added or removed: repaint only the cards whose planned state flipped. Every other card
--- stays untouched, so its text cannot move.
function ns.UI_RefreshBrowsePlannedCards()
    local pool = ns._wnBrowseRowPool
    for k = 1, #pool do
        local card = pool[k]
        if card and card._wnBrowseIndex then RerenderBrowseCard(WarbandNexus, card) end
    end
end

-- Pixels from the outer scroll content top down to `listFrame` top, walking the TOP→TOP anchor chain.
--- Works before layout settles (uses anchor offsets, not GetTop). Mirrors AchievementBrowseVirtualList.
local function ListTopOffsetDownFromScrollContent(listFrame, scrollContent)
    if not listFrame or not scrollContent then return nil end
    local sum = 0
    local f = listFrame
    for _ = 1, 24 do
        if f == scrollContent then return sum end
        local p = f:GetParent()
        if not p then return nil end
        local delta = nil
        local n = f.GetNumPoints and f:GetNumPoints() or 0
        for i = 1, n do
            local pt, rel, rp, _, yo = f:GetPoint(i)
            if rel == p and rp and (rp == "TOPLEFT" or rp == "TOP") and pt and (pt == "TOPLEFT" or pt == "TOPRIGHT") then
                delta = -(yo or 0)
                break
            end
        end
        if delta == nil then return nil end
        sum = sum + delta
        f = p
    end
    return nil
end
-- Shared with the active To-Do List virtualizer (PlansUI.lua).
ns.UI_ListTopOffsetDownFromScrollContent = ListTopOffsetDownFromScrollContent

--- Rebind only the cards whose grid rows intersect the viewport; hide the surplus. Cheap enough to run
--- per scroll delta because the visible window is small and cards are reused (idempotent header rebind).
function ns.UI_UpdateBrowseGridVisibleRange(force)
    local st = ns._wnBrowseGridState
    if not st or not st.active then return end
    local host = st.host
    if not host or not host.IsShown or not host:IsShown() then return end
    local mf = WarbandNexus.UI and WarbandNexus.UI.mainFrame
    if not mf or not mf:IsShown() or mf.currentTab ~= "plans" then return end
    if ns.PlansUI_GetCurrentCategory and ns.PlansUI_GetCurrentCategory() ~= st.category then return end
    local scrollFrame = mf.scroll
    local scrollContent = mf.scrollChild
    if not scrollFrame or not scrollContent then return end
    local stride = st.stride
    if not stride or stride <= 0 then return end

    local scrollTop = scrollFrame:GetVerticalScroll() or 0
    local viewH = scrollFrame:GetHeight() or 0
    local listTop = ListTopOffsetDownFromScrollContent(host, scrollContent)
    if listTop == nil then listTop = st.listTopFallback or 0 end
    st.listTopFallback = listTop

    -- Row coordinates local to the grid area (below the optional truncation banner at st.top).
    local localTop = scrollTop - listTop - (st.top or 0)
    local localBottom = localTop + viewH
    local totalRows = st.totalRows or 0
    local firstRow = math.floor(localTop / stride) - BROWSE_GRID_OVERSCAN_ROWS
    if firstRow < 0 then firstRow = 0 end
    local lastRow = math.floor(localBottom / stride) + BROWSE_GRID_OVERSCAN_ROWS
    if lastRow > totalRows - 1 then lastRow = totalRows - 1 end

    if not force and st._firstRow == firstRow and st._lastRow == lastRow then return end
    st._firstRow, st._lastRow = firstRow, lastRow

    local pool = ns._wnBrowseRowPool
    local results = st.results
    local count = st.count or 0
    local cols = st.cols or 2
    local cardWidth = st.cardWidth
    local colStride = st.colStride
    local topInset = st.top or 0
    local addon = WarbandNexus

    -- Cards are keyed by result index (2026-10-22): filling the pool by visible slot re-rendered every
    -- visible card whenever the first visible row changed. A card still bound to the same item at an
    -- index inside the window keeps its binding; only entering indices are bound, from the cards that
    -- left. A forced pass (new results, layout settle) rebinds every visible card, each at its own index:
    -- handing them out in pool order swapped cards after a scroll and the texts visibly jumped (2026-12-28).
    local firstIdx = firstRow * cols + 1
    local lastIdx = (lastRow + 1) * cols
    if lastIdx > count then lastIdx = count end
    local byIndex = st._wnCardByIndex
    local free = st._wnFreeCards
    if not byIndex then
        byIndex, free = {}, {}
        st._wnCardByIndex, st._wnFreeCards = byIndex, free
    end
    wipe(byIndex)
    wipe(free)
    for k = 1, #pool do
        local card = pool[k]
        local bi = card and card._wnBrowseIndex
        if card and (not bi or bi < firstIdx or bi > lastIdx or byIndex[bi]
            or (not force and card._wnBrowseItem ~= results[bi]) or card._wnBrowseHost ~= host) then
            card._wnBrowseIndex = nil
            free[#free + 1] = card
        elseif card then
            byIndex[bi] = card
        end
    end

    local used = 0
    local nextFree = 1
    for i = firstIdx, lastIdx do
        local item = results[i]
        if item then
            item.category = st.category
            used = used + 1
            local card = byIndex[i]
            if card and not force then
                if not card:IsShown() then card:Show() end
            else
                if not card then
                    card = free[nextFree]
                    if card then
                        free[nextFree] = false
                        nextFree = nextFree + 1
                    end
                end
                local isNew = (card == nil)
                card = addon:RenderPlansBrowseUnifiedRow(host, card, item, st.category, i, cardWidth,
                    st.todoHeaderH, st.PCM, st.browseExpanded, st.browserTryTypes)
                if card then
                    if isNew then pool[#pool + 1] = card end
                    card._wnBrowseIndex = i
                    card._wnBrowseItem = item
                    card._wnBrowseHost = host
                    local r = math.floor((i - 1) / cols)
                    local c = (i - 1) - r * cols
                    card:ClearAllPoints()
                    card:SetPoint("TOPLEFT", host, "TOPLEFT", c * colStride, -(topInset + r * stride))
                    card:SetWidth(cardWidth)
                    card:Show()
                end
            end
        end
    end
    st._usedCount = used
    for k = nextFree, #free do
        local card = free[k]
        if card and card.IsShown and card:IsShown() then card:Hide() end
    end
end

--- Hook the outer main-tab scroll once; it dispatches to the active grid. Gated by st.active so it is a
--- no-op on non-grid categories / other tabs.
local function EnsureBrowseGridScrollHook()
    local mf = WarbandNexus.UI and WarbandNexus.UI.mainFrame
    if not mf or not mf.scroll or not mf.scroll.HookScript then return end
    if ns._wnBrowseGridScrollHooked then return end
    ns._wnBrowseGridScrollHooked = true
    mf.scroll:HookScript("OnVerticalScroll", function()
        local st = ns._wnBrowseGridState
        if st and st.active then
            ns.UI_UpdateBrowseGridVisibleRange(false)
        end
    end)
end

-- PRE-WARM ------------------------------------------------------------------------------------------
-- The freeze is the CLIENT first-render (~130ms/card) of the backdrop-heavy cards, paid the first time
-- each frame is Shown. The virtual grid already caps that to the ~visible set, but the very first browse
-- open of a session still pays it (~2s one-time hitch). Pre-warm pays it during idle instead: it Shows a
-- pool of cards OFF UIParent bounds (invisible — no flicker) a few per frame, so the client renders them
-- ahead of time. Once rendered, reusing them is provably freeze-free. Runs at most once per session.
local PREWARM_TARGET = 20
local PREWARM_PER_FRAME = 2

--- Schedule pre-warm shortly after the Plans tab is populated (once). Safe to call from any category:
--- if the user is already in a browse category the real draw warms the cards and this no-ops.
function ns.UI_SchedulePrewarmBrowseGrid()
    if ns._wnBrowsePrewarmDone or ns._wnBrowsePrewarmScheduled then return end
    ns._wnBrowsePrewarmScheduled = true
    C_Timer.After(0.6, function()
        if ns.UI_PrewarmBrowseGrid then ns.UI_PrewarmBrowseGrid() end
    end)
end

function ns.UI_PrewarmBrowseGrid()
    if ns._wnBrowsePrewarmDone then return end
    -- Never fight a live browse grid; the real draw is already warming the visible cards.
    if ns._wnBrowseGridState and ns._wnBrowseGridState.active then
        ns._wnBrowsePrewarmDone = true
        return
    end
    local mf = WarbandNexus.UI and WarbandNexus.UI.mainFrame
    if not mf or not mf.scrollChild then
        ns._wnBrowsePrewarmScheduled = false  -- retry on the next Plans open
        return
    end
    local parent = mf.scrollChild
    local pool = ns._wnBrowseRowPool
    if #pool >= PREWARM_TARGET then
        ns._wnBrowsePrewarmDone = true
        return
    end
    ns._wnBrowsePrewarmDone = true

    local host = parent._wnPlansBrowsePersistent
    if not host then
        host = CreateResultsContainer(parent, ns.UI_LAYOUT.PAGE_STACK.BODY_TOP, PlansContentPadH())
        if not host then return end
        host._wnPlansBrowseKeep = true
        host._wnKeepOnTabSwitch = true  -- canonical persistent-host contract (see DrawBrowser)
        parent._wnPlansBrowsePersistent = host
    end

    -- Park the host far off UIParent (still shown, so children render) while we warm the cards.
    host:ClearAllPoints()
    host:SetParent(UIParent)
    host:SetPoint("TOPLEFT", UIParent, "TOPLEFT", -6000, 0)
    host:SetSize(420, PREWARM_TARGET * 100)
    host:Show()

    local PCM = ns.UI_PLANS_CARD_METRICS
    local collapsedH = (ns.UI_PlansTodoFixedCollapsedHeight and ns.UI_PlansTodoFixedCollapsedHeight(true)) or 78

    local function parkHostBackHidden()
        for i = 1, #pool do
            local c = pool[i]
            if c then c:Hide() end
        end
        host:Hide()
        host:SetParent(parent)
        -- Same body anchor DrawBrowser uses (search lives in the fixedHeader, results start at BODY_TOP).
        ns.UI_PageStack_AnchorBody(parent, host, ns.UI_LAYOUT.PAGE_STACK.BODY_TOP)
        host:SetHeight(1)
    end

    local function chunk()
        -- If the user navigated into a live browse grid, DrawBrowser now owns the host — leave it alone.
        if ns._wnBrowseGridState and ns._wnBrowseGridState.active then return end
        for _ = 1, PREWARM_PER_FRAME do
            if #pool >= PREWARM_TARGET then break end
            local rowData = {
                todoUnifiedHeader = true, summaryInHeader = true, canExpand = false,
                icon = ns.UI_GetIconFile and ns.UI_GetIconFile("question"), iconIsAtlas = false,
                iconSize = (PCM and PCM.todoUnifiedIconSize) or 40,
                title = " ", summaryLines = {}, collapsedHeight = collapsedH,
                criteriaData = {}, criteriaShowHeader = false, titleRightInset = 90,
            }
            local row = CreateExpandableRow(host, 200, collapsedH, rowData, false, function() end)
            if not row then break end
            row._wnPlansBrowseKeep = true
            row:ClearAllPoints()
            row:SetPoint("TOPLEFT", host, "TOPLEFT", 0, -(#pool * (collapsedH + 8)))
            row:Show()  -- forces the client first-render now (host is shown, just off-screen)
            pool[#pool + 1] = row
        end
        if #pool < PREWARM_TARGET then
            C_Timer.After(0, chunk)
        else
            -- One more frame so the final batch actually renders, then tuck the host away hidden.
            C_Timer.After(0, function()
                if ns._wnBrowseGridState and ns._wnBrowseGridState.active then return end
                parkHostBackHidden()
            end)
        end
    end
    C_Timer.After(0, chunk)
end

-- Browse card callbacks are module-level (2026-10-22): the renderer runs on every scroll rebind, so it
-- must not build closures per card. Each reads the card's current binding (`row._browseCtx` / data).

--- Browse cards are canExpand=false (uniform height), so resize / toggle never fire; kept as a harmless
--- no-op hook so shared header code has a valid callback.
local function BrowseCardNoop() end

local function BrowseCardOnExpandPopulate(data)
    local item = data._wnBrowseItem
    local all = item and ns.UI_BuildBrowseSourceCriteriaItems
        and ns.UI_BuildBrowseSourceCriteriaItems(item, data._wnBrowseCategory, item._wnBrowseSources) or {}
    if #all > 1 then
        local rest = {}
        for si = 2, #all do
            rest[#rest + 1] = all[si]
        end
        data.criteriaData = rest
    else
        data.criteriaData = all
    end
    data.criteriaShowHeader = false
    data.summaryInHeader = true
end

--- Header click: right-click opens the try-count popup (try-tracked types), left-click on a title with a
--- source achievement opens that achievement in the journal.
local function BrowseHeaderOnMouseDown(frame, button)
    local row = frame._wnBrowseCard
    local ctx = row and row._browseCtx
    local item = ctx and ctx.item
    if not item then return end
    local cat = ctx.category
    if ctx.tryPopup and button == "RightButton" then
        if WarbandNexus.ShouldShowTryCountInUI and WarbandNexus:ShouldShowTryCountInUI(cat, item.id) and ns.UI_ShowTryCountPopup then
            ns.UI_ShowTryCountPopup(cat, item.id, item.name)
        end
        return
    end
    if ctx.titleAchLink and button == "LeftButton" then
        if ns.UI_OpenAchievementInJournal then
            ns.UI_OpenAchievementInJournal(item.sourceAchievement)
        end
    end
end

local function BrowsePlannedBtnOnEnter(bf)
    local removeTip = (ns.L and ns.L["TODO_SLOT_TOOLTIP_REMOVE"]) or "Click to remove from your To-Do list."
    if ns.UI_SafeSetGameTooltipOwner(bf, "ANCHOR_LEFT") then
        local tr, tg, tb = 1, 1, 1
        if ns.UI_GetTooltipTitleColor then tr, tg, tb = ns.UI_GetTooltipTitleColor() end
        GameTooltip:SetText(removeTip, tr, tg, tb)
        GameTooltip:Show()
    end
end

local function BrowsePlannedBtnOnLeave() ns.UI_SafeHideGameTooltip() end

--- Planned toggle of a browse card, created once per card.
local function EnsureBrowsePlannedBtn(addon, row, PCF, size)
    local btn = row._browsePlannedBtn
    if not btn and PCF and PCF.CreateAddButton then
        btn = PCF.CreateAddButton(row.headerFrame, {
            buttonType = "card", iconOnly = true, plannedState = true,
            width = size, height = size,
            -- Planned is a toggle, not a badge: clicking it removes the plan this card created.
            onClick = function()
                local ctx = row._browseCtx
                if not ctx or not ctx.item then return end
                local it, cat = ctx.item, ctx.category
                if not RemoveBrowseItemPlan(cat, it.id) then return end
                RerenderBrowseCard(addon, row)
            end,
        })
        if btn then
            btn:SetScript("OnEnter", BrowsePlannedBtnOnEnter)
            btn:SetScript("OnLeave", BrowsePlannedBtnOnLeave)
        end
        row._browsePlannedBtn = btn
    end
    return btn
end

--- Single browse card: To-Do unified expandable row (Mounts / Pets / Toys / Illusions / Titles).
--- Acquires/rebinds `card` (create if nil) into `host` and returns it; positioning is done by the grid.
function WarbandNexus:RenderPlansBrowseUnifiedRow(host, card, item, category, gridIndex, cardWidth, todoHeaderH, PCM, browseExpanded, browserTryTypes)
    if not item or not host then return card end
    local PCF = ns.UI_PlanCardFactory
    -- Planned state is live on every rebind: scroll, a plan added from another surface, or the card's
    -- own Add/Planned toggle all land here, and each must paint the current truth.
    item.isPlanned = IsBrowseItemPlanned(category, item.id)
    local isCompletedCard = (item.isCollected == true)
    if isCompletedCard and item.isPlanned and item.id then
        ClearPlanReminderForBrowseItem(self, category, item.id)
    end

    -- Per-item derived data (source resolution, parsed sources, summary lines) is item-intrinsic and
    -- expensive; memoize it on the item so scroll rebinds don't recompute it each time a card re-enters
    -- the viewport (that per-rebind string work was the scroll hitch). Planned/try state stays live below.
    -- Lines built before the achievement / map lists were loaded carry no links: rebuild once they are.
    local linkState = ns.UI_SourceLinkState and ns.UI_SourceLinkState() or 0
    if not item._wnBrowseDerived or item._wnBrowseLinkState ~= linkState then
        local sourceMissing = not item.source
        if not sourceMissing and item.source then
            if issecretvalue and issecretvalue(item.source) then
                sourceMissing = true
            elseif item.source == "" then
                sourceMissing = true
            end
        end
        if sourceMissing and item.id then
            if category == "mount" and C_MountJournal and C_MountJournal.GetMountInfoExtraByID then
                local ok, _, _, src = pcall(C_MountJournal.GetMountInfoExtraByID, item.id)
                if ok and src and type(src) == "string" and not (issecretvalue and issecretvalue(src)) and src ~= "" then
                    item.source = src
                end
            elseif category == "pet" and C_PetJournal and C_PetJournal.GetPetInfoBySpeciesID then
                local ok, _, _, _, _, src = pcall(C_PetJournal.GetPetInfoBySpeciesID, item.id)
                if ok and src and type(src) == "string" and not (issecretvalue and issecretvalue(src)) and src ~= "" then
                    item.source = src
                end
            end
        end
        item._wnBrowseSources = self:ParseMultipleSources(item.source)
        item._wnBrowseSummaryLines = ns.UI_BuildBrowseTodoSummaryLines
            and ns.UI_BuildBrowseTodoSummaryLines(item, category, item._wnBrowseSources, { maxLines = 2 }) or {}
        item._wnBrowseDerived = true
        item._wnBrowseLinkState = ns.UI_SourceLinkState and ns.UI_SourceLinkState() or 0
    end
    local summaryLines = item._wnBrowseSummaryLines

    local expandKey = (category or "x") .. ":" .. tostring(item.id or gridIndex)
    local isExpanded = false
    browseExpanded[expandKey] = false

    local trySuffix = ""
    if browserTryTypes[category] and item.id and self.ShouldShowTryCountInUI
        and self:ShouldShowTryCountInUI(category, item.id) and self.GetTryCount then
        local count = self:GetTryCount(category, item.id) or 0
        local triesLabel = (ns.L and ns.L["TRIES"]) or "Tries"
        trySuffix = ns.UI_FormatPlanTryCountSuffix and ns.UI_FormatPlanTryCountSuffix(count)
            or ((ns.UI_GetSemanticInfoHex and ns.UI_GetSemanticInfoHex() or HEX.info) .. triesLabel .. ":|r "
                .. ((ns.UI_GetBrightHex and ns.UI_GetBrightHex()) or HEX.bright) .. tostring(count) .. "|r")
    end

    local canExpand = false

    local typeAtlas = PCF and PCF.TYPE_ICONS and PCF.TYPE_ICONS[category]

    local displayName = FormatTextNumbers(item.name or ((ns.L and ns.L["UNKNOWN"]) or "Unknown"))
    local iconTexture = item.iconAtlas or item.icon or (ns.UI_GetIconFile and ns.UI_GetIconFile("question"))
    local iconIsAtlas = (item.iconAtlas ~= nil)
    local ACTION_SIZE = (ns.UI_PlansHeaderActionSize and ns.UI_PlansHeaderActionSize()) or ((PCM and PCM.todoTypeBadgeSize) or 24)
    local ACTION_GAP = 4
    local ACTION_EDGE = (ns.UI_IsClassicMode and ns.UI_IsClassicMode()
        and (PCM and PCM.classicTodoActionRightInset) or 10) or 6
    local titleRightInset = ACTION_EDGE + ACTION_SIZE + ACTION_GAP
    if not item.isPlanned and not isCompletedCard then
        titleRightInset = titleRightInset + ACTION_SIZE + ACTION_GAP
    end
    if trySuffix ~= "" then
        titleRightInset = titleRightInset + ((PCM and PCM.todoMetaRightReserve) or 76)
    end

    local collapsedH = ns.UI_PlansTodoFixedCollapsedHeight and ns.UI_PlansTodoFixedCollapsedHeight(true)
        or todoHeaderH
    -- Row data is owned by the card and refilled per rebind (no per-card tables / closures per paint).
    local rowData = card and card._wnBrowseRowData or {}
    local criteria = rowData._wnCriteria or {}
    wipe(criteria)
    rowData._wnCriteria = criteria
    rowData.todoUnifiedHeader = true
    rowData.summaryInHeader = true
    rowData.canExpand = canExpand
    rowData.icon = iconTexture
    rowData.iconIsAtlas = iconIsAtlas
    rowData.iconSize = (PCM and PCM.todoUnifiedIconSize) or 40
    rowData.typeAtlas = typeAtlas
    rowData.title = displayName
    rowData.summaryLines = summaryLines
    rowData.metaRightText = (trySuffix ~= "") and trySuffix or nil
    rowData.collapsedHeight = collapsedH
    rowData.criteriaData = criteria
    rowData.criteriaShowHeader = false
    rowData.titleRightInset = titleRightInset
    rowData.onSectionResize = BrowseCardNoop
    rowData.onExpandPopulate = BrowseCardOnExpandPopulate
    rowData._wnBrowseItem = item
    rowData._wnBrowseCategory = category

    -- POOLING: reuse a persistent card frame (cross-category). Reused cards keep their backdrop/border/icon
    -- shell (the expensive-to-render frames) and only rebind header content — no CreateFrame, no SetParent.
    local row = card
    if row then
        if row:GetParent() ~= host then
            row:SetParent(host)
        end
        ns.UI_RebindTodoBrowseRow(row, cardWidth, rowData)
    else
        row = CreateExpandableRow(host, cardWidth, collapsedH, rowData, isExpanded, BrowseCardNoop)
        if not row then return nil end
    end
    row._wnBrowseRowData = rowData
    row:SetWidth(cardWidth)
    row._wnPlansBrowseKeep = true  -- PrepareContainer hides these in place instead of reparenting them
    row._browseExpandKey = expandKey
    row._browsePaintedPlanned = item.isPlanned
    row._browseActionEdge = ACTION_EDGE
    row._browseActionSize = ACTION_SIZE
    row._browseActionGap = ACTION_GAP

    -- Border reflects collected/planned state. ApplyVisuals is idempotent (reuses border textures via its
    -- `if not frame.BorderTop` guard) so calling it per rebind never leaks.
    if not (row._wnBlizzardChrome or row._wnClassicCard)
        and ApplyVisuals
        and not (ns.UI_IsClassicMode and ns.UI_IsClassicMode()) then
        local borderColor
        if item.isCollected or item.isPlanned then
            borderColor = GetCompletedBorderColor()
        else
            borderColor = row._wnBrowseAccentBorder or {}
            borderColor[1], borderColor[2], borderColor[3], borderColor[4] = COLORS.accent[1], COLORS.accent[2], COLORS.accent[3], 0.6
            row._wnBrowseAccentBorder = borderColor
        end
        ApplyVisuals(row, COLORS.bgCard, borderColor)
    end

    -- Action button: exactly one of Add / Planned (or none for collected). Both button frames are cached on
    -- the row and the right one is shown; the Add button reads row._browseCtx so a reused button always acts
    -- on the current item. Reset both + any stale header script from the previous item first.
    if row._todoActionControls then wipe(row._todoActionControls) end
    if row._todoActionOffsets then wipe(row._todoActionOffsets) end
    if row._browseAddBtn then row._browseAddBtn:Hide() end
    if row._browsePlannedBtn then row._browsePlannedBtn:Hide() end
    -- Cached action buttons and the header click handler read this, so it must carry everything a
    -- re-render needs. One table per card, refilled on every rebind.
    local ctx = row._browseCtx or {}
    ctx.item, ctx.category, ctx.host, ctx.gridIndex = item, category, host, gridIndex
    ctx.cardWidth, ctx.todoHeaderH, ctx.PCM = cardWidth, todoHeaderH, PCM
    ctx.browseExpanded, ctx.browserTryTypes = browseExpanded, browserTryTypes
    ctx.titleAchLink = (category == "title" and item.sourceAchievement) and true or false
    ctx.tryPopup = (browserTryTypes[category] and item.id and self.ShouldShowTryCountInUI
        and self:ShouldShowTryCountInUI(category, item.id)) and true or false
    row._browseCtx = ctx

    if item.isPlanned then
        local plannedBtn = EnsureBrowsePlannedBtn(self, row, PCF, ACTION_SIZE)
        if plannedBtn then plannedBtn:Show(); AnchorBrowseAction(row, plannedBtn) end
    elseif not isCompletedCard and PCF and PCF.CreateAddButton then
        local addBtn = row._browseAddBtn
        if not addBtn then
            addBtn = PCF.CreateAddButton(row.headerFrame, {
                buttonType = "card", iconOnly = true,
                width = ACTION_SIZE, height = ACTION_SIZE,
                onClick = function(btn)
                    local ctx = row._browseCtx
                    if not ctx or not ctx.item then return end
                    local it, cat = ctx.item, ctx.category
                    self:AddPlan({
                        itemID = (cat == "toy") and it.id or it.itemID,
                        name = it.name,
                        icon = it.icon,
                        source = it.source,
                        mountID = (cat == "mount") and it.id or nil,
                        speciesID = (cat == "pet") and it.id or nil,
                        achievementID = (cat == "achievement") and it.id or nil,
                        illusionID = (cat == "illusion") and it.id or nil,
                        titleID = (cat == "title") and it.id or nil,
                        rewardText = it.rewardText,
                        type = cat,
                    })
                    RerenderBrowseCard(self, row)
                end,
            })
            row._browseAddBtn = addBtn
        end
        if addBtn then addBtn:Show(); AnchorBrowseAction(row, addBtn) end
    end

    row.headerFrame._wnBrowseCard = row
    if ctx.tryPopup or ctx.titleAchLink then
        row.headerFrame:SetScript("OnMouseDown", BrowseHeaderOnMouseDown)
    else
        row.headerFrame:SetScript("OnMouseDown", nil)
    end

    return row
end

function WarbandNexus:DrawBrowserResults(parent, yOffset, width, category, searchText)
    -- Silence the virtual grid until (and unless) a grid category actually rebuilds it below. Non-grid
    -- categories (achievement / recipe / loading / empty) must not leave the outer-scroll hook live.
    if ns._wnBrowseGridState then
        ns._wnBrowseGridState.active = false
    end
    if category ~= "achievement" then
        TeardownPlansAchievementBrowse(parent)
        ns._plansAchOuterVirtualState = nil
    end

    -- Same path as search refresh: repool/recycle children so achievement section rebuild is clean.
    if SearchResultsRenderer and SearchResultsRenderer.PrepareContainer and parent then
        SearchResultsRenderer:PrepareContainer(parent)
    elseif parent and parent.GetChildren then
        local children = { parent:GetChildren() }
        for chi = 1, #children do
            local child = children[chi]
            if child and child.Hide then
                child:Hide()
            end
        end
    end

    local profile = WarbandNexus and WarbandNexus.db and WarbandNexus.db.profile
    local showCompletedBrowse = ProfileBool(profile, "plansShowCompleted", false)
    local showPlannedBrowse = ProfileBool(profile, "plansShowPlanned", false)
    
    -- Initialize category state if needed
    if not ns.PlansLoadingState[category] then
        ns.PlansLoadingState[category] = { isLoading = false, loader = nil }
    end
    
    local categoryState = ns.PlansLoadingState[category]
    
    -- UNIFIED LOADING STATE: Core init (EnsureCollectionData) veya kategori scan
    local collLoading = ns.CollectionLoadingState and ns.CollectionLoadingState.isLoading
    local categoryLoading = categoryState.isLoading
    if collLoading or categoryLoading then
        local state = collLoading and ns.CollectionLoadingState or categoryState
        local loadingStateData = {
            isLoading = true,
            loadingProgress = (state and state.loadingProgress) or 0,
            currentStage = (state and state.currentStage) or ((ns.L and ns.L["REP_LOADING_PREPARING"]) or "Preparing..."),
        }
        
        local UI_CreateLoadingStateCard = ns.UI_CreateLoadingStateCard
        if UI_CreateLoadingStateCard then
            -- Use localized category name for display
            local categoryNameMap = {
                mount = (ns.L and ns.L["CATEGORY_MOUNTS"]) or "Mounts",
                pet = (ns.L and ns.L["CATEGORY_PETS"]) or "Pets",
                toy = (ns.L and ns.L["CATEGORY_TOYS"]) or "Toys",
                achievement = (ns.L and ns.L["CATEGORY_ACHIEVEMENTS"]) or "Achievements",
                illusion = (ns.L and ns.L["CATEGORY_ILLUSIONS"]) or "Illusions",
                title = (ns.L and ns.L["CATEGORY_TITLES"]) or "Titles",
            }
            local displayName = categoryNameMap[category] or (category:gsub("^%l", string.upper) .. "s")

            if category == "achievement" and parent._plansAchBrowseState then
                parent._plansAchBrowseState._achOuterScrollActive = false
            end

            local newYOffset = UI_CreateLoadingStateCard(
                parent, 
                yOffset, 
                loadingStateData, 
                format((ns.L and ns.L["SCANNING_FORMAT"]) or "Scanning %s", displayName)
            )
            return newYOffset
        else
            if IsDebugModeEnabled and IsDebugModeEnabled() then
                DebugPrint(HEX.red .. "[WN PlansUI]|r UI_CreateLoadingStateCard not found!")
            end
            return yOffset + 120
        end
    end
    
    -- To-Do browse: default = uncollected/incomplete only. Show Completed adds collected rows (optionally planned-only).
    -- Show Planned narrows to items on your To-Do list. Neither checkbox = full uncollected catalog in that category.
    local needUncollected = (not showCompletedBrowse) or (showPlannedBrowse and showCompletedBrowse)
    local needCollected = showCompletedBrowse

    local resultsUncollected = {}
    local resultsCollected = {}

    local dbgPlansBrowse = IsDebugModeEnabled and IsDebugModeEnabled()
    if category == "mount" then
        if needUncollected then resultsUncollected = self:GetUncollectedMounts(searchText, COLLECTED_BROWSE_FETCH_LIMIT) end
        if needCollected then resultsCollected = self.GetCollectedMounts and self:GetCollectedMounts(searchText, COLLECTED_BROWSE_FETCH_LIMIT) or {} end
        if dbgPlansBrowse then
        end
    elseif category == "pet" then
        if needUncollected then resultsUncollected = self:GetUncollectedPets(searchText, COLLECTED_BROWSE_FETCH_LIMIT) end
        if needCollected then resultsCollected = self.GetCollectedPets and self:GetCollectedPets(searchText, COLLECTED_BROWSE_FETCH_LIMIT) or {} end
        if dbgPlansBrowse then
        end
    elseif category == "toy" then
        if needUncollected then resultsUncollected = self:GetUncollectedToys(searchText, COLLECTED_BROWSE_FETCH_LIMIT) end
        if needCollected then resultsCollected = self.GetCollectedToys and self:GetCollectedToys(searchText, COLLECTED_BROWSE_FETCH_LIMIT) or {} end
        if dbgPlansBrowse then
        end
    end

    -- Re-check loading: Core init (EnsureCollectionData) or a scan triggered while the store is empty
    if categoryState.isLoading or (ns.CollectionLoadingState and ns.CollectionLoadingState.isLoading) then
        local loadingStateData = {
            isLoading = true,
            loadingProgress = categoryState.loadingProgress or 0,
            currentStage = categoryState.currentStage or ((ns.L and ns.L["REP_LOADING_PREPARING"]) or "Preparing..."),
        }
        local UI_CreateLoadingStateCard = ns.UI_CreateLoadingStateCard
        if UI_CreateLoadingStateCard then
            local categoryNameMap = {
                mount = (ns.L and ns.L["CATEGORY_MOUNTS"]) or "Mounts",
                pet = (ns.L and ns.L["CATEGORY_PETS"]) or "Pets",
                toy = (ns.L and ns.L["CATEGORY_TOYS"]) or "Toys",
                achievement = (ns.L and ns.L["CATEGORY_ACHIEVEMENTS"]) or "Achievements",
                illusion = (ns.L and ns.L["CATEGORY_ILLUSIONS"]) or "Illusions",
                title = (ns.L and ns.L["CATEGORY_TITLES"]) or "Titles",
            }
            local displayName = categoryNameMap[category] or (category:gsub("^%l", string.upper) .. "s")

            if category == "achievement" and parent._plansAchBrowseState then
                parent._plansAchBrowseState._achOuterScrollActive = false
            end

            local newYOffset = UI_CreateLoadingStateCard(
                parent, yOffset, loadingStateData,
                format((ns.L and ns.L["SCANNING_FORMAT"]) or "Scanning %s", displayName)
            )
            return newYOffset
        end
    end

    if category == "illusion" then
        if needUncollected then resultsUncollected = self:GetUncollectedIllusions(searchText, COLLECTED_BROWSE_FETCH_LIMIT) end
        if needCollected then resultsCollected = self.GetCollectedIllusions and self:GetCollectedIllusions(searchText, COLLECTED_BROWSE_FETCH_LIMIT) or {} end
    elseif category == "title" then
        if needUncollected then resultsUncollected = self:GetUncollectedTitles(searchText, COLLECTED_BROWSE_FETCH_LIMIT) end
        if needCollected then resultsCollected = self.GetCollectedTitles and self:GetCollectedTitles(searchText, COLLECTED_BROWSE_FETCH_LIMIT) or {} end
    elseif category == "achievement" then
        if needUncollected then resultsUncollected = self:GetUncollectedAchievements(searchText, 99999) end
        if needCollected then resultsCollected = self.GetCompletedAchievements and self:GetCompletedAchievements(searchText, 99999) or {} end

        -- Re-check loading: GetUncollected/CompletedAchievements may have triggered scan (store empty)
        if categoryState.isLoading then
            if parent._plansAchBrowseState then
                parent._plansAchBrowseState._achOuterScrollActive = false
            end
            if parent.plansAchBrowseRoot then
                parent.plansAchBrowseRoot:Hide()
            end
            local loadingStateData = {
                isLoading = true,
                loadingProgress = categoryState.loadingProgress or 0,
                currentStage = categoryState.currentStage or ((ns.L and ns.L["REP_LOADING_PREPARING"]) or "Preparing..."),
            }
            local UI_CreateLoadingStateCard = ns.UI_CreateLoadingStateCard
            if UI_CreateLoadingStateCard then
                local displayName = (ns.L and ns.L["CATEGORY_ACHIEVEMENTS"]) or "Achievements"
                return UI_CreateLoadingStateCard(parent, yOffset, loadingStateData,
                    format((ns.L and ns.L["SCANNING_FORMAT"]) or "Scanning %s", displayName))
            end
        end

        for i = 1, #resultsUncollected do
            local item = resultsUncollected[i]
            item.isPlanned = self:IsAchievementPlanned(item.id)
        end
        for i = 1, #resultsCollected do
            local item = resultsCollected[i]
            item.isPlanned = self:IsAchievementPlanned(item.id)
        end
        local achResults = MergePlansBrowseResults(resultsCollected, resultsUncollected, showPlannedBrowse, showCompletedBrowse)
        if #achResults == 0 and PlansBrowseCategoryStoreEmpty("achievement") then
            if (ns.CollectionLoadingState and ns.CollectionLoadingState.isLoading) or categoryState.isLoading then
                if parent._plansAchBrowseState then
                    parent._plansAchBrowseState._achOuterScrollActive = false
                end
                local loadingStateData = {
                    isLoading = true,
                    loadingProgress = categoryState.loadingProgress or 0,
                    currentStage = categoryState.currentStage or ((ns.L and ns.L["LOADING_ACHIEVEMENTS"]) or "Loading achievements..."),
                }
                local UI_CreateLoadingStateCard = ns.UI_CreateLoadingStateCard
                if UI_CreateLoadingStateCard then
                    local displayName = (ns.L and ns.L["CATEGORY_ACHIEVEMENTS"]) or "Achievements"
                    return UI_CreateLoadingStateCard(parent, yOffset, loadingStateData,
                        format((ns.L and ns.L["SCANNING_FORMAT"]) or "Scanning %s", displayName))
                end
            end
            ns.RequestPlansBrowseCollectionEnsure("achievement")
            return DrawPlansBrowseLoadingCard(parent, yOffset, "achievement", categoryState)
        end
        local achievementHeight = self:DrawAchievementsTable(parent, achResults, yOffset, width, searchText)
        if parent and parent.SetHeight then
            parent:SetHeight(math.max(achievementHeight, 1))
        end
        return achievementHeight
    elseif category == "recipe" then
        -- Recipes require profession window to be open - show message
        local helpCard = CreateCard(parent, 80)
        helpCard:SetPoint("TOPLEFT", 0, -yOffset)
        helpCard:SetPoint("TOPRIGHT", -10, -yOffset)
        
        local helpText = FontManager:CreateFontString(helpCard, "body", "OVERLAY")
        helpText:SetPoint("CENTER", 0, 10)
        helpText:SetText(HEX.gold .. ((ns.L and ns.L["RECIPE_BROWSER"]) or "Recipe Browser") .. "|r")
        
        local helpDesc = FontManager:CreateFontString(helpCard, "small", "OVERLAY")
        helpDesc:SetPoint("TOP", helpText, "BOTTOM", 0, -8)
        helpDesc:SetText((ns.UI_GetBrightHex and ns.UI_GetBrightHex() or HEX.bright) .. ((ns.L and ns.L["RECIPE_BROWSER_DESC"]) or "Open your Profession window in-game to browse recipes.\nThe addon will scan available recipes when the window is open.") .. "|r")
        helpDesc:SetJustifyH("CENTER")
        helpDesc:SetWidth(width - 40)
        
        helpCard:Show()
        
        return yOffset + 100
    end

    -- Re-check loading for illusion/title: GetUncollected* may have triggered scan (store empty)
    if (category == "illusion" or category == "title") and categoryState.isLoading then
        local loadingStateData = {
            isLoading = true,
            loadingProgress = categoryState.loadingProgress or 0,
            currentStage = categoryState.currentStage or ((ns.L and ns.L["REP_LOADING_PREPARING"]) or "Preparing..."),
        }
        local UI_CreateLoadingStateCard = ns.UI_CreateLoadingStateCard
        if UI_CreateLoadingStateCard then
            local categoryNameMap = {
                illusion = (ns.L and ns.L["CATEGORY_ILLUSIONS"]) or "Illusions",
                title = (ns.L and ns.L["CATEGORY_TITLES"]) or "Titles",
            }
            local displayName = categoryNameMap[category] or (category:gsub("^%l", string.upper) .. "s")
            return UI_CreateLoadingStateCard(parent, yOffset, loadingStateData,
                format((ns.L and ns.L["SCANNING_FORMAT"]) or "Scanning %s", displayName))
        end
    end
    
    -- isPlanned + merge matrix (mount, pet, toy, illusion, title)
    if category == "mount" then
        for i = 1, #resultsUncollected do
            local item = resultsUncollected[i]
            item.isPlanned = self:IsMountPlanned(item.id)
        end
        for i = 1, #resultsCollected do
            local item = resultsCollected[i]
            item.isPlanned = self:IsMountPlanned(item.id)
        end
    elseif category == "pet" then
        for i = 1, #resultsUncollected do
            local item = resultsUncollected[i]
            item.isPlanned = self:IsPetPlanned(item.id)
        end
        for i = 1, #resultsCollected do
            local item = resultsCollected[i]
            item.isPlanned = self:IsPetPlanned(item.id)
        end
    elseif category == "toy" then
        for i = 1, #resultsUncollected do
            local item = resultsUncollected[i]
            item.isPlanned = self:IsItemPlanned(PLAN_TYPES.TOY, item.id)
        end
        for i = 1, #resultsCollected do
            local item = resultsCollected[i]
            item.isPlanned = self:IsItemPlanned(PLAN_TYPES.TOY, item.id)
        end
    elseif category == "illusion" then
        for i = 1, #resultsUncollected do
            local item = resultsUncollected[i]
            item.isPlanned = self:IsIllusionPlanned(item.id)
        end
        for i = 1, #resultsCollected do
            local item = resultsCollected[i]
            item.isPlanned = self:IsIllusionPlanned(item.id)
        end
    elseif category == "title" then
        for i = 1, #resultsUncollected do
            local item = resultsUncollected[i]
            item.isPlanned = self:IsTitlePlanned(item.id)
        end
        for i = 1, #resultsCollected do
            local item = resultsCollected[i]
            item.isPlanned = self:IsTitlePlanned(item.id)
        end
    end

    local results = MergePlansBrowseResults(resultsCollected, resultsUncollected, showPlannedBrowse, showCompletedBrowse)

    if #results == 0 then
        if PLANS_BROWSE_STORE_CATEGORIES[category] then
            if (ns.CollectionLoadingState and ns.CollectionLoadingState.isLoading) or categoryState.isLoading then
                return DrawPlansBrowseLoadingCard(parent, yOffset, category, categoryState)
            end
            if PlansBrowseCategoryStoreEmpty(category) then
                ns.RequestPlansBrowseCollectionEnsure(category)
                return DrawPlansBrowseLoadingCard(parent, yOffset, category, categoryState)
            end
        end
        if dbgPlansBrowse then
        end
        return DrawPlansBrowseEmptyCard(parent, yOffset, width, category, searchText, showPlannedBrowse, showCompletedBrowse)
    end

    -- Lower each name once (thousands of entries); the comparator used to lower both names per comparison.
    local lowerName = {}
    for i = 1, #results do
        local r = results[i]
        lowerName[r] = SafeLower(r.name) or ""
    end
    table.sort(results, function(a, b)
        return lowerName[a] < lowerName[b]
    end)

    -- Phase 4.4: Limit browse results rendering for performance
    local totalResults = #results
    local resultsToRender = math.min(totalResults, MAX_BROWSE_RESULTS)
    
    if parent and parent.SetClipsChildren then
        parent:SetClipsChildren(false)
    end

    local PCM = ns.UI_PLANS_CARD_METRICS
    local gridW = ResolvePlansContentWidth(parent, width)
    -- `parent` is the browse results container (already inset to match the search bar).
    local browseGridOpts = { padH = 0 }
    -- Adaptive columns: fit as many comfortable-width cards as the content allows (2..4) so wide
    -- windows use the space instead of stretching two cards across the whole width. The virtualized
    -- painter already keys off st.cols, so only the column COUNT and the row math change here.
    local BROWSE_MIN_CARD_W = 300
    local BROWSE_MAX_COLS = 4
    local browseSpacing = (PCM and (PCM.todoListCardGap or PCM.gridSpacing)) or 8
    local browseCols = math.floor((gridW + browseSpacing) / (BROWSE_MIN_CARD_W + browseSpacing))
    browseCols = math.max(2, math.min(BROWSE_MAX_COLS, browseCols))
    local cardWidth, cardSpacing, gridPadH
    if ns.UI_PlansCardGridLayout then
        cardWidth, cardSpacing, gridPadH = ns.UI_PlansCardGridLayout(gridW, browseCols, browseGridOpts)
    else
        cardSpacing = (PCM and PCM.gridSpacing) or 8
        gridPadH = 0
        cardWidth = math.max(100, (gridW - cardSpacing * (browseCols - 1)) / browseCols)
    end
    local todoHeaderH = ns.UI_PlansTodoExpandableHeaderHeight and ns.UI_PlansTodoExpandableHeaderHeight(gridW) or 78
    parent._plansBrowseLayoutManager = nil
    parent._plansCardLayoutManager = nil
    if not ns._plansBrowseExpanded then ns._plansBrowseExpanded = {} end
    local browseExpanded = ns._plansBrowseExpanded
    local browserTryTypes = { mount = true, pet = true, toy = true, illusion = true }

    -- Uniform grid metrics (browseCols columns). Browse cards are canExpand=false, so every card is
    -- exactly `cardH` tall — no per-card measurement, the grid is pure index math.
    local cardH = (ns.UI_PlansTodoFixedCollapsedHeight and ns.UI_PlansTodoFixedCollapsedHeight(true)) or todoHeaderH
    local stride = cardH + cardSpacing
    local colStride = cardWidth + cardSpacing
    local gridTop = yOffset

    -- Truncation banner: persistent fontstring reused across draws (never leaks a frame per click).
    if totalResults > MAX_BROWSE_RESULTS then
        local truncationMsg = parent._wnBrowseTruncFS
        if not truncationMsg then
            truncationMsg = FontManager:CreateFontString(parent, "body", "OVERLAY")
            truncationMsg._wnPlansBrowseKeep = true
            parent._wnBrowseTruncFS = truncationMsg
        end
        truncationMsg:ClearAllPoints()
        truncationMsg:SetPoint("TOPLEFT", 0, -gridTop)
        truncationMsg:SetPoint("TOPRIGHT", 0, -gridTop)
        truncationMsg:SetJustifyH("CENTER")
        local showingFormat = (ns.L and ns.L["SHOWING_X_OF_Y"]) or "Showing %d of %d results"
        truncationMsg:SetText(HEX.dim .. format(showingFormat, MAX_BROWSE_RESULTS, totalResults) .. "|r")
        truncationMsg:Show()
        gridTop = gridTop + 24
    elseif parent._wnBrowseTruncFS then
        parent._wnBrowseTruncFS:Hide()
    end

    local totalRows = math.ceil(resultsToRender / browseCols)
    local fullContentH = gridTop + totalRows * stride + 10

    -- Publish the active grid descriptor; the scroll hook + this call paint only the visible window.
    local st = ns._wnBrowseGridState
    st.host = parent
    st.results = results
    st.count = resultsToRender
    st.cols = browseCols
    st.cardWidth = cardWidth
    st.colStride = colStride
    st.stride = stride
    st.totalRows = totalRows
    st.top = gridTop
    st.category = category
    st.todoHeaderH = todoHeaderH
    st.PCM = PCM
    st.browseExpanded = browseExpanded
    st.browserTryTypes = browserTryTypes
    st.listTopFallback = nil
    st._firstRow, st._lastRow = nil, nil
    st.active = true

    -- Host sized to the full virtual height so the outer scrollbar spans every row.
    if parent and parent.SetHeight then
        parent:SetHeight(math.max(fullContentH, 1))
    end

    EnsureBrowseGridScrollHook()
    ns.UI_UpdateBrowseGridVisibleRange(true)
    -- Re-run once the main scroll layout settles (scroll offset / list top may shift after this returns).
    C_Timer.After(0, function()
        local s = ns._wnBrowseGridState
        if s and s.active and s.category == category then
            ns.UI_UpdateBrowseGridVisibleRange(true)
        end
    end)

    local searchId = "plans_" .. (category or "unknown"):lower()
    SearchStateManager:UpdateResults(searchId, #results)

    return fullContentH
end

