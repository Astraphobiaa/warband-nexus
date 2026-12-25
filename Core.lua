--[[
    Warband Nexus - Core Module
    Main addon initialization and control logic
    
    A modern and functional Warband management system for World of Warcraft
]]

local ADDON_NAME, ns = ...

---@class WarbandNexus : AceAddon, AceEvent-3.0, AceConsole-3.0, AceHook-3.0, AceTimer-3.0, AceBucket-3.0
local WarbandNexus = LibStub("AceAddon-3.0"):NewAddon(
    ADDON_NAME,
    "AceEvent-3.0",
    "AceConsole-3.0",
    "AceHook-3.0",
    "AceTimer-3.0",
    "AceBucket-3.0"
)

-- Store in namespace for module access
ns.WarbandNexus = WarbandNexus
-- Dev / slash: `_G.WarbandNexus` fallbacks (CharacterService, ChatIntegration, etc.). Gear storage session trace: `/run WarbandNexus:SetGearStorageTrace(true)` -> `/wn profiler trace` buffer (not default chat).
_G.WarbandNexus = WarbandNexus

-- Frame:RegisterEvent raises on an event the client does not know (since 8.0.1), and the error
-- aborts whatever registration batch it was in. WoW Forever (game type camelot/forever, build
-- 1.60.1) ships the Mainline UI without the retail-only systems, so events such as
-- WEEKLY_REWARDS_UPDATE, CHALLENGE_MODE_*, TRAIT_*, DELVES_* and MAJOR_FACTION_RENOWN_LEVEL_CHANGED
-- simply do not exist there. One wrapper covers all ~118 call sites: skip what the client does
-- not have instead of taking the whole login chain down with it.
local _AceRegisterEvent = WarbandNexus.RegisterEvent
ns.UNSUPPORTED_EVENTS = {}
function WarbandNexus:RegisterEvent(event, ...)
    local ok = pcall(_AceRegisterEvent, self, event, ...)
    if not ok then
        ns.UNSUPPORTED_EVENTS[event] = true
        if ns.DebugPrint then
            ns.DebugPrint("|cffffff00[WN]|r event not available on this client: " .. tostring(event))
        end
    end
    return ok
end

-- Localization. ns.L is built from the ns.LOCALES registry (every locale loads there,
-- independent of the game client) so any language can be selected. enUS is the base;
-- OnInitialize merges the chosen language over it after the DB loads. A missing key
-- returns its own name (mimics AceLocale readmetasilent) so a typo never errors on concat.
local L = (ns.LOCALES and ns.LOCALES.enUS) or {}
setmetatable(L, { __index = function(_, key) return key end })
ns.L = L

-- Constants
local WARBAND_TAB_COUNT = 5

-- Warband Bank Bag IDs (13-17, NOT 12!)
-- Guarded: every other Enum read in the addon checks the table first. Forever has no warband
-- bank, so Enum.BagIndex.AccountBankTab_* (or Enum.BagIndex itself) can be missing, and an
-- unguarded index here would stop Core.lua loading at all.
local BAG_INDEX = (type(Enum) == "table" and Enum.BagIndex) or {}
local WARBAND_BAGS = {
    BAG_INDEX.AccountBankTab_1 or 13,
    BAG_INDEX.AccountBankTab_2 or 14,
    BAG_INDEX.AccountBankTab_3 or 15,
    BAG_INDEX.AccountBankTab_4 or 16,
    BAG_INDEX.AccountBankTab_5 or 17,
}

-- Personal Bank Bag IDs
-- Note: NUM_BANKBAGSLOTS is typically 7, plus the main bank slot
local PERSONAL_BANK_BAGS = {}

-- Main bank container (BANK = -1 in most clients)
if Enum.BagIndex.Bank then
    table.insert(PERSONAL_BANK_BAGS, Enum.BagIndex.Bank)
end

-- Bank bag slots (6-11 retail; bag 12 is Warband)
for i = 1, NUM_BANKBAGSLOTS or 7 do
    local bagEnum = Enum.BagIndex["BankBag_" .. i]
    if bagEnum then
        -- Skip bag 12 — Warband first tab uses this slot
        if bagEnum ~= 12 and bagEnum ~= Enum.BagIndex.AccountBankTab_1 then
        table.insert(PERSONAL_BANK_BAGS, bagEnum)
        end
    end
end

-- Fallback: if enums didn't work, use numeric IDs (6-11, NOT 12!)
if #PERSONAL_BANK_BAGS == 0 then
    PERSONAL_BANK_BAGS = { -1, 6, 7, 8, 9, 10, 11 }
end

-- Character bank tabs 7-9 (bags 12-14 on current clients). WoW Forever has more than six bank bags, and
-- items in the later ones were never scanned (2026-12-22). A client without the tab returns 0 slots.
for i = 7, 9 do
    local tabBag = BAG_INDEX["CharacterBankTab_" .. i]
    if tabBag then
        table.insert(PERSONAL_BANK_BAGS, tabBag)
    end
end

-- Character Inventory Bags (0-4 + Reagent Bag)
local INVENTORY_BAGS = {
    Enum.BagIndex.Backpack or 0,
    Enum.BagIndex.Bag_1 or 1,
    Enum.BagIndex.Bag_2 or 2,
    Enum.BagIndex.Bag_3 or 3,
    Enum.BagIndex.Bag_4 or 4,
}

-- Reagent Bag (Enum.BagIndex.ReagentBag or 5)
if Enum.BagIndex.ReagentBag then
    table.insert(INVENTORY_BAGS, Enum.BagIndex.ReagentBag)
end

-- Item Categories for grouping
local ITEM_CATEGORIES = {
    WEAPON = 1,
    ARMOR = 2,
    CONSUMABLE = 3,
    TRADEGOODS = 4,  -- Materials
    RECIPE = 5,
    GEM = 6,
    MISCELLANEOUS = 7,
    QUEST = 8,
    CONTAINER = 9,
    OTHER = 10,
}

-- Export to namespace
ns.WARBAND_BAGS = WARBAND_BAGS
ns.PERSONAL_BANK_BAGS = PERSONAL_BANK_BAGS
ns.INVENTORY_BAGS = INVENTORY_BAGS
ns.WARBAND_TAB_COUNT = WARBAND_TAB_COUNT
ns.ITEM_CATEGORIES = ITEM_CATEGORIES

local time = time

--[[
    Database Defaults
    Profile-based structure for per-character settings
    Global structure for cross-character data (Warband cache)
]]
local defaults = {
    profile = {
        enabled = true,
        -- Interface language. "auto" (default) follows the WoW game client locale; any
        -- locale code (enUS, deDE, ..., trTR) forces that language. All locales load into
        -- ns.LOCALES and the chosen one is merged over the enUS base in OnInitialize.
        languageOverride = "auto",
        minimap = {
            hide = false,
            minimapPos = 220,
            lock = false,
            --- Left click: "toggle" = open/close main window (legacy), or any Easy Access left-click action id (e.g. professions).
            leftClickAction = "toggle",
        },
        
        -- Behavior settings
        debugMode = false,         -- Debug logging (verbose)
        debugVerbose = false,      -- When true, show cache/scan/tooltip logs; when false, only critical debug
        debugTryCounterLoot = false,  -- Loot flow debug only (no rep/currency cache spam)
        debugItemsBagPerf = false,    -- Bag update perf trace (dev: /wn bagdebug after /wn debug on)
        debugItemsBagPerfSpikeMs = 16,
        
        -- Profiler (dev/perf): persisted so /reload keeps measurement + optional dev HUD.
        -- Defaults keep everything off for production installs.
        profilerPersist = {
            measuring = false,
            liveOutput = false,
            frameTracking = false,
            devMode = false,
            tabPerfMonitor = false, -- /wn profiler tabperf on — main-tab switch ms lines (not debugVerbose)
            traceVerbose = false,   -- /wn profiler verbose on — phase splits (GearOpen, profiler START/STOP)
            devWindowVisible = false,
            point = "CENTER",
            relPoint = "CENTER",
            x = 0,
            y = 0,
            width = 400,
            height = 260,
            docked = false,
        },
        
        -- Module toggles (disable to stop API calls for that feature)
        modulesEnabled = {
            items = true,        -- Bank items scanning and display
            storage = true,      -- Cross-character storage browser
            pve = true,          -- Great Vault, M+, Lockouts tracking
            pvp = true,          -- Rated brackets, honor, match history
            currencies = true,   -- Currency tracking
            reputations = true,  -- Reputation tracking
            plans = true,        -- Collection plans and goals
            professions = true,  -- Profession tracking and companion window
            gear = true,         -- Gear management tab
            collections = true,  -- Collections (mounts, pets, toys) tab
            pastExpansions = true, -- Legacy tab (past-expansion progress per character)
            tryCounter = true,   -- Automatic try counter for drop attempts
        },
        
        -- Currency settings
        currencyShowZero = true,  -- Show currencies with 0 quantity
        
        -- Reputation settings
        reputationExpanded = {},  -- Collapse/expand state for reputation headers
        
        -- Display settings
        scrollSpeed = 1.0,         -- Scroll speed multiplier (1.0 = default 28px per step)
        uiScale = 1.0,            -- Global UI scale for the entire addon window (0.6 - 1.5)
        --- "standard" | "compact" --- tighter resize mins + modest default footprints (`API_*` geometry wrappers).
        mainWindowDensity = "standard",
        --- Main window nav: vertical "rail" icon column (left) | horizontal "top" strip (Settings; /reload).
        mainNavLayout = "rail",
        --- Settings tab: in-content category (`SettingsUI_Shell`); not a main-window tab id.
        settingsPanel = "general",

        vaultButton = {
            enabled = true,
            hideUntilMouseover = false,
            hideUntilReady = false,
            showRealmName = false,
            showRewardItemLevel = false,
            showRewardProgress = false,
            showManaflux = false,
            showSummaryOnMouseover = false,
            leftClickAction = "pve",
            includeBountyOnly = false,
            opacity = 1.0,
            columns = {
                raids = true,
                mythicPlus = true,
                world = true,
                bounty = true,
                voidcore = true,
                manaflux = false,
                gildedStash = false,
            },
            display = {
                tooltipVault = true,
                tooltipGold = true,
                tooltipTodo = true,
                tooltipBounty = true,
                tooltipVoidcore = true,
                tooltipGildedStash = false,
                tooltipManaflux = false,
                tooltipKeystone = true,
                tooltipMythicScore = true,
                menuVault = true,
                menuKeystone = true,
                menuMythicScore = false,
            },
            position = {
                point = "CENTER",
                relativePoint = "CENTER",
                x = 600,
                y = 0,
            },
            tablePosition = nil,
        },
        
        -- Theme Colors (RGB 0-1 format) - All calculated from master color
        themeColors = {
            accent = {0.40, 0.20, 0.58},      -- Master theme color (purple)
            accentDark = {0.28, 0.14, 0.41},  -- Darker variation (0.7x)
            border = {0.20, 0.20, 0.25},      -- Desaturated border
            tabActive = {0.20, 0.12, 0.30},   -- Active tab background (0.5x)
            tabHover = {0.24, 0.14, 0.35},    -- Hover tab background (0.6x)
        },
        -- When true, UI accent (and derived tab/border tones) follows the logged-in character's class color; falls back to themeColors.accent if class is unavailable.
        useClassColorAccent = false,
        uiTheme = "modern",  -- "modern" | "classic" — UI chrome family (Settings > Theme)
        themeMode = "dark",  -- "dark" | "light" — Modern surface palette only
        modernColorMode = "dark",  -- last Modern dark/light choice (restored when leaving Classic)
        shellBackgroundOpacity = 1.0,  -- Main window shell fill alpha (0.2-1.0; Settings > Theme)
        showItemCount = true, -- legacy fallback when showTooltipItemCount is nil
        showTooltipItemCount = true,
        showTooltipItemID = true,
        --- Item tooltips: list the collectibles a container can give (owned ones get a checkmark).
        showTooltipContainerDrops = true,
        --- Characters tab: summed gold per section header (last recorded value per character).
        showSectionGoldTotal = true,
        recipeCompanionEnabled = true,
        -- To-Do browse filters (Mounts, Pets, Achievements, …)
        plansShowCompleted = false,
        plansShowPlanned = false,
        --- When set, only this plan ID receives zone/instance reminder triggers (nil = all plans).
        plansReminderFocusPlanID = nil,
        
        -- Gold settings
        goldReserve = 0,           -- Minimum gold to keep when depositing

        -- When true (default), request /played data on login to store per-character time played (Statistics tab).
        -- Disabling avoids the internal RequestTimePlayed() call (no chat spam risk from our request).
        requestPlayedTimeOnLogin = true,
        
        -- Tab filtering (true = ignored)
        ignoredTabs = {
            [1] = false,
            [2] = false,
            [3] = false,
            [4] = false,
            [5] = false,
        },
        
        -- Personal Bank Bag filtering (true = ignored)
        ignoredPersonalBankBags = {},  -- {[bagID] = true/false}
        
        -- Inventory Bag filtering (true = ignored)
        ignoredInventoryBags = {},  -- {[bagID] = true/false}
        
        -- Bank > Warband / All Characters tree expand state (GetStorageTreeExpandState): persisted
        -- per profile so sections the player left open stay open.
        storageExpanded = {
            warband = false,
            personal = false,
            categories = {},
        },
        
        -- Character list sorting preferences
        characterSort = {
            key = "default",  -- "default" = online first, then level desc, name; "manual" = custom order; plus name/class/level/ilvl/gold/realm
            ascending = true, -- reserved / future use
        },
        professionSort = {
            key = "default",
        },
        storageSort = {
            key = "default",
        },
        pastExpansionsSort = {
            key = "default",
        },

        -- User-defined character list sections (Characters + Professions tabs); assignments only apply to tracked non-favorites.
        characterCustomGroups = {},       -- { { id = "cgh1", name = "Raid" }, ... }
        characterGroupAssignments = {},   -- [charKey] = groupId
        characterGroupExpanded = {},      -- [groupId] = bool expanded
        characterSectionFilter = {       -- Which collapsible sections are visible (nil sectionKey = all)
            sectionKey = "all",           -- "all" | "favorites" | "regular" | "untracked" | "group_<id>"
        },
        -- Professions tab: section visibility (separate from Characters so filters do not cross tabs).
        professionSectionFilter = {
            sectionKey = "all",
        },
        -- PvE tab: section visibility (Favorites / custom groups / Characters).
        pveSectionFilter = {
            sectionKey = "all",
        },
        -- PvP tab: section visibility (Favorites / custom groups / Characters).
        pvpSectionFilter = {
            sectionKey = "all",
        },
        -- Legacy tab (Retail): section visibility.
        pastExpansionsSectionFilter = {
            sectionKey = "all",
        },
        -- Legacy single gold-highlight id (migrated into characterFavoriteCustomGroupIds on load).
        characterFavoriteCustomGroupId = nil,
        -- Custom section gold bar highlights: any number of group ids may be set ([groupId] = true).
        characterFavoriteCustomGroupIds = {},
        -- Custom section locks: prevents accidental switching of characters to other sections ([groupId] = true).
        characterLockedCustomGroupIds = {},
        -- Per-character section locks: prevents accidental reassignment of specific characters ([charKey] = true).
        characterLockedAssignments = {},

        -- Profession tab: which expansion to show (strict filter; only that expansion's data)
        professionExpansionFilter = "Midnight",  -- "All", "Midnight", "Khaz Algar", "Dragon Isles", etc.

        -- Profession tab: which data columns are visible (user-toggleable)
        professionVisibleColumns = {
            skill       = true,
            conc        = true,
            recharge    = true,
            knowledge   = true,
            recipes     = true,
            firstCraft  = true,
            uniques     = true,
            treatise    = true,
            weeklyQuest = true,
            treasure    = true,
            gathering   = true,
            catchUp     = true,
            moxie       = true,
            cooldowns   = false,
            equipment   = true,
        },
        -- Profession tab: user column order (toggleable data columns only; nil = built-in default)
        professionColumnOrder = nil,
        -- PvE tab: user column order for inline grid keys (nil = built-in default)
        pveColumnOrder = nil,

        -- PvE list sorting preferences
        pveSort = {
            key = "default",
            ascending = true,
        },
        pvpSort = {
            key = "pvpRating",
            ascending = true,
        },
        -- PvE currency columns: "current" (owned) or "weekly" (earn progress); Shift inverts while held.
        pveCurrencyDisplayMode = "current",
        -- Weekly Vault Tracker column filter (PvE tab); default off — user opts in via checkbox or minimap
        pveVaultTrackerMode = false,

        -- Hide low-level characters on PvE/Gear tabs and Gear character dropdown.
        -- 0 = off, 80 = hide <80, 90 = hide <90. Legacy boolean is kept for backward compatibility.
        hideLowLevelThreshold = 0,
        hideLowLevelCharacters = false,

        -- Notification settings
        notifications = {
            enabled = true,                    -- Master toggle
            showLoginChat = true,              -- Welcome + version hint in chat (SYSTEM group / visible tab)
            hidePlayedTimeInChat = true,       -- ChatFrameUtil + Chattynator.FilterTimePlayed + CHAT_MSG_SYSTEM backup
            showUpdateNotes = true,            -- Show changelog on new version
            showVaultReminder = true,          -- Show vault reminder
            showMailReminder = true,           -- Login toast when mail expires within a week
            showPlanReminderToast = true,      -- Compact toast when a To-Do plan reminder activates
            showLootNotifications = true,      -- Show mount/pet/toy loot notifications
            showMountNotifications = true,     -- Show mount notifications
            showPetNotifications = true,       -- Show pet notifications
            showToyNotifications = true,       -- Show toy notifications
            showTitleNotifications = true,     -- Show title notifications
            showIllusionNotifications = true,  -- Show illusion notifications
            showTrainerSkillNotifications = true, -- WoW Forever: level-up toast when trainer spells / ranks unlock
            showAchievementNotifications = true, -- Show achievement notifications
            showCriteriaProgressNotifications = true, -- Small toast when achievement criteria complete (Progress X/Y + criteria name)
            hideBlizzardAchievementAlert = true, -- Warband achievement popups ON (WN themed); false = Blizzard native alerts only
            showReputationGains = true,        -- Show reputation gain chat messages
            showCurrencyGains = true,          -- Show currency gain chat messages
            popupDuration = 5,                 -- Popup auto-dismiss in seconds (Blizzard default ~5s)
            popupPoint = "TOP",                -- Anchor point on UIParent (TOP, BOTTOM, CENTER, etc.)
            popupX = 0,                        -- X offset from anchor point
            popupY = -100,                     -- Y offset from anchor point
            popupPointCompact = nil,           -- Progress slot: criteria, vault progress, plan reminders (default TOPRIGHT if nil)
            popupXCompact = nil,               -- X for progress slot (see Settings > Notifications)
            popupYCompact = nil,               -- Y for criteria position
            useAlertFramePosition = false,     -- If true, main position = Blizzard AchievementAlertFrame position
            useCriteriaAlertFramePosition = false, -- If true, criteria lane uses Blizzard CriteriaAlertFrame1 position (per-type layout)
            -- When true (default), achievement / criteria / try-counter / reminder share one anchor (popup*). When false, each lane uses its own saved point.
            unifiedToastLayout = true,
            -- Try-counter celebration toasts (full-width popup with attempt subtitle); used when unifiedToastLayout is false
            tryCounterToastPoint = "TOP",
            tryCounterToastX = 0,
            tryCounterToastY = -100,
            --- To-Do reminder toast lane (never uses Blizzard AchievementAlert/CriteriaAlert AddAlert hooks)
            reminderToastPoint = "TOPRIGHT",
            reminderToastX = -42,
            reminderToastY = -172,
            --- Legacy flag: reminder toasts always use the progress/criteria anchor; kept for SavedVariables compatibility.
            reminderToastUseCriteriaLane = true,
            popupGrowth = "AUTO",              -- Growth direction: "AUTO" (smart), "DOWN", "UP"
            screenFlashEffect = true,          -- Screen flash effect on collectible obtained
            tryCounterDropScreenshot = true,   -- Auto Screenshot() on try-tracked collectible drop (mount/pet/toy/illusion)
            autoTryCounter = true,             -- Automatic try counter for NPC/boss/fishing/container drops
            syncTryCountDownToStatistics = false, -- When true, stat-backed try counts may decrease to match GetStatistic totals
            -- On instance entry: [WN-Drops] lines (boss, item link, difficulty color) vs one short hint
            tryCounterInstanceEntryDropLines = true,
            hideTryCounterChat = false,        -- Suppress all try counter chat lines; counting still runs
            -- Sound played when a mount/pet/toy is obtained: celebration | questComplete | compact
            -- | progress | none. Resolved in NotificationManager (ResolveCollectibleSoundID).
            collectibleSound = "celebration",
            -- Playback volume for this addon's own cues, snapped to a rendered level
            -- (ns.COLLECTIBLE_SOUND_VOLUMES). PlaySoundFile has no volume argument, so the
            -- levels are shipped as files; Blizzard kits and sound packs follow the game's
            -- own volume sliders instead.
            collectibleSoundVolume = 100,
            -- Try counter chat routing: loot | dedicated (WN_TRYCOUNTER group) | all_tabs
            tryCounterChatRoute = "loot",
            lastSeenVersion = "0.0.0",         -- Last addon version seen
        },
        
        -- Keybinding (override binding, saved in addon DB)
        toggleKeybind = nil,  -- e.g. "CTRL-SHIFT-N" or nil = unbound
        
        -- Font Management (Resolution-aware scaling)
        fonts = {
            fontFace = "Expressway",  -- LSM key; bundled default font
            scalePreset = "normal",            -- Preset: tiny/small/normal/large/xlarge
            scaleCustom = 1.0,                 -- Custom scale multiplier
            useCustomScale = false,            -- Use custom scale instead of preset
            antiAliasing = "OUTLINE",          -- AA flags: none/OUTLINE/THICKOUTLINE
            usePixelNormalization = true,      -- Enable resolution-aware scaling
            baseSizes = {
                header = 16,    -- Section headers, tab labels
                title = 14,     -- Card titles, character names
                subtitle = 12,  -- Type badges, progress labels
                body = 12,      -- Description text, source info
                small = 10,     -- Requirements, tooltips, fine print
            },
        },
    },
    global = {
        -- Database version for migration tracking (must match Constants.DB_VERSION)
        dataVersion = 1,
        
        -- Centralized Reset Tracking (authoritative server epoch timestamps)
        resets = {
            lastDailyResetEpoch = 0,
            lastWeeklyResetEpoch = 0,
        },

        -- Desktop companion snapshot at logout (ExportService). Account-wide, opt-in. (2026-12-23)
        companionExportEnabled = false,
        
        -- Warband bank cache (SHARED across all characters) - working storage
        warbandBank = {
            items = {},            -- { [bagID] = { [slotID] = itemData } }
            gold = 0,              -- Warband bank gold
            lastScan = 0,          -- Last scan timestamp
        },
        
        -- ========== WARBAND BANK V2 STORAGE (COMPRESSED) ==========
        warbandBankV2 = nil,       -- { compressed, items, metadata }
        warbandBankLastUpdate = 0,
        
        -- ========== CURRENCY-CENTRIC STORAGE (v2) ==========
        -- Metadata stored once per currency, quantities per character
        -- Structure: { [currencyID] = { name, icon, maxQuantity, category, isAccountWide, value/chars } }
        currencies = {},
        currencyHeaders = {},  -- Header structure for UI display
        currencyLastUpdate = 0,
        
        -- ========== REPUTATION-CENTRIC STORAGE (v2) ==========
        -- Metadata stored once per faction, progress per character
        -- Structure: { [factionID] = { name, icon, isMajorFaction, isAccountWide, header, value/chars } }
        reputations = {},
        reputationHeaders = {},  -- Header structure for UI display
        factionMetadata = {},    -- Detailed faction metadata
        reputationLastUpdate = 0,
        
        -- ========== PVE-CENTRIC STORAGE (v2) ==========
        -- Global metadata for dungeons, raids, activities
        pveMetadata = {
            dungeons = {},     -- { [mapID] = { name, texture } }
            raids = {},        -- { [instanceID] = { name, texture } }
            lastUpdate = 0,
        },
        -- Per-character PvE progress
        -- Structure: { [charKey] = { greatVault, lockouts, mythicPlus } }
        pveProgress = {},

        -- Per-character PvP progress and match history (PvPService)
        -- pvpProgress: { [charKey] = { brackets, honor, lastUpdated } }
        -- pvpMatches:  { [charKey] = { lifetime, session, recent } }
        pvpProgress = {},
        pvpMatches = {},
        
        -- ========== ITEMS STORAGE (v2) ==========
        -- Compressed item data for reduced file size
        -- Personal bank items per character (compressed)
        personalBanks = {},  -- { [charKey] = compressed_data }
        personalBanksLastUpdate = 0,
        
        -- All tracked characters (minimal data in v2)
        -- Key: "CharacterName-RealmName"
        -- v2: No longer stores currencies/reputations/pve/personalBank per character
        characters = {},
        
        -- Favorite characters (always shown at top)
        -- Array of "CharacterName-RealmName" keys
        favoriteCharacters = {},
        
        -- ========== PLANS STORAGE ==========
        -- User-selected goals for mounts, pets, toys, recipes
        plans = {},  -- Array of plan objects
        -- Plan structure: { id, type, itemID, mountID/petID/recipeID, name, icon, source, addedAt, notes }
        plansNextID = 1,  -- Auto-increment ID for plans
        
        -- ========== REMINDER SETTINGS ==========
        reminderSettings = {
            enabled = true,
            throttleSeconds = 300,
            -- When true, zone/instance reminders respect throttleSeconds between repeats (default: every entry toasts).
            throttleLocationReminders = false,
        },
        
        -- Window size persistence (wider default so wide tabs e.g. Professions need less horizontal scroll)
        window = {
            width = 920,
            height = 600,
        },
        -- Plans Tracker popup position (floating window)
        plansTracker = {
            point = "CENTER",
            x = 0,
            y = 0,
            width = 380,
            height = 420,
        },

        -- Try counter (mount/pet/toy/illusion) - manual or LOOT_OPENED
        tryCounts = {
            mount = {},
            pet = {},
            toy = {},
            illusion = {},
            -- True after a successful Rarity-style mount scan (informational). Scheduled max-merge
            -- still runs each login while Rarity is loaded; MigrationService can clear this on revision bump.
            legacyMountTrackerSeedComplete = false,
            -- rarityImportBackup: optional [itemID]=attempts (created by Rarity merge / rarityimport; see TryCounterService)
        },
        
        -- ========== TRACK ITEM DB (User overlays on CollectibleSourceDB) ==========
        -- Custom entries added by the user, and built-in entries disabled by the user.
        trackDB = {
            custom = {
                npcs = {},      -- { [npcID] = { { type, itemID, name, [repeatable] }, ... , [statisticIds] } }
                objects = {},   -- { [objectID] = { { type, itemID, name, [repeatable] }, ... } }
            },
            disabled = {},      -- { ["npc:NPCID:ITEMID"] = true, ["object:OBJID:ITEMID"] = true }
        },
        
        -- ========== STATISTICS SNAPSHOTS (Per-character WoW Statistics) ==========
        -- Each character stores their own statistics on login, then we SUM across all.
        -- Key: charKey (e.g. "Charname-Realm"), Value: { [tryKey] = statTotal }
        statisticSnapshots = {},
        characterBankMoneyLogs = {}, -- account-wide: { { timestamp, type, amount, character, classFile }, ... }

        -- Collections tab: newest-first ring buffer of recent WN_COLLECTIBLE_OBTAINED (mount/pet/toy/achievement/…)
        collectionsRecentObtained = {}, -- newest first; pruned to COLLECTIONS_RECENT_RETENTION_SEC (see Constants)
        -- Per-type last time the addon recorded an acquisition (detail panel "Recorded" line; same events as recent strip)
        collectionsLastObtained = {}, -- { mount = { [id]=unix }, pet = {}, toy = {}, achievement = {}, ... }
    },
    char = {
        -- Personal bank cache (per-character)
        personalBank = {
            items = {},
            lastScan = 0,
        },
        lastKnownGold = 0,
        -- Per-character gold management override (nil = use profile settings)
        goldManagement = nil,
        -- Per-character reagent deposit override (nil = use profile settings)
        reagentDeposit = nil,
    },
}

--[[============================================================================
    EXTRACTED FUNCTIONS - See Service Modules:
    → Modules/Utilities.lua: GetCharTotalCopper, GetWarbandBankMoney, GetWarbandBankTotalCopper, IsWarbandBag, IsWarbandBankOpen, GetItemDisplayName, GetPetNameFromTooltip
    → Modules/CharacterService.lua: ConfirmCharacterTracking, IsCharacterTracked, ShowCharacterTrackingConfirmation, IsFavoriteCharacter, ToggleFavoriteCharacter
    → Modules/DebugService.lua: Debug, PrintCharacterList, PrintPvEData, PrintBankDebugInfo, ForceScanWarbandBank, WipeAllData
    → Modules/CommandService.lua: SlashCommand (full routing logic)
    → Modules/DataService.lua: SaveCurrentCharacterData, UpdateCharacterGold, CollectPvEData, GetAllCharacters
    → Modules/UI.lua: RefreshUI, RefreshPvEUI, OpenOptions
    → Modules/MinimapButton.lua: InitializeDataBroker (now InitializeMinimapButton)
============================================================================]]

---C_WowTokenPublic: price arrives asynchronously after UpdateMarketPrice().
function WarbandNexus:OnTokenMarketPriceUpdated()
    local mf = self.UI and self.UI.mainFrame
    if mf and mf:IsShown() and mf.currentTab == "chars" and self.SendMessage then
        -- Only the token card's value line depends on the price: rewrite it in place.
        local CUI = ns.CharactersUI
        if CUI and CUI.RefreshTokenValueInPlace and CUI.RefreshTokenValueInPlace() then return end
        self:SendMessage(ns.Constants.EVENTS.UI_MAIN_REFRESH_REQUESTED, { tab = "chars", skipCooldown = true })
    end
end

--- Bank > Warband / All Characters tree (DrawStorageResults): what the player left open stays open,
--- per profile, like the Currency / Reputation sections (keys are character GUIDs and item
--- categories, stable across sessions). "Reset" only drops the cached reference so the next read
--- re-binds to the active profile (profile switch); it never closes the player's sections.
function WarbandNexus:ResetStorageTreeExpandState()
    self._wnStorageTreeExpanded = nil
end

function WarbandNexus:GetStorageTreeExpandState()
    local e = self._wnStorageTreeExpanded
    if not e then
        local p = self.db and self.db.profile
        if p then
            p.storageExpanded = p.storageExpanded or { personal = false, warband = false, categories = {} }
            e = p.storageExpanded
        else
            e = { personal = false, warband = false, categories = {} }
        end
        self._wnStorageTreeExpanded = e
    end
    if not e.categories then
        e.categories = {}
    end
    return e
end

--[[
    Initialize the addon
    Called when the addon is first loaded
]]
function WarbandNexus:OnInitialize()
    -- Initialize database with defaults
    self.db = LibStub("AceDB-3.0"):New("WarbandNexusDB", defaults, true)

    --[[
        WoW Forever: AceDB keys `db.char` as "<first name> - <GetRealmName()>". First names repeat
        on a realm there ("Elementalist Vhorzen" / "Elementalist Ashford" share one bucket) and
        GetRealmName() has answered "PvE" in some sessions and the full realm in others (one
        character, two buckets). Point the char section at the player GUID instead -- the same
        identity every db.global row uses -- before anything reads db.char (AceDB builds the
        section lazily from db.keys.char). Retail keeps AceDB's own key.
    ]]
    if ns.Constants and ns.Constants.IS_FOREVER_BUILD and self.db.keys and rawget(self.db, "char") == nil then
        local guid = UnitGUID and UnitGUID("player")
        if type(guid) == "string" and not (issecretvalue and issecretvalue(guid)) and guid ~= "" then
            self.db.keys.char = guid
        end
    end

    -- Export db to namespace for FontManager and other modules
    ns.db = self.db

    -- Apply language selection (see defaults.profile.languageOverride). All locales live in
    -- ns.LOCALES, loaded regardless of the game client. "auto" (or unset) follows the client
    -- locale; any other value forces that language. The chosen table is merged over the enUS
    -- base (L) with raw writes (zero-overhead lookups); untranslated keys fall back to English.
    -- Switching requires /reload; the SettingsUI language dropdown reloads on change.
    local langChoice = self.db.profile.languageOverride
    if not langChoice or langChoice == "auto" then
        langChoice = GetLocale() or "enUS"
    end
    local chosenLocale = ns.LOCALES and ns.LOCALES[langChoice]
    if chosenLocale and chosenLocale ~= L then
        for key, value in pairs(chosenLocale) do
            L[key] = value
        end
    end
    -- Nothing reads the registry after this merge (a language switch reloads), so release the other
    -- locales: 12 languages x ~2.4k keys otherwise stayed in memory all session (2026-10-22).
    -- L (the enUS base table, now holding the chosen language) stays referenced as ns.L.
    ns.LOCALES = nil

    -- Restore profiler measurement flags before session decompress so DB path can be timed.
    if ns.Profiler and ns.Profiler.ApplyPersistedSettings then
        ns.Profiler:ApplyPersistedSettings(self.db.profile)
    end
    
    -- Register database callbacks for profile changes
    self.db.RegisterCallback(self, "OnProfileChanged", "OnProfileChanged")
    self.db.RegisterCallback(self, "OnProfileCopied", "OnProfileChanged")
    self.db.RegisterCallback(self, "OnProfileReset", "OnProfileChanged")
    -- Logout flush (2026-10-22): AceDB's own PLAYER_LOGOUT frame runs first and strips defaults right
    -- after firing OnDatabaseShutdown, so flush here; PLAYER_LOGOUT below stays as the fallback.
    self.db.RegisterCallback(self, "OnDatabaseShutdown", "OnPlayerLogout")
    
    -- Single-roof version check (addon / game build / per-cache schema). Cache
    -- invalidation is selective and non-destructive — see MigrationService:CheckVersions.
    -- Must run BEFORE migrations so caches are coherent before any reads.
    if ns.MigrationService then
        ns.MigrationService:CheckVersions(self.db, self)
    end
    
    -- Run all database migrations via MigrationService
    if ns.MigrationService then
        local P = ns.Profiler
        local mLabel = P and P.SliceLabel and P:SliceLabel(P.CAT and P.CAT.DB or "DB", "MigrationService_RunMigrations")
        if P and P.enabled and mLabel then
            P:Start(mLabel)
        end
        local didReset = ns.MigrationService:RunMigrations(self.db)
        if P and P.enabled and mLabel then
            P:Stop(mLabel)
        end
        -- Baseline for re-syncing modules on a profile switch (see ResyncModulesAfterProfileChange).
        self:TrackModuleEnabledState()
        if didReset then
            -- Schema was reset. Block ALL further initialization and reload immediately.
            -- This prevents tracking popups, data scans, and stale cache usage.
            self._pendingSchemaReload = true
            
            -- Re-apply global and char defaults after full schema reset.
            -- AceDB applies defaults to every section when it is created, but the wipe above dropped
            -- them; ResetProfile re-seeds the profile only, so global/char are re-seeded here.
            for k, v in pairs(defaults.global) do
                if self.db.global[k] == nil then
                    if type(v) == "table" then
                        self.db.global[k] = {}
                    else
                        self.db.global[k] = v
                    end
                end
            end
            for k, v in pairs(defaults.char) do
                if self.db.char[k] == nil then
                    if type(v) == "table" then
                        self.db.char[k] = {}
                    else
                        self.db.char[k] = v
                    end
                end
            end
            -- ReloadUI will be triggered from OnEnable after game is fully loaded.
            -- Do NOT return here - let OnInitialize finish so raw event frame is registered.
        end
    else
        self:Print("|cffff0000ERROR: MigrationService not loaded!|r")
    end
    
    -- Ensure trackDB nested structure always exists (safe for existing installs)
    if self.db and self.db.global then
        if not self.db.global.trackDB then self.db.global.trackDB = {} end
        if not self.db.global.trackDB.custom then self.db.global.trackDB.custom = {} end
        if not self.db.global.trackDB.custom.npcs then self.db.global.trackDB.custom.npcs = {} end
        if not self.db.global.trackDB.custom.objects then self.db.global.trackDB.custom.objects = {} end
        if not self.db.global.trackDB.disabled then self.db.global.trackDB.disabled = {} end
        if not self.db.global.statisticSnapshots then self.db.global.statisticSnapshots = {} end
        if not self.db.global.resets then
            self.db.global.resets = {
                lastDailyResetEpoch = 0,
                lastWeeklyResetEpoch = 0,
            }
        end
    end

    -- Collections → Recent: prune stale rows (same tick as migrations is unnecessary; defer slightly).
    if self.PruneCollectionsRecentObtained and C_Timer and C_Timer.After then
        C_Timer.After(0, function()
            if WarbandNexus and WarbandNexus.PruneCollectionsRecentObtained then
                WarbandNexus:PruneCollectionsRecentObtained()
            end
        end)
    elseif self.PruneCollectionsRecentObtained then
        self:PruneCollectionsRecentObtained()
    end
    
    -- ADDON_ACTION_FORBIDDEN: debug log only. Blizzard's popup is left alone: hiding StaticPopups from
    -- our code taints the shared popup frames and hides real taint bugs that must be fixed at the source.
    if not self._actionForbiddenLogInstalled then
        self._actionForbiddenLogInstalled = true
        local forbiddenLogFrame = CreateFrame("Frame")
        forbiddenLogFrame:RegisterEvent("ADDON_ACTION_FORBIDDEN")
        forbiddenLogFrame:SetScript("OnEvent", function(_, _, addonName, blockedFunc)
            if not addonName or (issecretvalue and issecretvalue(addonName)) then return end
            if addonName ~= ADDON_NAME then return end
            local blockedLabel = "<secret>"
            if not (issecretvalue and issecretvalue(blockedFunc)) then
                blockedLabel = tostring(blockedFunc)
            end
            ns.DebugChatPrint("|cff9370DB[WN Taint]|r ADDON_ACTION_FORBIDDEN: " .. blockedLabel)
        end)
    end
    
    -- Initialize configuration (defined in Config.lua)
    self:InitializeConfig()
    
    -- Chat: filters + output routing (CHAT_MSG_SYSTEM played-time echo, rep/currency suppression). See ChatIntegrationService.lua.
    if self.InitializeChatIntegration then
        self:InitializeChatIntegration()
    end
    
    -- WoW Token: GetCurrentMarketPrice() updates asynchronously after UpdateMarketPrice(); refresh Characters tab when price arrives.
    self:RegisterEvent("TOKEN_MARKET_PRICE_UPDATED", "OnTokenMarketPriceUpdated")
    
    -- Setup slash commands
    self:RegisterChatCommand("wn", "SlashCommand")
    self:RegisterChatCommand("warbandnexus", "SlashCommand")

    -- Register PLAYER_LOGOUT for pending-cache flush before AceDB save
    self:RegisterEvent("PLAYER_LOGOUT", "OnPlayerLogout")
    
    -- Register TIME_PLAYED_MSG for played time tracking
    self:RegisterEvent("TIME_PLAYED_MSG", "OnTimePlayedReceived")
    
    -- Initialize minimap button (LibDBIcon) via InitializationService
    if ns.InitializationService then
        ns.InitializationService:InitializeMinimapButton(self)
    end
    
    -- Create hidden button for keybind toggle (override binding target)
    if not _G["WarbandNexusToggleButton"] then
        local btn = CreateFrame("Button", "WarbandNexusToggleButton", UIParent)
        btn:Hide()
        btn:SetScript("OnClick", function()
            if WarbandNexus and WarbandNexus.ToggleMainWindow then
                WarbandNexus:ToggleMainWindow()
            end
        end)
    end
    
    -- Apply saved keybind (override binding)
    self:ApplyToggleKeybind()

    -- Bank aggregate tree: all section headers collapsed until the user expands (session-only state).
    self:ResetStorageTreeExpandState()
end

--- Collapsible section trees: expand state persists per profile; login only
--- clears transient expand-all flags and attaches the profile-backed store.
function WarbandNexus:OnPlayerLoginSectionExpandReset()
    if ns.UI_ResetSessionSectionExpandState then
        ns.UI_ResetSessionSectionExpandState()
    end
end

---Apply (or clear) the toggle keybind from db.profile.toggleKeybind using override binding.
---Safe to call multiple times; clears previous binding first.
function WarbandNexus:ApplyToggleKeybind()
    local btn = _G["WarbandNexusToggleButton"]
    if not btn then return end

    -- Override bindings are protected in combat: ClearOverrideBindings /
    -- SetOverrideBindingClick would be blocked and taint the binding system
    -- (action bars stop updating for the rest of the fight). Defer to
    -- OnCombatEnd instead.
    if InCombatLockdown() then
        self._pendingToggleKeybindApply = true
        return
    end
    self._pendingToggleKeybindApply = nil

    ClearOverrideBindings(btn)

    local key = self.db and self.db.profile and self.db.profile.toggleKeybind
    if key then
        local normalized = tostring(key):upper()
        if normalized == "ESC" or normalized == "ESCAPE" or normalized == "ESCAPEKEY" then
            -- Safety migration: ESC is reserved for game menu / close flows.
            self.db.profile.toggleKeybind = nil
            if self.Print then
                self:Print("|cffff6600" .. ((ns.L and ns.L["KEYBIND_ESC_REMOVED"]) or "Invalid toggle keybind ESC removed. Please pick a different key.") .. "|r")
            end
            return
        end
    end
    if key and key ~= "" and not InCombatLockdown() then
        SetOverrideBindingClick(btn, true, key, "WarbandNexusToggleButton")
    end
end

--[[
    Enable the addon
    Called when the addon becomes enabled
]]
function WarbandNexus:OnEnable()
    -- Apply the persisted theme (accent + light/dark surfaces) now that the DB is
    -- loaded: SharedWidgets builds its palette at file load, before SavedVariables
    -- exist, so light mode would otherwise only apply after a manual re-theme.
    if ns.UI_RefreshColors then
        ns.UI_RefreshColors()
    end
    ns._wnThemeWasClassic = ns.UI_IsClassicMode and ns.UI_IsClassicMode()

    -- If schema reset is pending, block all initialization and ask user to reload.
    -- Taint: ReloadUI() is protected; addon code is tainted (timers, events, OnUpdate).
    -- Only user-initiated execution (button click) can call protected functions.
    -- See: https://warcraft.wiki.gg/wiki/Secure_Execution_and_Tainting
    -- We create a branded dialog with a reload button — click triggers ReloadUI().
    if self._pendingSchemaReload then
        C_Timer.After(2, function()
            -- Prevent duplicate dialogs
            if _G["WarbandNexusSchemaReloadDialog"] and _G["WarbandNexusSchemaReloadDialog"]:IsShown() then
                return
            end

            local COLORS = ns.UI_COLORS or { accent = {0.42, 0.05, 0.85} }
            local FontManager = ns.FontManager

            -- Main dialog frame (matches TrackingConfirmation pattern)
            local dialog = CreateFrame("Frame", "WarbandNexusSchemaReloadDialog", UIParent, "BackdropTemplate")
            dialog:SetSize(420, 200)
            dialog:SetPoint("CENTER", 0, 120)
            dialog:SetMovable(true)
            dialog:EnableMouse(true)

            -- WindowManager: standardized strata/level + ESC + combat hide
            if ns.WindowManager then
                ns.WindowManager:ApplyStrata(dialog, ns.WindowManager.PRIORITY.POPUP)
                ns.WindowManager:Register(dialog, ns.WindowManager.PRIORITY.POPUP)
                ns.WindowManager:InstallESCHandler(dialog)
                ns.WindowManager:InstallDragHandler(dialog, dialog)
            else
                dialog:SetFrameStrata("FULLSCREEN_DIALOG")
                dialog:SetFrameLevel(200)
                dialog:RegisterForDrag("LeftButton")
                dialog:SetScript("OnDragStart", dialog.StartMoving)
                dialog:SetScript("OnDragStop", dialog.StopMovingOrSizing)
            end

            dialog:SetBackdrop({
                bgFile = "Interface\\Buttons\\WHITE8X8",
                edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border",
                tile = false,
                tileSize = 1,
                edgeSize = 32,
                insets = { left = 11, right = 12, top = 12, bottom = 11 }
            })
            dialog:SetBackdropColor(0.05, 0.05, 0.07, 1)
            dialog:SetBackdropBorderColor(COLORS.accent[1], COLORS.accent[2], COLORS.accent[3], 1)

            -- Title
            local titleText = FontManager and FontManager:CreateFontString(dialog, "header", "OVERLAY")
                or dialog:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
            titleText:SetPoint("TOP", 0, -20)
            titleText:SetText("|cff9370DBWarband Nexus|r")

            -- Update icon (atlas)
            local updateIcon = dialog:CreateTexture(nil, "ARTWORK")
            updateIcon:SetSize(32, 32)
            updateIcon:SetPoint("TOP", titleText, "BOTTOM", 0, -12)
            ns.UI_SetIcon(updateIcon, "scroll")

            -- Description
            local descText = FontManager and FontManager:CreateFontString(dialog, "body", "OVERLAY")
                or dialog:CreateFontString(nil, "OVERLAY", "GameFontNormal")
            descText:SetPoint("TOP", updateIcon, "BOTTOM", 0, -10)
            descText:SetWidth(380)
            descText:SetJustifyH("CENTER")
            descText:SetText("|cffffffff" .. ((ns.L and ns.L["DATABASE_UPDATED_MSG"]) or "Database updated to a new version.") .. "|r\n|cffaaaaaa" .. ((ns.L and ns.L["DATABASE_RELOAD_REQUIRED"]) or "A one-time reload is required to apply changes.") .. "|r")

            -- Reload button (accent colored, hover effect)
            local reloadBtn = CreateFrame("Button", nil, dialog, "BackdropTemplate")
            reloadBtn:SetSize(200, 40)
            reloadBtn:SetPoint("BOTTOM", 0, 20)
            reloadBtn:SetBackdrop({
                bgFile = "Interface\\Buttons\\WHITE8X8",
                edgeFile = "Interface\\Buttons\\WHITE8X8",
                tile = false,
                edgeSize = 2,
                insets = { left = 0, right = 0, top = 0, bottom = 0 }
            })
            reloadBtn:SetBackdropColor(COLORS.accent[1] * 0.4, COLORS.accent[2] * 0.4, COLORS.accent[3] * 0.4, 1)
            reloadBtn:SetBackdropBorderColor(COLORS.accent[1], COLORS.accent[2], COLORS.accent[3], 1)

            local btnText = FontManager and FontManager:CreateFontString(reloadBtn, "header", "OVERLAY")
                or reloadBtn:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
            btnText:SetPoint("CENTER")
            btnText:SetText("|cffffffff" .. ((ns.L and ns.L["RELOAD_UI_BUTTON"]) or "Reload UI") .. "|r")

            reloadBtn:SetScript("OnEnter", function(self)
                self:SetBackdropColor(COLORS.accent[1] * 0.6, COLORS.accent[2] * 0.6, COLORS.accent[3] * 0.6, 1)
                self:SetBackdropBorderColor(1, 1, 1, 1)
            end)
            reloadBtn:SetScript("OnLeave", function(self)
                self:SetBackdropColor(COLORS.accent[1] * 0.4, COLORS.accent[2] * 0.4, COLORS.accent[3] * 0.4, 1)
                self:SetBackdropBorderColor(COLORS.accent[1], COLORS.accent[2], COLORS.accent[3], 1)
            end)
            reloadBtn:SetScript("OnClick", function()
                ReloadUI()
            end)

            if ns.UI_RegisterScaledFrame then
                ns.UI_RegisterScaledFrame(dialog)
            elseif ns.UI_ApplyAddonUIScale then
                ns.UI_ApplyAddonUIScale(dialog)
            end

            dialog:Show()
        end)
        return
    end
    
    -- Profiler dev HUD (optional): next frame so layout is stable after /reload.
    if ns.Profiler and ns.Profiler.RestoreUIAfterAddonEnable then
        C_Timer.After(0, function()
            local a = _G.WarbandNexus
            if a and a.db and ns.Profiler and ns.Profiler.RestoreUIAfterAddonEnable then
                ns.Profiler:RestoreUIAfterAddonEnable()
            end
        end)
    end
    
    -- FontManager is now loaded via .toc (no loadfile needed - it's forbidden in WoW)
    
    -- Refresh colors from database on enable
    if ns.UI_RefreshColors then
        ns.UI_RefreshColors()
    end
    
    -- Clean up database (remove duplicates and deprecated storage)
    -- Delayed to ensure SavedVariables are loaded and initial save is done
    if self.CleanupDatabase then
        C_Timer.After(10, function()
            if not self or not self.db or not self.CleanupDatabase then return end
            self:CleanupDatabase()
        end)
    end
    
    -- WN_BAGS_UPDATED UI refresh is handled by UI.lua (SchedulePopulateContent)
    -- Do NOT register here — AceEvent allows only one handler per event per object,
    -- and UI.lua's debounced handler would overwrite this or vice versa.
    
    -- Chat message notifications are handled by ChatMessageService.lua
    -- (WN_REPUTATION_GAINED, WN_CURRENCY_GAINED listeners moved there for maintainability)
    
    -- Register PLAYER_ENTERING_WORLD event for notifications and PvE data collection.
    -- Core is the SOLE AceEvent owner of PLAYER_ENTERING_WORLD / ADDON_LOADED on the addon
    -- object (one handler per event per object) — late modules must use raw frames.
    self:RegisterEvent("PLAYER_ENTERING_WORLD", "OnPlayerEnteringWorld")
    -- PLAYER_LOGIN has already fired by the time OnEnable runs (AceAddon enables on it),
    -- so a registration here can never fire — run the session reset directly instead.
    self:OnPlayerLoginSectionExpandReset()
    
    -- Initialize Chat Message Service (reputation/currency gain notifications)
    C_Timer.After(0.6, function()
        local SafeInit = ns.InitializationService and ns.InitializationService.SafeInit
        if SafeInit then
            SafeInit(function()
                if self and self.InitializeChatMessageService then
                    self:InitializeChatMessageService()
                end
            end, "ChatMessageService")
        else
            if self and self.InitializeChatMessageService then
                self:InitializeChatMessageService()
            end
        end
    end)
    
    -- Initialize Reputation Cache (deferred slightly to avoid OnEnable burst)
    C_Timer.After(1.2, function()
        local SafeInit = ns.InitializationService and ns.InitializationService.SafeInit
        if SafeInit then
            SafeInit(function()
                if ns.ReputationCache then
                    ns.ReputationCache:Initialize()
                end
            end, "ReputationCacheInit")
        else
            if ns.ReputationCache then
                ns.ReputationCache:Initialize()
            end
        end
    end)

    -- Collection events: owned by EventManager (debounced) → CollectionService (handlers)
    -- ACHIEVEMENT_EARNED: owned by CollectionService (OnAchievementEarned)
    -- TRANSMOG_COLLECTION_UPDATED: illusion detection (EventManager -> CollectionService)
    -- NEW_MOUNT_ADDED / NEW_PET_ADDED / NEW_TOY_ADDED: owned by EventManager → CollectionService
    -- Do NOT register here — single-owner pattern prevents duplicate processing
    
    -- Check for addon conflicts immediately on enable (only if bank module enabled)
    -- This runs on both initial login AND /reload
    -- Detect if user re-enabled conflicting addons/modules
    
    -- Session flag to prevent duplicate saves
    self.characterSaved = false
    
    -- BANKFRAME_OPENED/CLOSED: owned by ItemsCacheService (single owner)
    -- BAG_UPDATE_DELAYED: owned by ItemsCacheService (single owner)
    -- PLAYERBANKSLOTS_CHANGED: owned by ItemsCacheService (single owner)
    -- Do NOT register here — prevents duplicate scanning
    
    -- Guild Bank events (GUILDBANKFRAME_OPENED broken since 10.0, use alternative)
    -- GUILDBANKBAGSLOTS_CHANGED fires when guild bank opens/changes
    self:RegisterEvent("GUILDBANKBAGSLOTS_CHANGED", "OnGuildBankUpdate")
    self:RegisterEvent("GUILDBANK_UPDATE_TABS", "OnGuildBankTabsUpdated")
    if self.HookGuildBankTabSelection then
        self:HookGuildBankTabSelection()
    end
    
    -- Hook Guild Bank UI load (Utilities: nil-safe C_AddOns.IsAddOnLoaded)
    local Util = ns.Utilities
    local guildBankUILoaded = Util and Util.CheckAddOnLoaded and Util:CheckAddOnLoaded("Blizzard_GuildBankUI")
    if not guildBankUILoaded then
        self:RegisterEvent("ADDON_LOADED", "OnAddonLoaded")
    else
        -- Already loaded, hook now
        C_Timer.After(0.1, function()
            if self and self.HookGuildBankUI then
                self:HookGuildBankUI()
            end
        end)
    end
    
    self:RegisterEvent("PLAYER_MONEY", "OnMoneyChanged")
    self:RegisterEvent("ACCOUNT_MONEY", "OnMoneyChanged") -- Warband Bank gold changes
    
    -- CURRENCY_DISPLAY_UPDATE: owned by CurrencyCacheService (FIFO queue + drain)
    -- Do NOT register here — single owner prevents duplicate processing
    
    -- M+ completion events moved to PvECacheService (RegisterPvECacheEvents)
    
    -- Combat protection for UI (taint prevention: we only Hide/Show our own frame, no secure frames)
    self:RegisterEvent("PLAYER_REGEN_DISABLED", "OnCombatStart") -- Entering combat
    self:RegisterEvent("PLAYER_REGEN_ENABLED", "OnCombatEnd")  -- Leaving combat
    self:RegisterEvent("UPDATE_PENDING_MAIL", "OnMailUpdated")
    self:RegisterEvent("MAIL_CLOSED", "OnMailUpdated")
    
    -- PvE events managed by EventManager (throttled)
    
    -- BAG_UPDATE: owned by ItemsCacheService (0.5s bucket, single owner)
    -- Collection events: owned by EventManager (debounced)
    
    -- WN_BAGS_UPDATED UI refresh is handled by UI.lua (coalesced with other events)
    -- Do NOT add a duplicate listener here -- it causes double PopulateContent calls
    
    -- Initialize all modules via InitializationService
    -- This manages module startup sequence, timing, and dependencies
    if ns.InitializationService then
        ns.InitializationService:InitializeAllModules(self)
    else
        self:Print("|cffff0000ERROR: InitializationService not loaded!|r")
    end
end

--[[
    Save character data - called once per login
]]
function WarbandNexus:SaveCharacter()
    if self.characterSaved and not self._characterFullSavePending then
        return
    end

    local inCombat = InCombatLockdown and InCombatLockdown()
    if inCombat then
        local success, err = pcall(function()
            self:SaveCurrentCharacterData({ lightOnly = true, bypassCombatDefer = true })
        end)
        if success then
            self.characterSaved = true
            self._characterFullSavePending = true
            if self.ScheduleDeferredCharacterSave then
                self:ScheduleDeferredCharacterSave(true)
            end
        else
            self:Print(string.format((ns.L and ns.L["CHARACTER_SAVE_ERROR_FORMAT"]) or "Error saving character: %s", tostring(err)))
        end
        return
    end
    
    local success, err = pcall(function()
        self:SaveCurrentCharacterData({ bypassCombatDefer = true })
    end)
    
    if success then
        self.characterSaved = true
        self._characterFullSavePending = nil
    else
        self:Print(string.format((ns.L and ns.L["CHARACTER_SAVE_ERROR_FORMAT"]) or "Error saving character: %s", tostring(err)))
    end
end

--[[
    Disable the addon
    Called when the addon becomes disabled
]]
function WarbandNexus:OnDisable()
    -- Unregister all events
    self:UnregisterAllEvents()
    self:UnregisterAllBuckets()
    self._wnEventManagerInitialized = false
end

--[[
    Refresh theme colors in real-time
]]
function WarbandNexus:RefreshTheme()
    local wasClassic = ns._wnThemeWasClassic
    local isClassic = ns.UI_IsClassicMode and ns.UI_IsClassicMode()
    local chromeKindChanged = (wasClassic ~= isClassic)
    ns._wnThemeWasClassic = isClassic

    local mf = _G.WarbandNexusFrame
    if chromeKindChanged and mf then
        if mf._wnRebuildCloseButton then
            mf._wnRebuildCloseButton()
        end
        if mf._wnRebuildNavButtons then
            mf._wnRebuildNavButtons()
        end
        if ns.UI_RefreshMainShellChrome then
            ns.UI_RefreshMainShellChrome(mf)
        end
    end

    -- Refresh colors (handled by SharedWidgets.RefreshColors)
    if ns.UI_RefreshColors then
        ns.UI_RefreshColors()
    end

    -- Full content rebuild when widget class changes (Blizzard vs custom nav/cards).
    if mf and mf:IsShown() and WarbandNexus.PopulateContent then
        if chromeKindChanged or (mf.currentTab == "settings") then
            WarbandNexus:PopulateContent(true)
        end
    end
end

--[[============================================================================
    CHARACTER TRACKING SYSTEM (HYBRID: EVENT-DRIVEN + GUARD-BASED)
============================================================================]]

---Confirm character tracking status and broadcast event
--[[
    Handle PLAYER_LOGOUT: flush pending service writes, then profiler/NPC cache saves.
]]
function WarbandNexus:OnPlayerLogout()
    -- Reached from OnDatabaseShutdown and PLAYER_LOGOUT; flush once per session.
    if self._logoutFlushed then return end
    self._logoutFlushed = true
    if self.FlushCurrencyCacheOnLogout then self:FlushCurrencyCacheOnLogout() end
    if self.FlushItemsCacheOnLogout then self:FlushItemsCacheOnLogout() end
    if self.FlushReputationCacheOnLogout then self:FlushReputationCacheOnLogout() end
    if self.FlushCollectionStoreOnLogout then self:FlushCollectionStoreOnLogout() end
    if self.FlushGearCacheOnLogout then self:FlushGearCacheOnLogout() end
    if self.FlushGuildBankOnLogout then self:FlushGuildBankOnLogout() end
    if self.FlushPlansOnLogout then self:FlushPlansOnLogout() end
    if self.FlushDataServiceOnLogout then self:FlushDataServiceOnLogout() end
    if self.FlushProfessionOnLogout then self:FlushProfessionOnLogout() end
    if self.FlushPvECacheOnLogout then self:FlushPvECacheOnLogout() end
    if self.FlushPvPOnLogout then self:FlushPvPOnLogout() end
    if self.FlushCharacterBankMoneyLogOnLogout then self:FlushCharacterBankMoneyLogOnLogout() end
    -- Companion snapshot reads the tables flushed above; pcall keeps the rest of logout running. (2026-12-21)
    if self.ExportCompanionSnapshotOnLogout then pcall(self.ExportCompanionSnapshotOnLogout, self) end

    self:ResetStorageTreeExpandState()
    if ns.Profiler and ns.Profiler.SavePersistToProfile then
        ns.Profiler:SavePersistToProfile()
    end
    -- Save runtime-discovered NPC names to cache for next session
    if self._saveNpcNameCache then
        self._saveNpcNameCache()
    end
end

---Cancel guild-bank rescan debounce and flush partial in-flight scan state.
function WarbandNexus:FlushGuildBankOnLogout()
    if self._guildBankRescanTimer then
        self:CancelTimer(self._guildBankRescanTimer)
        self._guildBankRescanTimer = nil
    end
    if self.FlushGuildBankScanOnLogout then
        self:FlushGuildBankScanOnLogout()
    end
end

--[[
    Handle profile changes
    Refresh settings when profile is changed/copied/reset
]]
function WarbandNexus:OnProfileChanged()
    -- Profile-scoped one-shot migrations ran at login only for the profile active then (2026-10-22).
    if ns.MigrationService and ns.MigrationService.RunProfileMigrations and self.db then
        ns.MigrationService:RunProfileMigrations(self.db)
    end
    self:ResetStorageTreeExpandState()
    if ns.Profiler and ns.Profiler.ApplyPersistedSettings and self.db and self.db.profile then
        ns.Profiler:ApplyPersistedSettings(self.db.profile)
    end
    self:ResyncModulesAfterProfileChange()
    -- Notification settings are per profile: re-derive which Blizzard alert events stay unregistered.
    if self.ApplyBlizzardAchievementAlertSuppression then
        self:ApplyBlizzardAchievementAlertSuppression()
    end
    if self.SendMessage then
        self:SendMessage(ns.Constants.EVENTS.UI_MAIN_REFRESH_REQUESTED, { skipCooldown = true })
    end
    if ns.Profiler and ns.Profiler.RestoreUIAfterAddonEnable then
        C_Timer.After(0, function()
            local a = _G.WarbandNexus
            if a and a.db and ns.Profiler then
                ns.Profiler:RestoreUIAfterAddonEnable()
            end
        end)
    end
end

--[[
    Slash command handler
    @param input string The command input
]]
--[[============================================================================
    DELEGATE FUNCTIONS - Service Calls
    These wrappers maintain API compatibility while delegating to services
============================================================================]]

function WarbandNexus:SlashCommand(input)
    ns.CommandService:HandleSlashCommand(self, input)
end

function WarbandNexus:PrintCharacterList()
    ns.DebugService:PrintCharacterList(self)
end

function WarbandNexus:PrintPvEData()
    ns.DebugService:PrintPvEData(self)
end

function WarbandNexus:Debug(message, ...)
    if select("#", ...) > 0 then
        message = string.format(message, ...)
    end
    ns.DebugService:Debug(self, message)
end

function WarbandNexus:PrintBankDebugInfo()
    ns.DebugService:PrintBankDebugInfo(self)
end

function WarbandNexus:ForceScanWarbandBank()
    ns.DebugService:ForceScanWarbandBank(self)
end

function WarbandNexus:WipeAllData()
    ns.DebugService:WipeAllData(self)
end

function WarbandNexus:GetItemDisplayName(itemID, itemName, classID)
    return ns.Utilities:GetItemDisplayName(itemID, itemName, classID)
end

function WarbandNexus:GetPetNameFromTooltip(itemID)
    return ns.Utilities:GetPetNameFromTooltip(itemID)
end

--[[============================================================================
    EVENT HANDLERS
============================================================================]]

--[[============================================================================
    EVENT HANDLERS (Continued - Bank Events)
    BANKFRAME_OPENED/CLOSED: owned by ItemsCacheService
    See Modules/ItemsCacheService.lua OnBankOpened() / OnBankClosed()
============================================================================]]

--[[============================================================================
    GUILD BANK HANDLERS (Updated for 10.0+ compatibility)
============================================================================]]

--- Module gate for guild bank scans: consumed by Items (Guild sub-tab), Professions reagent
--- counts and the always-on item-count tooltip.
local function IsGuildBankScanConsumerEnabled(addon)
    local U = ns.Utilities
    if U and U:IsAnyModuleEnabled("items", "storage", "professions") then
        return true
    end
    local db = addon and addon.db
    return db and db.profile and db.profile.showItemCount ~= false or false
end

--- Hook Guild Bank UI for open/close detection
function WarbandNexus:HookGuildBankUI()
    if self.guildBankHooked then return end
    
    -- Hook GuildBankFrame show/hide
    if GuildBankFrame then
        GuildBankFrame:HookScript("OnShow", function()
            WarbandNexus:OnGuildBankOpened()
        end)
        
        GuildBankFrame:HookScript("OnHide", function()
            WarbandNexus:OnGuildBankClosed()
        end)
        
        self.guildBankHooked = true
    end
    if self.HookGuildBankTabSelection then
        self:HookGuildBankTabSelection()
    end
end

--- ADDON_LOADED handler for Guild Bank UI
function WarbandNexus:OnAddonLoaded(event, addonName)
    if addonName == "Blizzard_GuildBankUI" then
        self:HookGuildBankUI()
        self:UnregisterEvent("ADDON_LOADED")
    end
end

--- Guild Bank Update handler (GUILDBANKBAGSLOTS_CHANGED).
--- Core.lua is the single owner of this event; both the GuildBankFrame OnShow hook and
--- the first GUILDBANKBAGSLOTS_CHANGED can announce the open, so OnGuildBankOpened
--- dedupes against its pending +0.5s open scan.
function WarbandNexus:OnGuildBankUpdate()
    if not IsGuildBankScanConsumerEnabled(self) then return end
    -- If bank wasn't open before, this is the open event
    if not self.guildBankIsOpen then
        self:OnGuildBankOpened()
    else
        if self.InvalidateLiveOpenGuildBankSummary then
            self:InvalidateLiveOpenGuildBankSummary()
        end
        -- The +0.5s open scan hasn't run yet and will already capture this change.
        if self._guildBankOpenScanAt and (GetTime() - self._guildBankOpenScanAt) < 0.5 then
            return
        end
        -- Debounce re-scan to batch rapid changes (1.0s window)
        if self._guildBankRescanTimer then
            self:CancelTimer(self._guildBankRescanTimer)
            self._guildBankRescanTimer = nil
        end
        self._guildBankRescanTimer = self:ScheduleTimer("ThrottledGuildBankScan", 1.0)
    end
end

function WarbandNexus:OnGuildBankOpened()
    -- Module gate: also covers the GuildBankFrame OnShow open path (GUILDBANK_UPDATE_TABS bails on guildBankIsOpen).
    if not IsGuildBankScanConsumerEnabled(self) then return end
    -- OnShow hook and the first bag-slots event can both land here within the same open.
    if self.guildBankIsOpen and self._guildBankOpenScanAt and (GetTime() - self._guildBankOpenScanAt) < 0.5 then
        return
    end
    self.guildBankIsOpen = true
    self._guildBankOpenScanAt = GetTime()
    self._guildBankScanAnnouncedThisOpen = false

    -- Item APIs only return data for tabs whose contents were queried from the
    -- server this session; without this, tabs the user never clicks scan empty
    -- and their cached items are lost. Each response fires
    -- GUILDBANKBAGSLOTS_CHANGED / GUILDBANK_UPDATE_TABS, which re-triggers rescan.
    if self.QueryAllViewableGuildBankTabs then
        self:QueryAllViewableGuildBankTabs()
    elseif QueryGuildBankTab and GetNumGuildBankTabs then
        local okN, n = pcall(GetNumGuildBankTabs)
        for i = 1, (okN and n) or 0 do
            local okInfo, _, _, isViewable = pcall(GetGuildBankTabInfo, i)
            if okInfo and isViewable then
                pcall(QueryGuildBankTab, i)
            end
        end
    end

    if self.HookGuildBankTabSelection then
        self:HookGuildBankTabSelection()
    end
    if self.ScheduleGuildBankSettleScans then
        self:ScheduleGuildBankSettleScans()
    end

    -- Scan guild bank
    if self.ScanGuildBank then
        C_Timer.After(0.5, function()
            if WarbandNexus and WarbandNexus.ScanGuildBank then
                local success, errCode = WarbandNexus:ScanGuildBank()
                if not success and errCode ~= "no_viewable_tabs" then
                    WarbandNexus:Print("|cffff6600[" .. ((ns.L and ns.L["ITEMS_GUILD_BANK"]) or "Guild Bank") .. "]|r "
                        .. ((ns.L and ns.L["GUILD_BANK_SCAN_FAILED"]) or "Scan failed (not tracked or no guild access)."))
                end
            end
        end)
    end
end

--- Throttled guild bank re-scan (called via ScheduleTimer)
function WarbandNexus:ThrottledGuildBankScan()
    self._guildBankRescanTimer = nil

    -- Only scan if guild bank is still open
    if not self.guildBankIsOpen then
        return
    end

    -- Perform re-scan
    if self.ScanGuildBank then
        self:ScanGuildBank()
    else
        self:Print("|cffff0000[" .. ((ns.L and ns.L["ITEMS_GUILD_BANK"]) or "Guild Bank") .. "]|r "
            .. ((ns.L and ns.L["GUILD_BANK_SCAN_UNAVAILABLE"]) or "Guild bank scanning is not available."))
    end
end

-- Guild Bank Closed Handler
function WarbandNexus:OnGuildBankClosed()
    local hadPendingRescan = self._guildBankRescanTimer ~= nil
    if self._guildBankRescanTimer then
        self:CancelTimer(self._guildBankRescanTimer)
        self._guildBankRescanTimer = nil
    end
    -- Finish scanning while guild bank APIs are still valid this frame. Starting a new scan here
    -- used to cancel the one in flight, and the new one then bailed on the closed flag, so short
    -- visits never finalized (lastScan / totals / gold) and later tabs were never read.
    if self.FinishGuildBankScanNow and self:FinishGuildBankScanNow() then
        -- in-flight scan drained (it already reads the latest slot data)
    elseif hadPendingRescan and self.ScanGuildBank and self.guildBankIsOpen then
        local started = self:ScanGuildBank()
        if started and self.FinishGuildBankScanNow then
            self:FinishGuildBankScanNow()
        end
    end
    if self.CancelGuildBankSettleScans then
        self:CancelGuildBankSettleScans()
    end
    self._guildBankScanAnnouncedThisOpen = false
    self.guildBankIsOpen = false
    if self.InvalidateLiveOpenGuildBankSummary then
        self:InvalidateLiveOpenGuildBankSummary()
    end
    if self.InvalidateGuildBankScan then
        self:InvalidateGuildBankScan()
    end
end

--[[
    Called when player enters the world (login or reload)
]]
function WarbandNexus:OnPlayerEnteringWorld(event, isInitialLogin, isReloadingUi)
    ns._wnPlayerReloading = isReloadingUi == true
    ns._wnStartupQuietUntil = GetTime() + 15
    ns._wnPlayerInitialLogin = isInitialLogin == true
    -- Character switch at login screen: allow SaveCharacter for the new toon (not only first login of session).
    if isInitialLogin and not isReloadingUi then
        self.characterSaved = false
    end

    -- Class-colored accent may need UnitClass("player") — refresh theme once world is ready (login/reload).
    if (isInitialLogin or isReloadingUi) and self.db and self.db.profile and self.db.profile.useClassColorAccent and ns.UI_RefreshColors then
        ns.UI_RefreshColors()
    end

    -- Cold-cache prefetch anchor (login/reload): equipped metadata prime + staged gear persist — see InitializationService:ScheduleColdCachePrefetchAfterWorldEnter.
    if ns.InitializationService and ns.InitializationService.ScheduleColdCachePrefetchAfterWorldEnter then
        ns.InitializationService:ScheduleColdCachePrefetchAfterWorldEnter(self, isInitialLogin, isReloadingUi)
    end

    -- GUILD TRACKING: Check for guild changes on login (T+0s, high priority)
    -- Character may have been kicked, left guild, or joined new guild while offline
    if isInitialLogin or isReloadingUi then
        local charKey = (ns.CharacterService and ns.CharacterService.ResolveCharactersTableKey and ns.CharacterService:ResolveCharactersTableKey(self))
            or (ns.Utilities.GetCharacterStorageKey and ns.Utilities:GetCharacterStorageKey(self))
            or ns.Utilities:GetCharacterKey()
        local charData = charKey and self.db and self.db.global and self.db.global.characters and self.db.global.characters[charKey]
        
        if charData then
            if self.SyncPlayerGuildMembership then
                local storedGuildName, currentGuildName, ambiguous = self:SyncPlayerGuildMembership()
                if not ambiguous then
                    if not currentGuildName and storedGuildName then
                        self:Print("|cffffcc00" .. ((ns.L and ns.L["GUILD_LEFT"]) or "You are no longer in a guild. Guild Bank tab disabled.") .. "|r")
                    elseif currentGuildName and currentGuildName ~= storedGuildName then
                        self:Print("|cff00ff00" .. string.format((ns.L and ns.L["GUILD_JOINED_FORMAT"]) or "Guild updated: %s", currentGuildName) .. "|r")
                    end
                end
            end
        end
    end
    
    -- Character save at T+2s, login and reload only (zoning PEW must not re-save).
    -- The tracking popup shows at T+2.5s; saving with trackingConfirmed unset here would
    -- permanently skip the popup, so untracked characters only get a minimal-data save.
    -- SaveCharacter is also triggered by InitializationService and ConfirmCharacterTracking;
    -- all three writers are idempotent.
    if isInitialLogin or isReloadingUi then
        C_Timer.After(2, function()
            if not self.db or not self.db.global then return end
            local charKey = (ns.CharacterService and ns.CharacterService.ResolveCharactersTableKey and ns.CharacterService:ResolveCharactersTableKey(self))
                or (ns.Utilities.GetCharacterStorageKey and ns.Utilities:GetCharacterStorageKey(self))
                or ns.Utilities:GetCharacterKey()
            local charData = charKey and self.db.global.characters and self.db.global.characters[charKey]
            if charData and charData.trackingConfirmed then
                -- Light save at T+2; full PvE/prof/stats pass deferred past startup storm (~T+12+).
                local ok, err = pcall(function()
                    if self.SaveCurrentCharacterData then
                        self:SaveCurrentCharacterData({
                            lightOnly = true,
                            bypassCombatDefer = true,
                            profilerSliceName = "SaveCurrentCharacterData [login-light]",
                        })
                    end
                end)
                if ok then
                    self.characterSaved = true
                    self._characterFullSavePending = true
                    C_Timer.After(12, function()
                        if self.IsCharacterRowPersistedWarm and self:IsCharacterRowPersistedWarm() then
                            self._characterFullSavePending = nil
                            return
                        end
                        if self.ScheduleDeferredCharacterSave then
                            self:ScheduleDeferredCharacterSave(true)
                        end
                    end)
                elseif self.Print then
                    self:Print(string.format((ns.L and ns.L["CHARACTER_SAVE_ERROR_FORMAT"]) or "Error saving character: %s", tostring(err)))
                end
            elseif not (isInitialLogin and ns.CharacterService and ns.CharacterService:IsCharacterTracked(self)) then
                -- Untracked characters: keep level/gold/class fresh for the Characters tab.
                if self.SaveMinimalCharacterData then
                    self:SaveMinimalCharacterData()
                end
            end
        end)
    end

    -- Run on BOTH initial login AND reload.
    -- PRIORITY TIERS (Core handles game data collection after DataServices):
    --   DataServices (T+0.5..3s): handled by InitializationService
    --   Core P0 (T+4s):   Lightweight resets + profession basics (batched, <3ms)
    --   Core P1 (T+5s):   Expansion professions (moderate)
    --   Core P2 (T+5.5s): PvE data refresh (needs PvECache from T+2.2s)
    --   Core P2.5 (T+9s): Profession knowledge warmup (staggered past TryCounter init)
    --   Core P3 (T+6.5s): Plan tracking (initial login only, low priority)
    if isInitialLogin or isReloadingUi then
        local isTracked = ns.CharacterService and ns.CharacterService:IsCharacterTracked(self)
        self._coreStartupPhasesPending = true

        -- Only register tracked-character loading operations if actually tracked.
        -- Account-wide ops (collections, try counts) always run regardless.
        local LT = ns.LoadingTracker
        if isTracked then
            if LT then
                LT:Register("professions", (ns.L and ns.L["LT_PROFESSIONS"]) or "Professions")
                LT:Register("pve", (ns.L and ns.L["LT_PVE_DATA"]) or "PvE Data")
            end
        end
        
        -- Core P0 (T+4s): Lightweight resets (always) + character-specific data (tracked only)
        C_Timer.After(4, function()
            if ns.ResetService and ns.ResetService.CheckAndTriggerResets then
                ns.ResetService:CheckAndTriggerResets("login")
            end
            if self and self.CheckWeeklyReset then self:CheckWeeklyReset() end
            if self and self.CheckRecurringPlanResets then self:CheckRecurringPlanResets() end
            if self and self.UpdateProfessionData then
                self:UpdateProfessionData()
            end

            -- Character-specific: skip for untracked characters
            local tracked = ns.CharacterService and ns.CharacterService:IsCharacterTracked(self)
            if tracked then
                if self.db and self.db.profile and self.db.profile.requestPlayedTimeOnLogin ~= false then
                    if self.RequestPlayedTime then self:RequestPlayedTime() end
                end
                local P = ns.Profiler
                local lab = P and P.SliceLabel and P:SliceLabel(P.CAT.SVC, "CollectConcentration")
                if P and P.enabled and lab then P:Start(lab) end
                if self and self.CollectConcentrationOnLogin then
                    self:CollectConcentrationOnLogin()
                end
                if P and P.enabled and lab then P:Stop(lab) end
                lab = P and P.SliceLabel and P:SliceLabel(P.CAT.SVC, "CollectEquipment")
                if P and P.enabled and lab then P:Start(lab) end
                if self and self.CollectEquipmentOnLogin then
                    self:CollectEquipmentOnLogin()
                end
                if P and P.enabled and lab then P:Stop(lab) end
            end
        end)
        
        -- Core P1 (T+5s): Expansion sub-profession data (tracked only) + knowledge reset sweep
        C_Timer.After(5, function()
            local P = ns.Profiler
            local labK = P and P.SliceLabel and P:SliceLabel(P.CAT.SVC, "CollectMidnightKnowledge")
            if P and P.enabled and labK then P:Start(labK) end
            if self and self.CollectMidnightKnowledgeOnLogin then
                self:CollectMidnightKnowledgeOnLogin()
            end
            if P and P.enabled and labK then P:Stop(labK) end

            local tracked = ns.CharacterService and ns.CharacterService:IsCharacterTracked(self)
            if tracked then
                local lab = P and P.SliceLabel and P:SliceLabel(P.CAT.SVC, "CollectExpansionProfessions")
                if P and P.enabled and lab then P:Start(lab) end
                if self and self.CollectExpansionProfessionsOnLogin
                    and not (self.IsExpansionProfessionsPersistedWarm and self:IsExpansionProfessionsPersistedWarm()) then
                    self:CollectExpansionProfessionsOnLogin()
                end
                if P and P.enabled and lab then P:Stop(lab) end
            end
            local LT = ns.LoadingTracker
            if LT then LT:Complete("professions") end
        end)
        
        -- Core P2 (T+5.5s): PvE data refresh (tracked only)
        C_Timer.After(5.5, function()
            local tracked = ns.CharacterService and ns.CharacterService:IsCharacterTracked(self)
            if tracked then
                -- Same producer gate as UpdatePvEData (PvE / Plans / VaultButton consumers).
                if ns.Utilities and ns.Utilities:IsPvEVaultConsumerEnabled() then
                    local P = ns.Profiler
                    local lab = P and P.SliceLabel and P:SliceLabel(P.CAT.SVC, "UpdatePvEData")
                    if P and P.enabled and lab then P:Start(lab) end
                    if self and self.UpdatePvEData
                        and not (self.IsPvERowPersistedWarm and self:IsPvERowPersistedWarm()) then
                        self:UpdatePvEData()
                    end
                    if P and P.enabled and lab then P:Stop(lab) end
                end
            end
            local LT = ns.LoadingTracker
            if LT then LT:Complete("pve") end
        end)

        -- Core P2.5 (T+9s): Knowledge — persisted older expansions are skipped inside (TRAIT_* events refresh later)
        C_Timer.After(9, function()
            local tracked = ns.CharacterService and ns.CharacterService:IsCharacterTracked(self)
            if tracked and self.CollectKnowledgeOnLogin then
                self:CollectKnowledgeOnLogin()
            end
            if self then
                self._coreStartupPhasesPending = false
            end
        end)
    end
    
    -- Core P3 (T+6.5s): Plan tracking — lowest priority, once per login or UI reload
    if isInitialLogin or isReloadingUi then
        C_Timer.After(6.5, function()
            local SafeInit = ns.InitializationService and ns.InitializationService.SafeInit
            if SafeInit then
                SafeInit(function()
                    if WarbandNexus and WarbandNexus.InitializePlanTracking then
                        WarbandNexus:InitializePlanTracking()
                    end
                end, "PlanTracking")
            else
                if WarbandNexus and WarbandNexus.InitializePlanTracking then
                    WarbandNexus:InitializePlanTracking()
                end
            end
        end)
    end
    
    -- Collection scan: EnsureCollectionData (InitializationService P1.5) — triggered from
    -- core only when the version changed or data is missing, never from the Plans/Collections tabs.

    -- Character save runs from the T+2s timer in OnPlayerEnteringWorld (login/reload only),
    -- plus InitializationService / ConfirmCharacterTracking; all writers are idempotent.
end

--[[
    Called when combat starts (PLAYER_REGEN_DISABLED)
    Hides ALL addon windows to prevent taint issues.
    Tracks which windows were open so they can be restored after combat.
]]

-- Restorable windows: global frame names for windows that should be restored after combat
-- Plans Tracker omitted: stays open in combat so /wn plan remains usable
local RESTORABLE_WINDOWS = {
    "WarbandNexusSettingsFrame",
}

-- Ephemeral windows: global frame names for windows that should just close (not restore)
-- RecipeCompanion is ephemeral: floating window, closed when profession UI closes
local EPHEMERAL_WINDOWS = {
    "WarbandNexus_RecipeCompanion",
    "WNTryCountPopup",
    "WarbandNexus_WeeklyPlanDialog",
    "WarbandNexus_DailyPlanDialog",
    "WarbandNexus_CustomPlanDialog",
    "WarbandNexusUpdateBackdrop",
    "WarbandNexus_ReminderDialog",
}

function WarbandNexus:OnCombatStart()
    self._windowsHiddenByCombat = self._windowsHiddenByCombat or {}
    wipe(self._windowsHiddenByCombat)

    -- Hide main UI during combat (taint protection)
    if self.mainFrame and self.mainFrame:IsShown() then
        self.mainFrame:Hide()
        self._windowsHiddenByCombat["mainFrame"] = true
    end

    -- Hide restorable windows (will be re-shown after combat)
    for wi = 1, #RESTORABLE_WINDOWS do
        local globalName = RESTORABLE_WINDOWS[wi]
        local frame = _G[globalName]
        if frame and frame:IsShown() then
            frame:Hide()
            self._windowsHiddenByCombat[globalName] = true
        end
    end
    
    -- Hide ephemeral windows (NOT restored after combat)
    for wi = 1, #EPHEMERAL_WINDOWS do
        local globalName = EPHEMERAL_WINDOWS[wi]
        local frame = _G[globalName]
        if frame and frame:IsShown() then
            if frame.Close then
                frame.Close()
            else
                frame:Hide()
            end
        end
    end
    
    -- Hide position ghost if active
    if self._positionGhost and self._positionGhost:IsShown() then
        self._positionGhost:Hide()
    end
    if self._positionGhostHolder and self._positionGhostHolder.IsShown and self._positionGhostHolder:IsShown() then
        self._positionGhostHolder:Hide()
        self._positionGhostHolder = nil
        self._notifGhostLane = nil
    end
    
    -- Hide custom tooltip (from TooltipService)
    if ns.TooltipService and ns.TooltipService.Hide then
        ns.TooltipService:Hide()
    end
    
end

--[[
    Called when combat ends (PLAYER_REGEN_ENABLED)
    Restores windows that were hidden by combat.
]]
function WarbandNexus:OnCombatEnd()
    -- Keybind apply requested during combat was deferred (protected calls).
    if self._pendingToggleKeybindApply and self.ApplyToggleKeybind then
        self:ApplyToggleKeybind()
    end

    local hidden = self._windowsHiddenByCombat
    if hidden then
        -- Restore main frame
        if hidden["mainFrame"] and self.mainFrame then
            self.mainFrame:Show()
        end
        
        -- Restore restorable windows
        for wi = 1, #RESTORABLE_WINDOWS do
            local globalName = RESTORABLE_WINDOWS[wi]
            if hidden[globalName] then
                local frame = _G[globalName]
                if frame then
                    frame:Show()
                end
            end
        end
        
        wipe(hidden)
    end

    C_Timer.After(0.1, function()
        if not WarbandNexus then return end
        if InCombatLockdown and InCombatLockdown() then return end
        if WarbandNexus.FlushDeferredCharacterSave then
            WarbandNexus:FlushDeferredCharacterSave()
        end
        if ns.CurrencyCache and ns.CurrencyCache.FlushPostCombatScan then
            ns.CurrencyCache:FlushPostCombatScan()
        end
    end)
end
--[[
    Event handler for pet journal changes (cage/release)
    Smart tracking: Only update when pet count actually changes
]]
function WarbandNexus:OnPetListChanged()
    -- 2026-10-22: no UI gate. A service handler must not depend on which tab is open; cages and
    -- releases done with the window closed (or on another tab) left the pet cache stale.
    -- Get current pet count (second return); guard Midnight secret values before compare
    local _, currentPetCountRaw = C_PetJournal.GetNumPets()
    if (issecretvalue and issecretvalue(currentPetCountRaw)) or currentPetCountRaw == nil then
        return
    end
    local currentPetCount = tonumber(currentPetCountRaw)
    if not currentPetCount then return end
    
    -- Initialize cache if needed
    if not self.lastPetCount then
        self.lastPetCount = currentPetCount
        return -- First call, just cache
    end
    
    -- Check if count actually changed
    if currentPetCount == self.lastPetCount then
        return -- No change, skip update
    end
    
    -- Count changed! Update cache
    self.lastPetCount = currentPetCount
    
    -- Throttle to batch rapid changes
    if self.petListCheckPending then return end
    
    self.petListCheckPending = true
    C_Timer.After(0.3, function()
        if not WarbandNexus then return end
        WarbandNexus.petListCheckPending = false
        
        local charKey = (ns.CharacterService and ns.CharacterService.ResolveCharactersTableKey and ns.CharacterService:ResolveCharactersTableKey(WarbandNexus))
            or (ns.Utilities.GetCharacterStorageKey and ns.Utilities:GetCharacterStorageKey(WarbandNexus))
            or ns.Utilities:GetCharacterKey()
        
        if charKey and WarbandNexus.db.global.characters and WarbandNexus.db.global.characters[charKey] then
            WarbandNexus.db.global.characters[charKey].lastSeen = time()
            
            -- Invalidate the pet slice only: a full wipe also emptied owned.toys / owned.mounts, which nothing
            -- refills here, so store-based counts (Statistics) dropped to 0 toys after a cage/release.
            if WarbandNexus.InvalidateCollectionCache then
                WarbandNexus:InvalidateCollectionCache("pet")
            end
            
            -- Fire event for UI refresh (instead of direct call). Payload is the collection type
            -- listeners filter on (CollectionsUI ignores anything but mount/pet/toy/achievement).
            WarbandNexus:SendMessage(ns.Constants.EVENTS.COLLECTION_UPDATED, "pet")
        end
    end)
end

--[[
    Utility Functions
]]

--[[============================================================================
    TAB SWITCH ABORT PROTOCOL
    Prevents race conditions when user switches tabs rapidly
============================================================================]]

---Abort all async operations for a specific tab
---@param tabKey string Tab identifier (e.g., "plans", "storage")
function WarbandNexus:AbortTabOperations(tabKey)
    if not tabKey then return end

    -- Abort API operations based on tab type (silent - services will log if interrupted)
    if tabKey == "plans" then
        -- Abort CollectionService coroutines (Mounts, Pets, Toys, Achievements)
        if self.AbortCollectionScans then
            self:AbortCollectionScans()
        end
    elseif tabKey == "collections" then
        -- Stop chunked mount/pet/toy list builds (RunChunked* + C_Timer.After chains)
        if self.AbortCollectionsChunkedBuilds then
            self:AbortCollectionsChunkedBuilds()
        end
    elseif tabKey == "reputations" then
        -- Abort ReputationCacheService operations
        if self.AbortReputationOperations then
            self:AbortReputationOperations()
        end
    elseif tabKey == "currency" or tabKey == "currencies" then
        -- Abort CurrencyCacheService operations
        if self.AbortCurrencyOperations then
            self:AbortCurrencyOperations()
        end
    elseif tabKey == "professions" then
        -- Drop professions session caches (recipe maps / C_TradeSkillUI icon resolution) when leaving the tab.
        if self.AbortProfessionsTabWork then
            self:AbortProfessionsTabWork()
        end
    elseif tabKey == "pve" then
        if ns.PvEUI and ns.PvEUI.AbortChunkedPaint then
            ns.PvEUI.AbortChunkedPaint()
        end
    elseif tabKey == "items" then
        if self.AbortStorageChunkedPaint then
            self:AbortStorageChunkedPaint()
        end
    end
end

---Check if we're still on the expected tab (for async callbacks).
---Also requires the main window to be shown — currentTab can remain stale while hidden.
---@param expectedTab string Expected tab identifier
---@return boolean stillOnTab True if window shown and tab matches
function WarbandNexus:IsStillOnTab(expectedTab)
    if not self.UI or not self.UI.mainFrame then return false end
    local mf = self.UI.mainFrame
    return mf:IsShown() and mf.currentTab == expectedTab
end

function WarbandNexus:OnMailUpdated()
    if self.UpdateMailStatus then
        self:UpdateMailStatus()
    end
    if ns.MailSnapshot and ns.MailSnapshot.ScheduleScan then
        ns.MailSnapshot.ScheduleScan(self, false)
    end
end

-- DEBUG HELPERS

--[[============================================================================
    NOTE: Additional delegate functions and utility wrappers are defined at the
    top of this file under "DELEGATE FUNCTIONS - Service Calls" section.
    
    Stub implementations are in their respective service modules:
    - ScanWarbandBank() → Modules/ItemsCacheService.lua (overwrites DataService version)
    - ToggleMainWindow() → Modules/UI.lua
    - OpenDepositQueue() → Modules/Banker.lua
    - SearchItems() → Modules/UI.lua
============================================================================]]
