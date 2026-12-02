local addonName, ns = ...

-- Стрелка направления на текущий шаг маршрута + метка на карте мира (и TomTom, если включено).

local Arrow = {}
ns.Arrow = Arrow

local L = ns.L
local W = ns.Widgets
local frame, tex, distText, stepText, check
local elapsed = 0
local lastPinKey
local tomtomUid

local ARRIVE_POINT = 8     -- ярдов до NPC/объекта
local ARRIVE_AREA = 50     -- ярдов до центра района цели

local function ColorForAngle(rel)
    -- rel в диапазоне -pi..pi; 0 — прямо по курсу (зелёный), назад — красный
    local a = math.abs(rel) / math.pi
    if a < 0.5 then
        return a * 2, 1, 0
    end
    return 1, 1 - (a - 0.5) * 2, 0
end

local function NormalizeAngle(a)
    while a > math.pi do a = a - 2 * math.pi end
    while a < -math.pi do a = a + 2 * math.pi end
    return a
end

-- ---------------------------------------------------------------------------
-- Метка на карте
-- ---------------------------------------------------------------------------
local function ClearTomTom()
    if tomtomUid and TomTom and TomTom.RemoveWaypoint then
        pcall(TomTom.RemoveWaypoint, TomTom, tomtomUid)
    end
    tomtomUid = nil
end

function Arrow.UpdatePin()
    local step = ns.Route.Current()
    local key = step and (step.q .. step.t .. tostring(step.oidx) .. step.map .. step.x) or nil
    if key == lastPinKey then return end
    lastPinKey = key

    if ns.db.mapWaypoint and C_Map and C_Map.SetUserWaypoint and UiMapPoint then
        if step and (not C_Map.CanSetUserWaypointOnMap or C_Map.CanSetUserWaypointOnMap(step.map)) then
            local point = UiMapPoint.CreateFromCoordinates(step.map, step.x, step.y)
            pcall(C_Map.SetUserWaypoint, point)
        elseif C_Map.ClearUserWaypoint then
            pcall(C_Map.ClearUserWaypoint)
        end
    end

    ClearTomTom()
    if ns.db.tomtom and step and TomTom and TomTom.AddWaypoint then
        local ok, uid = pcall(TomTom.AddWaypoint, TomTom, step.map, step.x, step.y, {
            title = W.StepVerb(step) .. ": " .. (step.name or ""),
            persistent = false, minimap = true, world = true,
        })
        if ok then tomtomUid = uid end
    end
end

-- ---------------------------------------------------------------------------
-- Стрелка
-- ---------------------------------------------------------------------------
local function OnUpdate(self, dt)
    elapsed = elapsed + dt
    if elapsed < 0.05 then return end
    elapsed = 0

    local step = ns.Route.Current()
    if not step then
        tex:Hide(); check:Hide()
        distText:SetText("")
        stepText:SetText(ns.Route.Get() and L.ROUTE_DONE or L.ROUTE_EMPTY)
        return
    end
    stepText:SetText(W.StepText(step))

    local pos = ns.Geo.PlayerPosition()
    local dist, target = W.StepDistance(step, pos)
    if not dist then
        tex:Hide(); check:Hide()
        distText:SetText(ns.Geo.MapName(step.map))
        return
    end

    local radius = (step.t == "D") and ARRIVE_AREA or ARRIVE_POINT
    if dist <= radius then
        tex:Hide(); check:Show()
        distText:SetText(L.ARRIVED)
        return
    end
    check:Hide(); tex:Show()

    local facing = GetPlayerFacing and ns.Safe(GetPlayerFacing())
    if facing then
        local rel = NormalizeAngle(ns.Geo.Bearing(pos, target) - facing)
        tex:SetRotation(rel)
        tex:SetVertexColor(ColorForAngle(rel))
    end
    distText:SetFormattedText(L.YARDS, ns.Round(dist))
end

function Arrow.Create()
    if frame then return frame end
    frame = CreateFrame("Frame", "ForeverRouteArrow", UIParent)
    frame:SetSize(80, 80)
    frame:SetFrameStrata("MEDIUM")
    W.MakeMovable(frame, "arrowPos", { "TOP", UIParent, "TOP", 0, -140 })
    frame:SetScale(ns.db.arrowScale or 1)

    tex = frame:CreateTexture(nil, "ARTWORK")
    tex:SetTexture("Interface\\AddOns\\ForeverRoute\\Media\\arrow.tga")
    tex:SetSize(64, 64)
    tex:SetPoint("CENTER")

    check = frame:CreateTexture(nil, "ARTWORK")
    check:SetTexture("Interface\\AddOns\\ForeverRoute\\Media\\arrived.tga")
    check:SetSize(48, 48)
    check:SetPoint("CENTER")
    check:Hide()

    distText = frame:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    distText:SetPoint("TOP", frame, "BOTTOM", 0, 2)

    stepText = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    stepText:SetPoint("TOP", distText, "BOTTOM", 0, -2)
    stepText:SetWidth(360)
    stepText:SetWordWrap(true)

    frame:SetScript("OnUpdate", OnUpdate)
    -- правый клик — пропустить шаг, Shift+правый — исключить квест
    frame:SetScript("OnMouseUp", function(_, button)
        if button == "RightButton" then
            if IsShiftKeyDown() then ns.Route.Exclude() else ns.Route.Skip() end
        end
    end)

    Arrow.UpdateVisibility()
    return frame
end

function Arrow.UpdateVisibility()
    if not frame then return end
    if ns.db.showArrow then frame:Show() else frame:Hide() end
end

function Arrow.Toggle()
    ns.db.showArrow = not ns.db.showArrow
    Arrow.UpdateVisibility()
end
