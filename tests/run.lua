-- Офлайн-тест планировщика ForeverRoute на реальной базе QuestieDB.
-- Запуск: lua5.1 tests/run.lua <путь к QuestieDB>   (по умолчанию /tmp/QuestieDB)
local function addonRoot(script, fileName)
    script = (script or ""):gsub("\\", "/")
    local root = script:match("^(.*)/tests/" .. fileName .. "$")
    if root then return root end
    local dir = script:match("^(.*)/[^/]+$")
    if not dir or dir == "tests" then return "." end
    if dir:match("/tests$") then return dir:sub(1, -7) end
    return dir
end
local ADDON = addonRoot(arg and arg[0], "run%.lua")
local QDB = arg[1] or "/tmp/QuestieDB"

local scenarios = {
    { name = "Human Warrior lvl1, Northshire", faction = "Alliance", raceId = 1, raceFile = "Human", classFile = "WARRIOR", level = 1, map = 1429, x = 0.482, y = 0.425 },
    { name = "Orc Warrior lvl1, Valley of Trials", faction = "Horde", raceId = 2, raceFile = "Orc", classFile = "WARRIOR", level = 1, map = 1411, x = 0.436, y = 0.689 },
    { name = "Dwarf Hunter lvl6, Kharanos", faction = "Alliance", raceId = 3, raceFile = "Dwarf", classFile = "HUNTER", level = 6, map = 1426, x = 0.466, y = 0.537 },
    { name = "Tauren Druid lvl1, Camp Narache", faction = "Horde", raceId = 6, raceFile = "Tauren", classFile = "DRUID", level = 1, map = 1412, x = 0.448, y = 0.772 },
    { name = "Dwarf Rogue lvl10, Ironforge (junk check)", faction = "Alliance", raceId = 3, raceFile = "Dwarf", classFile = "ROGUE", level = 10, map = 1426, x = 0.53, y = 0.35, completedAllBelow = 8,
      junk = { 8795, 8517, 8518, 8511, 8499, 60860, 8811, 171, 172, 8653 }, notJunk = { 7, 783, 179, 3361 } },
    { name = "Human Mage lvl12, Westfall", faction = "Alliance", raceId = 1, raceFile = "Human", classFile = "MAGE", level = 12, map = 1436, x = 0.56, y = 0.47, completedAllBelow = 9 },
    -- Регрессия: у Фельдмаршала Корлиана в QuestieDB висят 18 вырезанных «Hinterlands Mission» —
    -- они не должны попадать в маршрут (квестов нет в клиенте).
    { name = "Human Warrior lvl47, Hinterlands (removed quests)", faction = "Alliance", raceId = 1, raceFile = "Human", classFile = "WARRIOR", level = 47, map = 1425, x = 0.614, y = 0.344, completedAllBelow = 40, log = { 2990 }, minQuests = 10,
      noQuests = { 98895, 98897, 98899, 98901 }, planRejects = { { 98897, "objective-nowhere" } } },
    -- Регрессия: рядом с персонажем квесты закончились, а в мире ещё есть.
    -- Маршрут должен расширить радиус и продолжить, но без PvP-сдачи марок.
    { name = "Gnome Warlock lvl47, Hinterlands (route continues)", faction = "Alliance", raceId = 7, raceFile = "Gnome", classFile = "WARLOCK", level = 47, map = 1425, x = 0.614, y = 0.344, completedAllBelow = 40, log = { 2990 }, minQuests = 10,
      noQuests = { 98895, 98897, 98899, 98901 } },
}

local EK = { [1416]=1,[1417]=1,[1418]=1,[1419]=1,[1420]=1,[1421]=1,[1422]=1,[1423]=1,[1424]=1,[1425]=1,[1426]=1,[1427]=1,[1428]=1,[1429]=1,[1430]=1,[1431]=1,[1432]=1,[1433]=1,[1434]=1,[1435]=1,[1436]=1,[1437]=1,[1453]=1,[1455]=1,[1458]=1 }

local function loadQuestieDB(sc)
    -- emulator ожидает относительные пути от корня QuestieDB
    package.path = QDB .. "/?.lua;" .. package.path
    local emulator = dofile(QDB .. "/emulator/metadata.lua")
    local client = dofile(QDB .. "/emulator/client.lua")
    local config = dofile(QDB .. "/src/config.lua")
    client.install({ expansion = "Forever", faction = sc.faction, raceId = sc.raceId, raceFile = sc.raceFile,
        classFile = sc.classFile, className = sc.classFile, level = sc.level })
    local lib = emulator.loadAddon(config.addonName .. ".toc", config.addonName)
    _G.LibQuestieDB = lib
    return lib
end

local function installWowStubs(sc, state)
    local noop = function() end
    local frameMT = {}
    frameMT.__index = function() return noop end
    _G.CreateFrame = function() return setmetatable({}, frameMT) end
    _G.debugprofilestop = function() return os.clock() * 1000 end
    _G.issecretvalue = nil
    _G.UnitXP = function() return state.xp end
    _G.UnitXPMax = function() return 400 end
    _G.UnitLevel = function() return state.level end
    _G.GetPlayerFacing = function() return 0 end
    _G.IsInInstance = function() return false end
    _G.CreateVector2D = function(x, y) return { x = x, y = y, GetXY = function(self) return self.x, self.y end } end
    _G.loadstring = loadstring
    _G.C_Map = {
        GetWorldPosFromMapPos = function(map, v)
            local inst = EK[map] and 0 or 1
            local ox, oy = (map % 7) * 3000, math.floor((map % 49) / 7) * 3000
            -- X — север (уменьшается с ростом y карты), Y — запад (уменьшается с ростом x карты)
            return inst, CreateVector2D(ox - v.y * 2700, oy - v.x * 4000)
        end,
        GetBestMapForUnit = function() return state.map end,
        GetPlayerMapPosition = function() return CreateVector2D(state.x, state.y) end,
        GetMapInfo = function(m) return { name = "Map" .. m, mapType = 3, parentMapID = 0 } end,
    }
    _G.C_QuestLog = {
        GetAllCompletedQuestIDs = function()
            local t = {} for q in pairs(state.completed) do t[#t + 1] = q end return t
        end,
        IsQuestFlaggedCompleted = function(q) return state.completed[q] == true end,
        IsOnQuest = function(q) return state.log[q] ~= nil end,
        GetNumQuestLogEntries = function() return #state.logOrder end,
        GetInfo = function(i) local q = state.logOrder[i] return q and { questID = q, title = "q" .. q } end,
        GetQuestObjectives = function(q) return state.log[q] and state.log[q].objectives or {} end,
        IsComplete = function(q) return state.log[q] and state.log[q].complete end,
        IsFailed = function() return false end,
        GetMaxNumQuestsCanAccept = function() return 20 end,
    }
end

local function newNs()
    local ns = {}
    local files = { "Locales.lua", "Core.lua", "Geo.lua", "Data.lua", "Player.lua", "Planner.lua", "Route.lua" }
    for _, f in ipairs(files) do
        local chunk = assert(loadfile(ADDON .. "/" .. f))
        chunk("ForeverRoute", ns)
    end
    ns.db = ns.ApplyDefaults({}, ns.defaults)
    ns.char = ns.ApplyDefaults({}, ns.charDefaults)
    ns.Yield = function() end
    ns.Print = function(fmt, ...) end
    return ns
end

local failures = 0
local function check(cond, msg)
    if not cond then failures = failures + 1 print("  FAIL: " .. msg) end
end

for _, sc in ipairs(scenarios) do
    print("=== " .. sc.name)
    local lib = loadQuestieDB(sc)
    local state = { level = sc.level, xp = 0, map = sc.map, x = sc.x, y = sc.y, completed = {}, log = {}, logOrder = {} }
    for _, qid in ipairs(sc.log or {}) do
        state.log[qid] = { complete = false, objectives = {} }
        state.logOrder[#state.logOrder + 1] = qid
    end
    installWowStubs(sc, state)
    local ns = newNs()
    if sc.searchRadius then ns.db.searchRadius = sc.searchRadius end
    assert(ns.Data.Init(), "Data.Init failed")

    if sc.completedAllBelow then
        -- грубая имитация прокачки: все доступные квесты ниже уровня считаются сделанными
        for _, qid in ipairs(ns.Data.AllQuestIds()) do
            local q = ns.Data.Quest(qid)
            if q and (q.questLevel or 0) > 0 and q.questLevel < sc.completedAllBelow and ns.Planner.StaticEligible(q, ns.Player.Snapshot()) then
                state.completed[qid] = true
            end
        end
    end

    for _, qid in ipairs(sc.junk or {}) do
        local q = ns.Data.Quest(qid)
        check(q and ns.Planner.IsJunk(q, sc.level), "junk filter: " .. qid .. " " .. tostring(q and q.name))
    end
    for _, qid in ipairs(sc.notJunk or {}) do
        local q = ns.Data.Quest(qid)
        check(q and not ns.Planner.IsJunk(q, sc.level), "not junk: " .. qid .. " " .. tostring(q and q.name))
    end

    local ctx = ns.Player.Snapshot()
    for _, r in ipairs(sc.planRejects or {}) do
        local q = ns.Data.Quest(r[1])
        local plan, why = ns.Planner._internal.BuildQuestPlan(q, ctx, ctx.pos.inst, nil, 40000)
        check(not plan and why == r[2], "plan reject " .. r[1] .. ": " .. tostring(why))
    end
    local t0 = os.clock()
    local avail = ns.Planner.CountAvailable(ctx)
    local route, reason = ns.Planner.Build(ctx)
    local dt = os.clock() - t0
    print(string.format("  available now: %d, build time %.2fs", avail, dt))
    check(route ~= nil, "route built (" .. tostring(reason) .. ")")
    if route then
        print(string.format("  steps %d, quests %d, length %d yd (greedy %d), level %.1f -> %.1f, candidates %s",
            #route.steps, route.quests, route.length, route.lengthGreedy or -1, route.startLevel or 0, route.endLevel or 0, tostring(route.candidates)))
        -- порядок A < D < T, лимит журнала, цепочки
        local pos, inLog, maxLog = {}, 0, 0
        for i, s in ipairs(route.steps) do
            pos[s.q] = pos[s.q] or {}
            local p = pos[s.q]
            if s.t == "A" then p.A = i inLog = inLog + 1
            elseif s.t == "D" then p.D = p.D or i p.Dlast = i
            else p.T = i inLog = inLog - 1 end
            if inLog > maxLog then maxLog = inLog end
        end
        check(maxLog <= 20, "log cap (" .. maxLog .. ")")
        for q, p in pairs(pos) do
            check(p.T ~= nil, "quest " .. q .. " has turn-in")
            if p.A and p.T then check(p.A < p.T, "A<T for " .. q) end
            if p.D and p.A then check(p.A < p.D, "A<D for " .. q) end
            if p.Dlast and p.T then check(p.Dlast < p.T, "D<T for " .. q) end
            local qq = ns.Data.Quest(q)
            if qq and qq.preQuestSingle then
                for _, pre in ipairs(qq.preQuestSingle) do
                    if pos[pre] and pos[pre].T then check(pos[pre].T < (p.A or 0), "chain " .. pre .. " before " .. q) end
                end
            end
            check(not state.completed[q], "quest " .. q .. " not already completed")
            check(qq and not ns.Planner.IsJunk(qq, sc.level), "quest " .. q .. " is not junk (" .. tostring(qq and qq.name) .. ")")
            check(qq and qq.questLevel <= sc.level + 10, "quest " .. q .. " level " .. tostring(qq and qq.questLevel))
        end
        for i = 1, math.min(#route.steps, 14) do
            local s = route.steps[i]
            print(string.format("   %2d %s [%d] %-34s %s  (%.1f,%.1f) lvl %.1f", i, s.t, s.qlvl or 0, (s.name or "?"):sub(1, 34),
                (s.target or ""):sub(1, 30), (s.x or 0) * 100, (s.y or 0) * 100, s.lvl or 0))
        end
        for _, qid in ipairs(sc.noQuests or {}) do
            check(not pos[qid], "quest " .. qid .. " must not be in route")
        end
        if sc.minQuests then
            check(route.quests >= sc.minQuests,
                "route continues beyond local hub (" .. route.quests .. " < " .. sc.minQuests .. ")")
        end

        -- имитация прохождения через Route
        ns.Route.Set(route)
        local guard = 0
        while ns.Route.Current() and guard < 500 do
            guard = guard + 1
            local s = ns.Route.Current()
            if s.t == "A" then
                state.log[s.q] = { complete = false, objectives = {} }
                table.insert(state.logOrder, s.q)
            elseif s.t == "D" then
                -- считаем, что все цели квеста выполнены сразу
                state.log[s.q].complete = true
                for _, o in ipairs(state.log[s.q].objectives) do o.finished = true end
            else
                state.log[s.q] = nil
                for k, v in ipairs(state.logOrder) do if v == s.q then table.remove(state.logOrder, k) break end end
                state.completed[s.q] = true
            end
            ns.Route.Refresh(true)
        end
        check(ns.Route.Current() == nil, "route walk finished (guard " .. guard .. ")")
    end
end

-- Регрессии по данным QuestieDB: вырезанные и повторяемые квесты не должны попадать в план.
do
    local sc = scenarios[1]
    loadQuestieDB(sc)
    installWowStubs(sc, { level = sc.level, xp = 0, map = sc.map, x = sc.x, y = sc.y, completed = {}, log = {}, logOrder = {} })
    local ns = newNs()
    assert(ns.Data.Init())
    local removed, repeatable, bad = 0, 0, 0
    for _, qid in ipairs(ns.Data.AllQuestIds()) do
        local q = ns.Data.Quest(qid)
        if q then
            if q.removed then
                removed = removed + 1
                if not ns.Planner.IsJunk(q, sc.level) then bad = bad + 1 end
            end
            if q.specialFlags and q.specialFlags % 2 == 1 then
                repeatable = repeatable + 1
                if not ns.Planner.IsJunk(q, sc.level) then bad = bad + 1 end
            end
        end
    end
    print(string.format("=== Data filters: removed %d, repeatable %d", removed, repeatable))
    check(removed > 0, "removed quests detected in QuestieDB")
    check(bad == 0, "removed/repeatable quests filtered")
end

print(failures == 0 and "ALL OK" or ("FAILURES: " .. failures))
os.exit(failures == 0 and 0 or 1)
