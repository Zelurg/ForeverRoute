local addonName, ns = ...

-- Геометрия: перевод координат карты (0..1) в мировые координаты (ярды),
-- позиция персонажа, расстояния и азимуты.
--
-- Мировые координаты WoW: ось X направлена на север, ось Y — на запад.
-- GetPlayerFacing(): 0 — север, угол растёт против часовой стрелки.

local Geo = {}
ns.Geo = Geo

local transforms = {}   -- uiMapID -> { inst, ox, oy, axx, axy, ayx, ayy } или false

local function Vec(x, y)
    if CreateVector2D then return CreateVector2D(x, y) end
    return { x = x, y = y }
end

local function WorldPos(uiMapID, x, y)
    if not (C_Map and C_Map.GetWorldPosFromMapPos) then return nil end
    local inst, pos = C_Map.GetWorldPosFromMapPos(uiMapID, Vec(x, y))
    if not inst or not pos then return nil end
    local px, py
    if pos.GetXY then px, py = pos:GetXY() else px, py = pos.x, pos.y end
    if px == nil or py == nil then return nil end
    return inst, px, py
end

-- Линейное преобразование карты в мир, вычисляется по трём точкам и кэшируется
local function GetTransform(uiMapID)
    local t = transforms[uiMapID]
    if t ~= nil then return t end
    local i0, x0, y0 = WorldPos(uiMapID, 0, 0)
    local i1, x1, y1 = WorldPos(uiMapID, 1, 0)
    local i2, x2, y2 = WorldPos(uiMapID, 0, 1)
    if not (i0 and i1 and i2) or i0 ~= i1 or i0 ~= i2 then
        transforms[uiMapID] = false
        return false
    end
    t = { inst = i0, ox = x0, oy = y0, axx = x1 - x0, axy = y1 - y0, ayx = x2 - x0, ayy = y2 - y0 }
    -- карта нулевого размера — это не зона
    if math.abs(t.axx) + math.abs(t.axy) < 1 or math.abs(t.ayx) + math.abs(t.ayy) < 1 then
        transforms[uiMapID] = false
        return false
    end
    transforms[uiMapID] = t
    return t
end

--- Координаты карты (x, y в диапазоне 0..1) -> instanceID, worldX, worldY
function Geo.MapToWorld(uiMapID, x, y)
    if not uiMapID or uiMapID == 0 then return nil end
    local t = GetTransform(uiMapID)
    if not t then return nil end
    return t.inst, t.ox + x * t.axx + y * t.ayx, t.oy + x * t.axy + y * t.ayy
end

--- Мировые координаты -> координаты карты (0..1)
function Geo.WorldToMap(uiMapID, wx, wy)
    local t = GetTransform(uiMapID)
    if not t then return nil end
    local det = t.axx * t.ayy - t.ayx * t.axy
    if det == 0 then return nil end
    local dx, dy = wx - t.ox, wy - t.oy
    local x = (dx * t.ayy - dy * t.ayx) / det
    local y = (t.axx * dy - t.axy * dx) / det
    return x, y
end

--- Позиция персонажа: { map, x, y, inst, wx, wy } или nil
function Geo.PlayerPosition()
    if not (C_Map and C_Map.GetBestMapForUnit) then return nil end
    local mapID = ns.Safe(C_Map.GetBestMapForUnit("player"))
    if not mapID then return nil end
    local pos = C_Map.GetPlayerMapPosition(mapID, "player")
    if not pos then return nil end
    local x, y
    if pos.GetXY then x, y = pos:GetXY() else x, y = pos.x, pos.y end
    x, y = ns.Safe(x), ns.Safe(y)
    if not x or not y or (x == 0 and y == 0) then return nil end
    local inst, wx, wy = Geo.MapToWorld(mapID, x, y)
    if not inst then return nil end
    return { map = mapID, x = x, y = y, inst = inst, wx = wx, wy = wy }
end

--- Расстояние в ярдах между точками {inst, wx, wy}; разные континенты — бесконечность
function Geo.Distance(a, b)
    if not a or not b or a.inst ~= b.inst then return math.huge end
    local dx, dy = a.wx - b.wx, a.wy - b.wy
    return math.sqrt(dx * dx + dy * dy)
end

--- Азимут от a к b: угол против часовой стрелки от севера (радианы)
function Geo.Bearing(a, b)
    local dx, dy = b.wx - a.wx, b.wy - a.wy
    return math.atan2(dy, dx)
end

--- Континент (UIMapType.Continent) для карты зоны
function Geo.ContinentOf(uiMapID)
    if not (C_Map and C_Map.GetMapInfo) then return nil end
    local id, guard = uiMapID, 0
    while id and id ~= 0 and guard < 10 do
        local info = C_Map.GetMapInfo(id)
        if not info then return nil end
        if Enum and Enum.UIMapType and info.mapType == Enum.UIMapType.Continent then return id end
        id = info.parentMapID
        guard = guard + 1
    end
    return nil
end

function Geo.MapName(uiMapID)
    if not uiMapID or not (C_Map and C_Map.GetMapInfo) then return "?" end
    local info = C_Map.GetMapInfo(uiMapID)
    return info and info.name or ("#" .. tostring(uiMapID))
end

function Geo.ResetCache()
    wipe(transforms)
end
