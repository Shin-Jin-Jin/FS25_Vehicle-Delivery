--
-- VehicleDeliveryTruck (Prototyp)
--
-- Test fuer die Hof-Lieferung per Sattelzug: Zugmaschine + Tieflader spawnen,
-- ankoppeln und eine Maschine auf die Ladeflaeche stellen. Nur Konsolenbefehle,
-- noch keine Anbindung an die Lieferauftraege.
--
-- Ankoppeln nach dem Muster aus SupportVehicle.enableSupportVehicle (GIANTS):
-- Auflieger an die Position des Sattelkupplungs-Joints setzen, dann
-- attachImplement(..., isAttachedOnLoad = true).
--
-- Autor: Shin_Jin_Jin
-- Hinweis: bewusst KEIN pcall / xpcall (Vorgabe GIANTS).
--

VehicleDeliveryTruck = {}

-- Zugmaschinen (Basisspiel). Schluessel = Konsolenparameter, Wert = Ende des XML-Pfads.
VehicleDeliveryTruck.TRUCKS = {
    fh16       = "vehicles/volvo/fh16/fh16.xml",
    fhelectric = "vehicles/volvo/fhelectric/fhelectric.xml",
    vnx        = "vehicles/volvo/vnx300/vnx300.xml",
    anthem     = "vehicles/mack/anthem/anthem.xml",
    superliner = "vehicles/mack/superliner1979/superliner1979.xml",
    transtar   = "vehicles/international/transtarii/transtariieagle.xml",
}

-- Sattel-Tieflader. Mehrteilige Auflieger als Liste in Kuppel-Reihenfolge
-- (Schwanenhals zuerst, dann Deck). Unbekannte Schluessel werden als
-- Suchbegriff unter den Tiefladern im Shop behandelt (Bundles werden zerlegt).
VehicleDeliveryTruck.TRAILERS = {
    lodeking = {"vehicles/lodeking/renowntriaxlebeavertaillowdrop/renowntriaxlebeavertaillowdrop.xml"},
    demco    = {"vehicles/demco/steeldropdeck/steeldropdeck.xml"},
    brandt   = {"vehicles/brandt/h550/h550gooseneck.xml", "vehicles/brandt/h550/h550.xml"},
    fliegl   = {"flieglsemitrailer.xml"},                                -- Mod FS25_flieglSemiTrailer
    sds2     = {"flieglsds2axle.xml"},                                   -- Mod FS25_Fliegl_SDS_Trailer
    sds3     = {"flieglsds3axle.xml"},                                   -- Mod FS25_Fliegl_SDS_Trailer
    goldhofer2 = {"goldhoferstzvpfront.xml", "goldhoferstzvp2back.xml"}, -- Mod FS25_Goldhofer_StzVp_Pack
    goldhofer3 = {"goldhoferstzvpfront.xml", "goldhoferstzvp3back.xml"}, -- Mod FS25_Goldhofer_StzVp_Pack
}

VehicleDeliveryTruck.DEFAULT_TRUCK = "fh16"
VehicleDeliveryTruck.DEFAULT_TRAILER = "lodeking"

VehicleDeliveryTruck.SPAWN_DISTANCE = 14.0   -- m vor dem Spieler
VehicleDeliveryTruck.SPAWN_TERRAIN_OFFSET = 0.2
VehicleDeliveryTruck.DECK_SCAN_STEP = 0.5    -- m zwischen den Messpunkten auf der Ladeflaeche
VehicleDeliveryTruck.DECK_FLAT_TOLERANCE = 0.03 -- m Hoehensprung zwischen zwei Messpunkten, ab dem ein ebener Abschnitt endet
VehicleDeliveryTruck.DECK_FLAT_DRIFT = 0.06     -- m Abweichung vom Anfang des Abschnitts (faengt flache Rampen/Stufen ab)
VehicleDeliveryTruck.DROP_HEIGHT = 0.3       -- m ueber der Ladeflaeche spawnen, dann absetzen lassen

VehicleDeliveryTruck.truck = nil
VehicleDeliveryTruck.trailer = nil          -- letztes Teil = Ladeflaeche
VehicleDeliveryTruck.trailerParts = {}      -- alle Aufliegerteile in Kuppel-Reihenfolge
VehicleDeliveryTruck.machines = {}
VehicleDeliveryTruck.installed = false


local function log(text, ...)
    Logging.info("VehicleDeliveryTruck: " .. text, ...)
end

local function warn(text, ...)
    Logging.warning("VehicleDeliveryTruck: " .. text, ...)
end

local function getFarmId()
    if g_currentMission ~= nil and g_currentMission.getFarmId ~= nil then
        local farmId = g_currentMission:getFarmId()
        if farmId ~= nil and farmId ~= 0 then
            return farmId
        end
    end
    return 1
end

local function getIsUsable(vehicle)
    return vehicle ~= nil and not vehicle.isDeleted and vehicle.rootNode ~= nil
end


-- ========================= Store-Items finden =========================

---Store-Item, dessen XML-Pfad (klein geschrieben) auf suffix endet.
function VehicleDeliveryTruck.findStoreItemBySuffix(suffix)
    if g_storeManager == nil or suffix == nil then
        return nil
    end
    suffix = string.lower(suffix)
    local n = string.len(suffix)
    local function matches(item)
        local filename = item ~= nil and item.xmlFilename ~= nil and string.lower(item.xmlFilename) or nil
        return filename ~= nil and string.len(filename) >= n and string.sub(filename, -n) == suffix
    end
    for _, item in ipairs(g_storeManager:getItems()) do
        if matches(item) then
            return item
        end
    end
    -- Teile, die nur innerhalb eines Bundles existieren (z. B. Schwanenhals + Deck).
    for _, item in ipairs(g_storeManager:getItems()) do
        if item.bundleInfo ~= nil and item.bundleInfo.bundleItems ~= nil then
            for _, bundleItem in ipairs(item.bundleInfo.bundleItems) do
                if matches(bundleItem.item) then
                    return bundleItem.item
                end
            end
        end
    end
    return nil
end

local function getItemDisplayName(item)
    local brandName = ""
    if item.brandIndex ~= nil and g_brandManager ~= nil then
        local brand = g_brandManager:getBrandByIndex(item.brandIndex)
        if brand ~= nil then
            brandName = brand.title or brand.name or ""
        end
    end
    return string.format("%s %s", brandName, tostring(item.name))
end

local function getSearchText(item)
    local filename = item.xmlFilename ~= nil and item.xmlFilename or ""
    return string.lower(getItemDisplayName(item) .. " " .. filename)
end

local function splitWords(term)
    local words = {}
    for word in string.gmatch(string.lower(term), "%S+") do
        table.insert(words, word)
    end
    return words
end

local function matchesAllWords(text, words)
    for _, word in ipairs(words) do
        if string.find(text, word, 1, true) == nil then
            return false
        end
    end
    return true
end

local function getHasCategory(item, categoryName)
    if item.categoryNames ~= nil then
        for _, name in ipairs(item.categoryNames) do
            if string.upper(name) == categoryName then
                return true
            end
        end
    end
    return item.categoryName ~= nil and string.upper(item.categoryName) == categoryName
end

---Fahrzeug-Store-Items, bei denen jedes Wort des Suchbegriffs in Marke, Name
-- oder Dateiname vorkommt. Optional nur eine Shop-Kategorie (z. B. "LOWLOADERS").
function VehicleDeliveryTruck.searchVehicles(term, categoryName)
    local results = {}
    if g_storeManager == nil or term == nil or term == "" then
        return results
    end
    local words = splitWords(term)
    for _, item in ipairs(g_storeManager:getItems()) do
        local isVehicle = StoreSpecies == nil or item.species == StoreSpecies.VEHICLE
        if isVehicle and not item.isBundleItem and item.showInStore ~= false and item.name ~= nil
            and (categoryName == nil or getHasCategory(item, categoryName))
            and matchesAllWords(getSearchText(item), words) then
            table.insert(results, item)
        end
    end
    return results
end

---Bei keinem Treffer: alle Fahrzeuge zum ersten Wort (meist die Marke) ins Log.
function VehicleDeliveryTruck.logSuggestions(term)
    local words = splitWords(term)
    if words[1] == nil then
        return
    end
    local names = {}
    for _, item in ipairs(VehicleDeliveryTruck.searchVehicles(words[1])) do
        table.insert(names, getItemDisplayName(item))
        if #names >= 30 then
            break
        end
    end
    if #names > 0 then
        log("Vorschlaege zu '%s': %s", words[1], table.concat(names, " | "))
    end
end


-- ========================= Spawnen =========================

---Laedt ein Store-Item an einer Position. callback(target, vehicles, state, args)
local function loadStoreItem(storeItem, x, y, z, yRot, callback, args)
    local data = VehicleLoadingData.new()
    data:setStoreItem(storeItem)
    data:setPropertyState(VehiclePropertyState.OWNED)
    data:setOwnerFarmId(getFarmId())
    data:setIgnoreShopOffset(true)
    if y == nil then
        data:setPosition(x, nil, z, VehicleDeliveryTruck.SPAWN_TERRAIN_OFFSET)
    else
        data:setPosition(x, y, z)
    end
    data:setRotation(0, yRot, 0)
    data:load(callback, VehicleDeliveryTruck, args)
end

---Passendes Joint-Paar: freier Joint am Zugfahrzeug mit gleichem Typ wie ein
-- Eingangs-Joint des Anhaengers (deckt semitrailer und semitrailerHook ab).
local function findJointPair(parent, child)
    if parent == nil or child == nil or parent.getAttacherJoints == nil or child.getInputAttacherJoints == nil then
        return nil, nil
    end
    for inputIndex, inputJoint in ipairs(child:getInputAttacherJoints()) do
        for jointIndex, joint in ipairs(parent:getAttacherJoints()) do
            local isFree = joint.jointIndex == nil or joint.jointIndex == 0
            if isFree and joint.jointType == inputJoint.jointType then
                return jointIndex, inputIndex
            end
        end
    end
    return nil, nil
end

---Kuppelt child an parent (Muster SupportVehicle: an den Joint setzen, dann attach).
local function attachToParent(parent, child)
    local jointIndex, inputIndex = findJointPair(parent, child)
    log("Joints: %s #%s -> %s #%s", tostring(parent.configFileName), tostring(jointIndex),
        tostring(child.configFileName), tostring(inputIndex))
    if jointIndex == nil then
        warn("Kein passendes Joint-Paar gefunden -- nicht angekoppelt.")
        return false
    end

    local attacherJoint = parent:getAttacherJoints()[jointIndex]
    local inputJoint = child:getInputAttacherJoints()[inputIndex]
    if attacherJoint.jointTransform == nil or inputJoint.jointOrigOffsetComponent == nil then
        warn("Joint-Daten unvollstaendig -- nicht angekoppelt.")
        return false
    end

    local x, y, z = localToWorld(attacherJoint.jointTransform, unpack(inputJoint.jointOrigOffsetComponent))
    local rx, ry, rz = localRotationToWorld(attacherJoint.jointTransform, unpack(inputJoint.jointOrigRotOffsetComponent))
    child:removeFromPhysics()
    child:setAbsolutePosition(x, y, z, rx, ry, rz)
    child:addToPhysics()

    parent:attachImplement(child, inputIndex, jointIndex, true, nil, nil, true)
    return true
end

---Bundle-Store-Item in seine Teile zerlegen (Reihenfolge wie im Bundle).
local function expandBundle(item)
    if item.bundleInfo == nil or item.bundleInfo.bundleItems == nil then
        return {item}
    end
    local parts = {}
    for _, bundleItem in ipairs(item.bundleInfo.bundleItems) do
        local part = bundleItem.item or g_storeManager:getItemByXMLFilename(bundleItem.xmlFilename)
        if part == nil then
            warn("Bundle-Teil '%s' nicht im Shop gefunden.", tostring(bundleItem.xmlFilename))
            return nil
        end
        table.insert(parts, part)
    end
    return parts
end

---Aufliegerteile zu einem Schluessel oder Suchbegriff.
function VehicleDeliveryTruck.resolveTrailerParts(trailerKey)
    local suffixes = VehicleDeliveryTruck.TRAILERS[trailerKey]
    if suffixes ~= nil then
        local parts = {}
        for _, suffix in ipairs(suffixes) do
            local item = VehicleDeliveryTruck.findStoreItemBySuffix(suffix)
            if item == nil then
                return nil
            end
            table.insert(parts, item)
        end
        return parts
    end

    local results = VehicleDeliveryTruck.searchVehicles(trailerKey, "LOWLOADERS")
    if #results > 1 then
        local names = {}
        for i = 1, math.min(#results, 8) do
            table.insert(names, getItemDisplayName(results[i]))
        end
        log("%d Tieflader zu '%s': %s", #results, trailerKey, table.concat(names, " | "))
    end
    if results[1] == nil then
        return nil
    end
    return expandBundle(results[1])
end

---Sattelzug spawnen: erst Zugmaschine, dann die Aufliegerteile nacheinander.
function VehicleDeliveryTruck.spawnCombination(truckKey, trailerKey)
    local truckItem = VehicleDeliveryTruck.findStoreItemBySuffix(VehicleDeliveryTruck.TRUCKS[truckKey])
    if truckItem == nil then
        return string.format("Zugmaschine '%s' nicht gefunden.", tostring(truckKey))
    end
    local parts = VehicleDeliveryTruck.resolveTrailerParts(trailerKey)
    if parts == nil or #parts == 0 then
        return string.format("Auflieger '%s' nicht gefunden (Mod installiert und im Savegame aktiv?).", tostring(trailerKey))
    end
    if g_localPlayer == nil or g_localPlayer.getMapPositionAndLookYaw == nil then
        return "Keine Spielerposition verfuegbar."
    end

    -- Zug quer vor den Spieler stellen, damit der Auflieger nicht auf ihm landet.
    local px, pz, lookYaw = g_localPlayer:getMapPositionAndLookYaw()
    local x = px + math.sin(lookYaw) * VehicleDeliveryTruck.SPAWN_DISTANCE
    local z = pz + math.cos(lookYaw) * VehicleDeliveryTruck.SPAWN_DISTANCE
    local truckYaw = lookYaw + math.pi * 0.5

    local names = {}
    for _, part in ipairs(parts) do
        table.insert(names, getItemDisplayName(part))
    end
    log("Spawne %s + %s bei %.1f / %.1f", getItemDisplayName(truckItem), table.concat(names, " + "), x, z)
    loadStoreItem(truckItem, x, nil, z, truckYaw, VehicleDeliveryTruck.onTruckLoaded, {
        parts = parts, nextPart = 1, x = x, z = z, yaw = truckYaw,
    })
    return "Sattelzug wird geladen ..."
end

---Naechstes Aufliegerteil laden (20 m je Teil hinter der Zugmaschine, dann an die Kupplung).
local function loadNextPart(args)
    local part = args.parts[args.nextPart]
    local distance = 20 * args.nextPart
    local backX = args.x - math.sin(args.yaw) * distance
    local backZ = args.z - math.cos(args.yaw) * distance
    loadStoreItem(part, backX, nil, backZ, args.yaw, VehicleDeliveryTruck.onTrailerLoaded, args)
end

function VehicleDeliveryTruck:onTruckLoaded(vehicles, loadingState, args)
    if loadingState ~= VehicleLoadingState.OK or vehicles == nil or vehicles[1] == nil then
        warn("Zugmaschine konnte nicht geladen werden (state=%s).", tostring(loadingState))
        return
    end
    VehicleDeliveryTruck.truck = vehicles[1]
    VehicleDeliveryTruck.trailerParts = {}
    loadNextPart(args)
end

function VehicleDeliveryTruck:onTrailerLoaded(vehicles, loadingState, args)
    if loadingState ~= VehicleLoadingState.OK or vehicles == nil or vehicles[1] == nil then
        warn("Aufliegerteil %d konnte nicht geladen werden (state=%s).", args.nextPart, tostring(loadingState))
        return
    end
    local part = vehicles[1]
    local parent = VehicleDeliveryTruck.trailerParts[#VehicleDeliveryTruck.trailerParts] or VehicleDeliveryTruck.truck
    table.insert(VehicleDeliveryTruck.trailerParts, part)
    VehicleDeliveryTruck.trailer = part

    if not getIsUsable(parent) then
        warn("Zugfahrzeug fehlt -- Teil bleibt abgekoppelt stehen.")
        return
    end
    if not attachToParent(parent, part) then
        return
    end

    if args.nextPart < #args.parts then
        args.nextPart = args.nextPart + 1
        loadNextPart(args)
        return
    end
    log("Auflieger angekoppelt (%d Teil(e)).", #VehicleDeliveryTruck.trailerParts)
    VehicleDelivery.notify("Sattelzug steht bereit. Maschine laden: vdTruckLoad <Name>")
end


-- ========================= Ladeflaeche vermessen =========================

-- raycastAll-Callback: true = weitermelden, false = stoppen (wie PushHandTool).
-- Ladung und Zugmaschine werden uebersprungen, der erste Treffer am Auflieger zaehlt.
function VehicleDeliveryTruck:onDeckRaycast(hitObjectId, x, y, z, distance)
    if g_currentMission.nodeToObject[hitObjectId] ~= self.rayTarget then
        return true
    end
    self.rayHitY = y
    return false
end

---Misst die Hoehe der Ladeflaeche entlang der Laengsachse des Aufliegers.
-- Rueckgabe: Liste {z = lokales Z, y = Welthoehe oder nil}
function VehicleDeliveryTruck.scanDeck(trailer)
    local samples = {}
    local root = trailer.rootNode
    local size = trailer.size or {length = 14, lengthOffset = 0, height = 2}
    local front = (size.lengthOffset or 0) + size.length * 0.5
    local rear = (size.lengthOffset or 0) - size.length * 0.5
    local mask = CollisionFlag.VEHICLE

    local localZ = front
    while localZ >= rear do
        local wx, wy, wz = localToWorld(root, 0, 0, localZ)
        VehicleDeliveryTruck.rayTarget = trailer
        VehicleDeliveryTruck.rayHitY = nil
        raycastAll(wx, wy + 8, wz, 0, -1, 0, 12, "onDeckRaycast", VehicleDeliveryTruck, mask)
        table.insert(samples, {z = localZ, y = VehicleDeliveryTruck.rayHitY})
        localZ = localZ - VehicleDeliveryTruck.DECK_SCAN_STEP
    end
    return samples
end

---Laengster ebener Abschnitt der Ladeflaeche (bei Drop Decks die untere Ebene).
-- Ein Abschnitt endet, wenn die Hoehe zwischen zwei Messpunkten um mehr als
-- DECK_FLAT_TOLERANCE springt (Stufe, Schwanenhals, abfallendes Heck).
-- Rueckgabe: mitte (lokales Z), laenge, mittlere Hoehe (Welt)
function VehicleDeliveryTruck.findMainDeck(samples)
    local tolerance = VehicleDeliveryTruck.DECK_FLAT_TOLERANCE
    local best = nil
    local run = nil

    for _, s in ipairs(samples) do
        if s.y ~= nil and run ~= nil and math.abs(s.y - run.lastY) <= tolerance
            and math.abs(s.y - run.firstY) <= VehicleDeliveryTruck.DECK_FLAT_DRIFT then
            run.endZ = s.z
            run.lastY = s.y
            run.sumY = run.sumY + s.y
            run.count = run.count + 1
        elseif s.y ~= nil then
            run = {startZ = s.z, endZ = s.z, firstY = s.y, lastY = s.y, sumY = s.y, count = 1}
        else
            run = nil
        end

        if run ~= nil then
            local len = run.startZ - run.endZ
            local avgY = run.sumY / run.count
            -- laengster Abschnitt gewinnt; bei gleicher Laenge der tiefere
            if best == nil or len > best.len + 0.01 or (math.abs(len - best.len) <= 0.01 and avgY < best.y) then
                best = {len = len, centerZ = (run.startZ + run.endZ) * 0.5, y = avgY}
            end
        end
    end

    if best == nil then
        return nil
    end
    return best.centerZ, best.len + VehicleDeliveryTruck.DECK_SCAN_STEP, best.y
end

local function formatProfile(samples, rootY)
    local parts = {}
    for _, s in ipairs(samples) do
        if s.y ~= nil then
            table.insert(parts, string.format("%.1f:%.2f", s.z, s.y - rootY))
        else
            table.insert(parts, string.format("%.1f:-", s.z))
        end
    end
    return table.concat(parts, " ")
end


-- ========================= Maschine laden =========================

function VehicleDeliveryTruck.loadMachine(storeItem)
    local trailer = VehicleDeliveryTruck.trailer
    if not getIsUsable(trailer) then
        return "Kein Test-Auflieger da -- erst vdTruckSpawn."
    end

    local samples = VehicleDeliveryTruck.scanDeck(trailer)
    local centerZ, deckLength, deckY = VehicleDeliveryTruck.findMainDeck(samples)
    if centerZ == nil then
        return "Ladeflaeche nicht gefunden (Raycast traf den Auflieger nicht). Siehe vdTruckInfo."
    end

    local size = StoreItemUtil.getSizeValues(storeItem.xmlFilename, "vehicle", 0, {})
    local machineLength = size ~= nil and size.length or 0
    local machineWidth = size ~= nil and size.width or 0
    log("Ladeflaeche: Mitte z=%.1f, Laenge %.1f m, Hoehe %.2f | Maschine %.1f x %.1f m",
        centerZ, deckLength, deckY, machineLength, machineWidth)
    if machineLength > deckLength then
        warn("Maschine ist %.1f m laenger als die ebene Ladeflaeche.", machineLength - deckLength)
    end

    local root = trailer.rootNode
    local x, _, z = localToWorld(root, 0, 0, centerZ)
    local dirX, _, dirZ = localDirectionToWorld(root, 0, 0, 1)
    local yaw = MathUtil.getYRotationFromDirection(dirX, dirZ)

    loadStoreItem(storeItem, x, deckY + VehicleDeliveryTruck.DROP_HEIGHT, z, yaw,
        VehicleDeliveryTruck.onMachineLoaded, {name = getItemDisplayName(storeItem)})
    return string.format("Lade %s auf den Auflieger ...", getItemDisplayName(storeItem))
end

function VehicleDeliveryTruck:onMachineLoaded(vehicles, loadingState, args)
    if loadingState ~= VehicleLoadingState.OK or vehicles == nil or vehicles[1] == nil then
        warn("Maschine '%s' konnte nicht geladen werden (state=%s).", tostring(args.name), tostring(loadingState))
        return
    end
    for _, vehicle in ipairs(vehicles) do
        table.insert(VehicleDeliveryTruck.machines, vehicle)
    end
    log("'%s' steht auf dem Auflieger.", tostring(args.name))
end


-- ========================= Konsolenbefehle =========================

function VehicleDeliveryTruck.consoleSpawn(_, truckKey, trailerKey, extra, ...)
    if g_server == nil then
        return "Nur im Einzelspieler / als Host."
    end
    truckKey = string.lower(truckKey or VehicleDeliveryTruck.DEFAULT_TRUCK)
    trailerKey = string.lower(trailerKey or VehicleDeliveryTruck.DEFAULT_TRAILER)
    if extra ~= nil then
        trailerKey = trailerKey .. " " .. string.lower(table.concat({extra, ...}, " "))
    end
    if VehicleDeliveryTruck.TRUCKS[truckKey] == nil then
        return "Zugmaschine unbekannt. Moeglich: fh16, fhelectric, vnx, anthem, superliner, transtar"
    end
    VehicleDeliveryTruck.removeAll()
    return VehicleDeliveryTruck.spawnCombination(truckKey, trailerKey)
end

function VehicleDeliveryTruck.consoleLoad(_, ...)
    if g_server == nil then
        return "Nur im Einzelspieler / als Host."
    end
    local term = table.concat({...}, " ")
    if term == "" then
        return "Benutzung: vdTruckLoad <Name>, z. B. vdTruckLoad fendt 724"
    end
    local results = VehicleDeliveryTruck.searchVehicles(term)
    if #results == 0 then
        VehicleDeliveryTruck.logSuggestions(term)
        return string.format("Keine Maschine zu '%s' gefunden. Vorschlaege im Log.", term)
    end
    if #results > 1 then
        local names = {}
        for i = 1, math.min(#results, 8) do
            table.insert(names, getItemDisplayName(results[i]))
        end
        log("%d Treffer fuer '%s': %s", #results, term, table.concat(names, " | "))
    end
    return VehicleDeliveryTruck.loadMachine(results[1])
end

function VehicleDeliveryTruck.consoleRamps()
    local trailer = VehicleDeliveryTruck.trailer
    if not getIsUsable(trailer) then
        return "Kein Test-Auflieger da."
    end
    if trailer.setFoldDirection == nil or trailer.getToggledFoldDirection == nil then
        return "Auflieger hat keine Klapprampen (Foldable)."
    end
    trailer:setFoldDirection(trailer:getToggledFoldDirection())
    return "Rampen werden bewegt."
end

function VehicleDeliveryTruck.consoleInfo()
    local truck = VehicleDeliveryTruck.truck
    local trailer = VehicleDeliveryTruck.trailer
    if not getIsUsable(trailer) then
        return "Kein Test-Auflieger da."
    end
    if getIsUsable(truck) and truck.getAttacherJoints ~= nil then
        for index, joint in ipairs(truck:getAttacherJoints()) do
            log("Zugmaschine Joint #%d: Typ %s, belegt=%s", index, tostring(joint.jointType), tostring(joint.jointIndex ~= 0))
        end
    end
    if trailer.size ~= nil then
        log("Auflieger: Laenge %.1f, Breite %.1f, lengthOffset %.2f", trailer.size.length, trailer.size.width, trailer.size.lengthOffset or 0)
    end
    local samples = VehicleDeliveryTruck.scanDeck(trailer)
    local _, rootY, _ = getWorldTranslation(trailer.rootNode)
    log("Profil (lokales z : Hoehe ueber Wurzel): %s", formatProfile(samples, rootY))
    local centerZ, deckLength, deckY = VehicleDeliveryTruck.findMainDeck(samples)
    if centerZ ~= nil then
        log("Ladeflaeche: Mitte z=%.1f, Laenge %.1f m, Hoehe %.2f ueber Wurzel", centerZ, deckLength, deckY - rootY)
    end
    return "Info im Log (log.txt)."
end

function VehicleDeliveryTruck.removeAll()
    for _, machine in ipairs(VehicleDeliveryTruck.machines) do
        if getIsUsable(machine) then
            machine:delete()
        end
    end
    VehicleDeliveryTruck.machines = {}

    -- Teile von hinten nach vorne abkoppeln und loeschen.
    local parts = VehicleDeliveryTruck.trailerParts
    for i = #parts, 1, -1 do
        local part = parts[i]
        local parent = parts[i - 1] or VehicleDeliveryTruck.truck
        if getIsUsable(parent) and getIsUsable(part) and parent.detachImplementByObject ~= nil then
            parent:detachImplementByObject(part, true)
        end
        if getIsUsable(part) then
            part:delete()
        end
    end
    if getIsUsable(VehicleDeliveryTruck.truck) then
        VehicleDeliveryTruck.truck:delete()
    end
    VehicleDeliveryTruck.truck = nil
    VehicleDeliveryTruck.trailer = nil
    VehicleDeliveryTruck.trailerParts = {}
end

function VehicleDeliveryTruck.consoleRemove()
    VehicleDeliveryTruck.removeAll()
    return "Test-Fahrzeuge entfernt."
end


-- ========================= Ein-/Aushaengen =========================

function VehicleDeliveryTruck.install()
    if VehicleDeliveryTruck.installed or addConsoleCommand == nil then
        return
    end
    addConsoleCommand("vdTruckSpawn", "Sattelzug vor dir: vdTruckSpawn [Zugmaschine] [Auflieger oder Suchbegriff]",
        "consoleSpawn", VehicleDeliveryTruck)
    addConsoleCommand("vdTruckLoad", "Maschine auf den Test-Auflieger stellen: vdTruckLoad <Name>", "consoleLoad", VehicleDeliveryTruck)
    addConsoleCommand("vdTruckRamps", "Rampen des Test-Aufliegers auf/zu", "consoleRamps", VehicleDeliveryTruck)
    addConsoleCommand("vdTruckInfo", "Joints und Ladeflaechen-Profil ins Log", "consoleInfo", VehicleDeliveryTruck)
    addConsoleCommand("vdTruckRemove", "Test-Sattelzug und Maschinen entfernen", "consoleRemove", VehicleDeliveryTruck)
    VehicleDeliveryTruck.installed = true
end

function VehicleDeliveryTruck.uninstall()
    if not VehicleDeliveryTruck.installed or removeConsoleCommand == nil then
        return
    end
    removeConsoleCommand("vdTruckSpawn")
    removeConsoleCommand("vdTruckLoad")
    removeConsoleCommand("vdTruckRamps")
    removeConsoleCommand("vdTruckInfo")
    removeConsoleCommand("vdTruckRemove")
    VehicleDeliveryTruck.truck = nil
    VehicleDeliveryTruck.trailer = nil
    VehicleDeliveryTruck.trailerParts = {}
    VehicleDeliveryTruck.machines = {}
    VehicleDeliveryTruck.installed = false
end
