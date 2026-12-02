local addonName, ns = ...

ns.name = addonName
ns.version = "0.1.3"
-- Версия формата/правил построения маршрута. При изменении сохранённый маршрут перестраивается.
ns.ROUTE_FORMAT = 2

-- ---------------------------------------------------------------------------
-- Настройки по умолчанию
-- ---------------------------------------------------------------------------
ns.defaults = {
    autoAccept = true,        -- автоматически брать квесты
    autoTurnIn = true,        -- автоматически сдавать квесты
    onlyRoute = false,        -- брать автоматически только квесты маршрута
    showArrow = true,         -- показывать стрелку
    mapWaypoint = true,       -- ставить метку на карте мира на текущую точку
    tomtom = false,           -- дублировать точку в TomTom, если он установлен
    stepsShown = 3,           -- сколько следующих шагов показывать в трекере (1/3/5)
    allowElite = false,       -- включать квесты с элитными целями
    autoContinue = true,      -- после завершения маршрута строить следующий
    maxQuests = 30,           -- горизонт планирования: максимум квестов в маршруте
    levelsAhead = 3,          -- горизонт планирования: до уровня +N
    searchRadius = 2500,      -- радиус поиска квестодателей от персонажа, ярды
    maxDetour = 1400,         -- максимальная «длина» одного квеста (взять → цели → сдать), ярды
    arrowScale = 1.0,
    trackerScale = 1.0,
    lang = nil,               -- nil = язык клиента, "ru" или "en"
    arrowPos = nil, trackerPos = nil, windowPos = nil,
}

ns.charDefaults = {
    route = nil,              -- сохранённый маршрут
    excluded = {},            -- [questID] = true — исключённые пользователем квесты
}

local function ApplyDefaults(target, defaults)
    for k, v in pairs(defaults) do
        if target[k] == nil then
            if type(v) == "table" then
                local copy = {}
                for k2, v2 in pairs(v) do copy[k2] = v2 end
                target[k] = copy
            else
                target[k] = v
            end
        end
    end
    return target
end
ns.ApplyDefaults = ApplyDefaults

-- ---------------------------------------------------------------------------
-- Вывод сообщений
-- ---------------------------------------------------------------------------
function ns.Print(fmt, ...)
    local msg = (select("#", ...) > 0) and string.format(fmt, ...) or tostring(fmt)
    if DEFAULT_CHAT_FRAME then
        DEFAULT_CHAT_FRAME:AddMessage("|cff33ccff[ForeverRoute]|r " .. msg)
    else
        print("[ForeverRoute] " .. msg)
    end
end

function ns.Debug(fmt, ...)
    if ns.db and ns.db.debug then ns.Print("|cff888888" .. fmt .. "|r", ...) end
end

-- ---------------------------------------------------------------------------
-- Безопасная работа с «секретными» значениями Forever/Midnight
-- ---------------------------------------------------------------------------
function ns.IsSecret(v)
    return type(issecretvalue) == "function" and issecretvalue(v) or false
end

function ns.Safe(v)
    if ns.IsSecret(v) then return nil end
    return v
end

-- ---------------------------------------------------------------------------
-- Диспетчер событий: один фрейм, таблица обработчиков
-- ---------------------------------------------------------------------------
local eventFrame = CreateFrame("Frame")
local handlers = {}   -- event -> { fn, fn, ... }

function ns.On(event, fn)
    if not handlers[event] then
        handlers[event] = {}
        eventFrame:RegisterEvent(event)
    end
    table.insert(handlers[event], fn)
end

eventFrame:SetScript("OnEvent", function(_, event, ...)
    local list = handlers[event]
    if not list then return end
    for i = 1, #list do
        local ok, err = pcall(list[i], event, ...)
        if not ok then ns.Print("|cffff5555%s: %s|r", event, tostring(err)) end
    end
end)

-- Внутренние сообщения между модулями (без игровых событий)
local callbacks = {}
function ns.Listen(message, fn)
    callbacks[message] = callbacks[message] or {}
    table.insert(callbacks[message], fn)
end

function ns.Fire(message, ...)
    local list = callbacks[message]
    if not list then return end
    for i = 1, #list do
        local ok, err = pcall(list[i], ...)
        if not ok then ns.Print("|cffff5555%s: %s|r", message, tostring(err)) end
    end
end

-- ---------------------------------------------------------------------------
-- Выполнение длинных задач в корутине по частям (без фризов)
-- ---------------------------------------------------------------------------
local jobs = {}
local jobFrame = CreateFrame("Frame")
local BUDGET_MS = 12

local function now()
    if debugprofilestop then return debugprofilestop() end
    return GetTime() * 1000
end

-- ns.Yield() вызывается внутри задачи: отдаёт управление, если исчерпан бюджет кадра
local currentDeadline = math.huge
function ns.Yield()
    if coroutine.running() and now() > currentDeadline then
        coroutine.yield()
    end
end

local function RunJobs()
    if #jobs == 0 then
        jobFrame:SetScript("OnUpdate", nil)
        return
    end
    local job = jobs[1]
    currentDeadline = now() + BUDGET_MS
    local ok, err = coroutine.resume(job.co)
    currentDeadline = math.huge
    if not ok then
        table.remove(jobs, 1)
        if job.onError then job.onError(err) else ns.Print("|cffff5555%s|r", tostring(err)) end
    elseif coroutine.status(job.co) == "dead" then
        table.remove(jobs, 1)
    end
end

function ns.RunAsync(name, fn, onError)
    for i = #jobs, 1, -1 do
        if jobs[i].name == name then table.remove(jobs, i) end
    end
    table.insert(jobs, { name = name, co = coroutine.create(fn), onError = onError })
    jobFrame:SetScript("OnUpdate", RunJobs)
end

function ns.IsJobRunning(name)
    for i = 1, #jobs do
        if jobs[i].name == name then return true end
    end
    return false
end

-- ---------------------------------------------------------------------------
-- Мелкие утилиты
-- ---------------------------------------------------------------------------
function ns.Round(x) return math.floor(x + 0.5) end

function ns.Clamp(x, a, b)
    if x < a then return a elseif x > b then return b end
    return x
end

function ns.CopyTable(t)
    if type(t) ~= "table" then return t end
    local r = {}
    for k, v in pairs(t) do r[k] = ns.CopyTable(v) end
    return r
end
