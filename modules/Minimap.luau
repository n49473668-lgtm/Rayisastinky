--[[ module: Modules/Visual/Minimap ]]
-- Ported from Minimap v9.4 (pasted-text.txt)
-- Registers under I.RepModules['Modules/Visual/Minimap']
-- Standalone, no external deps beyond standard services + optional getgenv().bedwars

--!nocheck
-- Minimap v9.4 — Stability release
-- Changes from v9.3:
-- [N4] kitespRemoveByKey: clean pendingKitespRetry array on removal
-- [N5] playerMarks orphan cleanup: separated, runs even when ST.players off
-- [N6] startPlayerHooks: connect BEFORE refresh (race fix)
-- [N7] getKitIcon: cache miss ("") so no repeated pcall
-- [N8] getCharHP: single GetAttributes call (was two)
-- [N10] collectGenerators: name change detection for GeneratorAdornee

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local CollectionService = game:GetService("CollectionService")
local Teams = game:GetService("Teams")

local LP = Players.LocalPlayer

-- ============================================================
-- Constants
-- ============================================================
local VERSION = "9.6"

local ROOT_SIZE = 338
local MIN_SIZE = 240
local TURN_RATE = 45
local GEN_RETRY = 5
local DROP_CELL = 4
local GEN_SIDE = 24
local DROP_ICON_SIZE = 18
local BED_W = 26
local BED_H = 36
local CH_ME = 27
local CH_ENEMY = 19
local CH_ALLY = 15
local ARROW_ME = {2, 9}
local ARROW_ENEMY = {2, 7}
local ARROW_ALLY = {2, 6}
local ISLAND_R = 40
local GRID_N = 24
local GRID_CELLS = GRID_N * GRID_N
local PAD_STUDS = 26
local SNAP_ANG = 0.0015
local SNAP_BIG_ANG = math.pi * 0.35
local ROT_EPSILON = 0.0017
local MAP_FILL = 0.92
local HP_BAR_W = 22
local HP_BAR_H = 4
local BUDGET_MS = 2.5
local ERROR_MAX = 5
local SCAN_COOLDOWN = 1.0

local POOL_TERRAIN_MAX = GRID_CELLS
local POOL_DROP_MAX = 300
local POOL_GEN_MAX = 60
local POOL_BED_MAX = 40
local POOL_KITESP_MAX = 200

local TERRAIN_BATCH_MIN = 16
local TERRAIN_BATCH_MAX = 256
local TERRAIN_BATCH_INIT = 96
local FRAME_MS_HIGH = 14
local FRAME_MS_LOW = 8
local FRAME_MS_DEGRADE = 15

-- Cadence
local CADENCE_KIT = 10
local CADENCE_GEN_LABEL = 3
local CADENCE_HP = 6
local CADENCE_KITESP_RETRY = 30
local KITESP_RETRY_MAX = 60

-- Kit miss TTL
local KIT_MISS_TTL = 30

-- Colors
local C_MAIN = Color3.fromRGB(22, 27, 35)
local C_MAIN_DARK = Color3.fromRGB(14, 18, 25)
local C_STROKE = Color3.fromRGB(55, 68, 82)
local C_ACCENT = Color3.fromHSV(0.46, 0.96, 0.52)
local COL_DIA = Color3.fromRGB(105, 200, 255)
local COL_EME = Color3.fromRGB(75, 235, 145)
local COL_UNK = Color3.fromRGB(150, 150, 150)
local COL_CD = Color3.fromRGB(255, 214, 110)
local C_TERR_A = Color3.fromRGB(30, 32, 38)
local C_TERR_B = Color3.fromRGB(45, 48, 56)
local C_TERR_C = Color3.fromRGB(60, 64, 74)
local C_HP_GREEN = Color3.fromRGB(60, 220, 120)
local C_HP_ORANGE = Color3.fromRGB(255, 180, 60)
local C_HP_RED = Color3.fromRGB(240, 60, 60)
local C_HP_DEAD = Color3.fromRGB(90, 90, 90)

local TEAM_RGB = {
Blue = Color3.fromRGB(73, 180, 242),
Orange = Color3.fromRGB(242, 142, 41),
Pink = Color3.fromRGB(255, 85, 255),
Yellow = Color3.fromRGB(255, 255, 85),
}

local VALID_RESOURCES = {
diamond = true,
emerald = true,
iron = true,
gold = true,
}

local KITESP_TAGS = {
{ tag = "alchemist_ingedients", icon = "wild_flower" },
{ tag = "bee", icon = "bee" },
{ tag = "treeOrb", icon = "natures_essence_1" },
{ tag = "ghost", icon = "ghost_orb" },
{ tag = "hidden-metal", icon = "iron" },
{ tag = "SheepModel", icon = "purple_hay_bale" },
{ tag = "alchemy_crystal", icon = "wild_flower" },
{ tag = "stars", icon = "crit_star" },
}

-- ============================================================
-- Session stats
-- ============================================================
local STATS = {
version = VERSION,
startedAt = tick(),
frames = 0,
framesOverBudget = 0,
framesSkippedUnfocused = 0,
framesSkippedIdle = 0,
lastFrameMs = 0,
avgFrameMs = 0,
maxFrameMs = 0,
dropPool = 0,
genPool = 0,
bedPool = 0,
kitespPool = 0,
terrainPool = 0,
errors = 0,
subsystem = {
players = 0,
kitesp = 0,
terrain = 0,
beds = 0,
gens = 0,
drops = 0,
},
}
pcall(function() getgenv().__MM_STATS = STATS end)

local frameMsEMA = BUDGET_MS

local function updateFrameEMA(ms)
frameMsEMA = frameMsEMA * 0.95 + ms * 0.05
STATS.lastFrameMs = ms
STATS.avgFrameMs = frameMsEMA
if ms > STATS.maxFrameMs then STATS.maxFrameMs = ms end
end

-- ============================================================
-- Focus state
-- ============================================================
local focused = true
local justRefocused = false
local focusHooks = {}

local function bindFocusSignals()
if #focusHooks > 0 then return end
focusHooks[1] = UserInputService.WindowFocused:Connect(function()
focused = true
justRefocused = true
end)
focusHooks[2] = UserInputService.WindowFocusReleased:Connect(function()
focused = false
end)
end

local function unbindFocusSignals()
for i = 1, #focusHooks do
pcall(function() focusHooks[i]:Disconnect() end)
end
table.clear(focusHooks)
end

-- ============================================================
-- Frame budget
-- ============================================================
local frameStart = 0
local usedMs = 0

local function budgetBegin()
frameStart = os.clock()
usedMs = 0
end

local function budgetUpdate()
usedMs = (os.clock() - frameStart) * 1000
end

local function overBudget()
return usedMs >= BUDGET_MS
end

local function remainingBudget()
return BUDGET_MS - usedMs
end

-- ============================================================
-- Error tracking
-- ============================================================
local ERROR_COUNT = {}

local function recordError(subsystem, err)
local n = (ERROR_COUNT[subsystem] or 0) + 1
ERROR_COUNT[subsystem] = n
STATS.errors = STATS.errors + 1
if n <= 2 then
warn("[Minimap] " .. subsystem .. ": " .. tostring(err))
elseif n == ERROR_MAX then
warn("[Minimap] " .. subsystem .. " disabled after " .. ERROR_MAX .. " errors")
end
return n < ERROR_MAX
end

local function isHealthy(subsystem)
return (ERROR_COUNT[subsystem] or 0) < ERROR_MAX
end

local function resetErrors()
table.clear(ERROR_COUNT)
end

-- ============================================================
-- Dirty flags
-- ============================================================
local dirty = {
terrain = true,
beds = true,
islands = true,
gens = true,
}

local lastWorld = nil

local function dirtyBeds()
dirty.beds = true
dirty.islands = true
end

local function dirtyGens()
dirty.gens = true
end

local function dirtyAll()
dirty.terrain = true
dirty.beds = true
dirty.islands = true
dirty.gens = true
end

-- ============================================================
-- State
-- ============================================================
local terrainGrid = {}
local terrMinY, terrMaxY = 0, 1
local terrainLayer = nil

local ST = {
on = false,
rotate = true,
zoom = 1,
locked = false,
allies = true,
enemies = true,
players = true,
res = true,
beds = true,
terrain = true,
counts = true,
kitesp = true,
lastGen = 0,
bwAvail = false,
}

local conns = {}
local align = nil

local screenGui
local root, canvas, contentRoot
ST.resizeHandles = {}
local baseLayer, bedLayer, genLayer, dropLayer, hudLayer, kitespLayer

local dropSlots = {}
local dropSlotsActive = 0
local genSlots = {}
local genSlotsActive = 0
local bedSlots = {}
local bedSlotsActive = 0
local kitespSlots = {}
local kitespSlotsActive = 0

local kitespItems = {}
local pendingKitespRetry = {}
local playerMarks = {}
local playerCache = {}

local genAdornees = {}
local genAdorneeHooks = {}

local loopConn = nil
local hookConn = nil
local dropsDirty = false
local dropHooks = {}
local dropWatchers = {}
local kitespHooks = {}
local genHooks = {}
local terrainHooks = {}

local terrainPool = {}
local terrainPoolUsed = 0
local terrainBatch = {
active = false,
cells = nil,
i = 0,
total = 0,
batchSize = TERRAIN_BATCH_INIT,
}

local DRAG = { active = false, start = Vector2.new(), pos = Vector2.new() }
local RESIZE = nil

local lastMyTeam = "init"
local frameCount = 0

-- ============================================================
-- bedwars cache
-- ============================================================
local iconCache = {}
local kitImageCache = {}
local kitMissAt = {}
local cachedBW = nil

local function getBedwars()
local current = getgenv().bedwars
if current == nil then
if cachedBW ~= nil then
cachedBW = nil
table.clear(kitMissAt)
table.clear(iconCache)
table.clear(kitImageCache)
end
return nil
end
if cachedBW == current then return cachedBW end
cachedBW = current
table.clear(kitMissAt)
table.clear(iconCache)
table.clear(kitImageCache)
return cachedBW
end

-- v9.4 N7: cache miss ("") too — avoids repeated pcall
local function getKitIcon(itemType)
local cached = iconCache[itemType]
if cached ~= nil then return cached end
local bw = getBedwars()
if not bw or type(bw.getIcon) ~= "function" then return "" end
local ok, url = pcall(bw.getIcon, { itemType = itemType }, true)
if ok and type(url) == "string" and url ~= "" then
iconCache[itemType] = url
return url
end
iconCache[itemType] = ""
return ""
end

local function getKitRenderImage(kitId)
if not kitId or kitId == "" or kitId == "none" then return "" end
local missAt = kitMissAt[kitId]
if missAt and (tick() - missAt) < KIT_MISS_TTL then return "" end
if kitImageCache[kitId] ~= nil then return kitImageCache[kitId] end
local bw = getBedwars()
if not bw then return "" end
local km = bw.BedwarsKitMeta
if type(km) ~= "table" then return "" end
local meta = km[kitId]
if type(meta) == "table" and type(meta.renderImage) == "string" and meta.renderImage ~= "" then
kitImageCache[kitId] = meta.renderImage
kitMissAt[kitId] = nil
return meta.renderImage
end
kitMissAt[kitId] = tick()
return ""
end

local function resolveResourceIcon(kind)
if not kind or not VALID_RESOURCES[kind] then return "" end
return getKitIcon(kind)
end

-- ============================================================
-- Team colors
-- ============================================================
local function refreshTeamColors()
local ok, teams = pcall(function() return Teams:GetTeams() end)
if not ok or not teams or #teams == 0 then return end
for _, team in ipairs(teams) do
if team.Name ~= "Spectators" then
local color = nil
pcall(function() color = team.TeamColor.Color end)
if color then TEAM_RGB[team.Name] = color end
end
end
dirtyBeds()
end

local function teamColorByName(n)
if type(n) == "string" and TEAM_RGB[n] then return TEAM_RGB[n] end
return nil
end

local function colorToTeamName(color)
if not color then return nil end
local best, bestD = nil, math.huge
for nm, tc in pairs(TEAM_RGB) do
local dr = tc.R - color.R
local dg = tc.G - color.G
local db = tc.B - color.B
local d = dr * dr + dg * dg + db * db
if d < bestD then bestD, best = d, nm end
end
if best and bestD < 0.05 then return best end
return nil
end

-- ============================================================
-- Utilities
-- ============================================================
local function addConn(c)
if c then conns[#conns + 1] = c end
end

local function eachConn()
for i = 1, #conns do
pcall(function() conns[i]:Disconnect() end)
end
table.clear(conns)
end

local function mkFrame(parent, name, color, z)
local f = Instance.new("Frame")
f.Name = name
f.BorderSizePixel = 0
f.BackgroundColor3 = color or C_MAIN
f.ZIndex = z or 1
f.Parent = parent
return f
end

local function mkCorner(parent, r)
local c = Instance.new("UICorner")
c.CornerRadius = UDim.new(0, r or 6)
c.Parent = parent
return c
end

local function mkStroke(parent, color, thick, trans)
local s = Instance.new("UIStroke")
s.Color = color or C_STROKE
s.Thickness = thick or 1
s.Transparency = trans or 0
s.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
s.Parent = parent
return s
end

local function deepen(c)
local h, s, v = Color3.toHSV(c)
return Color3.fromHSV(h, math.min(1, s * 1.12), v * 0.70)
end

local uprightWrappers = {}

local function registerUpright(el)
uprightWrappers[#uprightWrappers + 1] = el
if align then
el.Rotation = -math.deg(align.rot or 0)
end
return el
end

local function updateAllUpright()
if not align then return end
local target = -math.deg(align.rot or 0)
for i = #uprightWrappers, 1, -1 do
local el = uprightWrappers[i]
if el and el.Parent then
if el.Rotation ~= target then
el.Rotation = target
end
else
table.remove(uprightWrappers, i)
end
end
end

-- ============================================================
-- Coordinates
-- ============================================================
local function toMap(x, z)
local a = align
if not a then return 0.5, 0.5 end
local rx, rz = x - a.cx, z - a.cz
local u = rx * a.ct - rz * a.st
local v = rx * a.st + rz * a.ct
local invSpan = a.invSpan
return 0.5 + u * invSpan, 0.5 + v * invSpan
end

local function dirToMap(dx, dz)
local a = align
if not a then return dx, dz end
return dx * a.ct - dz * a.st, dx * a.st + dz * a.ct
end

-- ============================================================
-- Alignment
-- ============================================================
local function bedPosition(b)
if not b then return nil end
if b:IsA("BasePart") then
local ok, pos = pcall(function() return b.Position end)
return ok and pos or nil
end
if b:IsA("Model") then
local ok, pos = pcall(function()
local pp = b.PrimaryPart
return pp and pp.Position or nil
end)
if ok and pos then return pos end
end
local ok, p = pcall(function()
local found = b:FindFirstChildWhichIsA("BasePart", true)
return found and found.Position or nil
end)
return ok and p or nil
end

local function bedTeamAttribute(b)
if not b then return nil end
local ok, team = pcall(function() return b:GetAttribute("Team") end)
if ok and type(team) == "string" and #team > 0 then return team end
return nil
end

local function bedColorOf(b)
if not b then return nil end
local ok, col = pcall(function()
local bedPart = b:FindFirstChild("Bed")
if bedPart and bedPart:IsA("BasePart") then return bedPart.Color end
if b:IsA("BasePart") then return b.Color end
return nil
end)
return ok and col or nil
end

local function saveAlign()
local a = align
if not a then return end
pcall(function()
getgenv().__MM_ALIGN = {
job = game.JobId, theta = a.theta,
cx = a.cx, cz = a.cz, span = a.span,
}
end)
end

local function loadAlign()
local ok, v = pcall(function() return getgenv().__MM_ALIGN end)
if not ok or type(v) ~= "table" then return false end
if v.job ~= game.JobId then return false end
if type(v.theta) ~= "number" or type(v.cx) ~= "number" or type(v.cz) ~= "number" then
return false
end
if type(v.span) ~= "number" or v.span <= 0 then return false end
local th = v.theta
align = {
theta = th, ct = math.cos(th), st = math.sin(th),
cx = v.cx, cz = v.cz, span = v.span, invSpan = 1 / (2 * v.span), rot = 0,
}
return true
end

local function computeAlign()
local ok, beds = pcall(function() return CollectionService:GetTagged("bed") end)
if not ok or not beds or #beds == 0 then return false end

local cx, cz, n = 0, 0, 0
local pts = {}
for _, b in ipairs(beds) do
local p = bedPosition(b)
if p then
pts[#pts + 1] = p
cx = cx + p.X
cz = cz + p.Z
n = n + 1
end
end
if n == 0 then return false end
cx, cz = cx / n, cz / n

local myTeam = LP.Team and LP.Team.Name or nil
local myBed = nil
if myTeam ~= nil then
for _, b in ipairs(beds) do
local team = bedTeamAttribute(b)
if team == nil then
local color = bedColorOf(b)
if color then team = colorToTeamName(color) end
end
if team == myTeam then
local p = bedPosition(b)
if p then myBed = p break end
end
end
end

local theta = 0
if myBed then
theta = math.atan2(myBed.X - cx, myBed.Z - cz)
end

local maxR2 = 0
for i = 1, #pts do
local p = pts[i]
local dx, dz = p.X - cx, p.Z - cz
local r2 = dx * dx + dz * dz
if r2 > maxR2 then maxR2 = r2 end
end
local maxR = math.sqrt(maxR2)

local span = maxR + PAD_STUDS
if span < 60 then span = 60 end

align = {
theta = theta, ct = math.cos(theta), st = math.sin(theta),
cx = cx, cz = cz, span = span, invSpan = 1 / (2 * span), rot = 0,
}
saveAlign()
return true
end

-- ============================================================
-- contentRoot transform
-- ============================================================
local function applyTransform()
if not align or not contentRoot then return end
local deg = math.deg(align.rot or 0)
if contentRoot.Rotation ~= deg then
contentRoot.Rotation = deg
updateAllUpright()
end
end

local function updateContentSize()
if not root or not contentRoot then return end
local w = root.AbsoluteSize.X
local h = math.max(40, root.AbsoluteSize.Y - 88)
local side = math.min(w, h) * MAP_FILL * ST.zoom
if side < 40 then side = 40 end
contentRoot.Size = UDim2.fromOffset(side, side)
end

function ST.setZoom(value)
local n = tonumber(value)
if not n or n ~= n then n = 1 end
ST.zoom = math.clamp(n, 0.5, 3)
updateContentSize()
if ST.zoomLabel then ST.zoomLabel.Text = string.format("%.2gx", ST.zoom) end
end

function ST.setLocked(value)
ST.locked = value == true
if ST.locked then
DRAG.active = false
if RESIZE then RESIZE.active = false end
end
if ST.lockLabel then
ST.lockLabel.Text = ST.locked and "LOCKED" or "DRAG TO MOVE"
end
for _, handle in ipairs(ST.resizeHandles) do
handle.Visible = not ST.locked
end
end

local function updateViewRotation(dt)
local a = align
if not a then return end
if not ST.rotate and a.rot == 0 then return end

local target = 0
if ST.rotate then
local cam = workspace.CurrentCamera
if cam then
local l = cam.CFrame.LookVector
local lx, lz = l.X, l.Z
if (lx * lx + lz * lz) > 1e-6 then
target = -math.pi * 0.5 - math.atan2(lz, lx) - a.theta
end
end
end

local cur = a.rot or target
local diff = ((target - cur + math.pi) % (math.pi * 2)) - math.pi

if math.abs(diff) > SNAP_BIG_ANG then
a.rot = target
pcall(applyTransform)
return
end

local nxt
if math.abs(diff) < SNAP_ANG then
nxt = target
else
nxt = cur + diff * (1 - math.exp(-TURN_RATE * dt))
end

if math.abs(nxt - cur) < ROT_EPSILON then return end
a.rot = nxt
pcall(applyTransform)
end

-- ============================================================
-- Terrain
-- ============================================================
local function currentWorld()
local map = workspace:FindFirstChild("Map")
if not map then return nil end
local worlds = map:FindFirstChild("Worlds")
if not worlds then return nil end
local fallback = nil
for _, w in ipairs(worlds:GetChildren()) do
if w:FindFirstChild("Blocks") then return w end
fallback = fallback or w
end
return fallback
end

local function rasterizeTerrain()
table.clear(terrainGrid)
terrMinY, terrMaxY = math.huge, -math.huge

local a = align
if not a then return end
local world = currentWorld()
if not world then return end
local blocks = world:FindFirstChild("Blocks")
if not blocks then return end

local inv = a.invSpan
local ct, st = a.ct, a.st
local act, ast = math.abs(ct), math.abs(st)

for _, p in ipairs(blocks:GetChildren()) do
if p:IsA("BasePart") then
local pos, sz = p.Position, p.Size
local rx, rz = pos.X - a.cx, pos.Z - a.cz
local u = (rx * ct - rz * st) * inv + 0.5
local v = (rx * st + rz * ct) * inv + 0.5
local hu = (math.abs(sz.X) * act + math.abs(sz.Z) * ast) * inv
local hv = (math.abs(sz.X) * ast + math.abs(sz.Z) * act) * inv

local gx0 = math.floor((u - hu) * GRID_N)
local gx1 = math.floor((u + hu) * GRID_N) - 1
local gz0 = math.floor((v - hv) * GRID_N)
local gz1 = math.floor((v + hv) * GRID_N) - 1
if gx0 < 0 then gx0 = 0 end
if gz0 < 0 then gz0 = 0 end
if gx1 > GRID_N - 1 then gx1 = GRID_N - 1 end
if gz1 > GRID_N - 1 then gz1 = GRID_N - 1 end
if gx0 <= gx1 and gz0 <= gz1 then
local y = pos.Y + sz.Y * 0.5
for gx = gx0, gx1 do
local base = gx * GRID_N
for gz = gz0, gz1 do
local idx = base + gz
local cur = terrainGrid[idx]
if not cur or y > cur then terrainGrid[idx] = y end
end
end
if pos.Y < terrMinY then terrMinY = pos.Y end
if pos.Y > terrMaxY then terrMaxY = pos.Y end
end
end
end
if terrMinY > terrMaxY then terrMinY, terrMaxY = 0, 1 end
end

local function startTerrainBatch()
for i = 1, #terrainPool do
local f = terrainPool[i]
if f and f.Parent then f.Parent = nil end
end
terrainPoolUsed = 0
local cells = {}
for idx in pairs(terrainGrid) do
cells[#cells + 1] = idx
end
terrainBatch.cells = cells
terrainBatch.i = 0
terrainBatch.total = #cells
terrainBatch.active = true
terrainBatch.batchSize = TERRAIN_BATCH_INIT
STATS.terrainPool = #terrainPool
end

local function stepTerrainBatch()
if not terrainBatch.active then return end
local cells = terrainBatch.cells
if not cells then
terrainBatch.active = false
return
end

local batch = terrainBatch.batchSize
if frameMsEMA > FRAME_MS_DEGRADE then
batch = TERRAIN_BATCH_MIN
elseif frameMsEMA > FRAME_MS_HIGH then
batch = math.max(TERRAIN_BATCH_MIN, math.floor(batch * 0.7))
elseif frameMsEMA < FRAME_MS_LOW then
batch = math.min(TERRAIN_BATCH_MAX, math.floor(batch * 1.15 + 1))
end
terrainBatch.batchSize = batch

local range = math.max(1, terrMaxY - terrMinY)
local invRange = 1 / range
local layer = terrainLayer
local count = 0
local i = terrainBatch.i
local total = terrainBatch.total
local poolUsed = terrainPoolUsed
local gridN = GRID_N
local cellSize = 1 / gridN
local cellSizePlus = cellSize + 0.0005

while i < total and count < batch do
i = i + 1
local idx = cells[i]
local y = terrainGrid[idx]
if y then
local gx = idx // gridN
local gz = idx % gridN
local h = (y - terrMinY) * invRange
local col = C_TERR_A
if h > 0.66 then col = C_TERR_C
elseif h > 0.33 then col = C_TERR_B end
poolUsed = poolUsed + 1
local f = terrainPool[poolUsed]
if not f then
f = Instance.new("Frame")
f.BorderSizePixel = 0
f.ZIndex = 1
terrainPool[poolUsed] = f
end
f.BackgroundColor3 = col
f.Position = UDim2.fromScale(gx * cellSize, gz * cellSize)
f.Size = UDim2.fromScale(cellSizePlus, cellSizePlus)
if layer and f.Parent ~= layer then f.Parent = layer end
count = count + 1
if count >= batch then break end
end
end

terrainBatch.i = i
terrainPoolUsed = poolUsed

if i >= total then
terrainBatch.active = false
for j = poolUsed + 1, #terrainPool do
local f = terrainPool[j]
if f and f.Parent then f.Parent = nil end
end
STATS.terrainPool = #terrainPool
end
end

local function clearTerrainPool()
table.clear(terrainPool)
terrainPoolUsed = 0
terrainBatch.active = false
terrainBatch.cells = nil
terrainBatch.i = 0
terrainBatch.total = 0
end

local function setupTerrainHooks()
for i = 1, #terrainHooks do
pcall(function() terrainHooks[i]:Disconnect() end)
end
table.clear(terrainHooks)
local world = currentWorld()
if not world then return end
local blocks = world:FindFirstChild("Blocks")
if not blocks then return end
local function onBlockChange()
dirty.terrain = true
lastWorld = nil
end
terrainHooks[#terrainHooks + 1] = blocks.ChildAdded:Connect(onBlockChange)
terrainHooks[#terrainHooks + 1] = blocks.ChildRemoved:Connect(onBlockChange)
end

local function stopTerrainHooks()
for i = 1, #terrainHooks do
pcall(function() terrainHooks[i]:Disconnect() end)
end
table.clear(terrainHooks)
end

-- ============================================================
-- Island rings
-- ============================================================
local function buildIslandFrames()
if not baseLayer then return end
baseLayer:ClearAllChildren()
if bedSlotsActive == 0 then return end

local a = align
if not a then return end
local diameterRatio = (ISLAND_R * 2) * a.invSpan

for i = 1, bedSlotsActive do
local rec = bedSlots[i]
local bed = rec.bed
if bed then
local u, v = toMap(bed.x, bed.z)
local ring = Instance.new("Frame")
ring.AnchorPoint = Vector2.new(0.5, 0.5)
ring.Position = UDim2.fromScale(u, v)
ring.Size = UDim2.fromScale(diameterRatio, diameterRatio)
ring.BackgroundTransparency = 1
ring.BorderSizePixel = 0
ring.ZIndex = 2
ring.Parent = baseLayer
local rc = Instance.new("UICorner")
rc.CornerRadius = UDim.new(1, 0)
rc.Parent = ring
local rs = Instance.new("UIStroke")
rs.Color = bed.color
rs.Thickness = 1.5
rs.Transparency = 0.55
rs.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
rs.Parent = ring
end
end
end

-- ============================================================
-- Bed pool
-- ============================================================
local function createBedSlot()
local holder = Instance.new("Frame")
holder.Name = "bed"
holder.AnchorPoint = Vector2.new(0.5, 0.5)
holder.Size = UDim2.fromOffset(BED_W, BED_H)
holder.BackgroundColor3 = Color3.fromRGB(150, 150, 150)
holder.BorderSizePixel = 0
holder.ZIndex = 3
mkCorner(holder, 3)

local stroke = mkStroke(holder, Color3.fromRGB(80, 80, 80), 1.2, 0.2)

local head = mkFrame(holder, "head", Color3.fromRGB(100, 100, 100), 3)
head.Size = UDim2.fromScale(1, 0.20)
head.Position = UDim2.fromScale(0, 0)

local pillow = mkFrame(holder, "pillow", Color3.fromRGB(250, 250, 252), 3)
pillow.Size = UDim2.fromScale(0.74, 0.22)
pillow.Position = UDim2.fromScale(0.13, 0.24)
mkCorner(pillow, 2)

local blanket = mkFrame(holder, "blanket", Color3.fromRGB(100, 100, 100), 3)
blanket.Size = UDim2.fromScale(1, 0.50)
blanket.Position = UDim2.fromScale(0, 0.50)
blanket.BackgroundTransparency = 0.18

local fold = mkFrame(holder, "fold", Color3.fromRGB(255, 255, 255), 4)
fold.Size = UDim2.new(1, 0, 0, 1)
fold.Position = UDim2.fromScale(0, 0.50)
fold.BackgroundTransparency = 0.4

local houseWrap = Instance.new("Frame")
houseWrap.Name = "houseWrap"
houseWrap.AnchorPoint = Vector2.new(0.5, 0.5)
houseWrap.Position = UDim2.fromScale(0.5, 0.5)
houseWrap.Size = UDim2.fromOffset(0, 0)
houseWrap.BackgroundTransparency = 1
houseWrap.BorderSizePixel = 0
houseWrap.ZIndex = 8
houseWrap.Parent = holder
houseWrap.Visible = false
registerUpright(houseWrap)

local house = Instance.new("Frame")
house.Name = "house"
house.AnchorPoint = Vector2.new(0.5, 1)
house.Position = UDim2.fromOffset(0, -(BED_H * 0.5 + 4))
house.Size = UDim2.fromOffset(10, 11)
house.BackgroundTransparency = 1
house.BorderSizePixel = 0
house.ZIndex = 9
house.Parent = houseWrap

local roofHolder = Instance.new("Frame")
roofHolder.Name = "roofHolder"
roofHolder.Size = UDim2.fromOffset(10, 5)
roofHolder.Position = UDim2.fromOffset(0, 0)
roofHolder.BackgroundTransparency = 1
roofHolder.ClipsDescendants = true
roofHolder.BorderSizePixel = 0
roofHolder.ZIndex = 9
roofHolder.Parent = house

local roof = Instance.new("Frame")
roof.Name = "roof"
roof.Size = UDim2.fromOffset(8, 8)
roof.AnchorPoint = Vector2.new(0.5, 0.5)
roof.Position = UDim2.fromOffset(5, 5)
roof.Rotation = 45
roof.BackgroundColor3 = Color3.fromRGB(255, 255, 255)
roof.BorderSizePixel = 0
roof.ZIndex = 9
roof.Parent = roofHolder

local body = Instance.new("Frame")
body.Name = "body"
body.Size = UDim2.fromOffset(8, 6)
body.Position = UDim2.fromOffset(1, 5)
body.BackgroundColor3 = Color3.fromRGB(255, 255, 255)
body.BorderSizePixel = 0
body.ZIndex = 10
body.Parent = house

return {
holder = holder,
stroke = stroke,
head = head,
blanket = blanket,
houseWrap = houseWrap,
roof = roof,
body = body,
bed = nil,
}
end

local function updateBedSlot(rec, bed, myTeam)
local col = bed.color
local isHome = (bed.team ~= nil) and (bed.team == myTeam)

rec.holder.BackgroundColor3 = col
rec.head.BackgroundColor3 = deepen(col)
rec.blanket.BackgroundColor3 = deepen(col)

if isHome then
rec.stroke.Color = C_ACCENT
rec.stroke.Thickness = 2.4
rec.stroke.Transparency = 0.05
rec.houseWrap.Visible = true
rec.roof.BackgroundColor3 = col
rec.body.BackgroundColor3 = col
else
rec.stroke.Color = deepen(col)
rec.stroke.Thickness = 1.2
rec.stroke.Transparency = 0.2
rec.houseWrap.Visible = false
end

local u, v = toMap(bed.x, bed.z)
rec.holder.Position = UDim2.fromScale(u, v)
rec.bed = bed
rec.holder.Visible = true
end

local function scanBedsNow()
local ok, beds = pcall(function() return CollectionService:GetTagged("bed") end)
if not ok or not beds then return {} end

local out = {}
for _, b in ipairs(beds) do
local pos = bedPosition(b)
if pos then
local color = bedColorOf(b) or Color3.fromRGB(150, 150, 150)
local team = bedTeamAttribute(b)
if team == nil then
team = colorToTeamName(color)
end
out[#out + 1] = {
x = pos.X, y = pos.Y, z = pos.Z,
team = team,
color = color,
part = b,
}
end
end
return out
end

local function rebuildBedMarks()
if not bedLayer then return end

local list = scanBedsNow()
local myTeam = LP.Team and LP.Team.Name or nil

local need = #list
if need > POOL_BED_MAX then need = POOL_BED_MAX end
while #bedSlots < need do
local rec = createBedSlot()
rec.holder.Parent = bedLayer
bedSlots[#bedSlots + 1] = rec
end
STATS.bedPool = #bedSlots

bedSlotsActive = 0
for i = 1, math.min(#list, POOL_BED_MAX) do
bedSlotsActive = bedSlotsActive + 1
updateBedSlot(bedSlots[bedSlotsActive], list[i], myTeam)
end
for i = bedSlotsActive + 1, #bedSlots do
local rec = bedSlots[i]
if rec.holder.Visible then rec.holder.Visible = false end
rec.bed = nil
end
end

-- ============================================================
-- Gen pool
-- ============================================================
local function createGenSlot()
local holder = Instance.new("Frame")
holder.Name = "gen"
holder.AnchorPoint = Vector2.new(0.5, 0.5)
holder.Size = UDim2.fromOffset(GEN_SIDE, GEN_SIDE)
holder.BackgroundTransparency = 1
holder.BorderSizePixel = 0
holder.ZIndex = 4
holder.Visible = false

local iconImg = Instance.new("ImageLabel")
iconImg.Name = "icon"
iconImg.AnchorPoint = Vector2.new(0.5, 0.5)
iconImg.Position = UDim2.fromScale(0.5, 0.5)
iconImg.Size = UDim2.fromScale(1, 1)
iconImg.BackgroundTransparency = 1
iconImg.BorderSizePixel = 0
iconImg.ScaleType = Enum.ScaleType.Fit
iconImg.Image = ""
iconImg.ZIndex = 5
iconImg.Visible = false
iconImg.Parent = holder

local sq = Instance.new("Frame")
sq.AnchorPoint = Vector2.new(0.5, 0.5)
sq.Position = UDim2.fromScale(0.5, 0.5)
sq.Size = UDim2.fromScale(0.7, 0.7)
sq.BackgroundTransparency = 0.1
sq.BorderSizePixel = 0
sq.ZIndex = 5
sq.Visible = false
sq.Parent = holder
mkCorner(sq, 3)

local tmWrap = Instance.new("Frame")
tmWrap.Name = "tmWrap"
tmWrap.AnchorPoint = Vector2.new(0.5, 0.5)
tmWrap.Position = UDim2.fromScale(0.5, 0.5)
tmWrap.Size = UDim2.fromOffset(0, 0)
tmWrap.BackgroundTransparency = 1
tmWrap.BorderSizePixel = 0
tmWrap.ZIndex = 14
tmWrap.Parent = holder
registerUpright(tmWrap)

local tm = Instance.new("TextLabel")
tm.Name = "tmr"
tm.AnchorPoint = Vector2.new(0.5, 0)
tm.Position = UDim2.fromOffset(0, GEN_SIDE * 0.5 + 3)
tm.Size = UDim2.fromOffset(56, 14)
tm.BackgroundTransparency = 1
tm.BorderSizePixel = 0
tm.Font = Enum.Font.GothamBold
tm.TextSize = 12
tm.TextColor3 = COL_CD
tm.TextStrokeColor3 = Color3.fromRGB(0, 0, 0)
tm.TextStrokeTransparency = 0
tm.Text = ""
tm.Visible = false
tm.ZIndex = 15
tm.Parent = tmWrap

return {
holder = holder,
iconImg = iconImg,
sq = sq,
tm = tm,
gen = nil,
lastTxt = nil,
level = 0,
}
end

local function seedGenAdornees()
table.clear(genAdornees)
for _, v in ipairs(workspace:GetDescendants()) do
if v.Name == "GeneratorAdornee" then
genAdornees[#genAdornees + 1] = v
end
end
end

local function bindGenAdorneeHooks()
if #genAdorneeHooks > 0 then return end
genAdorneeHooks[1] = workspace.DescendantAdded:Connect(function(inst)
if inst.Name == "GeneratorAdornee" then
genAdornees[#genAdornees + 1] = inst
dirtyGens()
end
end)
genAdorneeHooks[2] = workspace.DescendantRemoved:Connect(function(inst)
if inst.Name == "GeneratorAdornee" then
local i = table.find(genAdornees, inst)
if i then table.remove(genAdornees, i) end
dirtyGens()
end
end)
end

local function unbindGenAdorneeHooks()
for i = 1, #genAdorneeHooks do
pcall(function() genAdorneeHooks[i]:Disconnect() end)
end
table.clear(genAdorneeHooks)
end

-- v9.4 N10: name change detection (rename removes without DescendantRemoved)
local function collectGenerators()
local seen = {}
local out = {}
local ok, list = pcall(function() return CollectionService:GetTagged("Generator") end)
if ok and list then
for _, v in ipairs(list) do
if not seen[v] then
seen[v] = true
local p = v:IsA("BasePart") and v or v:FindFirstChildWhichIsA("BasePart", true)
if p then out[#out + 1] = { part = p, node = v } end
end
end
end
for i = #genAdornees, 1, -1 do
local v = genAdornees[i]
if not v.Parent or v.Name ~= "GeneratorAdornee" then
table.remove(genAdornees, i)
elseif not seen[v] then
seen[v] = true
local p = v:IsA("BasePart") and v or v:FindFirstChildWhichIsA("BasePart", true)
if p then out[#out + 1] = { part = p, node = v } end
end
end
return out
end

local function parseGenId(gen)
local id = gen.node and gen.node:GetAttribute("Id")
if not id and gen.part then id = gen.part:GetAttribute("Id") end
if type(id) ~= "string" or #id == 0 then return nil, nil end
if id:match("^diamond_") then return "diamond", nil end
if id:match("^emerald_") then return "emerald", nil end
local owner = id:match("^(.-)_generator$`")
if owner then return "iron", owner end
return nil, nil
end

local function digitsToSeconds(s)
if type(s) ~= "string" then return nil end
local bracket = s:match("%[([%d%.]+)%]")
if bracket then
local v = tonumber(bracket)
if v then return v end
end
local mm, ss = s:match("^(%d+):(%d+)")
if mm then return tonumber(mm) * 60 + tonumber(ss) end
local trimmed = s:match("^%s*(%d+%.?%d*)%s*`$")
if trimmed then return tonumber(trimmed) end
return nil
end

local function getGenCountdown(gen)
local node = gen.node
if not node or not node.Parent then return nil end

local app = node:FindFirstChild("RoactTree")
app = app and app:FindFirstChild("TeamOreGeneratorApp")
local label = app and (app:FindFirstChild("Countdown", true)
or app:FindFirstChild("Timer", true))
if label then
gen.tl = label
if type(label.Text) == "string" then
local v = digitsToSeconds(label.Text)
if v then return math.ceil(v) end
end
end

local cached = gen.tl
if cached and cached.Parent then
local v = digitsToSeconds(cached.Text)
if v then return math.ceil(v) end
end
gen.tl = nil

local now = tick()
if gen.tlSearchAt and (now - gen.tlSearchAt) < SCAN_COOLDOWN then
return nil
end
gen.tlSearchAt = now

local ok, desc = pcall(function() return node:GetDescendants() end)
if ok then
local best, bestScore, bestLabel = nil, -1, nil
for _, d in ipairs(desc) do
local cls = d.ClassName
if cls == "TextLabel" or cls == "TextButton" or cls == "TextBox" then
local v = digitsToSeconds(d.Text)
if v then
local nm = string.lower(d.Name)
local sc = 1
if nm:find("time") or nm:find("count") or nm:find("timer") then
sc = 3
end
if sc > bestScore then
bestScore, best, bestLabel = sc, v, d
end
end
end
end
if best then
gen.tl = bestLabel
return math.ceil(best)
end
end
return nil
end

local function updateGenSlot(rec, gen)
local col = COL_UNK
if gen.kind == "diamond" then col = COL_DIA
elseif gen.kind == "emerald" then col = COL_EME end

local iconUrl = resolveResourceIcon(gen.kind)
if iconUrl ~= "" then
if rec.iconImg.Image ~= iconUrl then rec.iconImg.Image = iconUrl end
if not rec.iconImg.Visible then rec.iconImg.Visible = true end
if rec.sq.Visible then rec.sq.Visible = false end
else
if rec.iconImg.Visible then rec.iconImg.Visible = false end
if rec.sq.BackgroundColor3 ~= col then rec.sq.BackgroundColor3 = col end
if not rec.sq.Visible then rec.sq.Visible = true end
end

local u, v = toMap(gen.pos.X, gen.pos.Z)
rec.holder.Position = UDim2.fromScale(u, v)
if not rec.holder.Visible then rec.holder.Visible = true end
rec.gen = gen
end

local function rebuildGenMarks()
if not genLayer then return end

local raw = collectGenerators()
if #raw == 0 then
for i = 1, genSlotsActive do
genSlots[i].holder.Visible = false
genSlots[i].gen = nil
end
genSlotsActive = 0
return
end

for _, g in ipairs(raw) do
local kind, owner = parseGenId(g)
g.pos = g.part.Position
g.kind = kind
g.owner = owner
local level = g.node and g.node:GetAttribute("GeneratorLevel")
if not level and g.part then level = g.part:GetAttribute("GeneratorLevel") end
if type(level) ~= "number" then level = 0 end
g.level = level
end

local displayable = {}
for _, g in ipairs(raw) do
if g.kind == "diamond" or g.kind == "emerald" then
displayable[#displayable + 1] = g
end
end

local need = #displayable
if need > POOL_GEN_MAX then need = POOL_GEN_MAX end
while #genSlots < need do
local rec = createGenSlot()
rec.holder.Parent = genLayer
genSlots[#genSlots + 1] = rec
end
STATS.genPool = #genSlots

genSlotsActive = 0
for i = 1, math.min(#displayable, POOL_GEN_MAX) do
genSlotsActive = genSlotsActive + 1
local rec = genSlots[genSlotsActive]
rec.level = displayable[i].level
rec.lastTxt = nil
updateGenSlot(rec, displayable[i])
end
for i = genSlotsActive + 1, #genSlots do
local rec = genSlots[i]
if rec.holder.Visible then rec.holder.Visible = false end
rec.gen = nil
end
end

local function updateGenLabels()
for i = 1, genSlotsActive do
local rec = genSlots[i]
local txt = ""
if ST.res then
local level = rec.level or 0
if level > 0 then
txt = "T" .. tostring(level)
end
if ST.counts and rec.gen then
local cd = getGenCountdown(rec.gen)
if cd then
if txt ~= "" then txt = txt .. " " end
txt = txt .. tostring(cd) .. "s"
end
end
end
if txt ~= "" then
if rec.lastTxt ~= txt then
rec.lastTxt = txt
rec.tm.Text = txt
end
if not rec.tm.Visible then rec.tm.Visible = true end
else
if rec.lastTxt ~= nil then rec.lastTxt = nil end
if rec.tm.Visible then rec.tm.Visible = false end
end
end
end

-- ============================================================
-- Drops
-- ============================================================
local function createDropSlot()
local holder = Instance.new("Frame")
holder.Name = "drop"
holder.AnchorPoint = Vector2.new(0.5, 0.5)
holder.Size = UDim2.fromOffset(DROP_ICON_SIZE, DROP_ICON_SIZE)
holder.BackgroundTransparency = 1
holder.BorderSizePixel = 0
holder.ZIndex = 5
holder.Visible = false

local iconImg = Instance.new("ImageLabel")
iconImg.Name = "icon"
iconImg.AnchorPoint = Vector2.new(0.5, 0.5)
iconImg.Position = UDim2.fromScale(0.5, 0.5)
iconImg.Size = UDim2.fromScale(1, 1)
iconImg.BackgroundTransparency = 1
iconImg.BorderSizePixel = 0
iconImg.ScaleType = Enum.ScaleType.Fit
iconImg.Image = ""
iconImg.ZIndex = 6
iconImg.Visible = false
iconImg.Parent = holder

local sq = Instance.new("Frame")
sq.AnchorPoint = Vector2.new(0.5, 0.5)
sq.Position = UDim2.fromScale(0.5, 0.5)
sq.Size = UDim2.fromScale(0.75, 0.75)
sq.BackgroundTransparency = 0.1
sq.BorderSizePixel = 0
sq.ZIndex = 6
sq.Visible = false
sq.Parent = holder
mkCorner(sq, 2)

local lblWrap = Instance.new("Frame")
lblWrap.Name = "lblWrap"
lblWrap.AnchorPoint = Vector2.new(0.5, 0.5)
lblWrap.Position = UDim2.fromScale(0.5, 0.5)
lblWrap.Size = UDim2.fromOffset(0, 0)
lblWrap.BackgroundTransparency = 1
lblWrap.BorderSizePixel = 0
lblWrap.ZIndex = 14
lblWrap.Parent = holder
registerUpright(lblWrap)

local lbl = Instance.new("TextLabel")
lbl.Name = "cnt"
lbl.AnchorPoint = Vector2.new(0.5, 0)
lbl.Position = UDim2.fromOffset(0, DROP_ICON_SIZE * 0.5 + 1)
lbl.Size = UDim2.fromOffset(32, 14)
lbl.BackgroundTransparency = 1
lbl.BorderSizePixel = 0
lbl.Font = Enum.Font.GothamBold
lbl.TextSize = 11
lbl.TextColor3 = COL_DIA
lbl.TextStrokeColor3 = Color3.fromRGB(0, 0, 0)
lbl.TextStrokeTransparency = 0
lbl.Text = ""
lbl.Visible = false
lbl.ZIndex = 15
lbl.Parent = lblWrap

return {
holder = holder,
iconImg = iconImg,
sq = sq,
lbl = lbl,
lastTxt = nil,
lastIconUrl = "",
lastKind = "",
}
end

local dropBucketData = {}
local dropBucketMap = {}

local function updateDrops()
if not dropLayer then return end

local t0 = os.clock()

local ok, drops = pcall(function() return CollectionService:GetTagged("ItemDrop") end)
if not ok or not drops then
for i = 1, dropSlotsActive do
dropSlots[i].holder.Visible = false
end
dropSlotsActive = 0
STATS.subsystem.drops = STATS.subsystem.drops + (os.clock() - t0) * 1000
return
end

table.clear(dropBucketData)
table.clear(dropBucketMap)
local bucketCount = 0

for _, obj in ipairs(drops) do
local p = obj
if not p:IsA("BasePart") then
p = obj:FindFirstChildWhichIsA("BasePart", true)
end
if p then
local nm = obj.Name
local kind = nil
if nm == "diamond" then kind = "diamond"
elseif nm == "emerald" then kind = "emerald" end
if kind then
local amt = obj:GetAttribute("Amount") or 1
if type(amt) ~= "number" then amt = 1 end
if amt > 0 then
local u, v = toMap(p.Position.X, p.Position.Z)
local cellU = math.floor(u * DROP_CELL)
local cellV = math.floor(v * DROP_CELL)
local kindBit = (kind == "diamond") and 0 or 1
local key = kindBit * 65536 + cellU * 256 + cellV

local found = dropBucketMap[key]
if not found then
bucketCount = bucketCount + 1
found = {
key = key, kind = kind,
u = 0, v = 0, n = 0, amt = 0,
}
dropBucketData[bucketCount] = found
dropBucketMap[key] = found
end
found.u = found.u + u
found.v = found.v + v
found.n = found.n + 1
found.amt = found.amt + amt
end
end
end
end

local need = bucketCount
if need > POOL_DROP_MAX then need = POOL_DROP_MAX end
while #dropSlots < need do
local rec = createDropSlot()
rec.holder.Parent = dropLayer
dropSlots[#dropSlots + 1] = rec
end
STATS.dropPool = #dropSlots

dropSlotsActive = math.min(bucketCount, POOL_DROP_MAX)

for i = 1, dropSlotsActive do
local b = dropBucketData[i]
local rec = dropSlots[i]
local col = (b.kind == "diamond") and COL_DIA or COL_EME
local iconUrl = resolveResourceIcon(b.kind)

if rec.lastIconUrl ~= iconUrl or rec.lastKind ~= b.kind then
rec.lastIconUrl = iconUrl
rec.lastKind = b.kind
if iconUrl ~= "" then
rec.iconImg.Image = iconUrl
rec.iconImg.Visible = true
rec.sq.Visible = false
else
rec.iconImg.Visible = false
rec.sq.BackgroundColor3 = col
rec.sq.Visible = true
end
end
if rec.lbl.TextColor3 ~= col then rec.lbl.TextColor3 = col end

local cu = b.u / b.n
local cv = b.v / b.n
rec.holder.Position = UDim2.fromScale(cu, cv)
if not rec.holder.Visible then rec.holder.Visible = true end

if b.amt >= 2 and ST.counts then
local txt = "x" .. tostring(b.amt)
if rec.lastTxt ~= txt then
rec.lastTxt = txt
rec.lbl.Text = txt
end
if not rec.lbl.Visible then rec.lbl.Visible = true end
else
if rec.lastTxt ~= nil then rec.lastTxt = nil end
if rec.lbl.Visible then rec.lbl.Visible = false end
end
end

for i = dropSlotsActive + 1, #dropSlots do
local rec = dropSlots[i]
if rec.holder.Visible then rec.holder.Visible = false end
end

STATS.subsystem.drops = STATS.subsystem.drops + (os.clock() - t0) * 1000
end

local function scheduleDropsUpdate()
if dropsDirty then return end
dropsDirty = true
task.defer(function()
dropsDirty = false
if ST.on and ST.res and dropLayer then
local ok, err = pcall(updateDrops)
if not ok then recordError("drops", err) end
end
end)
end

local function watchDropObject(obj)
if dropWatchers[obj] then return end
local ok, conn = pcall(function()
return obj:GetAttributeChangedSignal("Amount"):Connect(scheduleDropsUpdate)
end)
if ok and conn then dropWatchers[obj] = conn end
end

local function unwatchDropObject(obj)
if dropWatchers[obj] then
pcall(function() dropWatchers[obj]:Disconnect() end)
dropWatchers[obj] = nil
end
end

local function clearAllDropWatchers()
for _, c in pairs(dropWatchers) do
pcall(function() c:Disconnect() end)
end
table.clear(dropWatchers)
end

local function startDropsHooks()
if #dropHooks > 0 then return end

local ok1, s1 = pcall(function() return CollectionService:GetInstanceAddedSignal("ItemDrop") end)
if ok1 and s1 then
dropHooks[#dropHooks + 1] = s1:Connect(function(obj)
scheduleDropsUpdate()
watchDropObject(obj)
end)
end
local ok2, s2 = pcall(function() return CollectionService:GetInstanceRemovedSignal("ItemDrop") end)
if ok2 and s2 then
dropHooks[#dropHooks + 1] = s2:Connect(function(obj)
scheduleDropsUpdate()
unwatchDropObject(obj)
end)
end

local ok3, existing = pcall(function() return CollectionService:GetTagged("ItemDrop") end)
if ok3 and existing then
for _, obj in ipairs(existing) do
watchDropObject(obj)
end
end

scheduleDropsUpdate()
end

local function stopDropsHooks()
for i = 1, #dropHooks do
pcall(function() dropHooks[i]:Disconnect() end)
end
table.clear(dropHooks)
clearAllDropWatchers()
dropsDirty = false
end

-- ============================================================
-- Kitesp
-- ============================================================
local function createKitespSlot()
local holder = Instance.new("Frame")
holder.AnchorPoint = Vector2.new(0.5, 0.5)
holder.Size = UDim2.fromOffset(20, 20)
holder.BackgroundTransparency = 1
holder.BorderSizePixel = 0
holder.ZIndex = 6
holder.Visible = false
registerUpright(holder)

local iconImg = Instance.new("ImageLabel")
iconImg.Name = "icon"
iconImg.AnchorPoint = Vector2.new(0.5, 0.5)
iconImg.Position = UDim2.fromScale(0.5, 0.5)
iconImg.Size = UDim2.fromScale(1, 1)
iconImg.BackgroundTransparency = 1
iconImg.BorderSizePixel = 0
iconImg.Image = ""
iconImg.ZIndex = 7
iconImg.Visible = false
iconImg.Parent = holder

return {
holder = holder,
iconImg = iconImg,
part = nil,
obj = nil,
entry = nil,
retryCount = 0,
inRetryQueue = false,
}
end

-- v9.4 N4: remove from pendingKitespRetry array when removing item
local function kitespRemoveByKey(key)
local idx = kitespItems[key]
if not idx then return end

local rec = kitespSlots[idx]
if rec then
rec.holder.Visible = false
rec.part = nil
rec.obj = nil
rec.entry = nil
rec.retryCount = 0
if rec.inRetryQueue then
local i = table.find(pendingKitespRetry, rec)
if i then table.remove(pendingKitespRetry, i) end
end
rec.inRetryQueue = false
end

local last = kitespSlotsActive
if idx ~= last then
local lastRec = kitespSlots[last]
kitespSlots[idx] = lastRec
if lastRec and lastRec.entry and lastRec.obj then
local lastKey = lastRec.entry.tag .. "|" .. lastRec.obj:GetDebugId()
kitespItems[lastKey] = idx
end
kitespSlots[last] = rec
end
kitespSlotsActive = last - 1
kitespItems[key] = nil
end

local function acquireKitespSlot(entry, obj, part)
local idx = kitespSlotsActive + 1
if idx > POOL_KITESP_MAX then return nil end
kitespSlotsActive = idx
local rec = kitespSlots[idx]
if not rec then
rec = createKitespSlot()
rec.holder.Parent = kitespLayer
kitespSlots[idx] = rec
end

rec.obj = obj
rec.part = part
rec.entry = entry
rec.retryCount = 0
rec.iconImg.Image = ""
rec.iconImg.Visible = false

local iconUrl = getKitIcon(entry.icon)
if iconUrl ~= "" then
rec.iconImg.Image = iconUrl
rec.iconImg.Visible = true
rec.inRetryQueue = false
elseif not rec.inRetryQueue then
rec.inRetryQueue = true
pendingKitespRetry[#pendingKitespRetry + 1] = rec
end

rec.holder.Visible = true
return idx
end

local function addKitespItem(entry, obj)
if not ST.on or not kitespLayer then return end

local part = obj:IsA("BasePart") and obj
or obj.PrimaryPart
or obj:FindFirstChildWhichIsA("BasePart", true)
if not part then return end

local key = entry.tag .. "|" .. obj:GetDebugId()
if kitespItems[key] then return end

local idx = acquireKitespSlot(entry, obj, part)
if idx then
kitespItems[key] = idx
end
end

local function removeKitespItem(entry, obj)
kitespRemoveByKey(entry.tag .. "|" .. obj:GetDebugId())
end

local function retryKitespIcons()
if #pendingKitespRetry == 0 then return end
local newPending = {}
for i = 1, #pendingKitespRetry do
local rec = pendingKitespRetry[i]
if rec.holder and rec.holder.Parent and rec.entry then
local iconUrl = getKitIcon(rec.entry.icon)
if iconUrl ~= "" then
rec.iconImg.Image = iconUrl
rec.iconImg.Visible = true
rec.inRetryQueue = false
else
rec.retryCount = (rec.retryCount or 0) + 1
if rec.retryCount < KITESP_RETRY_MAX then
newPending[#newPending + 1] = rec
else
rec.inRetryQueue = false
end
end
else
rec.inRetryQueue = false
end
end
pendingKitespRetry = newPending
end

local function updateKitespPositions()
if not ST.kitesp or not kitespLayer then return end
if not align then return end
if kitespSlotsActive == 0 then return end

local toRemoveKeys = nil
for key, idx in pairs(kitespItems) do
local rec = kitespSlots[idx]
if not rec or not rec.holder.Visible then
toRemoveKeys = toRemoveKeys or {}
toRemoveKeys[#toRemoveKeys + 1] = key
else
if not rec.part or not rec.part.Parent then
local obj = rec.obj
if obj and obj.Parent then
rec.part = obj:IsA("BasePart") and obj
or obj.PrimaryPart
or obj:FindFirstChildWhichIsA("BasePart", true)
else
rec.part = nil
end
end
if rec.part and rec.part.Parent then
local u, v = toMap(rec.part.Position.X, rec.part.Position.Z)
rec.holder.Position = UDim2.fromScale(u, v)
else
toRemoveKeys = toRemoveKeys or {}
toRemoveKeys[#toRemoveKeys + 1] = key
end
end
end
if toRemoveKeys then
for i = 1, #toRemoveKeys do
kitespRemoveByKey(toRemoveKeys[i])
end
end
end

local function startKitespHooks()
for _, entry in ipairs(KITESP_TAGS) do
local ok, list = pcall(function() return CollectionService:GetTagged(entry.tag) end)
if ok and list then
for _, obj in ipairs(list) do
addKitespItem(entry, obj)
end
end
kitespHooks[#kitespHooks + 1] = CollectionService:GetInstanceAddedSignal(entry.tag):Connect(function(obj)
addKitespItem(entry, obj)
end)
kitespHooks[#kitespHooks + 1] = CollectionService:GetInstanceRemovedSignal(entry.tag):Connect(function(obj)
removeKitespItem(entry, obj)
end)
end
end

local function stopKitespHooks()
for i = 1, #kitespHooks do
pcall(function() kitespHooks[i]:Disconnect() end)
end
table.clear(kitespHooks)
end

-- ============================================================
-- Player marks
-- ============================================================
-- v9.4 N8: single GetAttributes call (was two)
local function getCharHP(char)
if not char then return 0, 100 end
local attrs = char:GetAttributes()
local base = attrs.Health or 100
local maxHp = attrs.MaxHealth or 100
if type(base) ~= "number" then base = 100 end
if type(maxHp) ~= "number" or maxHp <= 0 then maxHp = 100 end

local shield = 0
local total = attrs.TotalShield
if type(total) == "number" and total > 0 then
shield = total
else
for k, v in pairs(attrs) do
if type(k) == "string" and k:sub(1, 7) == "Shield_" and type(v) == "number" and v > 0 then
shield = shield + v
end
end
end
return base + shield, maxHp
end

local function getKitName(pl)
local k = pl:GetAttribute("PlayingAsKit")
if type(k) == "string" and k ~= "" and k ~= "none" then return k end
local ks = pl:GetAttribute("PlayingAsKits")
if type(ks) == "string" and ks ~= "" then
local first = ks:match("^([^,]+)")
if first and first ~= "" and first ~= "none" then return first end
end
return ""
end

local function ensureMark(pl)
if not hudLayer then return nil end
local m = playerMarks[pl]
if m then return m end

local isMe = (pl == LP)
local size = isMe and CH_ME or CH_ENEMY

local ball = Instance.new("Frame")
ball.Name = "dot"
ball.AnchorPoint = Vector2.new(0.5, 0.5)
ball.Size = UDim2.fromOffset(size, size)
ball.BorderSizePixel = 0
ball.Visible = false
ball.ZIndex = 8
ball.Parent = hudLayer
local corner = mkCorner(ball, size * 0.5)

local stroke = Instance.new("UIStroke")
stroke.Color = Color3.fromRGB(255, 255, 255)
stroke.Thickness = 1.2
stroke.Transparency = 0.35
stroke.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
stroke.Parent = ball

local upright = Instance.new("Frame")
upright.Name = "upright"
upright.AnchorPoint = Vector2.new(0.5, 0.5)
upright.Position = UDim2.fromScale(0.5, 0.5)
upright.Size = UDim2.fromOffset(0, 0)
upright.BackgroundTransparency = 1
upright.BorderSizePixel = 0
upright.ZIndex = 9
upright.Parent = ball
registerUpright(upright)

local barBg = Instance.new("Frame")
barBg.Name = "hpBg"
barBg.AnchorPoint = Vector2.new(0, 0.5)
barBg.Position = UDim2.fromOffset(size * 0.5 + 4, 0)
barBg.Size = UDim2.fromOffset(HP_BAR_W, HP_BAR_H)
barBg.BackgroundColor3 = Color3.fromRGB(15, 15, 18)
barBg.BorderSizePixel = 0
barBg.ZIndex = 9
barBg.Parent = upright
mkCorner(barBg, HP_BAR_H * 0.5)

local barFill = Instance.new("Frame")
barFill.Name = "hpFill"
barFill.AnchorPoint = Vector2.new(0, 0.5)
barFill.Position = UDim2.new(0, 0, 0.5, 0)
barFill.Size = UDim2.fromScale(1, 1)
barFill.BackgroundColor3 = C_HP_GREEN
barFill.BorderSizePixel = 0
barFill.ZIndex = 10
barFill.Parent = barBg
mkCorner(barFill, HP_BAR_H * 0.5)

local kitImage = nil
if not isMe then
kitImage = Instance.new("ImageLabel")
kitImage.Name = "kit"
kitImage.AnchorPoint = Vector2.new(0.5, 1)
kitImage.Position = UDim2.fromOffset(0, -(size * 0.5 + 14))
kitImage.Size = UDim2.fromOffset(26, 26)
kitImage.BackgroundTransparency = 1
kitImage.BorderSizePixel = 0
kitImage.ScaleType = Enum.ScaleType.Fit
kitImage.Image = ""
kitImage.Visible = false
kitImage.ZIndex = 11
kitImage.Parent = upright
end

local pivot = Instance.new("Frame")
pivot.Name = "pivot"
pivot.AnchorPoint = Vector2.new(0.5, 0.5)
pivot.Position = UDim2.fromScale(0.5, 0.5)
pivot.Size = UDim2.fromOffset(size + 18, size + 18)
pivot.BackgroundTransparency = 1
pivot.BorderSizePixel = 0
pivot.ZIndex = 9
pivot.Parent = ball

local arrowW = isMe and ARROW_ME[1] or ARROW_ENEMY[1]
local arrowH = isMe and ARROW_ME[2] or ARROW_ENEMY[2]

local arrow = Instance.new("Frame")
arrow.Name = "arrow"
arrow.AnchorPoint = Vector2.new(0.5, 1)
arrow.Position = UDim2.new(0.5, 0, 0.5, -(size * 0.5 + 3))
arrow.Size = UDim2.fromOffset(arrowW, arrowH)
arrow.BackgroundColor3 = Color3.fromRGB(255, 255, 255)
arrow.BorderSizePixel = 0
arrow.ZIndex = 9
arrow.Parent = pivot

m = {
ball = ball,
corner = corner,
stroke = stroke,
barBg = barBg,
barFill = barFill,
kitImage = kitImage,
pivot = pivot,
arrow = arrow,
isMe = isMe,
cachedTeam = nil,
cachedSize = size,
lastRatio = -1,
styled = false,
dirtyStyle = false,
lastKitImg = "",
lastU = 2,
lastV = 2,
lastPivotRot = 0,
}
playerMarks[pl] = m
return m
end

local function applyMarkStyle(pl, m)
local myTeamName = LP.Team and LP.Team.Name or nil
local theirTeamName = pl.Team and pl.Team.Name or nil

local isMe = m.isMe
local isEnemy = (not isMe) and (theirTeamName ~= nil) and (myTeamName ~= theirTeamName)
local isAlly = (not isMe) and (theirTeamName ~= nil) and (myTeamName == theirTeamName)

local fillCol
if theirTeamName and TEAM_RGB[theirTeamName] then
fillCol = TEAM_RGB[theirTeamName]
else
fillCol = Color3.fromRGB(170, 170, 170)
end
if isMe then fillCol = deepen(fillCol) end
m.ball.BackgroundColor3 = fillCol

if isMe then
m.stroke.Color = Color3.fromRGB(100, 220, 255)
m.stroke.Thickness = 3
m.stroke.Transparency = 0
m.arrow.BackgroundColor3 = Color3.fromRGB(100, 220, 255)
elseif isEnemy then
m.stroke.Color = Color3.fromRGB(255, 255, 255)
m.stroke.Thickness = 2.2
m.stroke.Transparency = 0
m.arrow.BackgroundColor3 = Color3.fromRGB(255, 255, 255)
elseif isAlly then
m.stroke.Color = Color3.fromRGB(180, 180, 180)
m.stroke.Thickness = 1.2
m.stroke.Transparency = 0.2
m.arrow.BackgroundColor3 = Color3.fromRGB(200, 200, 200)
else
m.stroke.Color = Color3.fromRGB(150, 150, 150)
m.stroke.Thickness = 1
m.stroke.Transparency = 0.4
m.arrow.BackgroundColor3 = Color3.fromRGB(200, 200, 200)
end

local targetSize = CH_ENEMY
if isMe then targetSize = CH_ME
elseif isAlly then targetSize = CH_ALLY end

if m.cachedSize ~= targetSize then
m.cachedSize = targetSize
m.ball.Size = UDim2.fromOffset(targetSize, targetSize)
m.pivot.Size = UDim2.fromOffset(targetSize + 18, targetSize + 18)
local ah = ARROW_ENEMY[2]
if isMe then ah = ARROW_ME[2]
elseif isAlly then ah = ARROW_ALLY[2] end
m.arrow.Size = UDim2.fromOffset(2, ah)
m.arrow.Position = UDim2.new(0.5, 0, 0.5, -(targetSize * 0.5 + 3))
if m.corner then
m.corner.CornerRadius = UDim.new(0, targetSize * 0.5)
end
end
end

local function updatePlayerHP(char, m)
if not m.barFill then return end
local total, maxHp = getCharHP(char)
local ratio = total / maxHp
if ratio < 0 then ratio = 0 elseif ratio > 1 then ratio = 1 end
if ratio - m.lastRatio < 0.005 and m.lastRatio - ratio < 0.005 then return end
m.lastRatio = ratio

if ratio <= 0 then
m.barFill.BackgroundColor3 = C_HP_DEAD
m.barFill.Size = UDim2.fromScale(0, 1)
return
end

local col
if ratio >= 0.51 then col = C_HP_GREEN
elseif ratio >= 0.21 then col = C_HP_ORANGE
else col = C_HP_RED end

if m.barFill.BackgroundColor3 ~= col then
m.barFill.BackgroundColor3 = col
end
local s = ratio < 0.02 and 0.02 or ratio
m.barFill.Size = UDim2.fromScale(s, 1)
end

-- v9.4 N5: separated orphan cleanup (runs even when ST.players off)
local function cleanupPlayerOrphans()
local orphans = nil
for pl in pairs(playerMarks) do
if not pl.Parent then
orphans = orphans or {}
orphans[#orphans + 1] = pl
end
end
if orphans then
for i = 1, #orphans do
local m = playerMarks[orphans[i]]
if m and m.ball then m.ball:Destroy() end
playerMarks[orphans[i]] = nil
end
end
end

function ST.shouldShowPlayer(player)
if player == LP then return true end
local ally = LP.Team ~= nil and player.Team == LP.Team
return (ally and ST.allies) or (not ally and ST.enemies)
end

local function updatePlayersPositions()
if not hudLayer then return end
if not ST.players then
if hudLayer.Visible then hudLayer.Visible = false end
cleanupPlayerOrphans()
return
end
if not hudLayer.Visible then hudLayer.Visible = true end

local hpThisFrame = ((frameCount + 5) % CADENCE_HP == 0)

local currentMyTeam = LP.Team and LP.Team.Name or nil
if lastMyTeam ~= currentMyTeam then
lastMyTeam = currentMyTeam
for _, mk in pairs(playerMarks) do
mk.dirtyStyle = true
end
end

local cam = workspace.CurrentCamera
local camLook = cam and cam.CFrame.LookVector or Vector3.new(0, 0, -1)

for i = 1, #playerCache do
local pl = playerCache[i]
if pl.Parent then
local char = pl.Character
local rp = char and char:FindFirstChild("HumanoidRootPart")
local m = playerMarks[pl]

if not rp or not ST.shouldShowPlayer(pl) then
if m then
if m.ball.Visible then m.ball.Visible = false end
if m.kitImage and m.kitImage.Visible then m.kitImage.Visible = false end
end
else
if not m then m = ensureMark(pl) end
if m then
local teamName = pl.Team and pl.Team.Name or nil
if not m.styled or m.cachedTeam ~= teamName or m.dirtyStyle then
m.styled = true
m.dirtyStyle = false
m.cachedTeam = teamName
applyMarkStyle(pl, m)
end

local u, v = toMap(rp.Position.X, rp.Position.Z)
if m.lastU ~= u or m.lastV ~= v then
m.lastU = u
m.lastV = v
m.ball.Position = UDim2.fromScale(u, v)
end
if not m.ball.Visible then m.ball.Visible = true end

local look = m.isMe and camLook or rp.CFrame.LookVector
local du, dv = dirToMap(look.X, look.Z)
local ang = math.deg(math.atan2(du, -dv))
if m.lastPivotRot ~= ang then
m.lastPivotRot = ang
m.pivot.Rotation = ang
end

if hpThisFrame then
updatePlayerHP(char, m)
end
end
end
end
end
end

local function updatePlayersKits()
if not ST.players then return end
for i = 1, #playerCache do
local pl = playerCache[i]
if pl.Parent then
local m = playerMarks[pl]
if m and m.kitImage and m.ball.Visible then
local kit = getKitName(pl)
local url = getKitRenderImage(kit)
if m.lastKitImg ~= url then
m.lastKitImg = url
m.kitImage.Image = url
end
local wantVisible = (url ~= "")
if m.kitImage.Visible ~= wantVisible then
m.kitImage.Visible = wantVisible
end
end
end
end
end

-- ============================================================
-- GUI
-- ============================================================
local function clampRoot()
if not root then return end
local cam = workspace.CurrentCamera
if not cam then return end
local vp = cam.ViewportSize
local px, py = root.Position.X.Offset, root.Position.Y.Offset
local w, h = root.AbsoluteSize.X, root.AbsoluteSize.Y
local nx = math.clamp(px, 0, math.max(0, vp.X - w))
local ny = math.clamp(py, 0, math.max(0, vp.Y - h))
if nx ~= px or ny ~= py then
root.Position = UDim2.fromOffset(nx, ny)
end
end

local function beginDrag(px, py)
if not root or ST.locked then return end
DRAG.active = true
DRAG.start = Vector2.new(px, py)
DRAG.pos = Vector2.new(root.Position.X.Offset, root.Position.Y.Offset)
end

local function bindInput()
if root then
addConn(root.InputChanged:Connect(function(input)
if input.UserInputType == Enum.UserInputType.MouseWheel then
ST.setZoom(ST.zoom + input.Position.Z * 0.25)
end
end))
addConn(ST.header.InputBegan:Connect(function(input)
local t = input.UserInputType
if t ~= Enum.UserInputType.MouseButton1
and t ~= Enum.UserInputType.Touch then return end
if RESIZE and RESIZE.active then return end
beginDrag(input.Position.X, input.Position.Y)
end))
end

addConn(UserInputService.InputChanged:Connect(function(input)
local t = input.UserInputType
if t ~= Enum.UserInputType.MouseMovement
and t ~= Enum.UserInputType.Touch then return end
if not root then return end

if DRAG.active then
local p = input.Position
root.Position = UDim2.fromOffset(
DRAG.pos.X + (p.X - DRAG.start.X),
DRAG.pos.Y + (p.Y - DRAG.start.Y)
)
end

if RESIZE and RESIZE.active then
local p = input.Position
local dx, dy = p.X - RESIZE.mx, p.Y - RESIZE.my
local w, h = RESIZE.w, RESIZE.h
if RESIZE.ax == 1 then w = w + dx elseif RESIZE.ax == 0 then w = w - dx end
if RESIZE.ay == 1 then h = h + dy elseif RESIZE.ay == 0 then h = h - dy end
w = math.clamp(w, MIN_SIZE, 900)
h = math.clamp(h, MIN_SIZE, 900)
root.Size = UDim2.fromOffset(w, h)
local nw, nh = root.AbsoluteSize.X, root.AbsoluteSize.Y
local px, py = RESIZE.px, RESIZE.py
if RESIZE.ax == 0 then px = px + (RESIZE.w - nw) end
if RESIZE.ay == 0 then py = py + (RESIZE.h - nh) end
root.Position = UDim2.fromOffset(px, py)
end
end))

addConn(UserInputService.InputEnded:Connect(function(input)
local t = input.UserInputType
if t ~= Enum.UserInputType.MouseButton1
and t ~= Enum.UserInputType.Touch then return end
if DRAG.active then
DRAG.active = false
clampRoot()
end
if RESIZE and RESIZE.active then
RESIZE.active = false
clampRoot()
end
end))
end

local function bindResize(f, ax, ay)
addConn(f.InputBegan:Connect(function(input)
local t = input.UserInputType
if t ~= Enum.UserInputType.MouseButton1
and t ~= Enum.UserInputType.Touch then return end
if not root or ST.locked then return end
DRAG.active = false
RESIZE = {
active = true, ax = ax, ay = ay,
w = root.AbsoluteSize.X, h = root.AbsoluteSize.Y,
px = root.Position.X.Offset, py = root.Position.Y.Offset,
mx = input.Position.X, my = input.Position.Y,
}
end))
end

local function createPanel()
local parentGui
local okH, h = pcall(function() return gethui and gethui() end)
if okH and h then parentGui = h else parentGui = game:GetService("CoreGui") end

screenGui = Instance.new("ScreenGui")
screenGui.Name = "RPBRC_Minimap"
screenGui.ResetOnSpawn = false
screenGui.IgnoreGuiInset = true
screenGui.DisplayOrder = 100
screenGui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
screenGui.Parent = parentGui

root = Instance.new("Frame")
root.Name = "Minimap"
root.Position = UDim2.fromOffset(20, 20)
root.Size = UDim2.fromOffset(ROOT_SIZE, ROOT_SIZE)
root.BackgroundColor3 = C_MAIN
root.BorderSizePixel = 0
root.Active = true
root.ClipsDescendants = true
root.ZIndex = 5
root.Parent = screenGui
mkCorner(root, 10)
mkStroke(root, Color3.fromRGB(50, 50, 53), 1, 0)

canvas = mkFrame(root, "canvas", C_MAIN_DARK, 1)
canvas.Size = UDim2.new(1, -16, 1, -88)
canvas.Position = UDim2.fromOffset(8, 40)
mkCorner(canvas, 8)
mkStroke(canvas, C_STROKE, 1, 0.45)
canvas.ClipsDescendants = true

contentRoot = Instance.new("Frame")
contentRoot.Name = "content"
contentRoot.AnchorPoint = Vector2.new(0.5, 0.5)
contentRoot.Position = UDim2.fromScale(0.5, 0.5)
contentRoot.Size = UDim2.fromOffset(300, 300)
contentRoot.BackgroundTransparency = 1
contentRoot.BorderSizePixel = 0
contentRoot.ZIndex = 1
contentRoot.Parent = canvas

local function layer(name, z)
local f = Instance.new("Frame")
f.Name = name
f.AnchorPoint = Vector2.new(0.5, 0.5)
f.Position = UDim2.fromScale(0.5, 0.5)
f.Size = UDim2.fromScale(1, 1)
f.BackgroundTransparency = 1
f.BorderSizePixel = 0
f.ZIndex = z
f.Parent = contentRoot
return f
end

terrainLayer = layer("terrain", 1)
baseLayer = layer("base", 2)
bedLayer = layer("bed", 3)
genLayer = layer("gen", 4)
dropLayer = layer("drop", 5)
kitespLayer = layer("kitesp", 6)
hudLayer = layer("hud", 10)

local handles = {
{ 0, 0.5, UDim2.fromOffset(7, 7), UDim2.new(0, -3, 0.5, -3) },
{ 1, 0.5, UDim2.fromOffset(7, 7), UDim2.new(1, -4, 0.5, -3) },
{ 0.5, 0, UDim2.fromOffset(7, 7), UDim2.new(0.5, -3, 0, -3) },
{ 0.5, 1, UDim2.fromOffset(7, 7), UDim2.new(0.5, -3, 1, -4) },
{ 0, 0, UDim2.fromOffset(10, 10), UDim2.new(0, -4, 0, -4) },
{ 1, 0, UDim2.fromOffset(10, 10), UDim2.new(1, -6, 0, -4) },
{ 0, 1, UDim2.fromOffset(10, 10), UDim2.new(0, -4, 1, -6) },
{ 1, 1, UDim2.fromOffset(10, 10), UDim2.new(1, -6, 1, -6) },
}
for i = 1, #handles do
local hh = handles[i]
local f = Instance.new("Frame")
f.Name = "rz"
f.BackgroundTransparency = 1
f.AnchorPoint = Vector2.new(hh[1], hh[2])
f.Position = hh[4]
f.Size = hh[3]
f.ZIndex = 30
f.Active = true
f.Parent = root
ST.resizeHandles[#ST.resizeHandles + 1] = f
f.Visible = not ST.locked
bindResize(f, hh[1], hh[2])
end

ST.header = Instance.new("Frame")
ST.header.Name = "Header"
ST.header.BackgroundTransparency = 1
ST.header.Size = UDim2.new(1, -16, 0, 40)
ST.header.Position = UDim2.fromOffset(8, 0)
ST.header.Active = true
ST.header.ZIndex = 40
ST.header.Parent = root

local function caption(text, parent, x, y, width, size, color)
local label = Instance.new("TextLabel")
label.BackgroundTransparency = 1
label.Text = text
label.Font = Enum.Font.GothamMedium
label.TextSize = size
label.TextColor3 = color
label.TextXAlignment = Enum.TextXAlignment.Left
label.Position = UDim2.fromOffset(x, y)
label.Size = UDim2.fromOffset(width, 20)
label.ZIndex = 41
label.Parent = parent
return label
end
caption("MINIMAP", ST.header, 8, 10, 90, 13, Color3.fromRGB(231, 240, 248))
ST.lockLabel = caption("DRAG TO MOVE", ST.header, 98, 10, 120, 10, Color3.fromRGB(146, 165, 184))
ST.lockLabel.AnchorPoint = Vector2.new(1, 0)
ST.lockLabel.Position = UDim2.new(1, -8, 0, 10)
ST.lockLabel.TextXAlignment = Enum.TextXAlignment.Right
ST.lockLabel.Size = UDim2.fromOffset(90, 20)
ST.setLocked(ST.locked)

local function zoomButton(text, x, callback)
local button = Instance.new("TextButton")
button.Name = "ZoomControl"
button.Text = text
button.TextSize = 16
button.Font = Enum.Font.GothamMedium
button.AutoButtonColor = false
button.TextColor3 = Color3.fromRGB(240, 240, 240)
button.BackgroundColor3 = Color3.fromRGB(35, 44, 56)
button.Size = UDim2.fromOffset(36, 36)
button.Position = UDim2.new(1, x, 1, -42)
button.ZIndex = 40
button.Parent = root
mkCorner(button, 7)
mkStroke(button, C_STROKE, 1, 0.2)
addConn(button.MouseEnter:Connect(function()
button.BackgroundColor3 = Color3.fromRGB(48, 65, 79)
end))
addConn(button.MouseLeave:Connect(function()
button.BackgroundColor3 = Color3.fromRGB(35, 44, 56)
end))
addConn(button.Activated:Connect(callback))
return button
end
zoomButton("-", -140, function() ST.setZoom(ST.zoom - 0.25) end)
ST.zoomLabel = zoomButton("1x", -100, function() ST.setZoom(1) end)
ST.zoomLabel.Size = UDim2.fromOffset(48, 36)
zoomButton("+", -48, function() ST.setZoom(ST.zoom + 0.25) end)
ST.setZoom(ST.zoom)
bindInput()
addConn(UserInputService.WindowFocusReleased:Connect(function()
DRAG.active = false
if RESIZE then RESIZE.active = false end
end))
local function bindViewport()
if ST.viewportConn then ST.viewportConn:Disconnect() end
ST.viewportConn = nil
local camera = workspace.CurrentCamera
if camera then
ST.viewportConn = camera:GetPropertyChangedSignal("ViewportSize"):Connect(clampRoot)
end
clampRoot()
end
addConn(workspace:GetPropertyChangedSignal("CurrentCamera"):Connect(bindViewport))
bindViewport()

addConn(root:GetPropertyChangedSignal("AbsoluteSize"):Connect(function()
updateContentSize()
applyTransform()
end))
end

-- ============================================================
-- Build / Loop / Hooks
-- ============================================================
local function build()
if not root then return false end
if not align then
if not loadAlign() then
if not computeAlign() then return false end
end
end
updateContentSize()
applyTransform()

if terrainLayer then terrainLayer.Visible = ST.terrain end
if baseLayer then baseLayer.Visible = ST.beds end
if bedLayer then bedLayer.Visible = ST.beds end
if genLayer then genLayer.Visible = ST.res end
if dropLayer then dropLayer.Visible = ST.res end
if kitespLayer then kitespLayer.Visible = ST.kitesp end
if hudLayer then hudLayer.Visible = ST.players end

return true
end

local function ensureAlign()
if align then return true end
if loadAlign() then return true end
return computeAlign()
end

local function precreatePlayerMarks()
for i = 1, #playerCache do
local pl = playerCache[i]
if not playerMarks[pl] then
pcall(ensureMark, pl)
end
end
end

local function runLoop(dt)
if not ST.on then return end
if not root or not root.Visible then return end

if not focused then
STATS.framesSkippedUnfocused = STATS.framesSkippedUnfocused + 1
return
end

if not ST.players and not ST.kitesp and not ST.res and not ST.beds and not ST.terrain
and not terrainBatch.active and not dirty.terrain and not dirty.beds
and not dirty.gens and not dirty.islands then
STATS.framesSkippedIdle = STATS.framesSkippedIdle + 1
return
end

if not ensureAlign() then return end
if dt > 0.2 then dt = 0.2 end

STATS.frames = STATS.frames + 1
frameCount = frameCount + 1

local bw = getgenv().bedwars
local bwReady = false
if bw ~= nil then
pcall(function()
bwReady = type(bw.BedwarsKitMeta) == "table"
or type(bw.getIcon) == "function"
end)
end
if bwReady and not ST.bwAvail then
ST.bwAvail = true
cachedBW = nil
table.clear(kitMissAt)
table.clear(iconCache)
table.clear(kitImageCache)
dirtyGens()
scheduleDropsUpdate()
elseif not bwReady and ST.bwAvail then
ST.bwAvail = false
end

budgetBegin()

if isHealthy("players") then
local t0 = os.clock()
local ok, err = pcall(updateViewRotation, dt)
if not ok then recordError("players", err) end
ok, err = pcall(updatePlayersPositions)
if not ok then recordError("players", err) end
STATS.subsystem.players = STATS.subsystem.players + (os.clock() - t0) * 1000
end
budgetUpdate()

if isHealthy("players") and ((frameCount + 4) % CADENCE_KIT == 0) then
local ok, err = pcall(updatePlayersKits)
if not ok then recordError("players", err) end
end

if isHealthy("kitesp") and ST.kitesp then
local t0 = os.clock()
local ok, err = pcall(updateKitespPositions)
if not ok then recordError("kitesp", err) end
STATS.subsystem.kitesp = STATS.subsystem.kitesp + (os.clock() - t0) * 1000
budgetUpdate()
end

if isHealthy("terrain") and dirty.terrain and not overBudget() then
local t0 = os.clock()
local w = currentWorld()
if w ~= nil then
if w ~= lastWorld then
local blocks = w:FindFirstChild("Blocks")
if blocks and blocks:FindFirstChildWhichIsA("BasePart") then
local ok, err = pcall(rasterizeTerrain)
if ok then
lastWorld = w
startTerrainBatch()
setupTerrainHooks()
dirty.terrain = false
else
recordError("terrain", err)
end
end
else
dirty.terrain = false
end
end
STATS.subsystem.terrain = STATS.subsystem.terrain + (os.clock() - t0) * 1000
budgetUpdate()
end

if terrainBatch.active and remainingBudget() > 0.5 then
local t0 = os.clock()
local ok, err = pcall(stepTerrainBatch)
if not ok then recordError("terrain", err) end
STATS.subsystem.terrain = STATS.subsystem.terrain + (os.clock() - t0) * 1000
budgetUpdate()
end

if isHealthy("beds") and dirty.beds and not overBudget() then
local t0 = os.clock()
local ok, err = pcall(rebuildBedMarks)
if not ok then recordError("beds", err) end
STATS.subsystem.beds = STATS.subsystem.beds + (os.clock() - t0) * 1000
dirty.beds = false
dirty.islands = true
budgetUpdate()
end

if isHealthy("beds") and dirty.islands and not overBudget() then
local ok, err = pcall(buildIslandFrames)
if not ok then recordError("beds", err) end
dirty.islands = false
budgetUpdate()
end

if isHealthy("gens") and dirty.gens and not overBudget() then
local t0 = os.clock()
local ok, err = pcall(rebuildGenMarks)
if not ok then recordError("gens", err) end
STATS.subsystem.gens = STATS.subsystem.gens + (os.clock() - t0) * 1000
dirty.gens = false
budgetUpdate()
end

if isHealthy("gens") and ST.res and ((frameCount + 1) % CADENCE_GEN_LABEL == 0) and not overBudget() then
local t0 = os.clock()
local ok, err = pcall(updateGenLabels)
if not ok then recordError("gens", err) end
STATS.subsystem.gens = STATS.subsystem.gens + (os.clock() - t0) * 1000
budgetUpdate()
end

if isHealthy("kitesp") and ST.kitesp and #pendingKitespRetry > 0
and (frameCount % CADENCE_KITESP_RETRY == 0) then
local ok, err = pcall(retryKitespIcons)
if not ok then recordError("kitesp", err) end
end

if ST.res and genSlotsActive == 0 and (tick() - ST.lastGen) > GEN_RETRY then
ST.lastGen = tick()
dirtyGens()
end

if justRefocused then
justRefocused = false
dirtyAll()
scheduleDropsUpdate()
frameCount = 0
end

local ms = usedMs
updateFrameEMA(ms)
if ms > BUDGET_MS then
STATS.framesOverBudget = STATS.framesOverBudget + 1
end
end

local function startLoop()
if loopConn then return end
loopConn = RunService.RenderStepped:Connect(function(dt)
local ok, err = pcall(runLoop, dt)
if not ok then
warn("[Minimap] loop: " .. tostring(err))
end
end)
end

local function stopLoop()
if loopConn then
pcall(function() loopConn:Disconnect() end)
loopConn = nil
end
end

local function startHooks()
if hookConn then return end
local ok, sig = pcall(function()
return CollectionService:GetInstanceAddedSignal("bed")
end)
if ok and sig then
hookConn = sig:Connect(dirtyBeds)
end
local ok2, sig2 = pcall(function()
return CollectionService:GetInstanceRemovedSignal("bed")
end)
if ok2 and sig2 then
addConn(sig2:Connect(dirtyBeds))
end
end

local function stopHooks()
if hookConn then
pcall(function() hookConn:Disconnect() end)
hookConn = nil
end
end

local function startGenHooks()
local ok1, s1 = pcall(function() return CollectionService:GetInstanceAddedSignal("Generator") end)
if ok1 and s1 then
genHooks[#genHooks + 1] = s1:Connect(dirtyGens)
end
local ok2, s2 = pcall(function() return CollectionService:GetInstanceRemovedSignal("Generator") end)
if ok2 and s2 then
genHooks[#genHooks + 1] = s2:Connect(dirtyGens)
end
end

local function stopGenHooks()
for i = 1, #genHooks do
pcall(function() genHooks[i]:Disconnect() end)
end
table.clear(genHooks)
end

local function refreshPlayerCache()
table.clear(playerCache)
local players = Players:GetPlayers()
for i = 1, #players do
playerCache[#playerCache + 1] = players[i]
end
end

-- v9.4 N6: connect BEFORE refresh (race fix)
local function startPlayerHooks()
addConn(Players.PlayerAdded:Connect(function(pl)
playerCache[#playerCache + 1] = pl
if ST.on and not playerMarks[pl] then
pcall(ensureMark, pl)
end
end))
addConn(Players.PlayerRemoving:Connect(function(pl)
local i = table.find(playerCache, pl)
if i then table.remove(playerCache, i) end
end))
refreshPlayerCache()
end

local function startTeamHooks()
refreshTeamColors()
addConn(Teams.ChildAdded:Connect(refreshTeamColors))
addConn(Teams.ChildRemoved:Connect(refreshTeamColors))
end

local function teardown()
stopLoop()
stopHooks()
eachConn()
unbindFocusSignals()
unbindGenAdorneeHooks()
if screenGui then pcall(function() screenGui:Destroy() end) end
if root then pcall(function() root:Destroy() end) end
screenGui = nil
root, canvas, contentRoot = nil, nil, nil
if ST.viewportConn then ST.viewportConn:Disconnect() end
ST.viewportConn = nil
ST.zoomLabel = nil
ST.header = nil
ST.lockLabel = nil
table.clear(ST.resizeHandles)
terrainLayer, baseLayer, bedLayer, genLayer, dropLayer, hudLayer, kitespLayer =
nil, nil, nil, nil, nil, nil, nil
table.clear(genSlots)
table.clear(dropSlots)
table.clear(bedSlots)
table.clear(kitespSlots)
table.clear(kitespItems)
table.clear(pendingKitespRetry)
table.clear(playerMarks)
table.clear(playerCache)
table.clear(terrainGrid)
table.clear(dropBucketData)
table.clear(dropBucketMap)
table.clear(genAdornees)
genSlotsActive = 0
dropSlotsActive = 0
bedSlotsActive = 0
kitespSlotsActive = 0
clearTerrainPool()
clearAllDropWatchers()
table.clear(uprightWrappers)
DRAG.active = false
RESIZE = nil
end

-- ============================================================
-- Settings
-- ============================================================
local SETTINGS = {
{ type = "toggle", key = "lock_position", default = false, label = "Lock position and size",
onChange = ST.setLocked },
{ type = "toggle", key = "show_allies", default = true, label = "Show teammates",
onChange = function(v) ST.allies = v == true end },
{ type = "toggle", key = "show_enemies", default = true, label = "Show opponents",
onChange = function(v) ST.enemies = v == true end },
{ type = "toggle", key = "show_players", default = true, label = "Show players",
onChange = function(v)
ST.players = v and true or false
if hudLayer then hudLayer.Visible = ST.players end
end },
{ type = "toggle", key = "rotate_map", default = true, label = "Rotate with player",
onChange = function(v)
ST.rotate = v and true or false
if not ST.rotate and align then
align.rot = 0
applyTransform()
end
end },
{ type = "toggle", key = "show_res", default = true, label = "Show resources",
onChange = function(v)
ST.res = v and true or false
if genLayer then genLayer.Visible = ST.res end
if dropLayer then dropLayer.Visible = ST.res end
if ST.res then
scheduleDropsUpdate()
dirtyGens()
end
end },
{ type = "toggle", key = "show_beds", default = true, label = "Show beds",
onChange = function(v)
ST.beds = v and true or false
if bedLayer then bedLayer.Visible = ST.beds end
if baseLayer then baseLayer.Visible = ST.beds end
end },
{ type = "toggle", key = "show_terrain", default = true, label = "Show terrain",
onChange = function(v)
ST.terrain = v and true or false
if terrainLayer then terrainLayer.Visible = ST.terrain end
end },
{ type = "toggle", key = "show_counts", default = true, label = "Show gen counts",
onChange = function(v)
ST.counts = v and true or false
scheduleDropsUpdate()
end },
{ type = "toggle", key = "kitesp", default = true, label = "Kit ESP (orbs / metal)",
onChange = function(v)
ST.kitesp = v and true or false
if kitespLayer then kitespLayer.Visible = ST.kitesp end
end },
}

return {
Name = "Minimap",
Description = "2D minimap with zoom, player filters and layout lock",
Settings = SETTINGS,

Enable = function(self)
if ST.on then return end

local s = self.settings
ST.locked = s.lock_position == true
ST.allies = s.show_allies ~= false
ST.enemies = s.show_enemies ~= false
ST.players = s.show_players and true or false
ST.rotate = s.rotate_map and true or false
ST.res = s.show_res and true or false
ST.beds = s.show_beds and true or false
ST.terrain = s.show_terrain and true or false
ST.counts = s.show_counts and true or false
ST.kitesp = s.kitesp and true or false

ST.on = true
ST.lastGen = 0
ST.bwAvail = false
lastMyTeam = "init"
frameCount = 0
justRefocused = false
focused = true

resetErrors()
dirtyAll()
lastWorld = nil
table.clear(kitMissAt)
table.clear(kitImageCache)
table.clear(iconCache)
table.clear(uprightWrappers)
cachedBW = nil
frameMsEMA = BUDGET_MS
STATS.subsystem.players = 0
STATS.subsystem.kitesp = 0
STATS.subsystem.terrain = 0
STATS.subsystem.beds = 0
STATS.subsystem.gens = 0
STATS.subsystem.drops = 0

bindFocusSignals()

if not root then
local okPanel, errPanel = pcall(createPanel)
if not okPanel then
warn("[Minimap] panel: " .. tostring(errPanel))
ST.on = false
pcall(teardown)
return
end
end

startTeamHooks()
startPlayerHooks()

updateContentSize()
applyTransform()

pcall(build)
pcall(precreatePlayerMarks)

seedGenAdornees()
bindGenAdorneeHooks()

startKitespHooks()
startDropsHooks()
startGenHooks()
startHooks()
startLoop()
end,

Disable = function(self)
if not ST.on then return end
ST.on = false
stopKitespHooks()
stopDropsHooks()
stopGenHooks()
stopTerrainHooks()
pcall(teardown)
align = nil
end,
}