--[[
    Warband Nexus - GameTooltip hook/injection slice (ops-033)
    TooltipDataProcessor post-calls, collectible drops, concentration, owner placement.
    Loaded before Modules/TooltipService.lua.
]]

local ADDON_NAME, ns = ...

-- 12.1.5 removed the global item/coin fallbacks; bind the namespaced APIs.
local GetItemInfo = C_Item.GetItemInfo
local WarbandNexus = ns.WarbandNexus
local issecretvalue = issecretvalue
local strsplit = strsplit
local tonumber = tonumber

local GT = ns.TooltipGameTooltip or {}
ns.TooltipGameTooltip = GT

local Utilities = ns.Utilities

local TooltipService

--- Midnight / nameplate aura SetOwner: owner or parent chain may be invalid mid-anchor.
local function IsUsableUIRegion(frame)
    if not frame or type(frame.IsObjectType) ~= "function" then return false end
    local ok, isRegion = pcall(frame.IsObjectType, frame, "Region")
    return ok and isRegion == true
end

function GT.IsWarbandNexusOwner(owner)
    if not IsUsableUIRegion(owner) then return false end
    local isWNFrame = ns.IsWarbandNexusUIFrame
    if type(isWNFrame) == "function" then
        local ok, result = pcall(isWNFrame, owner)
        return ok and result == true
    end
    if type(owner.GetName) ~= "function" then return false end
    local okName, n = pcall(owner.GetName, owner)
    if not okName then return false end
    return n and type(n) == "string" and not (issecretvalue and issecretvalue(n))
        and n:find("WarbandNexus", 1, true) or false
end

function GT.OwnerHasScreenBounds(owner)
    if not IsUsableUIRegion(owner) or type(owner.GetLeft) ~= "function" then return false end
    local ok, l, r, t, b = pcall(function()
        return owner:GetLeft(), owner:GetRight(), owner:GetTop(), owner:GetBottom()
    end)
    if not ok then return false end
    return l ~= nil and r ~= nil and t ~= nil and b ~= nil
end

function GT.AdjustGameTooltipForOwner(tooltip, owner, anchor)
    if not IsUsableUIRegion(tooltip) or not IsUsableUIRegion(owner) then return false end
    -- Never reposition a widget-carrying tooltip: SetPoint from insecure code taints its
    -- secret-number widget layout (defensive; GT.IsBlizzardWidgetTooltip set in GT.Install).
    if GT.IsBlizzardWidgetTooltip and GT.IsBlizzardWidgetTooltip(tooltip) then return false end
    if tooltip.GetOwner then
        local okOwner, currentOwner = pcall(tooltip.GetOwner, tooltip)
        if not okOwner or currentOwner ~= owner then return false end
    end
    if not GT.OwnerHasScreenBounds(owner) then return false end
    local sw, sh = GetScreenWidth(), GetScreenHeight()
    TooltipService:ApplyBestTooltipPlacement(tooltip, owner, anchor or "ANCHOR_AUTO", sw, sh)
    return true
end

---Inject collectible drop lines into a GameTooltip.
---Shows header, item hyperlinks, collected/repeatable status, and try counts.
---Shared across NPC (Unit) and Container (Item) tooltip hooks.
local function InjectCollectibleDropLines(tooltip, drops, npcID)
    if not drops or #drops == 0 then return end

    local GetItemInfo = C_Item and C_Item.GetItemInfo or _G.GetItemInfo
    local sourceDB = ns.CollectibleSourceDB

    -- Check daily/weekly lockout status for this NPC
    local isLockedOut = false
    if npcID and sourceDB and sourceDB.lockoutQuests then
        local questData = sourceDB.lockoutQuests[npcID]
        if questData then
            local questIDs = type(questData) == "table" and questData or { questData }
            if C_QuestLog and C_QuestLog.IsQuestFlaggedCompleted then
                for qi = 1, #questIDs do
                    if C_QuestLog.IsQuestFlaggedCompleted(questIDs[qi]) then
                        isLockedOut = true
                        break
                    end
                end
            end
        end
    end

    -- Spacer before drop lines
    tooltip:AddLine(" ")

    -- When locked out (already killed this period), show why drops are gray
    if isLockedOut and not (sourceDB.lockoutOnce and sourceDB.lockoutOnce[npcID]) then -- once: no reset to promise
        local lockoutHint = (ns.L and ns.L["TOOLTIP_NO_LOOT_UNTIL_RESET"]) or "No loot until next reset"
        tooltip:AddLine("|cff666666" .. lockoutHint .. "|r", 0.6, 0.6, 0.6)
    end

    for i = 1, #drops do
        local drop = drops[i]

        -- Get item hyperlink (quality-colored, bracketed)
        local _, itemLink
        if GetItemInfo then
            _, itemLink = GetItemInfo(drop.itemID)
        end
        if not itemLink then
            -- Item not cached yet — queue for next hover, use DB name as fallback
            if C_Item and C_Item.RequestLoadItemDataByID then
                pcall(C_Item.RequestLoadItemDataByID, drop.itemID)
            end
            -- Mounts: epic (purple); others: legacy orange fallback
            local fallbackColor = (drop.type == "mount") and "a335ee" or "ff8000"
            itemLink = "|cff" .. fallbackColor .. "[" .. (drop.name or ((ns.L and ns.L["TOOLTIP_UNKNOWN"]) or "Unknown")) .. "]|r"
        elseif drop.type == "mount" then
            -- Force epic (purple) for mount names in tooltip
            itemLink = itemLink:gsub("^|c%x%x%x%x%x%x%x%x%x", "|cffa335ee")
        end

        -- Collection status check
        local collected = false
        local collectibleID = nil

        if drop.type == "item" then
            -- Generic items (e.g. Miscellaneous Mechanica): collectibleID == itemID, never "collected"
            collectibleID = drop.itemID
            collected = false
            
            -- QUEST STARTER HANDLING: If this item starts a quest for a mount/pet/toy,
            -- check if the FINAL collectible is already obtained
            if drop.questStarters and #drop.questStarters > 0 then
                local questReward = drop.questStarters[1]
                if questReward and questReward.type then
                    if questReward.type == "mount" then
                        if C_MountJournal and C_MountJournal.GetMountFromItem then
                            local mountID = C_MountJournal.GetMountFromItem(questReward.itemID)
                            if issecretvalue and issecretvalue(mountID) then
                                mountID = nil
                            end
                            if mountID then
                                local _, _, _, _, _, _, _, _, _, _, isCollected = C_MountJournal.GetMountInfoByID(mountID)
                                if not (issecretvalue and issecretvalue(isCollected)) then
                                    collected = isCollected == true
                                end
                            end
                        end
                    elseif questReward.type == "pet" then
                        if C_PetJournal and C_PetJournal.GetPetInfoByItemID then
                            local _, _, _, _, _, _, _, _, _, _, _, _, specID = C_PetJournal.GetPetInfoByItemID(questReward.itemID)
                            if issecretvalue and issecretvalue(specID) then
                                specID = nil
                            end
                            if specID then
                                local numCollected = C_PetJournal.GetNumCollectedInfo(specID)
                                if not (issecretvalue and issecretvalue(numCollected)) then
                                    collected = numCollected and numCollected > 0
                                end
                            end
                        end
                    elseif questReward.type == "toy" then
                        if PlayerHasToy then
                            local hasToy = PlayerHasToy(questReward.itemID)
                            if not (issecretvalue and issecretvalue(hasToy)) then
                                collected = hasToy == true
                            end
                        end
                    end
                end
            end
        elseif drop.type == "mount" then
            if C_MountJournal and C_MountJournal.GetMountFromItem then
                collectibleID = C_MountJournal.GetMountFromItem(drop.itemID)
                -- Midnight 12.0: GetMountFromItem can return secret value; still check collected via pcall
                if collectibleID then
                    local ok, _, _, _, _, _, _, _, _, _, _, isCollected = pcall(C_MountJournal.GetMountInfoByID, collectibleID)
                    if ok and not (issecretvalue and issecretvalue(isCollected)) and isCollected then
                        collected = isCollected == true
                    end
                    if issecretvalue and issecretvalue(collectibleID) then
                        collectibleID = nil  -- do not use secret as key for try count / display
                    end
                end
            end
        elseif drop.type == "pet" then
            if C_PetJournal and C_PetJournal.GetPetInfoByItemID then
                -- speciesID is the 13th return value, NOT the 1st (which is pet name)
                local _, _, _, _, _, _, _, _, _, _, _, _, specID = C_PetJournal.GetPetInfoByItemID(drop.itemID)
                collectibleID = specID
                if collectibleID then
                    local ok, numCollected = pcall(C_PetJournal.GetNumCollectedInfo, collectibleID)
                    if ok and not (issecretvalue and issecretvalue(numCollected)) and numCollected then
                        collected = numCollected > 0
                    end
                    if issecretvalue and issecretvalue(specID) then
                        collectibleID = nil
                    end
                end
            end
        elseif drop.type == "toy" then
            if PlayerHasToy then
                local hasToy = PlayerHasToy(drop.itemID)
                if not (issecretvalue and issecretvalue(hasToy)) then
                    collected = hasToy == true
                end
            end
        end

        -- DB may tag teachable collectibles as generic "item"; align collected with journal/toy APIs
        if drop.type == "item" and not collected and drop.itemID then
            if PlayerHasToy then
                local okToy, hasToy = pcall(PlayerHasToy, drop.itemID)
                if okToy and not (issecretvalue and issecretvalue(hasToy)) and hasToy == true then
                    collected = true
                end
            end
            if not collected and C_MountJournal and C_MountJournal.GetMountFromItem then
                local okMid, mid = pcall(C_MountJournal.GetMountFromItem, drop.itemID)
                if okMid and not (issecretvalue and issecretvalue(mid)) and mid and mid > 0 then
                    local ok2, _, _, _, _, _, _, _, _, _, _, isColl = pcall(C_MountJournal.GetMountInfoByID, mid)
                    if ok2 and not (issecretvalue and issecretvalue(isColl)) and isColl == true then
                        collected = true
                    end
                end
            end
            if not collected and C_PetJournal and C_PetJournal.GetPetInfoByItemID then
                local ok1, _, _, _, _, _, _, _, _, _, _, _, _, specID = pcall(C_PetJournal.GetPetInfoByItemID, drop.itemID) -- speciesID is the 13th return (12th = displayID)
                if ok1 and not (issecretvalue and issecretvalue(specID)) and specID and specID > 0 then
                    local ok2, numCollected = pcall(C_PetJournal.GetNumCollectedInfo, specID)
                    if ok2 and not (issecretvalue and issecretvalue(numCollected)) and numCollected and numCollected > 0 then
                        collected = true
                    end
                end
            end
        end

        -- Check repeatable and guaranteed flags
        -- If the DB sets repeatable explicitly (true/false), honor it — do not override with global index
        -- (avoids wrong "Repeatable" UI when another source or stale index disagrees).
        -- The player's own override comes before both.
        local tcFns = ns.TryCounter and ns.TryCounter.Fns
        local isRepeatable = drop.repeatable
        if isRepeatable ~= nil and tcFns then isRepeatable = tcFns.IsDropRepeatable(drop) end
        local isGuaranteed = drop.guaranteed
        if not isGuaranteed and WarbandNexus and WarbandNexus.IsGuaranteedCollectible then
            isGuaranteed = WarbandNexus:IsGuaranteedCollectible(drop.type, collectibleID or drop.itemID)
        end
        if isRepeatable == nil and WarbandNexus and WarbandNexus.IsRepeatableCollectible then
            isRepeatable = WarbandNexus:IsRepeatableCollectible(drop.type, collectibleID or drop.itemID)
        end

        -- Nothing left to farm here (every yield, the reflected mount, the quest): the counter stands still.
        if not collected and tcFns and tcFns.IsDropEndGoalCollected(drop) then collected = true end
        if collected and isRepeatable and tcFns and tcFns.IsDropSettled(drop) then isRepeatable = false end

        -- Try count (do not show for 100% guaranteed drops or when module disabled)
        local tryCount = 0
        local tryCounterEnabled = WarbandNexus and WarbandNexus.db and WarbandNexus.db.profile
            and (not WarbandNexus.db.profile.modulesEnabled or WarbandNexus.db.profile.modulesEnabled.tryCounter ~= false)
        if tryCounterEnabled and not isGuaranteed and WarbandNexus and WarbandNexus.GetTryCount then
            if collectibleID then
                tryCount = WarbandNexus:GetTryCount(drop.type, collectibleID)
            end
            if tryCount == 0 then
                tryCount = WarbandNexus:GetTryCount(drop.type, drop.itemID)
            end
        end

        -- Drop rate & cumulative probability
        local rateStr = nil
        local cumStr = nil
        if drop.itemID and ns.CollectibleSourceDB then
            local dropRate = ns.CollectibleSourceDB.GetDropRate and ns.CollectibleSourceDB.GetDropRate(drop.itemID)
            if dropRate then
                rateStr = ns.CollectibleSourceDB.FormatDropRate and ns.CollectibleSourceDB.FormatDropRate(dropRate)
                if tryCount > 0 and ns.CollectibleSourceDB.GetCumulativeProbability then
                    local cumP = ns.CollectibleSourceDB.GetCumulativeProbability(drop.itemID, tryCount)
                    if cumP then
                        cumStr = ns.CollectibleSourceDB.FormatCumulativeProbability and ns.CollectibleSourceDB.FormatCumulativeProbability(cumP)
                    end
                end
            end
        end

        -- Build right-side status text
        -- Collected items: green checkmark prepended to item name, no right text.
        -- Repeatable items: show try counter on the right while they still count.
        -- Locked out: everything gray.
        local rightText
        -- (showCollectedLine removed — checkmark is inline with item name)
        local attemptsWord = (ns.L and ns.L["TOOLTIP_ATTEMPTS"]) or "attempts"
        -- collectedWord removed — replaced by inline checkmark icon
        local guaranteedWord = (ns.L and ns.L["TOOLTIP_100_DROP"]) or "100% Drop"
        if isRepeatable then
            local attemptsColor = isLockedOut and "666666" or "ffff00"
            local pctPart = cumStr and (" (" .. cumStr .. ")") or (rateStr and (" (" .. rateStr .. ")") or "")
            rightText = "|cff" .. attemptsColor .. tryCount .. " " .. attemptsWord .. pctPart .. "|r"
        elseif isLockedOut and not collected then
            local attemptsColor = isLockedOut and "666666" or "888888"
            local pctPart = cumStr and (" (" .. cumStr .. ")") or ""
            rightText = "|cff" .. attemptsColor .. tryCount .. " " .. attemptsWord .. pctPart .. "|r"
        elseif collected then
            rightText = ""
        elseif isGuaranteed then
            rightText = "|cff00ff00" .. guaranteedWord .. "|r"
        elseif tryCount > 0 then
            local pctPart = cumStr and (" (" .. cumStr .. ")") or (rateStr and (" (" .. rateStr .. ")") or "")
            rightText = "|cffffff00" .. tryCount .. " " .. attemptsWord .. pctPart .. "|r"
        else
            -- Default 0 when no try count (non-repeatable, not collected, not guaranteed)
            local pctPart = rateStr and (" (" .. rateStr .. ")") or ""
            rightText = "|cff8888880 " .. attemptsWord .. pctPart .. "|r"
        end

        -- When locked out and not collected, dim the item link to gray
        local displayLink = itemLink
        if isLockedOut and not collected then
            local plainName = drop.name or ((ns.L and ns.L["TOOLTIP_UNKNOWN"]) or "Unknown")
            if itemLink and type(itemLink) == "string" and not (issecretvalue and issecretvalue(itemLink)) then
                local linkName = itemLink:match("%[(.-)%]")
                if linkName then plainName = linkName end
            end
            displayLink = "|cff666666[" .. plainName .. "]|r"
        end

        -- Prepend green checkmark for collected items (inline texture for reliable rendering)
        if collected then
            displayLink = ns.UI_GetIconMarkup("status_ok", 14, 14, 0, 0) .. " " .. displayLink
        end

        -- Append yellow (Planned) for items in the player's Plans list
        local isPlanned = false
        if WarbandNexus then
            if drop.type == "mount" and collectibleID and WarbandNexus.IsMountPlanned then
                isPlanned = WarbandNexus:IsMountPlanned(collectibleID)
            elseif drop.type == "pet" and collectibleID and WarbandNexus.IsPetPlanned then
                isPlanned = WarbandNexus:IsPetPlanned(collectibleID)
            elseif (drop.type == "toy" or drop.type == "item") and drop.itemID and WarbandNexus.IsItemPlanned then
                isPlanned = WarbandNexus:IsItemPlanned(drop.type, drop.itemID)
            end
        end
        if isPlanned and not collected then
            local plannedWord = (ns.L and ns.L["PLANNED"]) or "Planned"
            displayLink = displayLink .. " |cffffcc00(" .. plannedWord .. ")|r"
        end

        tooltip:AddDoubleLine(
            displayLink,
            rightText,
            1, 1, 1,  -- left color (overridden by hyperlink color codes)
            1, 1, 1   -- right color (overridden by inline color codes)
        )

        -- Show yields below item-type drops (e.g. Crackling Shard → Alunira)
        if drop.yields then
            for _, yield in ipairs(drop.yields) do
                local yieldCollected = false
                if yield.type == "mount" and yield.itemID then
                    if C_MountJournal and C_MountJournal.GetMountFromItem then
                        local okMid, mountID = pcall(C_MountJournal.GetMountFromItem, yield.itemID)
                        if okMid and not (issecretvalue and issecretvalue(mountID)) and mountID then
                            local okInfo, _, _, _, _, _, _, _, _, _, _, isCollected = pcall(C_MountJournal.GetMountInfoByID, mountID)
                            if okInfo and not (issecretvalue and issecretvalue(isCollected)) then
                                yieldCollected = isCollected == true
                            end
                        end
                    end
                elseif yield.type == "pet" and yield.itemID then
                    if C_PetJournal and C_PetJournal.GetPetInfoByItemID then
                        local _, _, _, _, _, _, _, _, _, _, _, _, specID = C_PetJournal.GetPetInfoByItemID(yield.itemID)
                        if not (issecretvalue and issecretvalue(specID)) and specID then
                            local numCollected = C_PetJournal.GetNumCollectedInfo(specID)
                            if not (issecretvalue and issecretvalue(numCollected)) then
                                yieldCollected = numCollected and numCollected > 0
                            end
                        end
                    end
                elseif yield.type == "toy" and yield.itemID then
                    if PlayerHasToy then
                        local hasToy = PlayerHasToy(yield.itemID)
                        if not (issecretvalue and issecretvalue(hasToy)) then
                            yieldCollected = hasToy == true
                        end
                    end
                end

                -- Check if yield is planned
                local yieldPlanned = false
                if WarbandNexus then
                    if yield.type == "mount" and yield.itemID and WarbandNexus.IsMountPlanned then
                        local yMountID = C_MountJournal and C_MountJournal.GetMountFromItem and C_MountJournal.GetMountFromItem(yield.itemID)
                        if not (issecretvalue and issecretvalue(yMountID)) and yMountID then
                            yieldPlanned = WarbandNexus:IsMountPlanned(yMountID)
                        end
                    elseif yield.type == "pet" and yield.itemID and WarbandNexus.IsPetPlanned then
                        if C_PetJournal and C_PetJournal.GetPetInfoByItemID then
                            local _, _, _, _, _, _, _, _, _, _, _, _, ySpecID = C_PetJournal.GetPetInfoByItemID(yield.itemID)
                            if not (issecretvalue and issecretvalue(ySpecID)) and ySpecID then
                                yieldPlanned = WarbandNexus:IsPetPlanned(ySpecID)
                            end
                        end
                    elseif yield.type == "toy" and yield.itemID and WarbandNexus.IsItemPlanned then
                        yieldPlanned = WarbandNexus:IsItemPlanned("toy", yield.itemID)
                    end
                end

                local yieldIcon = yieldCollected
                    and ns.UI_GetIconMarkup("status_ok", 12, 12, 0, 0)
                    or  ns.UI_GetIconMarkup("status_fail", 12, 12, 0, 0)
                local yieldColor = yieldCollected and "ff00ff00" or "ff999999"
                local typeLabel = yield.type == "mount" and "Mount"
                    or yield.type == "pet" and "Pet"
                    or yield.type == "toy" and "Toy"
                    or ""
                local yieldSuffix = ""
                if yieldPlanned and not yieldCollected then
                    local plannedWord = (ns.L and ns.L["PLANNED"]) or "Planned"
                    yieldSuffix = " |cffffcc00(" .. plannedWord .. ")|r"
                end
                tooltip:AddLine(
                    "   " .. yieldIcon .. " |c" .. yieldColor .. yield.name .. " (" .. typeLabel .. ")|r" .. yieldSuffix,
                    1, 1, 1
                )
            end
        end
    end

    -- Do not call tooltip:Show() here — retriggers TooltipDataProcessor post-call (refresh/flicker loop).
end

function GT.PreCacheCollectibleItems(service)
    local sourceDB = ns.CollectibleSourceDB
    if not sourceDB then return end

    local RequestLoad = C_Item and C_Item.RequestLoadItemDataByID
    if not RequestLoad then return end

    -- Collect unique item IDs from all source tables
    local itemIDs = {}
    local seen = {}
    local function Collect(tbl)
        if not tbl then return end
        for _, drops in pairs(tbl) do
            if type(drops) == "table" then
                for i = 1, #drops do
                    local d = drops[i]
                    if d and d.itemID and not seen[d.itemID] then
                        seen[d.itemID] = true
                        itemIDs[#itemIDs + 1] = d.itemID
                    end
                end
            end
        end
    end

    Collect(sourceDB.npcs)
    Collect(sourceDB.containers)
    Collect(sourceDB.objects)
    Collect(sourceDB.fishing)

    if #itemIDs == 0 then return end

    -- Batch-request: 20 items per frame tick to stay under budget
    local BATCH_SIZE = 20
    local idx = 1
    local function ProcessBatch()
        local batchEnd = math.min(idx + BATCH_SIZE - 1, #itemIDs)
        for i = idx, batchEnd do
            pcall(RequestLoad, itemIDs[i])
        end
        idx = batchEnd + 1
        if idx <= #itemIDs then
            C_Timer.After(0, ProcessBatch)
        else
            service:Debug("Pre-cached " .. #itemIDs .. " collectible item IDs for tooltip readiness")
        end
    end

    ProcessBatch()
end

local function SafeTooltipNumber(val)
    if issecretvalue and issecretvalue(val) then return nil end
    if val == nil then return nil end
    return tonumber(val)
end

--- widgetSetID is stored on GameTooltip.widgetContainer (Blizzard_GameTooltip), not the tooltip root.
local function ResolveTooltipWidgetSetID(tooltip)
    if not tooltip then return nil end
    local widgetSetID = tooltip.widgetSetID
    -- issecretvalue must run before any ==/~= on the value (secret numbers hard-error on compare).
    if issecretvalue and issecretvalue(widgetSetID) then return widgetSetID end
    if widgetSetID == nil then
        local widgetContainer = tooltip.widgetContainer
        if widgetContainer then
            widgetSetID = widgetContainer.widgetSetID
            if issecretvalue and issecretvalue(widgetSetID) then return widgetSetID end
        end
    end
    return widgetSetID
end

--- Blizzard UI widget tooltips (map vignettes, quest pins, etc.).
--- Never AddLine or store custom fields on these tooltips — widget layout uses secret numbers.
local function IsBlizzardWidgetTooltip(tooltip)
    if not tooltip then return false end
    local widgetSetID = ResolveTooltipWidgetSetID(tooltip)
    if issecretvalue and issecretvalue(widgetSetID) then return true end
    if widgetSetID ~= nil and widgetSetID ~= 0 then return true end
    local widgetContainer = tooltip.widgetContainer
    if widgetContainer then
        local shown = widgetContainer.numWidgetsShowing
        if issecretvalue and issecretvalue(shown) then return true end
        if type(shown) == "number" and shown > 0 then return true end

        local shownCount = widgetContainer.shownWidgetCount
        if issecretvalue and issecretvalue(shownCount) then return true end
        if type(shownCount) == "number" and shownCount > 0 then return true end

        -- Belt-and-suspenders: a *shown* widget container re-runs its secret-number grid
        -- Layout on hide (GridLayoutFrameMixin:ShouldUpdateLayout early-outs unless IsShown).
        -- If our AddLine/Show drives that layout under our taint, CacheLayoutSettings stores
        -- a WarbandNexus-tainted oldGridSettings, and Blizzard's next POI-hide compare of
        -- oldGridSettings.stride vs the secret stride hard-errors. Treat shown = hands-off.
        if type(widgetContainer.IsShown) == "function" then
            local okShown, isShown = pcall(widgetContainer.IsShown, widgetContainer)
            if okShown and isShown then return true end
        end
    end
    return false
end

--- Taint-safe replacement for `GameTooltip:Hide()` / `GameTooltip_Hide` in our own handlers.
--- GameTooltip_OnHide runs GameTooltip_ClearWidgetSet -> UnregisterForWidgetSet -> LayoutFrame,
--- which compares secret numbers; driving that from our (insecure) OnLeave hard-errors with
--- "attempt to compare a secret number value (execution tainted by 'WarbandNexus')".
--- A widget-carrying tooltip is never ours, so skipping the hide is also the correct behaviour.
--- Args are ignored on purpose: this is used as an OnLeave script, which passes the owner frame.
function ns.UI_SafeHideGameTooltip()
    local tip = GameTooltip
    if not tip then return end
    local ok, isWidget = pcall(IsBlizzardWidgetTooltip, tip)
    if not ok or isWidget then return end
    -- Our wrapped setting tooltips raise the minimum width; never leak it into Blizzard's next tooltip.
    if tip.SetMinimumWidth then pcall(tip.SetMinimumWidth, tip, 0) end
    pcall(tip.Hide, tip)
end

--- True while GameTooltip is visibly showing a Blizzard UI-widget tooltip (POI / vignette / NPC widgets).
--- A hidden tooltip has already run its widget teardown, so it never counts as busy.
local function IsGameTooltipBusyWithWidgets(tip)
    local okShown, shown = pcall(tip.IsShown, tip)
    if not okShown then return true end
    if issecretvalue and issecretvalue(shown) then return true end
    if not shown then return false end
    local ok, isWidget = pcall(IsBlizzardWidgetTooltip, tip)
    return not ok or isWidget
end

--- Taint-safe `GameTooltip:SetOwner` for our own OnEnter handlers. Returns false and leaves the tooltip
--- alone while a Blizzard widget tooltip is up: re-owning it from insecure code can run its widget
--- teardown (secret-number layout) under our taint. Callers build and Show the tooltip only on true.
function ns.UI_SafeSetGameTooltipOwner(owner, anchor, x, y)
    local tip = GameTooltip
    if not tip or not owner then return false end
    if IsGameTooltipBusyWithWidgets(tip) then return false end
    tip:SetOwner(owner, anchor, x, y)
    return true
end

--- Injection state in weak tables — never assign tooltip._wn* (taints GameTooltip).
local tooltipInjectTokensByFrame = setmetatable({}, { __mode = "k" })
local tooltipLastDataInstanceByFrame = setmetatable({}, { __mode = "k" })
local itemCountShiftStateByTooltip = setmetatable({}, { __mode = "k" })
local itemCountShiftWatcherFrame = nil

--- Tooltip types that may mount UI widget sets during Show (after post-call).
local function WillTooltipUseWidgets(tooltip, data)
    if IsBlizzardWidgetTooltip(tooltip) then return true end
    if not data then return false end
    local ws = data.widgetSetID
    if issecretvalue and issecretvalue(ws) then return true end
    if ws ~= nil and ws ~= 0 then return true end
    local tooltipType = data.type
    if issecretvalue and issecretvalue(tooltipType) then return true end
    if tooltipType == nil then return false end
    local T = Enum and Enum.TooltipDataType
    if not T then return false end
    return tooltipType == T.MinimapMouseover
        or tooltipType == T.Quest
        or tooltipType == T.Object
end

--- 12.1: tooltips reached from secure code (paragon reward EmbeddedItemTooltip, quest reward
--- item tooltips) are forbidden objects for us — even :IsShown() hard-errors under our taint.
--- Returns isShown, or nil when the frame is untouchable (caller must bail).
local function GetTooltipShownSafe(tooltip)
    if not tooltip or type(tooltip.IsShown) ~= "function" then return false end
    if tooltip.IsEmbedded then return nil end
    -- 12.1 replaced CanAccessObject with FrameScriptObject:CanBeAccessedInContext (false while
    -- our execution is tainted and the object is forbidden). pcall stays as the fallback net.
    if type(tooltip.CanBeAccessedInContext) == "function" then
        local okCtx, canAccess = pcall(tooltip.CanBeAccessedInContext, tooltip)
        if not okCtx or (issecretvalue and issecretvalue(canAccess)) or canAccess == false then return nil end
    end
    local ok, isShown = pcall(tooltip.IsShown, tooltip)
    if not ok or (issecretvalue and issecretvalue(isShown)) then return nil end
    return isShown and true or false
end

--- TooltipDataProcessor post-call runs before InternalProcessInfo :Show().
--- Bag/item lines inject synchronously so backdrop sizing includes WN Search.
--- Never defer injection or call Show() on GameTooltip: doing so taints widget layout
--- and LayoutFrame calculations (Midnight 12.0+).
--- If a tooltip uses widgets or is a widget tooltip, skip injection completely.
local function RunGameTooltipInjection(tooltip, data, fn)
    if not tooltip or type(fn) ~= "function" then return end
    if tooltip.IsEmbedded then return end
    -- Forbidden (secure-context) tooltips: field reads and AddLine would error from our code.
    if GetTooltipShownSafe(tooltip) == nil then return end
    if IsBlizzardWidgetTooltip(tooltip) then return end
    if WillTooltipUseWidgets(tooltip, data) then return end

    local dataInstanceID = SafeTooltipNumber(data and data.dataInstanceID)
    if dataInstanceID then
        local lastID = tooltipLastDataInstanceByFrame[tooltip]
        if lastID ~= dataInstanceID then
            tooltipLastDataInstanceByFrame[tooltip] = dataInstanceID
            tooltipInjectTokensByFrame[tooltip] = nil
        end
    end

    pcall(fn, tooltip, data)  -- zero-arg closures ignore the args; hoisted bodies read them
end

local function ParseItemIDFromItemLink(link)
    if not link or type(link) ~= "string" or (issecretvalue and issecretvalue(link)) then
        return nil
    end
    local idStr = link:match("item:(%d+)")
    return idStr and tonumber(idStr) or nil
end

--- Resolve item id for WN Search counts (Struct TooltipData.id + hyperlink; Midnight-safe).
local function ResolveItemTooltipID(data)
    if not data then return nil end
    local id = SafeTooltipNumber(data.id)
    if id then return id end
    return ParseItemIDFromItemLink(data.hyperlink)
end

--- Per-tooltip injection guard (prevents post-call + Show() refresh loops).
local function TooltipInjectionAlreadyDone(tooltip, token)
    if not tooltip or not token then return false end
    local tokens = tooltipInjectTokensByFrame[tooltip]
    return tokens and tokens[token] == true
end

local function MarkTooltipInjectionDone(tooltip, token)
    if not tooltip or not token then return end
    local tokens = tooltipInjectTokensByFrame[tooltip]
    if not tokens then
        tokens = {}
        tooltipInjectTokensByFrame[tooltip] = tokens
    end
    tokens[token] = true
end

local function ClearTooltipInjectionTokens(tooltip)
    if not tooltip then return end
    tooltipInjectTokensByFrame[tooltip] = nil
    tooltipLastDataInstanceByFrame[tooltip] = nil
    itemCountShiftStateByTooltip[tooltip] = nil
end

local ITEM_COUNT_ICON_W, ITEM_COUNT_ICON_H = 16, 16
local ITEM_COUNT_RIGHT_R, ITEM_COUNT_RIGHT_G, ITEM_COUNT_RIGHT_B = 0.3, 0.9, 0.3
local ITEM_COUNT_BANK_R, ITEM_COUNT_BANK_G, ITEM_COUNT_BANK_B = 0.8, 0.8, 0.8

-- Item-count icon markup: addon registry icon at ITEM_COUNT_ICON_W/H. Mono glyphs take the current theme
-- tint, so no local cache here: UI_GetIconMarkup caches per key + size + tint.
local function ItemCountIconMarkup(key)
    return (ns.UI_GetIconMarkup and ns.UI_GetIconMarkup(key, ITEM_COUNT_ICON_W, ITEM_COUNT_ICON_H)) or ""
end

local function FormatBagBankCountText(bagIcon, bankIcon, bagCount, bankCount)
    bagCount = bagCount or 0
    bankCount = bankCount or 0
    if bagCount <= 0 and bankCount <= 0 then return nil end
    return bagIcon .. " : " .. bagCount .. " - " .. bankIcon .. " : " .. bankCount
end

local function FormatLeftLabelWithIcon(iconMarkup, text)
    if iconMarkup and iconMarkup ~= "" then
        return iconMarkup .. " " .. text
    end
    return text
end

local function ResolveBrightLabelRGB()
    if ns.UI_GetTextRoleRGB then
        return ns.UI_GetTextRoleRGB("Bright")
    end
    return 1, 1, 1
end

local function ResolveGoldLabelRGB()
    if ns.UI_GetSemanticGoldColor then
        return ns.UI_GetSemanticGoldColor()
    end
    return 1, 0.82, 0
end

local function ResolveInfoLabelRGB()
    if ns.UI_GetSemanticInfoColor then
        return ns.UI_GetSemanticInfoColor()
    end
    return 0.4, 0.8, 1
end

local function ResolveLiveCharacterLabel(liveChar)
    if liveChar and not (issecretvalue and issecretvalue(liveChar.charName)) and liveChar.charName
        and liveChar.charName ~= "" then
        return liveChar.charName
    end
    if UnitName then
        local name = (Utilities and Utilities.GetLivePlayerDisplayName and Utilities:GetLivePlayerDisplayName())
            or UnitName("player")
        if not (issecretvalue and issecretvalue(name)) and name and name ~= "" then
            return name
        end
    end
    if Utilities and Utilities.GetCurrentCharacterDisplayLabel then
        local label = Utilities:GetCurrentCharacterDisplayLabel()
        if not (issecretvalue and issecretvalue(label)) and label and label ~= "" then
            return label
        end
    end
    return (ns.L and ns.L["HEADER_CURRENT_CHARACTER"]) or "Current Character"
end

-- Scratch state for BuildWNItemCountRows (one hover at a time, consumed synchronously).
-- Returned rows are only valid until the next BuildWNItemCountRows call.
local itemCountScratch = {
    otherChars = {},
    charRows = {}, charRowPool = {},
    rows = {}, rowPool = {},
    whiteClassColor = { r = 1, g = 1, b = 1 },
}

local function SplitLiveAndAltCharacters(characters)
    local liveChar, otherChars = nil, itemCountScratch.otherChars
    wipe(otherChars)
    if not characters then return liveChar, otherChars end
    for i = 1, #characters do
        local char = characters[i]
        if char.isLiveSession then
            liveChar = char
        else
            otherChars[#otherChars + 1] = char
        end
    end
    return liveChar, otherChars
end

local function SumAltCharacterCounts(otherChars)
    local bagTotal, bankTotal = 0, 0
    for i = 1, #otherChars do
        local char = otherChars[i]
        bagTotal = bagTotal + (char.bagCount or 0)
        bankTotal = bankTotal + (char.bankCount or 0)
    end
    return bagTotal, bankTotal
end

local function SumGuildCounts(guilds)
    local total = 0
    if not guilds then return total end
    for i = 1, #guilds do
        total = total + (guilds[i].count or 0)
    end
    return total
end

local function CompareItemCountCharRows(a, b)
    if a.count ~= b.count then return a.count > b.count end
    return (a.label or "") < (b.label or "")
end

local function AddItemCountCharRow(charRows, char, isLive, altLabel)
    if not char then return end
    local bag = char.bagCount or 0
    local bank = char.bankCount or 0
    if bag <= 0 and bank <= 0 then return end
    local cc = RAID_CLASS_COLORS[char.classFile] or itemCountScratch.whiteClassColor
    local n = #charRows + 1
    local pool = itemCountScratch.charRowPool
    local row = pool[n]
    if not row then
        row = {}
        pool[n] = row
    end
    row.label = isLive and ResolveLiveCharacterLabel(char) or (char.charName or altLabel)
    row.bag = bag
    row.bank = bank
    row.count = bag + bank
    row.cr, row.cg, row.cb = cc.r, cc.g, cc.b
    charRows[n] = row
end

local function PushItemCountRow(rows, label, rightText, lr, lg, lb)
    if not rightText then return end
    local n = #rows + 1
    local pool = itemCountScratch.rowPool
    local row = pool[n]
    if not row then
        row = {}
        pool[n] = row
    end
    row.hint, row.text = nil, nil
    row.left = label
    row.right = rightText
    row.lr, row.lg, row.lb = lr, lg, lb
    row.rr, row.rg, row.rb = ITEM_COUNT_RIGHT_R, ITEM_COUNT_RIGHT_G, ITEM_COUNT_RIGHT_B
    row.balanced = true
    rows[n] = row
end

--- Build WN Search item-count rows (online / alts / warband / guild).
--- Returned rows are pooled scratch: consume them before the next call (both callers paint synchronously).
--- `keystoneChecked`: the caller already ran IsKeystoneItemID for this hover (item post-call), skip the repeat.
function GT.BuildWNItemCountRows(itemID, isShift, keystoneChecked)
    if not itemID or not WarbandNexus or not WarbandNexus.GetDetailedItemCountsFast then
        return nil, 0
    end
    if not keystoneChecked and Utilities and Utilities.IsKeystoneItemID and Utilities:IsKeystoneItemID(itemID) then
        return nil, 0
    end

    local details = WarbandNexus:GetDetailedItemCountsFast(itemID)
    if not details then return nil, 0 end

    local bagIcon = ItemCountIconMarkup("bag")
    local bankIcon = ItemCountIconMarkup("vault")
    local warbandIcon = ItemCountIconMarkup("warband")
    local guildIcon = ItemCountIconMarkup("guild")

    local liveChar, otherChars = SplitLiveAndAltCharacters(details.characters)
    local guildTotal = SumGuildCounts(details.guilds)

    local altLabel = (ns.L and ns.L["TOOLTIP_ALT_CHARACTERS"]) or "Alt Characters"
    local warbandLabel = (ns.L and ns.L["TOOLTIP_WARBAND_BANK"]) or "Warband Bank"
    local guildLabel = (ns.L and ns.L["TOOLTIP_GUILD_BANK"]) or (ns.L and ns.L["TOOLTIP_GUILD_VAULT"]) or "Guild Bank"

    -- Unified character list (live + alts), ranked by how much of the item each holds.
    -- Non-shift shows only the top holders; Shift reveals the full roster.
    local charRows = itemCountScratch.charRows
    wipe(charRows)
    AddItemCountCharRow(charRows, liveChar, true, altLabel)
    for i = 1, #otherChars do
        AddItemCountCharRow(charRows, otherChars[i], false, altLabel)
    end
    table.sort(charRows, CompareItemCountCharRows)

    local total = (details.warbandBank or 0) + guildTotal
    for i = 1, #charRows do
        total = total + charRows[i].count
    end
    if total <= 0 then return nil, 0 end

    local rows = itemCountScratch.rows
    wipe(rows)

    -- Top holders shown by default; the rest fold behind Shift.
    local TOP_CHARACTER_ROWS = 5
    local shownChars = isShift and #charRows or math.min(TOP_CHARACTER_ROWS, #charRows)
    for i = 1, shownChars do
        local c = charRows[i]
        local right = FormatBagBankCountText(bagIcon, bankIcon, c.bag, c.bank)
        PushItemCountRow(rows, c.label, right, c.cr, c.cg, c.cb)
    end

    if (details.warbandBank or 0) > 0 then
        local lr, lg, lb = ResolveGoldLabelRGB()
        PushItemCountRow(rows,
            FormatLeftLabelWithIcon(warbandIcon, warbandLabel),
            warbandIcon .. " : " .. details.warbandBank,
            lr, lg, lb
        )
    end

    if guildTotal > 0 then
        local lr, lg, lb = ResolveInfoLabelRGB()
        PushItemCountRow(rows,
            FormatLeftLabelWithIcon(guildIcon, guildLabel),
            guildIcon .. " : " .. guildTotal,
            lr, lg, lb
        )
    end

    if not isShift and #charRows > TOP_CHARACTER_ROWS then
        local n = #rows + 1
        local pool = itemCountScratch.rowPool
        local hintRow = pool[n]
        if not hintRow then
            hintRow = {}
            pool[n] = hintRow
        end
        hintRow.hint = true
        hintRow.text = (ns.L and ns.L["TOOLTIP_HOLD_SHIFT"]) or "  Hold [Shift] for full list"
        rows[n] = hintRow
    end

    return rows, total
end

local BALANCED_LINE_OPTS = { balanced = true }  -- read-only (TooltipFactory reads opts.balanced)

local function PaintRowsToSink(sink, rows, total)
    if not sink or not rows or #rows == 0 then return false end
    local addLine = sink.AddLine
    local addDouble = sink.AddDoubleLine
    if not addLine or not addDouble then return false end

    addLine(sink, " ")
    local header = (ns.L and ns.L["WN_SEARCH"]) or "WN Search"
    addLine(sink, header, 0.4, 0.8, 1, 1)

    for i = 1, #rows do
        local row = rows[i]
        if row.hint then
            addLine(sink, row.text, 0.5, 0.5, 0.5)
        else
            if row.balanced then
                addDouble(sink,
                    row.left, row.right,
                    row.lr, row.lg, row.lb,
                    row.rr, row.rg, row.rb,
                    BALANCED_LINE_OPTS
                )
            else
                addDouble(sink,
                    row.left, row.right,
                    row.lr, row.lg, row.lb,
                    row.rr, row.rg, row.rb
                )
            end
        end
    end

    local totalLabel = (ns.L and ns.L["TOTAL"]) or "Total"
    addDouble(sink, totalLabel .. ":", "x" .. total, 1, 0.82, 0, 1, 1, 1, BALANCED_LINE_OPTS)
    return true
end

function GT.PaintWNItemCountToFrame(frame, itemID, isShift)
    if not frame then return false end
    if isShift == nil then
        isShift = IsShiftKeyDown and IsShiftKeyDown() or false
    end
    local rows, total = GT.BuildWNItemCountRows(itemID, isShift)
    if not rows then return false end
    return PaintRowsToSink(frame, rows, total)
end

local function RefreshGameTooltipItemCountsOnShift(tooltip)
    if not GetTooltipShownSafe(tooltip) then return end
    -- Widget-carrying tooltip (map POI / vignette / quest pin): never rebuild it from our
    -- execution. A tainted re-layout writes widget fields (numWidgetsShowing, widget frame
    -- geometry) that Blizzard re-reads on hide and compares against secret numbers —
    -- delayed LayoutFrame "compare a secret number value" blowup.
    if IsBlizzardWidgetTooltip(tooltip) then return end
    ClearTooltipInjectionTokens(tooltip)
    local owner = tooltip.GetOwner and tooltip:GetOwner()
    -- Re-driving the shared tooltip (owner OnEnter / SetHyperlink) is only safe for our own
    -- frames. For Blizzard owners (bags, character sheet) the client re-drives the tooltip
    -- itself on modifier changes, which re-fires our Item post-call securely — tokens are
    -- already cleared above, so counts rebuild with the new Shift state.
    local okWN, ownerIsWN = pcall(GT.IsWarbandNexusOwner, owner)
    if not okWN or ownerIsWN ~= true then return end
    if owner and owner.GetScript then
        local onEnter = owner:GetScript("OnEnter")
        if onEnter then
            pcall(onEnter, owner)
            return
        end
    end
    if tooltip.GetItem and tooltip.SetHyperlink then
        local _, link = tooltip:GetItem()
        if link and type(link) == "string" and not (issecretvalue and issecretvalue(link)) then
            local anchor = (tooltip.GetAnchorType and tooltip:GetAnchorType()) or "ANCHOR_RIGHT"
            if owner and tooltip.SetOwner then
                pcall(tooltip.SetOwner, tooltip, owner, anchor)
            end
            pcall(tooltip.SetHyperlink, tooltip, link)
        end
    end
end

local function EnsureItemCountShiftWatcher()
    if itemCountShiftWatcherFrame then return end
    itemCountShiftWatcherFrame = CreateFrame("Frame")
    itemCountShiftWatcherFrame:RegisterEvent("MODIFIER_STATE_CHANGED")
    itemCountShiftWatcherFrame:SetScript("OnEvent", function(_, _, key)
        if key ~= "LSHIFT" and key ~= "RSHIFT" then return end
        local shiftDown = IsShiftKeyDown and IsShiftKeyDown() or false
        local tooltips = { GameTooltip, ItemRefTooltip }
        for ti = 1, #tooltips do
            local tooltip = tooltips[ti]
            if GetTooltipShownSafe(tooltip) then
                local shiftState = itemCountShiftStateByTooltip[tooltip]
                if shiftState and shiftState.lastShift ~= shiftDown then
                    shiftState.lastShift = shiftDown
                    RefreshGameTooltipItemCountsOnShift(tooltip)
                end
            end
        end
    end)
end

local function RegisterItemCountShiftTooltip(tooltip, itemID)
    if not tooltip or not itemID then return end
    itemCountShiftStateByTooltip[tooltip] = {
        itemID = itemID,
        lastShift = IsShiftKeyDown and IsShiftKeyDown() or false,
    }
    EnsureItemCountShiftWatcher()
end

local function InstallGameTooltipInjectionClearHooks()
    -- In Midnight 12.0/12.1+, GameTooltip lifecycle scripts (Hide, OnHide, OnTooltipCleared) must
    -- NEVER be hooked with HookScript or hooksecurefunc.
    -- Crucially, HookScript("OnTooltipCleared") runs inside GameTooltip:ClearLines() during
    -- GameTooltip_OnHide, directly tainting the execution context right before Blizzard executes
    -- GameTooltip_ClearWidgetSet -> UpdateWidgetLayout -> DefaultWidgetLayout -> LayoutFrame.lua:491.
    -- That caused "attempt to compare a secret number value (execution tainted by 'WarbandNexus')".
    -- Token deduplication is now driven safely by TooltipData.dataInstanceID lifecycle in pure Lua.
end

-- Reusable GameTooltip sink for PaintRowsToSink (target tooltip set per call, cleared after).
local gameTooltipCountSink = { tooltip = nil }
function gameTooltipCountSink.AddLine(sink, text, r, g, b, wrap)
    sink.tooltip:AddLine(text, r, g, b, wrap)
end
function gameTooltipCountSink.AddDoubleLine(sink, left, right, lr, lg, lb, rr, rg, rb)
    local tooltip = sink.tooltip
    return pcall(tooltip.AddDoubleLine, tooltip, left, right, lr, lg, lb, rr, rg, rb)
end

--- Only reached from InjectItemCountTooltipLines for a non-keystone item (checked once per hover).
local function AppendWNItemCountLines(tooltip, itemID)
    if not tooltip or not itemID or not tooltip.AddLine or not tooltip.AddDoubleLine then
        return false
    end

    local isShift = IsShiftKeyDown and IsShiftKeyDown() or false
    local rows, total = GT.BuildWNItemCountRows(itemID, isShift, true)
    if not rows then return false end

    local sink = gameTooltipCountSink
    sink.tooltip = tooltip
    local painted = PaintRowsToSink(sink, rows, total)
    sink.tooltip = nil
    if painted then
        RegisterItemCountShiftTooltip(tooltip, itemID)
    end
    return painted
end

--- Mythic keystones share one item template ID; bag/bank counts by itemID are misleading.
--- Show per-character owned keys from PvE cache instead (same source as /wn keys).
local function AppendWNKeystoneLines(tooltip, hyperlink)
    if not tooltip or not tooltip.AddLine or not tooltip.AddDoubleLine then
        return false
    end
    if not WarbandNexus or not WarbandNexus.GetAllCharacters then
        return false
    end

    local parsed = Utilities and Utilities.ParseKeystoneHyperlink and Utilities:ParseKeystoneHyperlink(hyperlink)
    if parsed and parsed.level and parsed.level > 0 then
        local thisName = Utilities and Utilities.ResolveKeystoneDungeonName
            and Utilities:ResolveKeystoneDungeonName(parsed)
            or "Unknown Dungeon"
        tooltip:AddLine(" ")
        local thisFmt = (ns.L and ns.L["TOOLTIP_KEYSTONE_THIS"]) or "This key: +%d %s"
        tooltip:AddLine(string.format(thisFmt, parsed.level, thisName), 1, 0.82, 0, 1)
    end

    local characters = WarbandNexus:GetAllCharacters()
    if not characters or #characters == 0 then return parsed ~= nil end

    local roster = {}
    local seenCanon = {}
    for i = 1, #characters do
        local char = characters[i]
        local charKey = char._key
        local canon = (Utilities and Utilities.GetCanonicalCharacterKey and Utilities:GetCanonicalCharacterKey(charKey))
            or charKey
        if canon and not seenCanon[canon] then
            seenCanon[canon] = true
            local keystone = nil
            -- Keystone-only accessor: GetPvEData hydrated the whole PvE snapshot per roster row on
            -- every keystone tooltip show (2026-10-22).
            if WarbandNexus.GetPvEKeystone then
                keystone = WarbandNexus:GetPvEKeystone(charKey)
            elseif WarbandNexus.GetPvEData then
                local pve = WarbandNexus:GetPvEData(charKey)
                keystone = pve and pve.keystone
            end
            if (not keystone or not keystone.level or keystone.level <= 0) and char.mythicKey then
                keystone = char.mythicKey
            end
            if keystone and keystone.level and keystone.level > 0 then
                local dungeonName = Utilities and Utilities.ResolveKeystoneDungeonName
                    and Utilities:ResolveKeystoneDungeonName(keystone)
                    or (keystone.dungeonName or keystone.name or "Unknown Dungeon")
                roster[#roster + 1] = {
                    name = ns.CharDisplayName(char, "?"),
                    classFile = char.classFile or char.class,
                    level = keystone.level,
                    dungeon = dungeonName,
                }
            end
        end
    end

    if #roster == 0 then return parsed ~= nil end

    table.sort(roster, function(a, b)
        if a.level ~= b.level then return a.level > b.level end
        return (a.name or "") < (b.name or "")
    end)

    tooltip:AddLine(" ")
    tooltip:AddLine((ns.L and ns.L["TOOLTIP_WN_KEYS"]) or "WN Keys", 0.4, 0.8, 1, 1)

    local isShift = IsShiftKeyDown()
    local maxShow = isShift and 999 or 8
    local shown = 0
    for i = 1, #roster do
        if shown >= maxShow then break end
        local row = roster[i]
        local cc = RAID_CLASS_COLORS[row.classFile] or { r = 1, g = 1, b = 1 }
        local keyFmt = (ns.L and ns.L["EA_TOOLTIP_KEYSTONE_FORMAT"]) or "+%d %s"
        tooltip:AddDoubleLine(
            row.name,
            string.format(keyFmt, row.level, row.dungeon),
            cc.r, cc.g, cc.b,
            1, 0.82, 0
        )
        shown = shown + 1
    end
    if not isShift and #roster > maxShow then
        tooltip:AddLine((ns.L and ns.L["TOOLTIP_HOLD_SHIFT"]) or "  Hold [Shift] for full list", 0.5, 0.5, 0.5)
    end
    return true
end

local function InjectItemCountTooltipLines(tooltip, data, itemID, isKeystone, countToken)
    local injected
    if isKeystone then
        injected = AppendWNKeystoneLines(tooltip, data and data.hyperlink)
    else
        injected = AppendWNItemCountLines(tooltip, itemID)
    end
    if injected then
        MarkTooltipInjectionDone(tooltip, countToken)
    end
end

local function ItemTooltipCollectibleOwned(id)
    if not id then return false end
    if PlayerHasToy then
        local okToy, hasToy = pcall(PlayerHasToy, id)
        if okToy and not (issecretvalue and issecretvalue(hasToy)) and hasToy == true then
            return true
        end
    end
    if C_MountJournal and C_MountJournal.GetMountFromItem then
        local ok1, mountID = pcall(C_MountJournal.GetMountFromItem, id)
        if ok1 and not (issecretvalue and issecretvalue(mountID)) and mountID and mountID > 0 then
            local ok2, _, _, _, _, _, _, _, _, _, _, isCollected = pcall(C_MountJournal.GetMountInfoByID, mountID)
            if ok2 and not (issecretvalue and issecretvalue(isCollected)) and isCollected == true then
                return true
            end
        end
    end
    if C_PetJournal and C_PetJournal.GetPetInfoByItemID then
        local ok1, _, _, _, _, _, _, _, _, _, _, _, _, specID = pcall(C_PetJournal.GetPetInfoByItemID, id) -- speciesID is the 13th return (12th = displayID)
        if ok1 and not (issecretvalue and issecretvalue(specID)) and specID and specID > 0 then
            local ok2, numCollected = pcall(C_PetJournal.GetNumCollectedInfo, specID)
            if ok2 and not (issecretvalue and issecretvalue(numCollected)) and numCollected and numCollected > 0 then
                return true
            end
        end
    end
    return false
end

function GT.InitializeGameTooltipHook(service)
    -- Modern TWW API (taint-safe)
    if not TooltipDataProcessor then
        service:Debug("TooltipDataProcessor not available - tooltip injection disabled")
        return
    end

    InstallGameTooltipInjectionClearHooks()

    -- ITEM TOOLTIP — single post-call (counts + planned + container drops)
    -- One TooltipDataProcessor registration avoids triple invocation per hover.
    -- Body is created once here (not per hover); RunGameTooltipInjection passes (tooltip, data).
    local function ItemTooltipPostCallBody(tooltip, data)
        if IsBlizzardWidgetTooltip(tooltip) then return end
        local itemID = ResolveItemTooltipID(data)
        -- dataInstanceID can be secret in Midnight — sanitize before `or`/tostring below.
        local dataInstanceID = SafeTooltipNumber(data and data.dataInstanceID)
        -- One "<dataInstanceID>:<itemID>" suffix per hover, shared by every injection token below (2026-10-22).
        local tokenSuffix = itemID and (tostring(dataInstanceID or 0) .. ":" .. tostring(itemID)) or nil

        -- WN Search counts per character (sync pre-Show; never call Show() here — retriggers rebuild loop)
        if WarbandNexus and WarbandNexus.db and WarbandNexus.db.profile then
            local showTooltipItemCount = WarbandNexus.db.profile.showTooltipItemCount
            if showTooltipItemCount == nil then
                showTooltipItemCount = WarbandNexus.db.profile.showItemCount
            end
            if showTooltipItemCount and tooltip and itemID then
                local isKeystone = Utilities and Utilities.IsKeystoneItemID and Utilities:IsKeystoneItemID(itemID)
                local countToken = (isKeystone and "keystone:" or "counts:") .. tokenSuffix
                if not TooltipInjectionAlreadyDone(tooltip, countToken) then
                    local ok, err = pcall(InjectItemCountTooltipLines, tooltip, data, itemID, isKeystone, countToken)
                    if not ok and WarbandNexus.Debug then
                        WarbandNexus:Debug("[Tooltip] Item count inject error for itemID " .. tostring(itemID) .. ": " .. tostring(err))
                    end
                end
            end
        end

        -- "(Planned)" indicator
        if WarbandNexus and tooltip and tooltip.AddLine and itemID then
            local planned = false
            if WarbandNexus.IsItemPlanned then
                planned = WarbandNexus:IsItemPlanned(nil, itemID)
            end
            -- Journal lookups only while a mount / pet plan exists (2026-10-22): both ran on every
            -- item hover. planCache is built by the IsItemPlanned call above; ids are only set to true.
            local planCache = WarbandNexus.planCache
            local anyMountPlan = not planCache or not planCache.mountIDs or next(planCache.mountIDs) ~= nil
            local anyPetPlan = not planCache or not planCache.petIDs or next(planCache.petIDs) ~= nil
            if not planned and anyMountPlan and WarbandNexus.IsMountPlanned
                and C_MountJournal and C_MountJournal.GetMountFromItem then
                local mountID = C_MountJournal.GetMountFromItem(itemID)
                if not (issecretvalue and issecretvalue(mountID)) and mountID and mountID > 0 then
                    planned = WarbandNexus:IsMountPlanned(mountID)
                end
            end
            if not planned and anyPetPlan and WarbandNexus.IsPetPlanned
                and C_PetJournal and C_PetJournal.GetPetInfoByItemID then
                local _, _, _, _, _, _, _, _, _, _, _, _, specID = C_PetJournal.GetPetInfoByItemID(itemID)
                if not (issecretvalue and issecretvalue(specID)) and specID and specID > 0 then
                    planned = WarbandNexus:IsPetPlanned(specID)
                end
            end

            if planned and not ItemTooltipCollectibleOwned(itemID) then
                local plannedToken = "planned:" .. tokenSuffix
                if not TooltipInjectionAlreadyDone(tooltip, plannedToken) then
                    local plannedWord = (ns.L and ns.L["PLANNED"]) or "Planned"
                    tooltip:AddLine("|cffffcc00(" .. plannedWord .. ")|r")
                    MarkTooltipInjectionDone(tooltip, plannedToken)
                end
            end
        end

        -- Container collectible drops (paragon caches, etc.); Settings > Show Container Contents.
        local dropsProfile = WarbandNexus and WarbandNexus.db and WarbandNexus.db.profile
        local showContainerDrops = not dropsProfile or dropsProfile.showTooltipContainerDrops ~= false
        if showContainerDrops and itemID and (tooltip == GameTooltip or tooltip == ItemRefTooltip) then
            local sourceDB = ns.CollectibleSourceDB
            if sourceDB and sourceDB.containers then
                local containerData = sourceDB.containers[itemID]
                if containerData then
                    local drops = containerData.drops or containerData
                    if drops and type(drops) == "table" and #drops > 0 then
                        local dropsToken = "drops:" .. tokenSuffix
                        if not TooltipInjectionAlreadyDone(tooltip, dropsToken) then
                            InjectCollectibleDropLines(tooltip, drops)
                            MarkTooltipInjectionDone(tooltip, dropsToken)
                        end
                    end
                end
            end
        end

        -- Item ID footer (bottom line)
        if tooltip and tooltip.AddLine and itemID then
            local profile = WarbandNexus and WarbandNexus.db and WarbandNexus.db.profile
            local showItemID = not profile or profile.showTooltipItemID ~= false
            if showItemID then
                local idToken = "itemid:" .. tokenSuffix
                if not TooltipInjectionAlreadyDone(tooltip, idToken) then
                    local TooltipService = ns.TooltipService
                    local idText = TooltipService and TooltipService.FormatItemIDTooltipText
                        and TooltipService:FormatItemIDTooltipText(itemID)
                    if idText then
                        tooltip:AddLine(idText)
                        MarkTooltipInjectionDone(tooltip, idToken)
                    end
                end
            end
        end
    end
    TooltipDataProcessor.AddTooltipPostCall(Enum.TooltipDataType.Item, function(tooltip, data)
        RunGameTooltipInjection(tooltip, data, ItemTooltipPostCallBody)
    end)

    service:Debug("Item tooltip hook initialized (counts + planned + container drops)")
    
    -- UNIT TOOLTIP: Collectible drop info from CollectibleSourceDB
    -- Shows item hyperlinks + collection status + try count on NPCs
    if Enum.TooltipDataType and Enum.TooltipDataType.Unit then
        -- Upvalue WoW APIs used in the hook
        local UnitGUID = UnitGUID
        local strsplit = strsplit
        local tonumber = tonumber

        -- GameObject IDs that WoW sometimes shows with Unit (Creature) tooltip. Do not inject
        -- collectible drops on these (they are objects, not NPCs that drop mounts/pets).
        local UNIT_TOOLTIP_OBJECT_IDS = {
            [209780] = true,  -- Abandoned Restoration Stone (Midnight delve / world object as Unit tooltip)
            [209781] = true,  -- Empowered Restoration Stone (Midnight)
        }
        -- Unit names that are known GameObjects (name-fallback path). Do not show drops.
        local UNIT_TOOLTIP_OBJECT_NAMES = {
            ["Abandoned Restoration Stone"] = true,
            ["Empowered Restoration Stone"] = true,
        }

        -- Runtime name → drops cache (populated from successful GUID lookups)
        local nameDropCache = {}

        -- Runtime name → npcID cache (for lockout quest checking in name-fallback mode)
        local nameNpcIDCache = {}

        -- Localized npcNameIndex: built in the BACKGROUND using a coroutine to prevent
        -- game freezes. The old synchronous approach iterated ALL EJ tiers → instances →
        -- encounters → creatures (thousands of API calls) and froze the game for 10-15 seconds.
        --
        -- ARCHITECTURE:
        -- 1. Initialize immediately with English fallback from CollectibleSourceDB.npcNameIndex
        -- 2. Check SavedVariables cache — if locale + version match, load and SKIP EJ scan
        -- 3. If no cache: start a background coroutine that scans EJ for localized names
        -- 4. After EJ scan completes, save results to cache for future logins
        -- 5. Tooltip handler always has a working index (English until localized names arrive)
        local localizedNpcNameIndex = {}  -- Starts populated with English fallback
        local npcIndexBuildComplete = false  -- true when background coroutine finishes

        -- Immediately populate with English fallback so tooltips work before EJ scan
        local function InitializeEnglishFallback()
            local sourceDB = ns.CollectibleSourceDB
            if sourceDB and sourceDB.npcNameIndex then
                for name, npcIDs in pairs(sourceDB.npcNameIndex) do
                    localizedNpcNameIndex[name] = npcIDs
                end
            end
        end
        InitializeEnglishFallback()

        -- Compute a simple version fingerprint from CollectibleSourceDB.
        -- Changes when encounters or npcNameIndex is modified (addon update).
        local function GetCacheVersion()
            local sourceDB = ns.CollectibleSourceDB
            if not sourceDB then return 0 end
            local count = 0
            if sourceDB.encounters then
                for _ in pairs(sourceDB.encounters) do count = count + 1 end
            end
            if sourceDB.npcNameIndex then
                for _ in pairs(sourceDB.npcNameIndex) do count = count + 1 end
            end
            if sourceDB.npcs then
                for _ in pairs(sourceDB.npcs) do count = count + 1 end
            end
            return count
        end

        -- Try to load cached localized names from SavedVariables.
        -- Returns true if cache was valid and loaded.
        local function TryLoadFromCache()
            local addon = WarbandNexus or _G[ADDON_NAME]
            if not addon or not addon.db or not addon.db.global then return false end

            local cache = addon.db.global.npcNameCache
            if not cache then return false end

            local currentLocale = GetLocale()
            local currentVersion = GetCacheVersion()

            if cache.locale ~= currentLocale or cache.version ~= currentVersion then
                -- Cache is stale (locale changed or DB updated)
                addon.db.global.npcNameCache = nil
                return false
            end

            -- Load cached names into the index
            local loaded = 0
            for name, npcIDs in pairs(cache.names) do
                localizedNpcNameIndex[name] = npcIDs
                loaded = loaded + 1
            end

            npcIndexBuildComplete = true
            if addon.Debug then
                addon:Debug("[Tooltip] NPC name index loaded from cache: %d names (locale: %s)", loaded, currentLocale)
            end
            return true
        end

        -- Save current localized names to SavedVariables cache.
        local function SaveToCache(ejEntries)
            local addon = WarbandNexus or _G[ADDON_NAME]
            if not addon or not addon.db or not addon.db.global then return end

            -- Only save EJ-derived entries (not the English fallback from npcNameIndex)
            local names = {}
            local sourceDB = ns.CollectibleSourceDB
            local englishNames = (sourceDB and sourceDB.npcNameIndex) or {}

            for name, npcIDs in pairs(localizedNpcNameIndex) do
                -- Save ALL names (English + localized) so cache is self-contained
                -- Strip _seen metadata
                local clean = {}
                for i = 1, #npcIDs do
                    clean[i] = npcIDs[i]
                end
                names[name] = clean
            end

            addon.db.global.npcNameCache = {
                locale = GetLocale(),
                version = GetCacheVersion(),
                names = names,
            }

            if addon.Debug then
                local count = 0
                for _ in pairs(names) do count = count + 1 end
                addon:Debug("[Tooltip] NPC name index saved to cache: %d names", count)
            end
        end

        -- EJ SCAN REMOVED: The Encounter Journal scan iterated ~200 instances causing
        -- unavoidable FPS drops (each EJ_SelectInstance triggers WoW internal data loading).
        -- The 94 localized names it produced are NOT worth 6+ seconds of frame spikes.
        --
        -- Coverage without EJ scan:
        -- 1. English fallback names from CollectibleSourceDB.npcNameIndex (always available)
        -- 2. GUID-based method extracts NPC ID directly (works in most cases)
        -- 3. Runtime nameDropCache: populated from successful GUID lookups
        -- 4. ENCOUNTER_LOOT_RECEIVED handler: adds localized boss names at runtime
        -- 5. SavedVariables cache: persists any previously scanned names across sessions
        --
        -- The only gap: non-English client + secret GUID + first time seeing a boss.
        -- This resolves itself after one successful GUID lookup or boss kill.

        -- Load any previously cached names from SavedVariables (from older sessions)
        C_Timer.After(1.5, function()
            TryLoadFromCache()
            npcIndexBuildComplete = true
        end)

        -- Accessor: always returns the index (English fallback until EJ scan completes)
        local function GetLocalizedNpcNameIndex()
            return localizedNpcNameIndex
        end

        -- Unit post-call helpers live outside the hover (2026-10-22): the body used to build four
        -- closures per creature tooltip. Zone entries are memoized per player mapID (`false` = no
        -- entry up the parent chain); CollectibleSourceDB.zones is static, a replaced table resets it.
        local zoneEntryByMapID = {}
        local zoneEntrySource = nil

        -- Helper: Get current zone's drops (if any)
        -- Returns: drops, raresOnly (boolean), hostileOnly (boolean)
        local function GetCurrentZoneDrops(sourceDB)
            local zones = sourceDB.zones
            if not zones then return nil, false, false end
            local rawMapID = C_Map and C_Map.GetBestMapForUnit and C_Map.GetBestMapForUnit("player")
            local startMapID = SafeTooltipNumber(rawMapID)
            if not startMapID or startMapID <= 0 then return nil, false, false end
            if zoneEntrySource ~= zones then
                wipe(zoneEntryByMapID)
                zoneEntrySource = zones
            end
            local zData = zoneEntryByMapID[startMapID]
            if zData == nil then
                zData = false
                local mapID = startMapID
                while mapID and mapID > 0 do
                    if zones[mapID] then
                        zData = zones[mapID]
                        break
                    end
                    local mapInfo = C_Map and C_Map.GetMapInfo and C_Map.GetMapInfo(mapID)
                    mapID = SafeTooltipNumber(mapInfo and mapInfo.parentMapID)
                end
                zoneEntryByMapID[startMapID] = zData
            end
            if not zData then return nil, false, false end
            -- New format: { drops = {...}, raresOnly = true, hostileOnly = true }
            if zData.drops then
                return zData.drops, zData.raresOnly == true, zData.hostileOnly == true
            end
            -- Old format: direct array of drops
            return zData, false, false
        end

        -- Helper: Check if mouseover unit is rare/elite (for raresOnly zones)
        local function IsMouseoverRareOrElite()
            local ok, classification = pcall(UnitClassification, "mouseover")
            if not ok or not classification then return false end
            if issecretvalue and issecretvalue(classification) then return false end
            -- "rare", "rareelite", "worldboss" are rare-quality units
            return classification == "rare" or classification == "rareelite" or classification == "worldboss"
        end

        -- Helper: Check if mouseover unit is attackable (for hostileOnly zones)
        local function IsMouseoverAttackable()
            local ok, canAttack = pcall(UnitCanAttack, "player", "mouseover")
            if ok and not (issecretvalue and issecretvalue(canAttack)) and canAttack and canAttack == true then
                return true
            end
            -- Dead units are no longer attackable; check if it's a lootable corpse
            local okDead, isDead = pcall(UnitIsDead, "mouseover")
            if okDead and not (issecretvalue and issecretvalue(isDead)) and isDead and isDead == true then
                local okReact, reaction = pcall(UnitReaction, "mouseover", "player")
                if okReact and not (issecretvalue and issecretvalue(reaction)) and reaction
                    and type(reaction) == "number" and reaction <= 4 then
                    return true
                end
            end
            return false
        end

        -- In instances, do not show zone-wide drops on unit tooltips (avoids e.g. "Mount"
        -- appearing on objects like Empowered Restoration Stone that use Unit tooltip).
        local function ZoneDropsOutsideInstance(zoneDrops)
            if not zoneDrops or #zoneDrops == 0 then return zoneDrops end
            local inInstance = IsInInstance and IsInInstance()
            if issecretvalue and issecretvalue(inInstance) then inInstance = nil end
            if inInstance then return nil end
            return zoneDrops
        end

        local function UnitTooltipPostCallBody(tooltip, data)
            if IsBlizzardWidgetTooltip(tooltip) then return end

            local sourceDB = ns.CollectibleSourceDB
            if not sourceDB or not sourceDB.npcs then return end

            local drops = nil
            local resolvedNpcID = nil  -- Track NPC ID for lockout quest checking
            local zoneDrops = nil      -- Zone-wide drops to merge

            -- METHOD 1: GUID-based lookup (works outside instances / when not secret)
            local ok, guid = pcall(UnitGUID, "mouseover")
            if ok and not (issecretvalue and issecretvalue(guid)) and guid then
                local unitType, _, _, _, _, rawID = strsplit("-", guid)
                if unitType == "Creature" or unitType == "Vehicle" then
                    local npcID = tonumber(rawID)
                    if npcID then
                        -- Skip known GameObjects that WoW shows as Unit tooltip (e.g. Empowered Restoration Stone)
                        if UNIT_TOOLTIP_OBJECT_IDS[npcID] then
                            drops = nil
                            zoneDrops = nil
                        else
                        drops = sourceDB.npcs[npcID]
                        if drops then resolvedNpcID = npcID end
                        -- Check for zone-wide drops (e.g., Midnight zone rare mounts)
                        local zRaresOnly, zHostileOnly
                        zoneDrops, zRaresOnly, zHostileOnly = GetCurrentZoneDrops(sourceDB)
                        -- If zone is raresOnly, only show on rare/elite units
                        if zoneDrops and zRaresOnly and not IsMouseoverRareOrElite() then
                            zoneDrops = nil
                        end
                        -- If zone is hostileOnly, only show on attackable units (not friendly NPCs/vendors)
                        if zoneDrops and zHostileOnly and not IsMouseoverAttackable() then
                            zoneDrops = nil
                        end
                        -- In instances, never show zone drops on unit tooltip (e.g. Empowered Restoration Stone)
                        zoneDrops = ZoneDropsOutsideInstance(zoneDrops)
                        -- Cache name → drops and name → npcID for future secret-value fallback
                        if drops and #drops > 0 then
                            local ttLeft = _G["GameTooltipTextLeft1"]
                            if ttLeft and ttLeft.GetText then
                                local nm = ttLeft:GetText()
                                if not (issecretvalue and issecretvalue(nm)) and nm and nm ~= "" then
                                    nameDropCache[nm] = drops
                                    nameNpcIDCache[nm] = npcID
                                    -- Also persist to localizedNpcNameIndex for cross-session cache
                                    if not localizedNpcNameIndex[nm] then
                                        localizedNpcNameIndex[nm] = { npcID }
                                    end
                                end
                            end
                        end
                        end
                    end
                end
                -- If no NPC drops and no zone drops, exit early
                if not drops and not zoneDrops then return end
            end

            -- METHOD 2: Name-based fallback (Midnight 12.0 - GUID is secret in instances)
            -- Only enter if we have neither NPC drops nor zone drops from GUID lookup
            if not drops and not zoneDrops then
                -- Read NPC name from multiple sources (Blizzard renders these from secure code)
                local unitName = nil

                -- Try tooltip data lines first (most reliable in Midnight)
                if data and data.lines and data.lines[1] then
                    local lt = data.lines[1].leftText
                    -- Guard: leftText can itself be a secret value in Midnight instances
                    if not (issecretvalue and issecretvalue(lt)) and lt then
                        unitName = lt
                    end
                end

                -- Fallback: read from the tooltip's font string directly
                if not unitName then
                    local textLeft = _G["GameTooltipTextLeft1"]
                    if textLeft and textLeft.GetText then
                        local txt = textLeft:GetText()
                        if not (issecretvalue and issecretvalue(txt)) and txt then
                            unitName = txt
                        end
                    end
                end

                -- If everything is secret, we simply can't identify this NPC — bail out
                if not unitName or unitName == "" then return end
                -- Skip known GameObject names (e.g. Empowered Restoration Stone)
                if UNIT_TOOLTIP_OBJECT_NAMES[unitName] then return end

                -- Check runtime cache first (populated from previous GUID-based lookups)
                drops = nameDropCache[unitName]
                if drops then
                    resolvedNpcID = nameNpcIDCache[unitName]
                end

                -- Check localized npcNameIndex (covers instance bosses, locale-aware)
                if not drops then
                    local npcIDs = GetLocalizedNpcNameIndex()[unitName]
                    if npcIDs then
                        -- Merge drops from all matching NPC IDs
                        local merged = {}
                        local seen = {} -- Dedup by itemID
                        for _, npcID in ipairs(npcIDs) do
                            local npcDrops = sourceDB.npcs[npcID]
                            if npcDrops then
                                for j = 1, #npcDrops do
                                    local d = npcDrops[j]
                                    if not seen[d.itemID] then
                                        seen[d.itemID] = true
                                        merged[#merged + 1] = d
                                    end
                                end
                            end
                        end
                        if #merged > 0 then
                            drops = merged
                            -- Use first NPC ID for lockout checking
                            resolvedNpcID = npcIDs[1]
                        end
                    end
                end

                -- Name-fallback path: we cannot distinguish NPC vs GameObject (e.g. Empowered
                -- Restoration Stone uses Unit tooltip but is an object). Do NOT add zone drops here,
                -- or objects in Harandar etc. would show "Rootstalker Grimlynx / Vibrant Petalwing".
                -- Zone drops are only shown in METHOD 1 when GUID confirms Creature/Vehicle.
                zoneDrops = nil

                if (not drops or #drops == 0) and not zoneDrops then return end
            end

            -- Per-NPC collectible drops: only on hostile/attackable units. Friendly delve objects and
            -- NPCs that use a Creature unit tooltip must not show unrelated mount/pet lines from DB.
            if drops and #drops > 0 and not IsMouseoverAttackable() then
                drops = nil
            end
            if (not drops or #drops == 0) and (not zoneDrops or #zoneDrops == 0) then return end

            -- Merge zone drops with NPC drops (if any)
            local finalDrops = drops
            if zoneDrops and #zoneDrops > 0 then
                if not finalDrops or #finalDrops == 0 then
                    finalDrops = zoneDrops
                else
                    -- Merge: NPC drops first, then zone drops (deduplicated)
                    local merged = {}
                    local seen = {}
                    for i = 1, #finalDrops do
                        local d = finalDrops[i]
                        if not seen[d.itemID] then
                            seen[d.itemID] = true
                            merged[#merged + 1] = d
                        end
                    end
                    for i = 1, #zoneDrops do
                        local d = zoneDrops[i]
                        if not seen[d.itemID] then
                            seen[d.itemID] = true
                            merged[#merged + 1] = d
                        end
                    end
                    finalDrops = merged
                end
            end

            -- Use shared rendering function (pass npcID for lockout checking)
            InjectCollectibleDropLines(tooltip, finalDrops, resolvedNpcID)
        end

        TooltipDataProcessor.AddTooltipPostCall(Enum.TooltipDataType.Unit, function(tooltip, data)
            if tooltip ~= GameTooltip then return end
            RunGameTooltipInjection(tooltip, data, UnitTooltipPostCallBody)
        end)

        -- Expose diagnostic accessors (MUST be inside this scope to access closures)
        service._getLocalizedNpcNameIndex = GetLocalizedNpcNameIndex
        service._isNpcIndexReady = function() return npcIndexBuildComplete end
        -- Force rebuild: resets to English fallback and reloads cache
        service._forceRebuildIndex = function()
            localizedNpcNameIndex = {}
            npcIndexBuildComplete = false
            InitializeEnglishFallback()
            TryLoadFromCache()
            npcIndexBuildComplete = true
            return localizedNpcNameIndex
        end

        -- ENCOUNTER_END feed: Injects localized encounter name into tooltip caches.
        -- Called from TryCounterService when a boss is killed in an instance.
        -- Midnight 12.0+: treat encounterName / encounterID as potentially secret — no ==, no table keys
        -- until cleared (WN-SECURITY-taint). npcIDsOverride allows ID-secret kills to still cache by name
        -- when the name is non-secret.
        service._feedEncounterKill = function(encounterName, encounterID, npcIDsOverride)
            if not encounterName or (issecretvalue and issecretvalue(encounterName)) then return end
            if type(encounterName) ~= "string" or encounterName == "" then return end
            local sourceDB = ns.CollectibleSourceDB
            if not sourceDB then return end

            local encNpcIDs = npcIDsOverride
            if not encNpcIDs or type(encNpcIDs) ~= "table" or #encNpcIDs == 0 then
                if not (issecretvalue and issecretvalue(encounterID)) and encounterID ~= nil then
                    encNpcIDs = sourceDB.encounters and sourceDB.encounters[encounterID]
                end
            end
            if not encNpcIDs or #encNpcIDs == 0 then return end

            -- 1. Populate nameDropCache/nameNpcIDCache (used by METHOD 2 name lookup)
            local merged = {}
            local seen = {}
            local firstNpcID = nil
            for _, npcID in ipairs(encNpcIDs) do
                local npcDrops = sourceDB.npcs and sourceDB.npcs[npcID]
                if npcDrops then
                    if not firstNpcID then firstNpcID = npcID end
                    for j = 1, #npcDrops do
                        local d = npcDrops[j]
                        if not seen[d.itemID] then
                            seen[d.itemID] = true
                            merged[#merged + 1] = d
                        end
                    end
                end
            end

            if #merged > 0 then
                nameDropCache[encounterName] = merged
                nameNpcIDCache[encounterName] = firstNpcID
            end

            -- 2. Also inject into localizedNpcNameIndex if it has been built already
            if localizedNpcNameIndex and not localizedNpcNameIndex[encounterName] then
                local valid = {}
                for _, npcID in ipairs(encNpcIDs) do
                    if sourceDB.npcs and sourceDB.npcs[npcID] then
                        valid[#valid + 1] = npcID
                    end
                end
                if #valid > 0 then
                    localizedNpcNameIndex[encounterName] = valid
                end
            end
        end

        -- Expose cache save for PLAYER_LOGOUT persistence of runtime-discovered names
        WarbandNexus._saveNpcNameCache = function()
            if not localizedNpcNameIndex then return end
            local count = 0
            for _ in pairs(localizedNpcNameIndex) do count = count + 1 end
            if count == 0 then return end
            SaveToCache(0)
        end

        service:Debug("Unit tooltip hook initialized (collectible drops)")
    end

    service:Debug("GameTooltip hook initialized (TooltipDataProcessor)")
end

---Run self-diagnostic on tooltip systems. Called by /wn validate tooltip.
---Verifies localized npcNameIndex, lockout quest integration, and EJ API availability.
function GT.RunDiagnostics(service)
    local results = { passed = true, checks = {} }
    local function addCheck(name, ok, detail)
        results.checks[#results.checks + 1] = { name = name, status = ok, detail = detail }
        if not ok then results.passed = false end
    end

    -- 1. Check EJ API availability
    addCheck("EJ_GetEncounterInfo", EJ_GetEncounterInfo ~= nil, EJ_GetEncounterInfo and "Available" or "MISSING")
    addCheck("EJ_GetCreatureInfo", EJ_GetCreatureInfo ~= nil, EJ_GetCreatureInfo and "Available" or "MISSING")

    -- 2. Check localized npcNameIndex (force rebuild for fresh results)
    local sourceDB = ns.CollectibleSourceDB
    local index
    if service._forceRebuildIndex then
        index = service._forceRebuildIndex()
    elseif service._getLocalizedNpcNameIndex then
        index = service._getLocalizedNpcNameIndex()
    end
    if not index then index = {} end

    local totalNames = 0
    if index then
        for _ in pairs(index) do totalNames = totalNames + 1 end
    end

    -- Count how many names came from EJ vs static English
    local staticCount = 0
    if sourceDB and sourceDB.npcNameIndex then
        for _ in pairs(sourceDB.npcNameIndex) do staticCount = staticCount + 1 end
    end
    local ejNames = totalNames - staticCount
    if ejNames < 0 then ejNames = 0 end

    addCheck("localizedNpcNameIndex", totalNames > 0,
        totalNames .. " names (" .. ejNames .. " from EJ, " .. staticCount .. " static English)")

    -- 4. EJ spot-check: verify the localized index contains a known boss
    -- Check if "The Lich King" (or localized equivalent) is in the index
    -- NPC ID 36597 = The Lich King, should be reachable via encounters table
    local lichKingFound = false
    local lichKingName = nil
    if index then
        for name, npcIDs in pairs(index) do
            for _, npcID in ipairs(npcIDs) do
                if npcID == 36597 then
                    lichKingFound = true
                    lichKingName = name
                    break
                end
            end
            if lichKingFound then break end
        end
    end
    addCheck("EJ spot-check (Lich King npcID=36597)", lichKingFound,
        lichKingFound and ('"' .. lichKingName .. '"') or "Not found in index")

    -- 4. Verify lockoutQuests DB accessible
    local lockoutCount = 0
    if sourceDB and sourceDB.lockoutQuests then
        for _ in pairs(sourceDB.lockoutQuests) do lockoutCount = lockoutCount + 1 end
    end
    addCheck("lockoutQuests DB", lockoutCount > 0, lockoutCount .. " NPC lockout entries")

    -- 5. Check issecretvalue availability
    addCheck("issecretvalue API", issecretvalue ~= nil,
        issecretvalue and "Available (Midnight 12.0)" or "Not available (pre-12.0)")

    -- 6. Check C_Item.GetItemInfo availability
    addCheck("C_Item.GetItemInfo", C_Item and C_Item.GetItemInfo ~= nil,
        (C_Item and C_Item.GetItemInfo) and "Available" or "MISSING — using legacy GetItemInfo")

    -- 7. Check ENCOUNTER_END feed system
    addCheck("ENCOUNTER_END feed", service._feedEncounterKill ~= nil,
        service._feedEncounterKill and "Active — boss kills inject localized names into cache"
            or "NOT active — tooltip hook may not be initialized")

    return results
end

local concentrationHookInstalled = false
local WN_CONCENTRATION_MARKER = (ns.L and ns.L["TOOLTIP_CONCENTRATION_MARKER"]) or "Warband Nexus - Concentration"
local CONCENTRATION_CACHE_TTL = 10
local concentrationCurrencyCache = {
    builtAt = 0,
    idSet = {},
    nameSet = {},
}

local function GetConcentrationCurrencyCache()
    local now = GetTime and GetTime() or 0
    if concentrationCurrencyCache.builtAt > 0 and (now - concentrationCurrencyCache.builtAt) < CONCENTRATION_CACHE_TTL then
        return concentrationCurrencyCache
    end

    local idSet = {}
    local nameSet = {}
    if WarbandNexus and WarbandNexus.db and WarbandNexus.db.global and WarbandNexus.db.global.characters then
        for _, charData in pairs(WarbandNexus.db.global.characters) do
            local concentrationData = charData and charData.concentration
            if concentrationData then
                for _, concData in pairs(concentrationData) do
                    local currencyID = concData and concData.currencyID
                    if type(currencyID) == "number" and currencyID > 0 then
                        idSet[currencyID] = true
                    end
                end
            end
        end
    end

    for currencyID in pairs(idSet) do
        local ok, info = pcall(C_CurrencyInfo.GetCurrencyInfo, currencyID)
        if ok and info and not (issecretvalue and issecretvalue(info.name)) and info.name then
            nameSet[info.name] = true
        end
    end

    concentrationCurrencyCache.builtAt = now
    concentrationCurrencyCache.idSet = idSet
    concentrationCurrencyCache.nameSet = nameSet
    return concentrationCurrencyCache
end

local function IsConcentrationCurrencyID(currencyID)
    if not currencyID then return false end
    local cache = GetConcentrationCurrencyCache()
    return cache.idSet[currencyID] == true
end

-- "<tooltip>TextLeft<i>" global names, built once per tooltip name and line index (2026-10-22):
-- the marker scan concatenated one name per line on every concentration tooltip Show.
local tooltipLeftLineNames = {}
local function GetTooltipLeftLineName(tooltipName, i)
    local names = tooltipLeftLineNames[tooltipName]
    if not names then
        names = {}
        tooltipLeftLineNames[tooltipName] = names
    end
    local lineName = names[i]
    if not lineName then
        lineName = tooltipName .. "TextLeft" .. i
        names[i] = lineName
    end
    return lineName
end

local function HasAlreadyInjected(tooltip)
    local marker = (ns.L and ns.L["TOOLTIP_CONCENTRATION_MARKER"]) or "Warband Nexus - Concentration"
    local numLines = tooltip:NumLines()
    local tooltipName = tooltip:GetName()
    if not tooltipName then return false end
    for i = 2, numLines do
        local line = _G[GetTooltipLeftLineName(tooltipName, i)]
        if line then
            local lineText = line:GetText()
            if not (issecretvalue and issecretvalue(lineText)) and lineText and marker ~= "" and lineText:find(marker, 1, true) then
                return true
            end
        end
    end
    return false
end

local function IsConcentrationTooltip(tooltip)
    local tooltipName = tooltip:GetName()
    if not tooltipName then return false end
    local firstLine = _G[GetTooltipLeftLineName(tooltipName, 1)]
    if not firstLine then return false end
    local text = firstLine:GetText()
    if not text or (issecretvalue and issecretvalue(text)) then return false end
    local stripped = text:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", ""):gsub("|T.-|t", "")
    stripped = stripped:match("^%s*(.-)%s*$")
    if not stripped or stripped == "" then return false end
    local cache = GetConcentrationCurrencyCache()
    if cache.nameSet[stripped] then return true end
    return stripped == "Concentration"
end

-- The actual function that appends concentration data to a visible tooltip
local function AppendConcentrationData(tooltip)
    if not WarbandNexus or not WarbandNexus.GetAllConcentrationData then return end

    local allConc = WarbandNexus:GetAllConcentrationData()
    if not allConc or not next(allConc) then return end

    tooltip:AddLine(" ")
    tooltip:AddLine(WN_CONCENTRATION_MARKER, 0.4, 0.8, 1)

    -- Sort profession names for consistent display
    local profNames = {}
    for profName in pairs(allConc) do
        profNames[#profNames + 1] = profName
    end
    table.sort(profNames)

    for _, profName in ipairs(profNames) do
        local entries = allConc[profName]
        tooltip:AddLine("  " .. profName, 1, 0.82, 0)

        for ei = 1, #entries do
            local entry = entries[ei]
            local cc = RAID_CLASS_COLORS[entry.classFile] or { r = 1, g = 1, b = 1 }
            local charColor = string.format("|cff%02x%02x%02x", cc.r * 255, cc.g * 255, cc.b * 255)
            local timeStr = WarbandNexus:GetConcentrationTimeToFull(entry)
            local estimated = WarbandNexus:GetEstimatedConcentration(entry)
            local isFull = (estimated >= entry.max)

            local valueStr
            if isFull then
                valueStr = "|cff44ff44" .. entry.max .. " / " .. entry.max .. "|r  |cff44ff44" .. ((ns.L and ns.L["TOOLTIP_FULL"]) or "(Full)") .. "|r"
            else
                valueStr = (ns.UI_GetBrightHex and ns.UI_GetBrightHex() or "|cffeeeeee") .. "~" .. estimated .. " / " .. entry.max .. "|r  "
                    .. (ns.UI_GetTextRoleHex and ns.UI_GetTextRoleHex("Muted") or "|cff888888") .. "(" .. timeStr .. ")|r"
            end

            tooltip:AddDoubleLine(
                "    " .. charColor .. entry.charName .. "|r",
                valueStr,
                1, 1, 1, 1, 1, 1
            )
        end
    end

    -- Do not call tooltip:Show() — retriggers widget layout and taints GameTooltip (Midnight).
end

function GT.InstallConcentrationTooltipHook(service)
    if concentrationHookInstalled then return end

    -- Layer 1: TooltipDataProcessor for Currency tooltips (modern API)
    -- Concentration is a currency. When Blizzard calls
    -- GameTooltip:SetCurrencyByID(concentrationCurrencyID), this fires.
    if TooltipDataProcessor and TooltipDataProcessor.AddTooltipPostCall
        and Enum.TooltipDataType and Enum.TooltipDataType.Currency then
        local CURRENCY_TYPE = Enum.TooltipDataType.Currency
        TooltipDataProcessor.AddTooltipPostCall(CURRENCY_TYPE, function(tooltip, data)
            if tooltip ~= GameTooltip then return end
            if ns.Utilities and not ns.Utilities:IsModuleEnabled("professions") then return end
            if not ProfessionsFrame or not ProfessionsFrame:IsShown() then return end
            local currencyID = SafeTooltipNumber(data and data.id)
            if not currencyID or not IsConcentrationCurrencyID(currencyID) then return end
            RunGameTooltipInjection(tooltip, data, function()
                if IsBlizzardWidgetTooltip(tooltip) then return end
                if HasAlreadyInjected(tooltip) then return end

                if WarbandNexus and WarbandNexus.Debug and ns.IsDebugModeEnabled and ns.IsDebugModeEnabled() then
                    WarbandNexus:Debug("[Conc Tooltip] Currency PostCall matched, currencyID=" .. tostring(currencyID))
                end

                pcall(AppendConcentrationData, tooltip)
            end)
        end)
    end

    -- Layer 2: hooksecurefunc(Show) fallback — taint-safe (no HookScript on GameTooltip).
    if hooksecurefunc and GameTooltip then
        hooksecurefunc(GameTooltip, "Show", function(tooltip)
            -- Cheapest gate first (2026-10-22): this runs on every GameTooltip Show in the game.
            if not ProfessionsFrame or not ProfessionsFrame:IsShown() then return end
            if IsBlizzardWidgetTooltip(tooltip) then return end
            if ns.Utilities and not ns.Utilities:IsModuleEnabled("professions") then return end
            if not IsConcentrationTooltip(tooltip) then return end
            if HasAlreadyInjected(tooltip) then return end

            if WarbandNexus and WarbandNexus.Debug then
                WarbandNexus:Debug("[Conc Tooltip] Show fallback matched")
            end

            pcall(AppendConcentrationData, tooltip)
        end)
    end

    concentrationHookInstalled = true
    if service.Debug then
        service:Debug("Concentration tooltip hook installed (TooltipDataProcessor + Show hooksecurefunc)")
    end
end

-- Install the hook immediately at load time — GameTooltip is always available.


function GT.InstallGameTooltipOwnerHook(service, SafeDefer)
    TooltipService = service
    if not service._gameTooltipOwnerHooked and hooksecurefunc and GameTooltip then
        service._gameTooltipOwnerHooked = true
        hooksecurefunc(GameTooltip, "SetOwner", function(tooltip, owner, anchor)
            if tooltip ~= GameTooltip then return end
            if not owner then return end
            if anchor == "ANCHOR_CURSOR" then return end
            -- Never touch a widget-carrying tooltip (map POI / vignette / quest pin): its layout
            -- compares secret numbers, and repositioning it from our (insecure) code taints that
            -- secure layout, which later blows up in GameTooltip_ClearWidgetSet on hide.
            if IsBlizzardWidgetTooltip(tooltip) then return end
            local okCheck, isWN = pcall(GT.IsWarbandNexusOwner, owner)
            if not okCheck or not isWN then return end
            local anch = anchor or "ANCHOR_AUTO"
            -- Always defer placement to a clean execution frame instead of repositioning the shared
            -- GameTooltip synchronously inside Blizzard's secure SetOwner pipeline (avoids taint there).
            SafeDefer(function()
                if IsBlizzardWidgetTooltip(GameTooltip) then return end
                pcall(GT.AdjustGameTooltipForOwner, GameTooltip, owner, anch)
            end)
        end)
    end
end

function GT.Install(service)
    TooltipService = service
    GT.IsBlizzardWidgetTooltip = IsBlizzardWidgetTooltip
    service.PreCacheCollectibleItems = function(s, ...) return GT.PreCacheCollectibleItems(s, ...) end
    service.InitializeGameTooltipHook = function(s, ...) return GT.InitializeGameTooltipHook(s, ...) end
    service.RunDiagnostics = function(s, ...) return GT.RunDiagnostics(s, ...) end
    service.InstallConcentrationTooltipHook = function(s, ...) return GT.InstallConcentrationTooltipHook(s, ...) end
    GT.InstallConcentrationTooltipHook(service)
end

