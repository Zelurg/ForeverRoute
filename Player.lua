local addonName, ns = ...

-- Анализ персонажа: фракция, раса, класс, уровень, опыт, выполненные квесты, журнал.
-- Результат — снимок (ctx), который получает планировщик.

local Player = {}
ns.Player = Player

local function GetCompleted()
    local set, count = {}, 0
    if C_QuestLog and C_QuestLog.GetAllCompletedQuestIDs then
        local ids = C_QuestLog.GetAllCompletedQuestIDs()
        if type(ids) == "table" then
            for _, id in ipairs(ids) do
                set[id] = true
                count = count + 1
            end
        end
    end
    return set, count
end

--- Текущий журнал заданий: [questID] = { complete, objectives = {...} }
function Player.ReadQuestLog()
    local log, count = {}, 0
    if not (C_QuestLog and C_QuestLog.GetNumQuestLogEntries) then return log, 0 end
    local n = C_QuestLog.GetNumQuestLogEntries()
    for i = 1, n do
        local info = C_QuestLog.GetInfo(i)
        if info and not info.isHeader and info.questID and info.questID > 0 and not info.isHidden then
            local qid = info.questID
            local objectives = C_QuestLog.GetQuestObjectives(qid) or {}
            local complete = C_QuestLog.IsComplete and C_QuestLog.IsComplete(qid) or false
            log[qid] = {
                title = info.title,
                complete = complete and true or false,
                failed = C_QuestLog.IsFailed and C_QuestLog.IsFailed(qid) or false,
                objectives = objectives,
            }
            count = count + 1
        end
    end
    return log, count
end

function Player.MaxQuests()
    if C_QuestLog and C_QuestLog.GetMaxNumQuestsCanAccept then
        local n = C_QuestLog.GetMaxNumQuestsCanAccept()
        if n and n > 0 then return n end
    end
    return 20
end

function Player.IsQuestCompleted(qid)
    if C_QuestLog and C_QuestLog.IsQuestFlaggedCompleted then
        return C_QuestLog.IsQuestFlaggedCompleted(qid) and true or false
    end
    return false
end

function Player.IsOnQuest(qid)
    if C_QuestLog and C_QuestLog.IsOnQuest then
        return C_QuestLog.IsOnQuest(qid) and true or false
    end
    return C_QuestLog.GetLogIndexForQuestID(qid) ~= nil
end

--- Полный снимок состояния персонажа
function Player.Snapshot()
    local ctx = {}
    ctx.level = UnitLevel("player") or 1
    ctx.xp = ns.Safe(UnitXP("player")) or 0
    ctx.xpMax = ns.Safe(UnitXPMax("player")) or (ns.Data.XP_TO_LEVEL[ctx.level] or 1)
    ctx.faction = UnitFactionGroup("player")
    local raceName, raceFile, raceId = UnitRace("player")
    ctx.raceName, ctx.raceFile, ctx.raceId = raceName, raceFile, raceId
    ctx.raceMask = ns.Data.RaceMask(raceId)
    local className, classFile = UnitClass("player")
    ctx.className, ctx.classFile = className, classFile
    ctx.classMask = ns.Data.ClassMask(classFile)
    ctx.completed, ctx.completedCount = GetCompleted()
    ctx.log, ctx.logCount = Player.ReadQuestLog()
    ctx.maxLog = Player.MaxQuests()
    ctx.pos = ns.Geo.PlayerPosition()
    ctx.excluded = (ns.char and ns.char.excluded) or {}
    ctx.settings = ns.db or ns.defaults
    return ctx
end

--- Короткий текстовый отчёт анализа (для окна и чата)
function Player.Describe(ctx, availableCount)
    local L = ns.L
    local lines = {}
    local faction = (ctx.faction == "Alliance") and L.ALLIANCE or ((ctx.faction == "Horde") and L.HORDE or tostring(ctx.faction))
    lines[#lines + 1] = string.format("%s: %s   %s: %s   %s: %s", L.FACTION, faction, L.RACE, tostring(ctx.raceName),
        L.CLASS, tostring(ctx.className))
    local pct = (ctx.xpMax and ctx.xpMax > 0) and (ctx.xp / ctx.xpMax * 100) or 0
    lines[#lines + 1] = string.format("%s: %d (%.0f%%)   %s: %d   %s: %d/%d", L.LEVEL, ctx.level, pct,
        L.COMPLETED, ctx.completedCount or 0, L.IN_LOG, ctx.logCount or 0, ctx.maxLog or 0)
    local zone = ctx.pos and ns.Geo.MapName(ctx.pos.map) or "?"
    local avail = availableCount and tostring(availableCount) or "…"
    lines[#lines + 1] = string.format("%s: %s   %s: %s", L.ZONE, zone, L.AVAILABLE, avail)
    return table.concat(lines, "\n")
end
