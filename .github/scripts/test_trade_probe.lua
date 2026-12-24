#!/usr/bin/env lua5.1
--[[
    The trade probe (Modules/TradeProbe*.lua, `/wn tradeprobe`), a temporary reader.

    It must do nothing while it is off, never act in the game, never store a name or a secret value,
    load a mail's text only for auction house mails that are being taken, and keep at most 1500 lines.

    Loads the shipped files over stand-ins for the mailbox and the auction house, and runs the shipped
    command dispatcher. The stand-ins return what Blizzard_MailFrame/MailFrame.lua and the generated
    API documentation describe; what the live game returns is what the probe is there to find out.
]]

local passed, failed = 0, 0
local function check(cond, msg, detail)
    if cond then
        passed = passed + 1
        print("  ok   " .. msg)
    else
        failed = failed + 1
        print("  FAIL " .. msg .. (detail ~= nil and ("  (" .. tostring(detail) .. ")") or ""))
    end
end
local function eq(actual, expected, msg)
    check(actual == expected, msg, "expected " .. tostring(expected) .. ", got " .. tostring(actual))
end

local ROOT = os.getenv("WN_ROOT") or "."
local function LoadFile(rel, ns)
    local fh = assert(io.open(ROOT .. "/" .. rel, "rb"), "missing " .. rel)
    local src = fh:read("*a"):gsub("^\239\187\191", "")
    fh:close()
    assert(loadstring(src, "@" .. rel))("WarbandNexus", ns)
end

-- ── The game ──

local SECRET = setmetatable({}, {
    __concat = function() error("secret value used") end,
    __lt = function() error("secret value used") end,
    __tostring = function() error("secret value used") end,
})
issecretvalue = function(v) return rawequal(v, SECRET) end
wipe = function(t) for k in pairs(t) do t[k] = nil end return t end

local clock, money, inbox, owned, ownedFull = 0, 0, {}, {}, true
time = function() return 1790000000 + clock end
GetTime = function() clock = clock + 1; return clock + 0.123456 end
GetMoney = function() return money end
GetLocale = function() return "enUS" end
GetBuildInfo = function() return "12.1.7", "71586", "Dec 1 2026", 120107 end

AUCTION_SOLD_MAIL_SUBJECT = "Auction successful: %s"
AUCTION_WON_MAIL_SUBJECT = "Auction won: %s"
AUCTION_EXPIRED_MAIL_SUBJECT = "Auction expired: %s"
AUCTION_REMOVED_MAIL_SUBJECT = "Vente annulee : %1$s."

local reads, acts, textReads = 0, {}, {}
local function Reader(fn) return function(...) reads = reads + 1; return fn(...) end end
local function Act(name) return function(...) acts[#acts + 1] = name end end

GetInboxNumItems = Reader(function() return #inbox, #inbox end)
GetInboxHeaderInfo = Reader(function(i)
    local m = inbox[i]
    if not m then return end
    return "icon", nil, m.sender, m.subject, m.money or 0, 0, 29.5, m.items, m.read, nil, nil, m.canReply, nil, m.qty, m.link
end)
GetInboxItem = Reader(function(i, slot)
    local m = inbox[i]
    if m and m.itemID and slot == (m.slot or 1) then return "Hidden Name", m.itemID, 1, m.qty, 1, true, false end
end)
GetInboxInvoiceInfo = Reader(function(i)
    local m = inbox[i]
    local v = m and m.invoice
    if not v or (m.needsText and not m.read) then return end
    return v.type, v.item, v.player, v.bid, v.buyout, v.deposit, v.cut, 0, 0, 0, v.count, v.commerce
end)
GetInboxText = Reader(function(i)
    textReads[#textReads + 1] = i
    inbox[i].read = 1
    return "Dear Hiddenplayer", nil, nil, false, inbox[i].invoice ~= nil, false
end)
TakeInboxMoney = Act("TakeInboxMoney")
TakeInboxItem = Act("TakeInboxItem")
AutoLootMailItem = Act("AutoLootMailItem")
DeleteInboxItem = Act("DeleteInboxItem")

C_Item = { GetItemID = Reader(function(location) return location.itemID end) }
C_EventUtils = { IsEventValid = function(event) return event ~= "AUCTION_MULTISELL_FAILURE" end }
C_AuctionHouse = {
    CalculateItemDeposit = Reader(function() return 15 end),
    CalculateCommodityDeposit = Reader(function(_, _, quantity) return quantity * 2 end),
    GetCancelCost = Reader(function() return 77 end),
    GetOwnedAuctions = Reader(function() return owned end),
    HasFullOwnedAuctionResults = Reader(function() return ownedFull end),
}
for _, name in ipairs({ "PostItem", "ConfirmPostItem", "PostCommodity", "ConfirmPostCommodity", "PlaceBid",
    "StartCommoditiesPurchase", "ConfirmCommoditiesPurchase", "CancelAuction", "QueryOwnedAuctions" }) do
    C_AuctionHouse[name] = Act(name)
end

local hookCount = 0
hooksecurefunc = function(owner, name, fn)
    hookCount = hookCount + 1
    local original = owner[name]
    owner[name] = function(...)
        original(...)
        fn(...)
    end
end

-- ── The addon ──

local db, handlers, printed, WN
local function Login(global)
    handlers, printed = {}, {}
    db = { global = global, profile = {} }
    WN = {
        db = db,
        Print = function(_, text) printed[#printed + 1] = text end,
        GetArgs = function(_, input, count)
            local words = {}
            for word in input:gmatch("%S+") do words[#words + 1] = word end
            return unpack(words, 1, count)
        end,
        RegisterEvent = function(_, event, fn) handlers[event] = fn end,
        UnregisterEvent = function(_, event) handlers[event] = nil end,
    }
    local L = {}
    for line in io.lines(ROOT .. "/Locales/enUS.lua") do
        local key, text = line:match('^L%["(TRADE_PROBE_[%u_]+)"%] = "(.*)"')
        if key then L[key] = text end
    end
    local ns = { WarbandNexus = WN, L = L }
    LoadFile("Modules/TradeProbe.lua", ns)
    LoadFile("Modules/TradeProbe_Mail.lua", ns)
    LoadFile("Modules/TradeProbe_Auctions.lua", ns)
    LoadFile("Modules/CommandService.lua", ns)
    WN.Slash = function(input) ns.CommandService:HandleSlashCommand(WN, input) end
    handlers.PLAYER_ENTERING_WORLD("PLAYER_ENTERING_WORLD", true, false)
end
local function Fire(event, ...) if handlers[event] then handlers[event](event, ...) end end
local function Lines() return db.global.tradeProbe and db.global.tradeProbe.lines or {} end
local function Last() return Lines()[#Lines()] or {} end
local function CountEvents() local n = 0 for _ in pairs(handlers) do n = n + 1 end return n end

---Everything stored, flattened, to look for texts.
local function Strings(value, out)
    out = out or {}
    if type(value) == "table" and not rawequal(value, SECRET) then
        for _, v in pairs(value) do Strings(v, out) end
    elseif type(value) == "string" then
        out[#out + 1] = value
    end
    return out
end
local function HoldsSecret(value)
    if rawequal(value, SECRET) then return true end
    if type(value) ~= "table" then return false end
    for _, v in pairs(value) do if HoldsSecret(v) then return true end end
    return false
end
local function Stored(fragment)
    for _, text in ipairs(Strings(Lines())) do
        if text:find(fragment, 1, true) then return true end
    end
    return false
end

local function SaleMail(bid)
    return { sender = "Auction House", subject = "Auction successful: Hiddenitem", money = bid - 5 + 2, items = nil,
        invoice = { type = "seller", item = "Hiddenitem", player = "Hiddenplayer", bid = bid, buyout = bid,
            deposit = 2, cut = 5, count = 3, commerce = false } }
end
local function PlayerMail()
    return { sender = "Hiddenplayer", subject = "Auction successful: ha", money = 5, canReply = 1 }
end

print("== off ==")
Login({})
local originalTake, originalPost = TakeInboxMoney, C_AuctionHouse.PostItem
inbox = { SaleMail(1000) }
reads = 0
TakeInboxMoney(1)
C_AuctionHouse.PostItem({ itemID = 5 }, 1, 1, nil, 10)
Fire("MAIL_INBOX_UPDATE")
Fire("AUCTION_HOUSE_AUCTION_CREATED", 9)
eq(hookCount, 0, "never switched on: no hook is installed")
eq(CountEvents(), 0, "never switched on: no event is registered")
eq(reads, 0, "never switched on: the game is asked nothing")
eq(db.global.tradeProbe, nil, "never switched on: nothing is stored")
WN.Slash("tradeprobe")
check(printed[#printed]:find("is off: 0 of 1500", 1, true), "the command alone shows the state", printed[#printed])

print("== on ==")
WN.Slash("tradeprobe on")
check(printed[#printed]:find("Trade probe is on", 1, true), "switching on is confirmed")
check(originalTake ~= TakeInboxMoney and originalPost ~= C_AuctionHouse.PostItem, "the calls are hooked")
eq(Last().e, "SESSION", "the first line names the client")
eq(Last().toc, 120107, "with its interface number")
eq(table.concat(Last().missing, ","), "AUCTION_MULTISELL_FAILURE", "an event this client lacks is not registered but listed")
local hooksNow = hookCount
WN.Slash("tradeprobe on")
eq(#Lines(), 1, "switching on twice starts once")

print("== a sale mail, three equal ones ==")
inbox = { SaleMail(1000), SaleMail(1000), SaleMail(1000), PlayerMail() }
for i = 1, 3 do inbox[i].needsText = true end
acts, textReads, money = {}, {}, 500
Fire("PLAYER_MONEY")
eq(#Lines(), 1, "money that moves away from mailbox and auction house is not written")
Fire("MAIL_SHOW")
TakeInboxMoney(1)
local take = Last()
eq(take.c, "TakeInboxMoney", "the call is written")
eq(take.i, 1, "with the place")
eq(take.mail.money, 997, "with the mail's money")
eq(take.mail.sender, true, "a sender was there: true, not who")
eq(take.mail.reply, false, "the mail cannot be answered")
eq(take.kind, "sold", "the kind comes from the subject")
eq(take.equal, 3, "three mails look the same")
eq(take.inv, false, "before the text: no invoice")
eq(take.text.invoice, true, "the text says it is an invoice")
eq(take.inv2.type, "seller", "after the text: the invoice")
eq(take.inv2.bid, 1000, "price of the sale")
eq(take.inv2.cut, 5, "cut")
eq(take.inv2.deposit, 2, "deposit")
eq(take.inv2.count, 3, "units")
eq(take.inv2.party, true, "a buyer was named: true, not who")
eq(take.purse, 500, "the player's money")
eq(#acts, 1, "the game's own call ran once and nothing else was called")

Fire("MAIL_SUCCESS", nil)
eq(Last().e, "MAIL_SUCCESS", "the answer is written")
eq(Last().of, take.n, "and points at its take")
eq(Last().equal, 3, "at the answer all three are still there")
table.remove(inbox, 1)
Fire("MAIL_INBOX_UPDATE")
eq(Last().e, "MAIL_INBOX_UPDATE", "the next update is written")
eq(Last().equal, 2, "now one of three is gone")
eq(Last().same, true, "an equal mail moved into its place")
eq(#textReads, 1, "the text was loaded once, only at the take")
money = 1497
Fire("PLAYER_MONEY")
eq(Last().before, 500, "money before")
eq(Last().purse, 1497, "money after")
local count = #Lines()
Fire("MAIL_INBOX_UPDATE")
eq(#Lines(), count, "a finished take is not followed any longer")

print("== answers out of the usual order ==")
TakeInboxMoney(1)
local first = Last().n
TakeInboxMoney(2)
local second = Last().n
for _ = 1, 5 do Fire("MAIL_INBOX_UPDATE") end
local updates = 0
for _, line in ipairs(Lines()) do if line.of == first and line.e == "MAIL_INBOX_UPDATE" then updates = updates + 1 end end
eq(updates, 3, "at most three updates are written for a take that has no answer")
Fire("MAIL_FAILED", 77)
eq(Last().of, first, "a late answer still finds the oldest take")
eq(Last().item, 77, "with the item number of the failure")
eq(Last().open, 2, "and says that two were waiting")
Fire("MAIL_SUCCESS")
eq(Last().of, second, "the next answer belongs to the next take")
Fire("MAIL_CLOSED")
count = #Lines()
Fire("MAIL_SUCCESS")
eq(#Lines(), count, "an answer without a take (a mail that was sent) is not written")

print("== mails that are none of its business ==")
textReads = {}
inbox = { PlayerMail(), { sender = "Postmaster", subject = "Lost and found", itemID = 9, qty = 1, items = 1, money = 0 }, SaleMail(50) }
TakeInboxMoney(1)
eq(Last().kind, nil, "a player's mail with an auction subject is not an auction mail")
eq(Last().mail.reply, true, "it can be answered")
TakeInboxItem(2, 1)
eq(Last().slot, 1, "attachment slot of the call")
DeleteInboxItem(3)
eq(Last().inv.type, "seller", "a deleted sale mail is described")
eq(#textReads, 0, "no text is loaded for a player's mail, a system mail or a deletion")
inbox = { { subject = "Vente annulee : Hiddenitem.", items = 1, qty = 20, slot = 4, itemID = 210,
    link = "|cff|Hitem:210::::::::80:::::::|h[Hiddenitem]|h|r", money = 0 } }
AutoLootMailItem(1)
eq(Last().kind, "canceled", "a subject with text on both sides and a numbered place holder")
eq(Last().first.id, 210, "first attachment: number")
eq(Last().first.qty, 20, "first attachment: units")
eq(Last().first.slot, 4, "first attachment: slot")
eq(Last().mail.item, 210, "item number from the link")
eq(Last().mail.sender, false, "no sender: false")

print("== auctions ==")
Fire("AUCTION_HOUSE_SHOW")
acts, money = {}, 10000
C_AuctionHouse.PostCommodity({ itemID = 210 }, 2, 200, 45)
local post = Last()
eq(post.c .. post.item .. "/" .. post.duration .. "/" .. post.qty .. "/" .. post.unit .. "/" .. post.deposit,
    "PostCommodity210/2/200/45/400", "a commodity post with its arguments and deposit")
Fire("AUCTION_HOUSE_AUCTION_CREATED", 31)
eq(Last().id, 31, "the auction number")
eq(Last().of, post.n, "after which call")
C_AuctionHouse.PostItem({ itemID = 5 }, 1, 3, nil, 900)
eq(Last().buyout, 900, "an item post with its buyout")
eq(Last().deposit, 15, "and its deposit")
owned = { { auctionID = 31, itemKey = { itemID = 210, itemLevel = 0, itemSuffix = 0, battlePetSpeciesID = 0 },
        itemLink = "Hiddenitem", status = 0, quantity = 200, timeLeftSeconds = 80000, buyoutAmount = 45, bidder = "Hiddenplayer" },
    { auctionID = 8, itemKey = { itemID = 4 }, status = 0, quantity = 1, buyoutAmount = 7 } }
Fire("OWNED_AUCTIONS_UPDATED")
eq(Last().total, 2, "the first list is counted")
eq(#Last().rows, 1, "of it only the auction the probe knows is written")
eq(Last().rows[1].qty, 200, "with its quantity")
count = #Lines()
Fire("OWNED_AUCTIONS_UPDATED")
eq(#Lines(), count, "an unchanged list is not written again")
owned[1].quantity = 50
Fire("OWNED_AUCTIONS_UPDATED")
eq(#Last().rows, 1, "only the changed row")
eq(Last().rows[1].qty, 50, "what is left after a part was sold")
C_AuctionHouse.CancelAuction(31)
eq(Last().cost, 77, "the cancel cost")
eq(Last().owned.qty, 50, "and the auction as it is listed")
Fire("AUCTION_CANCELED", 31)
eq(Last().id, 31, "the canceled number")
table.remove(owned, 1)
ownedFull = false
Fire("OWNED_AUCTIONS_UPDATED")
check(#(Last().gone or {}) == 0, "missing in an incomplete list says nothing")
owned[2] = { auctionID = 12, itemKey = { itemID = 4 }, status = 0, quantity = 1 }
ownedFull = true
Fire("OWNED_AUCTIONS_UPDATED")
table.remove(owned, 2)
Fire("OWNED_AUCTIONS_UPDATED")
eq(Last().gone and Last().gone[1], 12, "missing in a complete list is written")
C_AuctionHouse.PlaceBid(99, 1234)
eq(Last().bid, 1234, "a purchase of an item")
C_AuctionHouse.StartCommoditiesPurchase(210, 100, 40)
C_AuctionHouse.ConfirmCommoditiesPurchase(210, 100)
Fire("COMMODITY_PURCHASED", 210, 100)
eq(Last().qty, 100, "a purchase of a commodity")
Fire("AUCTION_HOUSE_SHOW_FORMATTED_NOTIFICATION", 3, "Hiddenitem sold to Hiddenplayer", 31)
eq(Last().code .. "/" .. Last().id, "3/31", "a notice: its number and the auction, not its text")
eq(table.concat(acts, ","), "PostCommodity,PostItem,CancelAuction,PlaceBid,StartCommoditiesPurchase,ConfirmCommoditiesPurchase",
    "the probe never called anything that acts or queries")

print("== names and secret values ==")
Fire("AUCTION_CANCELED", "Hiddenplayer")
eq(Last().id, nil, "a text where a number belongs is not stored")
inbox = { SaleMail(10) }
inbox[1].invoice.type = "Hiddentype"
TakeInboxMoney(1)
eq(Last().inv2.type, "other", "an unknown invoice type is only called other")
check(not Stored("Hidden"), "no player or item name in any line")
check(not Stored("Auction House") and not Stored("successful") and not Stored("Hitem"), "no sender, subject or link in any line")
inbox = { { sender = SECRET, subject = SECRET, money = SECRET, items = SECRET, canReply = SECRET, qty = SECRET, link = SECRET,
    read = SECRET, itemID = SECRET,
    invoice = { type = SECRET, item = SECRET, player = SECRET, bid = SECRET, buyout = SECRET, deposit = SECRET, cut = SECRET, count = SECRET, commerce = SECRET } } }
money = SECRET
owned = { { auctionID = SECRET, itemKey = SECRET, status = SECRET, quantity = SECRET } }
TakeInboxMoney(1)
eq(Last().c, "TakeInboxMoney", "a mail full of secret values still gives a line")
eq(Last().mail and Last().mail.money, "secret", "that says the value was secret")
eq(Last().purse, "secret", "also for the player's money")
TakeInboxMoney(SECRET)
eq(Last().i, "secret", "a secret place is not used")
Fire("MAIL_SUCCESS", SECRET)
Fire("MAIL_INBOX_UPDATE")
Fire("PLAYER_MONEY")
Fire("OWNED_AUCTIONS_UPDATED")
Fire("AUCTION_CANCELED", SECRET)
C_AuctionHouse.PostItem(SECRET, SECRET, SECRET, SECRET, SECRET)
C_AuctionHouse.CancelAuction(SECRET)
owned = SECRET
Fire("OWNED_AUCTIONS_UPDATED")
check(not HoldsSecret(db.global), "no secret value is stored")
local errors = 0
for _, line in ipairs(Lines()) do if line.e == "PROBE_ERROR" then errors = errors + 1 end end
eq(errors, 0, "and none was used in a way the game forbids")

print("== a failure inside the probe ==")
money, owned, inbox = 1, {}, { SaleMail(10) }
local realHeader = GetInboxHeaderInfo
GetInboxHeaderInfo = function() error("Hiddenplayer broke it") end
check(pcall(TakeInboxMoney, 1), "never reaches the game's call")
eq(Last().e, "PROBE_ERROR", "it is noted")
check(not Stored("Hidden"), "without the error's text")
GetInboxHeaderInfo = realHeader

print("== 80 mails after the auction house ==")
WN.Slash("tradeprobe clear")
C_AuctionHouse.CancelAuction(4711)
local auctionStep = Last().n
for i = 1, 80 do
    inbox = { SaleMail(100 + i) }
    TakeInboxMoney(1)
    for _ = 1, 3 do Fire("MAIL_INBOX_UPDATE") end
    money = money + 97 + i
    Fire("PLAYER_MONEY")
    inbox[1].money = 0
    Fire("MAIL_SUCCESS")
    Fire("MAIL_INBOX_UPDATE")
    DeleteInboxItem(1)
    for _ = 1, 3 do Fire("MAIL_INBOX_UPDATE") end
    inbox = {}
    Fire("MAIL_SUCCESS")
    Fire("MAIL_INBOX_UPDATE")
end
check(#Lines() > 1000, "every take wrote all it can", #Lines())
eq(Lines()[1].n, auctionStep, "the step before them is still there")
eq(db.global.tradeProbe.dropped, nil, "and nothing was dropped")

print("== the limit ==")
for _ = 1, 1600 do C_AuctionHouse.PlaceBid(1, 1) end
eq(#Lines(), 1500, "at most 1500 lines")
eq(Last().bid, 1, "the newest are kept")
eq(Lines()[1].n, Last().n - 1499, "the oldest are dropped")
check(db.global.tradeProbe.dropped > 0, "and it says how many")

print("== off again, reload, clear ==")
WN.Slash("tradeprobe off")
eq(CountEvents(), 0, "off: no event is registered")
reads, count = 0, #Lines()
local newest = Last().n
TakeInboxMoney(1)
C_AuctionHouse.CancelAuction(5)
eq(reads, 0, "off: the installed hooks ask nothing")
eq(Last().n, newest, "off: nothing is written")
eq(#Lines(), count, "off: the lines stay")
WN.Slash("tradeprobe on")
eq(hookCount, hooksNow, "on again: no hook is doubled")
local saved = db.global
Login(saved)
check(CountEvents() > 0, "on before a reload: it goes on by itself")
eq(Last().e, "SESSION", "with a new session line")
eq(Last().n, newest + 2, "and the numbers go on")
WN.Slash("tradeprobe clear")
eq(#Lines(), 0, "clear deletes the lines")
eq(db.global.tradeProbe.on, true, "and leaves it on")
WN.Slash("tradeprobe off")
WN.Slash("tradeprobe clear")
eq(db.global.tradeProbe, nil, "off and cleared leaves nothing in the saved file")

print(string.format("\n%d passed, %d failed", passed, failed))
os.exit(failed == 0 and 0 or 1)
