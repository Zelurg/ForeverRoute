local addonName, ns = ...

-- Слой данных поверх QuestieDB (LibQuestieDB): квесты, NPC, объекты, предметы,
-- перевод зон (AreaTable ID) в карты интерфейса (UiMapID), опыт за квесты.
--
-- Особенности QuestieDB: числовые поля несуществующей записи — nil, существующей — 0;
-- каждое чтение таблицы возвращает новую копию, поэтому результаты кэшируем у себя.

local Data = {}
ns.Data = Data

local Lib                -- LibQuestieDB
local areaToUiMap = {}   -- areaId -> uiMapId
local subZoneParent = {} -- areaId -> parent areaId
local dungeonAreas = {}  -- areaId -> true
local instanceAreas = {} -- areaId -> true (подземелья, поля боя, арены)
local questXP = {}       -- questId -> { level, xp }
local questCache = {}
local nameCache = { Npc = {}, Object = {}, Item = {} }
local spawnCache = { Npc = {}, Object = {} }

local SPECIAL_REPEATABLE = 1
local QUEST_FLAG_DAILY = 0x1000
local QUEST_FLAG_WEEKLY = 0x8000

-- QuestieDB оставляет в базе вырезанные из игры квесты и помечает их этим текстом
-- в objectivesText. Получить такой квест в клиенте нельзя, в маршрут он не годится.
local REMOVED_QUEST_MARKER = "no longer available within the game"

local function IsRemovedQuest(q)
    local text = q.objectivesText
    if type(text) == "string" then return text:find(REMOVED_QUEST_MARKER, 1, true) ~= nil end
    if type(text) == "table" then
        for i = 1, #text do
            local line = text[i]
            if type(line) == "string" and line:find(REMOVED_QUEST_MARKER, 1, true) then return true end
        end
    end
    return false
end

-- Опыт до следующего уровня (классическая таблица 1..59)
Data.XP_TO_LEVEL = {
    400, 900, 1400, 2100, 2800, 3600, 4500, 5400, 6500, 7600,
    8800, 10100, 11400, 12900, 14400, 16000, 17700, 19400, 21300, 23200,
    25200, 27300, 29400, 31700, 34000, 36400, 38900, 41400, 44300, 47400,
    50800, 54500, 58600, 62800, 67100, 71600, 76100, 80800, 85700, 90700,
    95800, 101000, 106300, 111800, 117500, 123200, 129100, 135100, 141200, 147500,
    153900, 160400, 167100, 173900, 180800, 187900, 195000, 202300, 209800,
}
Data.MAX_LEVEL = 60

local function DecodeMap(source)
    if type(source) == "table" then return source end
    if type(source) ~= "string" then return {} end
    local fn = loadstring(source)
    if not fn then return {} end
    local ok, result = pcall(fn)
    if ok and type(result) == "table" then return result end
    return {}
end

function Data.IsAvailable()
    return Lib ~= nil
end

function Data.Init()
    Lib = _G.LibQuestieDB
    if not Lib or not Lib.Quest then
        Lib = nil
        return false
    end

    -- Названия сущностей на языке клиента (QuestieDB по умолчанию отдаёт английские).
    -- Questie делает то же самое, поэтому повторный вызов с тем же языком безвреден.
    local locale = GetLocale and GetLocale()
    if Lib.l10n and Lib.l10n.SetLocale and locale and Lib.l10n.currentLocale ~= locale then
        pcall(Lib.l10n.SetLocale, locale)
    end

    local zones = Lib.Support and Lib.Support.Get and Lib.Support.Get("ZoneDB")
    if zones and zones.private then
        local p = zones.private
        areaToUiMap = DecodeMap(p.areaIdToUiMapId)
        for k, v in pairs(DecodeMap(p.areaIdToUiMapIdOverride)) do areaToUiMap[k] = v end
        subZoneParent = DecodeMap(p.subZoneToParentZone)
        for k, v in pairs(DecodeMap(p.subZoneToParentZoneOverride)) do subZoneParent[k] = v end
        if type(p.dungeons) == "table" then
            for areaId, entry in pairs(p.dungeons) do
                dungeonAreas[areaId] = true
                if type(entry) == "table" and type(entry[2]) == "table" then
                    for _, alt in ipairs(entry[2]) do dungeonAreas[alt] = true end
                end
            end
        end
    end

    -- Все инстансы (включая поля боя): там квесты не для открытого мира.
    if zones and type(zones.instanceIdToAreaId) == "table" then
        for _, areaId in pairs(zones.instanceIdToAreaId) do instanceAreas[areaId] = true end
    end

    local xp = Lib.Support and Lib.Support.Get and Lib.Support.Get("QuestXP")
    if xp and type(xp.db) == "table" then questXP = xp.db end
    return true
end

-- ---------------------------------------------------------------------------
-- Зоны и точки
-- ---------------------------------------------------------------------------
function Data.UiMapForArea(areaId)
    local m = areaToUiMap[areaId]
    if (not m or m == 0) and subZoneParent[areaId] then
        m = areaToUiMap[subZoneParent[areaId]]
    end
    if m == 0 then return nil end
    return m
end

function Data.IsDungeonArea(areaId)
    return dungeonAreas[areaId] == true
end

function Data.IsInstanceArea(areaId)
    return instanceAreas[areaId] == true
end

--- Точка маршрута из координат QuestieDB (проценты зоны)
function Data.MakePoint(areaId, px, py)
    local map = Data.UiMapForArea(areaId)
    if not map then return nil end
    local x, y = px / 100, py / 100
    local inst, wx, wy = ns.Geo.MapToWorld(map, x, y)
    if not inst then return nil end
    return { map = map, x = x, y = y, inst = inst, wx = wx, wy = wy }
end

local function SpawnsToPoints(spawns, out, limit)
    out = out or {}
    if type(spawns) ~= "table" then return out end
    for areaId, list in pairs(spawns) do
        if not dungeonAreas[areaId] and type(list) == "table" then
            for _, c in ipairs(list) do
                if #out >= limit then return out end
                if type(c) == "table" and c[1] and c[2] and c[1] >= 0 then
                    local pt = Data.MakePoint(areaId, c[1], c[2])
                    if pt then out[#out + 1] = pt end
                end
            end
        end
    end
    return out
end

--- Все точки спавна NPC или объекта (кэшируется)
function Data.Spawns(kind, id)
    local cache = spawnCache[kind]
    local cached = cache[id]
    if cached then return cached end
    local db = (kind == "Npc") and Lib.Npc or Lib.Object
    local pts = SpawnsToPoints(db.spawns(id), nil, 400)
    cache[id] = pts
    return pts
end

function Data.Name(kind, id)
    local cache = nameCache[kind]
    local n = cache[id]
    if n == nil then
        local db = Lib[kind]
        n = db and db.name(id) or false
        cache[id] = n
    end
    return n or nil
end

function Data.NpcRank(id)
    local r = Lib.Npc.rank(id)
    return r or 0
end

function Data.NpcFriendlyTo(id)
    return Lib.Npc.friendlyToFaction(id)
end

-- ---------------------------------------------------------------------------
-- Квесты
-- ---------------------------------------------------------------------------
local QUEST_FIELDS = {
    "name", "startedBy", "finishedBy", "requiredLevel", "questLevel", "requiredRaces",
    "requiredClasses", "objectivesText", "triggerEnd", "objectives", "preQuestGroup",
    "preQuestSingle", "exclusiveTo", "zoneOrSort", "requiredSkill", "requiredMinRep",
    "requiredMaxRep", "nextQuestInChain", "specialFlags", "parentQuest", "requiredSpell",
    "requiredMaxLevel", "breadcrumbForQuestId", "sourceItemId", "requiredSourceItems", "questFlags",
}

function Data.AllQuestIds()
    return Lib.Quest.GetAllIds()
end

--- Запись квеста (кэшируется). nil — если квеста нет в базе.
function Data.Quest(qid)
    local q = questCache[qid]
    if q ~= nil then return q or nil end
    local v = Lib.Quest.GetAll(qid, QUEST_FIELDS)
    if not v then
        questCache[qid] = false
        return nil
    end
    q = { id = qid }
    for i, key in ipairs(QUEST_FIELDS) do q[key] = v[i] end
    q.requiredLevel = q.requiredLevel or 0
    q.questLevel = q.questLevel or 0
    if q.questLevel <= 0 then q.questLevel = math.max(q.requiredLevel, 1) end
    q.requiredRaces = q.requiredRaces or 0
    q.requiredClasses = q.requiredClasses or 0
    q.specialFlags = q.specialFlags or 0
    q.questFlags = q.questFlags or 0
    -- повторяемые: флаг QuestieDB либо ежедневные/еженедельные флаги клиента
    q.repeatable = (q.specialFlags % 2) == SPECIAL_REPEATABLE
        or Data.HasBit(q.questFlags, QUEST_FLAG_DAILY) or Data.HasBit(q.questFlags, QUEST_FLAG_WEEKLY)
    q.removed = IsRemovedQuest(q)
    questCache[qid] = q
    return q
end

function Data.QuestName(qid)
    local q = Data.Quest(qid)
    return q and q.name or ("#" .. tostring(qid))
end

--- Опыт за квест для персонажа уровня level (классическая поправка за разницу уровней)
function Data.QuestXP(qid, level)
    local e = questXP[qid]
    if not e then return 0 end
    local qLevel, xp = e[1] or 0, e[2] or 0
    local diff = level - qLevel
    if diff >= 10 then return math.floor(xp * 0.1)
    elseif diff == 9 then return math.floor(xp * 0.2)
    elseif diff == 8 then return math.floor(xp * 0.4)
    elseif diff == 7 then return math.floor(xp * 0.6)
    elseif diff == 6 then return math.floor(xp * 0.8)
    end
    return xp
end

-- Битовые маски рас могут быть больше 32 бит — проверяем арифметикой, без bit.band
function Data.HasBit(mask, bitValue)
    if not mask or mask == 0 or not bitValue or bitValue == 0 then return false end
    return math.floor(mask / bitValue) % 2 == 1
end

function Data.RaceMask(raceId)
    local m = Lib.Enum and Lib.Enum.raceMaskById
    return m and m[raceId] or 0
end

function Data.ClassMask(classFile)
    local m = Lib.Enum and Lib.Enum.classKeys
    return m and m[classFile] or 0
end

-- ---------------------------------------------------------------------------
-- Квестодатели, сдатчики, цели
-- ---------------------------------------------------------------------------

--- Список «участников» квеста: { kind = "Npc"|"Object", id, name, points }
local function GiverEntries(givers)
    local result = {}
    if type(givers) ~= "table" then return result end
    local groups = { { "Npc", givers[1] }, { "Object", givers[2] } }
    for _, g in ipairs(groups) do
        local kind, ids = g[1], g[2]
        if type(ids) == "table" then
            for _, id in ipairs(ids) do
                local pts = Data.Spawns(kind, id)
                if #pts > 0 then
                    result[#result + 1] = { kind = kind, id = id, name = Data.Name(kind, id), points = pts }
                end
            end
        end
    end
    return result
end

function Data.Starters(q)
    return GiverEntries(q.startedBy)
end

function Data.StartsFromItem(q)
    local s = q.startedBy
    return type(s) == "table" and type(s[3]) == "table" and #s[3] > 0
        and not (type(s[1]) == "table" and #s[1] > 0)
        and not (type(s[2]) == "table" and #s[2] > 0)
end

function Data.Finishers(q)
    return GiverEntries(q.finishedBy)
end

local function AddPoints(dst, src)
    for i = 1, #src do
        if #dst >= 500 then return end
        dst[#dst + 1] = src[i]
    end
end

--- Цели квеста: { type = "kill"|"loot"|"object"|"explore", name, ids, points, elite, index }
-- index — порядковый номер цели в группе (для сопоставления с журналом).
function Data.Objectives(q)
    local result = {}
    local obj = q.objectives
    if type(obj) == "table" then
        -- [1] существа: { {npcId, text?}, ... }
        if type(obj[1]) == "table" then
            for _, row in ipairs(obj[1]) do
                local id = row[1]
                local pts = Data.Spawns("Npc", id)
                local elite = Data.NpcRank(id) == 1 or Data.NpcRank(id) == 2 or Data.NpcRank(id) == 3
                result[#result + 1] = { type = "kill", name = row[2] or Data.Name("Npc", id), ids = { id },
                    points = pts, elite = elite }
            end
        end
        -- [2] объекты: { {objectId, text?}, ... }
        if type(obj[2]) == "table" then
            for _, row in ipairs(obj[2]) do
                local id = row[1]
                result[#result + 1] = { type = "object", name = row[2] or Data.Name("Object", id), ids = { id },
                    points = Data.Spawns("Object", id) }
            end
        end
        -- [3] предметы: { {itemId, text?}, ... } -> источники выпадения
        if type(obj[3]) == "table" then
            for _, row in ipairs(obj[3]) do
                local itemId = row[1]
                local pts, elite = {}, false
                local npcDrops = Lib.Item.npcDrops(itemId)
                if type(npcDrops) == "table" then
                    for _, npcId in ipairs(npcDrops) do
                        AddPoints(pts, Data.Spawns("Npc", npcId))
                        local r = Data.NpcRank(npcId)
                        if r == 1 or r == 2 or r == 3 then elite = true end
                    end
                end
                local objDrops = Lib.Item.objectDrops(itemId)
                if type(objDrops) == "table" then
                    for _, objId in ipairs(objDrops) do AddPoints(pts, Data.Spawns("Object", objId)) end
                end
                -- если все источники — элитные, а есть и обычные, флаг не ставим
                if elite and type(npcDrops) == "table" then
                    for _, npcId in ipairs(npcDrops) do
                        local r = Data.NpcRank(npcId)
                        if r == 0 or r == 4 then elite = false break end
                    end
                end
                result[#result + 1] = { type = "loot", name = row[2] or Data.Name("Item", itemId),
                    ids = { itemId }, points = pts, elite = elite }
            end
        end
        -- [5] засчитывание убийства: { {npcIds}, rootNpcId, text? }
        if type(obj[5]) == "table" then
            for _, row in ipairs(obj[5]) do
                if type(row) == "table" and type(row[1]) == "table" then
                    local pts = {}
                    for _, npcId in ipairs(row[1]) do AddPoints(pts, Data.Spawns("Npc", npcId)) end
                    result[#result + 1] = { type = "kill", name = row[3] or Data.Name("Npc", row[2] or row[1][1]),
                        ids = row[1], points = pts }
                end
            end
        end
    end
    -- Исследование / событие: { text, { [areaId] = {{x, y}} } }
    if type(q.triggerEnd) == "table" and type(q.triggerEnd[2]) == "table" then
        local pts = SpawnsToPoints(q.triggerEnd[2], nil, 50)
        if #pts > 0 then
            result[#result + 1] = { type = "explore", name = q.triggerEnd[1], points = pts }
        end
    end
    for i, o in ipairs(result) do o.index = i end
    return result
end

--- Флаг «подземелье» по зоне квеста
function Data.QuestInDungeon(q)
    local z = q.zoneOrSort
    return z and z > 0 and dungeonAreas[z] == true
end

function Data.ResetCaches()
    wipe(questCache)
    for _, c in pairs(nameCache) do wipe(c) end
    for _, c in pairs(spawnCache) do wipe(c) end
end
