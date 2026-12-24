--[[
    Warband Nexus - Constants
    Version, cache schema keys, and shared configuration.
    Bump ADDON_VERSION + TOC + CHANGELOG together (see WN-LOCALES-changelog.mdc).
]]

local ADDON_NAME, ns = ...

---@class WNConstants
local Constants = {
    -- ADDON VERSION
    
    -- Main addon version (must match ## Version in WarbandNexus.toc)
    -- Update this whenever you update the TOC version!
    -- Suffixes like -beta1 are OK; What's New resolves CHANGELOG_V<x><y><z> from the numeric triple only.
    -- GetAddOnMetadata() cannot be called during file initialization
    ADDON_VERSION = "3.14.1",
    -- Shown next to version in the What's New / changelog popup title
    ADDON_RELEASE_DATE = "2026-12-14",

    -- WoW Forever release line: its own version, tag (forever-vX.Y.Z), CHANGELOG_FOREVER.md and
    -- CHANGELOG_FOREVER_V<x><y><z> locale key. Written into WarbandNexus_Forever.toc by
    -- scripts/build_flavor_tocs.py. On a Forever client ADDON_VERSION / ADDON_RELEASE_DATE
    -- below are switched to these at load, so every reader shows the running build's version.
    FOREVER_ADDON_VERSION = "1.2.1",
    FOREVER_ADDON_RELEASE_DATE = "2026-12-14",

    -- Single-roof version registry. Cache invalidation triggers ONLY when one of:
    --   1. Game build (select(4, GetBuildInfo())) changes — Blizzard API may have shifted shape.
    --   2. The matching CACHE.<name> integer is bumped manually here (breaking schema change).
    -- Addon version bumps DO NOT invalidate any cache by themselves.
    -- Bump CACHE.<name> only when the cache's stored shape becomes incompatible with the new code.
    VERSIONS = {
        CACHE = {
            reputation = 1,
            collection = 1,
            currency   = 1,
            pve        = 1,
        },
    },
    
    -- COMMUNITY LINKS
    -- Single source for the About tab. WoW cannot open a URL, so the address is handed to
    -- Factory:ShowCopyURL instead.
    LINKS = {
        DISCORD = "https://discord.gg/warbandnexus",
        -- Plain page URL, verified live. The old creator-share link carried four utm_* params
        -- that made the copy box unreadable and told the reader nothing.
        PATREON = "https://www.patreon.com/warbandnexus",
    },

    -- Full-colour brand art, separate from the WN_ICON_* set: those are monochrome stroke
    -- glyphs meant to be vertex-tinted, and tinting a brand logo destroys it. Both files are
    -- power-of-two, which the client requires -- the original 360x360 donate art was not and
    -- therefore never drew.
    COMMUNITY_LOGO = {
        DISCORD = "Interface\\AddOns\\WarbandNexus\\Media\\discord.tga",
        PATREON = "Interface\\AddOns\\WarbandNexus\\Media\\patreon.tga",
    },
    -- Official platform colours, used for the button labels.
    COMMUNITY_COLOR = {
        DISCORD = { 0.345, 0.396, 0.949 },  -- Discord blurple #5865F2
        PATREON = { 1.000, 0.259, 0.302 },  -- Patreon coral   #FF424D
    },

    -- EXPANSION TARGETING

    CURRENT_EXPANSION_INTERFACE = 120105,   -- Midnight 12.1.5 (## Interface in TOC; must match WarbandNexus.toc)
    CURRENT_EXPANSION_NAME = "Midnight",    -- Used for filtering profession content to latest expansion
    
    -- CACHE VERSIONS
    -- Start all caches at 1.0.0 for consistency
    -- Increment PATCH version (third number) when cache schema changes
    
    -- All versions reset to 1.0.0 — Schema v4 full wipe gives every user a clean slate.
    COLLECTION_CACHE_VERSION = "3.0.3",  -- Bump: mount/pet/toy sourceType from journal filter sweep; cross-faction mounts; hide internal-only mounts
    REPUTATION_CACHE_VERSION = "1.5.0",  -- Reputation (parse-first architecture + non-destructive rescan safety)
    CURRENCY_CACHE_VERSION = "2.0.0",    -- Currency (lean SV + on-demand metadata cache)
    PVE_CACHE_VERSION = "1.0.0",         -- PvE (lean IDs/scores; metadata on-demand)
    ITEMS_CACHE_VERSION = "1.0.0",       -- Items (lean itemID+stack+quality; metadata on-demand)
    
    -- PACKAGED MEDIA (minimap / Easy Access / header / dialogs)
    --- Shipped `Media/icon.tga` — explicit extension; basename `Media\\icon` can bind to the wrong asset on some clients.
    ADDON_MEDIA_ICON = "Interface\\AddOns\\WarbandNexus\\Media\\icon.tga",

    --- UI chrome icons (stroke TGAs; MIT-style assets under Media/, tinted via SetVertexColor).
    WN_ICON_REMINDER = "Interface\\AddOns\\WarbandNexus\\Media\\Icon-Reminder.tga",
    WN_ICON_TODO = "Interface\\AddOns\\WarbandNexus\\Media\\Icon-Todo.tga",
    WN_ICON_PIN = "Interface\\AddOns\\WarbandNexus\\Media\\Icon-Pin.tga",
    WN_ICON_BLOCK = "Interface\\AddOns\\WarbandNexus\\Media\\Icon-Block.tga",
    WN_ICON_CHEVRON_UP = "Interface\\AddOns\\WarbandNexus\\Media\\Icon-ChevronUp.tga",
    WN_ICON_CHEVRON_DOWN = "Interface\\AddOns\\WarbandNexus\\Media\\Icon-ChevronDown.tga",
    WN_ICON_LINK = "Interface\\AddOns\\WarbandNexus\\Media\\Icon-Link.tga",
    WN_ICON_CLOSE = "Interface\\AddOns\\WarbandNexus\\Media\\Icon-Close.tga",
    WN_ICON_DISCORD = "Interface\\AddOns\\WarbandNexus\\Media\\Icon-Discord.tga",
    WN_ICON_DONATE = "Interface\\AddOns\\WarbandNexus\\Media\\Icon-Donate.tga",
    WN_ICON_CREDITS = "Interface\\AddOns\\WarbandNexus\\Media\\Icon-Credits.tga",
    WN_ICON_TRACKING = "Interface\\AddOns\\WarbandNexus\\Media\\Icon-Tracking.tga",

    --- Painted class crests: prefix .. CLASSFILE .. ".tga" (ring) or .. "-Bare.tga" (art only), 128 px each.
    --- Rebuild: scripts/build_class_icon_atlas.py. Lookup: ns.UI_GetClassIconFile(classFile, bare).
    WN_CLASS_CREST_PREFIX = "Interface\\AddOns\\WarbandNexus\\Media\\ClassCrest-",
    
    -- DATABASE VERSIONS
    
    DB_VERSION = 1,  -- Main database schema version (for migrations)
                     -- Increment when database structure changes require migration
    
    -- PERFORMANCE CONSTANTS
    
    -- Throttle timings (in seconds)
    THROTTLE = {
        PERSONAL_FREQUENT = 2.0,  -- Legacy default; ItemsCache uses ITEMS_BAG_UPDATE
        ITEMS_BAG_UPDATE = 0.5,     -- Per-bag incremental scan (cheap with session cache HIT)
        SHARED_MODERATE = 1.0,    -- Currency, Reputation (moderate changes)
        SHARED_RARE = 2.0,        -- PvE, Collections (rare changes)
        CURRENCY_UPDATE = 0.3,    -- Legacy currency throttle
        REPUTATION_UPDATE = 2.0,  -- Legacy reputation throttle
    },
    
    -- Frame budget for async operations (in milliseconds)
    FRAME_BUDGET_MS = 8,  -- Max 8ms per frame for background tasks (increased from 5ms)
    
    -- Batch sizes for yielding
    BATCH_SIZE = 100,  -- Yield every 100 items in async operations (increased from 10 for performance)

    -- Collections tab → Recent strip: SavedVariables rows older than this are removed (seconds)
    COLLECTIONS_RECENT_RETENTION_SEC = 604800, -- 7 days
    
    -- EVENT NAMES (STANDARDIZED)
    -- All events use WN_ prefix for consistency
    
    EVENTS = {
        -- Data updates
        CHARACTER_UPDATED = "WN_CHARACTER_UPDATED",
        -- Talent tree + spellbook scan for the Character tab's Skill / Talent columns.
        CHARACTER_SYSTEMS_UPDATED = "WN_CHARACTER_SYSTEMS_UPDATED",
        -- Class trainer cache: the only source of not-yet-learned spells on WoW Forever.
        TRAINER_SKILLS_UPDATED = "WN_TRAINER_SKILLS_UPDATED",
        ITEMS_UPDATED = "WN_ITEMS_UPDATED",
        BAGS_UPDATED = "WN_BAGS_UPDATED",
        GEAR_UPDATED = "WN_GEAR_UPDATED",
        GEAR_TAB_VEIL_DISMISS = "WN_GEAR_TAB_VEIL_DISMISS",
        --- Gear tab storage recommendations panel redraw (listener in GearUI.lua).
        --- Payload: { canonKey, paintGen, trustEquipSig? }
        GEAR_STORAGE_REDRAW_REQUESTED = "WN_GEAR_STORAGE_REDRAW_REQUESTED",
        --- Debug header Reload button layout sync after /wn debug toggles (listener in UI.lua).
        UI_DEBUG_HEADER_SYNC = "WN_UI_DEBUG_HEADER_SYNC",
        MONEY_UPDATED = "WN_MONEY_UPDATED",
        PVE_UPDATED = "WN_PVE_UPDATED",
        -- WoW Forever's Legacy System: account-wide progression on renown track 2802.
        LEGACY_UPDATED = "WN_LEGACY_UPDATED",
        --- PvP progress / match history written (PvPService); listener in PvPUI.lua.
        PVP_UPDATED = "WN_PVP_UPDATED",
        CURRENCY_UPDATED = "WN_CURRENCY_UPDATED",
        --- No emitter (2026-10-22): CurrencyCacheService / UI_RefreshRouter listen but nothing sends it.
        CURRENCIES_UPDATED = "WN_CURRENCIES_UPDATED",
        CURRENCY_LOADING_STARTED = "WN_CURRENCY_LOADING_STARTED",
        CURRENCY_CACHE_READY = "WN_CURRENCY_CACHE_READY",
        CURRENCY_CACHE_CLEARED = "WN_CURRENCY_CACHE_CLEARED",
        CURRENCY_GAINED = "WN_CURRENCY_GAINED",
        REPUTATION_UPDATED = "WN_REPUTATION_UPDATED",
        REPUTATION_LOADING_STARTED = "WN_REPUTATION_LOADING_STARTED",
        REPUTATION_CACHE_READY = "WN_REPUTATION_CACHE_READY",
        REPUTATION_CACHE_CLEARED = "WN_REPUTATION_CACHE_CLEARED",

        -- Reset events
        DAILY_RESET_OCCURRED = "WN_DAILY_RESET_OCCURRED",
        WEEKLY_RESET_OCCURRED = "WN_WEEKLY_RESET_OCCURRED",
        
        -- Collections
        COLLECTIBLE_OBTAINED = "WN_COLLECTIBLE_OBTAINED",
        COLLECTION_UPDATED = "WN_COLLECTION_UPDATED",
        COLLECTION_SCAN_COMPLETE = "WN_COLLECTION_SCAN_COMPLETE",
        COLLECTION_SCAN_PROGRESS = "WN_COLLECTION_SCAN_PROGRESS",
        ACHIEVEMENT_TRACKING_UPDATED = "WN_ACHIEVEMENT_TRACKING_UPDATED",
        ACHIEVEMENT_CATEGORY_CACHE_INVALIDATED = "WN_ACHIEVEMENT_CATEGORY_CACHE_INVALIDATED",
        
        -- Plans
        PLANS_UPDATED = "WN_PLANS_UPDATED",
        PLAN_COMPLETED = "WN_PLAN_COMPLETED",
        QUEST_COMPLETED = "WN_QUEST_COMPLETED",
        --- Daily / weekly quest plan progress (canonical WN_ id; legacy key WARBAND_QUEST_PROGRESS_UPDATED aliases same string)
        QUEST_PROGRESS_UPDATED = "WN_QUEST_PROGRESS_UPDATED",
        --- CollectionService → Plans browse: one deferred ensure per category (payload: { category = "mount"|"pet"|"toy" })
        PLANS_BROWSE_COLLECTION_ENSURE_REQUESTED = "WN_PLANS_BROWSE_COLLECTION_ENSURE_REQUESTED",
        
        -- Vault
        VAULT_CHECKPOINT_COMPLETED = "WN_VAULT_CHECKPOINT_COMPLETED",
        VAULT_SLOT_COMPLETED = "WN_VAULT_SLOT_COMPLETED",
        VAULT_PLAN_COMPLETED = "WN_VAULT_PLAN_COMPLETED",
        VAULT_REWARD_AVAILABLE = "WN_VAULT_REWARD_AVAILABLE",
        
        -- Reminders (progress-based, shown on plan cards)
        --- No listener (2026-10-22): ReminderService sends it.
        REMINDER_ACTIVATED = "WN_REMINDER_ACTIVATED",
        --- To-Do / plan reminder toast (distinct from achievement/criteria AlertFrame lane)
        SHOW_REMINDER_TOAST = "WN_SHOW_REMINDER_TOAST",
        --- Blizzard achievement progressive step → addon criteria toast (listener shows; hooks only emit)
        --- No emitter (2026-10-22): NotificationManager listens but nothing sends it.
        SHOW_CRITERIA_PROGRESS = "WN_SHOW_CRITERIA_PROGRESS",
        
        -- Item metadata
        ITEM_METADATA_READY = "WN_ITEM_METADATA_READY",
        
        -- UI
        --- SEARCH_*: no listener (2026-10-22): SearchStateManager sends them.
        SEARCH_STATE_CHANGED = "WN_SEARCH_STATE_CHANGED",
        SEARCH_QUERY_UPDATED = "WN_SEARCH_QUERY_UPDATED",
        --- TOOLTIP_*: unused (2026-10-22): no sender and no listener; kept as message vocabulary.
        TOOLTIP_SHOW = "WN_TOOLTIP_SHOW",
        TOOLTIP_HIDE = "WN_TOOLTIP_HIDE",
        FONT_CHANGED = "WN_FONT_CHANGED",
        --- No listener (2026-10-22): FontManager sends it.
        FONT_LIST_UPDATED = "WN_FONT_LIST_UPDATED",
        --- UI-initiated full main-window content rebuild (debounced via SchedulePopulateContent).
        --- Payload: { tab?, skipCooldown? (default true), instantPopulate? (skip debounce; immediate PopulateContent) }
        UI_MAIN_REFRESH_REQUESTED = "WN_UI_MAIN_REFRESH_REQUESTED",
        --- Main window shown/hidden (payload: { visible = boolean }). Canonical flag: ns._wnMainWindowVisible.
        --- No listener (2026-10-22): UI.lua sends it; readers use the flag.
        MAIN_WINDOW_VISIBILITY_CHANGED = "WN_MAIN_WINDOW_VISIBILITY_CHANGED",
        LOADING_UPDATED = "WN_LOADING_UPDATED",
        LOADING_COMPLETE = "WN_LOADING_COMPLETE",
        
        -- Notifications
        --- No emitter (2026-10-22): NotificationManager listens but nothing sends it.
        SHOW_NOTIFICATION = "WN_SHOW_NOTIFICATION",
        REPUTATION_GAINED = "WN_REPUTATION_GAINED",
        
        -- Professions
        PROFESSION_WINDOW_OPENED = "WN_PROFESSION_WINDOW_OPENED",
        PROFESSION_WINDOW_CLOSED = "WN_PROFESSION_WINDOW_CLOSED",
        RECIPE_SELECTED = "WN_RECIPE_SELECTED",
        CONCENTRATION_UPDATED = "WN_CONCENTRATION_UPDATED",
        KNOWLEDGE_UPDATED = "WN_KNOWLEDGE_UPDATED",
        RECIPE_DATA_UPDATED = "WN_RECIPE_DATA_UPDATED",
        PROFESSION_EQUIPMENT_UPDATED = "WN_PROFESSION_EQUIPMENT_UPDATED",
        CRAFTING_ORDERS_UPDATED = "WN_CRAFTING_ORDERS_UPDATED",
        PROFESSION_COOLDOWNS_UPDATED = "WN_PROFESSION_COOLDOWNS_UPDATED",
        PROFESSION_DATA_UPDATED = "WN_PROFESSION_DATA_UPDATED",

        -- Modules
        MODULE_TOGGLED = "WN_MODULE_TOGGLED",

        -- Character / tracking / gold UI
        CHARACTER_TRACKING_DIALOG_REQUESTED = "WN_CHARACTER_TRACKING_DIALOG_REQUESTED",
        CHARACTER_TRACKING_CHANGED = "WN_CHARACTER_TRACKING_CHANGED",
        CHARACTER_BANK_MONEY_LOG_UPDATED = "WN_CHARACTER_BANK_MONEY_LOG_UPDATED",
        GOLD_MANAGEMENT_CHANGED = "WN_GOLD_MANAGEMENT_CHANGED",
        REAGENT_DEPOSIT_CHANGED = "WN_REAGENT_DEPOSIT_CHANGED",
    },
    
    -- FEATURE FLAGS
    
    ENABLE_GUILD_BANK = false,  -- Set to true when Guild Bank features are ready
    ENABLE_DEBUG_MODE = false,  -- Global debug mode (can be overridden per-profile)
    
    -- WOW CLASS COLORS (Hex codes for text coloring)
    -- Standard WoW class colors in hex format for use in text strings
    CLASS_COLORS = {
        WARRIOR = "|cffC79C6E",      -- Tan/Brown
        PALADIN = "|cffF58CBA",      -- Pink
        HUNTER = "|cffABD473",       -- Green
        ROGUE = "|cffFFF569",        -- Yellow
        PRIEST = "|cffFFFFFF",       -- White
        DEATHKNIGHT = "|cffC41F3B",  -- Red
        SHAMAN = "|cff0070DE",       -- Blue
        MAGE = "|cff40C7EB",         -- Cyan
        WARLOCK = "|cff8787ED",      -- Purple
        MONK = "|cff00FF96",         -- Jade Green
        DRUID = "|cffFF7D0A",        -- Orange
        DEMONHUNTER = "|cffA330EE",  -- Purple-Magenta
        EVOKER = "|cff33937F",       -- Teal
    },

    -- English class file string (UnitClass) -> GetSpecializationInfoForClassID classID
    CLASS_FILE_TO_CLASS_ID = {
        WARRIOR = 1, PALADIN = 2, HUNTER = 3, ROGUE = 4, PRIEST = 5,
        DEATHKNIGHT = 6, SHAMAN = 7, MAGE = 8, WARLOCK = 9, MONK = 10,
        DRUID = 11, DEMONHUNTER = 12, EVOKER = 13,
    },
    
    -- MIDNIGHT KEY CURRENCIES (auto-highlighted in UI) and the crest column tables
    -- (CREST_UI, alias DAWNCREST_UI) are season-scoped and now live in
    -- Modules\Data\SeasonData.lua, which fills them in on this table at load and
    -- refills them in place whenever the active season changes.

    -- Slots used for "missing primary enchant" (Gear tab + GearService). INVSLOT_* ids.
    -- Midnight 12.x primary enchants: head, shoulder, chest, boots, rings, weapon(s).
    -- Cloak/wrist/legs are intentionally omitted to avoid false flags.
    GEAR_ENCHANTABLE_SLOTS = {
        [1] = true,   -- Head
        [3] = true,   -- Shoulder
        [5] = true,   -- Chest
        [8] = true,   -- Feet
        [11] = true,  -- Finger 1
        [12] = true,  -- Finger 2
        [16] = true,  -- Main hand (weapon-capable)
        [17] = true,  -- Off hand (weapon-capable)
    },

    -- PvE tab — Trovehunter's Bounty column uses IsQuestFlaggedCompleted on a hidden tracking quest (per-char snapshot in cache).
    -- 86371 = weekly Trovehunter's Bounty loot/claim flag (TWW/Midnight). Confirmed in community tooling, e.g.
    --   github.com/BejayGE/BountifulDelvesHunter-Midnight (delverBountyQ = IsQuestFlaggedCompleted(86371)).
    -- Do NOT OR in 92600 (Cracked Keystone) or 93909 (Midnight: Delves weekly) here — those are different quests and would
    -- show "bounty done" when only the keystone / coffer weekly was completed.
    PVE_BOUNTIFUL_WEEKLY_QUEST_IDS = {
        86371,
    },
    PVE_CRACKED_KEYSTONE_WEEKLY_QUEST_ID = 92600,
    -- Midnight 12.0.5 world boss quests.
    PVE_WORLD_BOSS_WEEKLY_QUEST_IDS = {
        93913, -- Midnight: World Boss (Quel'Thalas weekly world boss)
    },
    -- PvE tab weekly quest columns (Midnight 12.1, Prey / Vaults of Atal'Utek).
    -- 94446 = "A Nightmarish Task" (Astalor Bloodsworn, complete 3 Nightmare Hunts).
    -- 95520 = "Purging the Vaults" (Warleader Abdumati, Vaults of Atal'Utek weekly meta).
    -- Both reward a Trovehunter's Bounty; verified on warcraft.wiki.gg.
    PVE_NIGHTMARE_TASK_WEEKLY_QUEST_ID = 94446,
    PVE_PURGING_VAULTS_WEEKLY_QUEST_ID = 95520,
    -- Delve Nemesis = the weekly flute summon: Scalebound Herald's Flute calls the season Nemesis
    -- (12.1 S2: Azta'rec) into a delve; the kill + Azta'rec Cache sets 92887 (weekly per character,
    -- same ID as the S1 Nullaeus Cache). Source: ATT Delves/Midnight/Season 2; in-game 2026-10-23
    -- true after the flute kill. Not the Venomfall Deeps lair fight (92888 = Tier ?, 97913 = Tier ??).
    PVE_DELVE_NEMESIS_WEEKLY_QUEST_ID = 92887,
    -- Tormented Soul (Midnight 12.1 Season 2 Prey consumable, Binds to Warband). Using the item casts
    -- 1306916, which applies a ~24h aura consumed by the next Nightmare Prey hunt (bonus Hero-track piece).
    -- Rule (Prey renown 9): bonus equipment once per week, per character. 97637 = hidden daily
    -- "Looted Tormented Soul" trigger (tooltip hint only; no hidden "used" quest is known).
    -- Verified 2026-10-15: wago.tools 12.1 DB2 (ItemXItemEffect 167092 -> ItemEffect 234932 -> Spell 1306916),
    -- AllTheThings (spellID + HiddenQuestTriggers), warcraft.wiki.gg Prey hunt page.
    PVE_TORMENTED_SOUL_ITEM_ID = 276548,
    PVE_TORMENTED_SOUL_SPELL_ID = 1306916,
    PVE_TORMENTED_SOUL_LOOT_QUEST_ID = 97637,
    -- Upper bound for the aura lifetime when judging an offline character's snapshot (~24h; verify in-game).
    PVE_TORMENTED_SOUL_BUFF_MAX_SECONDS = 86400,
    -- Gilded Stash weekly counter (Delver's Journey / Delves UI widget; spell id for tooltip fallback).
    PVE_GILDED_STASH_WIDGET_ID = 7591,
    PVE_GILDED_STASH_SPELL_ID = 1216211,
    -- 12.1 Season 2: live widget reports 4/week (verified 2026-08-30 against two characters'
    -- persisted gildedStashesMax, both written from a successful widget parse). Only a fallback —
    -- GetGildedStashCounts overrides this whenever the Delves widget/tooltip exposes an explicit max.
    -- Keep this in step with the live value: it is what gets persisted when the widget is not loaded.
    PVE_GILDED_STASH_WEEKLY_MAX = 4,

    -- PvE "Bountiful" column: icon from Trovehunter's Bounty item (C_Item.GetItemIconByID); ALT for ID drift between patches.
    TROVEHUNTERS_BOUNTY_ITEM_ID = 252415,
    TROVEHUNTERS_BOUNTY_ITEM_ID_ALT = 265714,
    
    -- REPUTATION STANDARDS (for validation)
    -- Classic Reputation uses FIXED threshold ranges (never changes)
    -- These are Blizzard's standard values used across all Classic reputations
    
    CLASSIC_REP_THRESHOLDS = {
        [1] = {min = -42000, max = -6000, range = 36000},   -- Hated
        [2] = {min = -6000, max = -3000, range = 3000},     -- Hostile
        [3] = {min = -3000, max = 0, range = 3000},         -- Unfriendly
        [4] = {min = 0, max = 3000, range = 3000},          -- Neutral
        [5] = {min = 3000, max = 9000, range = 6000},       -- Friendly
        [6] = {min = 9000, max = 21000, range = 12000},     -- Honored
        [7] = {min = 21000, max = 42000, range = 21000},    -- Revered
        [8] = {min = 42000, max = 999999, range = 0},       -- Exalted (capped, no range)
    },

    -- PLAN REMINDERS / ALERTS (card badge, Set Alert dialog, toasts)
    -- Primary: Blizzard UI atlas (SetAtlas). If SetAtlas fails, PlanCardFactory / CreateIcon fall back to texture.
    -- Reminder alert glyph: the addon registry bell (ns.UI_ICONS.reminder), as a media path for file APIs.
    REMINDER_ALERT_ICON_TEXTURE = "Interface\\AddOns\\WarbandNexus\\Media\\Icon-Bell.tga",
    -- RGB for reminder chrome: card glow, compact To-Do reminder toast (border, icon ring, TopBottom glow).
    REMINDER_HORN_UI_COLOR = { 1, 0.82, 0.22 },

    -- RACE ICON ATLAS (raceFile / clientFileString -> middle segment of atlas name)
    -- Used by SharedWidgets: string.format("raceicon128-%s-%s", prefix, gender)
    RACE_FILE_TO_ATLAS_PREFIX = {
        ["BloodElf"] = "bloodelf",
        ["DarkIronDwarf"] = "darkirondwarf",
        ["Dracthyr"] = "dracthyrvisage",
        ["Draenei"] = "draenei",
        ["Dwarf"] = "dwarf",
        ["Earthen"] = "earthen",
        ["Haranir"] = "haranir",
        ["Harronir"] = "haranir",
        ["Gnome"] = "gnome",
        ["Goblin"] = "goblin",
        ["HighmountainTauren"] = "highmountain",
        ["Human"] = "human",
        ["KulTiran"] = "kultiran",
        ["LightforgedDraenei"] = "lightforged",
        ["MagharOrc"] = "magharorc",
        ["Mechagnome"] = "mechagnome",
        ["Nightborne"] = "nightborne",
        ["NightElf"] = "nightelf",
        ["Orc"] = "orc",
        ["Pandaren"] = "pandaren",
        ["Tauren"] = "tauren",
        ["Troll"] = "troll",
        ["Scourge"] = "undead",
        ["Worgen"] = "worgen",
        ["ZandalariTroll"] = "zandalari",
        ["VoidElf"] = "voidelf",
        ["Vulpera"] = "vulpera",
    },
    
    -- NOTE: Renown and Friendship thresholds are NOT standardized
    -- Renown: Each faction has different thresholds (2.5k, 5k, 7.5k, 10k, etc.)
    -- Friendship: Each faction has different rank systems (5, 6, 10 ranks with custom names)
    -- For these types: Trust API data, only validate for negatives/zero-division

    -- NOTIFICATION SOUNDS (PlaySound kit IDs)
    -- Progress / criteria lane: short objective-style cue — never READY_CHECK (raid horn).
    -- Compact achievement-style lane: existing default for collector-style toasts.
    NOTIFICATION_SOUND_PROGRESS = 44294,
    NOTIFICATION_SOUND_COMPACT_DEFAULT = 44295,
    -- Full earned / rare drop celebration: ui_epicloot_toast_01.ogg, the cue Blizzard plays on a
    -- loot-won toast. The previous value (8565) resolved to an Ahn'Qiraj room ambience loop
    -- (SoundKit.db2 SoundType 50), so this lane was effectively silent.
    NOTIFICATION_SOUND_CELEBRATION = 31578,
    -- "Achievement" collectible cue: the file the client plays when an achievement is earned.
    -- AchievementAlertFrame_SetUp calls no PlaySound and SOUNDKIT has no constant for it, so it
    -- plays by fileDataID. Verified 2026-11-23 on wago.tools: 569143 = sound/spells/achievmentsound1.ogg
    -- (sole entry of SoundKit 12891).
    NOTIFICATION_SOUND_ACHIEVEMENT_FILE = 569143,
}

--[[
    Running build: retail and WoW Forever ship as separate releases with separate versions.
    Constants loads before Capabilities, so the client check is inlined (same rule as
    Capabilities.IsForeverClient: WOW_PROJECT_CAMELOT, else the 1.6x interface band).
    CHANGELOG_KEY_PREFIX: What's New reads <prefix><x><y><z> (CHANGELOG_V3100 / CHANGELOG_FOREVER_V100).
]]
do
    local forever = false
    if WOW_PROJECT_ID and WOW_PROJECT_CAMELOT and WOW_PROJECT_ID == WOW_PROJECT_CAMELOT then
        forever = true
    else
        local ok, iv = pcall(function() return (select(4, GetBuildInfo())) end)
        if ok and type(iv) == "string" then iv = tonumber(iv) end
        forever = ok and type(iv) == "number" and iv >= 16000 and iv < 20000 or false
    end
    Constants.IS_FOREVER_BUILD = forever
    Constants.RETAIL_ADDON_VERSION = Constants.ADDON_VERSION
    if forever then
        Constants.ADDON_VERSION = Constants.FOREVER_ADDON_VERSION
        Constants.ADDON_RELEASE_DATE = Constants.FOREVER_ADDON_RELEASE_DATE
        Constants.CHANGELOG_KEY_PREFIX = "CHANGELOG_FOREVER_V"
    else
        Constants.CHANGELOG_KEY_PREFIX = "CHANGELOG_V"
    end
end

-- Export to namespace
ns.Constants = Constants

-- Legacy listen/emit alias (same string as QUEST_PROGRESS_UPDATED; no MigrationService)
Constants.EVENTS.WARBAND_QUEST_PROGRESS_UPDATED = Constants.EVENTS.QUEST_PROGRESS_UPDATED

-- Backwards compatibility exports
ns.ADDON_VERSION = Constants.ADDON_VERSION
ns.Events = Constants.EVENTS

--- Launcher chrome (minimap LDB, Easy Access / Vault button, main header): shipped `Media/icon.tga`.
ns.WARBAND_ADDON_MEDIA_ICON = Constants.ADDON_MEDIA_ICON

-- REMOVED: Verbose load messages - only show in debug mode via DebugService
-- Print load message with all version info (debug mode only)
-- These messages are now hidden from normal users to reduce spam

return Constants
