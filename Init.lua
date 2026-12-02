local addonName, ns = ...

-- Точка входа: сохранённые переменные, запуск модулей, слэш-команды.

local L = ns.L

local function OnRouteEvent()
    if ns.Tracker then ns.Tracker.Update() end
    if ns.RouteWindow then ns.RouteWindow.Update() end
    if ns.Arrow then ns.Arrow.UpdatePin() end
end

ns.On("ADDON_LOADED", function(_, name)
    if name ~= addonName then return end
    ForeverRouteDB = ns.ApplyDefaults(ForeverRouteDB or {}, ns.defaults)
    ForeverRouteCharDB = ns.ApplyDefaults(ForeverRouteCharDB or {}, ns.charDefaults)
    ns.db = ForeverRouteDB
    ns.char = ForeverRouteCharDB
end)

ns.On("PLAYER_LOGIN", function()
    if not ns.db then
        -- На случай, если ADDON_LOADED пришёл раньше регистрации обработчика
        ForeverRouteDB = ns.ApplyDefaults(ForeverRouteDB or {}, ns.defaults)
        ForeverRouteCharDB = ns.ApplyDefaults(ForeverRouteCharDB or {}, ns.charDefaults)
        ns.db, ns.char = ForeverRouteDB, ForeverRouteCharDB
    end

    local ok = ns.Data.Init()
    if not ok then ns.Print(L.NO_DB) end

    ns.Route.RegisterEvents()
    ns.AutoQuest.RegisterEvents()

    ns.Arrow.Create()
    ns.Tracker.Create()
    ns.RouteWindow.Create()

    ns.Listen("ROUTE_CHANGED", OnRouteEvent)
    ns.Listen("ROUTE_STEP_CHANGED", OnRouteEvent)
    ns.Listen("ROUTE_PROGRESS", OnRouteEvent)
    ns.Listen("ROUTE_BUILDING", function() if ns.Tracker then ns.Tracker.Update() end end)

    if ok then
        if not ns.Route.Load() then
            -- Нет сохранённого маршрута — строим через пару секунд,
            -- когда клиент загрузит журнал заданий и позицию персонажа.
            C_Timer.After(3, function() ns.Route.Build() end)
        end
    end
    ns.Print("v%s — /fr", ns.version)
end)

-- ---------------------------------------------------------------------------
-- Слэш-команды
-- ---------------------------------------------------------------------------
local function Analyze()
    local ctx = ns.Player.Snapshot()
    local count = ns.Data.IsAvailable() and ns.Planner.CountAvailable(ctx) or nil
    for line in string.gmatch(ns.Player.Describe(ctx, count), "[^\n]+") do
        ns.Print(line)
    end
end

SLASH_FOREVERROUTE1 = "/fr"
SLASH_FOREVERROUTE2 = "/foreverroute"
SlashCmdList.FOREVERROUTE = function(msg)
    msg = string.lower(strtrim(msg or ""))
    local cmd, arg = msg:match("^(%S*)%s*(.-)$")
    if cmd == "" or cmd == "show" or cmd == "list" then
        ns.RouteWindow.Toggle()
    elseif cmd == "build" or cmd == "rebuild" then
        ns.Route.Build()
    elseif cmd == "analyze" or cmd == "analysis" then
        Analyze()
    elseif cmd == "steps" then
        ns.Tracker.SetSteps(tonumber(arg) or 3)
    elseif cmd == "skip" then
        ns.Route.Skip()
    elseif cmd == "exclude" then
        ns.Route.Exclude(tonumber(arg))
    elseif cmd == "arrow" then
        ns.Arrow.Toggle()
    elseif cmd == "tomtom" then
        ns.db.tomtom = not ns.db.tomtom
        ns.Print("TomTom: %s", ns.db.tomtom and "on" or "off")
        ns.Arrow.UpdatePin()
    elseif cmd == "tracker" then
        ns.Tracker.Toggle()
    elseif cmd == "reset" then
        ns.Route.Reset()
        ns.Route.Build()
    elseif cmd == "lang" and (arg == "ru" or arg == "en") then
        ns.db.lang = arg
        ReloadUI()
    elseif cmd == "debug" then
        ns.db.debug = not ns.db.debug
        ns.Print("debug: %s", tostring(ns.db.debug))
    else
        ns.Print(L.HELP)
    end
end
