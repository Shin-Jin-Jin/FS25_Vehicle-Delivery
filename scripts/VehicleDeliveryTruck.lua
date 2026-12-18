--
-- VehicleDeliveryTruck (Prototyp)
--
-- Hof-Lieferung per Sattelzug: Zugmaschine + Tieflader spawnen, ankoppeln und
-- eine Maschine auf die Ladeflaeche stellen. Testbefehle vdTruck* plus die
-- Lieferfahrt zum Lieferpunkt (Abschnitt "Lieferfahrt" unten).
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
-- options (optional): farmId, propertyState, isSaved
local function loadStoreItem(storeItem, x, y, z, yRot, callback, args, options)
    options = options or {}
    local data = VehicleLoadingData.new()
    data:setStoreItem(storeItem)
    data:setPropertyState(options.propertyState or VehiclePropertyState.OWNED)
    data:setOwnerFarmId(options.farmId or getFarmId())
    if options.isSaved ~= nil then
        data:setIsSaved(options.isSaved)
    end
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


-- ========================= Lieferfahrt =========================
--
-- Ablauf (nur Server): faellige Bestellung mit Lieferpunkt -> Zug + Tieflader
-- beim Haendler (Shop-Stellplatz der Bestellung) laden und ankoppeln -> kurz
-- setzen lassen -> Ladeflaeche vermessen -> Maschine ueber
-- VehicleDelivery.deliverOrder auf das Deck stellen (Zahlung, Kennzeichen wie bei
-- jeder Lieferung) -> Maschine per Gelenk am Deck sichern -> Standard-Helfer
-- (AIJobGoTo, kostenlos) faehrt zum Lieferpunkt -> Gelenk loesen -> warten.
-- Kein Platz beim Haendler / kein Helfer frei: Zug steht gleich am Lieferpunkt.
-- Kommt der Helfer nicht durch: Maschine wird am Lieferpunkt abgestellt.
-- Waehrend der Fahrt wird die Maschine nicht gespeichert, die Bestellung schon
-- (sie wird nach dem Laden erneut, ohne Zahlung, geliefert).
-- Faehrt der Spieler die Maschine herunter, faehrt der Zug ab (wird geloescht).
-- Nach WAIT_HOURS Spielstunden laedt der Fahrer selbst ab.
-- Zug und Auflieger werden nicht gespeichert; die Maschine schon.

VehicleDeliveryTruck.DELIVERY_ENABLED = true
VehicleDeliveryTruck.DELIVERY_TRUCK = "fh16"
VehicleDeliveryTruck.DELIVERY_TRAILER = "lodeking"
VehicleDeliveryTruck.WAIT_HOURS = 2             -- Spielstunden, dann laedt der Fahrer selbst ab
VehicleDeliveryTruck.MAX_OVERHANG = 3.0         -- m, so weit darf die Maschine ueber die ebene Ladeflaeche ragen
VehicleDeliveryTruck.MAX_MACHINE_WIDTH = 4.6    -- m
VehicleDeliveryTruck.MAX_MACHINE_LENGTH = 15.0  -- m, Vorpruefung vor dem Spawnen
VehicleDeliveryTruck.SETTLE_TIME = 1500         -- ms Echtzeit, bis der Zug steht und vermessen wird
VehicleDeliveryTruck.DEPART_DELAY = 10000       -- ms Echtzeit, die die Maschine vom Deck sein muss
VehicleDeliveryTruck.CHECK_INTERVAL = 500       -- ms Echtzeit zwischen zwei Pruefungen
VehicleDeliveryTruck.DECK_MARGIN_SIDE = 2.5     -- m, seitlich gilt die Maschine bis hier als "auf dem Deck"
VehicleDeliveryTruck.DECK_MARGIN_END = 4.0      -- m, ueber die Deck-Enden hinaus (Rampen)
VehicleDeliveryTruck.RETRY_UNLOAD_MS = 3600000  -- Spielzeit bis zum naechsten Abladeversuch, wenn kein Platz frei war
VehicleDeliveryTruck.DRIVE_ENABLED = true       -- Zug startet beim Haendler und faehrt per Helfer
VehicleDeliveryTruck.SECURE_TIME = 1500         -- ms Echtzeit, bis die Maschine auf dem Deck steht und gesichert wird
VehicleDeliveryTruck.MAX_DRIVE_MS = 1200000     -- ms Echtzeit (20 min), danach gilt die Fahrt als festgefahren

VehicleDeliveryTruck.runs = {}
VehicleDeliveryTruck.timer = 0
VehicleDeliveryTruck.checkTimer = 0


local function getGameTime()
    local environment = g_currentMission ~= nil and g_currentMission.environment or nil
    if environment == nil or environment.currentMonotonicDay == nil or environment.dayTime == nil then
        return nil
    end
    return environment.currentMonotonicDay * 86400000 + environment.dayTime
end

local function getItemSize(item)
    local size = StoreItemUtil.getSizeValues(item.xmlFilename, "vehicle", 0, {})
    if size == nil then
        return 3, 8
    end
    return size.width or 3, size.length or 8
end

local function getIsControlled(vehicle)
    return vehicle ~= nil and vehicle.getIsControlled ~= nil and vehicle:getIsControlled()
end

local function getRunOptions(run)
    return { farmId = run.farmId, propertyState = VehiclePropertyState.NONE, isSaved = false }
end

---Auflieger von hinten nach vorne abkoppeln und loeschen, dann die Zugmaschine.
local function deleteCombination(truck, parts)
    for i = #parts, 1, -1 do
        local part = parts[i]
        local parent = parts[i - 1] or truck
        if getIsUsable(parent) and getIsUsable(part) and parent.detachImplementByObject ~= nil then
            parent:detachImplementByObject(part, true)
        end
        if getIsUsable(part) then
            part:delete()
        end
    end
    if getIsUsable(truck) then
        truck:delete()
    end
end


---Maschine starr mit dem Auflieger verbinden (Muster BaleLoader:createBaleToBaleJoint).
local function createMountJoint(trailer, machine)
    local trailerNode = trailer.components ~= nil and trailer.components[1] ~= nil and trailer.components[1].node or trailer.rootNode
    local machineNode = machine.components ~= nil and machine.components[1] ~= nil and machine.components[1].node or machine.rootNode
    local mx, my, mz = getWorldTranslation(machineNode)

    local trailerTransform = createTransformGroup("vdMountTrailer")
    link(trailerNode, trailerTransform)
    setTranslation(trailerTransform, worldToLocal(trailerNode, mx, my, mz))
    setRotation(trailerTransform, localRotationToLocal(machineNode, trailerNode, 0, 0, 0))
    local machineTransform = createTransformGroup("vdMountMachine")
    link(machineNode, machineTransform)

    local constr = JointConstructor.new()
    constr:setActors(trailerNode, machineNode)
    constr:setJointTransforms(trailerTransform, machineTransform)
    constr:setEnableCollision(false)
    for axis = 0, 2 do
        constr:setRotationLimit(axis, 0, 0)
        constr:setTranslationLimit(axis, true, 0, 0)
    end
    return { index = constr:finalize(), nodes = { trailerTransform, machineTransform } }
end

local function removeMountJoint(joint)
    removeJoint(joint.index)
    for _, node in ipairs(joint.nodes) do
        delete(node)
    end
end

---Gelenke loesen und die Maschinen wieder normal speichern lassen.
local function releaseMachines(run)
    for _, joint in ipairs(run.joints or {}) do
        removeMountJoint(joint)
    end
    run.joints = {}
    for _, machine in ipairs(run.machines or {}) do
        if getIsUsable(machine) then
            machine.isVehicleSaved = true
        end
    end
end


function VehicleDeliveryTruck.getDeliveryItems()
    local truckItem = VehicleDeliveryTruck.findStoreItemBySuffix(VehicleDeliveryTruck.TRUCKS[VehicleDeliveryTruck.DELIVERY_TRUCK])
    local parts = VehicleDeliveryTruck.resolveTrailerParts(VehicleDeliveryTruck.DELIVERY_TRAILER)
    return truckItem, parts
end


---Startet eine Lieferfahrt zum Lieferpunkt der Farm (laeuft asynchron weiter).
-- @return boolean true = Lieferfahrt laeuft, der Auftrag gehoert jetzt ihr
function VehicleDeliveryTruck.startDelivery(order, states)
    if not VehicleDeliveryTruck.DELIVERY_ENABLED or g_server == nil or order == nil or order.storeItem == nil
        or order.ownerFarmId == nil or VehicleDeliveryPoint == nil then
        return false
    end
    local point = VehicleDeliveryPoint.getPoint(order.ownerFarmId)
    if point == nil then
        return false
    end
    local name = tostring(order.itemName)
    if order.storeItem.bundleInfo ~= nil then
        log("'%s' ist ein Paket -- Lieferung ohne Sattelzug.", name)
        return false
    end
    local machineWidth, machineLength = VehicleDeliveryPoint.getOrderSize(order)
    if machineWidth > VehicleDeliveryTruck.MAX_MACHINE_WIDTH or machineLength > VehicleDeliveryTruck.MAX_MACHINE_LENGTH then
        log("'%s' (%.1f x %.1f m) passt nicht auf den Tieflader -- Lieferung ohne Sattelzug.", name, machineWidth, machineLength)
        return false
    end
    local truckItem, parts = VehicleDeliveryTruck.getDeliveryItems()
    if truckItem == nil or parts == nil or #parts == 0 then
        warn("Zugmaschine oder Tieflader nicht gefunden -- Lieferung ohne Sattelzug.")
        return false
    end

    -- Platz fuer den ganzen Zug, laengs in Blickrichtung des Lieferpunkts.
    local truckWidth, truckLength = getItemSize(truckItem)
    local totalWidth, totalLength = math.max(truckWidth, machineWidth), truckLength
    local partLengths = {}
    for i, part in ipairs(parts) do
        local width, length = getItemSize(part)
        partLengths[i] = length
        totalLength = totalLength + length
        totalWidth = math.max(totalWidth, width)
    end
    local spot = VehicleDeliveryPoint.findSpot(point, totalWidth + 0.6, totalLength, 4, 0, states, order.ownerFarmId)
    if spot == nil then
        log("Kein Platz fuer den Sattelzug am Lieferpunkt von Farm %d -- Lieferung ohne Sattelzug.", order.ownerFarmId)
        return false
    end
    local frontShift = (totalLength - truckLength) * 0.5
    -- Ziel der Zugmaschine (Wurzel) am Lieferpunkt.
    local target = {
        x = spot.x + math.sin(spot.ry) * frontShift,
        z = spot.z + math.cos(spot.ry) * frontShift,
        yaw = spot.ry,
    }

    -- Start beim Haendler: am Shop-Stellplatz der Bestellung, wenn dort Platz und ein Helfer frei ist.
    local mode = "parked"
    local aiSystem = g_currentMission ~= nil and g_currentMission.aiSystem or nil
    if VehicleDeliveryTruck.DRIVE_ENABLED and order.spawnX ~= nil and order.spawnZ ~= nil and aiSystem ~= nil
        and AIJobType ~= nil and AIJobType.GOTO ~= nil then
        if aiSystem:getAILimitedReached() then
            log("Kein Helfer frei -- Sattelzug fuer '%s' steht gleich am Lieferpunkt.", name)
        else
            local dealer = { x = order.spawnX, z = order.spawnZ, ry = order.spawnRY or 0 }
            local dealerSpot = VehicleDeliveryPoint.findSpot(dealer, totalWidth + 0.6, totalLength, 4, 0, states, "dealer")
            if dealerSpot ~= nil then
                spot = dealerSpot
                mode = "drive"
            else
                log("Kein Platz beim Haendler -- Sattelzug fuer '%s' steht gleich am Lieferpunkt.", name)
            end
        end
    end

    local dirX, dirZ = math.sin(spot.ry), math.cos(spot.ry)
    local run = {
        mode = mode,
        target = target,
        joints = {},
        order = order,
        farmId = order.ownerFarmId,
        point = { x = point.x, z = point.z, ry = point.ry },
        state = "truck",
        parts = parts,
        partLengths = partLengths,
        nextPart = 1,
        truckLength = truckLength,
        yaw = spot.ry,
        dirX = dirX,
        dirZ = dirZ,
        x = spot.x + dirX * frontShift,
        z = spot.z + dirZ * frontShift,
        trailerParts = {},
        machines = {},
    }
    table.insert(VehicleDeliveryTruck.runs, run)
    if mode == "drive" then
        log("Lieferfahrt fuer '%s' (Farm %d): Sattelzug %.1f x %.1f m startet beim Haendler (%.1f / %.1f).",
            name, run.farmId, totalLength, totalWidth, run.x, run.z)
    else
        log("Lieferfahrt fuer '%s' (Farm %d): Sattelzug %.1f x %.1f m, %.1f m neben dem Lieferpunkt.",
            name, run.farmId, totalLength, totalWidth, spot.offset)
    end
    loadStoreItem(truckItem, run.x, nil, run.z, run.yaw, VehicleDeliveryTruck.onRunTruckLoaded, run, getRunOptions(run))
    return true
end


function VehicleDeliveryTruck.loadNextRunPart(run)
    local behind = run.truckLength * 0.5 + run.partLengths[run.nextPart] * 0.5
    for i = 1, run.nextPart - 1 do
        behind = behind + run.partLengths[i]
    end
    local x = run.x - run.dirX * behind
    local z = run.z - run.dirZ * behind
    loadStoreItem(run.parts[run.nextPart], x, nil, z, run.yaw, VehicleDeliveryTruck.onRunPartLoaded, run, getRunOptions(run))
end


function VehicleDeliveryTruck:onRunTruckLoaded(vehicles, loadingState, run)
    if run.state ~= "truck" then
        return
    end
    if loadingState ~= VehicleLoadingState.OK or vehicles == nil or vehicles[1] == nil then
        VehicleDeliveryTruck.abortRun(run, string.format("Zugmaschine nicht geladen (state=%s)", tostring(loadingState)))
        return
    end
    run.truck = vehicles[1]
    run.state = "parts"
    VehicleDeliveryTruck.loadNextRunPart(run)
end


function VehicleDeliveryTruck:onRunPartLoaded(vehicles, loadingState, run)
    if run.state ~= "parts" then
        return
    end
    if loadingState ~= VehicleLoadingState.OK or vehicles == nil or vehicles[1] == nil then
        VehicleDeliveryTruck.abortRun(run, string.format("Aufliegerteil %d nicht geladen (state=%s)", run.nextPart,
            tostring(loadingState)))
        return
    end
    local part = vehicles[1]
    local parent = run.trailerParts[#run.trailerParts] or run.truck
    table.insert(run.trailerParts, part)
    run.trailer = part
    if not getIsUsable(parent) or not attachToParent(parent, part) then
        VehicleDeliveryTruck.abortRun(run, "Auflieger liess sich nicht ankoppeln")
        return
    end
    if run.nextPart < #run.parts then
        run.nextPart = run.nextPart + 1
        VehicleDeliveryTruck.loadNextRunPart(run)
        return
    end
    -- Erst setzen lassen, dann ist die Kollision an der neuen Stelle und der Zug steht.
    run.state = "settling"
    run.settleUntil = VehicleDeliveryTruck.timer + VehicleDeliveryTruck.SETTLE_TIME
end


---Ladeflaeche vermessen und die bestellte Maschine daraufstellen.
function VehicleDeliveryTruck.loadRunMachine(run)
    local trailer = run.trailer
    if not getIsUsable(trailer) or not getIsUsable(run.truck) then
        VehicleDeliveryTruck.abortRun(run, "Zug nicht mehr vorhanden")
        return
    end
    local samples = VehicleDeliveryTruck.scanDeck(trailer)
    local centerZ, deckLength, deckY = VehicleDeliveryTruck.findMainDeck(samples)
    if centerZ == nil then
        VehicleDeliveryTruck.abortRun(run, "Ladeflaeche nicht gefunden")
        return
    end
    local _, machineLength = VehicleDeliveryPoint.getOrderSize(run.order)
    if machineLength > deckLength + VehicleDeliveryTruck.MAX_OVERHANG then
        VehicleDeliveryTruck.abortRun(run, string.format("Maschine %.1f m, ebene Ladeflaeche nur %.1f m",
            machineLength, deckLength))
        return
    end

    local root = trailer.rootNode
    local x, _, z = localToWorld(root, 0, 0, centerZ)
    local dirX, _, dirZ = localDirectionToWorld(root, 0, 0, 1)
    local yaw = MathUtil.getYRotationFromDirection(dirX, dirZ)
    local _, rootY, _ = getWorldTranslation(root)
    run.deck = { centerZ = centerZ, length = deckLength, relY = deckY - rootY }
    run.state = "machine"
    log("Ladeflaeche: Mitte z=%.1f, Laenge %.1f m -- lade '%s' (%.1f m).", centerZ, deckLength,
        tostring(run.order.itemName), machineLength)

    VehicleDelivery.deliverOrder(run.order, 0, {
        x = x,
        y = deckY + VehicleDeliveryTruck.DROP_HEIGHT,
        z = z,
        ry = yaw,
        silent = true,
        onLoaded = function(loadedVehicles) VehicleDeliveryTruck.onRunMachineLoaded(run, loadedVehicles) end,
        onFailed = function() VehicleDeliveryTruck.finishRun(run) end,
    })
end


function VehicleDeliveryTruck.onRunMachineLoaded(run, vehicles)
    run.machines = {}
    for _, vehicle in ipairs(vehicles or {}) do
        table.insert(run.machines, vehicle)
    end
    if run.mode == "drive" then
        -- Waehrend der Fahrt nicht speichern (die Bestellung wird stattdessen gesichert).
        for _, machine in ipairs(run.machines) do
            machine.isVehicleSaved = false
        end
        run.state = "securing"
        run.secureUntil = VehicleDeliveryTruck.timer + VehicleDeliveryTruck.SECURE_TIME
        return
    end
    VehicleDeliveryTruck.startWaiting(run)
end


---Zug steht am Ziel (oder wurde angehalten): Wartezeit beginnt.
function VehicleDeliveryTruck.startWaiting(run, textKey)
    releaseMachines(run)
    run.state = "waiting"
    local now = getGameTime()
    if now ~= nil then
        run.deadline = now + VehicleDeliveryTruck.WAIT_HOURS * 3600000
    else
        warn("Spielzeit nicht verfuegbar -- der Fahrer laedt nicht selbst ab.")
    end
    log("'%s' steht auf dem Sattelzug (Farm %d), Wartezeit beginnt.", tostring(run.order.itemName), run.farmId)
    VehicleDelivery.notify(string.format(g_i18n:getText(textKey or "vd_notifyTruckArrived"), tostring(run.order.itemName),
        VehicleDeliveryTruck.WAIT_HOURS))
end


---Maschine sichern und den Helfer zum Lieferpunkt schicken.
function VehicleDeliveryTruck.secureAndDrive(run)
    local name = tostring(run.order.itemName)
    if not getIsUsable(run.truck) or not getIsUsable(run.trailer) then
        VehicleDeliveryTruck.finishRun(run)
        return
    end
    for _, machine in ipairs(run.machines) do
        if getIsUsable(machine) then
            table.insert(run.joints, createMountJoint(run.trailer, machine))
        end
    end

    local job = g_currentMission.aiJobTypeManager:createJob(AIJobType.GOTO)
    if job == nil or not job:getIsAvailableForVehicle(run.truck) or g_currentMission.aiSystem:getAILimitedReached() then
        VehicleDeliveryTruck.failDrive(run, "Helfer kann den Zug nicht fahren")
        return
    end
    job.vehicleParameter:setVehicle(run.truck)
    job.positionAngleParameter:setPosition(run.target.x, run.target.z)
    job.positionAngleParameter:setAngle(run.target.yaw)
    job:setValues()
    local isValid, errorMessage = job:validate(run.farmId)
    if not isValid then
        VehicleDeliveryTruck.failDrive(run, "Helfer-Auftrag ungueltig: " .. tostring(errorMessage))
        return
    end
    -- Die Lieferung ist im Preis enthalten: kein Helferlohn.
    job.getPricePerMs = function()
        return 0
    end
    run.job = job
    run.state = "driving"
    run.driveStart = VehicleDeliveryTruck.timer
    g_currentMission.aiSystem:startJob(job, run.farmId)
    log("Helfer faehrt '%s' zum Lieferpunkt von Farm %d (Ziel %.1f / %.1f).", name, run.farmId, run.target.x, run.target.z)
    VehicleDelivery.notify(string.format(g_i18n:getText("vd_notifyTruckOnTheWay"), name))
end


---Helfer der Lieferfahrt anhalten (ohne dass onAIJobStopped reagiert).
function VehicleDeliveryTruck.stopRunJob(run)
    local job = run.job
    run.job = nil
    if job ~= nil and g_currentMission ~= nil and g_currentMission.aiSystem ~= nil then
        local message = AIMessageSuccessStoppedByUser ~= nil and AIMessageSuccessStoppedByUser.new() or nil
        g_currentMission.aiSystem:stopJob(job, message)
    end
end


---Fahrt klappt nicht: Maschine direkt am Lieferpunkt abstellen, Zug weg.
function VehicleDeliveryTruck.failDrive(run, reason)
    local name = tostring(run.order.itemName)
    warn("Lieferfahrt fuer '%s': %s -- Maschine wird am Lieferpunkt abgestellt.", name, reason)
    VehicleDeliveryTruck.stopRunJob(run)
    releaseMachines(run)
    local machines = {}
    for _, machine in ipairs(run.machines) do
        if getIsUsable(machine) then
            table.insert(machines, machine)
        end
    end
    if #machines == 0 or not getIsUsable(run.trailer) then
        VehicleDeliveryTruck.finishRun(run)
        return
    end
    run.state = "waiting"
    VehicleDeliveryTruck.unloadByDriver(run, machines, getGameTime() or 0, "vd_notifyTruckFailed")
end


---MessageType.AI_JOB_STOPPED: Ist es der Helfer einer Lieferfahrt?
function VehicleDeliveryTruck:onAIJobStopped(job, aiMessage)
    for _, run in ipairs(VehicleDeliveryTruck.runs) do
        if run.job ~= nil and run.job == job then
            run.job = nil
            local messageName = aiMessage ~= nil and ClassUtil ~= nil and ClassUtil.getClassNameByObject(aiMessage) or "nil"
            if run.state ~= "driving" then
                return
            end
            if AIMessageSuccessFinishedJob ~= nil and aiMessage ~= nil and aiMessage:isa(AIMessageSuccessFinishedJob) then
                log("Helfer ist mit '%s' am Lieferpunkt angekommen.", tostring(run.order.itemName))
                VehicleDeliveryTruck.startWaiting(run)
            elseif AIMessageSuccessStoppedByUser ~= nil and aiMessage ~= nil and aiMessage:isa(AIMessageSuccessStoppedByUser) then
                log("Lieferfahrt fuer '%s' vom Spieler angehalten -- Zug wartet hier.", tostring(run.order.itemName))
                VehicleDeliveryTruck.startWaiting(run, "vd_notifyTruckStopped")
            else
                VehicleDeliveryTruck.failDrive(run, "Helfer gestoppt (" .. tostring(messageName) .. ")")
            end
            return
        end
    end
end


---Lieferfahrt vor dem Laden der Maschine abbrechen: Zug weg, Maschine direkt liefern.
function VehicleDeliveryTruck.abortRun(run, reason)
    warn("Lieferfahrt fuer '%s' abgebrochen: %s -- Lieferung ohne Sattelzug.", tostring(run.order.itemName), reason)
    VehicleDeliveryTruck.finishRun(run)
    VehicleDeliveryTruck.deliverWithoutTruck(run.order)
end


function VehicleDeliveryTruck.deliverWithoutTruck(order)
    local spawn, blocked = nil, false
    if VehicleDeliveryPoint ~= nil then
        spawn, blocked = VehicleDeliveryPoint.findSpawn(order, {})
    end
    if spawn == nil and blocked then
        VehicleDelivery.notify(string.format(g_i18n:getText("vd_notifyPointBlocked"), tostring(order.itemName)))
    end
    VehicleDelivery.deliverOrder(order, 0, spawn)
end


---Zug und Auflieger loeschen und die Lieferfahrt austragen.
function VehicleDeliveryTruck.finishRun(run)
    releaseMachines(run)
    VehicleDeliveryTruck.stopRunJob(run)
    deleteCombination(run.truck, run.trailerParts)
    run.truck = nil
    run.trailer = nil
    run.trailerParts = {}
    run.state = "done"
    for i = #VehicleDeliveryTruck.runs, 1, -1 do
        if VehicleDeliveryTruck.runs[i] == run then
            table.remove(VehicleDeliveryTruck.runs, i)
        end
    end
end


---Steht die Maschine (Wurzel) noch auf dem Deck? Nur waagerecht geprueft.
function VehicleDeliveryTruck.getIsOnDeck(run, machine)
    local mx, my, mz = getWorldTranslation(machine.rootNode)
    local lx, _, lz = worldToLocal(run.trailer.rootNode, mx, my, mz)
    local halfLength = run.deck.length * 0.5 + VehicleDeliveryTruck.DECK_MARGIN_END
    return math.abs(lx) <= VehicleDeliveryTruck.DECK_MARGIN_SIDE and math.abs(lz - run.deck.centerZ) <= halfLength
end


function VehicleDeliveryTruck.updateWaitingRun(run)
    local name = tostring(run.order.itemName)
    if not getIsUsable(run.truck) or not getIsUsable(run.trailer) then
        log("Sattelzug fuer '%s' ist nicht mehr da -- Lieferfahrt beendet.", name)
        VehicleDeliveryTruck.finishRun(run)
        return
    end

    local onDeck = {}
    for _, machine in ipairs(run.machines) do
        if getIsUsable(machine) and VehicleDeliveryTruck.getIsOnDeck(run, machine) then
            table.insert(onDeck, machine)
        end
    end

    if #onDeck == 0 then
        run.offDeckSince = run.offDeckSince or VehicleDeliveryTruck.timer
        if VehicleDeliveryTruck.timer - run.offDeckSince >= VehicleDeliveryTruck.DEPART_DELAY
            and not getIsControlled(run.truck) then
            log("'%s' abgeladen -- Sattelzug faehrt ab.", name)
            VehicleDelivery.notify(string.format(g_i18n:getText("vd_notifyTruckDeparted"), name))
            VehicleDeliveryTruck.finishRun(run)
        end
        return
    end
    run.offDeckSince = nil

    local now = getGameTime()
    if run.deadline == nil or now == nil or now < run.deadline or getIsControlled(run.truck) then
        return
    end
    for _, machine in ipairs(onDeck) do
        if getIsControlled(machine) then
            return
        end
    end
    VehicleDeliveryTruck.unloadByDriver(run, onDeck, now)
end


---Wartezeit vorbei: Der Fahrer stellt die Maschine(n) am Lieferpunkt ab und faehrt.
function VehicleDeliveryTruck.unloadByDriver(run, machines, now, textKey)
    local name = tostring(run.order.itemName)
    releaseMachines(run)
    local ignore = { [run.truck] = true }
    for _, part in ipairs(run.trailerParts) do
        ignore[part] = true
    end
    for _, machine in ipairs(machines) do
        ignore[machine] = true
    end

    local _, trailerY, _ = getWorldTranslation(run.trailer.rootNode)
    local deckY = trailerY + run.deck.relY
    local itemRotation = VehicleDeliveryPoint.getItemRotation(run.order.storeItem)
    local states = {}
    local placements = {}
    for _, machine in ipairs(machines) do
        local size = machine.size or {}
        local spot = VehicleDeliveryPoint.findSpot(run.point, size.width or 3, size.length or 6, size.height or 3,
            itemRotation, states, run.farmId, ignore)
        if spot == nil then
            log("Kein freier Platz zum Abladen von '%s' -- der Fahrer wartet noch.", name)
            run.deadline = now + VehicleDeliveryTruck.RETRY_UNLOAD_MS
            return
        end
        -- Wurzel ueber der Auflageflaeche wie auf dem Deck; Mitte der Stellflaeche
        -- liegt um widthOffset/lengthOffset neben der Wurzel.
        local _, rootY, _ = getWorldTranslation(machine.rootNode)
        local lift = math.max(0, math.min(1.5, rootY - deckY))
        local wo, lo = size.widthOffset or 0, size.lengthOffset or 0
        local cosY, sinY = math.cos(spot.ry), math.sin(spot.ry)
        table.insert(placements, {
            machine = machine,
            x = spot.x - (wo * cosY + lo * sinY),
            y = spot.y + lift,
            z = spot.z - (-wo * sinY + lo * cosY),
            ry = spot.ry,
        })
    end

    deleteCombination(run.truck, run.trailerParts)
    run.truck = nil
    run.trailer = nil
    run.trailerParts = {}
    for _, placement in ipairs(placements) do
        local machine = placement.machine
        machine:removeFromPhysics()
        machine:setAbsolutePosition(placement.x, placement.y, placement.z, 0, placement.ry, 0)
        machine:addToPhysics()
    end
    log("Der Fahrer hat '%s' am Lieferpunkt von Farm %d abgestellt.", name, run.farmId)
    VehicleDelivery.notify(string.format(g_i18n:getText(textKey or "vd_notifyTruckUnloaded"), name))
    VehicleDeliveryTruck.finishRun(run)
end


---Laeuft jeden Frame (ueber VehicleDelivery:update), prueft alle CHECK_INTERVAL ms.
function VehicleDeliveryTruck.update(dt)
    if g_server == nil or #VehicleDeliveryTruck.runs == 0 then
        return
    end
    VehicleDeliveryTruck.timer = VehicleDeliveryTruck.timer + dt
    VehicleDeliveryTruck.checkTimer = VehicleDeliveryTruck.checkTimer + dt
    if VehicleDeliveryTruck.checkTimer < VehicleDeliveryTruck.CHECK_INTERVAL then
        return
    end
    VehicleDeliveryTruck.checkTimer = 0

    local runs = {}
    for _, run in ipairs(VehicleDeliveryTruck.runs) do
        table.insert(runs, run)
    end
    for _, run in ipairs(runs) do
        if run.state == "settling" and VehicleDeliveryTruck.timer >= run.settleUntil then
            VehicleDeliveryTruck.loadRunMachine(run)
        elseif run.state == "securing" and VehicleDeliveryTruck.timer >= run.secureUntil then
            VehicleDeliveryTruck.secureAndDrive(run)
        elseif run.state == "driving" then
            if not getIsUsable(run.truck) or not getIsUsable(run.trailer) then
                log("Sattelzug fuer '%s' ist unterwegs verschwunden.", tostring(run.order.itemName))
                VehicleDeliveryTruck.failDrive(run, "Zug nicht mehr vorhanden")
            elseif VehicleDeliveryTruck.timer - run.driveStart > VehicleDeliveryTruck.MAX_DRIVE_MS then
                VehicleDeliveryTruck.failDrive(run, "Fahrt dauert zu lange")
            end
        elseif run.state == "waiting" then
            VehicleDeliveryTruck.updateWaitingRun(run)
        end
    end
end


---Auftraege, deren Maschine noch nicht auf dem Zug steht. Werden beim Speichern
-- als offene Bestellung mitgespeichert, damit nichts verloren geht.
function VehicleDeliveryTruck.getUnfinishedOrders()
    local orders = {}
    for _, run in ipairs(VehicleDeliveryTruck.runs) do
        local beforeMachine = run.state == "truck" or run.state == "parts" or run.state == "settling"
        local inTransit = run.mode == "drive"
            and (run.state == "machine" or run.state == "securing" or run.state == "driving")
        if beforeMachine or inTransit then
            table.insert(orders, run.order)
        end
    end
    return orders
end


function VehicleDeliveryTruck.consoleUnloadNow()
    local count = 0
    for _, run in ipairs(VehicleDeliveryTruck.runs) do
        if run.state == "waiting" then
            run.deadline = 0
            count = count + 1
        end
    end
    return string.format("%d Sattelzug/-zuege laden gleich selbst ab.", count)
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

    deleteCombination(VehicleDeliveryTruck.truck, VehicleDeliveryTruck.trailerParts)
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
    addConsoleCommand("vdTruckUnload", "Wartende Liefer-Sattelzuege sofort selbst abladen lassen (Test)",
        "consoleUnloadNow", VehicleDeliveryTruck)
    if g_messageCenter ~= nil and MessageType ~= nil and MessageType.AI_JOB_STOPPED ~= nil then
        g_messageCenter:subscribe(MessageType.AI_JOB_STOPPED, VehicleDeliveryTruck.onAIJobStopped, VehicleDeliveryTruck)
    end
    VehicleDeliveryTruck.installed = true
end

function VehicleDeliveryTruck.uninstall()
    VehicleDeliveryTruck.runs = {}
    VehicleDeliveryTruck.timer = 0
    VehicleDeliveryTruck.checkTimer = 0
    if not VehicleDeliveryTruck.installed or removeConsoleCommand == nil then
        return
    end
    if g_messageCenter ~= nil and MessageType ~= nil and MessageType.AI_JOB_STOPPED ~= nil then
        g_messageCenter:unsubscribe(MessageType.AI_JOB_STOPPED, VehicleDeliveryTruck)
    end
    removeConsoleCommand("vdTruckSpawn")
    removeConsoleCommand("vdTruckLoad")
    removeConsoleCommand("vdTruckRamps")
    removeConsoleCommand("vdTruckInfo")
    removeConsoleCommand("vdTruckRemove")
    removeConsoleCommand("vdTruckUnload")
    VehicleDeliveryTruck.truck = nil
    VehicleDeliveryTruck.trailer = nil
    VehicleDeliveryTruck.trailerParts = {}
    VehicleDeliveryTruck.machines = {}
    VehicleDeliveryTruck.installed = false
end
