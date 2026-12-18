-- VehicleDeliveryPoint.lua
-- Lieferpunkt pro Hof: Gelieferte Fahrzeuge stehen am Lieferpunkt der Farm statt
-- beim Haendler. Gesetzt wird er im Lieferungen-Reiter an der eigenen Position,
-- die Blickrichtung wird zur Ausrichtung der Fahrzeuge.
-- Der Server haelt die Punkte, speichert sie im Savegame und verteilt sie mit dem
-- Sync-Event. Jeder Client zeigt den Punkt seiner eigenen Farm auf der Karte.

VehicleDeliveryPoint = {}

VehicleDeliveryPoint.SEARCH_STEP = 1.0        -- m, Schrittweite der Platzsuche
VehicleDeliveryPoint.SEARCH_MAX = 40          -- m, so weit wird seitlich nach Platz gesucht
VehicleDeliveryPoint.GAP = 1.5                -- m, Abstand zwischen Fahrzeugen einer Lieferrunde
VehicleDeliveryPoint.CLEARANCE = 0.4          -- m, Pruefbox beginnt so hoch ueber dem Boden
VehicleDeliveryPoint.MAX_CHECK_HEIGHT = 4     -- m, hoeher wird nicht auf Hindernisse geprueft
VehicleDeliveryPoint.SPAWN_OFFSET = 0.15      -- m, Fahrzeug setzt aus dieser Hoehe auf
VehicleDeliveryPoint.DEFAULT_WIDTH = 3
VehicleDeliveryPoint.DEFAULT_LENGTH = 6
VehicleDeliveryPoint.DEFAULT_HEIGHT = 3

VehicleDeliveryPoint.points = {}              -- [farmId] = { x, z, ry }
VehicleDeliveryPoint.hotspot = nil
VehicleDeliveryPoint.installed = false


-- ==================== Zustand ==========================================

function VehicleDeliveryPoint.reset()
    VehicleDeliveryPoint.removeHotspot()
    VehicleDeliveryPoint.points = {}
end


function VehicleDeliveryPoint.getLocalFarmId()
    if g_currentMission ~= nil and g_currentMission.getFarmId ~= nil then
        return g_currentMission:getFarmId()
    end
    return nil
end


function VehicleDeliveryPoint.getPoint(farmId)
    if farmId == nil then
        return nil
    end
    return VehicleDeliveryPoint.points[farmId]
end


---Liegt die Position auf der Karte? (Schutz gegen kaputte Werte aus Netz/Savegame)
function VehicleDeliveryPoint.getIsValidPosition(x, z)
    if x == nil or z == nil or x ~= x or z ~= z then
        return false
    end
    local size = g_currentMission ~= nil and g_currentMission.terrainSize or nil
    if size ~= nil and size > 0 then
        local half = size * 0.5
        return math.abs(x) <= half and math.abs(z) <= half
    end
    return true
end


---Server: Lieferpunkt einer Farm setzen und an alle Clients verteilen.
function VehicleDeliveryPoint.setPoint(farmId, x, z, ry)
    if g_server == nil or farmId == nil or farmId <= 0 or not VehicleDeliveryPoint.getIsValidPosition(x, z) then
        return false
    end
    VehicleDeliveryPoint.points[farmId] = { x = x, z = z, ry = ry or 0 }
    Logging.info("VehicleDelivery: Lieferpunkt fuer Farm %d gesetzt (x %.1f, z %.1f, Richtung %.0f Grad).",
        farmId, x, z, math.deg(ry or 0))
    VehicleDeliveryPoint.onPointsChanged()
    if VehicleDeliverySyncEvent ~= nil then
        VehicleDeliverySyncEvent.sendToClients()
    end
    return true
end


---Server: Lieferpunkt einer Farm entfernen (Lieferung wieder zum Haendler).
function VehicleDeliveryPoint.clearPoint(farmId)
    if g_server == nil or farmId == nil or VehicleDeliveryPoint.points[farmId] == nil then
        return false
    end
    VehicleDeliveryPoint.points[farmId] = nil
    Logging.info("VehicleDelivery: Lieferpunkt fuer Farm %d entfernt.", farmId)
    VehicleDeliveryPoint.onPointsChanged()
    if VehicleDeliverySyncEvent ~= nil then
        VehicleDeliverySyncEvent.sendToClients()
    end
    return true
end


---Nach jeder Aenderung (lokal oder per Sync): Karte und Menue-Seite nachziehen.
function VehicleDeliveryPoint.onPointsChanged()
    VehicleDeliveryPoint.refreshHotspot()
    if VehicleDeliveryPage ~= nil and VehicleDeliveryPage.instance ~= nil then
        VehicleDeliveryPage.instance:refreshDeliveryPoint()
    end
end


function VehicleDeliveryPoint.onPlayerFarmChanged()
    VehicleDeliveryPoint.onPointsChanged()
end


-- ==================== Anfragen vom Spieler (Menue) =====================

function VehicleDeliveryPoint.getHasPermission(farmId)
    if g_currentMission == nil or g_currentMission.getHasPlayerPermission == nil then
        return true
    end
    return g_currentMission:getHasPlayerPermission("buyVehicle", nil, farmId)
end


---Pruefungen vor dem Setzen/Loeschen. Gibt farmId zurueck oder nil + Meldung.
function VehicleDeliveryPoint.getRequestFarmId()
    local farmId = VehicleDeliveryPoint.getLocalFarmId()
    if farmId == nil or farmId <= 0 or not VehicleDeliveryPoint.getHasPermission(farmId) then
        return nil, g_i18n:getText("vd_pointNoPermission")
    end
    return farmId, nil
end


---Lieferpunkt an der Spielerposition setzen. Blickrichtung = Fahrzeugausrichtung.
-- @return boolean ok, string message (fuer die Bildschirm-Meldung)
function VehicleDeliveryPoint.requestSetHere()
    local player = g_localPlayer
    if player == nil or player.getMapPositionAndLookYaw == nil then
        return false, nil
    end
    if player.getCurrentVehicle ~= nil and player:getCurrentVehicle() ~= nil then
        return false, g_i18n:getText("vd_pointInVehicle")
    end
    local farmId, message = VehicleDeliveryPoint.getRequestFarmId()
    if farmId == nil then
        return false, message
    end

    local x, z, ry = player:getMapPositionAndLookYaw()
    if not VehicleDeliveryPoint.getIsValidPosition(x, z) then
        return false, nil
    end
    if g_server ~= nil then
        VehicleDeliveryPoint.setPoint(farmId, x, z, ry)
    elseif g_client ~= nil then
        local event = VehicleDeliveryPointEvent.new(VehicleDeliveryPointEvent.ACTION_SET, x, z, ry)
        g_client:getServerConnection():sendEvent(event)
    end
    return true, g_i18n:getText("vd_notifyPointSet")
end


---Lieferpunkt der eigenen Farm loeschen.
function VehicleDeliveryPoint.requestClear()
    local farmId, message = VehicleDeliveryPoint.getRequestFarmId()
    if farmId == nil then
        return false, message
    end
    if g_server ~= nil then
        VehicleDeliveryPoint.clearPoint(farmId)
    elseif g_client ~= nil then
        local event = VehicleDeliveryPointEvent.new(VehicleDeliveryPointEvent.ACTION_CLEAR)
        g_client:getServerConnection():sendEvent(event)
    end
    return true, g_i18n:getText("vd_notifyPointCleared")
end


-- ==================== Kartenmarkierung (nur Client) ====================

-- Eigene MapHotspot-Klasse mit festem Icon (Muster wie EasyDevControls).
-- Ein PlaceableHotspot ohne Placeable hat kein Icon und wirft beim Zeichnen
-- der Karte Fehler (PlaceableHotspot.lua:225 "index nil with 'width'").
if MapHotspot ~= nil then
    VehicleDeliveryHotspot = {}
    local VehicleDeliveryHotspot_mt = Class(VehicleDeliveryHotspot, MapHotspot)

    function VehicleDeliveryHotspot.new(name)
        local self = MapHotspot.new(VehicleDeliveryHotspot_mt)
        self.vdName = name
        self.width, self.height = getNormalizedScreenValues(40, 40)
        self.icon = g_overlayManager:createOverlay("mapHotspots.other", 0, 0, self.width, self.height)
        self:setColor(1, 0.6, 0.1, 1)
        return self
    end

    function VehicleDeliveryHotspot:getCategory()
        return MapHotspot.CATEGORY_OTHER
    end

    function VehicleDeliveryHotspot:getName()
        return self.vdName
    end
end


function VehicleDeliveryPoint.refreshHotspot()
    if g_dedicatedServer ~= nil or g_currentMission == nil or VehicleDeliveryHotspot == nil
        or g_overlayManager == nil or g_currentMission.addMapHotspot == nil then
        return
    end
    local point = VehicleDeliveryPoint.getPoint(VehicleDeliveryPoint.getLocalFarmId())
    if point == nil then
        VehicleDeliveryPoint.removeHotspot()
        return
    end
    if VehicleDeliveryPoint.hotspot == nil then
        local hotspot = VehicleDeliveryHotspot.new(g_i18n:getText("vd_pointHotspot"))
        g_currentMission:addMapHotspot(hotspot)
        VehicleDeliveryPoint.hotspot = hotspot
    end
    VehicleDeliveryPoint.hotspot:setWorldPosition(point.x, point.z)
end


function VehicleDeliveryPoint.removeHotspot()
    local hotspot = VehicleDeliveryPoint.hotspot
    if hotspot == nil then
        return
    end
    VehicleDeliveryPoint.hotspot = nil
    if g_currentMission ~= nil and g_currentMission.removeMapHotspot ~= nil then
        g_currentMission:removeMapHotspot(hotspot)
    end
    hotspot:delete()
end


-- ==================== Platzsuche bei der Lieferung =====================

---Abmessungen des Auftragsfahrzeugs (Breite, Laenge, Hoehe) aus dem Store-Item.
function VehicleDeliveryPoint.getOrderSize(order)
    local width = VehicleDeliveryPoint.DEFAULT_WIDTH
    local length = VehicleDeliveryPoint.DEFAULT_LENGTH
    local height = VehicleDeliveryPoint.DEFAULT_HEIGHT
    if order.xmlFilename ~= nil and StoreItemUtil ~= nil and StoreItemUtil.getSizeValues ~= nil then
        local size = StoreItemUtil.getSizeValues(order.xmlFilename, "vehicle", 0, order.configurations or {})
        if size ~= nil then
            if (size.width or 0) > 0 then
                width = size.width
            end
            if (size.length or 0) > 0 then
                length = size.length
            end
            if (size.height or 0) > 0 then
                height = size.height
            end
        end
    end
    return width, length, height
end


---Grunddrehung des Store-Items (wie beim Spawn am Haendler).
function VehicleDeliveryPoint.getItemRotation(storeItem)
    local rotation = 0
    if storeItem ~= nil then
        rotation = storeItem.rotation or 0
        if storeItem.spawnRotationOffset ~= nil then
            rotation = rotation + (storeItem.spawnRotationOffset[2] or 0)
        end
    end
    return rotation
end


function VehicleDeliveryPoint.getObstacleMask()
    if VehicleDeliveryPoint.obstacleMask == nil then
        local mask = 0
        local names = { "STATIC_OBJECT", "BUILDING", "TREE", "VEHICLE", "DYNAMIC_OBJECT", "TRAFFIC_VEHICLE", "PLAYER" }
        for _, name in ipairs(names) do
            local flag = CollisionFlag ~= nil and CollisionFlag[name] or nil
            if flag ~= nil then
                mask = mask + flag
            end
        end
        VehicleDeliveryPoint.obstacleMask = mask
    end
    return VehicleDeliveryPoint.obstacleMask
end


---Hoechster Gelaendepunkt unter Mitte und Ecken der Stellflaeche.
function VehicleDeliveryPoint.getGroundHeight(cx, cz, yaw, hw, hl)
    local cosY, sinY = math.cos(yaw), math.sin(yaw)
    local ground = getTerrainHeightAtWorldPos(g_terrainNode, cx, 0, cz)
    for _, corner in ipairs({ { -1, -1 }, { -1, 1 }, { 1, -1 }, { 1, 1 } }) do
        local lx, lz = corner[1] * hw, corner[2] * hl
        local x = cx + lx * cosY + lz * sinY
        local z = cz - lx * sinY + lz * cosY
        ground = math.max(ground, getTerrainHeightAtWorldPos(g_terrainNode, x, 0, z))
    end
    return ground
end


---Ist die Stellflaeche frei? Prueft vom Boden (+CLEARANCE) bis zur Fahrzeughoehe.
function VehicleDeliveryPoint.getIsSpotFree(cx, cz, yaw, hw, hl, height)
    local ground = VehicleDeliveryPoint.getGroundHeight(cx, cz, yaw, hw, hl)
    local hy = math.min(height, VehicleDeliveryPoint.MAX_CHECK_HEIGHT) * 0.5
    VehicleDeliveryPoint.overlapHits = 0
    overlapBox(cx, ground + VehicleDeliveryPoint.CLEARANCE + hy, cz, 0, yaw, 0, hw, hy, hl,
        "onSpotOverlap", VehicleDeliveryPoint, VehicleDeliveryPoint.getObstacleMask(), true, true, true, true)
    return VehicleDeliveryPoint.overlapHits == 0, ground
end


function VehicleDeliveryPoint:onSpotOverlap(hitObjectId)
    if hitObjectId == nil or hitObjectId == 0 or hitObjectId == g_terrainNode then
        return true
    end
    if getHasTrigger ~= nil and getHasTrigger(hitObjectId) then
        return true
    end
    if self.overlapIgnore ~= nil and g_currentMission ~= nil and g_currentMission.nodeToObject ~= nil then
        local object = g_currentMission.nodeToObject[hitObjectId]
        if object ~= nil and self.overlapIgnore[object] then
            return true
        end
    end
    self.overlapHits = self.overlapHits + 1
    return false
end


---Spawnhoehe: Gelaende oder ein Boden (Beton, Strasse) knapp darueber.
function VehicleDeliveryPoint.getSpawnHeight(x, z, ground)
    VehicleDeliveryPoint.floorY = nil
    local mask = 0
    for _, name in ipairs({ "TERRAIN", "STATIC_OBJECT", "ROAD" }) do
        local flag = CollisionFlag ~= nil and CollisionFlag[name] or nil
        if flag ~= nil then
            mask = mask + flag
        end
    end
    local top = ground + VehicleDeliveryPoint.CLEARANCE
    raycastClosest(x, top, z, 0, -1, 0, VehicleDeliveryPoint.CLEARANCE + 1, "onFloorRaycast", VehicleDeliveryPoint, mask)
    local y = ground
    if VehicleDeliveryPoint.floorY ~= nil then
        y = math.max(y, VehicleDeliveryPoint.floorY)
    end
    return y + VehicleDeliveryPoint.SPAWN_OFFSET
end


function VehicleDeliveryPoint:onFloorRaycast(hitObjectId, x, y, z)
    if hitObjectId ~= 0 then
        self.floorY = y
    end
end


---Sucht am Lieferpunkt einen freien Platz fuer eine Stellflaeche (Breite x Laenge).
-- Das erste Fahrzeug einer Lieferrunde steht mittig auf dem Punkt, weitere reihen
-- sich rechts daneben. Ist ein Platz belegt, wird meterweise weitergerueckt.
-- @param table point {x, z, ry}
-- @param table states je stateKey der Stand der Reihe in dieser Lieferrunde
-- @param table ignore optional: Fahrzeuge, die bei der Pruefung nicht stoeren
-- @return table|nil spot {x, y, z, ry, offset, ground}
function VehicleDeliveryPoint.findSpot(point, width, length, height, itemRotation, states, stateKey, ignore)
    if point == nil or g_terrainNode == nil then
        return nil
    end
    local yaw = point.ry + (itemRotation or 0)
    -- Platzbedarf entlang der Reihe (bei quer gedrehten Store-Items die Laenge).
    local halfSide = 0.5 * (math.abs(math.cos(itemRotation or 0)) * width + math.abs(math.sin(itemRotation or 0)) * length)

    local state = states[stateKey]
    if state == nil then
        state = {}
        states[stateKey] = state
    end
    local start = 0
    if state.nextEdge ~= nil then
        start = state.nextEdge + halfSide
    end

    -- Rechts in Blickrichtung (Blick entlang +z -> rechts ist -x).
    local rightX, rightZ = -math.cos(point.ry), math.sin(point.ry)
    local offset = start
    VehicleDeliveryPoint.overlapIgnore = ignore
    local spot = nil
    while offset <= start + VehicleDeliveryPoint.SEARCH_MAX do
        local cx, cz = point.x + rightX * offset, point.z + rightZ * offset
        local free, ground = VehicleDeliveryPoint.getIsSpotFree(cx, cz, yaw, width * 0.5, length * 0.5, height)
        if free then
            state.nextEdge = offset + halfSide + VehicleDeliveryPoint.GAP
            local y = VehicleDeliveryPoint.getSpawnHeight(cx, cz, ground)
            spot = { x = cx, y = y, z = cz, ry = yaw, offset = offset, ground = ground }
            break
        end
        offset = offset + VehicleDeliveryPoint.SEARCH_STEP
    end
    VehicleDeliveryPoint.overlapIgnore = nil
    return spot
end


---Freier Platz fuer einen faelligen Auftrag am Lieferpunkt seiner Farm.
-- @return table|nil spawn {x, y, z, ry}; nil = Haendler
-- @return boolean blocked true, wenn ein Lieferpunkt da ist, aber kein Platz frei war
function VehicleDeliveryPoint.findSpawn(order, states)
    if order == nil or order.ownerFarmId == nil then
        return nil, false
    end
    local point = VehicleDeliveryPoint.getPoint(order.ownerFarmId)
    if point == nil then
        return nil, false
    end
    local width, length, height = VehicleDeliveryPoint.getOrderSize(order)
    local spot = VehicleDeliveryPoint.findSpot(point, width, length, height,
        VehicleDeliveryPoint.getItemRotation(order.storeItem), states, order.ownerFarmId)
    if spot == nil then
        Logging.info("VehicleDelivery: Lieferpunkt von Farm %d belegt -- '%s' geht zum Haendler.",
            order.ownerFarmId, tostring(order.itemName))
        return nil, true
    end
    Logging.info("VehicleDelivery: '%s' wird am Lieferpunkt von Farm %d abgestellt (%.1f m neben dem Punkt).",
        tostring(order.itemName), order.ownerFarmId, spot.offset)
    return spot, false
end


-- ==================== Savegame und Netzwerk ============================

function VehicleDeliveryPoint.saveToXMLFile(xmlFile, baseKey)
    local farmIds = {}
    for farmId, _ in pairs(VehicleDeliveryPoint.points) do
        table.insert(farmIds, farmId)
    end
    table.sort(farmIds)
    for i, farmId in ipairs(farmIds) do
        local point = VehicleDeliveryPoint.points[farmId]
        local key = string.format("%s.deliveryPoint(%d)", baseKey, i - 1)
        xmlFile:setInt(key .. "#farmId", farmId)
        xmlFile:setFloat(key .. "#x", point.x)
        xmlFile:setFloat(key .. "#z", point.z)
        xmlFile:setFloat(key .. "#ry", point.ry)
    end
end


function VehicleDeliveryPoint.loadFromXMLFile(xmlFile, baseKey)
    VehicleDeliveryPoint.points = {}
    xmlFile:iterate(baseKey .. ".deliveryPoint", function(_, key)
        local farmId = xmlFile:getInt(key .. "#farmId")
        local x = xmlFile:getFloat(key .. "#x")
        local z = xmlFile:getFloat(key .. "#z")
        if farmId ~= nil and farmId > 0 and VehicleDeliveryPoint.getIsValidPosition(x, z) then
            VehicleDeliveryPoint.points[farmId] = { x = x, z = z, ry = xmlFile:getFloat(key .. "#ry") or 0 }
        end
    end)
end


function VehicleDeliveryPoint.writeStream(streamId, points)
    local list = {}
    for farmId, point in pairs(points or {}) do
        if farmId > 0 and farmId <= 255 then
            table.insert(list, { farmId = farmId, point = point })
        end
    end
    streamWriteUInt8(streamId, #list)
    for _, entry in ipairs(list) do
        streamWriteUInt8(streamId, entry.farmId)
        streamWriteFloat32(streamId, entry.point.x)
        streamWriteFloat32(streamId, entry.point.z)
        streamWriteFloat32(streamId, entry.point.ry or 0)
    end
end


function VehicleDeliveryPoint.readStream(streamId)
    local points = {}
    local count = streamReadUInt8(streamId)
    for _ = 1, count do
        local farmId = streamReadUInt8(streamId)
        local x = streamReadFloat32(streamId)
        local z = streamReadFloat32(streamId)
        local ry = streamReadFloat32(streamId)
        points[farmId] = { x = x, z = z, ry = ry }
    end
    return points
end


-- ==================== Event: Client -> Server ==========================

VehicleDeliveryPointEvent = {}
local VehicleDeliveryPointEvent_mt = Class(VehicleDeliveryPointEvent, Event)

InitEventClass(VehicleDeliveryPointEvent, "VehicleDeliveryPointEvent")

VehicleDeliveryPointEvent.ACTION_SET = 1
VehicleDeliveryPointEvent.ACTION_CLEAR = 2


function VehicleDeliveryPointEvent.emptyNew()
    return Event.new(VehicleDeliveryPointEvent_mt)
end


function VehicleDeliveryPointEvent.new(action, x, z, ry)
    local self = VehicleDeliveryPointEvent.emptyNew()
    self.action = action
    self.x = x or 0
    self.z = z or 0
    self.ry = ry or 0
    return self
end


function VehicleDeliveryPointEvent:writeStream(streamId, connection)
    streamWriteUInt8(streamId, self.action)
    if self.action == VehicleDeliveryPointEvent.ACTION_SET then
        streamWriteFloat32(streamId, self.x)
        streamWriteFloat32(streamId, self.z)
        streamWriteFloat32(streamId, self.ry)
    end
end


function VehicleDeliveryPointEvent:readStream(streamId, connection)
    self.action = streamReadUInt8(streamId)
    if self.action == VehicleDeliveryPointEvent.ACTION_SET then
        self.x = streamReadFloat32(streamId)
        self.z = streamReadFloat32(streamId)
        self.ry = streamReadFloat32(streamId)
    end
    self:run(connection)
end


---Laeuft auf dem Server. Die Farm kommt aus der Verbindung, nie vom Client.
function VehicleDeliveryPointEvent:run(connection)
    if g_server == nil or connection:getIsServer() then
        return
    end
    local mission = g_currentMission
    if mission == nil or mission.userManager == nil or g_farmManager == nil then
        return
    end
    local userId = mission.userManager:getUserIdByConnection(connection)
    if userId == nil then
        return
    end
    local farm = g_farmManager:getFarmByUserId(userId)
    local farmId = farm ~= nil and farm.farmId or nil
    if farmId == nil or farmId <= 0 or not mission:getHasPlayerPermission("buyVehicle", connection, farmId) then
        return
    end

    if self.action == VehicleDeliveryPointEvent.ACTION_SET then
        VehicleDeliveryPoint.setPoint(farmId, self.x, self.z, self.ry)
    elseif self.action == VehicleDeliveryPointEvent.ACTION_CLEAR then
        VehicleDeliveryPoint.clearPoint(farmId)
    end
end


-- ==================== Konsole (Prototyp) ===============================

function VehicleDeliveryPoint.consoleInfo()
    local px, pz = nil, nil
    if g_localPlayer ~= nil and g_localPlayer.getMapPositionAndLookYaw ~= nil then
        px, pz = g_localPlayer:getMapPositionAndLookYaw()
    end
    local lines = {}
    for farmId, point in pairs(VehicleDeliveryPoint.points) do
        local distance = ""
        if px ~= nil then
            local dx, dz = point.x - px, point.z - pz
            distance = string.format(", %.0f m entfernt", math.sqrt(dx * dx + dz * dz))
        end
        table.insert(lines, string.format("Farm %d: x %.1f, z %.1f, Richtung %.0f Grad%s",
            farmId, point.x, point.z, math.deg(point.ry), distance))
    end
    if #lines == 0 then
        return "Kein Lieferpunkt gesetzt."
    end
    return table.concat(lines, "\n")
end


---Testbefehl: alle offenen Bestellungen jetzt faellig machen und ausliefern.
function VehicleDeliveryPoint.consoleDeliverNow()
    if g_server == nil then
        return "Nur auf dem Server bzw. als Host moeglich."
    end
    local count = 0
    for _, order in ipairs(VehicleDelivery.pendingDeliveries or {}) do
        if order.storeItem ~= nil then
            order.daysLeft = 0
            count = count + 1
        end
    end
    if count == 0 then
        return "Keine offenen Lieferungen."
    end
    VehicleDelivery.advanceDeliveries(1)
    return string.format("%d Lieferung(en) faellig gesetzt.", count)
end


function VehicleDeliveryPoint.install()
    if VehicleDeliveryPoint.installed then
        return
    end
    VehicleDeliveryPoint.installed = true
    if VehicleDeliveryHotspot == nil and g_dedicatedServer == nil then
        Logging.warning("VehicleDelivery: MapHotspot nicht verfuegbar -- Lieferpunkt ohne Kartenmarkierung.")
    end
    if addConsoleCommand ~= nil then
        addConsoleCommand("vdPointInfo", "Lieferpunkte aller Farmen anzeigen", "consoleInfo", VehicleDeliveryPoint)
        addConsoleCommand("vdDeliverNow", "Offene Lieferungen sofort ausliefern (Test)", "consoleDeliverNow",
            VehicleDeliveryPoint)
    end
    if g_messageCenter ~= nil and MessageType ~= nil and MessageType.PLAYER_FARM_CHANGED ~= nil then
        g_messageCenter:subscribe(MessageType.PLAYER_FARM_CHANGED, VehicleDeliveryPoint.onPlayerFarmChanged,
            VehicleDeliveryPoint)
    end
end


function VehicleDeliveryPoint.uninstall()
    if VehicleDeliveryPoint.installed then
        VehicleDeliveryPoint.installed = false
        if removeConsoleCommand ~= nil then
            removeConsoleCommand("vdPointInfo")
            removeConsoleCommand("vdDeliverNow")
        end
        if g_messageCenter ~= nil and MessageType ~= nil and MessageType.PLAYER_FARM_CHANGED ~= nil then
            g_messageCenter:unsubscribe(MessageType.PLAYER_FARM_CHANGED, VehicleDeliveryPoint)
        end
    end
    VehicleDeliveryPoint.reset()
    if VehicleDeliveryPage ~= nil then
        VehicleDeliveryPage.instance = nil
    end
end
