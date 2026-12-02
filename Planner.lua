local addonName, ns = ...

-- Планировщик маршрута.
--
-- 1. Отбор кандидатов: квесты, доступные персонажу по расе/классу/уровню/цепочкам,
--    квестодатель которых находится в радиусе поиска на текущем континенте, плюс квесты журнала.
-- 2. Для каждого квеста — задачи: ВЗЯТЬ (A) -> ВЫПОЛНИТЬ (D, по одной на цель) -> СДАТЬ (T).
--    Точка цели — центр самого плотного скопления спавнов рядом с квестодателем.
-- 3. Жадная симуляция с ограничениями (порядок задач, цепочки, лимит журнала, рост уровня):
--    каждый раз выбирается ближайшая допустимая задача; квесты в хабе берутся пачкой,
--    цели выполняются группами по соседству, сдача — когда все цели готовы.
-- 4. Улучшение порядка перестановками отдельных шагов (Or-opt) с проверкой ограничений.
--
-- Планировщик работает только со снимком ctx и модулями Data/Geo, поэтому тестируется вне игры.

local Planner = {}
ns.Planner = Planner

local Data, Geo = ns.Data, ns.Geo
local Yield = function() if ns.Yield then ns.Yield() end end

local HUB_RADIUS = 60        -- ярдов: всё, что ближе, считается «той же точкой»
local CLUSTER_RADIUS = 90    -- ярдов: радиус скопления спавнов для цели

-- Если в радиусе searchRadius нашлось мало квестов, поиск расширяется кольцами:
-- иначе маршрут обрывался, когда персонаж добил все квесты в округе.
local MIN_LOCAL_QUESTS = 8   -- меньше этого локальный маршрут считается «пустым»
local MAX_SEARCH_RADIUS = 40000 -- предел расширения: весь континент

-- ---------------------------------------------------------------------------
-- Уровни и опыт
-- ---------------------------------------------------------------------------

--- Максимальный уровень «серого» (не дающего опыта) квеста для уровня персонажа
function Planner.GrayLevel(level)
    if level <= 5 then return 0 end
    if level <= 39 then return level - 5 - math.floor(level / 10) end
    return level - 1 - math.floor(level / 5)
end

local function AddXP(state, amount)
    state.xp = state.xp + amount
    while state.level < Data.MAX_LEVEL do
        local need = Data.XP_TO_LEVEL[state.level] or math.huge
        if state.xp < need then break end
        state.xp = state.xp - need
        state.level = state.level + 1
    end
end

local function LevelFraction(state)
    local need = Data.XP_TO_LEVEL[state.level]
    if not need then return state.level end
    return state.level + state.xp / need
end

-- ---------------------------------------------------------------------------
-- Сопоставление целей квеста с целями в журнале
-- ---------------------------------------------------------------------------
local TYPE_MAP = { kill = "monster", loot = "item", object = "object", explore = "event" }

local function lower(s) return s and string.lower(s) or nil end

--- Найти запись GetQuestObjectives, соответствующую цели o из Data.Objectives
-- objectives — список целей квеста из базы (для сопоставления по порядку)
function Planner.MatchObjective(o, logObjectives, objectives)
    if type(logObjectives) ~= "table" or #logObjectives == 0 then return nil end
    -- 1) по названию цели в тексте
    local name = lower(o.name)
    if name and #name > 2 then
        for _, lo in ipairs(logObjectives) do
            local text = lower(lo.text)
            if text and string.find(text, name, 1, true) then return lo end
        end
    end
    -- 2) по порядку среди целей того же типа
    local wanted = TYPE_MAP[o.type]
    if wanted and objectives then
        local k = 0
        for _, other in ipairs(objectives) do
            if TYPE_MAP[other.type] == wanted then k = k + 1 end
            if other == o then break end
        end
        local seen = 0
        for _, lo in ipairs(logObjectives) do
            if lo.type == wanted or (wanted == "event" and lo.type == "log") then
                seen = seen + 1
                if seen == k then return lo end
            end
        end
    end
    -- 3) по общему порядку, если количество совпадает
    if objectives and #objectives == #logObjectives then
        return logObjectives[o.index]
    end
    return nil
end

-- ---------------------------------------------------------------------------
-- Геометрия точек
-- ---------------------------------------------------------------------------
local function Dist(a, b)
    if not a or not b or a.inst ~= b.inst then return math.huge end
    local dx, dy = a.wx - b.wx, a.wy - b.wy
    return math.sqrt(dx * dx + dy * dy)
end
Planner.Dist = Dist

local function Closest(points, anchor, inst)
    local best, bestD = nil, math.huge
    for i = 1, #points do
        local p = points[i]
        if p.inst == inst then
            local d = anchor and Dist(p, anchor) or 0
            if d < bestD then best, bestD = p, d end
        end
    end
    return best, bestD
end

--- Лучшее скопление спавнов: плотность минус удалённость от якоря
local function BestCluster(points, anchor, inst)
    local pts = {}
    for i = 1, #points do
        if points[i].inst == inst then pts[#pts + 1] = points[i] end
        if #pts >= 250 then break end
    end
    if #pts == 0 then return nil end
    if #pts == 1 then return pts[1] end
    local r2 = CLUSTER_RADIUS * CLUSTER_RADIUS
    local best, bestScore, bestMembers = nil, -math.huge, nil
    for i = 1, #pts do
        local p = pts[i]
        local count, sx, sy = 0, 0, 0
        for j = 1, #pts do
            local o = pts[j]
            local dx, dy = p.wx - o.wx, p.wy - o.wy
            if dx * dx + dy * dy <= r2 then
                count = count + 1
                sx, sy = sx + o.wx, sy + o.wy
            end
        end
        local d = anchor and Dist(p, anchor) or 0
        -- до 8 спавнов плотность важна, дальше — почти не важна; расстояние штрафует
        local score = math.min(count, 8) * 60 + math.min(count, 30) * 4 - d
        if score > bestScore then
            bestScore, best = score, p
            bestMembers = { cx = sx / count, cy = sy / count }
        end
        if i % 50 == 0 then Yield() end
    end
    -- точка спавна, ближайшая к центру скопления (у неё есть координаты карты)
    local center = { inst = inst, wx = bestMembers.cx, wy = bestMembers.cy }
    local nearest = Closest(pts, center, inst) or best
    return nearest
end

-- ---------------------------------------------------------------------------
-- Отбор квестов
-- ---------------------------------------------------------------------------
local function PositiveIds(list)
    local r = {}
    if type(list) == "table" then
        for _, id in ipairs(list) do if id and id > 0 then r[#r + 1] = id end end
    end
    return r
end

--- Статические условия: раса, класс, профессии, репутация, повторяемость
-- Служебные категории квестов (zoneOrSort < 0, ключи QuestieDB.sortKeys из Questie):
-- праздники и события, военная кампания Ан'Киража, репутационные сдачи,
-- наградные письма, вторжения, поля боя, профессии. Для прокачки это мусор.
local JUNK_SORTS = {
    [-1] = true,     -- EPIC
    [-21] = true,    -- HALLOWS_END
    [-22] = true,    -- SEASONAL
    [-24] = true,    -- HERBALISM
    [-25] = true,    -- BATTLEGROUNDS
    [-41] = true,    -- DAY_OF_THE_DEAD
    [-101] = true,   -- FISHING
    [-121] = true,   -- BLACKSMITHING
    [-181] = true,   -- ALCHEMY
    [-182] = true,   -- LEATHERWORKING
    [-201] = true,   -- ENGINEERING
    [-221] = true,   -- TREASURE_MAP
    [-241] = true,   -- TOURNAMENT
    [-264] = true,   -- TAILORING
    [-284] = true,   -- SPECIAL (наградные письма, Детская неделя и т.п.)
    [-304] = true,   -- COOKING
    [-324] = true,   -- FIRST_AID
    [-344] = true,   -- LEGENDARY
    [-364] = true,   -- DARKMOON_FAIRE
    [-365] = true,   -- AHN_QIRAJ_WAR
    [-366] = true,   -- LUNAR_FESTIVAL
    [-367] = true,   -- REPUTATION (сдачи знаков отличия и т.п.)
    [-368] = true,   -- INVASION
    [-369] = true,   -- MIDSUMMER
    [-370] = true,   -- BREWFEST
    [-374] = true,   -- NOBLEGARDEN
    [-375] = true,   -- PILGRIMS_BOUNTY
    [-376] = true,   -- LOVE_IS_IN_THE_AIR
    [-378] = true,   -- CHILDRENS_WEEK
    [-379] = true,   -- FIRELANDS_INVASION
    [-402] = true,   -- HARVEST_FESTIVAL
    [-404] = true,   -- WINTER_VEIL
    [-641] = true,   -- NIGHTMARE_INCURSIONS
    [-644] = true,   -- BLACKROCK_ERUPTION
    [-1000] = true,  -- SPECIALTEMP
}

-- Квест выше уровня персонажа на столько уровней в маршрут не попадает
-- (отсекает квесты с низким требуемым уровнем, но уровнем квеста 60)
local MAX_QUEST_LEVEL_GAP = 10

--- Мусорный квест: вырезанный, повторяемый, служебной категории или заведомо не по уровню
function Planner.IsJunk(q, level)
    if q.removed then return true, "removed" end
    -- specialFlags: 1 = Repeatable, 4 = Monthly reset (тоже повторяемый)
    if q.repeatable or (q.specialFlags and q.specialFlags % 2 == 1) then return true, "repeatable" end
    if q.zoneOrSort and JUNK_SORTS[q.zoneOrSort] then return true, "category" end
    if level and q.questLevel and q.questLevel > level + MAX_QUEST_LEVEL_GAP then return true, "toohigh" end
    return false
end

function Planner.StaticEligible(q, ctx)
    local junk, why = Planner.IsJunk(q, ctx.level)
    if junk then return false, why end
    if ctx.excluded and ctx.excluded[q.id] then return false, "excluded" end
    if q.requiredRaces ~= 0 and ctx.raceMask ~= 0 and not Data.HasBit(q.requiredRaces, ctx.raceMask) then
        return false, "race"
    end
    if q.requiredClasses ~= 0 and ctx.classMask ~= 0 and not Data.HasBit(q.requiredClasses, ctx.classMask) then
        return false, "class"
    end
    if q.requiredSkill then return false, "skill" end
    if q.requiredMinRep then return false, "rep" end
    if q.requiredSpell and q.requiredSpell ~= 0 then return false, "spell" end
    if q.parentQuest and q.parentQuest ~= 0 then return false, "parent" end
    if q.requiredMaxLevel and q.requiredMaxLevel ~= 0 and q.requiredMaxLevel < ctx.level then
        return false, "maxlevel"
    end
    if Data.QuestInDungeon(q) then return false, "dungeon" end
    -- Квесты в инстансах (в т.ч. на полях боя) в открытом мире не выполнить.
    if Data.IsInstanceArea(q.zoneOrSort) then return false, "instance" end
    if Data.StartsFromItem(q) then return false, "item-start" end
    return true
end

local function PrereqsOk(q, isDone)
    local group = PositiveIds(q.preQuestGroup)
    for _, id in ipairs(group) do
        if not isDone(id) then return false end
    end
    local single = PositiveIds(q.preQuestSingle)
    if #single > 0 then
        local any = false
        for _, id in ipairs(single) do
            if isDone(id) then any = true break end
        end
        if not any then return false end
    end
    return true
end
Planner.PrereqsOk = PrereqsOk

--- Доступен ли квест прямо сейчас (для анализа «Доступно сейчас»)
function Planner.IsAvailableNow(q, ctx)
    if ctx.completed[q.id] or ctx.log[q.id] then return false end
    if not Planner.StaticEligible(q, ctx) then return false end
    if q.requiredLevel > ctx.level then return false end
    if q.questLevel <= Planner.GrayLevel(ctx.level) then return false end
    for _, id in ipairs(PositiveIds(q.exclusiveTo)) do
        if ctx.completed[id] or ctx.log[id] then return false end
    end
    if q.nextQuestInChain and q.nextQuestInChain ~= 0 and ctx.completed[q.nextQuestInChain] then return false end
    if q.breadcrumbForQuestId and q.breadcrumbForQuestId ~= 0 then
        local t = q.breadcrumbForQuestId
        if ctx.completed[t] or ctx.log[t] then return false end
    end
    return PrereqsOk(q, function(id) return ctx.completed[id] end)
end

function Planner.CountAvailable(ctx)
    Data, Geo = ns.Data, ns.Geo
    local n = 0
    for i, qid in ipairs(Data.AllQuestIds()) do
        local q = Data.Quest(qid)
        if q and Planner.IsAvailableNow(q, ctx) then n = n + 1 end
        if i % 200 == 0 then Yield() end
    end
    return n
end

-- ---------------------------------------------------------------------------
-- Построение плана квеста (точки взятия, целей, сдачи)
-- ---------------------------------------------------------------------------
local function GiverPoint(entries, anchor, inst, faction)
    local letter = (faction == "Alliance") and "A" or ((faction == "Horde") and "H" or nil)
    local best, bestD, bestEntry = nil, math.huge, nil
    for _, e in ipairs(entries) do
        local friendly = true
        if e.kind == "Npc" and letter then
            local f = Data.NpcFriendlyTo(e.id)
            if f and f ~= "" and not string.find(f, letter, 1, true) then friendly = false end
        end
        if friendly then
            local p, d = Closest(e.points, anchor, inst)
            if p and d < bestD then best, bestD, bestEntry = p, d, e end
        end
    end
    return best, bestEntry
end

--- Короткая длина обхода точек (ближайший сосед) — оценка «стоимости» квеста
local function TourLength(start, points, finish)
    local remaining = {}
    for i = 1, #points do remaining[i] = points[i] end
    local pos, total = start, 0
    while #remaining > 0 do
        local bi, bd = 1, math.huge
        for i = 1, #remaining do
            local d = Dist(pos, remaining[i])
            if d < bd then bi, bd = i, d end
        end
        total = total + bd
        pos = table.remove(remaining, bi)
    end
    if finish then total = total + Dist(pos, finish) end
    return total
end

local function BuildQuestPlan(q, ctx, inst, inLog, radius)
    local plan = { id = q.id, q = q, inLog = inLog ~= nil, objs = {} }
    local anchor = ctx.pos

    if not inLog then
        local p, entry = GiverPoint(Data.Starters(q), anchor, inst, ctx.faction)
        if not p then return nil, "no-starter" end
        if Dist(p, ctx.pos) > (radius or ctx.settings.searchRadius or 2500) then return nil, "far" end
        plan.accept = p
        plan.acceptName = entry and entry.name
        anchor = p
    end

    local objectives = Data.Objectives(q)
    plan.objectives = objectives
    local logObjectives = inLog and inLog.objectives
    local logComplete = inLog and inLog.complete
    local points = {}
    for _, o in ipairs(objectives) do
        local done = false
        if logComplete then
            done = true
        elseif logObjectives then
            local lo = Planner.MatchObjective(o, logObjectives, objectives)
            if lo and lo.finished then done = true end
        end
        if not done then
            if o.elite and not ctx.settings.allowElite and not inLog then return nil, "elite" end
            local p = BestCluster(o.points or {}, anchor, inst)
            if p then
                plan.objs[#plan.objs + 1] = { point = p, o = o }
                points[#points + 1] = p
            elseif not inLog then
                if o.points and #o.points > 0 then
                    -- цели на другом континенте
                    return nil, "objective-elsewhere"
                end
                -- Цель не находится в мире: сдача марок с поля боя, покупные
                -- предметы и т.п. Без неё квест не выполнить — в маршрут не берём,
                -- иначе он превращается в фиктивное «взять и сразу сдать».
                return nil, "objective-nowhere"
            end
        end
    end

    local fin, finEntry = GiverPoint(Data.Finishers(q), points[#points] or anchor, inst, ctx.faction)
    if not fin then return nil, "no-finisher" end
    plan.turnin = fin
    plan.turnName = finEntry and finEntry.name

    plan.detour = TourLength(plan.accept or anchor, points, fin)
    if not inLog and plan.detour > (ctx.settings.maxDetour or 1400) then return nil, "detour" end
    return plan
end

-- ---------------------------------------------------------------------------
-- Сбор кандидатов
-- ---------------------------------------------------------------------------
local function CollectCandidates(ctx, inst, radius)
    local plans, byId = {}, {}
    local settings = ctx.settings
    local maxLevel = ctx.level + (settings.levelsAhead or 3)
    local stats = {}

    local function add(plan)
        plans[#plans + 1] = plan
        byId[plan.id] = plan
    end

    -- квесты из журнала
    for qid, entry in pairs(ctx.log) do
        local q = Data.Quest(qid)
        if q and not (ctx.excluded and ctx.excluded[qid]) then
            local plan = BuildQuestPlan(q, ctx, inst, entry, radius)
            if plan then add(plan) end
        end
    end

    -- доступные и открывающиеся по цепочкам квесты
    local ids = Data.AllQuestIds()
    local gray = Planner.GrayLevel(ctx.level)
    for i, qid in ipairs(ids) do
        if not ctx.completed[qid] and not ctx.log[qid] then
            local q = Data.Quest(qid)
            if q and q.requiredLevel <= maxLevel and q.questLevel > gray then
                local ok, why = Planner.StaticEligible(q, ctx)
                if ok then
                    local plan
                    plan, why = BuildQuestPlan(q, ctx, inst, nil, radius)
                    if plan then add(plan) end
                end
                stats[why or "ok"] = (stats[why or "ok"] or 0) + 1
            end
        end
        if i % 100 == 0 then Yield() end
    end
    return plans, byId, stats
end

-- ---------------------------------------------------------------------------
-- Симуляция и проверка последовательности задач
-- ---------------------------------------------------------------------------
-- Задача: { kind = "A"|"D"|"T", plan, point, obj }

local function NewState(ctx)
    return {
        level = ctx.level,
        xp = ctx.xp or 0,
        logCount = ctx.logCount or 0,
        done = {},       -- сданные в симуляции квесты
        active = {},     -- [qid] = число невыполненных целей
        dropped = {},    -- [qid] = true — квест стал недоступен
    }
end

local function IsDoneFn(ctx, state)
    return function(id) return ctx.completed[id] or state.done[id] end
end

--- Можно ли взять квест в текущем состоянии симуляции
local function CanAccept(plan, ctx, state, isDone)
    local q = plan.q
    if state.dropped[q.id] then return false end
    if q.requiredLevel > state.level then return false end
    if state.logCount >= (ctx.maxLog or 20) then return false end
    if not PrereqsOk(q, isDone) then return false end
    for _, id in ipairs(PositiveIds(q.exclusiveTo)) do
        if isDone(id) or state.active[id] or ctx.log[id] then return false end
    end
    if q.breadcrumbForQuestId and q.breadcrumbForQuestId ~= 0 then
        local t = q.breadcrumbForQuestId
        if isDone(t) or state.active[t] then return false end
    end
    return true
end

local function ApplyTask(task, ctx, state)
    local plan = task.plan
    if task.kind == "A" then
        state.active[plan.id] = #plan.objs
        state.logCount = state.logCount + 1
    elseif task.kind == "D" then
        state.active[plan.id] = (state.active[plan.id] or 1) - 1
    else
        state.active[plan.id] = nil
        state.done[plan.id] = true
        state.logCount = state.logCount - 1
        AddXP(state, Data.QuestXP(plan.id, state.level))
        -- серые квесты, которые ещё не взяты, выпадают из плана
        local gray = Planner.GrayLevel(state.level)
        state.grayLevel = gray
    end
end

--- Проверка последовательности. Возвращает true и длину пути, либо false.
local function Validate(order, ctx, start)
    local state = NewState(ctx)
    local isDone = IsDoneFn(ctx, state)
    local accepted, dcount = {}, {}
    local pos, length = start, 0
    for i = 1, #order do
        local t = order[i]
        local plan = t.plan
        local id = plan.id
        if t.kind == "A" then
            if accepted[id] or not CanAccept(plan, ctx, state, isDone) then return false end
            if plan.q.questLevel <= Planner.GrayLevel(state.level) then return false end
            accepted[id] = true
        elseif t.kind == "D" then
            if not (accepted[id] or plan.inLog) then return false end
            dcount[id] = (dcount[id] or 0) + 1
        else
            if not (accepted[id] or plan.inLog) then return false end
            if (dcount[id] or 0) < #plan.objs then return false end
        end
        if plan.inLog and state.active[id] == nil and t.kind ~= "A" and not state.done[id] then
            state.active[id] = #plan.objs
        end
        ApplyTask(t, ctx, state)
        length = length + Dist(pos, t.point)
        pos = t.point
    end
    return true, length
end

-- ---------------------------------------------------------------------------
-- Жадное построение
-- ---------------------------------------------------------------------------
local function Greedy(plans, ctx, start)
    local settings = ctx.settings
    local state = NewState(ctx)
    local isDone = IsDoneFn(ctx, state)
    local maxQuests = settings.maxQuests or 30
    local levelCap = ctx.level + (settings.levelsAhead or 3)

    -- открытые задачи по квестам
    local progress = {}  -- [qid] = { accepted, objsDone = {}, nDone }
    for _, plan in ipairs(plans) do
        progress[plan.id] = { accepted = plan.inLog, objsDone = {}, nDone = 0 }
        if plan.inLog then state.active[plan.id] = #plan.objs end
    end

    local order, pos = {}, start
    local acceptedNew = 0
    local guard = 0

    while guard < 2000 do
        guard = guard + 1
        local best, bestCost = nil, math.huge
        local allowNew = acceptedNew < maxQuests and state.level < levelCap
        local gray = Planner.GrayLevel(state.level)

        for _, plan in ipairs(plans) do
            local pr = progress[plan.id]
            if not state.done[plan.id] and not state.dropped[plan.id] then
                if not pr.accepted then
                    if allowNew then
                        if plan.q.questLevel <= gray then
                            state.dropped[plan.id] = true
                        elseif CanAccept(plan, ctx, state, isDone) then
                            local d = Dist(pos, plan.accept)
                            local cost = d
                            if d > HUB_RADIUS then
                                -- новый квест «далеко»: учитываем его собственную длину
                                cost = d + 0.35 * plan.detour
                            end
                            if cost < bestCost then
                                best, bestCost = { kind = "A", plan = plan, point = plan.accept }, cost
                            end
                        end
                    end
                else
                    if pr.nDone < #plan.objs then
                        for i, ob in ipairs(plan.objs) do
                            if not pr.objsDone[i] then
                                local cost = Dist(pos, ob.point)
                                if cost < bestCost then
                                    best, bestCost = { kind = "D", plan = plan, point = ob.point, obj = ob, objIndex = i }, cost
                                end
                            end
                        end
                    else
                        local d = Dist(pos, plan.turnin)
                        local cost = (d <= HUB_RADIUS) and d * 0.5 or d * 0.9
                        if cost < bestCost then
                            best, bestCost = { kind = "T", plan = plan, point = plan.turnin }, cost
                        end
                    end
                end
            end
        end

        if not best then break end
        local pr = progress[best.plan.id]
        if best.kind == "A" then
            pr.accepted = true
            acceptedNew = acceptedNew + 1
        elseif best.kind == "D" then
            pr.objsDone[best.objIndex] = true
            pr.nDone = pr.nDone + 1
        end
        ApplyTask(best, ctx, state)
        order[#order + 1] = best
        pos = best.point
        if guard % 20 == 0 then Yield() end
    end
    return order
end

-- ---------------------------------------------------------------------------
-- Улучшение: перенос отдельных шагов (Or-opt) в окне ±W позиций
-- ---------------------------------------------------------------------------
local function PathLength(order, start)
    local pos, len = start, 0
    for i = 1, #order do
        len = len + Dist(pos, order[i].point)
        pos = order[i].point
    end
    return len
end

local function Improve(order, ctx, start, maxPasses)
    local W = 25
    local n = #order
    if n < 3 then return order end
    local function P(i)
        if i == 0 then return start end
        return order[i].point
    end
    for _ = 1, maxPasses do
        local improved = false
        for i = 1, n do
            local t = order[i]
            local prev, nxt = P(i - 1), (i < n) and order[i + 1].point or nil
            -- выигрыш от удаления шага i
            local removeGain = Dist(prev, t.point) + (nxt and Dist(t.point, nxt) or 0) - (nxt and Dist(prev, nxt) or 0)
            if removeGain > 5 then
                local bestJ, bestDelta = nil, -5
                local lo, hi = math.max(0, i - W), math.min(n, i + W)
                for j = lo, hi do
                    -- вставка после позиции j (в исходной нумерации), j ~= i, i-1
                    if j ~= i and j ~= i - 1 then
                        local a = P(j)
                        local b = (j + 1 <= n) and order[j + 1].point or nil
                        if j + 1 == i then b = nxt end
                        local insertCost = Dist(a, t.point) + (b and Dist(t.point, b) or 0) - (b and Dist(a, b) or 0)
                        local delta = insertCost - removeGain
                        if delta < bestDelta then
                            -- проверяем ограничения
                            local cand = {}
                            for k = 1, n do
                                if k ~= i then cand[#cand + 1] = order[k] end
                                if k == j then cand[#cand + 1] = t end
                            end
                            if j == 0 then table.insert(cand, 1, t) end
                            if #cand == n and Validate(cand, ctx, start) then
                                bestJ, bestDelta = cand, delta
                            end
                        end
                    end
                end
                if bestJ then
                    order = bestJ
                    improved = true
                end
            end
            if i % 5 == 0 then Yield() end
        end
        if not improved then break end
    end
    return order
end

-- ---------------------------------------------------------------------------
-- Формирование шагов маршрута
-- ---------------------------------------------------------------------------
local function ObjectiveLabel(o)
    local L = ns.L
    local name = o.name or L.UNKNOWN_TARGET
    if o.type == "kill" then return string.format(L.KILL, name)
    elseif o.type == "loot" then return string.format(L.LOOT, name)
    elseif o.type == "object" then return string.format(L.USE, name)
    elseif o.type == "explore" then return L.EXPLORE .. (o.name and (": " .. o.name) or "")
    end
    return name
end

local function ToSteps(order, ctx)
    local steps = {}
    local state = NewState(ctx)
    for _, plan in ipairs(order) do
        if plan.plan.inLog and state.active[plan.plan.id] == nil then state.active[plan.plan.id] = #plan.plan.objs end
    end
    for _, t in ipairs(order) do
        ApplyTask(t, ctx, state)
        local p = t.point
        local plan = t.plan
        local step = {
            t = t.kind, q = plan.id, name = plan.q.name, qlvl = plan.q.questLevel,
            map = p.map, x = p.x, y = p.y, inst = p.inst, wx = p.wx, wy = p.wy,
            lvl = LevelFraction(state),
        }
        if t.kind == "A" then
            step.target = plan.acceptName
        elseif t.kind == "T" then
            step.target = plan.turnName
            step.xp = Data.QuestXP(plan.id, state.level)
        else
            local o = t.obj.o
            step.target = ObjectiveLabel(o)
            step.oname = o.name
            step.otype = o.type
            step.oidx = o.index
            step.oidxs = { o.index }
        end
        local prev = steps[#steps]
        if step.t == "D" and prev and prev.t == "D" and prev.q == step.q and prev.target == step.target
            and prev.map == step.map and math.abs(prev.x - step.x) < 0.002 and math.abs(prev.y - step.y) < 0.002 then
            -- две цели с одинаковым названием в одной точке — один шаг
            prev.oidxs[#prev.oidxs + 1] = step.oidx
            prev.lvl = step.lvl
        else
            steps[#steps + 1] = step
        end
    end
    return steps, LevelFraction(state)
end

-- ---------------------------------------------------------------------------
-- Публичный вход
-- ---------------------------------------------------------------------------

--- Построить маршрут по снимку ctx. Возвращает route или nil, причина.
-- Вызывается внутри корутины (ns.RunAsync) — регулярно отдаёт управление.
function Planner.Build(ctx)
    Data, Geo = ns.Data, ns.Geo
    if not Data.IsAvailable() then return nil, "nodb" end
    if not ctx.pos then return nil, "nopos" end
    local inst = ctx.pos.inst

    -- Собираем планы сразу по всему континенту, а Greedy запускаем кольцами
    -- вокруг персонажа: локальные квесты всё равно идут первыми, но когда
    -- район исчерпан, маршрут продолжается в следующем хабе.
    local maxRadius = math.max(ctx.settings.searchRadius or 2500, MAX_SEARCH_RADIUS)
    local plans, byId, stats = CollectCandidates(ctx, inst, maxRadius)
    if #plans == 0 then return nil, "empty", stats end

    local function buildAt(radius)
        local subset = {}
        for _, p in ipairs(plans) do
            if p.inLog or not p.accept or Dist(p.accept, ctx.pos) <= radius then
                subset[#subset + 1] = p
            end
        end
        if #subset == 0 then return nil end

        local order = Greedy(subset, ctx, ctx.pos)
        if #order == 0 then return nil end

        local before = PathLength(order, ctx.pos)
        if Validate(order, ctx, ctx.pos) then
            order = Improve(order, ctx, ctx.pos, 3)
        end
        local after = PathLength(order, ctx.pos)

        local steps, endLevel = ToSteps(order, ctx)
        local quests = {}
        local nq = 0
        for _, s in ipairs(steps) do
            if not quests[s.q] then quests[s.q] = true nq = nq + 1 end
        end
        return {
            steps = steps,
            quests = nq,
            length = after,
            lengthGreedy = before,
            endLevel = endLevel,
            inst = inst,
            startLevel = ctx.level,
            format = ns.ROUTE_FORMAT,
            built = time and time() or 0,
            candidates = #subset,
            stats = stats,
        }
    end

    local radius = ctx.settings.searchRadius or 2500
    local route = buildAt(radius)
    if not route or route.quests < MIN_LOCAL_QUESTS then
        -- Локальный район исчерпан: набираем горизонт планирования целиком.
        -- Начинаем с большего радиуса и идём к следующему хабу, пока не наберём
        -- maxQuests (или не упрёмся в размер континента).
        local target = ctx.settings.maxQuests or 30
        while radius < maxRadius do
            radius = math.min(radius * 2, maxRadius)
            local expanded = buildAt(radius)
            if expanded then route = expanded end
            if route and route.quests >= target then break end
        end
    end

    if not route then return nil, "empty", stats end
    return route
end

Planner._internal = { Validate = Validate, Greedy = Greedy, CollectCandidates = CollectCandidates, PathLength = PathLength,
    BuildQuestPlan = BuildQuestPlan }
