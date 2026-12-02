local addonName, ns = ...

-- Трекер: следующие 1/3/5 шагов маршрута с расстояниями и быстрыми кнопками.

local Tracker = {}
ns.Tracker = Tracker

local L = ns.L
local W = ns.Widgets
local frame, header, rows = nil, nil, {}
local stepsButton
local MAX_ROWS = 5
local ROW_H = 30
local timer = 0

local function Layout()
    local n = ns.db.stepsShown or 3
    frame:SetHeight(58 + n * ROW_H)
    for i = 1, MAX_ROWS do
        if i <= n then rows[i]:Show() else rows[i]:Hide() end
    end
    stepsButton:SetText(string.format(L.STEPS_N, n))
end

function Tracker.Update()
    if not frame then return end
    local r = ns.Route.Get()
    local n = ns.db.stepsShown or 3
    if not r then
        header:SetText(L.ROUTE_EMPTY)
        for i = 1, MAX_ROWS do rows[i].text:SetText("") rows[i].dist:SetText("") end
        return
    end
    if ns.IsJobRunning("build") then
        header:SetText(L.BUILDING)
    elseif r.current then
        header:SetFormattedText("%s — " .. L.STEP_OF, L.ROUTE, r.current, #r.steps)
    else
        header:SetText(L.ROUTE_DONE)
    end

    local upcoming = ns.Route.Upcoming(n)
    local pos = ns.Geo.PlayerPosition()
    for i = 1, MAX_ROWS do
        local row = rows[i]
        local item = upcoming[i]
        if item and i <= n then
            local s = item.step
            row.text:SetText(string.format("|cff888888%d.|r %s", item.index, W.StepText(s)))
            local d = W.StepDistance(s, pos)
            row.dist:SetText(d and string.format(L.YARDS, ns.Round(d)) or ns.Geo.MapName(s.map))
            row.index = item.index
            if i == 1 then row.text:SetFontObject("GameFontNormal") else row.text:SetFontObject("GameFontHighlightSmall") end
        else
            row.text:SetText("")
            row.dist:SetText("")
            row.index = nil
        end
    end
end

function Tracker.CycleSteps()
    local n = ns.db.stepsShown or 3
    if n == 1 then n = 3 elseif n == 3 then n = 5 else n = 1 end
    Tracker.SetSteps(n)
end

function Tracker.SetSteps(n)
    if n ~= 1 and n ~= 3 and n ~= 5 then n = 3 end
    ns.db.stepsShown = n
    if frame then Layout() Tracker.Update() end
end

function Tracker.Create()
    if frame then return frame end
    frame = W.Panel("ForeverRouteTracker", UIParent, 380, 150)
    W.MakeMovable(frame, "trackerPos", { "RIGHT", UIParent, "RIGHT", -60, 120 })
    frame:SetScale(ns.db.trackerScale or 1)

    header = W.Text(frame, "GameFontNormal")
    header:SetPoint("TOPLEFT", 10, -8)
    header:SetPoint("TOPRIGHT", -10, -8)

    for i = 1, MAX_ROWS do
        local row = CreateFrame("Button", nil, frame)
        row:SetHeight(ROW_H)
        row:SetPoint("TOPLEFT", 8, -24 - (i - 1) * ROW_H)
        row:SetPoint("TOPRIGHT", -8, -24 - (i - 1) * ROW_H)
        row.text = W.Text(row, "GameFontHighlightSmall")
        row.text:SetPoint("TOPLEFT", 0, -2)
        row.text:SetPoint("RIGHT", row, "RIGHT", -62, 0)
        row.text:SetHeight(ROW_H - 2)
        row.text:SetJustifyV("TOP")
        row.text:SetWordWrap(true)
        row.dist = W.Text(row, "GameFontHighlightSmall", "RIGHT")
        row.dist:SetPoint("TOPRIGHT", 0, -2)
        row.dist:SetWidth(60)
        row:RegisterForClicks("LeftButtonUp", "RightButtonUp")
        row:SetScript("OnClick", function(self, button)
            if not self.index then return end
            if button == "RightButton" then
                ns.Route.Exclude(ns.Route.Steps()[self.index].q)
            else
                ns.Route.SetCursor(self.index)
            end
        end)
        rows[i] = row
    end

    local b1 = W.Button(frame, L.LIST, 80, 20, function() ns.RouteWindow.Toggle() end)
    b1:SetPoint("BOTTOMLEFT", 8, 8)
    local b2 = W.Button(frame, L.SKIP, 90, 20, function() ns.Route.Skip() end)
    b2:SetPoint("LEFT", b1, "RIGHT", 4, 0)
    stepsButton = W.Button(frame, "", 70, 20, function() Tracker.CycleSteps() end)
    stepsButton:SetPoint("LEFT", b2, "RIGHT", 4, 0)
    local b4 = W.Button(frame, L.REBUILD, 100, 20, function() ns.Route.Build() end)
    b4:SetPoint("LEFT", stepsButton, "RIGHT", 4, 0)

    frame:SetScript("OnUpdate", function(_, dt)
        timer = timer + dt
        if timer > 0.5 then
            timer = 0
            Tracker.Update()
        end
    end)

    Layout()
    Tracker.Update()
    return frame
end

function Tracker.Toggle()
    if not frame then return end
    if frame:IsShown() then frame:Hide() else frame:Show() end
end
