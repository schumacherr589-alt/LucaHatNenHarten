--// ROB RUSH | olliE bench build
--// Maclib UI. Aimbot, silent aim, player / world / car ESP.
--// No movement features. Nothing here touches the character.

-- a second run tears the previous one down first, so nothing stacks
if type(getgenv().RR_UNLOAD) == "function" then
	pcall(getgenv().RR_UNLOAD)
	getgenv().RR_UNLOAD = nil
end

-- generation token: a newer run bumps this, and every older run sees a
-- mismatch and stops its own loop. Cleanup can fail; this cannot.
local GEN = math.floor((getgenv().RR_GEN or 0) + 1)
getgenv().RR_GEN = GEN

local Players           = game:GetService("Players")
local RunService        = game:GetService("RunService")
local UserInputService  = game:GetService("UserInputService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Lighting          = game:GetService("Lighting")

local LP = Players.LocalPlayer

local RS_W    = ReplicatedStorage:WaitForChild("RobRushWeapons")
local GunFeel = require(RS_W:WaitForChild("GunFeel"))
local Roles   = require(ReplicatedStorage:WaitForChild("RobRushCharacter"):WaitForChild("Roles"))

--// ------------------------------------------------------------------ config
local CFG = {
	-- combat
	aimbot     = false,
	silent     = false,
	aimOnRMB   = true,
	targetCriminal = true,
	targetPolice   = false,
	targetCivilian = false,
	targetParty    = false,
	preferUp       = false,
	ignoreDowned   = false,
	wallCheck  = false,
	fov        = 140,
	smooth     = 4,
	aimbotMaxDist = 400,
	silentMaxDist = 400,
	aimPart    = "Chest",
	noRecoil   = true,
	noSpread   = true,
	fastFire   = false,
	fastDelay  = 60,

	-- triggerbot
	trigger        = false,
	triggerRMB     = false,
	triggerGlass   = true,
	triggerMaxDist = 300,
	triggerDelay   = 120,

	-- players
	esp        = false,
	skeleton   = true,
	box        = true,
	names      = true,
	health     = true,
	distance   = true,
	tracer     = false,
	espMax     = 1200,
	colCriminal = Color3.fromRGB(255, 70, 70),
	colPolice   = Color3.fromRGB(90, 170, 255),
	colCivilian = Color3.fromRGB(235, 235, 235),
	colParty    = Color3.fromRGB(90, 255, 140),

	-- world
	world      = false,
	wLoot      = true,
	wContainer = true,
	wDoor      = true,
	wAtm       = true,
	wBreak     = true,
	wHide      = false,
	wMarker    = true,
	wDist      = 900,
	worldColor = Color3.fromRGB(255, 200, 60),

	-- cars
	cars       = false,
	carColor   = Color3.fromRGB(120, 200, 255),

	-- exploits
	noEject       = true,
	carItems      = true,

	-- misc
	fovChanger = false,
	fovValue   = 90,
	fullbright = false,
	crosshair  = false,
}

-- exposed so the bench (and you) can drive it from the console
getgenv().RRCHEAT = CFG
getgenv().RRDEBUG = {}

--// ---------------------------------------------------------------- helpers
local function roleOf(p)
	local ok, r = pcall(Roles.of, p)
	if ok and r then return r end
	return p:GetAttribute("RRRole")
end

local function inMyParty(p)
	local a = p:GetAttribute("RRParty")
	local b = LP:GetAttribute("RRParty")
	return a ~= nil and a == b
end

-- the game's roles are Criminal / Police / Civilian; party membership takes priority
local function roleCat(p)
	if inMyParty(p) then return "Party" end
	local r = roleOf(p)
	if r == "Criminal" then return "Criminal" end
	if r == "Police" then return "Police" end
	return "Civilian"
end

local function targetAllowed(p)
	local cat = roleCat(p)
	if cat == "Party" then return CFG.targetParty end
	if cat == "Criminal" then return CFG.targetCriminal end
	if cat == "Police" then return CFG.targetPolice end
	return CFG.targetCivilian
end

-- a downed player still has a healthy Humanoid, so the state attribute is the
-- only thing that separates them from an upright target. Values in the game:
-- nil (up), "Knocked", "KO", "Dead", "Hidden".
local DOWNED_STATES = { Knocked = true, KO = true, Dead = true }

local function isDowned(p)
	local ch = p.Character
	if not ch then return false end
	local s = ch:GetAttribute("RRState")
	return s ~= nil and DOWNED_STATES[s] == true
end

local HITBOX_ORDER = {
	Chest = { "Hitbox_Chest", "Hitbox_Belly", "Hitbox_Legs" },
	Belly = { "Hitbox_Belly", "Hitbox_Chest", "Hitbox_Legs" },
	Legs  = { "Hitbox_Legs", "Hitbox_Belly", "Hitbox_Chest" },
	Head  = { "RRHitHead", "Head", "Hitbox_Chest", "Hitbox_Belly", "Hitbox_Legs" },
}

-- The visible Head is a MeshPart with CanQuery = false. Measured across the
-- server, its centre sits 0.20 studs BELOW RRHitHead while standing, and 0.55
-- BELOW it while seated - the damage box is repositioned when a character sits.
-- Aiming at the mesh therefore put every shot under the box: a chest hit that
-- looks like a headshot.
--
-- So anchor on the box and lean the crosshair as high as the box allows: take
-- the skull height from the mesh, clamp it inside the box, and the aim lands on
-- the crown while the hit still registers in RRHitHead. If the box has come
-- loose from the rig (ragdoll, bad weld - seen at -2.6 and -4.2 studs) the mesh
-- wins, nudged up a quarter of its own height.
local function headPoint(ch)
	local head = ch:FindFirstChild("Head")
	local box  = ch:FindFirstChild("RRHitHead")
	local headOK = head and head:IsA("BasePart")
	local boxOK  = box and box:IsA("BasePart")

	if not boxOK then
		if headOK then return head.Position + Vector3.new(0, head.Size.Y * 0.28, 0) end
		return nil
	end
	if headOK and math.abs(box.Position.Y - head.Position.Y) > 1.2 then
		return head.Position + Vector3.new(0, head.Size.Y * 0.28, 0)
	end

	local wantY = box.Position.Y + box.Size.Y * 0.4
	if headOK then wantY = head.Position.Y + head.Size.Y * 0.12 end
	local lo = box.Position.Y - box.Size.Y * 0.45
	local hi = box.Position.Y + box.Size.Y * 0.45
	return Vector3.new(box.Position.X, math.clamp(wantY, lo, hi), box.Position.Z)
end

-- returns part, aimPoint
local function hitboxOf(p)
	local ch = p.Character
	if not ch then return nil end
	local hum = ch:FindFirstChildOfClass("Humanoid")
	if not hum or hum.Health <= 0 then return nil end
	local order = HITBOX_ORDER[CFG.aimPart] or HITBOX_ORDER.Chest
	for _, n in ipairs(order) do
		local b = ch:FindFirstChild(n)
		if b and b:IsA("BasePart") then
			local point = b.Position
			if CFG.aimPart == "Head" then
				point = headPoint(ch) or point
			end
			return b, point
		end
	end
	return nil
end

local visParams = RaycastParams.new()
visParams.FilterType = Enum.RaycastFilterType.Exclude

local function visible(point, char)
	local cam = workspace.CurrentCamera
	if not cam then return false end
	local filter = { LP.Character, cam }
	-- vehicles never count as cover
	local cars = workspace:FindFirstChild("Cars")
	if cars then
		table.insert(filter, cars)
	end
	visParams.FilterDescendantsInstances = filter
	local origin = cam.CFrame.Position
	local res = workspace:Raycast(origin, point - origin, visParams)
	return res == nil or res.Instance:IsDescendantOf(char)
end

-- returns {player, part, screen} or nil
local function pickTarget(maxDist)
	local cam = workspace.CurrentCamera
	if not cam then return nil end
	local vp = cam.ViewportSize
	local cx, cy = vp.X / 2, vp.Y / 2
	local bestUp, bestUpScore = nil, math.huge
	local bestDown, bestDownScore = nil, math.huge

	for _, p in ipairs(Players:GetPlayers()) do
		if p ~= LP and targetAllowed(p) then
			local downed = isDowned(p)
			if not (downed and CFG.ignoreDowned) then
				local hb, point = hitboxOf(p)
				if hb and point then
					local sp, onScreen = cam:WorldToViewportPoint(point)
					if onScreen and sp.Z > 0 then
						local d = (Vector2.new(sp.X, sp.Y) - Vector2.new(cx, cy)).Magnitude
						local worldDist = (point - cam.CFrame.Position).Magnitude
						if d <= CFG.fov and (not maxDist or worldDist <= maxDist) then
							if not CFG.wallCheck or visible(point, p.Character) then
								local entry = { player = p, part = hb, point = point, screen = sp, downed = downed }
								if downed then
									if d < bestDownScore then bestDown, bestDownScore = entry, d end
								else
									if d < bestUpScore then bestUp, bestUpScore = entry, d end
								end
							end
						end
					end
				end
			end
		end
	end

	-- prefer up: an upright target wins even when a downed one sits closer to
	-- the crosshair. Downed is only the fallback when nothing else is in the FOV.
	if CFG.preferUp then
		return bestUp or bestDown
	end
	if bestUp and bestDown then
		return bestUpScore <= bestDownScore and bestUp or bestDown
	end
	return bestUp or bestDown
end

-- console handle: RRPICK(maxDist) runs the real target pick
getgenv().RRPICK = pickTarget

local function colorFor(p)
	local cat = roleCat(p)
	if cat == "Party" then return CFG.colParty end
	if cat == "Criminal" then return CFG.colCriminal end
	if cat == "Police" then return CFG.colPolice end
	return CFG.colCivilian
end

--// ------------------------------------------------------------ shot hooks
local origComputeShot = GunFeel.computeShot
local origRecoilShot  = GunFeel.recoilShot
local origRecoilStep  = GunFeel.recoilStep
local origPointKick   = GunFeel.pointKick
local origKickShot    = GunFeel.kickShot
local origBodyKick    = GunFeel.bodyKick

GunFeel.computeShot = function(...)
	local shot = origComputeShot(...)
	if CFG.noSpread then
		shot.spreadX = 0
		shot.spreadY = 0
		local cam = workspace.CurrentCamera
		if cam then
			local look = cam.CFrame.LookVector
			for i = 1, #shot.pellets do shot.pellets[i] = look end
			shot.dir = look
		end
	end
	if CFG.silent then
		local t = pickTarget(CFG.silentMaxDist)
		if t then
			-- keep the real tripod origin, redirect only the direction
			local origin = shot.origin + shot.dir * shot.start
			local dir = (t.point - origin).Unit
			shot.origin = origin
			shot.start = 0
			shot.dir = dir
			for i = 1, #shot.pellets do shot.pellets[i] = dir end
		end
	end
	return shot
end

GunFeel.recoilShot = function(...)
	if CFG.noRecoil then return end
	return origRecoilShot(...)
end

GunFeel.recoilStep = function(...)
	if CFG.noRecoil then return Vector2.zero end
	return origRecoilStep(...)
end

GunFeel.pointKick = function(...)
	if CFG.noRecoil then return end
	return origPointKick(...)
end

GunFeel.kickShot = function(...)
	if CFG.noRecoil then return end
	return origKickShot(...)
end

GunFeel.bodyKick = function(...)
	if CFG.noRecoil then return end
	return origBodyKick(...)
end

--// ---------------------------------------------------- car exit exploit
-- The client alone decides how you leave a car. Above 30 km/h with no clear spot
-- beside the car it fires CarAction("exit", model, true); below that it fires
-- the plain ("exit", model). The eject is the only branch that hurts. Strip the
-- third argument and the server receives the shape it sees on every slow exit.
local RobRushCars = ReplicatedStorage:WaitForChild("RobRushCars")
local CarAction   = RobRushCars:WaitForChild("CarAction")
local FallEvent   = ReplicatedStorage:WaitForChild("RobRushCharacter"):WaitForChild("FallEvent")

local CarLog = getgenv().RRCARLOG or { calls = {}, hp = {} }
getgenv().RRCARLOG = CarLog

local function logCar(kind, op, detail)
	table.insert(CarLog.calls, { t = os.clock(), kind = kind, op = op, detail = detail })
	while #CarLog.calls > 400 do table.remove(CarLog.calls, 1) end
end

local lastEject = -math.huge
local ejectStripped = 0
local prevNamecall
local carHookOn = false

local function installCarHook()
	if carHookOn then return true end
	local ok, err = pcall(function()
		prevNamecall = hookmetamethod(game, "__namecall", function(self, ...)
			local method = getnamecallmethod()
			if method ~= "FireServer" or not prevNamecall then
				if prevNamecall then return prevNamecall(self, ...) end
				return
			end
			if self == CarAction then
				local args = { ... }
				local op, third = args[1], args[3]
				logCar("CarAction", tostring(op), tostring(third))
				if op == "exit" then lastEject = os.clock() end
				if CFG.noEject and op == "exit" and third == true then
					ejectStripped = ejectStripped + 1
					return prevNamecall(self, op, args[2])
				end
			elseif self == FallEvent then
				-- logged only: useful when checking whether a landing was reported,
				-- never suppressed
				local args = { ... }
				logCar("FallEvent", "fire", string.format("%.1f", tonumber(args[1]) or 0))
			end
			return prevNamecall(self, ...)
		end)
	end)
	carHookOn = ok
	return ok, err
end

installCarHook()

-- health deltas with the seat state at the moment they land
local lastHp
local carHpConn = RunService.Heartbeat:Connect(function()
	local ch = LP.Character
	local hum = ch and ch:FindFirstChildOfClass("Humanoid")
	if not hum then lastHp = nil return end
	if lastHp == nil then lastHp = hum.Health end
	if math.abs(hum.Health - lastHp) > 0.01 then
		table.insert(CarLog.hp, {
			t = os.clock(),
			from = lastHp,
			to = hum.Health,
			seated = hum.SeatPart ~= nil,
			state = tostring(ch:GetAttribute("RRState")),
		})
		while #CarLog.hp > 200 do table.remove(CarLog.hp, 1) end
		lastHp = hum.Health
	end
end)

getgenv().RRCARHOOK = {
	log = CarLog,
	install = installCarHook,
	stripped = function() return ejectStripped end,
	-- compact readout for the console: RRCARHOOK.summary(120)
	summary = function(window)
		local w = window or 30
		local now = os.clock()
		local calls, hp = {}, {}
		for _, c in ipairs(CarLog.calls) do
			if now - c.t <= w then table.insert(calls, c) end
		end
		for _, h in ipairs(CarLog.hp) do
			if now - h.t <= w then
				table.insert(hp, {
					t = string.format("%.1f", h.t),
					lost = string.format("%.1f", h.from - h.to),
					seated = h.seated,
					state = h.state,
				})
			end
		end
		return {
			stripped = ejectStripped,
			hpDrops = hp,
			calls = calls,
		}
	end,
}

--// ------------------------------------------------ items inside a vehicle
-- CombatClient gates every weapon action on `local v1 = Humanoid.SeatPart ~= nil`
-- and returns before fire / selectSlot / reload are ever reached while seated.
-- The gate lives in its input handler, not in the weapon functions, so calling
-- those functions directly walks straight past it with the game's own code.
-- gear (medkits, plates) has the same gate inside GearClient's begin():
-- `v1 = not Humanoid.SeatPart`, then it forwards Inventory:FireServer("use", where, index).
-- The seat test is client-side only, so send that exact payload ourselves.
local RRCharacter = ReplicatedStorage:WaitForChild("RobRushCharacter")
local InventoryRemote = RRCharacter:WaitForChild("Inventory")
local LootModule = require(RRCharacter:WaitForChild("Loot"))

local lastGearUse = 0

local function usePocket(idx)
	if os.clock() - lastGearUse < 1 then return end
	local pockets = LootModule.decode(LP:GetAttribute("RRPockets") or "")
	local id = pockets and pockets[idx]
	if not id then return end
	local item = LootModule.ITEMS[id]
	if not item then return end
	if item.kind ~= "medicine" and item.kind ~= "plate" then return end
	lastGearUse = os.clock()
	InventoryRemote:FireServer("use", "pocket", idx)
	logCar("ItemUse", "use", tostring(idx) .. ":" .. tostring(id))
end

local CombatGate = { reload = nil, selectSlot = nil }
local carGateRetry = 0

-- filtergc can miss: it walks the whole heap and a miss under load is ordinary.
-- Assigning the miss over a working pointer is what killed the hotkeys before,
-- so every field keeps its old value unless the pick actually returned a
-- function, and anything still missing is retried on the next key or frame.
local function findCombat()
	local function pick(name)
		local ok, f = pcall(function() return filtergc("function", { Name = name }, true) end)
		if ok and type(f) == "function" then return f end
		return nil
	end
	CombatGate.reload     = pick("reload")     or CombatGate.reload
	CombatGate.selectSlot = pick("selectSlot") or CombatGate.selectSlot
	return CombatGate.reload ~= nil and CombatGate.selectSlot ~= nil
end

local function ensureCombat()
	if CombatGate.reload and CombatGate.selectSlot then return true end
	findCombat()
	return CombatGate.reload ~= nil and CombatGate.selectSlot ~= nil
end

ensureCombat()

LP.CharacterAdded:Connect(function()
	-- the weapon closures survive a respawn; this only refills a hole
	ensureCombat()
end)

local carInputConn = UserInputService.InputBegan:Connect(function(input, gp)
	-- a newer run bumps RR_GEN; every older instance goes inert here even if its
	-- cleanup never ran, so reloads cannot stack handlers
	if getgenv().RR_GEN ~= GEN then return end
	-- deliberately ignores gameProcessedEvent: the car sinks R at priority 3000
	-- for its own flip binding, which is exactly the key we need
	if not CFG.carItems then return end
	local ch = LP.Character
	local hum = ch and ch:FindFirstChildOfClass("Humanoid")
	if not hum or not hum.SeatPart then return end
	-- the seat is the only gate the game uses; clear ours before the keys land
	if not ensureCombat() then
		logCar("CarKey", "gate-missing")
		return
	end

	if input.UserInputType == Enum.UserInputType.Keyboard then
		local k = input.KeyCode
		if k == Enum.KeyCode.R and CombatGate.reload then
			logCar("CarKey", "reload")
			task.spawn(CombatGate.reload)
		elseif k == Enum.KeyCode.One and CombatGate.selectSlot then
			logCar("CarKey", "slot1")
			task.spawn(CombatGate.selectSlot, 0)
		elseif k == Enum.KeyCode.Two and CombatGate.selectSlot then
			logCar("CarKey", "slot2")
			task.spawn(CombatGate.selectSlot, 1)
		elseif k == Enum.KeyCode.Three then
			usePocket(1)
		elseif k == Enum.KeyCode.Four then
			usePocket(2)
		elseif k == Enum.KeyCode.Five then
			usePocket(3)
		end
	end
end)

getgenv().RRCARITEMS = {
	gate = CombatGate,
	refind = findCombat,
	usePocket = usePocket,
}

--// ------------------------------------------------------------- aim loop
local rmbHeld, lmbHeld = false, false
UserInputService.InputBegan:Connect(function(input, gp)
	if gp then return end
	if input.UserInputType == Enum.UserInputType.MouseButton2 then rmbHeld = true end
	if input.UserInputType == Enum.UserInputType.MouseButton1 then lmbHeld = true end
end)
UserInputService.InputEnded:Connect(function(input)
	if input.UserInputType == Enum.UserInputType.MouseButton2 then rmbHeld = false end
	if input.UserInputType == Enum.UserInputType.MouseButton1 then lmbHeld = false end
end)

--// ------------------------------------------------------------- esp state
local R15_BONES = {
	{ "Head", "UpperTorso" },
	{ "UpperTorso", "LowerTorso" },
	{ "UpperTorso", "LeftUpperArm" },
	{ "LeftUpperArm", "LeftLowerArm" },
	{ "LeftLowerArm", "LeftHand" },
	{ "UpperTorso", "RightUpperArm" },
	{ "RightUpperArm", "RightLowerArm" },
	{ "RightLowerArm", "RightHand" },
	{ "LowerTorso", "LeftUpperLeg" },
	{ "LeftUpperLeg", "LeftLowerLeg" },
	{ "LeftLowerLeg", "LeftFoot" },
	{ "LowerTorso", "RightUpperLeg" },
	{ "RightUpperLeg", "RightLowerLeg" },
	{ "RightLowerLeg", "RightFoot" },
}

local R15_PARTS = {
	"Head", "UpperTorso", "LowerTorso",
	"LeftUpperArm", "LeftLowerArm", "LeftHand",
	"RightUpperArm", "RightLowerArm", "RightHand",
	"LeftUpperLeg", "LeftLowerLeg", "LeftFoot",
	"RightUpperLeg", "RightLowerLeg", "RightFoot",
}

local allDrawings = {}

local function mkDraw(class, props)
	local d = Drawing.new(class)
	for k, v in pairs(props) do d[k] = v end
	table.insert(allDrawings, d)
	return d
end

local R15_BONES = {
	{ "Head", "UpperTorso" },
	{ "UpperTorso", "LowerTorso" },
	{ "UpperTorso", "LeftUpperArm" },
	{ "LeftUpperArm", "LeftLowerArm" },
	{ "LeftLowerArm", "LeftHand" },
	{ "UpperTorso", "RightUpperArm" },
	{ "RightUpperArm", "RightLowerArm" },
	{ "RightLowerArm", "RightHand" },
	{ "LowerTorso", "LeftUpperLeg" },
	{ "LeftUpperLeg", "LeftLowerLeg" },
	{ "LeftLowerLeg", "LeftFoot" },
	{ "LowerTorso", "RightUpperLeg" },
	{ "RightUpperLeg", "RightLowerLeg" },
	{ "RightLowerLeg", "RightFoot" },
}

local R15_PARTS = {
	"Head", "UpperTorso", "LowerTorso",
	"LeftUpperArm", "LeftLowerArm", "LeftHand",
	"RightUpperArm", "RightLowerArm", "RightHand",
	"LeftUpperLeg", "LeftLowerLeg", "LeftFoot",
	"RightUpperLeg", "RightLowerLeg", "RightFoot",
}

-- objects are created per player and kept small; bulk pools blow the Drawing budget
local pool = {}

local function makePlayerObjs(p)
	local o = {
		box    = mkDraw("Square", { Visible = false, Thickness = 3, Filled = false }),
		hpBg   = mkDraw("Square", { Visible = false, Filled = true, Color = Color3.fromRGB(20, 20, 20) }),
		hpFg   = mkDraw("Square", { Visible = false, Filled = true }),
		tracer = mkDraw("Line",   { Visible = false, Thickness = 2 }),
		name   = mkDraw("Text",   { Visible = false, Size = 17, Outline = true, Center = true }),
		role   = mkDraw("Text",   { Visible = false, Size = 14, Outline = true, Center = true, Color = Color3.fromRGB(255, 220, 120) }),
		dist   = mkDraw("Text",   { Visible = false, Size = 14, Outline = true, Center = true }),
		bones  = nil,
	}
	pool[p] = o
	return o
end

local function ensureBones(o)
	if o.bones then return o.bones end
	o.bones = {}
	for i = 1, #R15_BONES do
		o.bones[i] = mkDraw("Line", { Visible = false, Thickness = 2 })
	end
	return o.bones
end

local function hidePlayerObjs(o)
	o.box.Visible = false
	o.hpBg.Visible = false
	o.hpFg.Visible = false
	o.tracer.Visible = false
	o.name.Visible = false
	o.role.Visible = false
	o.dist.Visible = false
	if o.bones then
		for i = 1, #o.bones do o.bones[i].Visible = false end
	end
end

for _, p in ipairs(Players:GetPlayers()) do
	if p ~= LP then makePlayerObjs(p) end
end
Players.PlayerAdded:Connect(function(p)
	if p ~= LP then makePlayerObjs(p) end
end)
Players.PlayerRemoving:Connect(function(p)
	local o = pool[p]
	if o then hidePlayerObjs(o) end
end)

-- lazy pools, only built when the feature is first switched on
local WORLD_MAX = 40
local worldTexts = {}
local function ensureWorldTexts()
	for i = #worldTexts + 1, WORLD_MAX do
		worldTexts[i] = mkDraw("Text", { Visible = false, Size = 14, Outline = true, Center = true })
	end
end

local CAR_MAX = 12
local carTexts = {}
local function ensureCarTexts()
	for i = #carTexts + 1, CAR_MAX do
		carTexts[i] = mkDraw("Text", { Visible = false, Size = 14, Outline = true, Center = true })
	end
end

local fovCircle = mkDraw("Circle", {
	Visible = false, Thickness = 1, Filled = false,
	Color = Color3.fromRGB(255, 255, 255), Transparency = 0.6,
})

local crossLines = {}
for i = 1, 4 do
	crossLines[i] = mkDraw("Line", { Visible = false, Thickness = 1, Color = Color3.new(1, 1, 1) })
end

--// world gather
local KIND_TOGGLE = {
	loot      = "wLoot",
	container = "wContainer",
	door      = "wDoor",
	atm       = "wAtm",
	breakable = "wBreak",
	hide      = "wHide",
	alarm     = "wMarker",
	parking   = "wMarker",
	bollard   = "wMarker",
	sign      = "wMarker",
}

local worldCache = {}

local function refreshWorld()
	local out = {}
	local root = workspace:FindFirstChild("LootyMap")
	local inter = root and root:FindFirstChild("RRInteract")
	if not inter then
		worldCache = out
		return
	end
	local origin = LP.Character and LP.Character:FindFirstChild("HumanoidRootPart")
	local op = origin and origin.Position or Vector3.zero
	for _, m in ipairs(inter:GetDescendants()) do
		local kind = m:GetAttribute("Kind")
		if kind and KIND_TOGGLE[kind] and CFG[KIND_TOGGLE[kind]] then
			local pos
			if m:IsA("Model") then
				local ok, cf = pcall(function() return m:GetBoundingBox() end)
				if ok and cf then pos = cf.Position end
			elseif m:IsA("BasePart") then
				pos = m.Position
			end
			if pos then
				local d = (pos - op).Magnitude
				if d <= CFG.wDist then
					table.insert(out, { pos = pos, dist = d, kind = kind, name = m.Name })
				end
			end
		end
	end
	table.sort(out, function(a, b) return a.dist < b.dist end)
	while #out > WORLD_MAX do table.remove(out) end
	worldCache = out
end

local function gatherCars()
	local out = {}
	local cars = workspace:FindFirstChild("Cars")
	if not cars then return out end
	for _, c in ipairs(cars:GetChildren()) do
		local chassis = c:FindFirstChild("Chassis")
		if chassis and chassis:IsA("BasePart") then
			local driver = "none"
			local seat = chassis:FindFirstChildWhichIsA("VehicleSeat", true)
			if seat and seat.Occupant then
				local plr = Players:GetPlayerFromCharacter(seat.Occupant.Parent)
				if plr then driver = plr.Name end
			end
			table.insert(out, { pos = chassis.Position, name = c.Name, driver = driver })
		end
	end
	while #out > CAR_MAX do table.remove(out) end
	return out
end

--// -------------------------------------------------------------- triggerbot
-- One question per frame: is the crosshair on a target my bullet can reach.
--
-- That answer has to come from the machinery the bullet uses, because this game
-- does not resolve car hits with a plain raycast. CombatClient casts the pellet,
-- and when it lands on a car it hands the car to RobRushCharacter.CarHit, which
-- asks a narrower question: is an occupant exposed through a gap in the car's
-- own box list. Glass-versus-door is already encoded in there.
--
-- Measured on Workspace.Cars.Spark: Door_FR_Glass, Door_FR, Door_FL, the wheels
-- and the whole visual shell are CanQuery = false, so no ray can reach them
-- anyway. The only solid cover is Chassis and Hull1..Hull12, and CarHit.cast
-- then decides whether the seat behind that shell is exposed. So "ignore car
-- glass" is not a filter invented here - it is the game's own occupant test.
local RRCharHit = require(ReplicatedStorage:WaitForChild("RobRushCharacter"):WaitForChild("CarHit"))

-- a pellet's ray excludes the character and the game's FX folder, and does NOT
-- respect CanCollide: non-collidable parts still stop a bullet, so the trigger
-- has to test the same world the pellet tests
local triggerParams = RaycastParams.new()
triggerParams.FilterType = Enum.RaycastFilterType.Exclude

local lastFilterScan = -1000
local lastTrigger = 0
local fireFn = nil

local function refreshTriggerFilter()
	local nowT = os.clock()
	if nowT - lastFilterScan < 2 then return end
	lastFilterScan = nowT
	local f = {}
	if LP.Character then table.insert(f, LP.Character) end
	local cam0 = workspace.CurrentCamera
	if cam0 then
		for _, name in ipairs({ "RRProps", "RRCargoProps", "RRWeaponVisuals" }) do
			local fx = cam0:FindFirstChild(name)
			if fx then table.insert(f, fx) end
		end
	end
	triggerParams.FilterDescendantsInstances = f
end

local function playerOwning(inst)
	for _, p in ipairs(Players:GetPlayers()) do
		local ch = p.Character
		if ch and inst:IsDescendantOf(ch) then return p end
	end
	return nil
end

-- CombatClient's fire closure does the ammo, the cooldown, the pellet cast and
-- the Combat:FireServer("shoot", ...) itself, so the triggerbot pulls the
-- trigger through the game's own hand. Exactly one function named fire exists
-- in the heap and its source is CombatClient; the source check is there for the
-- day that stops being true.
local function resolveFire()
	local ok, list = pcall(filtergc, "function", { Name = "fire" }, false)
	if not ok then return nil end
	if type(list) == "function" then list = { list } elseif type(list) ~= "table" then return nil end
	for _, f in ipairs(list) do
		if type(f) == "function" then
			local ok2, src = pcall(debug.info, f, "s")
			if ok2 and type(src) == "string" and string.find(src, "CombatClient", 1, true) then
				return f
			end
		end
	end
	return nil
end

local function ensureFire()
	if type(fireFn) == "function" then return true end
	fireFn = resolveFire()
	return fireFn ~= nil
end

-- what the bullet would hit, resolved the way CombatClient resolves it:
-- a direct hit on a player model, or a car hit that CarHit says reaches an
-- occupant. A door panel stops at blockAt and never returns a person.
local function resolveHit(origin, dir, res)
	local direct = playerOwning(res.Instance)
	if direct then return direct, res.Instance end
	if not CFG.triggerGlass then return nil end
	local car, shapes = RRCharHit.carOf(res.Instance)
	if not car or not shapes then return nil end
	local chassis = car:FindFirstChild("Chassis")
	if not chassis or not chassis:IsA("BasePart") then return nil end
	local cf = chassis.CFrame
	local hitPart = nil
	pcall(function()
		local kind, _, ray = RRCharHit.cast(
			car, shapes, cf,
			cf:PointToObjectSpace(origin),
			cf:VectorToObjectSpace(dir),
			CFG.triggerMaxDist,
			LP.Character
		)
		if kind == "person" and ray then hitPart = ray.Instance end
	end)
	if not hitPart then return nil end
	return playerOwning(hitPart), hitPart
end

local function triggerStep(cam)
	refreshTriggerFilter()
	if os.clock() - lastTrigger < CFG.triggerDelay / 1000 then return end
	if not ensureFire() then return end
	local ch = LP.Character
	local hum = ch and ch:FindFirstChildOfClass("Humanoid")
	if not hum or hum.Health <= 0 then return end
	if ch:GetAttribute("RRState") or LP:GetAttribute("RRState") then return end
	local origin = cam.CFrame.Position
	local dir = cam.CFrame.LookVector
	local res = workspace:Raycast(origin, dir * CFG.triggerMaxDist, triggerParams)
	if not res then return end
	local p, part = resolveHit(origin, dir, res)
	if not p or p == LP or not targetAllowed(p) then return end
	if CFG.ignoreDowned and isDowned(p) then return end
	lastTrigger = os.clock()
	local dbg = getgenv().RRDEBUG
	if dbg then
		dbg.triggers = (dbg.triggers or 0) + 1
		dbg.triggerOn = p.Name
		dbg.triggerPart = part.Name
	end
	task.spawn(fireFn, true)
end

--// -------------------------------------------------------------- fast fire
-- fire() reads the weapon entry straight out of RobRushWeapons.Config on every
-- shot: cd = entry.rr.cd or 60 / entry.rpm. The only other gate is a draw-time
-- stamp set inside equip(), not a per-shot one. So the firing rate is a number
-- in a table this client already owns - lower it while the toggle is on, put
-- the original back the moment it goes off, and the game's own fire path does
-- the rest: ammo, pellets, payload, all of it.
local WeaponConfig = require(RS_W:WaitForChild("Config"))
local cdBackup = {}

local function fireSlot()
	if not ensureFire() then return nil end
	for i = 1, 14 do
		local ok, v = pcall(debug.getupvalue, fireFn, i)
		if ok and type(v) == "string" and type(WeaponConfig[v]) == "table" then
			return v
		end
	end
	return nil
end

local function fastCdApply()
	local slot = fireSlot()
	if not slot then return end
	local entry = WeaponConfig[slot]
	if type(entry.rr) ~= "table" then return end
	if cdBackup[entry] == nil then
		cdBackup[entry] = entry.rr.cd == nil and false or entry.rr.cd
	end
	entry.rr.cd = math.clamp(CFG.fastDelay, 20, 400) / 1000
end

local function fastCdRestore()
	for entry, cd in pairs(cdBackup) do
		if type(entry) == "table" and type(entry.rr) == "table" then
			entry.rr.cd = cd or nil
		end
	end
	cdBackup = {}
end

-- handholds for the console: run one trigger step by hand, or ask what the game
-- thinks a given part belongs to
getgenv().RRFAST = { apply = fastCdApply, restore = fastCdRestore, slot = fireSlot }

getgenv().RRTRIGGER = {
	step    = triggerStep,
	ensure  = ensureFire,
	params  = triggerParams,
	fire    = function() return fireFn end,
	carOf   = function(inst) return RRCharHit.carOf(inst) end,
	resolve = resolveHit,
}

--// render
local MAX_RENDER_PLAYERS = 24
local lastWorld = 0
local lastCars = 0
local carsCache = {}

local function render()
	local dbg0 = getgenv().RRDEBUG
	if dbg0 then
		dbg0.frame = (dbg0.frame or 0) + 1
		dbg0.worldFlag = CFG.world
		dbg0.espFlag = CFG.esp
		dbg0.objects = #allDrawings
	end
	local cam = workspace.CurrentCamera
	if not cam then return end
	local vp = cam.ViewportSize

	-- CombatClient sets LocalTransparencyModifier = 1 on every gun part while
	-- seated, so an equipped weapon renders as nothing. RenderStepped runs after
	-- its BindToRenderStep, so clearing the modifier here lands on the same frame.
	-- if either closure went missing (respawn, rejoin race), retry cheaply
	if CFG.carItems and (not CombatGate.reload or not CombatGate.selectSlot) then
		local nowT = os.clock()
		if nowT - carGateRetry > 2 then
			carGateRetry = nowT
			findCombat()
		end
	end

	if CFG.carItems then
		local vis = cam:FindFirstChild("RRWeaponVisuals")
		local own = vis and vis:FindFirstChild(LP.Name)
		if own then
			local ch0 = LP.Character
			local hum0 = ch0 and ch0:FindFirstChildOfClass("Humanoid")
			if hum0 and hum0.SeatPart then
				for _, d in ipairs(own:GetDescendants()) do
					if d:IsA("BasePart") and d.LocalTransparencyModifier > 0 then
						d.LocalTransparencyModifier = 0
					end
				end
			end
		end
	end
	local cx, cy = vp.X / 2, vp.Y / 2

	-- aimbot
	if CFG.aimbot and (not CFG.aimOnRMB or rmbHeld) then
		local t = pickTarget(CFG.aimbotMaxDist)
		if t then
			local pos = cam.CFrame.Position
			local desired = CFrame.lookAt(pos, t.point)
			local a = math.clamp(1 / math.max(CFG.smooth, 1), 0.01, 1)
			cam.CFrame = cam.CFrame:Lerp(desired, a)
		end
	end

	-- triggerbot sits after the aimbot so a rotated camera is what it tests
	if CFG.trigger and (not CFG.triggerRMB or rmbHeld) then
		triggerStep(cam)
	end

	-- fast fire: hold the trigger and let the game's own fire run at our pace
	if CFG.fastFire then
		fastCdApply()
		if lmbHeld then
			local chF = LP.Character
			local humF = chF and chF:FindFirstChildOfClass("Humanoid")
			if humF and humF.Health > 0 and ensureFire() then
				task.spawn(fireFn, true)
			end
		end
	elseif next(cdBackup) then
		fastCdRestore()
	end

	if CFG.aimbot then
		fovCircle.Visible = true
		fovCircle.Position = Vector2.new(cx, cy)
		fovCircle.Radius = CFG.fov
	else
		fovCircle.Visible = false
	end

	for _, l in ipairs(crossLines) do l.Visible = CFG.crosshair end
	if CFG.crosshair then
		local s, g = 4, 9
		crossLines[1].From = Vector2.new(cx - g, cy); crossLines[1].To = Vector2.new(cx - s, cy)
		crossLines[2].From = Vector2.new(cx + s, cy); crossLines[2].To = Vector2.new(cx + g, cy)
		crossLines[3].From = Vector2.new(cx, cy - g); crossLines[3].To = Vector2.new(cx, cy - s)
		crossLines[4].From = Vector2.new(cx, cy + s); crossLines[4].To = Vector2.new(cx, cy + g)
	end

	-- players: nearest first, capped
	local camPos = cam.CFrame.Position
	local list = {}
	for _, p in ipairs(Players:GetPlayers()) do
		if p ~= LP then
			local ch = p.Character
			local hrp = ch and ch:FindFirstChild("HumanoidRootPart")
			local hum = ch and ch:FindFirstChildOfClass("Humanoid")
			if ch and hrp and hum and hum.Health > 0 and ch:GetAttribute("RRState") ~= "Dead" then
				local d = (hrp.Position - camPos).Magnitude
				if d <= CFG.espMax then
					table.insert(list, { p = p, ch = ch, hrp = hrp, hum = hum, d = d })
				end
			end
		end
	end
	table.sort(list, function(a, b) return a.d < b.d end)

	for i, e in ipairs(list) do
		local o = pool[e.p]
		if not o then
			o = makePlayerObjs(e.p)
		end
		if i > MAX_RENDER_PLAYERS or not CFG.esp then
			hidePlayerObjs(o)
		else
			local col = colorFor(e.p)
			local ch, hum = e.ch, e.hum

			local pts = {}
			for _, partName in ipairs(R15_PARTS) do
				local part = ch:FindFirstChild(partName)
				if part then
					local sp, on = cam:WorldToViewportPoint(part.Position)
					if on and sp.Z > 0 then
						pts[partName] = Vector2.new(sp.X, sp.Y)
					end
				end
			end

			local minX, minY, maxX, maxY = math.huge, math.huge, -math.huge, -math.huge
			local okBB, bbCF, bbSize = pcall(function() return ch:GetBoundingBox() end)
			if okBB and bbCF and bbSize then
				local half = bbSize * 0.5
				for _, sx in ipairs({ -1, 1 }) do
					for _, sy in ipairs({ -1, 1 }) do
						for _, sz in ipairs({ -1, 1 }) do
							local corner = (bbCF * CFrame.new(half.X * sx, half.Y * sy, half.Z * sz)).Position
							local sp, on = cam:WorldToViewportPoint(corner)
							if on and sp.Z > 0 then
								if sp.X < minX then minX = sp.X end
								if sp.X > maxX then maxX = sp.X end
								if sp.Y < minY then minY = sp.Y end
								if sp.Y > maxY then maxY = sp.Y end
							end
						end
					end
				end
			end

			if minX == math.huge then
				for _, v in pairs(pts) do
					if v.X < minX then minX = v.X end
					if v.X > maxX then maxX = v.X end
					if v.Y < minY then minY = v.Y end
					if v.Y > maxY then maxY = v.Y end
				end
			end

			if minX == math.huge then
				hidePlayerObjs(o)
			else
				local w = math.max(maxX - minX, 8)
				local h = math.max(maxY - minY, 16)
				local x, y = minX, minY
				local cxT = x + w / 2
				local hp = math.floor(hum.Health)
				local maxHp = math.max(hum.MaxHealth, 1)
				local frac = math.clamp(hum.Health / maxHp, 0, 1)

				o.box.Visible = CFG.box
				if CFG.box then
					o.box.Position = Vector2.new(x, y)
					o.box.Size = Vector2.new(w, h)
					o.box.Thickness = 3
					o.box.Color = col
					o.box.Filled = false
				end

				o.hpBg.Visible = CFG.health
				o.hpFg.Visible = CFG.health
				if CFG.health then
					local bx = x - 7
					o.hpBg.Position = Vector2.new(bx, y)
					o.hpBg.Size = Vector2.new(4, h)
					o.hpBg.Transparency = 0
					o.hpFg.Position = Vector2.new(bx, y + h * (1 - frac))
					o.hpFg.Size = Vector2.new(4, math.max(h * frac, 1))
					o.hpFg.Color = Color3.fromRGB(
						math.floor(255 * (1 - frac)),
						math.floor(255 * frac),
						50
					)
					o.hpFg.Transparency = 0
				end

				o.name.Visible = CFG.names
				if CFG.names then
					o.name.Text = e.p.Name
					o.name.Position = Vector2.new(cxT, y - 38)
					o.name.Color = col
				end

				o.role.Visible = CFG.names
				if CFG.names then
					o.role.Text = tostring(roleOf(e.p)) .. "  " .. hp .. "/" .. math.floor(maxHp)
					o.role.Position = Vector2.new(cxT, y - 20)
				end

				o.dist.Visible = CFG.distance
				if CFG.distance then
					o.dist.Text = string.format("%dm", math.floor(e.d))
					o.dist.Position = Vector2.new(cxT, y + h + 2)
					o.dist.Color = col
				end

				-- bones are 14 objects each; only for the nearest few so a full server stays under the Drawing budget
				if CFG.skeleton and i <= 10 then
					local bones = ensureBones(o)
					for bi, pair in ipairs(R15_BONES) do
						local a = pts[pair[1]]
						local b = pts[pair[2]]
						local line = bones[bi]
						if a and b then
							line.Visible = true
							line.From = a
							line.To = b
							line.Color = col
							line.Thickness = 2
						else
							line.Visible = false
						end
					end
				elseif o.bones then
					for bi = 1, #o.bones do o.bones[bi].Visible = false end
				end

				o.tracer.Visible = CFG.tracer
				if CFG.tracer then
					o.tracer.From = Vector2.new(cx, vp.Y)
					o.tracer.To = Vector2.new(cxT, y + h / 2)
					o.tracer.Color = col
					o.tracer.Thickness = 2
				end
			end
		end
	end

	-- hide anyone not in the near list
	for plr, o in pairs(pool) do
		local found = false
		for _, e in ipairs(list) do
			if e.p == plr then found = true break end
		end
		if not found then hidePlayerObjs(o) end
	end

	-- world
	local now = os.clock()
	if CFG.world and now - lastWorld > 2.5 then
		lastWorld = now
		task.spawn(refreshWorld)
	end

	if CFG.world then
		ensureWorldTexts()
		local shown = 0
		for i, t in ipairs(worldTexts) do
			local e = worldCache[i]
			if e then
				local sp, on = cam:WorldToViewportPoint(e.pos)
				if on and sp.Z > 0 then
					shown = shown + 1
					t.Visible = true
					t.Text = string.format("%s  [%s]  %dm", e.name, e.kind, math.floor(e.dist))
					t.Position = Vector2.new(sp.X, sp.Y)
					t.Color = CFG.worldColor
				else
					t.Visible = false
				end
			else
				t.Visible = false
			end
		end
		if dbg0 then
			dbg0.worldShown = shown
			dbg0.worldCached = #worldCache
			dbg0.pool = pool
		end
	else
		for _, t in ipairs(worldTexts) do t.Visible = false end
	end

	-- cars
	if CFG.cars and now - lastCars > 1 then
		lastCars = now
		carsCache = gatherCars()
	end
	if CFG.cars then
		ensureCarTexts()
		for i, t in ipairs(carTexts) do
			local e = carsCache[i]
			if e then
				local sp, on = cam:WorldToViewportPoint(e.pos)
				if on and sp.Z > 0 then
					t.Visible = true
					t.Text = e.driver ~= "none" and (e.name .. " - " .. e.driver) or e.name
					t.Position = Vector2.new(sp.X, sp.Y - 18)
					t.Color = e.driver ~= "none" and Color3.fromRGB(255, 120, 120) or CFG.carColor
				else
					t.Visible = false
				end
			else
				t.Visible = false
			end
		end
	else
		for _, t in ipairs(carTexts) do t.Visible = false end
	end
end


local origLighting = {
	Ambient = Lighting.Ambient,
	OutdoorAmbient = Lighting.OutdoorAmbient,
	Brightness = Lighting.Brightness,
	FogEnd = Lighting.FogEnd,
	ClockTime = Lighting.ClockTime,
}

local function applyFullbright(on)
	if on then
		Lighting.Ambient = Color3.fromRGB(178, 178, 178)
		Lighting.OutdoorAmbient = Color3.fromRGB(178, 178, 178)
		Lighting.Brightness = 2
		Lighting.FogEnd = 100000
		Lighting.ClockTime = 14
	else
		for k, v in pairs(origLighting) do Lighting[k] = v end
	end
end

local function applyFov(on)
	local cam = workspace.CurrentCamera
	if not cam then return end
	cam.FieldOfView = on and CFG.fovValue or 70
end

--// -------------------------------------------------------------------- UI
local MacLib = loadstring(game:HttpGet("https://github.com/biggaboy212/Maclib/releases/latest/download/maclib.txt"))()

local Window = MacLib:Window({
	Title = "ROB RUSH",
	Subtitle = "bench build",
	Size = UDim2.fromOffset(868, 650),
	DragStyle = 1,
	DisabledWindowControls = {},
	ShowUserInfo = false,
	Keybind = Enum.KeyCode.RightControl,
	AcrylicBlur = false,
})

getgenv().RRWINDOW = Window

local Group = Window:TabGroup()
local TabCombat  = Group:Tab({ Name = "Combat" })
local TabVisuals = Group:Tab({ Name = "Players" })
local TabWorld   = Group:Tab({ Name = "World" })
local TabMisc    = Group:Tab({ Name = "Misc" })
local TabExploit = Group:Tab({ Name = "Exploits" })

-- records every flagged element so config load can push values back into the menu
local registry = {}

local function wrapSec(sec)
	local w = {}
	local function pass(name)
		w[name] = function(_, opts, flag)
			local elem = sec[name](sec, opts, flag)
			if flag then registry[flag] = { kind = name, elem = elem } end
			return elem
		end
	end
	for _, n in ipairs({ "Toggle", "Slider", "Dropdown", "Colorpicker", "Button", "Input" }) do
		pass(n)
	end
	w.Header    = function(_, o) return sec:Header(o) end
	w.Paragraph = function(_, o) return sec:Paragraph(o) end
	w.Label     = function(_, o) return sec:Label(o) end
	w.SubLabel  = function(_, o) return sec:SubLabel(o) end
	w.Divider   = function() return sec:Divider() end
	w.Spacer    = function() return sec:Spacer() end
	return w
end

local C_L = wrapSec(TabCombat:Section({ Side = "Left" }))
local C_R = wrapSec(TabCombat:Section({ Side = "Right" }))
local V_L = wrapSec(TabVisuals:Section({ Side = "Left" }))
local V_R = wrapSec(TabVisuals:Section({ Side = "Right" }))
local W_L = wrapSec(TabWorld:Section({ Side = "Left" }))
local W_R = wrapSec(TabWorld:Section({ Side = "Right" }))
local M_L = wrapSec(TabMisc:Section({ Side = "Left" }))
local X_L = wrapSec(TabExploit:Section({ Side = "Left" }))
local X_R = wrapSec(TabExploit:Section({ Side = "Right" }))

--// combat
C_L:Header({ Text = "Aimbot" })

C_L:Toggle({
	Name = "Aimbot",
	Default = false,
	Callback = function(v) CFG.aimbot = v end,
}, "aimbot")

C_L:Toggle({
	Name = "Silent Aim",
	Default = false,
	Callback = function(v)
		CFG.silent = v
		Window:Notify({
			Title = "ROB RUSH",
			Description = v and "Silent aim on - shots redirect to target hitbox" or "Silent aim off",
			Lifetime = 3,
		})
	end,
}, "silentaim")

C_L:Toggle({
	Name = "Aim on Right Click only",
	Default = true,
	Callback = function(v) CFG.aimOnRMB = v end,
}, "aimrmb")

C_L:Slider({
	Name = "Aim FOV",
	Default = 140,
	Minimum = 10,
	Maximum = 800,
	DisplayMethod = "Value",
	Precision = 0,
	Callback = function(v) CFG.fov = v end,
}, "aimfov")

C_L:Slider({
	Name = "Smoothing",
	Default = 4,
	Minimum = 1,
	Maximum = 20,
	DisplayMethod = "Value",
	Precision = 0,
	Callback = function(v) CFG.smooth = v end,
}, "aimsmooth")

C_L:Slider({
	Name = "Aimbot Max Distance",
	Default = 400,
	Minimum = 50,
	Maximum = 2000,
	DisplayMethod = "Value",
	Precision = 0,
	Callback = function(v) CFG.aimbotMaxDist = v end,
}, "aimbotmaxdist")

C_R:Slider({
	Name = "Silent Max Distance",
	Default = 400,
	Minimum = 50,
	Maximum = 1500,
	DisplayMethod = "Value",
	Precision = 0,
	Callback = function(v) CFG.silentMaxDist = v end,
}, "silentmaxdist")

C_L:Dropdown({
	Name = "Target Hitbox",
	Multi = false,
	Required = true,
	Options = { "Head", "Chest", "Belly", "Legs" },
	Default = 2,
	Callback = function(v) CFG.aimPart = v end,
}, "aimpart")

C_R:Header({ Text = "Filters" })

C_R:Dropdown({
	Name = "Target Roles",
	Search = false,
	Multi = true,
	Required = false,
	Options = { "Robber (Criminal)", "Cop (Police)", "Civilian", "Party" },
	Default = { "Robber (Criminal)" },
	Callback = function(sel)
		CFG.targetCriminal = sel["Robber (Criminal)"] == true
		CFG.targetPolice   = sel["Cop (Police)"] == true
		CFG.targetCivilian = sel["Civilian"] == true
		CFG.targetParty    = sel["Party"] == true
	end,
}, "targetroles")

C_R:Toggle({
	Name = "Wall Check",
	Default = false,
	Callback = function(v) CFG.wallCheck = v end,
}, "wallcheck")

C_R:Toggle({
	Name = "Prefer Non-Downed",
	Default = false,
	Callback = function(v) CFG.preferUp = v end,
}, "preferup")

C_R:Toggle({
	Name = "Ignore Downed",
	Default = false,
	Callback = function(v) CFG.ignoreDowned = v end,
}, "ignoredowned")

C_R:Paragraph({
	Header = "Note",
	Body = "Head targets the visual Head part; this game ships no Hitbox_Head, so damage may not register. Chest / Belly / Legs are the real damage zones. Wall Check ignores vehicles.",
})

C_R:Header({ Text = "Triggerbot" })

C_R:Toggle({
	Name = "Triggerbot",
	Default = false,
	Callback = function(v) CFG.trigger = v end,
}, "trigger")

C_R:Toggle({
	Name = "Ignore Car Glass",
	Default = true,
	Callback = function(v) CFG.triggerGlass = v end,
}, "triggerglass")

C_R:Toggle({
	Name = "Only While Aiming (RMB)",
	Default = false,
	Callback = function(v) CFG.triggerRMB = v end,
}, "triggerrmb")

C_R:Slider({
	Name = "Trigger Distance",
	Default = 300,
	Minimum = 25,
	Maximum = 1500,
	DisplayMethod = "Value",
	Precision = 0,
	Callback = function(v) CFG.triggerMaxDist = v end,
}, "triggermax")

C_R:Slider({
	Name = "Trigger Delay (ms)",
	Default = 120,
	Minimum = 0,
	Maximum = 600,
	DisplayMethod = "Value",
	Precision = 0,
	Callback = function(v) CFG.triggerDelay = v end,
}, "triggerdelay")

C_R:Paragraph({
	Header = "Triggerbot",
	Body = "Fires the game's own CombatClient fire closure - ammo, cooldown and the shoot payload all stay real, so a trigger pull is a normal shot. Car cover is resolved through RobRushCharacter.CarHit, the same module the bullet uses: a target exposed through a window is fired on, a door panel or chassis is not. Glass parts in this game are CanQuery = false, so nothing can hit them to begin with. Works while seated.",
})

--// exploits
X_L:Header({ Text = "Weapon" })

X_L:Toggle({
	Name = "No Recoil",
	Default = true,
	Callback = function(v) CFG.noRecoil = v end,
}, "norecoil")

X_L:Toggle({
	Name = "No Spread",
	Default = true,
	Callback = function(v) CFG.noSpread = v end,
}, "nospread")

X_L:Toggle({
	Name = "Fast Fire",
	Default = false,
	Callback = function(v)
		CFG.fastFire = v
		if not v then fastCdRestore() end
	end,
}, "fastfire")

X_L:Slider({
	Name = "Fast Fire Delay (ms)",
	Default = 60,
	Minimum = 20,
	Maximum = 400,
	DisplayMethod = "Value",
	Precision = 0,
	Callback = function(v) CFG.fastDelay = v end,
}, "fastdelay")



X_L:Header({ Text = "Vehicles" })

X_L:Toggle({
	Name = "No Eject Damage",
	Default = true,
	Callback = function(v) CFG.noEject = v end,
}, "noeject")

X_L:Toggle({
	Name = "Use Items In Vehicle",
	Default = true,
	Callback = function(v) CFG.carItems = v end,
}, "caritems")



X_R:Paragraph({
	Header = "How these work",
	Body = "GunFeel.recoilShot, recoilStep, pointKick, kickShot and bodyKick are replaced with no-ops, and computeShot drops the spread cone by returning the aim vector straight. All client-side; reverted on unload.",
})

--// players
V_L:Header({ Text = "ESP" })

V_L:Toggle({
	Name = "Player ESP",
	Default = false,
	Callback = function(v) CFG.esp = v end,
}, "esp")

V_L:Toggle({
	Name = "Skeleton",
	Default = true,
	Callback = function(v) CFG.skeleton = v end,
}, "espbones")

V_L:Toggle({
	Name = "Box",
	Default = true,
	Callback = function(v) CFG.box = v end,
}, "espbox")

V_L:Toggle({
	Name = "Name + Role",
	Default = true,
	Callback = function(v) CFG.names = v end,
}, "espname")

V_L:Toggle({
	Name = "Health Bar",
	Default = true,
	Callback = function(v) CFG.health = v end,
}, "esphealth")

V_L:Toggle({
	Name = "Distance",
	Default = true,
	Callback = function(v) CFG.distance = v end,
}, "espdist")

V_L:Toggle({
	Name = "Tracer",
	Default = false,
	Callback = function(v) CFG.tracer = v end,
}, "esptracer")

V_R:Header({ Text = "Range" })

V_R:Slider({
	Name = "Max Distance",
	Default = 1200,
	Minimum = 100,
	Maximum = 5000,
	DisplayMethod = "Value",
	Precision = 0,
	Callback = function(v) CFG.espMax = v end,
}, "espmax")

V_R:Header({ Text = "Colors" })

V_R:Colorpicker({
	Name = "Robber (Criminal)",
	Default = Color3.fromRGB(255, 70, 70),
	Callback = function(c) CFG.colCriminal = c end,
}, "colcriminal")

V_R:Colorpicker({
	Name = "Cop (Police)",
	Default = Color3.fromRGB(90, 170, 255),
	Callback = function(c) CFG.colPolice = c end,
}, "colpolice")

V_R:Colorpicker({
	Name = "Civilian",
	Default = Color3.fromRGB(235, 235, 235),
	Callback = function(c) CFG.colCivilian = c end,
}, "colcivilian")

V_R:Colorpicker({
	Name = "Party",
	Default = Color3.fromRGB(90, 255, 140),
	Callback = function(c) CFG.colParty = c end,
}, "colparty")

--// world
W_L:Header({ Text = "World ESP" })

W_L:Toggle({
	Name = "World ESP",
	Default = false,
	Callback = function(v) CFG.world = v end,
}, "world")

W_L:Toggle({
	Name = "Loot Nodes",
	Default = true,
	Callback = function(v) CFG.wLoot = v end,
}, "wloot")

W_L:Toggle({
	Name = "Containers",
	Default = true,
	Callback = function(v) CFG.wContainer = v end,
}, "wcontainer")

W_L:Toggle({
	Name = "Doors",
	Default = true,
	Callback = function(v) CFG.wDoor = v end,
}, "wdoor")

W_L:Toggle({
	Name = "ATMs",
	Default = true,
	Callback = function(v) CFG.wAtm = v end,
}, "watm")

W_L:Toggle({
	Name = "Breakables",
	Default = true,
	Callback = function(v) CFG.wBreak = v end,
}, "wbreak")

W_L:Toggle({
	Name = "Hide Spots",
	Default = false,
	Callback = function(v) CFG.wHide = v end,
}, "whide")

W_L:Toggle({
	Name = "Markers (alarms, parking)",
	Default = true,
	Callback = function(v) CFG.wMarker = v end,
}, "wmarker")

W_R:Header({ Text = "Cars" })

W_R:Toggle({
	Name = "Car ESP",
	Default = false,
	Callback = function(v) CFG.cars = v end,
}, "caresp")

W_R:Header({ Text = "Range" })

W_R:Slider({
	Name = "World Distance",
	Default = 900,
	Minimum = 100,
	Maximum = 3000,
	DisplayMethod = "Value",
	Precision = 0,
	Callback = function(v) CFG.wDist = v end,
}, "wdist")

W_R:Colorpicker({
	Name = "World Color",
	Default = Color3.fromRGB(255, 200, 60),
	Callback = function(c) CFG.worldColor = c end,
}, "wcol")

W_R:Colorpicker({
	Name = "Car Color",
	Default = Color3.fromRGB(120, 200, 255),
	Callback = function(c) CFG.carColor = c end,
}, "carcol")

--// misc
M_L:Header({ Text = "Camera" })

M_L:Toggle({
	Name = "FOV Changer",
	Default = false,
	Callback = function(v)
		CFG.fovChanger = v
		applyFov(v)
	end,
}, "fovchanger")

M_L:Slider({
	Name = "Field of View",
	Default = 90,
	Minimum = 40,
	Maximum = 120,
	DisplayMethod = "Value",
	Precision = 0,
	Callback = function(v)
		CFG.fovValue = v
		if CFG.fovChanger then applyFov(true) end
	end,
}, "fovvalue")

M_L:Toggle({
	Name = "Fullbright",
	Default = false,
	Callback = function(v)
		CFG.fullbright = v
		applyFullbright(v)
	end,
}, "fullbright")

M_L:Toggle({
	Name = "Crosshair",
	Default = false,
	Callback = function(v) CFG.crosshair = v end,
}, "crosshair")

M_L:Paragraph({
	Header = "Build",
	Body = "Client-authoritative shooting. Silent aim redirects the game's own computeShot - the payload stays a real raycast. No movement features: no teleport, no noclip, no speed.",
})

--// ----------------------------------------------------------------- config
local HttpService = game:GetService("HttpService")
local CFG_DIR = "RobRush"

local FLAG_TO_CFG = {
	["aimbot"] = "aimbot", ["silentaim"] = "silent", ["aimrmb"] = "aimOnRMB",
	["aimfov"] = "fov", ["aimsmooth"] = "smooth",
	["aimbotmaxdist"] = "aimbotMaxDist", ["silentmaxdist"] = "silentMaxDist",
	["aimpart"] = "aimPart", ["wallcheck"] = "wallCheck",
	["preferup"] = "preferUp", ["ignoredowned"] = "ignoreDowned",
	["norecoil"] = "noRecoil", ["nospread"] = "noSpread",
	["fastfire"] = "fastFire", ["fastdelay"] = "fastDelay",
	["trigger"] = "trigger", ["triggerglass"] = "triggerGlass",
	["triggerrmb"] = "triggerRMB", ["triggermax"] = "triggerMaxDist",
	["triggerdelay"] = "triggerDelay",
	["noeject"] = "noEject",
	["caritems"] = "carItems",
	["esp"] = "esp", ["espbones"] = "skeleton", ["espbox"] = "box",
	["espname"] = "names", ["esphealth"] = "health", ["espdist"] = "distance",
	["esptracer"] = "tracer", ["espmax"] = "espMax",
	["colcriminal"] = "colCriminal", ["colpolice"] = "colPolice",
	["colcivilian"] = "colCivilian", ["colparty"] = "colParty",
	["world"] = "world", ["wloot"] = "wLoot", ["wcontainer"] = "wContainer",
	["wdoor"] = "wDoor", ["watm"] = "wAtm", ["wbreak"] = "wBreak",
	["whide"] = "wHide", ["wmarker"] = "wMarker",
	["caresp"] = "cars", ["wdist"] = "wDist", ["wcol"] = "worldColor",
	["carcol"] = "carColor", ["fovchanger"] = "fovChanger",
	["fovvalue"] = "fovValue", ["fullbright"] = "fullbright",
	["crosshair"] = "crosshair",
}

local function encode(v)
	if typeof(v) == "Color3" then
		return { __type = "Color3", r = v.R, g = v.G, b = v.B }
	elseif type(v) == "table" then
		local t = {}
		for k, val in pairs(v) do t[k] = encode(val) end
		return { __type = "table", data = t }
	end
	return v
end

local function decode(v)
	if type(v) == "table" then
		if v.__type == "Color3" then return Color3.new(v.r, v.g, v.b) end
		if v.__type == "table" then
			local t = {}
			for k, val in pairs(v.data) do t[k] = decode(val) end
			return t
		end
	end
	return v
end

local function readElement(flag)
	local rec = registry[flag]
	if not rec then return nil end
	local e = rec.elem
	if rec.kind == "Toggle" then return e.State
	elseif rec.kind == "Slider" then return e.Value
	elseif rec.kind == "Dropdown" then return e.Value
	elseif rec.kind == "Colorpicker" then return e.Color
	end
	return nil
end

local function writeElement(flag, value)
	local rec = registry[flag]
	if not rec then return end
	pcall(function()
		if rec.kind == "Toggle" then rec.elem:UpdateState(value == true)
		elseif rec.kind == "Slider" then rec.elem:UpdateValue(value)
		elseif rec.kind == "Dropdown" then rec.elem:UpdateSelection(value)
		elseif rec.kind == "Colorpicker" then rec.elem:SetColor(value)
		end
	end)
end

local function ensureDir()
	if not isfolder(CFG_DIR) then makefolder(CFG_DIR) end
end

local function cfgPath(n) return CFG_DIR .. "/" .. n .. ".json" end

local function saveConfig(n)
	if not n or n == "" then return false end
	ensureDir()
	local data = { __mode = "robrush" }
	for flag in pairs(registry) do
		local v = readElement(flag)
		if v ~= nil and FLAG_TO_CFG[flag] ~= nil then data[flag] = encode(v) end
	end
	-- role selection has no scalar CFG key
	data["targetroles"] = encode({
		["Robber (Criminal)"] = CFG.targetCriminal,
		["Cop (Police)"] = CFG.targetPolice,
		["Civilian"] = CFG.targetCivilian,
		["Party"] = CFG.targetParty,
	})
	local ok = pcall(function() writefile(cfgPath(n), HttpService:JSONEncode(data)) end)
	return ok
end

-- values are written into CFG first, then pushed into the UI on the next frame.
-- Maclib element setters run their callback asynchronously, so a deferred UI write
-- always lands after CFG is already correct and can never leave it stale.
local function applyFlag(flag, raw, pending)
	if flag == "targetroles" then
		local t = decode(raw)
		if type(t) == "table" then
			CFG.targetCriminal = t["Robber (Criminal)"] == true
			CFG.targetPolice = t["Cop (Police)"] == true
			CFG.targetCivilian = t["Civilian"] == true
			CFG.targetParty = t["Party"] == true
			local list = {}
			for name, on in pairs(t) do
				if on then table.insert(list, name) end
			end
			table.insert(pending, { flag = flag, value = list })
		end
		return
	end
	local key = FLAG_TO_CFG[flag]
	if key and CFG[key] ~= nil then
		local val = decode(raw)
		if typeof(val) == typeof(CFG[key]) or key:find("^col") then
			CFG[key] = val
			table.insert(pending, { flag = flag, value = val })
		end
	end
end

local function loadConfig(n)
	local path = cfgPath(n)
	if not n or not isfile(path) then return false end
	local ok, data = pcall(function() return HttpService:JSONDecode(readfile(path)) end)
	if not ok or type(data) ~= "table" then return false end
	local pending = {}
	for flag, raw in pairs(data) do
		if flag ~= "__mode" then applyFlag(flag, raw, pending) end
	end
	task.defer(function()
		for _, e in ipairs(pending) do writeElement(e.flag, e.value) end
	end)
	return true
end

local function listConfigs()
	ensureDir()
	local out = {}
	for _, f in ipairs(listfiles(CFG_DIR)) do
		local n = tostring(f):match("([^/\\]+)%.json$")
		if n then table.insert(out, n) end
	end
	table.sort(out)
	return out
end

-- console handle: RRCONFIG.save("name") / .load("name") / .list()
getgenv().RRCONFIG = {
	save = saveConfig,
	overwrite = saveConfig,
	load = loadConfig,
	list = listConfigs,
	path = cfgPath,
	registry = registry,
}

--// join behaviour - read by the auto exec launcher before it runs anything
local JOIN_PTR = CFG_DIR .. "/joinsettings.txt"
local JOIN = { auto = true, minimised = true }

local function readJoin()
	if not isfile(JOIN_PTR) then return end
	local ok, txt = pcall(function() return readfile(JOIN_PTR) end)
	if not ok or type(txt) ~= "string" then return end
	local ok2, data = pcall(function() return HttpService:JSONDecode(txt) end)
	if not ok2 or type(data) ~= "table" then return end
	JOIN.auto = data.auto ~= false
	JOIN.minimised = data.minimised ~= false
end

local function writeJoin()
	ensureDir()
	pcall(function()
		writefile(JOIN_PTR, HttpService:JSONEncode({ auto = JOIN.auto, minimised = JOIN.minimised }))
	end)
end

readJoin()

--// config UI
local TabConfig = Group:Tab({ Name = "Config" })

getgenv().RRTABS = { Combat = TabCombat, Players = TabVisuals, World = TabWorld, Misc = TabMisc, Exploits = TabExploit, Config = TabConfig }

local CF_L = wrapSec(TabConfig:Section({ Side = "Left" }))
local CF_R = wrapSec(TabConfig:Section({ Side = "Right" }))

local configName = ""

local function notify(msg)
	Window:Notify({ Title = "ROB RUSH", Description = msg, Lifetime = 3 })
end

--// autoload pointer - one plain-text file naming the config to load on startup
local AUTO_PTR = CFG_DIR .. "/autoload.txt"

local function getAutoName()
	if not isfile(AUTO_PTR) then return nil end
	local ok, txt = pcall(function() return readfile(AUTO_PTR) end)
	if not ok or type(txt) ~= "string" then return nil end
	txt = txt:match("^%s*(.-)%s*$")
	if txt == "" or not isfile(cfgPath(txt)) then return nil end
	return txt
end

local function setAutoName(n)
	if not n or n == "" or not isfile(cfgPath(n)) then return false end
	ensureDir()
	local ok = pcall(function() writefile(AUTO_PTR, n) end)
	return ok and getAutoName() == n
end

local function clearAutoName()
	if isfile(AUTO_PTR) then pcall(function() delfile(AUTO_PTR) end) end
end

local function currentName()
	if configName ~= "" then return configName end
	return getAutoName() or ""
end

-- selectedCfg is set only by the Saved Configs dropdown, so Overwrite always
-- hits the file you picked, not whatever happens to be typed in the name box
local selectedCfg = nil
local ovLabel = nil

CF_L:Header({ Text = "Save / Load" })

CF_L:Input({
	Name = "Config Name",
	Placeholder = "name...",
	AcceptedCharacters = "All",
	Callback = function(v)
		if v ~= "" then configName = v end
	end,
	onChanged = function(v)
		if v ~= "" then configName = v end
	end,
}, "cfgname")

CF_L:Button({
	Name = "Save",
	Callback = function()
		local n = currentName()
		if n == "" then return notify("No config name") end
		local ok = saveConfig(n)
		notify(ok and ("Saved: " .. n) or "Save failed")
	end,
})

CF_L:Button({
	Name = "Load",
	Callback = function()
		local n = currentName()
		if n == "" then return notify("No config name") end
		local ok = loadConfig(n)
		notify(ok and ("Loaded: " .. n) or "Not found")
	end,
})

CF_L:Button({
	Name = "Delete",
	Callback = function()
		local n = currentName()
		if n == "" then return notify("No config name") end
		local path = cfgPath(n)
		if not isfile(path) then return notify("Not found") end
		pcall(function() delfile(path) end)
		if getAutoName() == n then clearAutoName() end
		notify("Deleted: " .. n)
	end,
})

-- a click in the Saved Configs dropdown is explicit intent, so it outranks
-- whatever name happens to be left in the text box; with nothing selected the
-- box is used, and the label always names the file that will be hit
local function overwriteTarget()
	if selectedCfg and isfile(cfgPath(selectedCfg)) then return selectedCfg end
	local typed = currentName()
	if typed ~= "" and isfile(cfgPath(typed)) then return typed end
	return nil
end

CF_L:Button({
	Name = "Overwrite",
	Callback = function()
		local n = overwriteTarget()
		if not n then return notify("No saved config to overwrite") end
		local ok = saveConfig(n)
		notify(ok and ("Overwrote: " .. n) or "Overwrite failed")
		if ovLabel then ovLabel:UpdateName("Overwrite target: " .. n) end
	end,
})

ovLabel = CF_L:Label({ Text = "Overwrite target: none" })

--// saved configs
local cfgDrop
local autoToggle
local autoLabel

CF_R:Header({ Text = "Saved Configs" })

autoLabel = CF_R:Label({ Text = "Auto Load: off" })

cfgDrop = CF_R:Dropdown({
	Name = "Select",
	Multi = false,
	Required = false,
	Options = listConfigs(),
	Callback = function(v)
		if type(v) ~= "string" or v == "" then return end
		configName = v
		selectedCfg = v
		if ovLabel then ovLabel:UpdateName("Overwrite target: " .. v) end
		-- keep the pointer in step while auto load is armed
		if autoToggle and autoToggle.State then
			if setAutoName(v) then
				autoLabel:UpdateName("Auto Load: " .. v)
			end
		end
	end,
}, "cfgsaved")

CF_R:Button({
	Name = "Refresh List",
	Callback = function()
		local keep = configName
		cfgDrop:ClearOptions()
		cfgDrop:InsertOptions(listConfigs())
		configName = keep
	end,
})

CF_R:Button({
	Name = "Load Selected",
	Callback = function()
		local n = currentName()
		if n == "" then return notify("Nothing selected") end
		local ok = loadConfig(n)
		notify(ok and ("Loaded: " .. n) or "Not found")
	end,
})

autoToggle = CF_R:Toggle({
	Name = "Auto Load on Start",
	Default = getAutoName() ~= nil,
	Callback = function(on)
		if not autoLabel then return end
		if on then
			local n = currentName()
			if n == "" or not isfile(cfgPath(n)) then
				notify("Pick a saved config first")
				pcall(function() autoToggle:UpdateState(false) end)
				autoLabel:UpdateName("Auto Load: off")
				return
			end
			if setAutoName(n) then
				autoLabel:UpdateName("Auto Load: " .. n)
				notify("Auto Load armed: " .. n)
			else
				notify("Could not write pointer")
			end
		else
			clearAutoName()
			autoLabel:UpdateName("Auto Load: off")
		end
	end,
}, "autoenabled")

CF_R:Button({
	Name = "Clear Auto Load",
	Callback = function()
		clearAutoName()
		pcall(function() autoToggle:UpdateState(false) end)
		autoLabel:UpdateName("Auto Load: off")
		notify("Auto Load cleared")
	end,
})

CF_R:Paragraph({
	Header = "Storage",
	Body = "Configs are plain JSON in the RobRush folder. The auto load target is a separate pointer file, so re-saving that config updates what loads next time.",
})

CF_L:Header({ Text = "On Join" })

CF_L:Toggle({
	Name = "Auto Start on Join",
	Default = JOIN.auto,
	Callback = function(on)
		JOIN.auto = on
		writeJoin()
		notify(on and "Auto start on" or "Auto start off - launcher will skip")
	end,
}, "joinauto")

CF_L:Toggle({
	Name = "Start Minimised",
	Default = JOIN.minimised,
	Callback = function(on)
		JOIN.minimised = on
		writeJoin()
		notify(on and "Window stays closed on join" or "Window opens on join")
	end,
}, "joinmin")

CF_R:Paragraph({
	Header = "Auto Exec",
	Body = "Launched from Real/AutoExec/ROB_RUSH.luau. With both toggles on: settings apply, window stays shut, Right Ctrl opens it. Auto Start off makes the launcher exit before running anything. Run the script by hand and the window always opens.",
})

-- console handles for the pointer
getgenv().RRCONFIG.join = JOIN
getgenv().RRCONFIG.writeJoin = writeJoin
getgenv().RRCONFIG.getAuto = getAutoName
getgenv().RRCONFIG.setAuto = setAutoName
getgenv().RRCONFIG.clearAuto = clearAutoName

--// startup autoload
task.spawn(function()
	local n = getAutoName()
	if n then
		autoLabel:UpdateName("Auto Load: " .. n)
		if loadConfig(n) then
			Window:Notify({ Title = "ROB RUSH", Description = "Auto loaded: " .. n, Lifetime = 4 })
		end
	elseif isfile(cfgPath("autoload")) then
		-- legacy: a config literally named "autoload"
		if loadConfig("autoload") then
			Window:Notify({ Title = "ROB RUSH", Description = "Auto loaded: autoload", Lifetime = 4 })
		end
	end
end)

-- launched by the auto exec stub: settings apply, window stays shut until you press the keybind
if getgenv().RR_AUTOSTART and JOIN.minimised then
	Window:SetState(false)
end

TabCombat:Select()

--// --------------------------------------------------------------- run loop
local renderConn = RunService.RenderStepped:Connect(function()
	if getgenv().RR_GEN ~= GEN then
		renderConn:Disconnect()
		task.defer(function() pcall(function() Window:Unload() end) end)
		return
	end
	local ok, err = pcall(render)
	if not ok then
		local d = getgenv().RRDEBUG
		if d then
			d.err = tostring(err)
			d.errCount = (d.errCount or 0) + 1
		end
	end
end)

--// ---------------------------------------------------------------- cleanup
local cleaned = false

local function cleanup()
	if cleaned then return end
	cleaned = true
	if renderConn then renderConn:Disconnect() end
	GunFeel.computeShot = origComputeShot
	GunFeel.recoilShot  = origRecoilShot
	GunFeel.recoilStep  = origRecoilStep
	GunFeel.pointKick   = origPointKick
	GunFeel.kickShot    = origKickShot
	GunFeel.bodyKick    = origBodyKick
	if carHpConn then carHpConn:Disconnect() end
	if carInputConn then carInputConn:Disconnect() end
	if fastCdRestore then pcall(fastCdRestore) end
	if carHookOn and prevNamecall then
		pcall(function() hookmetamethod(game, "__namecall", prevNamecall) end)
	end
	for k, v in pairs(origLighting) do Lighting[k] = v end
	local cam = workspace.CurrentCamera
	if cam then cam.FieldOfView = 70 end
	for _, d in ipairs(allDrawings) do
		pcall(function() d:Remove() end)
	end
	allDrawings = {}
	pool = {}
	if getgenv().RRCHEAT == CFG then
		getgenv().RRCHEAT = nil
	end
	-- deferred: Maclib's Unload yields, and cleanup can run from inside a reload
	-- where yielding would stall the teardown
	task.spawn(function() pcall(function() Window:Unload() end) end)
	getgenv().RRCONFIG = nil
	getgenv().RRTABS = nil
end

-- the next run (auto exec, re-execute, whatever) calls this before building
getgenv().RR_UNLOAD = cleanup

Window.onUnloaded(cleanup)

local env = (getfenv and getfenv(1)) or _G
local ST = env.STATE
if type(ST) == "table" and ST.onCleanup then
	ST.onCleanup(cleanup)
end

Window:Notify({
	Title = "ROB RUSH",
	Description = "Loaded. Right Ctrl to toggle menu.",
	Lifetime = 4,
})
