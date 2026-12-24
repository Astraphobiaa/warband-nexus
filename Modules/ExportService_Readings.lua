--[[
    Warband Nexus - companion export: single readings
    Small readers ExportService.lua uses while it builds its parts, the mark of a failed export, and
    the events that say the warband bank's amount is known. Loaded right after ExportService.lua.
]]

local _, ns = ...
local WarbandNexus = ns.WarbandNexus
local M = ns.ExportService
local Int, Str = M.Int, M.Str

---One time covers both counts, so it is the older one and only dated counts go with it. Rows saved by
---older versions have no times; their 0 can also mean "never read", so only counts above 0 are sent.
---@return number|nil personal, number|nil guild, number|nil measuredAt
function M.ReadOrders(o)
    local personal, guild = Int(o.personalCount), Int(o.guildCount)
    local personalAt, guildAt = Int(o.personalAt), Int(o.guildAt)
    if personalAt or guildAt then
        return personalAt and personal, guildAt and guild,
            math.min(personalAt or guildAt, guildAt or personalAt)
    end
    return personal and personal > 0 and personal or nil, guild and guild > 0 and guild or nil, nil
end

---Item name as the saved link shows it, without the crafting quality mark. The link is the only
---source that needs no server request and works for every character.
function M.ItemName(link)
    link = Str(link)
    local name = link and link:match("|h%[(.*)%]|h")
    return name and Str((name:gsub("|A.-|a", ""):gsub("|T.-|t", ""):gsub("^%s+", ""):gsub("%s+$", "")))
end

---Icon file ID of an item; client data, synchronous. 134400 is the question mark: unknown.
function M.ItemIcon(itemID)
    if not itemID or not (C_Item and C_Item.GetItemIconByID) then return nil end
    local ok, icon = pcall(C_Item.GetItemIconByID, itemID)
    icon = ok and Int(icon) or nil
    return icon and icon > 0 and icon ~= 134400 and icon or nil
end

---The old snapshot stays; the mark says that this logout is not in it. Only file and line are kept: the
---message itself could carry a character name. A good export replaces the whole table, so the mark goes.
function M.MarkFailedExport(now, message)
    local old = _G.WarbandNexusCompanionDB
    if type(old) ~= "table" then old = {} end
    old.exportErrorAt = now
    old.exportError = (Str(message) or ""):match("[%w_]+%.lua:%d+") or "unknown"
    _G.WarbandNexusCompanionDB = old
end

-- Either one means the client has the warband bank's amount, so 0 is a real 0.
local function OnWarbandMoneyEvent()
    if ns.Utilities and ns.Utilities.NoteWarbandMoneyEvent then ns.Utilities:NoteWarbandMoneyEvent() end
end
WarbandNexus.RegisterEvent(M, "ACCOUNT_MONEY", OnWarbandMoneyEvent)
WarbandNexus.RegisterEvent(M, "BANKFRAME_OPENED", OnWarbandMoneyEvent)
