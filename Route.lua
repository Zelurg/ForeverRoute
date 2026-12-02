local addonName, ns = ...

-- Выполнение маршрута: какие шаги уже сделаны, текущий шаг, пропуск, перестроение.
-- Состояние шагов вычисляется заново из журнала заданий (без хранения флагов «сделано»),
-- поэтому брошенный квест автоматически возвращает маршрут к шагу «Взять».

local Route = {}
ns.Route = Route

local L = ns.L
local objectivesCache = {}

function Route.Get()
    return ns.char and ns.char.route
end

function Route.Steps()
    local r = Route.Get()
    return r and r.steps or {}
end

function Route.HasQuest(qid)
    local r = Route.Get()
    return r and r.questSet and r.questSet[qid] or false
end

local function IndexRoute(r)
    r.questSet = {}
    for _, s in ipairs(r.steps) do r.questSet[s.q] = true end
    r.cursor = r.cursor or 1
end

function Route.Set(r)
    if r then IndexRoute(r) end
    ns.char.route = r
    Route.Refresh(true)
    ns.Fire("ROUTE_CHANGED")
end

-- Восстановление сохранённого маршрута при входе в игру
function Route.Load()
    local r = Route.Get()
    if not r then return false end
    -- маршрут, построенный старой версией правил, выбрасываем (например, с повторяемыми квестами)
    if type(r.steps) ~= "table" or #r.steps == 0 or r.format ~= ns.ROUTE_FORMAT then
        ns.char.route = nil
        return false
    end
    IndexRoute(r)
    Route.Refresh(true)
    ns.Fire("ROUTE_CHANGED")
    return true
end

-- ---------------------------------------------------------------------------
-- Состояние шагов
-- ---------------------------------------------------------------------------
local function QuestObjectives(qid)
    local list = objectivesCache[qid]
    if list == nil then
        local q = ns.Data.Quest(qid)
        list = q and ns.Data.Objectives(q) or false
        objectivesCache[qid] = list
    end
    return list or nil
end

function Route.IsStepDone(step)
    if step.skip then return true end
    local qid = step.q
    local completed = ns.Player.IsQuestCompleted(qid)
    if step.t == "T" then return completed end
    if completed then return true end
    local onQuest = ns.Player.IsOnQuest(qid)
    if step.t == "A" then return onQuest end
    -- шаг «Выполнить»
    if not onQuest then return false end
    if C_QuestLog.IsComplete and C_QuestLog.IsComplete(qid) then return true end
    local logObjectives = C_QuestLog.GetQuestObjectives(qid)
    local objectives = QuestObjectives(qid)
    if not (objectives and logObjectives) then return false end
    local matched = false
    for _, idx in ipairs(step.oidxs or { step.oidx }) do
        local o = objectives[idx]
        local lo = o and ns.Planner.MatchObjective(o, logObjectives, objectives)
        if lo then
            if not lo.finished then return false end
            matched = true
        end
    end
    return matched
end

--- Пересчитать состояние; возвращает индекс текущего шага
function Route.Refresh(silent)
    local r = Route.Get()
    if not r or not r.steps then return nil end
    local firstOpen, cursorOpen = nil, nil
    local cursor = r.cursor or 1
    for i, step in ipairs(r.steps) do
        step.done = Route.IsStepDone(step)
        if not step.done then
            firstOpen = firstOpen or i
            if i >= cursor and not cursorOpen then cursorOpen = i end
        end
    end
    local current = cursorOpen or firstOpen
    local changed = current ~= r.current
    r.current = current
    if changed and not silent then ns.Fire("ROUTE_STEP_CHANGED", current) end
    if not current and #r.steps > 0 and not r.finished then
        r.finished = true
        ns.Fire("ROUTE_FINISHED")
    end
    return current
end

function Route.Current()
    local r = Route.Get()
    if not r or not r.current then return nil end
    return r.steps[r.current], r.current
end

--- Следующие n незавершённых шагов начиная с текущего
function Route.Upcoming(n)
    local r = Route.Get()
    local result = {}
    if not r or not r.current then return result end
    for i = r.current, #r.steps do
        local s = r.steps[i]
        if not s.done then
            result[#result + 1] = { step = s, index = i }
            if #result >= n then break end
        end
    end
    return result
end

function Route.Skip()
    local step = Route.Current()
    if not step then return end
    step.skip = true
    ns.Print(L.SKIPPED)
    Route.Refresh()
    ns.Fire("ROUTE_PROGRESS")
end

function Route.Exclude(qid)
    local r = Route.Get()
    if not qid then
        local step = Route.Current()
        qid = step and step.q
    end
    if not qid then return end
    ns.char.excluded[qid] = true
    if r then
        for _, s in ipairs(r.steps) do
            if s.q == qid then s.skip = true end
        end
    end
    ns.Print(L.EXCLUDED, ns.Data.QuestName(qid))
    Route.Refresh()
    ns.Fire("ROUTE_PROGRESS")
end

function Route.SetCursor(index)
    local r = Route.Get()
    if not r or not r.steps[index] then return end
    r.cursor = index
    -- явный выбор шага возвращает квест в маршрут, даже если он был исключён
    local qid = r.steps[index].q
    if ns.char.excluded[qid] then
        ns.char.excluded[qid] = nil
        for _, s in ipairs(r.steps) do
            if s.q == qid then s.skip = nil end
        end
    end
    r.steps[index].skip = nil
    Route.Refresh()
    ns.Print(L.SET_CURRENT, index)
    ns.Fire("ROUTE_PROGRESS")
end

-- ---------------------------------------------------------------------------
-- Построение
-- ---------------------------------------------------------------------------
function Route.Build(quiet)
    if not ns.Data.IsAvailable() then
        ns.Print(L.NO_DB)
        return
    end
    if ns.IsJobRunning("build") then return end
    local ctx = ns.Player.Snapshot()
    if not ctx.pos then
        ns.Print(L.NO_POSITION)
        return
    end
    if not quiet then ns.Print(L.BUILDING) end
    ns.Fire("ROUTE_BUILDING")
    ns.RunAsync("build", function()
        local route, reason = ns.Planner.Build(ctx)
        if not route then
            if reason == "empty" then ns.Print(L.BUILD_NOTHING)
            elseif reason == "nopos" then ns.Print(L.NO_POSITION)
            else ns.Print(L.BUILD_FAILED, tostring(reason)) end
            ns.Fire("ROUTE_CHANGED")
            return
        end
        wipe(objectivesCache)
        Route.Set(route)
        ns.Print(L.BUILD_DONE, #route.steps, route.quests, ns.Round(route.length), route.endLevel)
    end, function(err)
        ns.Print(L.BUILD_FAILED, tostring(err))
        ns.Fire("ROUTE_CHANGED")
    end)
end

function Route.Reset()
    ns.char.route = nil
    wipe(ns.char.excluded)
    ns.Fire("ROUTE_CHANGED")
end

-- ---------------------------------------------------------------------------
-- События
-- ---------------------------------------------------------------------------
local pending = false
local function ScheduleRefresh()
    if pending then return end
    pending = true
    C_Timer.After(0.3, function()
        pending = false
        if Route.Get() then
            Route.Refresh()
            ns.Fire("ROUTE_PROGRESS")
        end
    end)
end
Route.ScheduleRefresh = ScheduleRefresh

function Route.RegisterEvents()
    ns.On("QUEST_ACCEPTED", ScheduleRefresh)
    ns.On("QUEST_TURNED_IN", ScheduleRefresh)
    ns.On("QUEST_REMOVED", ScheduleRefresh)
    ns.On("QUEST_LOG_UPDATE", ScheduleRefresh)
    ns.On("UNIT_QUEST_LOG_CHANGED", function(_, unit)
        if unit == "player" then ScheduleRefresh() end
    end)

    -- Смена континента — маршрут на старом континенте бесполезен
    ns.On("ZONE_CHANGED_NEW_AREA", function()
        C_Timer.After(2, function()
            local r = Route.Get()
            local pos = ns.Geo.PlayerPosition()
            if r and pos and r.inst and pos.inst ~= r.inst and not IsInInstance() then
                ns.Print(L.REPLAN_SUGGEST)
                Route.Build(true)
            end
        end)
    end)

    -- Маршрут пройден — строим продолжение
    ns.Listen("ROUTE_FINISHED", function()
        ns.Print(L.ROUTE_DONE)
        if ns.db.autoContinue then
            C_Timer.After(1.5, function() Route.Build() end)
        end
    end)
end
