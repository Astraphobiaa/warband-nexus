--[[
    Warband Nexus - Waiting crafting orders (split from ProfessionService.lua, 2026-12-23)

    Stored per expansion (keyed by skillLineID); a count that was never read is nil, not 0:
    {
        personalCount = number|nil,   personalAt = number|nil,   -- time() of the reading
        guildCount    = number|nil,   guildAt    = number|nil,
        lastUpdate    = number,
    }

    Personal: C_CraftingOrders.GetPersonalOrdersInfo() (one entry per profession). The profession may be
    missing from the list; that means 0 only after CRAFTINGORDERS_UPDATE_PERSONAL_ORDER_COUNTS (no
    payload) said that the counts are in the client.
    Guild: no synchronous getter exists (12.1.5 API doc); the count arrives with
    CRAFTINGORDERS_UPDATE_ORDER_COUNT, passed in as guildCountFromEvent.
    Public orders are not kept: the game gives no count for them.

    Loaded after ProfessionService_Readings.lua; publishes on ns.ProfessionServiceShared (PS).
]]

local _, ns = ...

local WarbandNexus = ns.WarbandNexus
local E = ns.Constants.EVENTS
local PS = ns.ProfessionServiceShared

assert(PS and PS.SafeNumber, "ProfessionService_Orders.lua loaded before ProfessionService_Readings.lua - check the TOC")

local SafeNumber = PS.SafeNumber

local personalCountsArrived = false

---@return number|nil count nil when unread
local function ReadPersonalOrderCount()
    if not C_CraftingOrders.GetPersonalOrdersInfo or not C_TradeSkillUI.GetBaseProfessionInfo then return nil end
    local okBase, base = pcall(C_TradeSkillUI.GetBaseProfessionInfo)
    local profession = okBase and type(base) == "table" and SafeNumber(base.profession) or nil
    if not profession then return nil end
    local ok, infos = pcall(C_CraftingOrders.GetPersonalOrdersInfo)
    if not ok or type(infos) ~= "table" then return nil end
    for i = 1, #infos do
        local info = infos[i]
        if type(info) == "table" and SafeNumber(info.profession) == profession then
            return SafeNumber(info.numPersonalOrders)
        end
    end
    return personalCountsArrived and 0 or nil
end

---Collect the order counts of the currently open profession.
function PS.CollectCraftingOrdersData(guildCountFromEvent)
    if not WarbandNexus.db or not C_CraftingOrders or not C_TradeSkillUI then return end
    if PS.IsForeignTradeSkillWindow() then return end

    local charKey = PS.ResolveTrackedCharactersTableKey()
    local charData = charKey and WarbandNexus.db.global.characters and WarbandNexus.db.global.characters[charKey]
    local skillLineID = PS.GetOpenTradeSkillChildSkillLineID()
    if not charData or not skillLineID then return end

    local personalCount = ReadPersonalOrderCount()
    if not personalCount and not guildCountFromEvent then return end

    if not charData.craftingOrders then charData.craftingOrders = {} end
    local prev = charData.craftingOrders[skillLineID] or {}
    local now = time()
    local row = {
        personalCount = personalCount or prev.personalCount,
        personalAt    = personalCount and now or prev.personalAt,
        guildCount    = guildCountFromEvent or prev.guildCount,
        guildAt       = guildCountFromEvent and now or prev.guildAt,
        lastUpdate    = now,
    }
    charData.craftingOrders[skillLineID] = row

    local bucket = PS.EnsureSkillLineBucket(charData, skillLineID, PS.GetOpenBaseProfessionName(), nil)
    if bucket then bucket.orders = row end

    if prev.personalCount ~= row.personalCount or prev.guildCount ~= row.guildCount then
        PS.NotifyCollectorUpdate("orders", E.CRAFTING_ORDERS_UPDATED, charKey)
    end
end

--[[
    Called on CRAFTINGORDERS_UPDATE_ORDER_COUNT (orderType, numOrders): the crafter order page
    publishes its per-type tab counts here. The only source of the guild order count.
]]
function WarbandNexus:OnCraftingOrdersOrderCount(orderType, numOrders)
    if not ns.Utilities:IsModuleEnabled("professions") then return end
    if not PS.IsCurrentCharacterTracked() then return end
    orderType, numOrders = SafeNumber(orderType), SafeNumber(numOrders)
    if not orderType or not numOrders then return end
    local guildType = Enum and Enum.CraftingOrderType and Enum.CraftingOrderType.Guild
    pcall(PS.CollectCraftingOrdersData, (guildType and orderType == guildType) and numOrders or nil)
end

local OrderEvents = {} -- AceEvent listener object

pcall(WarbandNexus.RegisterEvent, OrderEvents, "CRAFTINGORDERS_UPDATE_PERSONAL_ORDER_COUNTS", function()
    personalCountsArrived = true
    if not ns.Utilities:IsModuleEnabled("professions") or not PS.IsCurrentCharacterTracked() then return end
    if PS.IsProfessionTradeWindowReady() then PS.CollectCraftingOrdersData() end
end)
