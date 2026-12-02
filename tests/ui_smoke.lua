-- Дымовой тест интерфейса: грузит весь аддон по .toc с имитацией фреймов,
-- проходит вход в игру, построение маршрута, клики и слэш-команды.
local function addonRoot(script, fileName)
    script = (script or ""):gsub("\\", "/")
    local root = script:match("^(.*)/tests/" .. fileName .. "$")
    if root then return root end
    local dir = script:match("^(.*)/[^/]+$")
    if not dir or dir == "tests" then return "." end
    if dir:match("/tests$") then return dir:sub(1, -7) end
    return dir
end
local ADDON = addonRoot(arg and arg[0], "ui_smoke%.lua")
local QDB = arg[1] or "/tmp/QuestieDB"
local emulator = dofile(QDB .. "/emulator/metadata.lua")
local client = dofile(QDB .. "/emulator/client.lua")
local config = dofile(QDB .. "/src/config.lua")
client.install({ expansion = "Forever", faction = "Alliance", raceId = 1, level = 1, locale = "ruRU" })
_G.LibQuestieDB = emulator.loadAddon(config.addonName .. ".toc", config.addonName)

local frames, allFrames = {}, {}
local function Obj(kind, name)
    local o = { kind = kind, scripts = {}, events = {}, shown = true, children = {} }
    allFrames[#allFrames + 1] = o
    if name then _G[name] = o end
    return setmetatable(o, { __index = function(t, k)
        return function(self, ...)
            if k == "SetScript" then local s, fn = ...; self.scripts[s] = fn
            elseif k == "RegisterEvent" then self.events[(...)] = true
            elseif k == "Show" then self.shown = true; if self.scripts.OnShow then self.scripts.OnShow(self) end
            elseif k == "Hide" then self.shown = false
            elseif k == "IsShown" then return self.shown
            elseif k == "SetText" or k == "SetFormattedText" then
                if k == "SetFormattedText" then self.text = string.format(...) else self.text = ... end
            elseif k == "GetText" then return self.text
            elseif k == "SetChecked" then self.checked = ...
            elseif k == "GetChecked" then return self.checked
            elseif k == "CreateFontString" or k == "CreateTexture" then return Obj(k)
            elseif k == "GetPoint" then return "CENTER", nil, "CENTER", 0, 0
            end
        end
    end })
end
_G.CreateFrame = function(kind, name) return Obj(kind, name) end
_G.UIParent = Obj("Frame")
_G.GameTooltip = Obj("GameTooltip")
_G.UISpecialFrames = {}
_G.DEFAULT_CHAT_FRAME = { AddMessage = function(_, m) print("CHAT: " .. m:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "")) end }
_G.SlashCmdList = {}
_G.strtrim = function(s) return (s:gsub("^%s+", ""):gsub("%s+$", "")) end
_G.ReloadUI = function() end
_G.IsShiftKeyDown = function() return false end
_G.unpack = unpack
_G.strsplit = function(sep, str)
    local out = {}
    for part in (str .. sep):gmatch("(.-)" .. sep:gsub("%p", "%%%0")) do out[#out + 1] = part end
    return unpack(out)
end
_G.debugprofilestop = function() return os.clock() * 1000 end
_G.UnitXP = function() return 0 end
_G.UnitXPMax = function() return 400 end
_G.GetPlayerFacing = function() return 1.0 end
_G.IsInInstance = function() return false end
_G.CreateVector2D = function(x, y) return { x = x, y = y, GetXY = function(s) return s.x, s.y end } end
local timers = {}
_G.C_Timer = { After = function(_, fn) timers[#timers + 1] = fn end }
local completed, log, order = {}, {}, {}
_G.C_Map = {
    GetWorldPosFromMapPos = function(map, v) return 0, CreateVector2D(map * 10 - v.y * 2700, -v.x * 4000) end,
    GetBestMapForUnit = function() return 1429 end,
    GetPlayerMapPosition = function() return CreateVector2D(0.482, 0.43) end,
    GetMapInfo = function(m) return { name = "Элвиннский лес", mapType = 3, parentMapID = 0 } end,
    SetUserWaypoint = function() end, ClearUserWaypoint = function() end, CanSetUserWaypointOnMap = function() return true end,
}
_G.UiMapPoint = { CreateFromCoordinates = function(m, x, y) return { m, x, y } end }
_G.C_QuestLog = {
    GetAllCompletedQuestIDs = function() local t = {} for q in pairs(completed) do t[#t + 1] = q end return t end,
    IsQuestFlaggedCompleted = function(q) return completed[q] == true end,
    IsOnQuest = function(q) return log[q] ~= nil end,
    GetNumQuestLogEntries = function() return #order end,
    GetInfo = function(i) return order[i] and { questID = order[i], title = "q" } end,
    GetQuestObjectives = function() return {} end,
    IsComplete = function(q) return log[q] and log[q].complete end,
    IsFailed = function() return false end,
    GetMaxNumQuestsCanAccept = function() return 20 end,
}

-- загрузка аддона по .toc
local ns = {}
for line in io.lines(ADDON .. "/ForeverRoute.toc") do
    line = line:gsub("\r", "")
    if line ~= "" and not line:match("^#") then
        local path = ADDON .. "/" .. line:gsub("\\", "/")
        assert(loadfile(path))("ForeverRoute", ns)
    end
end

local function fire(event, ...)
    for _, f in ipairs(allFrames) do
        if f.events[event] and f.scripts.OnEvent then f.scripts.OnEvent(f, event, ...) end
    end
end
local function tick(n)
    for _ = 1, n or 1 do
        for _, f in ipairs(allFrames) do if f.scripts.OnUpdate and f.shown then f.scripts.OnUpdate(f, 0.6) end end
        local t = timers; timers = {}
        for _, fn in ipairs(t) do fn() end
    end
end

fire("ADDON_LOADED", "ForeverRoute")
fire("PLAYER_LOGIN")
tick(200)
assert(ns.Route.Get(), "route not built")
print("tracker header:", _G.ForeverRouteTracker and "ok")
ns.Tracker.Update()
ns.Tracker.CycleSteps(); ns.Tracker.CycleSteps(); ns.Tracker.SetSteps(5)
ns.RouteWindow.Toggle(); tick(50); ns.RouteWindow.Update()
SlashCmdList.FOREVERROUTE("analyze")
SlashCmdList.FOREVERROUTE("steps 1")
SlashCmdList.FOREVERROUTE("skip")
SlashCmdList.FOREVERROUTE("exclude")
SlashCmdList.FOREVERROUTE("help")
SlashCmdList.FOREVERROUTE("arrow"); SlashCmdList.FOREVERROUTE("arrow")
ns.Route.SetCursor(1)
-- автоквесты: проверка, что обработчики не падают
_G.UnitGUID = function() return "Creature-0-0-0-0-823-0" end
_G.C_GossipInfo = { GetActiveQuests = function() return {} end, GetAvailableQuests = function() return { { questID = ns.Route.Current().q, title = "x" } } end, SelectAvailableQuest = function(q) print("select available", q) end, SelectActiveQuest = function() end }
_G.GetQuestID = function() return ns.Route.Current().q end
_G.AcceptQuest = function() print("AcceptQuest()") end
_G.QuestGetAutoAccept = function() return false end
_G.C_QuestLog.GetQuestTagInfo = function() return nil end
_G.GetNumQuestChoices = function() return 2 end
_G.GetQuestReward = function(i) print("GetQuestReward", i) end
_G.IsQuestCompletable = function() return true end
_G.CompleteQuest = function() print("CompleteQuest()") end
_G.UnitIsPlayer = function() return false end
_G.QuestFrame = Obj("Frame"); _G.GossipFrame = Obj("Frame")
fire("GOSSIP_SHOW"); fire("QUEST_DETAIL"); fire("QUEST_PROGRESS"); fire("QUEST_COMPLETE")
SlashCmdList.FOREVERROUTE("reset"); tick(200)
print("UI SMOKE OK, steps:", #ns.Route.Steps())
