--!strict
--[[
	Orca Standalone (Reworked without Roact/Rodux)
	Original Author: 0866 (MIT)
	Rework:
	  - Single standalone LocalScript (readable, no Roact/Rodux/RuntimeLib bundle)
	  - Exact visual layout, animations, springs, acrylic blur, and all 6 themes
	  - Editable TextBoxes on Flight, WalkSpeed, and Jump values (click value to type, drag to slide)
	  - Removed Refresh and Godmode features
	  - Reworked Flight: yaw-only upright root orientation + 3D camera-vector flight +
	    PlatformStand & velocity/angular clamping to prevent lazy-upright pitch fighting
	  - Works both in Roblox Studio (StarterPlayerScripts) and script executors
]]

--------------------------------------------------------------------------------
-- Services & Environment Detection
--------------------------------------------------------------------------------
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local ContextActionService = game:GetService("ContextActionService")
local TextService = game:GetService("TextService")
local HttpService = game:GetService("HttpService")
local TeleportService = game:GetService("TeleportService")
local Lighting = game:GetService("Lighting")
local Workspace = game:GetService("Workspace")

local LocalPlayer = Players.LocalPlayer
while not LocalPlayer do
	Players:GetPropertyChangedSignal("LocalPlayer"):Wait()
	LocalPlayer = Players.LocalPlayer
end

local IS_STUDIO = RunService:IsStudio()
local VERSION_TAG = "1.1.1-standalone"

local env: any = (getgenv and getgenv()) or _G
if env._ORCA_STANDALONE_LOADED then
	warn("[Orca] Standalone instance is already loaded.")
	return
end
env._ORCA_STANDALONE_LOADED = true

--------------------------------------------------------------------------------
-- Cleanup Registry
--------------------------------------------------------------------------------
local Connections: { RBXScriptConnection } = {}
local CreatedInstances: { Instance } = {}

local function trackConn(conn: RBXScriptConnection): RBXScriptConnection
	table.insert(Connections, conn)
	return conn
end

local function trackInst<T>(inst: T): T
	table.insert(CreatedInstances, inst :: any)
	return inst
end

--------------------------------------------------------------------------------
-- Math, Color, UDim2 & Utility Helpers
--------------------------------------------------------------------------------
local function px(x: number, y: number): UDim2
	return UDim2.new(0, x, 0, y)
end

local function scale(x: number, y: number): UDim2
	return UDim2.new(x, 0, y, 0)
end

local function mapNumber(v: number, inMin: number, inMax: number, outMin: number, outMax: number): number
	return outMin + (v - inMin) * (outMax - outMin) / (inMax - inMin)
end

local function lerpNumber(a: number, b: number, t: number): number
	return a + (b - a) * t
end

local function hex(str: string): Color3
	local clean = str:gsub("#", "0x", 1)
	local num = tonumber(clean) or 0
	return Color3.fromRGB(
		math.floor(num / 65536) % 256,
		math.floor(num / 256) % 256,
		num % 256
	)
end

local function getLuminance(color: Color3 | ColorSequence): number
	local c: Color3
	if typeof(color) == "ColorSequence" then
		c = (color :: ColorSequence).Keypoints[1].Value
	else
		c = color :: Color3
	end
	return c.R * 0.2126 + c.G * 0.7152 + c.B * 0.0722
end

local function getColorInSequence(seq: ColorSequence, alpha: number): Color3
	alpha = math.clamp(alpha, 0, 1)
	local keypoints = seq.Keypoints
	local idx = math.floor(alpha * (#keypoints - 1))
	local nextIdx = math.min(idx + 1, #keypoints - 1)
	local k1 = keypoints[idx + 1] or keypoints[1]
	local k2 = keypoints[nextIdx + 1] or k1
	local localAlpha = alpha * (#keypoints - 1) - idx
	return k1.Value:Lerp(k2.Value, math.clamp(localAlpha, 0, 1))
end

local function applyUDim2(parentSize: Vector2, udim: UDim2, scaleFactor: number?): Vector2
	local sf = scaleFactor or 1
	return Vector2.new(
		udim.X.Offset + (udim.X.Scale / sf) * parentSize.X,
		udim.Y.Offset + (udim.Y.Scale / sf) * parentSize.Y
	)
end

local function httpGet(url: string): string
	if IS_STUDIO then
		return HttpService:GetAsync(url)
	end
	local fn = (game :: any).HttpGetAsync
	if type(fn) == "function" then
		return (game :: any):HttpGetAsync(url)
	end
	local req = (syn and syn.request) or (request) or (http_request)
	if req then
		local res = req({ Url = url, Method = "GET" })
		return res.Body
	end
	error("No HTTP GET method available in this environment")
end

--------------------------------------------------------------------------------
-- Analytical Spring & Linear Animation Engine (Flipper-equivalent)
--------------------------------------------------------------------------------
local SpringSolver = {}
SpringSolver.__index = SpringSolver

function SpringSolver.new(target: number, options: { frequency: number?, dampingRatio: number? }?)
	local opts = options or {}
	return setmetatable({
		_target = target,
		_frequency = opts.frequency or 4,
		_dampingRatio = opts.dampingRatio or 1,
	}, SpringSolver)
end

function SpringSolver:step(state: { value: number, velocity: number }, dt: number)
	local d = self._dampingRatio
	local f = self._frequency * 2 * math.pi
	local g = self._target
	local p0 = state.value
	local v0 = state.velocity or 0
	local offset = p0 - g
	local decay = math.exp(-d * f * dt)
	local p1: number
	local v1: number

	if d == 1 then
		p1 = (offset * (1 + f * dt) + v0 * dt) * decay + g
		v1 = (v0 * (1 - f * dt) - offset * (f * f * dt)) * decay
	elseif d < 1 then
		local c = math.sqrt(1 - d * d)
		local i = math.cos(f * c * dt)
		local j = math.sin(f * c * dt)
		local z = (c > 1e-4) and (j / c) or (dt * f)
		local y = (f * c > 1e-4) and (j / (f * c)) or dt
		p1 = (offset * (i + d * z) + v0 * y) * decay + g
		v1 = (v0 * (i - z * d) - offset * (z * f)) * decay
	else
		local c = math.sqrt(d * d - 1)
		local r1 = -f * (d - c)
		local r2 = -f * (d + c)
		local co2 = (v0 - offset * r1) / (2 * f * c)
		local co1 = offset - co2
		local e1 = co1 * math.exp(r1 * dt)
		local e2 = co2 * math.exp(r2 * dt)
		p1 = e1 + e2 + g
		v1 = e1 * r1 + e2 * r2
	end

	local complete = math.abs(v1) < 0.001 and math.abs(p1 - g) < 0.001
	return {
		complete = complete,
		value = complete and g or p1,
		velocity = complete and 0 or v1,
	}
end

local ActiveAnimations: { [any]: boolean } = {}

local function createSpringAnimator(initial: any, onStep: (val: any) -> ())
	local anim = {
		_onStep = onStep,
		_active = false,
		_kind = typeof(initial),
		_solvers = {} :: { any },
		_states = {} :: { { value: number, velocity: number } },
		_current = initial,
	}

	local function toNumbers(v: any): { number }
		local t = typeof(v)
		if t == "number" then
			return { v }
		elseif t == "Color3" then
			return { v.R, v.G, v.B }
		elseif t == "UDim" then
			return { v.Scale, v.Offset }
		elseif t == "UDim2" then
			return { v.X.Scale, v.X.Offset, v.Y.Scale, v.Y.Offset }
		elseif t == "Vector2" then
			return { v.X, v.Y }
		end
		error("Unsupported spring type: " .. t)
	end

	local function fromNumbers(nums: { number }): any
		local t = anim._kind
		if t == "number" then
			return nums[1]
		elseif t == "Color3" then
			return Color3.new(
				math.clamp(nums[1], 0, 1),
				math.clamp(nums[2], 0, 1),
				math.clamp(nums[3], 0, 1)
			)
		elseif t == "UDim" then
			return UDim.new(nums[1], math.round(nums[2]))
		elseif t == "UDim2" then
			return UDim2.new(nums[1], math.round(nums[2]), nums[3], math.round(nums[4]))
		elseif t == "Vector2" then
			return Vector2.new(nums[1], nums[2])
		end
		return nums[1]
	end

	for idx, num in ipairs(toNumbers(initial)) do
		anim._states[idx] = { value = num, velocity = 0 }
		anim._solvers[idx] = SpringSolver.new(num)
	end

	function anim:setGoal(target: any, options: { frequency: number?, dampingRatio: number? }?)
		local nums = toNumbers(target)
		for idx, num in ipairs(nums) do
			anim._solvers[idx] = SpringSolver.new(num, options)
		end
		anim._active = true
		ActiveAnimations[anim] = true
	end

	function anim:setImmediate(target: any)
		local nums = toNumbers(target)
		for idx, num in ipairs(nums) do
			anim._states[idx] = { value = num, velocity = 0 }
			anim._solvers[idx] = SpringSolver.new(num)
		end
		anim._active = false
		ActiveAnimations[anim] = nil
		anim._current = target
		anim._onStep(target)
	end

	function anim:getValue(): any
		return anim._current
	end

	function anim:step(dt: number)
		if not anim._active then
			return
		end
		local allComplete = true
		local outNums = table.create(#anim._states)
		for idx, state in ipairs(anim._states) do
			local nextState = anim._solvers[idx]:step(state, dt)
			anim._states[idx] = nextState
			outNums[idx] = nextState.value
			if not nextState.complete then
				allComplete = false
			end
		end
		local val = fromNumbers(outNums)
		anim._current = val
		anim._onStep(val)
		if allComplete then
			anim._active = false
			ActiveAnimations[anim] = nil
		end
	end

	onStep(initial)
	return anim
end

trackConn(RunService.RenderStepped:Connect(function(dt)
	local clampedDt = math.min(dt, 0.05)
	for anim in pairs(table.clone(ActiveAnimations)) do
		anim:step(clampedDt)
	end
end))

--------------------------------------------------------------------------------
-- Themes (All 6 Original Orca Themes)
--------------------------------------------------------------------------------
local function cloneTable(t: any): any
	if type(t) ~= "table" then
		return t
	end
	local copy = {}
	for k, v in pairs(t) do
		copy[k] = cloneTable(v)
	end
	return copy
end

local Themes: { any } = {}
do
	local darkTheme: any = {
		name = "Dark theme",
		preview = {
			foreground = { color = ColorSequence.new(hex("#ffffff")) },
			background = { color = ColorSequence.new(hex("#232428")) },
			accent = {
				color = ColorSequence.new({
					ColorSequenceKeypoint.new(0, hex("#F6BD29")),
					ColorSequenceKeypoint.new(0.5, hex("#F64229")),
					ColorSequenceKeypoint.new(1, hex("#9029F6")),
				}),
				rotation = 25,
			},
		},
		navbar = {
			outlined = true,
			acrylic = false,
			foreground = hex("#ffffff"),
			background = hex("#232428"),
			transparency = 0,
			accentGradient = {
				color = ColorSequence.new({
					ColorSequenceKeypoint.new(0, hex("#f629c6")),
					ColorSequenceKeypoint.new(0.25, hex("#F64229")),
					ColorSequenceKeypoint.new(0.5, hex("#ffd42a")),
					ColorSequenceKeypoint.new(0.75, hex("#37CC95")),
					ColorSequenceKeypoint.new(1, hex("#3789cc")),
				}),
			},
			dropshadow = hex("#232428"),
			dropshadowTransparency = 0.3,
			glowTransparency = 0,
		},
		clock = {
			outlined = true,
			acrylic = false,
			foreground = hex("#ffffff"),
			background = hex("#232428"),
			transparency = 0,
			dropshadow = hex("#232428"),
			dropshadowTransparency = 0.3,
		},
		home = {
			title = {
				outlined = true,
				acrylic = false,
				foreground = hex("#ffffff"),
				background = hex("#ffffff"),
				backgroundGradient = {
					color = ColorSequence.new({
						ColorSequenceKeypoint.new(0, hex("#F6BD29")),
						ColorSequenceKeypoint.new(0.5, hex("#F64229")),
						ColorSequenceKeypoint.new(1, hex("#9029F6")),
					}),
					rotation = 25,
				},
				transparency = 0,
				dropshadow = hex("#ffffff"),
				dropshadowGradient = {
					color = ColorSequence.new({
						ColorSequenceKeypoint.new(0, hex("#F6BD29")),
						ColorSequenceKeypoint.new(0.5, hex("#F64229")),
						ColorSequenceKeypoint.new(1, hex("#9029F6")),
					}),
					rotation = 25,
				},
				dropshadowTransparency = 0.3,
			},
			profile = {
				outlined = true,
				acrylic = false,
				foreground = hex("#ffffff"),
				background = hex("#232428"),
				transparency = 0,
				dropshadow = hex("#232428"),
				dropshadowTransparency = 0.3,
				avatar = {
					background = hex("#1B1C20"),
					gradient = {
						color = ColorSequence.new({
							ColorSequenceKeypoint.new(0, hex("#F6BD29")),
							ColorSequenceKeypoint.new(0.5, hex("#F64229")),
							ColorSequenceKeypoint.new(1, hex("#9029F6")),
						}),
						rotation = 25,
					},
					transparency = 0,
				},
				button = {
					outlined = true,
					foreground = hex("#ffffff"),
					foregroundTransparency = 0.5,
					background = hex("#1B1C20"),
					backgroundTransparency = 0,
				},
				slider = {
					outlined = true,
					foreground = hex("#ffffff"),
					foregroundTransparency = 0,
					background = hex("#1B1C20"),
					backgroundTransparency = 0,
					indicatorTransparency = 0,
				},
				highlight = {
					flight = hex("#a22df0"),
					walkSpeed = hex("#EC423D"),
					jumpHeight = hex("#37CC95"),
					ghost = hex("#FF4040"),
					freecam = hex("#37CC95"),
				},
			},
			server = {
				outlined = true,
				acrylic = false,
				foreground = hex("#ffffff"),
				background = hex("#37CC95"),
				transparency = 0,
				dropshadow = hex("#37CC95"),
				dropshadowTransparency = 0.3,
				rejoinButton = {
					outlined = true,
					foreground = hex("#ffffff"),
					background = hex("#37CC95"),
					accent = hex("#232428"),
					foregroundTransparency = 0,
					backgroundTransparency = 0,
				},
				switchButton = {
					outlined = true,
					foreground = hex("#ffffff"),
					background = hex("#37CC95"),
					accent = hex("#232428"),
					foregroundTransparency = 0,
					backgroundTransparency = 0,
				},
			},
			friendActivity = {
				outlined = true,
				acrylic = false,
				foreground = hex("#ffffff"),
				background = hex("#232428"),
				transparency = 0,
				dropshadow = hex("#232428"),
				dropshadowTransparency = 0.3,
				friendButton = {
					outlined = true,
					accent = hex("#37CC95"),
					foreground = hex("#ffffff"),
					foregroundTransparency = 0,
					background = hex("#1B1C20"),
					backgroundTransparency = 0,
					dropshadow = hex("#000000"),
					dropshadowTransparency = 0.4,
					glowTransparency = 0.6,
				},
			},
		},
		apps = {
			players = {
				outlined = true,
				acrylic = false,
				foreground = hex("#ffffff"),
				background = hex("#232428"),
				transparency = 0,
				dropshadow = hex("#232428"),
				dropshadowTransparency = 0.3,
				avatar = {
					background = hex("#1B1C20"),
					gradient = {
						color = ColorSequence.new({
							ColorSequenceKeypoint.new(0, hex("#37CC95")),
							ColorSequenceKeypoint.new(1, hex("#37CC95")),
						}),
						rotation = 25,
					},
					transparency = 0,
				},
				button = {
					outlined = true,
					foreground = hex("#ffffff"),
					foregroundTransparency = 0.5,
					background = hex("#1B1C20"),
					backgroundTransparency = 0,
				},
				highlight = {
					teleport = hex("#37CC95"),
					hide = hex("#f09c2d"),
					kill = hex("#EC423D"),
					spectate = hex("#a22df0"),
				},
				playerButton = {
					outlined = true,
					accent = hex("#37CC95"),
					foreground = hex("#ffffff"),
					foregroundTransparency = 0.5,
					background = hex("#1B1C20"),
					backgroundTransparency = 0,
					dropshadow = hex("#000000"),
					dropshadowTransparency = 0.5,
					glowTransparency = 0.2,
				},
			},
		},
		options = {
			themes = {
				outlined = true,
				acrylic = false,
				foreground = hex("#ffffff"),
				background = hex("#232428"),
				transparency = 0,
				dropshadow = hex("#232428"),
				dropshadowTransparency = 0.3,
				themeButton = {
					outlined = true,
					accent = hex("#37a4cc"),
					foreground = hex("#ffffff"),
					foregroundTransparency = 0.5,
					background = hex("#1B1C20"),
					backgroundTransparency = 0,
					dropshadow = hex("#000000"),
					dropshadowTransparency = 0.5,
					glowTransparency = 0.2,
				},
			},
			shortcuts = {
				outlined = true,
				acrylic = false,
				foreground = hex("#ffffff"),
				background = hex("#232428"),
				transparency = 0,
				dropshadow = hex("#232428"),
				dropshadowTransparency = 0.3,
				shortcutButton = {
					outlined = true,
					accent = hex("#37CC95"),
					foreground = hex("#ffffff"),
					foregroundTransparency = 0.5,
					background = hex("#1B1C20"),
					backgroundTransparency = 0,
					dropshadow = hex("#000000"),
					dropshadowTransparency = 0.5,
					glowTransparency = 0.2,
				},
			},
			config = {
				outlined = true,
				acrylic = false,
				foreground = hex("#ffffff"),
				background = hex("#232428"),
				transparency = 0,
				dropshadow = hex("#232428"),
				dropshadowTransparency = 0.3,
				configButton = {
					outlined = true,
					accent = hex("#37CC95"),
					foreground = hex("#ffffff"),
					foregroundTransparency = 0.5,
					background = hex("#1B1C20"),
					backgroundTransparency = 0,
					dropshadow = hex("#000000"),
					dropshadowTransparency = 0.5,
					glowTransparency = 0.2,
				},
			},
		},
	}

	-- Sorbet (Default)
	local sorbet = cloneTable(darkTheme)
	do
		local cPink = hex("#C6428E")
		local cBlue = hex("#484fd7")
		local cPurple = hex("#9a3fe5")
		local grad = ColorSequence.new({
			ColorSequenceKeypoint.new(0, cPink),
			ColorSequenceKeypoint.new(0.5, cPurple),
			ColorSequenceKeypoint.new(1, cBlue),
		})
		local bg = hex("#181818")
		local bg2 = hex("#242424")
		local cardBase = {
			acrylic = false,
			outlined = false,
			foreground = hex("#ffffff"),
			background = bg,
			backgroundGradient = nil,
			transparency = 0,
			dropshadow = bg,
			dropshadowTransparency = 0.3,
		}
		sorbet.name = "Sorbet"
		sorbet.preview = {
			foreground = { color = ColorSequence.new(hex("#ffffff")) },
			background = { color = ColorSequence.new(bg) },
			accent = { color = grad },
		}
		sorbet.navbar.outlined = false
		sorbet.navbar.background = bg
		sorbet.navbar.dropshadow = bg
		sorbet.navbar.accentGradient = { color = grad }
		sorbet.clock.outlined = false
		sorbet.clock.background = bg
		sorbet.clock.dropshadow = bg

		sorbet.home.title = cloneTable(cardBase)
		sorbet.home.title.background = hex("#ffffff")
		sorbet.home.title.backgroundGradient = { color = grad, rotation = 30 }
		sorbet.home.title.dropshadow = hex("#ffffff")
		sorbet.home.title.dropshadowGradient = { color = grad, rotation = 30 }

		for k, v in pairs(cardBase) do sorbet.home.profile[k] = v end
		sorbet.home.profile.avatar.background = bg2
		sorbet.home.profile.avatar.transparency = 0
		sorbet.home.profile.avatar.gradient = { color = grad, rotation = 45 }
		sorbet.home.profile.highlight = {
			flight = cPink,
			walkSpeed = cPurple,
			jumpHeight = cBlue,
			ghost = cBlue,
			freecam = cBlue,
		}
		sorbet.home.profile.slider.outlined = false
		sorbet.home.profile.slider.foreground = hex("#ffffff")
		sorbet.home.profile.slider.background = bg2
		sorbet.home.profile.button.outlined = false
		sorbet.home.profile.button.foreground = hex("#ffffff")
		sorbet.home.profile.button.background = bg2

		for k, v in pairs(cardBase) do sorbet.home.server[k] = v end
		sorbet.home.server.rejoinButton.outlined = false
		sorbet.home.server.rejoinButton.foreground = hex("#ffffff")
		sorbet.home.server.rejoinButton.background = bg2
		sorbet.home.server.rejoinButton.foregroundTransparency = 0.5
		sorbet.home.server.rejoinButton.accent = cPink
		sorbet.home.server.switchButton.outlined = false
		sorbet.home.server.switchButton.foreground = hex("#ffffff")
		sorbet.home.server.switchButton.background = bg2
		sorbet.home.server.switchButton.foregroundTransparency = 0.5
		sorbet.home.server.switchButton.accent = cBlue

		for k, v in pairs(cardBase) do sorbet.home.friendActivity[k] = v end
		sorbet.home.friendActivity.friendButton.outlined = false
		sorbet.home.friendActivity.friendButton.foreground = hex("#ffffff")
		sorbet.home.friendActivity.friendButton.background = bg2

		for k, v in pairs(cardBase) do sorbet.apps.players[k] = v end
		sorbet.apps.players.highlight = { teleport = cPink, hide = cBlue, kill = cPink, spectate = cBlue }
		sorbet.apps.players.avatar.background = bg2
		sorbet.apps.players.avatar.transparency = 0
		sorbet.apps.players.avatar.gradient = { color = grad, rotation = 45 }
		sorbet.apps.players.button.outlined = false
		sorbet.apps.players.button.foreground = hex("#ffffff")
		sorbet.apps.players.button.background = bg2
		sorbet.apps.players.playerButton.outlined = false
		sorbet.apps.players.playerButton.foreground = hex("#ffffff")
		sorbet.apps.players.playerButton.background = bg2
		sorbet.apps.players.playerButton.dropshadow = bg2
		sorbet.apps.players.playerButton.accent = cBlue

		for k, v in pairs(cardBase) do
			sorbet.options.config[k] = v
			sorbet.options.shortcuts[k] = v
			sorbet.options.themes[k] = v
		end
		sorbet.options.config.configButton.outlined = false
		sorbet.options.config.configButton.foreground = hex("#ffffff")
		sorbet.options.config.configButton.background = bg2
		sorbet.options.config.configButton.dropshadow = bg2
		sorbet.options.config.configButton.accent = cPink

		sorbet.options.shortcuts.shortcutButton.outlined = false
		sorbet.options.shortcuts.shortcutButton.foreground = hex("#ffffff")
		sorbet.options.shortcuts.shortcutButton.background = bg2
		sorbet.options.shortcuts.shortcutButton.dropshadow = bg2
		sorbet.options.shortcuts.shortcutButton.accent = cPurple

		sorbet.options.themes.themeButton.outlined = false
		sorbet.options.themes.themeButton.foreground = hex("#ffffff")
		sorbet.options.themes.themeButton.background = bg2
		sorbet.options.themes.themeButton.dropshadow = bg2
		sorbet.options.themes.themeButton.accent = cBlue
	end

	-- Light theme
	local lightTheme = cloneTable(darkTheme)
	do
		lightTheme.name = "Light theme"
		lightTheme.preview = {
			foreground = { color = ColorSequence.new(hex("#000000")) },
			background = { color = ColorSequence.new(hex("#ffffff")) },
			accent = darkTheme.preview.accent,
		}
		lightTheme.navbar.foreground = hex("#000000")
		lightTheme.navbar.background = hex("#ffffff")
		lightTheme.clock.foreground = hex("#000000")
		lightTheme.clock.background = hex("#ffffff")
		lightTheme.home.title.foreground = hex("#000000")
		lightTheme.home.title.background = hex("#ffffff")
		lightTheme.home.profile.foreground = hex("#000000")
		lightTheme.home.profile.background = hex("#ffffff")
		lightTheme.home.profile.avatar.background = hex("#000000")
		lightTheme.home.profile.avatar.transparency = 0.9
		lightTheme.home.profile.avatar.gradient = { color = ColorSequence.new(hex("#3ce09b")) }
		lightTheme.home.profile.slider.foreground = hex("#000000")
		lightTheme.home.profile.slider.background = hex("#ffffff")
		lightTheme.home.profile.button.foreground = hex("#000000")
		lightTheme.home.profile.button.background = hex("#ffffff")
		lightTheme.home.server.foreground = hex("#000000")
		lightTheme.home.server.background = hex("#ff3f6c")
		lightTheme.home.server.dropshadow = hex("#ff3f6c")
		lightTheme.home.server.rejoinButton.foreground = hex("#000000")
		lightTheme.home.server.rejoinButton.background = hex("#ff3f6c")
		lightTheme.home.server.rejoinButton.accent = hex("#ffffff")
		lightTheme.home.server.switchButton.foreground = hex("#000000")
		lightTheme.home.server.switchButton.background = hex("#ff3f6c")
		lightTheme.home.server.switchButton.accent = hex("#ffffff")
		lightTheme.home.friendActivity.foreground = hex("#000000")
		lightTheme.home.friendActivity.background = hex("#ffffff")
		lightTheme.home.friendActivity.friendButton.foreground = hex("#ffffff")
		lightTheme.home.friendActivity.friendButton.background = hex("#ffffff")
		lightTheme.apps.players.foreground = hex("#000000")
		lightTheme.apps.players.background = hex("#ffffff")
		lightTheme.apps.players.avatar.background = hex("#000000")
		lightTheme.apps.players.avatar.transparency = 0.9
		lightTheme.apps.players.avatar.gradient = { color = ColorSequence.new(hex("#3ce09b")) }
		lightTheme.apps.players.button.foreground = hex("#000000")
		lightTheme.apps.players.button.background = hex("#ffffff")
		lightTheme.apps.players.playerButton.foreground = hex("#000000")
		lightTheme.apps.players.playerButton.background = hex("#ffffff")
		lightTheme.apps.players.playerButton.backgroundHovered = hex("#eeeeee")
		lightTheme.apps.players.playerButton.accent = hex("#3ce09b")
		lightTheme.apps.players.playerButton.dropshadowTransparency = 0.7

		for _, pair in ipairs({
			{ lightTheme.options.config, "configButton" },
			{ lightTheme.options.shortcuts, "shortcutButton" },
			{ lightTheme.options.themes, "themeButton" },
		}) do
			local sec, btnKey = pair[1], pair[2]
			sec.foreground = hex("#000000")
			sec.background = hex("#ffffff")
			sec[btnKey].foreground = hex("#000000")
			sec[btnKey].background = hex("#ffffff")
			sec[btnKey].backgroundHovered = hex("#eeeeee")
			sec[btnKey].accent = hex("#3ce09b")
			sec[btnKey].dropshadowTransparency = 0.7
		end
	end

	-- Frosted glass
	local frostedGlass = cloneTable(darkTheme)
	do
		local accent = hex("#000000")
		local glassBase = {
			acrylic = true,
			outlined = true,
			foreground = hex("#ffffff"),
			background = hex("#ffffff"),
			backgroundGradient = nil,
			transparency = 0.9,
			dropshadow = hex("#ffffff"),
			dropshadowTransparency = 0,
			dropshadowGradient = {
				color = ColorSequence.new(hex("#000000")),
				transparency = NumberSequence.new(1, 0.8),
				rotation = 90,
			},
		}
		frostedGlass.name = "Frosted glass"
		frostedGlass.preview = {
			foreground = { color = ColorSequence.new(hex("#ffffff")) },
			background = { color = ColorSequence.new(hex("#ffffff")) },
			accent = { color = ColorSequence.new(accent) },
		}
		frostedGlass.navbar.outlined = true
		frostedGlass.navbar.acrylic = true
		frostedGlass.navbar.foreground = hex("#ffffff")
		frostedGlass.navbar.background = hex("#ffffff")
		frostedGlass.navbar.backgroundGradient = nil
		frostedGlass.navbar.transparency = 0.9
		frostedGlass.navbar.dropshadow = hex("#000000")
		frostedGlass.navbar.dropshadowTransparency = 0.2
		frostedGlass.navbar.accentGradient = {
			color = ColorSequence.new(hex("#ffffff")),
			transparency = NumberSequence.new(0.8),
			rotation = 90,
		}
		frostedGlass.navbar.glowTransparency = 0.5
		frostedGlass.clock = {
			outlined = true,
			acrylic = true,
			foreground = hex("#ffffff"),
			background = hex("#ffffff"),
			backgroundGradient = nil,
			transparency = 0.9,
			dropshadow = hex("#000000"),
			dropshadowTransparency = 0.2,
		}
		frostedGlass.home.title = cloneTable(glassBase)
		for k, v in pairs(glassBase) do frostedGlass.home.profile[k] = cloneTable(v) end
		frostedGlass.home.profile.avatar.background = hex("#ffffff")
		frostedGlass.home.profile.avatar.transparency = 0.7
		frostedGlass.home.profile.avatar.gradient = {
			color = ColorSequence.new(hex("#ffffff"), hex("#ffffff")),
			transparency = NumberSequence.new(0.5, 1),
			rotation = 45,
		}
		frostedGlass.home.profile.highlight = {
			flight = accent, walkSpeed = accent, jumpHeight = accent, ghost = accent, freecam = accent,
		}
		frostedGlass.home.profile.slider.outlined = false
		frostedGlass.home.profile.slider.foreground = hex("#ffffff")
		frostedGlass.home.profile.slider.background = hex("#ffffff")
		frostedGlass.home.profile.slider.backgroundTransparency = 0.8
		frostedGlass.home.profile.slider.indicatorTransparency = 0.3
		frostedGlass.home.profile.button.outlined = false
		frostedGlass.home.profile.button.foreground = hex("#ffffff")
		frostedGlass.home.profile.button.background = hex("#ffffff")
		frostedGlass.home.profile.button.backgroundTransparency = 0.8

		for k, v in pairs(glassBase) do frostedGlass.home.server[k] = cloneTable(v) end
		for _, btnKey in ipairs({ "rejoinButton", "switchButton" }) do
			frostedGlass.home.server[btnKey].outlined = false
			frostedGlass.home.server[btnKey].foreground = hex("#ffffff")
			frostedGlass.home.server[btnKey].background = hex("#ffffff")
			frostedGlass.home.server[btnKey].foregroundTransparency = 0.5
			frostedGlass.home.server[btnKey].backgroundTransparency = 0.8
			frostedGlass.home.server[btnKey].accent = accent
		end

		for k, v in pairs(glassBase) do frostedGlass.home.friendActivity[k] = cloneTable(v) end
		frostedGlass.home.friendActivity.friendButton.outlined = false
		frostedGlass.home.friendActivity.friendButton.foreground = hex("#ffffff")
		frostedGlass.home.friendActivity.friendButton.background = hex("#ffffff")
		frostedGlass.home.friendActivity.friendButton.dropshadow = hex("#ffffff")
		frostedGlass.home.friendActivity.friendButton.backgroundTransparency = 0.7

		for k, v in pairs(glassBase) do frostedGlass.apps.players[k] = cloneTable(v) end
		frostedGlass.apps.players.highlight = { teleport = accent, hide = accent, kill = accent, spectate = accent }
		frostedGlass.apps.players.avatar.background = hex("#ffffff")
		frostedGlass.apps.players.avatar.transparency = 0.7
		frostedGlass.apps.players.avatar.gradient = {
			color = ColorSequence.new(hex("#ffffff"), hex("#ffffff")),
			transparency = NumberSequence.new(0.5, 1),
			rotation = 45,
		}
		frostedGlass.apps.players.button.outlined = false
		frostedGlass.apps.players.button.foreground = hex("#ffffff")
		frostedGlass.apps.players.button.background = hex("#ffffff")
		frostedGlass.apps.players.button.backgroundTransparency = 0.8
		frostedGlass.apps.players.playerButton.outlined = false
		frostedGlass.apps.players.playerButton.foreground = hex("#ffffff")
		frostedGlass.apps.players.playerButton.background = hex("#ffffff")
		frostedGlass.apps.players.playerButton.dropshadow = hex("#ffffff")
		frostedGlass.apps.players.playerButton.accent = accent
		frostedGlass.apps.players.playerButton.backgroundTransparency = 0.8
		frostedGlass.apps.players.playerButton.dropshadowTransparency = 0.7

		for _, pair in ipairs({
			{ frostedGlass.options.config, "configButton" },
			{ frostedGlass.options.shortcuts, "shortcutButton" },
			{ frostedGlass.options.themes, "themeButton" },
		}) do
			local sec, btnKey = pair[1], pair[2]
			for k, v in pairs(glassBase) do sec[k] = cloneTable(v) end
			sec[btnKey].outlined = false
			sec[btnKey].foreground = hex("#ffffff")
			sec[btnKey].background = hex("#ffffff")
			sec[btnKey].dropshadow = hex("#ffffff")
			sec[btnKey].accent = accent
			sec[btnKey].backgroundTransparency = 0.8
			sec[btnKey].dropshadowTransparency = 0.7
		end
	end

	-- Obsidian
	local obsidian = cloneTable(darkTheme)
	do
		local accent = hex("#9029F6")
		local grad = ColorSequence.new(accent)
		obsidian.name = "Obsidian"
		obsidian.preview = {
			foreground = { color = ColorSequence.new(hex("#ffffff")) },
			background = { color = ColorSequence.new(hex("#000000")) },
			accent = { color = grad },
		}
		obsidian.navbar.acrylic = true
		obsidian.navbar.outlined = false
		obsidian.navbar.foreground = hex("#ffffff")
		obsidian.navbar.background = hex("#000000")
		obsidian.navbar.dropshadow = hex("#000000")
		obsidian.navbar.transparency = 0.7
		obsidian.navbar.accentGradient = { color = grad, transparency = NumberSequence.new(0.5) }

		obsidian.clock.acrylic = true
		obsidian.clock.outlined = false
		obsidian.clock.foreground = hex("#ffffff")
		obsidian.clock.background = hex("#000000")
		obsidian.clock.dropshadow = hex("#000000")
		obsidian.clock.transparency = 0.7

		local function applyObsidianCard(t: any)
			t.acrylic = true
			t.outlined = false
			t.foreground = hex("#ffffff")
			t.background = hex("#000000")
			t.dropshadow = hex("#000000")
			t.transparency = 0.7
			t.dropshadowTransparency = 0.65
		end
		applyObsidianCard(obsidian.home.title)
		applyObsidianCard(obsidian.home.profile)
		obsidian.home.profile.avatar.background = hex("#000000")
		obsidian.home.profile.avatar.transparency = 0.7
		obsidian.home.profile.avatar.gradient = { color = grad }
		obsidian.home.profile.highlight = {
			flight = accent, walkSpeed = accent, jumpHeight = accent, ghost = accent, freecam = accent,
		}
		obsidian.home.profile.slider.outlined = false
		obsidian.home.profile.slider.foreground = hex("#ffffff")
		obsidian.home.profile.slider.background = hex("#000000")
		obsidian.home.profile.slider.backgroundTransparency = 0.5
		obsidian.home.profile.slider.indicatorTransparency = 0.5
		obsidian.home.profile.button.outlined = false
		obsidian.home.profile.button.foreground = hex("#ffffff")
		obsidian.home.profile.button.background = hex("#000000")
		obsidian.home.profile.button.backgroundTransparency = 0.5

		applyObsidianCard(obsidian.home.server)
		for _, btnKey in ipairs({ "rejoinButton", "switchButton" }) do
			obsidian.home.server[btnKey].outlined = false
			obsidian.home.server[btnKey].foreground = hex("#ffffff")
			obsidian.home.server[btnKey].background = hex("#000000")
			obsidian.home.server[btnKey].backgroundTransparency = 0.5
			obsidian.home.server[btnKey].foregroundTransparency = 0.5
			obsidian.home.server[btnKey].accent = accent
		end

		applyObsidianCard(obsidian.home.friendActivity)
		obsidian.home.friendActivity.friendButton.outlined = false
		obsidian.home.friendActivity.friendButton.foreground = hex("#ffffff")
		obsidian.home.friendActivity.friendButton.background = hex("#000000")
		obsidian.home.friendActivity.friendButton.dropshadow = hex("#000000")
		obsidian.home.friendActivity.friendButton.backgroundTransparency = 0.7

		applyObsidianCard(obsidian.apps.players)
		obsidian.apps.players.highlight = { teleport = accent, hide = accent, kill = accent, spectate = accent }
		obsidian.apps.players.avatar.background = hex("#000000")
		obsidian.apps.players.avatar.transparency = 0.7
		obsidian.apps.players.avatar.gradient = { color = grad }
		obsidian.apps.players.button.outlined = false
		obsidian.apps.players.button.foreground = hex("#ffffff")
		obsidian.apps.players.button.background = hex("#000000")
		obsidian.apps.players.button.backgroundTransparency = 0.5
		obsidian.apps.players.playerButton.outlined = false
		obsidian.apps.players.playerButton.foreground = hex("#ffffff")
		obsidian.apps.players.playerButton.background = hex("#000000")
		obsidian.apps.players.playerButton.accent = accent
		obsidian.apps.players.playerButton.backgroundTransparency = 0.5
		obsidian.apps.players.playerButton.dropshadowTransparency = 0.7

		for _, pair in ipairs({
			{ obsidian.options.config, "configButton" },
			{ obsidian.options.shortcuts, "shortcutButton" },
			{ obsidian.options.themes, "themeButton" },
		}) do
			local sec, btnKey = pair[1], pair[2]
			applyObsidianCard(sec)
			sec[btnKey].outlined = false
			sec[btnKey].foreground = hex("#ffffff")
			sec[btnKey].background = hex("#000000")
			sec[btnKey].accent = accent
			sec[btnKey].backgroundTransparency = 0.5
			sec[btnKey].dropshadowTransparency = 0.7
		end
	end

	-- High contrast
	local highContrast = cloneTable(darkTheme)
	do
		highContrast.name = "High contrast"
		highContrast.preview = {
			foreground = { color = ColorSequence.new(hex("#ffffff")) },
			background = { color = ColorSequence.new(hex("#000000")) },
			accent = darkTheme.preview.accent,
		}
		highContrast.navbar.foreground = hex("#ffffff")
		highContrast.navbar.background = hex("#000000")
		highContrast.navbar.dropshadow = hex("#000000")
		highContrast.clock.foreground = hex("#ffffff")
		highContrast.clock.background = hex("#000000")
		highContrast.clock.dropshadow = hex("#000000")
		highContrast.home.title.foreground = hex("#ffffff")
		highContrast.home.title.background = hex("#000000")
		highContrast.home.title.dropshadow = hex("#000000")
		highContrast.home.profile.foreground = hex("#ffffff")
		highContrast.home.profile.background = hex("#000000")
		highContrast.home.profile.dropshadow = hex("#000000")
		highContrast.home.profile.avatar.background = hex("#ffffff")
		highContrast.home.profile.avatar.transparency = 0.9
		highContrast.home.profile.avatar.gradient = { color = darkTheme.preview.accent.color }
		highContrast.home.profile.slider.foreground = hex("#ffffff")
		highContrast.home.profile.slider.background = hex("#000000")
		highContrast.home.profile.button.foreground = hex("#ffffff")
		highContrast.home.profile.button.background = hex("#000000")

		highContrast.home.server.foreground = hex("#ffffff")
		highContrast.home.server.background = hex("#000000")
		highContrast.home.server.dropshadow = hex("#000000")
		for _, btnKey in ipairs({ "rejoinButton", "switchButton" }) do
			highContrast.home.server[btnKey].foreground = hex("#ffffff")
			highContrast.home.server[btnKey].background = hex("#000000")
			highContrast.home.server[btnKey].foregroundTransparency = 0.5
			highContrast.home.server[btnKey].accent = hex("#ff3f6c")
		end

		highContrast.home.friendActivity.foreground = hex("#ffffff")
		highContrast.home.friendActivity.background = hex("#000000")
		highContrast.home.friendActivity.dropshadow = hex("#000000")
		highContrast.home.friendActivity.friendButton.foreground = hex("#ffffff")
		highContrast.home.friendActivity.friendButton.background = hex("#000000")

		highContrast.apps.players.foreground = hex("#ffffff")
		highContrast.apps.players.background = hex("#000000")
		highContrast.apps.players.dropshadow = hex("#000000")
		highContrast.apps.players.avatar.background = hex("#ffffff")
		highContrast.apps.players.avatar.transparency = 0.9
		highContrast.apps.players.avatar.gradient = { color = darkTheme.preview.accent.color }
		highContrast.apps.players.button.foreground = hex("#ffffff")
		highContrast.apps.players.button.background = hex("#000000")
		highContrast.apps.players.playerButton.foreground = hex("#ffffff")
		highContrast.apps.players.playerButton.background = hex("#000000")
		highContrast.apps.players.playerButton.accent = hex("#ff3f6c")
		highContrast.apps.players.playerButton.dropshadowTransparency = 0.7

		for _, pair in ipairs({
			{ highContrast.options.config, "configButton" },
			{ highContrast.options.shortcuts, "shortcutButton" },
			{ highContrast.options.themes, "themeButton" },
		}) do
			local sec, btnKey = pair[1], pair[2]
			sec.foreground = hex("#ffffff")
			sec.background = hex("#000000")
			sec.dropshadow = hex("#000000")
			sec[btnKey].foreground = hex("#ffffff")
			sec[btnKey].background = hex("#000000")
			sec[btnKey].accent = hex("#ff3f6c")
			sec[btnKey].dropshadowTransparency = 0.7
		end
	end

	Themes = { sorbet, darkTheme, lightTheme, frostedGlass, obsidian, highContrast }
end

local function getThemeByName(name: string): any
	for _, t in ipairs(Themes) do
		if t.name == name then
			return t
		end
	end
	return Themes[1]
end

--------------------------------------------------------------------------------
-- State Management & Optional Persistent Options
--------------------------------------------------------------------------------
local DashboardPage = {
	Home = "home",
	Apps = "apps",
	Scripts = "scripts",
	Options = "options",
}

local PAGE_TO_INDEX = {
	[DashboardPage.Home] = 0,
	[DashboardPage.Apps] = 1,
	[DashboardPage.Scripts] = 2,
	[DashboardPage.Options] = 3,
}

local PAGE_TO_ICON = {
	[DashboardPage.Home] = "rbxassetid://8992031167",
	[DashboardPage.Apps] = "rbxassetid://8992031246",
	[DashboardPage.Scripts] = "rbxassetid://8992030918",
	[DashboardPage.Options] = "rbxassetid://8992031056",
}

local function loadPersistentOptions(): any
	local defaults = {
		currentTheme = "Sorbet",
		config = { acrylicBlur = true },
		shortcuts = { toggleDashboard = Enum.KeyCode.K.Value },
	}
	local ok, res = pcall(function()
		if makefolder and isfolder and not isfolder("_orca") then
			makefolder("_orca")
		end
		if readfile and isfile and isfile("_orca/options.json") then
			local raw = readfile("_orca/options.json")
			local decoded = HttpService:JSONDecode(raw)
			if type(decoded) == "table" then
				decoded.currentTheme = decoded.currentTheme or defaults.currentTheme
				decoded.config = decoded.config or defaults.config
				decoded.shortcuts = decoded.shortcuts or defaults.shortcuts
				return decoded
			end
		elseif writefile then
			writefile("_orca/options.json", HttpService:JSONEncode(defaults))
		end
		return defaults
	end)
	return (ok and res) or defaults
end

local State = {
	dashboard = {
		page = DashboardPage.Home,
		isOpen = false,
		hint = nil :: string?,
		playerSelected = nil :: string?,
	},
	jobs = {
		flight = { value = 150, active = false },
		walkSpeed = { value = 80, active = false },
		jumpHeight = { value = 200, active = false },
		ghost = { active = false },
		freecam = { active = false },
		teleport = { active = false },
		hide = { active = false },
		kill = { active = false },
		spectate = { active = false },
		rejoinServer = { active = false },
		switchServer = { active = false },
	},
	options = loadPersistentOptions(),
}

local function savePersistentOptions()
	pcall(function()
		if writefile then
			if makefolder and isfolder and not isfolder("_orca") then
				makefolder("_orca")
			end
			writefile("_orca/options.json", HttpService:JSONEncode(State.options))
		end
	end)
end

type Listener = (key: string, data: any?) -> ()
local Listeners: { Listener } = {}

local function subscribe(fn: Listener): () -> ()
	table.insert(Listeners, fn)
	return function()
		local idx = table.find(Listeners, fn)
		if idx then
			table.remove(Listeners, idx)
		end
	end
end

local function emit(key: string, data: any?)
	for _, fn in ipairs(table.clone(Listeners)) do
		task.spawn(fn, key, data)
	end
end

local Store = {}

function Store.getTheme(): any
	return getThemeByName(State.options.currentTheme)
end

function Store.toggleDashboard()
	State.dashboard.isOpen = not State.dashboard.isOpen
	emit("dashboard:open", State.dashboard.isOpen)
end

function Store.setPage(page: string)
	if State.dashboard.page == page then
		return
	end
	State.dashboard.page = page
	emit("dashboard:page", page)
end

function Store.setHint(hint: string?)
	State.dashboard.hint = hint
	emit("dashboard:hint", hint)
end

function Store.selectPlayer(player: Player?)
	State.dashboard.playerSelected = player and player.Name or nil
	emit("dashboard:playerSelected", State.dashboard.playerSelected)
end

function Store.setJobActive(jobName: string, active: boolean)
	local job = (State.jobs :: any)[jobName]
	if not job or job.active == active then
		return
	end
	job.active = active
	emit("job:" .. jobName, job)
end

function Store.setJobValue(jobName: string, value: number)
	local job = (State.jobs :: any)[jobName]
	if not job or job.value == value then
		return
	end
	job.value = value
	emit("job:" .. jobName, job)
end

function Store.setConfig(name: string, active: boolean)
	State.options.config[name] = active
	emit("options:config", name)
	savePersistentOptions()
end

function Store.setTheme(themeName: string)
	if State.options.currentTheme == themeName then
		return
	end
	State.options.currentTheme = themeName
	emit("options:theme", themeName)
	savePersistentOptions()
end

function Store.setShortcut(action: string, keyCodeValue: number?)
	State.options.shortcuts[action] = keyCodeValue
	emit("options:shortcuts", action)
	savePersistentOptions()
end

trackConn(Players.PlayerRemoving:Connect(function(plr)
	if plr == LocalPlayer then
		savePersistentOptions()
	end
end))

--------------------------------------------------------------------------------
-- Jobs: Improved Flight, Humanoid (WalkSpeed/Jump), Ghost, Freecam, Players, Server, Acrylic
--------------------------------------------------------------------------------

-- 1) Acrylic DepthOfField
do
	local dof = trackInst(Instance.new("DepthOfFieldEffect"))
	dof.FarIntensity = 0
	dof.InFocusRadius = 0.1
	dof.NearIntensity = 1

	local savedDof: { [DepthOfFieldEffect]: boolean } = {}
	for _, child in ipairs(Lighting:GetChildren()) do
		if child:IsA("DepthOfFieldEffect") and child ~= dof then
			savedDof[child] = child.Enabled
		end
	end

	local disableThread: thread? = nil
	local function updateDOF()
		if disableThread then
			task.cancel(disableThread)
			disableThread = nil
		end
		if not State.dashboard.isOpen then
			disableThread = task.delay(0.5, function()
				for inst, enabled in pairs(savedDof) do
					if inst.Parent then
						inst.Enabled = enabled
					end
				end
				dof.Parent = nil
			end)
			return
		end
		if State.options.config.acrylicBlur then
			for inst in pairs(savedDof) do
				if inst.Parent then
					inst.Enabled = false
				end
			end
			dof.Parent = Lighting
		else
			for inst, enabled in pairs(savedDof) do
				if inst.Parent then
					inst.Enabled = enabled
				end
			end
			dof.Parent = nil
		end
	end

	subscribe(function(key)
		if key == "dashboard:open" or key == "options:config" then
			updateDOF()
		end
	end)
end

-- 2) Improved Flight (Fixes lazy-upright pitch conflict)
-- Keeps HumanoidRootPart upright (yaw-only camera look) while moving along
-- full 3D Camera.CFrame Look/Right + Space/E (up) & LeftControl/Q (down).
-- Since root UpVector remains (0, 1, 0), games that lazily force characters
-- upright never fight downward/upward camera pitch.
do
	local flyKeys = {
		W = false,
		S = false,
		A = false,
		D = false,
		E = false,
		Q = false,
		Space = false,
		LeftControl = false,
	}

	local targetPos: Vector3? = nil
	local posAnim: any = nil
	local prevPlatformStand: boolean? = nil
	local rootPart: BasePart? = nil
	local humanoid: Humanoid? = nil

	local function getCharRefs(): (Humanoid?, BasePart?)
		local char = LocalPlayer.Character
		if not char then
			return nil, nil
		end
		local hum = char:FindFirstChildOfClass("Humanoid")
		local root = char:FindFirstChild("HumanoidRootPart") :: BasePart?
		return hum, root
	end

	local function getUprightYawCFrame(pos: Vector3, camCF: CFrame): CFrame
		local look = camCF.LookVector
		local flat = Vector3.new(look.X, 0, look.Z)
		if flat.Magnitude < 1e-4 then
			return CFrame.new(pos)
		end
		return CFrame.lookAt(pos, pos + flat.Unit, Vector3.yAxis)
	end

	local function resetFlightTarget()
		local hum, root = getCharRefs()
		humanoid = hum
		rootPart = root
		if root then
			targetPos = root.Position
			posAnim = createSpringAnimator(
				Vector2.new(targetPos.X, targetPos.Z),
				function() end
			)
		else
			targetPos = nil
			posAnim = nil
		end
	end

	local flightPosSpring: { [string]: any }? = nil
	local function initPosSpring(pos: Vector3)
		flightPosSpring = {
			x = SpringSolver.new(pos.X, { frequency = 4, dampingRatio = 1 }),
			y = SpringSolver.new(pos.Y, { frequency = 4, dampingRatio = 1 }),
			z = SpringSolver.new(pos.Z, { frequency = 4, dampingRatio = 1 }),
			sx = { value = pos.X, velocity = 0 },
			sy = { value = pos.Y, velocity = 0 },
			sz = { value = pos.Z, velocity = 0 },
		}
	end

	local function setHumanoidFlightStates(hum: Humanoid, flying: boolean)
		if flying then
			if prevPlatformStand == nil then
				prevPlatformStand = hum.PlatformStand
			end
			hum.PlatformStand = true
			pcall(function()
				hum:SetStateEnabled(Enum.HumanoidStateType.FallingDown, false)
				hum:SetStateEnabled(Enum.HumanoidStateType.Ragdoll, false)
				hum:SetStateEnabled(Enum.HumanoidStateType.GettingUp, false)
			end)
		else
			if prevPlatformStand ~= nil then
				hum.PlatformStand = prevPlatformStand
				prevPlatformStand = nil
			else
				hum.PlatformStand = false
			end
			pcall(function()
				hum:SetStateEnabled(Enum.HumanoidStateType.FallingDown, true)
				hum:SetStateEnabled(Enum.HumanoidStateType.Ragdoll, true)
				hum:SetStateEnabled(Enum.HumanoidStateType.GettingUp, true)
			end)
		end
	end

	local function getFlightDirection(camCF: CFrame): Vector3
		if UserInputService:GetFocusedTextBox() then
			return Vector3.zero
		end
		local forward = (flyKeys.W and 1 or 0) - (flyKeys.S and 1 or 0)
		local right = (flyKeys.D and 1 or 0) - (flyKeys.A and 1 or 0)
		local up = ((flyKeys.E or flyKeys.Space) and 1 or 0) - ((flyKeys.Q or flyKeys.LeftControl) and 1 or 0)
		local dir = camCF.LookVector * forward + camCF.RightVector * right + Vector3.yAxis * up
		if dir.Magnitude > 1e-4 then
			return dir.Unit
		end
		return Vector3.zero
	end

	trackConn(UserInputService.InputBegan:Connect(function(input, processed)
		if processed or UserInputService:GetFocusedTextBox() then
			return
		end
		local name = input.KeyCode.Name
		if flyKeys[name] ~= nil then
			flyKeys[name] = true
		end
	end))

	trackConn(UserInputService.InputEnded:Connect(function(input)
		local name = input.KeyCode.Name
		if flyKeys[name] ~= nil then
			flyKeys[name] = false
		end
	end))

	-- Pre-physics clamp so Humanoid / gravity / upright scripts cannot pull or spin the root
	trackConn(RunService.Stepped:Connect(function()
		if not State.jobs.flight.active then
			return
		end
		local hum, root = getCharRefs()
		if hum and root then
			hum.PlatformStand = true
			root.AssemblyLinearVelocity = Vector3.zero
			root.AssemblyAngularVelocity = Vector3.zero
		end
	end))

	trackConn(RunService.Heartbeat:Connect(function(dt)
		if not State.jobs.flight.active then
			return
		end
		local hum, root = getCharRefs()
		local cam = Workspace.CurrentCamera
		if not hum or not root or not cam then
			return
		end
		if not targetPos or not flightPosSpring then
			targetPos = root.Position
			initPosSpring(targetPos :: Vector3)
		end

		setHumanoidFlightStates(hum, true)

		local dir = getFlightDirection(cam.CFrame)
		local speed = State.jobs.flight.value
		if UserInputService:IsKeyDown(Enum.KeyCode.LeftShift) then
			speed *= 0.35
		end
		if dir.Magnitude > 0 then
			targetPos = (targetPos :: Vector3) + dir * (speed * dt)
		end

		local tp = targetPos :: Vector3
		local sp = flightPosSpring :: any
		sp.x._target = tp.X
		sp.y._target = tp.Y
		sp.z._target = tp.Z
		sp.sx = sp.x:step(sp.sx, dt)
		sp.sy = sp.y:step(sp.sy, dt)
		sp.sz = sp.z:step(sp.sz, dt)

		root.AssemblyLinearVelocity = Vector3.zero
		root.AssemblyAngularVelocity = Vector3.zero
		root.CFrame = getUprightYawCFrame(Vector3.new(sp.sx.value, sp.sy.value, sp.sz.value), cam.CFrame)
	end))

	trackConn(RunService.RenderStepped:Connect(function()
		if not State.jobs.flight.active then
			return
		end
		local _, root = getCharRefs()
		local cam = Workspace.CurrentCamera
		if root and cam and flightPosSpring then
			root.CFrame = getUprightYawCFrame(root.Position, cam.CFrame)
		end
	end))

	local function onCharacterAdded(char: Model)
		local root = char:WaitForChild("HumanoidRootPart", 5)
		local hum = char:WaitForChild("Humanoid", 5)
		if root and root:IsA("BasePart") then
			rootPart = root
			targetPos = root.Position
			initPosSpring(targetPos :: Vector3)
		end
		if hum and hum:IsA("Humanoid") then
			humanoid = hum
			if State.jobs.flight.active then
				setHumanoidFlightStates(hum, true)
			end
		end
	end

	trackConn(LocalPlayer.CharacterAdded:Connect(onCharacterAdded))

	subscribe(function(key, data)
		if key == "job:flight" then
			local hum, root = getCharRefs()
			if data.active then
				if root then
					targetPos = root.Position
					initPosSpring(targetPos :: Vector3)
				end
				if hum then
					setHumanoidFlightStates(hum, true)
				end
			else
				targetPos = nil
				flightPosSpring = nil
				if hum then
					setHumanoidFlightStates(hum, false)
				end
			end
		end
	end)
end

-- 3) Humanoid (WalkSpeed & JumpHeight/JumpPower)
do
	local JUMP_CONVERSION = 349.24
	local defaults = { walkSpeed = 16, jumpHeight = 7.2 }
	local propConns: { RBXScriptConnection } = {}

	local function clearPropConns()
		for _, c in ipairs(propConns) do
			c:Disconnect()
		end
		table.clear(propConns)
	end

	local function getHumanoid(): Humanoid?
		local char = LocalPlayer.Character
		return char and char:FindFirstChildWhichIsA("Humanoid") or nil
	end

	local function saveDefaults(hum: Humanoid?)
		if hum then
			defaults.walkSpeed = hum.WalkSpeed
			defaults.jumpHeight = hum.JumpHeight
		end
	end

	local function applyWalkSpeed(hum: Humanoid?)
		if not hum then return end
		if State.jobs.walkSpeed.active then
			hum.WalkSpeed = State.jobs.walkSpeed.value
		else
			hum.WalkSpeed = defaults.walkSpeed
		end
	end

	local function applyJump(hum: Humanoid?)
		if not hum then return end
		if State.jobs.jumpHeight.active then
			hum.JumpHeight = State.jobs.jumpHeight.value
			if hum.UseJumpPower then
				hum.JumpPower = math.sqrt(JUMP_CONVERSION * math.max(0, State.jobs.jumpHeight.value))
			end
		else
			hum.JumpHeight = defaults.jumpHeight
			if hum.UseJumpPower then
				hum.JumpPower = math.sqrt(JUMP_CONVERSION * math.max(0, defaults.jumpHeight))
			end
		end
	end

	local function bindHumanoid(hum: Humanoid)
		clearPropConns()
		saveDefaults(hum)
		applyWalkSpeed(hum)
		applyJump(hum)

		table.insert(propConns, hum:GetPropertyChangedSignal("WalkSpeed"):Connect(function()
			if State.jobs.walkSpeed.active and hum.WalkSpeed ~= State.jobs.walkSpeed.value then
				hum.WalkSpeed = State.jobs.walkSpeed.value
			end
		end))
		table.insert(propConns, hum:GetPropertyChangedSignal("JumpHeight"):Connect(function()
			if State.jobs.jumpHeight.active and hum.JumpHeight ~= State.jobs.jumpHeight.value then
				hum.JumpHeight = State.jobs.jumpHeight.value
			end
		end))
		table.insert(propConns, hum:GetPropertyChangedSignal("JumpPower"):Connect(function()
			if State.jobs.jumpHeight.active and hum.UseJumpPower then
				local targetJP = math.sqrt(JUMP_CONVERSION * math.max(0, State.jobs.jumpHeight.value))
				if math.abs(hum.JumpPower - targetJP) > 0.05 then
					hum.JumpPower = targetJP
				end
			end
		end))
	end

	if LocalPlayer.Character then
		local h = getHumanoid()
		if h then bindHumanoid(h) end
	end

	trackConn(LocalPlayer.CharacterAdded:Connect(function(char)
		local hum = char:WaitForChild("Humanoid", 5)
		if hum and hum:IsA("Humanoid") then
			bindHumanoid(hum)
		end
	end))

	local wasWalkActive = false
	local wasJumpActive = false
	subscribe(function(key, data)
		local hum = getHumanoid()
		if key == "job:walkSpeed" then
			if data.active and not wasWalkActive then
				saveDefaults(hum)
			end
			wasWalkActive = data.active
			applyWalkSpeed(hum)
		elseif key == "job:jumpHeight" then
			if data.active and not wasJumpActive then
				saveDefaults(hum)
			end
			wasJumpActive = data.active
			applyJump(hum)
		end
	end)
end

-- 4) Ghost Mode
do
	local savedGuis: { ScreenGui } = {}
	local realChar: Model? = nil
	local ghostChar: Model? = nil
	local originalCF: CFrame? = nil
	local charAddedConn: RBXScriptConnection? = nil

	local function disableResetOnSpawn()
		local pg = LocalPlayer:FindFirstChildWhichIsA("PlayerGui")
		if pg then
			for _, gui in ipairs(pg:GetChildren()) do
				if gui:IsA("ScreenGui") and gui.ResetOnSpawn then
					table.insert(savedGuis, gui)
					gui.ResetOnSpawn = false
				end
			end
		end
	end

	local function restoreResetOnSpawn()
		for _, gui in ipairs(savedGuis) do
			if gui.Parent then
				gui.ResetOnSpawn = true
			end
		end
		table.clear(savedGuis)
	end

	local function enableGhost()
		local char = LocalPlayer.Character
		local hum = char and char:FindFirstChildWhichIsA("Humanoid")
		if not char or not hum then
			Store.setJobActive("ghost", false)
			return
		end

		char.Archivable = true
		local clone = char:Clone()
		char.Archivable = false

		local root = char:FindFirstChild("HumanoidRootPart")
		originalCF = (root and root:IsA("BasePart")) and root.CFrame or nil
		realChar = char
		ghostChar = clone

		local cloneHum = clone:FindFirstChildWhichIsA("Humanoid")
		for _, desc in ipairs(clone:GetDescendants()) do
			if desc:IsA("BasePart") then
				desc.Transparency = 1 - (1 - desc.Transparency) * 0.5
			end
		end
		if cloneHum then
			cloneHum.DisplayName = utf8.char(128123)
		end

		local cloneAnim = clone:FindFirstChild("Animate")
		if cloneAnim then
			cloneAnim:Destroy()
		end
		local realAnim = char:FindFirstChild("Animate")
		if realAnim and realAnim:IsA("LocalScript") then
			realAnim.Disabled = true
			realAnim.Parent = clone
		end

		disableResetOnSpawn()
		clone.Parent = char.Parent
		LocalPlayer.Character = clone
		if Workspace.CurrentCamera then
			Workspace.CurrentCamera.CameraSubject = cloneHum
		end
		restoreResetOnSpawn()
		if realAnim and realAnim:IsA("LocalScript") then
			realAnim.Disabled = false
		end

		local diedConn: RBXScriptConnection
		diedConn = hum.Died:Connect(function()
			diedConn:Disconnect()
			Store.setJobActive("ghost", false)
		end)

		if charAddedConn then charAddedConn:Disconnect() end
		charAddedConn = LocalPlayer.CharacterAdded:Connect(function(newChar)
			if newChar ~= realChar and newChar ~= ghostChar then
				Store.setJobActive("ghost", false)
			end
		end)
	end

	local function disableGhost()
		if charAddedConn then
			charAddedConn:Disconnect()
			charAddedConn = nil
		end
		if not realChar or not ghostChar then
			return
		end

		local realRoot = realChar:FindFirstChild("HumanoidRootPart")
		local ghostRoot = ghostChar:FindFirstChild("HumanoidRootPart")
		local targetCF = ((ghostRoot and ghostRoot:IsA("BasePart")) and ghostRoot.CFrame or nil) or originalCF

		local anim = ghostChar:FindFirstChild("Animate")
		if anim and anim:IsA("LocalScript") then
			anim.Disabled = true
			anim.Parent = nil
		end
		ghostChar:Destroy()

		local realHum = realChar:FindFirstChildWhichIsA("Humanoid")
		if realHum then
			for _, track in ipairs(realHum:GetPlayingAnimationTracks()) do
				track:Stop()
			end
		end
		if realRoot and realRoot:IsA("BasePart") and targetCF then
			realRoot.CFrame = targetCF
		end

		disableResetOnSpawn()
		LocalPlayer.Character = realChar
		if Workspace.CurrentCamera then
			Workspace.CurrentCamera.CameraSubject = realHum
		end
		restoreResetOnSpawn()
		if anim and anim:IsA("LocalScript") then
			anim.Parent = realChar
			anim.Disabled = false
		end

		realChar = nil
		ghostChar = nil
		originalCF = nil
	end

	subscribe(function(key, data)
		if key == "job:ghost" then
			if data.active then
				local ok, err = pcall(enableGhost)
				if not ok then
					warn("[Orca ghost] " .. tostring(err))
					Store.setJobActive("ghost", false)
				end
			else
				local ok, err = pcall(disableGhost)
				if not ok then
					warn("[Orca ghost] " .. tostring(err))
				end
			end
		end
	end)
end

-- 5) Freecam
do
	local freecamActive = false
	local fcGuid = HttpService:GenerateGUID(false)
	local cam = Workspace.CurrentCamera
	trackConn(Workspace:GetPropertyChangedSignal("CurrentCamera"):Connect(function()
		if Workspace.CurrentCamera then
			cam = Workspace.CurrentCamera
		end
	end))

	local cameraPos = Vector3.new()
	local cameraRot = Vector2.new()
	local cameraFov = 70
	local keysDown = { W = 0, A = 0, S = 0, D = 0, E = 0, Q = 0, Up = 0, Down = 0 }
	local mouseDelta = Vector2.new()
	local mouseWheel = 0
	local speedMult = 1

	local function spring3Update(cur: { p: Vector3, v: Vector3 }, dt: number, goal: Vector3, freq: number): Vector3
		local omega = freq * 2 * math.pi
		local offset = cur.p - goal
		local decay = math.exp(-omega * dt)
		local nextP = goal + (cur.v * dt - offset * (omega * dt + 1)) * decay
		local nextV = (omega * dt * (offset * omega - cur.v) + cur.v) * decay
		cur.p = nextP
		cur.v = nextV
		return nextP
	end

	local function spring2Update(cur: { p: Vector2, v: Vector2 }, dt: number, goal: Vector2, freq: number): Vector2
		local omega = freq * 2 * math.pi
		local offset = cur.p - goal
		local decay = math.exp(-omega * dt)
		local nextP = goal + (cur.v * dt - offset * (omega * dt + 1)) * decay
		local nextV = (omega * dt * (offset * omega - cur.v) + cur.v) * decay
		cur.p = nextP
		cur.v = nextV
		return nextP
	end

	local velSpring = { p = Vector3.zero, v = Vector3.zero }
	local panSpring = { p = Vector2.zero, v = Vector2.zero }
	local fovSpring = SpringSolver.new(0, { frequency = 4, dampingRatio = 1 })
	local fovState = { value = 0, velocity = 0 }

	local savedState: { fov: number, cf: CFrame, focus: CFrame, mouse: Enum.MouseBehavior }? = nil

	local function stepFreecam(dt: number)
		if not cam then return end
		speedMult = math.clamp(speedMult + dt * (keysDown.Up - keysDown.Down) * 0.75, 0.01, 4)
		local move = Vector3.new(
			keysDown.D - keysDown.A,
			keysDown.E - keysDown.Q,
			keysDown.S - keysDown.W
		)
		local slow = (UserInputService:IsKeyDown(Enum.KeyCode.LeftShift) or UserInputService:IsKeyDown(Enum.KeyCode.RightShift)) and 0.25 or 1
		local velGoal = move * speedMult * slow
		local panGoal = mouseDelta * (Vector2.new(1, 1) * math.pi / 64) / (math.max(dt, 1 / 240) * 60)
		mouseDelta = Vector2.new()
		fovSpring._target = mouseWheel
		mouseWheel = 0

		local vel = spring3Update(velSpring, dt, velGoal, 2)
		local pan = spring2Update(panSpring, dt, panGoal, 3)
		fovState = fovSpring:step(fovState, dt)

		local zoomFactor = math.sqrt(math.tan(math.rad(35)) / math.tan(math.rad(cameraFov / 2)))
		cameraFov = math.clamp(cameraFov + fovState.value * 300 * dt / zoomFactor, 1, 120)
		cameraRot = cameraRot + pan * (Vector2.new(0.75, 1) * 8) * dt / zoomFactor
		cameraRot = Vector2.new(math.clamp(cameraRot.X, -math.rad(90), math.rad(90)), cameraRot.Y % (2 * math.pi))

		local cf = CFrame.new(cameraPos) * CFrame.fromOrientation(cameraRot.X, cameraRot.Y, 0) * CFrame.new(vel * 64 * dt)
		cameraPos = cf.Position
		cam.CFrame = cf
		cam.Focus = cf * CFrame.new(0, 0, -32)
		cam.FieldOfView = cameraFov
	end

	local function enableFreecam()
		if freecamActive or not cam then return end
		freecamActive = true
		local cf = cam.CFrame
		cameraRot = Vector2.new(cf:ToEulerAnglesYXZ())
		cameraPos = cf.Position
		cameraFov = cam.FieldOfView
		velSpring = { p = Vector3.zero, v = Vector3.zero }
		panSpring = { p = Vector2.zero, v = Vector2.zero }
		fovState = { value = 0, velocity = 0 }

		savedState = {
			fov = cam.FieldOfView,
			cf = cam.CFrame,
			focus = cam.Focus,
			mouse = UserInputService.MouseBehavior,
		}
		cam.FieldOfView = 70
		UserInputService.MouseBehavior = Enum.MouseBehavior.Default

		ContextActionService:BindActionAtPriority(fcGuid .. "_Keys", function(_, state, input)
			keysDown[input.KeyCode.Name] = (state == Enum.UserInputState.Begin) and 1 or 0
			return Enum.ContextActionResult.Sink
		end, false, Enum.ContextActionPriority.High.Value,
			Enum.KeyCode.W, Enum.KeyCode.A, Enum.KeyCode.S, Enum.KeyCode.D,
			Enum.KeyCode.E, Enum.KeyCode.Q, Enum.KeyCode.Up, Enum.KeyCode.Down)

		ContextActionService:BindActionAtPriority(fcGuid .. "_Pan", function(_, _, input)
			mouseDelta = Vector2.new(-input.Delta.Y, -input.Delta.X)
			return Enum.ContextActionResult.Sink
		end, false, Enum.ContextActionPriority.High.Value, Enum.UserInputType.MouseMovement)

		ContextActionService:BindActionAtPriority(fcGuid .. "_Wheel", function(_, _, input)
			mouseWheel = -input.Position.Z
			return Enum.ContextActionResult.Sink
		end, false, Enum.ContextActionPriority.High.Value, Enum.UserInputType.MouseWheel)

		RunService:BindToRenderStep(fcGuid, Enum.RenderPriority.Camera.Value + 1, stepFreecam)
	end

	local function disableFreecam()
		if not freecamActive then return end
		freecamActive = false
		speedMult = 1
		for k in pairs(keysDown) do keysDown[k] = 0 end
		mouseDelta = Vector2.new()
		mouseWheel = 0

		ContextActionService:UnbindAction(fcGuid .. "_Keys")
		ContextActionService:UnbindAction(fcGuid .. "_Pan")
		ContextActionService:UnbindAction(fcGuid .. "_Wheel")
		RunService:UnbindFromRenderStep(fcGuid)

		if cam and savedState then
			cam.FieldOfView = savedState.fov
			cam.CFrame = savedState.cf
			cam.Focus = savedState.focus
			UserInputService.MouseBehavior = savedState.mouse
		end
		savedState = nil
	end

	subscribe(function(key, data)
		if key == "job:freecam" then
			if data.active then
				enableFreecam()
			else
				disableFreecam()
			end
		end
	end)
end

-- 6) Player Actions (Teleport, Hide, Kill, Spectate)
do
	local function getSelectedPlayer(): Player?
		return State.dashboard.playerSelected and Players:FindFirstChild(State.dashboard.playerSelected) :: Player? or nil
	end

	-- Teleport
	local tpThread: thread? = nil
	subscribe(function(key, data)
		if key == "dashboard:playerSelected" then
			Store.setJobActive("teleport", false)
		elseif key == "job:teleport" then
			if tpThread then
				task.cancel(tpThread)
				tpThread = nil
			end
			if data.active then
				local myRoot = LocalPlayer.Character and LocalPlayer.Character:FindFirstChild("HumanoidRootPart")
				local target = getSelectedPlayer()
				local targetRoot = target and target.Character and target.Character:FindFirstChild("HumanoidRootPart")
				if not myRoot or not myRoot:IsA("BasePart") or not targetRoot or not targetRoot:IsA("BasePart") then
					Store.setJobActive("teleport", false)
					return
				end
				tpThread = task.delay(1, function()
					Store.setJobActive("teleport", false)
					if myRoot.Parent and targetRoot.Parent then
						myRoot.CFrame = targetRoot.CFrame * CFrame.new(0, 0, 1)
					end
				end)
			end
		end
	end)

	-- Hide
	local hiddenPlayers: { [Player]: { character: Model, parent: Instance?, handle: RBXScriptConnection } } = {}
	local function hidePlayer(plr: Player)
		if hiddenPlayers[plr] or not plr.Character then return end
		local char = plr.Character
		local entry = {
			character = char,
			parent = char.Parent,
			handle = plr.CharacterAdded:Connect(function(newChar)
				newChar.Parent = nil
			end),
		}
		hiddenPlayers[plr] = entry
		char.Parent = nil
	end

	local function unhidePlayer(plr: Player, restore: boolean)
		local entry = hiddenPlayers[plr]
		if not entry then return end
		if restore and entry.character then
			entry.character.Parent = entry.parent
		end
		entry.handle:Disconnect()
		hiddenPlayers[plr] = nil
	end

	trackConn(Players.PlayerRemoving:Connect(function(plr)
		if plr == getSelectedPlayer() then
			Store.setJobActive("hide", false)
		else
			unhidePlayer(plr, false)
		end
	end))

	subscribe(function(key, data)
		if key == "dashboard:playerSelected" then
			local plr = getSelectedPlayer()
			Store.setJobActive("hide", plr ~= nil and hiddenPlayers[plr] ~= nil)
		elseif key == "job:hide" then
			local plr = getSelectedPlayer()
			if not plr then
				Store.setJobActive("hide", false)
				return
			end
			if data.active and plr.Character then
				hidePlayer(plr)
			elseif not data.active then
				unhidePlayer(plr, true)
			end
		end
	end)

	-- Spectate
	local isSpectating = false
	local spectateTargetHum: Humanoid? = nil
	local prevCamSubject: Instance? = nil

	local function bindCamSubject(cam: Camera?)
		if not cam then return end
		cam:GetPropertyChangedSignal("CameraSubject"):Connect(function()
			if spectateTargetHum ~= cam.CameraSubject and State.jobs.spectate.active then
				isSpectating = false
				Store.setJobActive("spectate", false)
			end
		end)
	end
	trackConn(Workspace:GetPropertyChangedSignal("CurrentCamera"):Connect(function()
		bindCamSubject(Workspace.CurrentCamera)
	end))
	bindCamSubject(Workspace.CurrentCamera)

	subscribe(function(key, data)
		if key == "dashboard:playerSelected" then
			Store.setJobActive("spectate", false)
		elseif key == "job:spectate" then
			local cam = Workspace.CurrentCamera
			if not cam then return end
			if data.active then
				local target = getSelectedPlayer()
				local hum = target and target.Character and target.Character:FindFirstChildWhichIsA("Humanoid")
				if not hum then
					Store.setJobActive("spectate", false)
				else
					isSpectating = true
					prevCamSubject = cam.CameraSubject
					spectateTargetHum = hum
					cam.CameraSubject = hum
				end
			elseif isSpectating then
				isSpectating = false
				cam.CameraSubject = prevCamSubject
				prevCamSubject = nil
				spectateTargetHum = nil
			end
		end
	end)

	-- Kill (uses local internal respawn step instead of removed Refresh job)
	local function respawnAndKeepPosition()
		local char = LocalPlayer.Character
		if not char then error("Character is null") end
		local root = char:FindFirstChild("HumanoidRootPart")
		local savedCF = (root and root:IsA("BasePart")) and root.CFrame or nil
		local hum = char:FindFirstChildWhichIsA("Humanoid")
		if hum then
			hum:ChangeState(Enum.HumanoidStateType.Dead)
		end
		char:ClearAllChildren()
		local dummy = Instance.new("Model", Workspace)
		LocalPlayer.Character = dummy
		LocalPlayer.Character = char
		dummy:Destroy()
		local newChar = LocalPlayer.CharacterAdded:Wait()
		local newRoot = newChar:WaitForChild("HumanoidRootPart", 5)
		if newRoot and newRoot:IsA("BasePart") and savedCF then
			task.delay(0.1, function()
				newRoot.CFrame = savedCF
			end)
		end
	end

	local function runKill(victim: Player)
		local myChar = LocalPlayer.Character
		local myRoot = myChar and myChar:FindFirstChild("HumanoidRootPart")
		local returnCF = (myRoot and myRoot:IsA("BasePart")) and myRoot.CFrame or nil

		respawnAndKeepPosition()
		task.wait(0.3)

		local backpack = LocalPlayer:FindFirstChildWhichIsA("Backpack")
		local char = LocalPlayer.Character
		local vChar = victim.Character
		if not backpack or not char or not vChar then
			error("Missing backpack or character")
		end
		local hum = char:FindFirstChildWhichIsA("Humanoid")
		local root = char:FindFirstChild("HumanoidRootPart") :: BasePart?
		local vRoot = vChar:FindFirstChild("HumanoidRootPart") :: BasePart?
		if not hum or not root or not vRoot then
			error("Missing Humanoid or root part")
		end

		local tool: Tool? = nil
		for _, item in ipairs(char:GetChildren()) do
			if item:IsA("Tool") and item:FindFirstChild("Handle") then
				tool = item
				break
			end
		end
		if not tool then
			for _, item in ipairs(backpack:GetChildren()) do
				if item:IsA("Tool") and item:FindFirstChild("Handle") then
					tool = item
					break
				end
			end
		end
		if not tool then
			error("A tool with a handle is required to kill this victim")
		end

		hum.Name = ""
		local cloneHum = hum:Clone()
		cloneHum.DisplayName = utf8.char(128298)
		cloneHum.Parent = char
		cloneHum.Name = "Humanoid"
		task.wait()
		hum:Destroy()
		if Workspace.CurrentCamera then
			Workspace.CurrentCamera.CameraSubject = cloneHum
		end
		tool.Parent = char

		local attached = false
		for _ = 1, 250 do
			if vRoot.Parent ~= vChar or root.Parent ~= char then
				error("Character respawned before attach")
			end
			if tool.Parent ~= char then
				attached = true
				break
			end
			root.CFrame = vRoot.CFrame
			task.wait(0.1)
		end
		if not attached then
			error("Failed to attach to victim")
		end

		repeat
			task.wait(0.1)
			root.CFrame = CFrame.new(1000000, Workspace.FallenPartsDestroyHeight + 5, 1000000)
		until not vChar:FindFirstChild("HumanoidRootPart") or not char:FindFirstChild("HumanoidRootPart")

		local finalChar = LocalPlayer.CharacterAdded:Wait()
		local finalRoot = finalChar:WaitForChild("HumanoidRootPart", 5)
		if finalRoot and finalRoot:IsA("BasePart") and returnCF then
			finalRoot.CFrame = returnCF
		end
	end

	subscribe(function(key, data)
		if key == "job:kill" and data.active then
			local target = getSelectedPlayer()
			if not target then
				Store.setJobActive("kill", false)
				return
			end
			task.spawn(function()
				local ok, err = pcall(runKill, target)
				if not ok then
					warn("[Orca kill] " .. tostring(err))
				end
				Store.setJobActive("kill", false)
			end)
		end
	end)
end

-- 7) Server Actions (Rejoin / Switch)
do
	local serverThread: thread? = nil
	local function cancelServer()
		if serverThread then
			task.cancel(serverThread)
			serverThread = nil
		end
	end

	subscribe(function(key, data)
		if key == "job:rejoinServer" then
			cancelServer()
			if data.active then
				Store.setJobActive("switchServer", false)
				serverThread = task.delay(1, function()
					local ok, err = pcall(function()
						if #Players:GetPlayers() <= 1 then
							TeleportService:Teleport(game.PlaceId, LocalPlayer)
						else
							TeleportService:TeleportToPlaceInstance(game.PlaceId, game.JobId)
						end
					end)
					if not ok then
						warn("[Orca rejoin] " .. tostring(err))
						Store.setJobActive("rejoinServer", false)
					end
				end)
			end
		elseif key == "job:switchServer" then
			cancelServer()
			if data.active then
				Store.setJobActive("rejoinServer", false)
				serverThread = task.delay(1, function()
					local ok, err = pcall(function()
						local raw = httpGet("https://games.roblox.com/v1/games/" .. tostring(game.PlaceId) .. "/servers/Public?sortOrder=Asc&limit=100")
						local parsed = HttpService:JSONDecode(raw)
						local candidates = {}
						for _, srv in ipairs(parsed.data or {}) do
							if srv.playing < srv.maxPlayers and srv.id ~= game.JobId then
								table.insert(candidates, srv)
							end
						end
						if #candidates == 0 then
							error("No available servers found")
						end
						local pick = candidates[math.random(1, #candidates)]
						TeleportService:TeleportToPlaceInstance(game.PlaceId, pick.id)
					end)
					if not ok then
						warn("[Orca switch] " .. tostring(err))
						Store.setJobActive("switchServer", false)
					end
				end)
			end
		end
	end)
end

--------------------------------------------------------------------------------
-- UI Builder Helpers & Reusable Primitives
--------------------------------------------------------------------------------
local GLOW_ASSETS = {
	Size70 = { id = "rbxassetid://8992230903", center = 70 / 2 },
	Size146 = { id = "rbxassetid://8992584561", center = 146 / 2 },
	Size198 = { id = "rbxassetid://8992230677", center = 198 / 2 },
}

local currentScale = 1
local scaleListeners: { (s: number) -> () } = {}

local function getScale(): number
	return currentScale
end

local function onScaleChanged(fn: (s: number) -> ())
	table.insert(scaleListeners, fn)
	fn(currentScale)
end

local function computeBottomPadding(height: number): number
	if height < 1080 and height >= 980 then
		return mapNumber(height, 980, 1080, 14, 48)
	elseif height < 980 then
		return 14
	else
		return 48
	end
end

local function computeScale(height: number): number
	if height < 980 then
		return mapNumber(height, 980, 130, 1, 0)
	end
	return 1
end

local function makeCorner(parent: Instance, radius: number | "circular"): UICorner
	local c = Instance.new("UICorner")
	c.CornerRadius = if radius == "circular" then UDim.new(1, 0) else UDim.new(0, radius)
	c.Parent = parent
	return c
end

local function makeBorder(parent: Instance, size: number, radius: number | "circular", color: Color3, transparency: number)
	local frame = Instance.new("Frame")
	frame.Name = "Border"
	frame.Size = UDim2.new(1, -size * 2, 1, -size * 2)
	frame.Position = px(size, size)
	frame.BackgroundTransparency = 1
	frame.Parent = parent

	local stroke = Instance.new("UIStroke")
	stroke.Thickness = size
	stroke.Color = color
	stroke.Transparency = transparency
	stroke.Parent = frame

	local corner = Instance.new("UICorner")
	corner.CornerRadius = if radius == "circular" then UDim.new(1, 0) else UDim.new(0, radius - size * 2)
	corner.Parent = frame

	return frame, stroke
end

local function makeGlow(parent: Instance, radiusKey: "Size70" | "Size146" | "Size198", size: UDim2, pos: UDim2, color: Color3, transparency: number, gradient: any?)
	local info = GLOW_ASSETS[radiusKey]
	local img = Instance.new("ImageLabel")
	img.Name = "Glow"
	img.Image = info.id
	img.ImageColor3 = color
	img.ImageTransparency = transparency
	img.ScaleType = Enum.ScaleType.Slice
	img.SliceCenter = Rect.new(Vector2.new(info.center, info.center), Vector2.new(info.center, info.center))
	img.Size = size
	img.Position = pos
	img.BackgroundTransparency = 1
	img.Parent = parent

	onScaleChanged(function(s)
		img.SliceScale = s * 0.1 + 0.9
	end)

	local grad: UIGradient? = nil
	if gradient then
		grad = Instance.new("UIGradient")
		grad.Color = gradient.color
		if gradient.transparency then grad.Transparency = gradient.transparency end
		if gradient.rotation then grad.Rotation = gradient.rotation end
		grad.Parent = img
	end

	return img, grad
end

local function attachAcrylic(parentFrame: Frame): (boolean, number?) -> ()
	local model = trackInst(Instance.new("Model"))
	model.Name = "OrcaAcrylic"

	local function makePart(name: string, meshType: Enum.MeshType, offset: Vector3, isSide: boolean): Part
		local p = Instance.new("Part")
		p.Name = name
		p.Color = Color3.new(0, 0, 0)
		p.Material = Enum.Material.Glass
		p.Size = isSide and Vector3.new(0, 1, 1) or Vector3.new(1, 1, 0)
		p.Anchored = true
		p.CanCollide = false
		p.Locked = true
		p.CastShadow = false
		p.Transparency = 0.999
		local mesh = Instance.new("SpecialMesh")
		mesh.MeshType = meshType
		mesh.Offset = offset
		mesh.Parent = p
		p.Parent = model
		return p
	end

	local horiz = makePart("Horizontal", Enum.MeshType.Brick, Vector3.new(0, 0, -0.000001), false)
	local vert = makePart("Vertical", Enum.MeshType.Brick, Vector3.new(0, 0, 0.000001), false)
	local topRight = makePart("TopRight", Enum.MeshType.Cylinder, Vector3.zero, true)
	local topLeft = makePart("TopLeft", Enum.MeshType.Cylinder, Vector3.zero, true)
	local botRight = makePart("BottomRight", Enum.MeshType.Cylinder, Vector3.zero, true)
	local botLeft = makePart("BottomLeft", Enum.MeshType.Cylinder, Vector3.zero, true)

	local active = false
	local distance = 0.001
	local cornerRadius = 16
	local rot90 = CFrame.Angles(0, math.rad(90), 0)

	local function screenToWorld(v2: Vector2): Vector3
		local cam = Workspace.CurrentCamera
		if not cam then return Vector3.zero end
		local ray = cam:ScreenPointToRay(v2.X, v2.Y)
		return ray.Origin + ray.Direction * distance
	end

	local function updateBlur()
		if not active then return end
		local cam = Workspace.CurrentCamera
		if not cam then return end
		local vp = cam.ViewportSize
		local inset = mapNumber(vp.Y, 0, 2560, 8, 56)
		local absSize = parentFrame.AbsoluteSize - Vector2.new(inset, inset)
		local absCenter = parentFrame.AbsolutePosition + parentFrame.AbsoluteSize / 2
		if absSize.X <= 0 or absSize.Y <= 0 then
			model.Parent = nil
			return
		end
		model.Parent = Workspace
		local tl2 = Vector2.new(math.ceil(absCenter.X - absSize.X / 2), math.ceil(absCenter.Y - absSize.Y / 2))
		local tr2 = tl2 + Vector2.new(absSize.X, 0)
		local br2 = tl2 + absSize
		local r2 = tl2 + Vector2.new(cornerRadius, 0)

		local tl3 = screenToWorld(tl2)
		local tr3 = screenToWorld(tr2)
		local br3 = screenToWorld(br2)
		local r3 = screenToWorld(r2)

		local rad = (r3 - tl3).Magnitude
		local w = (tr3 - tl3).Magnitude
		local h = (tr3 - br3).Magnitude
		local cf = CFrame.fromMatrix((tl3 + br3) / 2, cam.CFrame.XVector, cam.CFrame.YVector, cam.CFrame.ZVector)

		horiz.CFrame = cf
		;(horiz:FindFirstChildOfClass("SpecialMesh") :: SpecialMesh).Scale = Vector3.new(w - rad * 2, h, 0)
		vert.CFrame = cf
		;(vert:FindFirstChildOfClass("SpecialMesh") :: SpecialMesh).Scale = Vector3.new(w, h - rad * 2, 0)

		topLeft.CFrame = cf * CFrame.new(-w / 2 + rad, h / 2 - rad, 0) * rot90
		;(topLeft:FindFirstChildOfClass("SpecialMesh") :: SpecialMesh).Scale = Vector3.new(0, rad * 2, rad * 2)
		topRight.CFrame = cf * CFrame.new(w / 2 - rad, h / 2 - rad, 0) * rot90
		;(topRight:FindFirstChildOfClass("SpecialMesh") :: SpecialMesh).Scale = Vector3.new(0, rad * 2, rad * 2)
		botLeft.CFrame = cf * CFrame.new(-w / 2 + rad, -h / 2 + rad, 0) * rot90
		;(botLeft:FindFirstChildOfClass("SpecialMesh") :: SpecialMesh).Scale = Vector3.new(0, rad * 2, rad * 2)
		botRight.CFrame = cf * CFrame.new(w / 2 - rad, -h / 2 + rad, 0) * rot90
		;(botRight:FindFirstChildOfClass("SpecialMesh") :: SpecialMesh).Scale = Vector3.new(0, rad * 2, rad * 2)
	end

	local camConns: { RBXScriptConnection } = {}
	local function bindCam()
		for _, c in ipairs(camConns) do c:Disconnect() end
		table.clear(camConns)
		local cam = Workspace.CurrentCamera
		if cam then
			table.insert(camConns, cam:GetPropertyChangedSignal("CFrame"):Connect(updateBlur))
			table.insert(camConns, cam:GetPropertyChangedSignal("FieldOfView"):Connect(updateBlur))
			table.insert(camConns, cam:GetPropertyChangedSignal("ViewportSize"):Connect(updateBlur))
		end
	end
	trackConn(Workspace:GetPropertyChangedSignal("CurrentCamera"):Connect(bindCam))
	bindCam()
	trackConn(parentFrame:GetPropertyChangedSignal("AbsoluteSize"):Connect(updateBlur))
	trackConn(parentFrame:GetPropertyChangedSignal("AbsolutePosition"):Connect(updateBlur))

	return function(enable: boolean, radius: number?)
		cornerRadius = radius or 16
		active = enable
		if enable then
			updateBlur()
		else
			model.Parent = nil
		end
	end
end

-- Card builder (handles slide-in/out spring animation, glow, fill, border, acrylic, and theme updates)
local function createCard(parent: Instance, cfg: {
	index: number,
	page: string,
	size: UDim2,
	position: UDim2,
	getTheme: (fullTheme: any) -> any,
})
	local frame = Instance.new("Frame")
	frame.Name = "Card_" .. cfg.page .. "_" .. tostring(cfg.index)
	frame.AnchorPoint = Vector2.new(0, 1)
	frame.Size = cfg.size
	frame.Position = cfg.position
	frame.BackgroundTransparency = 1
	frame.Parent = parent

	local closedPos = UDim2.new(UDim.new(0, 0), cfg.position.Y)
		- px((cfg.size.X.Offset + 48) * 2 - cfg.position.X.Offset, 0)
		- px(cfg.size.X.Offset + 48 * 2, 0)

	local initTheme = cfg.getTheme(Store.getTheme())
	local glowImg, glowGrad = makeGlow(
		frame,
		"Size198",
		UDim2.new(1, 100, 1, 96),
		px(-50, -28),
		initTheme.dropshadow,
		initTheme.dropshadowTransparency,
		initTheme.dropshadowGradient
	)

	local fill = Instance.new("Frame")
	fill.Name = "Fill"
	fill.Size = scale(1, 1)
	fill.BackgroundColor3 = initTheme.background
	fill.BackgroundTransparency = initTheme.transparency
	fill.BorderSizePixel = 0
	fill.Parent = frame
	makeCorner(fill, 16)

	local fillGrad = Instance.new("UIGradient")
	fillGrad.Parent = fill

	local borderFrame, borderStroke = makeBorder(frame, 1, 16, initTheme.foreground, 0.8)
	local setAcrylic = attachAcrylic(frame)

	local content = Instance.new("Frame")
	content.Name = "Content"
	content.Size = scale(1, 1)
	content.BackgroundTransparency = 1
	content.Parent = frame

	local function applyCardTheme()
		local th = cfg.getTheme(Store.getTheme())
		glowImg.ImageColor3 = th.dropshadow
		glowImg.ImageTransparency = th.dropshadowTransparency
		if glowGrad then
			glowGrad:Destroy()
			glowGrad = nil
		end
		if th.dropshadowGradient then
			local g = Instance.new("UIGradient")
			g.Color = th.dropshadowGradient.color
			if th.dropshadowGradient.transparency then g.Transparency = th.dropshadowGradient.transparency end
			if th.dropshadowGradient.rotation then g.Rotation = th.dropshadowGradient.rotation end
			g.Parent = glowImg
			glowGrad = g
		end

		fill.BackgroundColor3 = th.background
		fill.BackgroundTransparency = th.transparency
		if th.backgroundGradient then
			fillGrad.Enabled = true
			fillGrad.Color = th.backgroundGradient.color
			fillGrad.Transparency = th.backgroundGradient.transparency or NumberSequence.new(0)
			fillGrad.Rotation = th.backgroundGradient.rotation or 0
		else
			fillGrad.Enabled = false
		end

		borderFrame.Visible = th.outlined == true
		borderStroke.Color = th.foreground
		setAcrylic(th.acrylic == true and State.options.config.acrylicBlur == true and State.dashboard.isOpen, 16)
	end

	local posSpring = createSpringAnimator(closedPos, function(v)
		frame.Position = v
	end)

	local delayThread: thread? = nil
	local function updateOpenState()
		local shouldOpen = State.dashboard.isOpen and State.dashboard.page == cfg.page
		if delayThread then
			task.cancel(delayThread)
			delayThread = nil
		end
		delayThread = task.delay(cfg.index * 0.04, function()
			posSpring:setGoal(shouldOpen and cfg.position or closedPos, { frequency = 2, dampingRatio = 0.8 })
		end)
		applyCardTheme()
	end

	subscribe(function(key)
		if key == "dashboard:open" or key == "dashboard:page" then
			updateOpenState()
		elseif key == "options:theme" or key == "options:config" then
			applyCardTheme()
		end
	end)
	applyCardTheme()

	return content, frame
end

-- BrightButton helper
local function createBrightButton(parent: Instance, cfg: {
	size: UDim2,
	position: UDim2,
	radius: number?,
	onActivate: (() -> ())?,
	onHover: ((hovered: boolean) -> ())?,
})
	local radius = cfg.radius or 8
	local root = Instance.new("Frame")
	root.Size = cfg.size
	root.Position = cfg.position
	root.BackgroundTransparency = 1
	root.Parent = parent

	local glowImg = makeGlow(root, "Size70", UDim2.new(1, 36, 1, 36), px(-18, 5 - 18), hex("#FFFFFF"), 0)

	local fill = Instance.new("Frame")
	fill.Size = scale(1, 1)
	fill.BackgroundColor3 = hex("#FFFFFF")
	fill.BorderSizePixel = 0
	fill.Parent = root
	makeCorner(fill, radius)

	local borderFrame, borderStroke = makeBorder(root, 1, radius, hex("#FFFFFF"), 0.8)

	local btn = Instance.new("TextButton")
	btn.Text = ""
	btn.AutoButtonColor = false
	btn.Size = scale(1, 1)
	btn.BackgroundTransparency = 1
	btn.ZIndex = 5
	btn.Parent = root

	if cfg.onActivate then
		trackConn(btn.Activated:Connect(cfg.onActivate))
	end
	if cfg.onHover then
		trackConn(btn.MouseEnter:Connect(function() cfg.onHover(true) end))
		trackConn(btn.MouseLeave:Connect(function() cfg.onHover(false) end))
	end

	return {
		root = root,
		glow = glowImg,
		fill = fill,
		border = borderFrame,
		borderStroke = borderStroke,
		button = btn,
		setAppearance = function(color: Color3, transparency: number, borderEnabled: boolean, borderColor: Color3)
			glowImg.ImageColor3 = color
			glowImg.ImageTransparency = transparency
			fill.BackgroundColor3 = color
			fill.BackgroundTransparency = transparency
			borderFrame.Visible = borderEnabled
			borderStroke.Color = borderColor
		end,
	}
end

--------------------------------------------------------------------------------
-- Build Root ScreenGui & Responsive Viewport Scaling
--------------------------------------------------------------------------------
local ScreenGui = trackInst(Instance.new("ScreenGui"))
ScreenGui.Name = "Orca"
ScreenGui.IgnoreGuiInset = true
ScreenGui.ResetOnSpawn = false
ScreenGui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
ScreenGui.DisplayOrder = 7

do
	local protect = (syn and syn.protect_gui) or protect_gui
	if protect then
		pcall(protect, ScreenGui)
	end
	if IS_STUDIO then
		ScreenGui.Parent = LocalPlayer:WaitForChild("PlayerGui")
	elseif gethui then
		ScreenGui.Parent = gethui()
	else
		local ok = pcall(function()
			ScreenGui.Parent = game:GetService("CoreGui")
		end)
		if not ok then
			ScreenGui.Parent = LocalPlayer:WaitForChild("PlayerGui")
		end
	end
end

-- Bottom Gradient Backdrop
local Backdrop = Instance.new("Frame")
Backdrop.Name = "Backdrop"
Backdrop.Size = scale(1, 1)
Backdrop.BackgroundColor3 = hex("#000000")
Backdrop.BackgroundTransparency = 1
Backdrop.BorderSizePixel = 0
Backdrop.Parent = ScreenGui
do
	local grad = Instance.new("UIGradient")
	grad.Transparency = NumberSequence.new(1, 0.25)
	grad.Rotation = 90
	grad.Parent = Backdrop
end

local backdropSpring = createSpringAnimator(1, function(t)
	Backdrop.BackgroundTransparency = t
end)

-- Main Canvas with responsive padding (top=48, left=48, right=48, bottom=dynamic)
local MainCanvas = Instance.new("Frame")
MainCanvas.Name = "MainCanvas"
MainCanvas.Size = scale(1, 1)
MainCanvas.BackgroundTransparency = 1
MainCanvas.Parent = ScreenGui

local MainPadding = Instance.new("UIPadding")
MainPadding.PaddingTop = UDim.new(0, 48)
MainPadding.PaddingLeft = UDim.new(0, 48)
MainPadding.PaddingRight = UDim.new(0, 48)
MainPadding.PaddingBottom = UDim.new(0, 48)
MainPadding.Parent = MainCanvas

local PagesContainer = Instance.new("Frame")
PagesContainer.Name = "PagesContainer"
PagesContainer.Size = scale(1, 1)
PagesContainer.BackgroundTransparency = 1
PagesContainer.Parent = MainCanvas

local PagesPadding = Instance.new("UIPadding")
PagesPadding.PaddingBottom = UDim.new(0, 56 + 48)
PagesPadding.Parent = PagesContainer

local function updateViewportMetrics()
	local cam = Workspace.CurrentCamera
	if not cam then return end
	local h = cam.ViewportSize.Y
	local s = computeScale(h)
	local pad = computeBottomPadding(h)
	currentScale = s
	MainPadding.PaddingBottom = UDim.new(0, pad)
	PagesPadding.PaddingBottom = UDim.new(0, 56 + pad)
	for _, fn in ipairs(scaleListeners) do
		fn(s)
	end
end

local function bindCameraViewport()
	local cam = Workspace.CurrentCamera
	if cam then
		trackConn(cam:GetPropertyChangedSignal("ViewportSize"):Connect(updateViewportMetrics))
	end
	updateViewportMetrics()
end
trackConn(Workspace:GetPropertyChangedSignal("CurrentCamera"):Connect(bindCameraViewport))
bindCameraViewport()

subscribe(function(key)
	if key == "dashboard:open" then
		backdropSpring:setGoal(State.dashboard.isOpen and 0 or 1)
	end
end)

--------------------------------------------------------------------------------
-- View: Hint (Bottom Right)
--------------------------------------------------------------------------------
do
	local hintLabel = Instance.new("TextLabel")
	hintLabel.Name = "Hint"
	hintLabel.RichText = true
	hintLabel.Text = ""
	hintLabel.TextXAlignment = Enum.TextXAlignment.Right
	hintLabel.TextYAlignment = Enum.TextYAlignment.Bottom
	hintLabel.TextColor3 = hex("#FFFFFF")
	hintLabel.TextTransparency = 1
	hintLabel.Font = Enum.Font.GothamSemibold
	hintLabel.TextSize = 18
	hintLabel.Size = scale(0, 0)
	hintLabel.Position = UDim2.new(1, 0, 1, 48)
	hintLabel.BackgroundTransparency = 1
	hintLabel.Parent = PagesContainer

	local uiScale = Instance.new("UIScale")
	uiScale.Parent = hintLabel
	onScaleChanged(function(s) uiScale.Scale = s end)

	local transSpring = createSpringAnimator(1, function(v) hintLabel.TextTransparency = v end)
	local posSpring = createSpringAnimator(UDim2.new(1, 0, 1, 48), function(v) hintLabel.Position = v end)

	local hideThread: thread? = nil
	local function updateHint()
		if hideThread then
			task.cancel(hideThread)
			hideThread = nil
		end
		local active = State.dashboard.hint ~= nil and State.dashboard.isOpen
		if active then
			hintLabel.Text = State.dashboard.hint :: string
			transSpring:setGoal(0.4)
			posSpring:setGoal(scale(1, 1))
		else
			hideThread = task.delay(0.5, function()
				transSpring:setGoal(1)
				posSpring:setGoal(UDim2.new(1, 0, 1, 48))
			end)
		end
	end

	subscribe(function(key)
		if key == "dashboard:hint" or key == "dashboard:open" then
			updateHint()
		end
	end)
end

--------------------------------------------------------------------------------
-- View: Clock (Bottom Left)
--------------------------------------------------------------------------------
do
	local BASE_SIZE = px(56, 56)
	local TEXT_PADDING = 14

	local function getTimeText(): string
		return (os.date("%I:%M %p"):gsub("^0([0-9])", "%1"))
	end

	local clockFrame = Instance.new("Frame")
	clockFrame.Name = "Clock"
	clockFrame.AnchorPoint = Vector2.new(0, 1)
	clockFrame.Position = UDim2.new(0, 0, 1, 48 + 56 + 20)
	clockFrame.Size = BASE_SIZE
	clockFrame.BackgroundTransparency = 1
	clockFrame.Parent = MainCanvas

	local glowImg, glowGrad = makeGlow(clockFrame, "Size146", UDim2.new(1, 80, 0, 146), px(-40, -20), hex("#181818"), 0)

	local fill = Instance.new("Frame")
	fill.Size = scale(1, 1)
	fill.BorderSizePixel = 0
	fill.Parent = clockFrame
	makeCorner(fill, 8)
	local fillGrad = Instance.new("UIGradient")
	fillGrad.Parent = fill

	local borderFrame, borderStroke = makeBorder(clockFrame, 1, 8, hex("#FFFFFF"), 0.8)
	local setAcrylic = attachAcrylic(clockFrame)

	local icon = Instance.new("ImageLabel")
	icon.Image = "rbxassetid://8992234911"
	icon.Size = px(36, 36)
	icon.Position = px(10, 10)
	icon.BackgroundTransparency = 1
	icon.Parent = clockFrame

	local label = Instance.new("TextLabel")
	label.Font = Enum.Font.GothamBold
	label.TextSize = 20
	label.TextXAlignment = Enum.TextXAlignment.Left
	label.TextYAlignment = Enum.TextYAlignment.Center
	label.Size = px(0, 0)
	label.Position = px(51, 27)
	label.BackgroundTransparency = 1
	label.Parent = clockFrame

	local posSpring = createSpringAnimator(UDim2.new(0, 0, 1, 48 + 56 + 20), function(v)
		clockFrame.Position = v
	end)

	local function refreshTime()
		local str = getTimeText()
		label.Text = str
		local sz = TextService:GetTextSize(str, 20, Enum.Font.GothamBold, Vector2.new(200, 56))
		clockFrame.Size = BASE_SIZE + px(sz.X + TEXT_PADDING, 0)
	end

	local function applyClockTheme()
		local th = Store.getTheme().clock
		glowImg.ImageColor3 = th.dropshadow
		glowImg.ImageTransparency = th.transparency
		if glowGrad then glowGrad:Destroy(); glowGrad = nil end
		if th.dropshadowGradient then
			local g = Instance.new("UIGradient")
			g.Color = th.dropshadowGradient.color
			if th.dropshadowGradient.transparency then g.Transparency = th.dropshadowGradient.transparency end
			if th.dropshadowGradient.rotation then g.Rotation = th.dropshadowGradient.rotation end
			g.Parent = glowImg
			glowGrad = g
		end
		fill.BackgroundColor3 = th.background
		fill.BackgroundTransparency = th.transparency
		if th.backgroundGradient then
			fillGrad.Enabled = true
			fillGrad.Color = th.backgroundGradient.color
			fillGrad.Transparency = th.backgroundGradient.transparency or NumberSequence.new(0)
			fillGrad.Rotation = th.backgroundGradient.rotation or 0
		else
			fillGrad.Enabled = false
		end
		borderFrame.Visible = th.outlined == true
		borderStroke.Color = th.foreground
		icon.ImageColor3 = th.foreground
		label.TextColor3 = th.foreground
		setAcrylic(th.acrylic == true and State.options.config.acrylicBlur == true and State.dashboard.isOpen, 8)
	end

	refreshTime()
	applyClockTheme()

	task.spawn(function()
		while ScreenGui.Parent do
			refreshTime()
			task.wait(1)
		end
	end)

	subscribe(function(key)
		if key == "dashboard:open" then
			posSpring:setGoal(State.dashboard.isOpen and UDim2.new(0, 0, 1, 0) or UDim2.new(0, 0, 1, 48 + 56 + 20))
			applyClockTheme()
		elseif key == "options:theme" or key == "options:config" then
			applyClockTheme()
		end
	end)
end

--------------------------------------------------------------------------------
-- View: Navbar (Bottom Center)
--------------------------------------------------------------------------------
do
	local NAVBAR_SIZE = px(400, 56)
	local TAB_SIZE = px(100, 56)

	local navbar = Instance.new("Frame")
	navbar.Name = "Navbar"
	navbar.Size = NAVBAR_SIZE
	navbar.AnchorPoint = Vector2.new(0.5, 1)
	navbar.Position = UDim2.new(0.5, 0, 1, 48 + 56 + 20)
	navbar.BackgroundTransparency = 1
	navbar.Parent = MainCanvas

	local glowImg, glowGrad = makeGlow(navbar, "Size146", UDim2.new(1, 80, 0, 146), px(-40, -20), hex("#181818"), 0)

	local tabGlow = Instance.new("ImageLabel")
	tabGlow.Image = "rbxassetid://8992238178"
	tabGlow.Size = px(148, 104)
	tabGlow.AnchorPoint = Vector2.new(0.5, 0)
	tabGlow.BackgroundTransparency = 1
	tabGlow.Parent = navbar

	local fill = Instance.new("Frame")
	fill.Size = scale(1, 1)
	fill.BorderSizePixel = 0
	fill.Parent = navbar
	makeCorner(fill, 8)
	local fillGrad = Instance.new("UIGradient")
	fillGrad.Parent = fill

	local sliderClip = Instance.new("Frame")
	sliderClip.Size = px(100, 56)
	sliderClip.ClipsDescendants = true
	sliderClip.BackgroundTransparency = 1
	sliderClip.Parent = navbar

	local sliderGradientFrame = Instance.new("Frame")
	sliderGradientFrame.Size = NAVBAR_SIZE
	sliderGradientFrame.BackgroundColor3 = hex("#FFFFFF")
	sliderGradientFrame.BorderSizePixel = 0
	sliderGradientFrame.Parent = sliderClip
	makeCorner(sliderGradientFrame, 8)
	local sliderGrad = Instance.new("UIGradient")
	sliderGrad.Parent = sliderGradientFrame

	local borderFrame, borderStroke = makeBorder(navbar, 1, 8, hex("#FFFFFF"), 0.8)
	local setAcrylic = attachAcrylic(navbar)

	local posSpring = createSpringAnimator(UDim2.new(0.5, 0, 1, 48 + 56 + 20), function(v)
		navbar.Position = v
	end)

	local tabSprites: { [string]: { icon: ImageLabel, hovered: boolean, transSpring: any } } = {}

	local slideSpring = createSpringAnimator(0, function(x)
		tabGlow.Position = UDim2.new(x + 0.125, 0, 0, -18)
		local th = Store.getTheme().navbar
		tabGlow.ImageColor3 = getColorInSequence(th.accentGradient.color, x + 0.125)
		local quantized = math.round(x * 800) / 800
		sliderClip.Position = scale(quantized, 0)
		sliderGradientFrame.Position = scale(-4 * quantized, 0)
	end)

	for _, page in ipairs({ DashboardPage.Home, DashboardPage.Apps, DashboardPage.Scripts, DashboardPage.Options }) do
		local idx = PAGE_TO_INDEX[page]
		local btn = Instance.new("TextButton")
		btn.Name = "Tab_" .. page
		btn.Text = ""
		btn.AutoButtonColor = false
		btn.Size = TAB_SIZE
		btn.Position = scale(idx / 4, 0)
		btn.BackgroundTransparency = 1
		btn.ZIndex = 3
		btn.Parent = navbar

		local ico = Instance.new("ImageLabel")
		ico.Image = PAGE_TO_ICON[page]
		ico.Size = px(36, 36)
		ico.Position = scale(0.5, 0.5)
		ico.AnchorPoint = Vector2.new(0.5, 0.5)
		ico.BackgroundTransparency = 1
		ico.Parent = btn

		local sp = createSpringAnimator(0.75, function(v)
			ico.ImageTransparency = v
		end)
		local entry = { icon = ico, hovered = false, transSpring = sp }
		tabSprites[page] = entry

		trackConn(btn.Activated:Connect(function()
			Store.setPage(page)
		end))
		trackConn(btn.MouseEnter:Connect(function()
			entry.hovered = true
			local isActive = State.dashboard.isOpen and State.dashboard.page == page
			sp:setGoal(isActive and 0 or 0.5)
		end))
		trackConn(btn.MouseLeave:Connect(function()
			entry.hovered = false
			local isActive = State.dashboard.isOpen and State.dashboard.page == page
			sp:setGoal(isActive and 0 or 0.75)
		end))
	end

	local function applyNavbarTheme()
		local th = Store.getTheme().navbar
		glowImg.ImageColor3 = th.dropshadow
		glowImg.ImageTransparency = th.transparency
		if glowGrad then glowGrad:Destroy(); glowGrad = nil end
		if th.dropshadowGradient then
			local g = Instance.new("UIGradient")
			g.Color = th.dropshadowGradient.color
			if th.dropshadowGradient.transparency then g.Transparency = th.dropshadowGradient.transparency end
			if th.dropshadowGradient.rotation then g.Rotation = th.dropshadowGradient.rotation end
			g.Parent = glowImg
			glowGrad = g
		end
		tabGlow.ImageTransparency = th.glowTransparency
		tabGlow.ImageColor3 = getColorInSequence(th.accentGradient.color, slideSpring:getValue() + 0.125)
		fill.BackgroundColor3 = th.background
		fill.BackgroundTransparency = th.transparency
		if th.backgroundGradient then
			fillGrad.Enabled = true
			fillGrad.Color = th.backgroundGradient.color
			fillGrad.Transparency = th.backgroundGradient.transparency or NumberSequence.new(0)
			fillGrad.Rotation = th.backgroundGradient.rotation or 0
		else
			fillGrad.Enabled = false
		end
		sliderGrad.Color = th.accentGradient.color
		sliderGrad.Transparency = th.accentGradient.transparency or NumberSequence.new(0)
		sliderGrad.Rotation = th.accentGradient.rotation or 0
		borderFrame.Visible = th.outlined == true
		borderStroke.Color = th.foreground
		for page, entry in pairs(tabSprites) do
			entry.icon.ImageColor3 = th.foreground
			local isActive = State.dashboard.isOpen and State.dashboard.page == page
			entry.transSpring:setGoal(isActive and 0 or (entry.hovered and 0.5 or 0.75))
		end
		setAcrylic(th.acrylic == true and State.options.config.acrylicBlur == true and State.dashboard.isOpen, 8)
	end

	subscribe(function(key)
		if key == "dashboard:open" or key == "dashboard:page" then
			posSpring:setGoal(State.dashboard.isOpen and UDim2.new(0.5, 0, 1, 0) or UDim2.new(0.5, 0, 1, 48 + 56 + 20))
			slideSpring:setGoal(PAGE_TO_INDEX[State.dashboard.page] / 4, { frequency = 3.9, dampingRatio = 0.76 })
			applyNavbarTheme()
		elseif key == "options:theme" or key == "options:config" then
			applyNavbarTheme()
		end
	end)
	applyNavbarTheme()
end

--------------------------------------------------------------------------------
-- Parallax Helper (shared by Title card & ScriptCards)
--------------------------------------------------------------------------------
local parallaxOffset = Vector2.new(0, 0)
local parallaxCallbacks: { (off: Vector2) -> () } = {}
do
	local pxSpring = createSpringAnimator(Vector2.new(0, 0), function(v: Vector2)
		parallaxOffset = v
		for _, fn in ipairs(parallaxCallbacks) do
			fn(v)
		end
	end)
	trackConn(UserInputService.InputChanged:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseMovement then
			local cam = Workspace.CurrentCamera
			if not cam then return end
			local vp = cam.ViewportSize
			if vp.X > 0 and vp.Y > 0 then
				local norm = Vector2.new(
					(input.Position.X - vp.X / 2) / vp.X,
					(input.Position.Y - vp.Y / 2) / vp.Y
				)
				pxSpring:setGoal(norm, { dampingRatio = 5 })
			end
		end
	end))
end

local function onParallax(fn: (off: Vector2) -> ())
	table.insert(parallaxCallbacks, fn)
	fn(parallaxOffset)
end

--------------------------------------------------------------------------------
-- Page 1: HOME
--------------------------------------------------------------------------------
do
	local homeCanvas = Instance.new("Frame")
	homeCanvas.Name = "HomePage"
	homeCanvas.Size = scale(1, 1)
	homeCanvas.Position = scale(0, 1)
	homeCanvas.AnchorPoint = Vector2.new(0, 1)
	homeCanvas.BackgroundTransparency = 1
	homeCanvas.Parent = PagesContainer

	local homeScale = Instance.new("UIScale")
	homeScale.Parent = homeCanvas
	onScaleChanged(function(s) homeScale.Scale = s end)

	-- Card 0: Title Card
	do
		local content = createCard(homeCanvas, {
			index = 0,
			page = DashboardPage.Home,
			size = px(326, 184),
			position = UDim2.new(0, 0, 1, -648 - 48),
			getTheme = function(t) return t.home.title end,
		})

		local bgImg = Instance.new("ImageLabel")
		bgImg.Image = "rbxassetid://9049308243"
		bgImg.ImageRectSize = Vector2.new(652, 368) - Vector2.new(60, 60)
		bgImg.ScaleType = Enum.ScaleType.Crop
		bgImg.Size = scale(1, 1)
		bgImg.BackgroundTransparency = 1
		bgImg.Parent = content
		makeCorner(bgImg, 12)
		onParallax(function(off)
			bgImg.ImageRectOffset = Vector2.new(30, 30) + off * Vector2.new(30, 30)
		end)

		local overlayImg = Instance.new("ImageLabel")
		overlayImg.Image = "rbxassetid://9048947177"
		overlayImg.Size = scale(1, 1)
		overlayImg.ImageTransparency = 0.3
		overlayImg.BackgroundTransparency = 1
		overlayImg.Parent = content
		makeCorner(overlayImg, 12)

		local pad = Instance.new("Frame")
		pad.Size = scale(1, 1)
		pad.BackgroundTransparency = 1
		pad.Parent = content
		local uiPad = Instance.new("UIPadding")
		uiPad.PaddingTop = UDim.new(0, 24)
		uiPad.PaddingLeft = UDim.new(0, 24)
		uiPad.Parent = pad

		local lines = {
			{ index = 0, text = "Orca", font = Enum.Font.GothamBlack, size = 20, pos = px(0, 0), trans = 0 },
			{ index = 1, text = VERSION_TAG, font = Enum.Font.GothamBold, size = 16, pos = px(0, 40), trans = 0 },
			{ index = 2, text = "By 0866", font = Enum.Font.GothamBold, size = 16, pos = px(0, 63), trans = 0.15 },
			{ index = 3, text = "Pls star repo", font = Enum.Font.GothamBold, size = 16, pos = px(0, 86), trans = 0.3 },
			{ index = 4, text = "richie0866/orca", font = Enum.Font.GothamBold, size = 16, pos = UDim2.new(0, 0, 1, -40), trans = 0.45 },
		}

		for _, info in ipairs(lines) do
			local lbl = Instance.new("TextLabel")
			lbl.Text = info.text
			lbl.Font = info.font
			lbl.TextSize = info.size
			lbl.TextColor3 = Store.getTheme().home.title.foreground
			lbl.TextTransparency = 1
			lbl.TextXAlignment = Enum.TextXAlignment.Left
			lbl.TextYAlignment = Enum.TextYAlignment.Top
			lbl.Size = px(200, 24)
			lbl.Position = info.pos - px(24, 0)
			lbl.BackgroundTransparency = 1
			lbl.Parent = pad

			local tSp = createSpringAnimator(1, function(v) lbl.TextTransparency = v end)
			local pSp = createSpringAnimator(info.pos - px(24, 0), function(v) lbl.Position = v end)
			local th: thread? = nil

			local function sync()
				lbl.TextColor3 = Store.getTheme().home.title.foreground
				local open = State.dashboard.isOpen and State.dashboard.page == DashboardPage.Home
				if th then task.cancel(th); th = nil end
				if open then
					th = task.delay(info.index * 0.1 + 0.3, function()
						tSp:setGoal(info.trans, { frequency = 2 })
						pSp:setGoal(info.pos)
					end)
				else
					tSp:setGoal(1, { frequency = 2 })
					pSp:setGoal(info.pos - px(24, 0))
				end
			end

			subscribe(function(key)
				if key == "dashboard:open" or key == "dashboard:page" or key == "options:theme" then
					sync()
				end
			end)
			sync()
		end
	end

	-- Card 1: Profile Card (Avatar, Username, Info, Sliders with TextBoxes, Actions [Ghost & Freecam only])
	do
		local content = createCard(homeCanvas, {
			index = 1,
			page = DashboardPage.Home,
			size = px(326, 648),
			position = UDim2.new(0, 0, 1, 0),
			getTheme = function(t) return t.home.profile end,
		})

		local body = Instance.new("Frame")
		body.Size = scale(1, 1)
		body.BackgroundTransparency = 1
		body.Parent = content
		local pad = Instance.new("UIPadding")
		pad.PaddingLeft = UDim.new(0, 24)
		pad.PaddingRight = UDim.new(0, 24)
		pad.Parent = body

		-- Avatar
		local avWrap = Instance.new("Frame")
		avWrap.AnchorPoint = Vector2.new(0.5, 0)
		avWrap.Size = px(186, 186)
		avWrap.Position = UDim2.new(0.5, 0, 0, 24)
		avWrap.BackgroundTransparency = 1
		avWrap.Parent = body

		local avImg = Instance.new("ImageLabel")
		avImg.Image = "https://www.roblox.com/headshot-thumbnail/image?userId=" .. tostring(LocalPlayer.UserId) .. "&width=150&height=150&format=png"
		avImg.Size = px(150, 150)
		avImg.Position = px(18, 18)
		avImg.Parent = avWrap
		makeCorner(avImg, "circular")

		local _, avStroke = makeBorder(avWrap, 4, "circular", hex("#FFFFFF"), 0)
		local avGrad = Instance.new("UIGradient")
		avGrad.Parent = avStroke

		-- Username
		local nameWrap = Instance.new("Frame")
		nameWrap.AnchorPoint = Vector2.new(0.5, 0)
		nameWrap.Size = px(278, 49)
		nameWrap.Position = UDim2.new(0.5, 0, 0, 231)
		nameWrap.BackgroundTransparency = 1
		nameWrap.Parent = body

		local dispLbl = Instance.new("TextLabel")
		dispLbl.Font = Enum.Font.GothamBlack
		dispLbl.Text = LocalPlayer.DisplayName
		dispLbl.TextSize = 20
		dispLbl.TextXAlignment = Enum.TextXAlignment.Center
		dispLbl.TextYAlignment = Enum.TextYAlignment.Top
		dispLbl.Size = scale(1, 1)
		dispLbl.BackgroundTransparency = 1
		dispLbl.Parent = nameWrap

		local userLbl = Instance.new("TextLabel")
		userLbl.Font = Enum.Font.GothamBold
		userLbl.Text = LocalPlayer.Name
		userLbl.TextSize = 16
		userLbl.TextXAlignment = Enum.TextXAlignment.Center
		userLbl.TextYAlignment = Enum.TextYAlignment.Bottom
		userLbl.TextTransparency = 0.7
		userLbl.Size = scale(1, 1)
		userLbl.BackgroundTransparency = 1
		userLbl.Parent = nameWrap

		-- Info (Joined / Friends joined / Friends online)
		local infoWrap = Instance.new("Frame")
		infoWrap.AnchorPoint = Vector2.new(0.5, 0)
		infoWrap.Size = px(278, 48)
		infoWrap.Position = UDim2.new(0.5, 0, 0, 300)
		infoWrap.BackgroundTransparency = 1
		infoWrap.Parent = body

		local div1 = Instance.new("Frame")
		div1.Size = px(0, 26)
		div1.Position = px(90, 11)
		div1.BackgroundTransparency = 1
		div1.Parent = infoWrap
		local div1Stroke = Instance.new("UIStroke")
		div1Stroke.Thickness = 0.5
		div1Stroke.Transparency = 0.7
		div1Stroke.Parent = div1

		local div2 = Instance.new("Frame")
		div2.Size = px(0, 26)
		div2.Position = px(187, 11)
		div2.BackgroundTransparency = 1
		div2.Parent = infoWrap
		local div2Stroke = Instance.new("UIStroke")
		div2Stroke.Thickness = 0.5
		div2Stroke.Transparency = 0.7
		div2Stroke.Parent = div2

		local joinedLbl = Instance.new("TextLabel")
		joinedLbl.Font = Enum.Font.GothamBold
		joinedLbl.Text = "Joined\n" .. tostring(os.date("%m/%d/%Y", os.time() - LocalPlayer.AccountAge * 86400))
		joinedLbl.TextSize = 13
		joinedLbl.TextXAlignment = Enum.TextXAlignment.Center
		joinedLbl.TextYAlignment = Enum.TextYAlignment.Center
		joinedLbl.Size = px(85, 48)
		joinedLbl.Position = px(0, 0)
		joinedLbl.BackgroundTransparency = 1
		joinedLbl.Parent = infoWrap

		local friendsJoinedLbl = Instance.new("TextLabel")
		friendsJoinedLbl.Font = Enum.Font.GothamBold
		friendsJoinedLbl.Text = "0 friends\njoined"
		friendsJoinedLbl.TextSize = 13
		friendsJoinedLbl.TextXAlignment = Enum.TextXAlignment.Center
		friendsJoinedLbl.TextYAlignment = Enum.TextYAlignment.Center
		friendsJoinedLbl.Size = px(85, 48)
		friendsJoinedLbl.Position = px(97, 0)
		friendsJoinedLbl.BackgroundTransparency = 1
		friendsJoinedLbl.Parent = infoWrap

		local friendsOnlineLbl = Instance.new("TextLabel")
		friendsOnlineLbl.Font = Enum.Font.GothamBold
		friendsOnlineLbl.Text = "0 friends\nonline"
		friendsOnlineLbl.TextSize = 13
		friendsOnlineLbl.TextXAlignment = Enum.TextXAlignment.Center
		friendsOnlineLbl.TextYAlignment = Enum.TextYAlignment.Center
		friendsOnlineLbl.Size = px(85, 48)
		friendsOnlineLbl.Position = px(193, 0)
		friendsOnlineLbl.BackgroundTransparency = 1
		friendsOnlineLbl.Parent = infoWrap

		local friendsLoaded = false
		task.spawn(function()
			local ok, list = pcall(function()
				return LocalPlayer:GetFriendsOnline()
			end)
			if ok and type(list) == "table" then
				local onlineCount = #list
				local samePlace = 0
				for _, f in ipairs(list) do
					if f.PlaceId ~= nil and f.PlaceId == game.PlaceId then
						samePlace += 1
					end
				end
				friendsJoinedLbl.Text = samePlace == 1 and "1 friend\njoined" or (tostring(samePlace) .. " friends\njoined")
				friendsOnlineLbl.Text = onlineCount == 1 and "1 friend\nonline" or (tostring(onlineCount) .. " friends\nonline")
			end
			friendsLoaded = true
			emit("friends:loaded")
		end)

		local infoItems = {
			{ lbl = joinedLbl, basePos = px(0, 0), delaySec = 0.4, needFriends = false },
			{ lbl = friendsJoinedLbl, basePos = px(97, 0), delaySec = 0.5, needFriends = true },
			{ lbl = friendsOnlineLbl, basePos = px(193, 0), delaySec = 0.6, needFriends = true },
		}
		for _, item in ipairs(infoItems) do
			item.lbl.TextTransparency = 1
			item.lbl.Position = item.basePos - px(20, 0)
			local tSp = createSpringAnimator(1, function(v) item.lbl.TextTransparency = v end)
			local pSp = createSpringAnimator(item.basePos - px(20, 0), function(v) item.lbl.Position = v end)
			local th: thread? = nil
			local function sync()
				local ready = State.dashboard.isOpen and State.dashboard.page == DashboardPage.Home and (not item.needFriends or friendsLoaded)
				if th then task.cancel(th); th = nil end
				if ready then
					th = task.delay(item.delaySec, function()
						tSp:setGoal(0.2)
						pSp:setGoal(item.basePos)
					end)
				else
					tSp:setGoal(1)
					pSp:setGoal(item.basePos - px(20, 0))
				end
			end
			subscribe(function(k)
				if k == "dashboard:open" or k == "dashboard:page" or k == "friends:loaded" then
					sync()
				end
			end)
			sync()
		end

		local function applyProfileHeaderTheme()
			local th = Store.getTheme().home.profile
			avImg.BackgroundColor3 = th.avatar.background
			avImg.BackgroundTransparency = th.avatar.transparency
			avGrad.Color = th.avatar.gradient.color
			if th.avatar.gradient.transparency then avGrad.Transparency = th.avatar.gradient.transparency end
			avGrad.Rotation = th.avatar.gradient.rotation or 0
			dispLbl.TextColor3 = th.foreground
			userLbl.TextColor3 = th.foreground
			div1Stroke.Color = th.foreground
			div2Stroke.Color = th.foreground
			joinedLbl.TextColor3 = th.foreground
			friendsJoinedLbl.TextColor3 = th.foreground
			friendsOnlineLbl.TextColor3 = th.foreground
		end
		subscribe(function(k)
			if k == "options:theme" then applyProfileHeaderTheme() end
		end)
		applyProfileHeaderTheme()

		-- Sliders with integrated editable TextBoxes (Flight, Speed, Jump)
		local slidersWrap = Instance.new("Frame")
		slidersWrap.Name = "Sliders"
		slidersWrap.Size = px(278, 187)
		slidersWrap.Position = px(0, 368)
		slidersWrap.BackgroundTransparency = 1
		slidersWrap.Parent = body

		local sliderSpecs = {
			{
				display = "Flight",
				hint = "<font face='GothamBlack'>Configure flight</font> in studs per second (click value to type)",
				jobName = "flight",
				units = "studs/s",
				min = 10,
				max = 200,
				y = 0,
			},
			{
				display = "Speed",
				hint = "<font face='GothamBlack'>Configure speed</font> in studs per second (click value to type)",
				jobName = "walkSpeed",
				units = "studs/s",
				min = 0,
				max = 100,
				y = 69,
			},
			{
				display = "Jump",
				hint = "<font face='GothamBlack'>Configure height</font> in studs (click value to type)",
				jobName = "jumpHeight",
				units = "studs",
				min = 0,
				max = 500,
				y = 138,
			},
		}

		for _, spec in ipairs(sliderSpecs) do
			local row = Instance.new("Frame")
			row.Size = px(278, 49)
			row.Position = px(0, spec.y)
			row.BackgroundTransparency = 1
			row.Parent = slidersWrap

			-- Left Slider + TextBox
			local sliderRoot = Instance.new("Frame")
			sliderRoot.Size = px(181, 49)
			sliderRoot.Position = px(0, 0)
			sliderRoot.BackgroundTransparency = 1
			sliderRoot.Parent = row

			local sGlow = makeGlow(sliderRoot, "Size70", UDim2.new(0, 36, 1, 36), px(-18, 5 - 18), hex("#FFFFFF"), 0)

			local sFillBg = Instance.new("Frame")
			sFillBg.Size = scale(1, 1)
			sFillBg.BorderSizePixel = 0
			sFillBg.Parent = sliderRoot
			makeCorner(sFillBg, 8)

			local indicatorClip = Instance.new("Frame")
			indicatorClip.Size = scale(0, 1)
			indicatorClip.ClipsDescendants = true
			indicatorClip.BackgroundTransparency = 1
			indicatorClip.Parent = sliderRoot

			local indicatorBar = Instance.new("Frame")
			indicatorBar.Size = px(181, 49)
			indicatorBar.BorderSizePixel = 0
			indicatorBar.Parent = indicatorClip
			makeCorner(indicatorBar, 8)

			local sBorder, sStroke = makeBorder(sliderRoot, 1, 8, hex("#FFFFFF"), 0.8)

			-- Editable TextBox sitting directly inside the slider (looks identical to TextLabel until clicked)
			local valueBox = Instance.new("TextBox")
			valueBox.Name = "ValueBox"
			valueBox.Font = Enum.Font.GothamBold
			valueBox.TextSize = 15
			valueBox.TextXAlignment = Enum.TextXAlignment.Center
			valueBox.TextYAlignment = Enum.TextYAlignment.Center
			valueBox.Size = scale(1, 1)
			valueBox.BackgroundTransparency = 1
			valueBox.ClearTextOnFocus = false
			valueBox.ZIndex = 4
			valueBox.Parent = sliderRoot

			local job = (State.jobs :: any)[spec.jobName]
			local currentVal = job.value

			local function formatSliderText(v: number): string
				return tostring(math.round(v)) .. " " .. spec.units
			end

			local function updateVisualAlpha(v: number)
				local alpha = math.clamp((v - spec.min) / (spec.max - spec.min), 0, 1)
				local cl = GLOW_ASSETS.Size70.center
				local cnX = alpha * 181
				sGlow.Size = UDim2.new(alpha, 36, 1, 36)
				-- Match Glow.maintainCornerRadius behavior when indicator width is narrow
				if cnX < cl * 2 then
					sGlow.Size = px(math.max(cnX, cl * 2), math.max(49 + 36, cl * 2))
					sGlow.ImageTransparency = 1 - mapNumber(cnX, 0, cl * 2, 0, 1)
				else
					sGlow.ImageTransparency = 0
				end
				indicatorClip.Size = scale(alpha, 1)
				if not valueBox:IsFocused() then
					valueBox.Text = formatSliderText(v)
				end
			end

			local valSpring = createSpringAnimator(currentVal, function(v)
				updateVisualAlpha(v)
			end)

			-- Drag vs Click detection:
			-- Dragging > 4px updates the slider smoothly.
			-- Clicking without dragging focuses the TextBox so you can type any exact value.
			local dragging = false
			local dragStartX = 0
			local movedBeyondClick = false
			local dragConn: RBXScriptConnection? = nil

			local function normToVal(absX: number): number
				local norm = math.clamp((absX - sliderRoot.AbsolutePosition.X) / math.max(sliderRoot.AbsoluteSize.X, 1), 0, 1)
				return norm * (spec.max - spec.min) + spec.min
			end

			trackConn(valueBox.InputBegan:Connect(function(input)
				if input.UserInputType == Enum.UserInputType.MouseButton1 then
					dragging = true
					movedBeyondClick = false
					dragStartX = input.Position.X
					if dragConn then dragConn:Disconnect() end
					dragConn = UserInputService.InputChanged:Connect(function(moveInput)
						if dragging and moveInput.UserInputType == Enum.UserInputType.MouseMovement then
							if math.abs(moveInput.Position.X - dragStartX) > 4 then
								movedBeyondClick = true
								if valueBox:IsFocused() then
									valueBox:ReleaseFocus(false)
								end
							end
							if movedBeyondClick then
								local v = normToVal(moveInput.Position.X)
								valSpring:setGoal(v, { frequency = 8 })
								Store.setJobValue(spec.jobName, math.round(v))
							end
						end
					end)
				end
			end))

			trackConn(UserInputService.InputEnded:Connect(function(input)
				if input.UserInputType == Enum.UserInputType.MouseButton1 and dragging then
					dragging = false
					if dragConn then
						dragConn:Disconnect()
						dragConn = nil
					end
					if movedBeyondClick then
						local v = math.round(normToVal(input.Position.X))
						valSpring:setGoal(v, { frequency = 8 })
						Store.setJobValue(spec.jobName, v)
					end
				end
			end))

			trackConn(valueBox.Focused:Connect(function()
				if movedBeyondClick then
					valueBox:ReleaseFocus(false)
					return
				end
				valueBox.Text = tostring(math.round((State.jobs :: any)[spec.jobName].value))
				sBorder.Visible = true
				sStroke.Transparency = 0.25
			end))

			trackConn(valueBox.FocusLost:Connect(function()
				local parsed = tonumber((valueBox.Text:gsub("%s+", "")))
				if parsed then
					local clean = math.max(0, math.round(parsed))
					Store.setJobValue(spec.jobName, clean)
					valSpring:setGoal(clean, { frequency = 8 })
					valueBox.Text = formatSliderText(clean)
				else
					valueBox.Text = formatSliderText((State.jobs :: any)[spec.jobName].value)
				end
				local th = Store.getTheme().home.profile
				sBorder.Visible = th.slider.outlined == true
				sStroke.Transparency = 0.8
			end))

			-- Right Toggle Button
			local hovered = false
			local toggleBtn = createBrightButton(row, {
				size = px(85, 49),
				position = px(193, 0),
				radius = 8,
				onActivate = function()
					local j = (State.jobs :: any)[spec.jobName]
					Store.setJobActive(spec.jobName, not j.active)
				end,
				onHover = function(isHover)
					hovered = isHover
					Store.setHint(isHover and spec.hint or nil)
				end,
			})

			local btnLabel = Instance.new("TextLabel")
			btnLabel.Font = Enum.Font.GothamBold
			btnLabel.Text = spec.display
			btnLabel.TextSize = 15
			btnLabel.TextXAlignment = Enum.TextXAlignment.Center
			btnLabel.TextYAlignment = Enum.TextYAlignment.Center
			btnLabel.Size = scale(1, 1)
			btnLabel.BackgroundTransparency = 1
			btnLabel.ZIndex = 4
			btnLabel.Parent = toggleBtn.root

			local btnBgSpring = createSpringAnimator(hex("#242424"), function(c)
				toggleBtn.glow.ImageColor3 = c
				toggleBtn.fill.BackgroundColor3 = c
			end)
			local btnFgSpring = createSpringAnimator(hex("#FFFFFF"), function(c)
				toggleBtn.borderStroke.Color = c
				btnLabel.TextColor3 = c
			end)
			local btnTransSpring = createSpringAnimator(0.5, function(v)
				btnLabel.TextTransparency = v
			end)

			local function refreshSliderTheme()
				local th = Store.getTheme().home.profile
				local accent = th.highlight[spec.jobName] or th.foreground
				local j = (State.jobs :: any)[spec.jobName]

				sGlow.ImageColor3 = accent
				sFillBg.BackgroundColor3 = th.slider.background
				sFillBg.BackgroundTransparency = th.slider.backgroundTransparency
				indicatorBar.BackgroundColor3 = accent
				indicatorBar.BackgroundTransparency = th.slider.indicatorTransparency or 0
				if not valueBox:IsFocused() then
					sBorder.Visible = th.slider.outlined == true
					sStroke.Color = th.slider.foreground
					sStroke.Transparency = 0.8
				end
				valueBox.TextColor3 = th.slider.foreground
				valueBox.TextTransparency = th.slider.foregroundTransparency

				local targetBg: Color3
				if j.active then
					targetBg = accent
				elseif hovered then
					targetBg = th.button.backgroundHovered or th.button.background:Lerp(accent, 0.1)
				else
					targetBg = th.button.background
				end
				local targetFg = (j.active and th.button.foregroundAccent) and th.button.foregroundAccent or th.foreground
				local targetTextTrans = j.active and 0 or (hovered and th.button.foregroundTransparency - 0.25 or th.button.foregroundTransparency)

				toggleBtn.fill.BackgroundTransparency = th.button.backgroundTransparency
				toggleBtn.glow.ImageTransparency = th.button.backgroundTransparency
				toggleBtn.border.Visible = th.button.outlined == true
				btnBgSpring:setGoal(targetBg)
				btnFgSpring:setGoal(targetFg)
				btnTransSpring:setGoal(targetTextTrans)
			end

			trackConn(toggleBtn.button.MouseEnter:Connect(refreshSliderTheme))
			trackConn(toggleBtn.button.MouseLeave:Connect(refreshSliderTheme))
			subscribe(function(k)
				if k == "job:" .. spec.jobName then
					valSpring:setGoal((State.jobs :: any)[spec.jobName].value, { frequency = 8 })
					refreshSliderTheme()
				elseif k == "options:theme" then
					refreshSliderTheme()
				end
			end)
			updateVisualAlpha(currentVal)
			refreshSliderTheme()
		end

		-- Profile Actions (Refresh & Godmode removed; Ghost & Freecam centered evenly across 278px)
		local actionsWrap = Instance.new("Frame")
		actionsWrap.Name = "Actions"
		actionsWrap.AnchorPoint = Vector2.new(0.5, 0)
		actionsWrap.Size = px(278, 49)
		actionsWrap.Position = UDim2.new(0.5, 0, 0, 575)
		actionsWrap.BackgroundTransparency = 1
		actionsWrap.Parent = body

		local profileActions = {
			{
				action = "ghost",
				hint = "<font face='GothamBlack'>Spawn a ghost</font> and go to it when disabled",
				image = "rbxassetid://8992253792",
				x = 0,
			},
			{
				action = "freecam",
				hint = "<font face='GothamBlack'>Set freecam</font>, use Q & E to move vertically",
				image = "rbxassetid://8992253933",
				x = 145,
			},
		}

		for _, act in ipairs(profileActions) do
			local hovered = false
			local ab = createBrightButton(actionsWrap, {
				size = px(133, 49),
				position = px(act.x, 0),
				radius = 8,
				onActivate = function()
					local j = (State.jobs :: any)[act.action]
					Store.setJobActive(act.action, not j.active)
				end,
				onHover = function(isHover)
					hovered = isHover
					Store.setHint(isHover and act.hint or nil)
				end,
			})

			local ico = Instance.new("ImageLabel")
			ico.Image = act.image
			ico.Size = px(36, 36)
			ico.AnchorPoint = Vector2.new(0.5, 0.5)
			ico.Position = scale(0.5, 0.5)
			ico.BackgroundTransparency = 1
			ico.ZIndex = 4
			ico.Parent = ab.root

			local bgSp = createSpringAnimator(hex("#242424"), function(c)
				ab.glow.ImageColor3 = c
				ab.fill.BackgroundColor3 = c
			end)
			local fgSp = createSpringAnimator(hex("#FFFFFF"), function(c)
				ab.borderStroke.Color = c
				ico.ImageColor3 = c
			end)
			local trSp = createSpringAnimator(0.5, function(v)
				ico.ImageTransparency = v
			end)

			local function refresh()
				local th = Store.getTheme().home.profile
				local accent = th.highlight[act.action] or th.background
				local active = (State.jobs :: any)[act.action].active
				local targetBg: Color3
				if active then
					targetBg = accent
				elseif hovered then
					targetBg = th.button.backgroundHovered or th.button.background:Lerp(accent, 0.1)
				else
					targetBg = th.button.background
				end
				local targetFg = (active and th.button.foregroundAccent) and th.button.foregroundAccent or th.button.foreground
				local targetTr = active and 0 or (hovered and th.button.foregroundTransparency - 0.25 or th.button.foregroundTransparency)

				ab.glow.ImageTransparency = th.button.backgroundTransparency
				ab.fill.BackgroundTransparency = th.button.backgroundTransparency
				ab.border.Visible = th.button.outlined == true
				bgSp:setGoal(targetBg)
				fgSp:setGoal(targetFg)
				trSp:setGoal(targetTr)
			end

			trackConn(ab.button.MouseEnter:Connect(refresh))
			trackConn(ab.button.MouseLeave:Connect(refresh))
			subscribe(function(k)
				if k == "job:" .. act.action or k == "options:theme" then
					refresh()
				end
			end)
			refresh()
		end
	end

	-- Card 2: Server Card
	do
		local content = createCard(homeCanvas, {
			index = 2,
			page = DashboardPage.Home,
			size = px(326, 184),
			position = UDim2.new(0, 374, 1, -416 - 48),
			getTheme = function(t) return t.home.server end,
		})

		local titleLbl = Instance.new("TextLabel")
		titleLbl.Text = "Server"
		titleLbl.Font = Enum.Font.GothamBlack
		titleLbl.TextSize = 20
		titleLbl.TextXAlignment = Enum.TextXAlignment.Left
		titleLbl.TextYAlignment = Enum.TextYAlignment.Top
		titleLbl.Position = px(24, 24)
		titleLbl.Size = px(150, 24)
		titleLbl.BackgroundTransparency = 1
		titleLbl.Parent = content

		local statusRows = {
			{
				index = 0,
				offset = 69,
				units = "players",
				getValue = function()
					return tostring(#Players:GetPlayers()) .. " / " .. tostring(Players.MaxPlayers)
				end,
			},
			{
				index = 1,
				offset = 108,
				units = "elapsed",
				getValue = function()
					local elapsed = IS_STUDIO and os.clock() or time()
					local d = math.floor(elapsed / 86400)
					local h = math.floor((elapsed - d * 86400) / 3600)
					local m = math.floor((elapsed - d * 86400 - h * 3600) / 60)
					local s = math.floor(elapsed - d * 86400 - h * 3600 - m * 60)
					if d > 0 then return tostring(d) .. " days" end
					if h > 0 then return tostring(h) .. " hours" end
					if m > 0 then return tostring(m) .. " minutes" end
					return tostring(s) .. " seconds"
				end,
			},
			{
				index = 2,
				offset = 147,
				units = "ping",
				getValue = function()
					return tostring(math.round(LocalPlayer:GetNetworkPing() * 1000)) .. " ms"
				end,
			},
		}

		local rowUpdaters: { () -> () } = {}
		for _, row in ipairs(statusRows) do
			local valLbl = Instance.new("TextLabel")
			valLbl.Font = Enum.Font.GothamBold
			valLbl.TextSize = 16
			valLbl.TextXAlignment = Enum.TextXAlignment.Left
			valLbl.TextYAlignment = Enum.TextYAlignment.Top
			valLbl.Size = px(200, 20)
			valLbl.BackgroundTransparency = 1
			valLbl.Parent = content

			local unitLbl = Instance.new("TextLabel")
			unitLbl.Text = row.units
			unitLbl.Font = Enum.Font.GothamBold
			unitLbl.TextSize = 16
			unitLbl.TextXAlignment = Enum.TextXAlignment.Left
			unitLbl.TextYAlignment = Enum.TextYAlignment.Top
			unitLbl.Size = px(100, 20)
			unitLbl.BackgroundTransparency = 1
			unitLbl.Parent = content

			local valTransSp = createSpringAnimator(1, function(v) valLbl.TextTransparency = v end)
			local valPosSp = createSpringAnimator(px(0, row.offset), function(v) valLbl.Position = v end)
			local unitTransSp = createSpringAnimator(1, function(v) unitLbl.TextTransparency = v end)
			local unitPosSp = createSpringAnimator(px(0, row.offset), function(v) unitLbl.Position = v end)

			local visibleDelayThread: thread? = nil
			local lastTextWidth = 0
			local isVisibleNow = false

			local function refreshValue()
				local txt = row.getValue()
				valLbl.Text = txt
				lastTextWidth = TextService:GetTextSize(txt .. " ", 16, Enum.Font.GothamBold, Vector2.new(500, 50)).X
				unitPosSp:setGoal(isVisibleNow and px(24 + lastTextWidth, row.offset) or px(lastTextWidth, row.offset))
			end

			local function syncAnim()
				local open = State.dashboard.isOpen and State.dashboard.page == DashboardPage.Home
				if visibleDelayThread then task.cancel(visibleDelayThread); visibleDelayThread = nil end
				visibleDelayThread = task.delay(open and (0.33 + row.index * 0.1) or 0.3, function()
					isVisibleNow = open
					valTransSp:setGoal(open and 0 or 1, { frequency = 2 })
					valPosSp:setGoal(open and px(24, row.offset) or px(0, row.offset))
					unitTransSp:setGoal(open and 0.4 or 1)
					unitPosSp:setGoal(open and px(24 + lastTextWidth, row.offset) or px(lastTextWidth, row.offset))
				end)
			end

			local function applyColor()
				local fg = Store.getTheme().home.server.foreground
				titleLbl.TextColor3 = fg
				valLbl.TextColor3 = fg
				unitLbl.TextColor3 = fg
			end

			subscribe(function(k)
				if k == "dashboard:open" or k == "dashboard:page" then syncAnim()
				elseif k == "options:theme" then applyColor() end
			end)
			refreshValue()
			applyColor()
			syncAnim()
			table.insert(rowUpdaters, refreshValue)
		end

		task.spawn(function()
			while ScreenGui.Parent do
				for _, fn in ipairs(rowUpdaters) do fn() end
				task.wait(1)
			end
		end)

		local serverBtns = {
			{
				action = "switchServer",
				btnKey = "switchButton",
				hint = "<font face='GothamBlack'>Switch</font> to a different server",
				icon = "rbxassetid://8992259774",
				pos = UDim2.new(1, -66 - 24, 1, -100 - 16 - 12),
			},
			{
				action = "rejoinServer",
				btnKey = "rejoinButton",
				hint = "<font face='GothamBlack'>Rejoin</font> this server",
				icon = "rbxassetid://8992259894",
				pos = UDim2.new(1, -66 - 24, 1, -50 - 16),
			},
		}

		for _, sb in ipairs(serverBtns) do
			local hovered = false
			local btn = createBrightButton(content, {
				size = px(66, 50),
				position = sb.pos,
				radius = 8,
				onActivate = function()
					local j = (State.jobs :: any)[sb.action]
					Store.setJobActive(sb.action, not j.active)
				end,
				onHover = function(isHover)
					hovered = isHover
					Store.setHint(isHover and sb.hint or nil)
				end,
			})

			local ico = Instance.new("ImageLabel")
			ico.Image = sb.icon
			ico.AnchorPoint = Vector2.new(0.5, 0.5)
			ico.Size = px(36, 36)
			ico.Position = scale(0.5, 0.5)
			ico.BackgroundTransparency = 1
			ico.ZIndex = 4
			ico.Parent = btn.root

			local bgSp = createSpringAnimator(hex("#242424"), function(c)
				btn.glow.ImageColor3 = c
				btn.fill.BackgroundColor3 = c
			end)
			local fgSp = createSpringAnimator(hex("#FFFFFF"), function(c)
				btn.borderStroke.Color = c
				ico.ImageColor3 = c
			end)
			local trSp = createSpringAnimator(0.5, function(v) ico.ImageTransparency = v end)

			local function refresh()
				local th = Store.getTheme().home.server[sb.btnKey]
				local active = (State.jobs :: any)[sb.action].active
				local targetBg: Color3
				if active then
					targetBg = th.accent
				elseif hovered then
					targetBg = th.backgroundHovered or th.background:Lerp(th.accent, 0.1)
				else
					targetBg = th.background
				end
				local targetFg = (active and th.foregroundAccent) and th.foregroundAccent or th.foreground
				local targetTr = active and 0 or (hovered and th.foregroundTransparency - 0.25 or th.foregroundTransparency)

				btn.glow.ImageTransparency = th.backgroundTransparency
				btn.fill.BackgroundTransparency = th.backgroundTransparency
				btn.border.Visible = th.outlined == true
				bgSp:setGoal(targetBg)
				fgSp:setGoal(targetFg)
				trSp:setGoal(targetTr)
			end

			trackConn(btn.button.MouseEnter:Connect(refresh))
			trackConn(btn.button.MouseLeave:Connect(refresh))
			subscribe(function(k)
				if k == "job:" .. sb.action or k == "options:theme" then refresh() end
			end)
			refresh()
		end
	end

	-- Card 3: Friend Activity Card
	do
		local GAME_PADDING = 48
		local content = createCard(homeCanvas, {
			index = 3,
			page = DashboardPage.Home,
			size = px(326, 416),
			position = UDim2.new(0, 374, 1, 0),
			getTheme = function(t) return t.home.friendActivity end,
		})

		local titleLbl = Instance.new("TextLabel")
		titleLbl.Text = "Friend Activity"
		titleLbl.Font = Enum.Font.GothamBlack
		titleLbl.TextSize = 20
		titleLbl.TextXAlignment = Enum.TextXAlignment.Left
		titleLbl.TextYAlignment = Enum.TextYAlignment.Top
		titleLbl.Position = px(24, 24)
		titleLbl.Size = px(200, 24)
		titleLbl.BackgroundTransparency = 1
		titleLbl.Parent = content

		local scrollHolder = Instance.new("Frame")
		scrollHolder.AnchorPoint = Vector2.new(0, 1)
		scrollHolder.Position = scale(0, 1)
		scrollHolder.Size = UDim2.new(1, 0, 0, 0)
		scrollHolder.BackgroundTransparency = 1
		scrollHolder.Parent = content

		local holderSizeSp = createSpringAnimator(UDim2.new(1, 0, 0, 0), function(v)
			scrollHolder.Size = v
		end)

		local scroll = Instance.new("ScrollingFrame")
		scroll.Size = scale(1, 1)
		scroll.ScrollBarThickness = 0
		scroll.ScrollBarImageTransparency = 1
		scroll.ScrollingDirection = Enum.ScrollingDirection.Y
		scroll.BackgroundTransparency = 1
		scroll.BorderSizePixel = 0
		scroll.Parent = scrollHolder

		local function rebuildGames(activities: { any })
			for _, child in ipairs(scroll:GetChildren()) do
				child:Destroy()
			end
			scroll.CanvasSize = px(0, #activities * (GAME_PADDING + 156) + GAME_PADDING)
			holderSizeSp:setGoal(#activities > 0 and UDim2.new(1, 0, 0, 344) or UDim2.new(1, 0, 0, 0))

			for idx, act in ipairs(activities) do
				local cIdx = idx - 1
				local gameImg = Instance.new("ImageLabel")
				gameImg.Image = act.thumbnail
				gameImg.ScaleType = Enum.ScaleType.Crop
				gameImg.Size = px(278, 156)
				gameImg.Position = px(-278, cIdx * (GAME_PADDING + 156))
				gameImg.BackgroundTransparency = 1
				gameImg.Parent = scroll
				makeCorner(gameImg, 8)
				local gBorder, gStroke = makeBorder(gameImg, 1, 8, Store.getTheme().home.friendActivity.foreground, 0.8)

				local gPosSp = createSpringAnimator(px(-278, cIdx * (GAME_PADDING + 156)), function(v)
					gameImg.Position = v
				end)
				local th: thread? = nil
				local function syncPos()
					local open = State.dashboard.isOpen and State.dashboard.page == DashboardPage.Home
					if th then task.cancel(th); th = nil end
					th = task.delay(open and (0.33 + cIdx * 0.1) or 0.3, function()
						gPosSp:setGoal(open and px(24, cIdx * (GAME_PADDING + 156)) or px(-278, cIdx * (GAME_PADDING + 156)))
					end)
				end

				local rowScroll = Instance.new("ScrollingFrame")
				rowScroll.Size = UDim2.new(1, 0, 0, 64)
				rowScroll.Position = UDim2.new(0, 0, 1, -24)
				rowScroll.CanvasSize = px(#act.friends * (48 + 10) + 96, 0)
				rowScroll.ScrollingDirection = Enum.ScrollingDirection.X
				rowScroll.ScrollBarThickness = 0
				rowScroll.ScrollBarImageTransparency = 1
				rowScroll.BackgroundTransparency = 1
				rowScroll.BorderSizePixel = 0
				rowScroll.ClipsDescendants = false
				rowScroll.Parent = gameImg

				local listLayout = Instance.new("UIListLayout")
				listLayout.SortOrder = Enum.SortOrder.LayoutOrder
				listLayout.FillDirection = Enum.FillDirection.Horizontal
				listLayout.HorizontalAlignment = Enum.HorizontalAlignment.Left
				listLayout.VerticalAlignment = Enum.VerticalAlignment.Top
				listLayout.Padding = UDim.new(0, 10)
				listLayout.Parent = rowScroll

				local rowPad = Instance.new("UIPadding")
				rowPad.PaddingLeft = UDim.new(0, 10)
				rowPad.Parent = rowScroll

				for fIdx, friend in ipairs(act.friends) do
					local fRoot = Instance.new("Frame")
					fRoot.Size = px(48, 48)
					fRoot.LayoutOrder = fIdx - 1
					fRoot.BackgroundTransparency = 1
					fRoot.Parent = rowScroll

					local fGlow = Instance.new("ImageLabel")
					fGlow.Image = "rbxassetid://8992244272"
					fGlow.Size = px(76, 74)
					fGlow.Position = px(-14, -10)
					fGlow.ScaleType = Enum.ScaleType.Slice
					fGlow.SliceCenter = Rect.new(Vector2.new(42, 42), Vector2.new(42, 42))
					fGlow.BackgroundTransparency = 1
					fGlow.Parent = fRoot

					local fFill = Instance.new("Frame")
					fFill.Size = scale(1, 1)
					fFill.BorderSizePixel = 0
					fFill.Parent = fRoot
					makeCorner(fFill, 24)

					local fBorder, fStroke = makeBorder(fRoot, 1, 23, hex("#FFFFFF"), 0.7)

					local head = Instance.new("ImageLabel")
					head.Image = "https://www.roblox.com/headshot-thumbnail/image?userId=" .. tostring(friend.VisitorId) .. "&width=48&height=48&format=png"
					head.ScaleType = Enum.ScaleType.Crop
					head.Size = px(48, 48)
					head.BackgroundTransparency = 1
					head.Parent = fRoot
					makeCorner(head, "circular")

					local joinClip = Instance.new("Frame")
					joinClip.Size = scale(1, 1)
					joinClip.ClipsDescendants = true
					joinClip.BackgroundTransparency = 1
					joinClip.Parent = fRoot

					local joinIcon = Instance.new("ImageLabel")
					joinIcon.Image = "rbxassetid://8992244380"
					joinIcon.Size = px(36, 36)
					joinIcon.Position = px(48, 6)
					joinIcon.BackgroundTransparency = 1
					joinIcon.Parent = joinClip

					local fBtn = Instance.new("TextButton")
					fBtn.Text = ""
					fBtn.AutoButtonColor = false
					fBtn.Size = scale(1, 1)
					fBtn.BackgroundTransparency = 1
					fBtn.ZIndex = 4
					fBtn.Parent = fRoot

					local fHovered = false
					local opts = { frequency = 6 }
					local fSizeSp = createSpringAnimator(px(48, 48), function(v) fRoot.Size = v end)
					local fGlowSizeSp = createSpringAnimator(px(76, 74), function(v) fGlow.Size = v end)
					local fGlowColSp = createSpringAnimator(hex("#000000"), function(v) fGlow.ImageColor3 = v end)
					local fGlowTrSp = createSpringAnimator(0.4, function(v) fGlow.ImageTransparency = v end)
					local fFillColSp = createSpringAnimator(hex("#242424"), function(v) fFill.BackgroundColor3 = v end)

					local function refreshFriend()
						local fb = Store.getTheme().home.friendActivity.friendButton
						local fg = (fHovered and fb.foregroundAccent) and fb.foregroundAccent or fb.foreground
						fSizeSp:setGoal(fHovered and px(96, 48) or px(48, 48), opts)
						fGlowSizeSp:setGoal(fHovered and px(88 + 36, 74) or px(76, 74), opts)
						fGlowColSp:setGoal(fHovered and fb.accent or fb.dropshadow, opts)
						fGlowTrSp:setGoal(fHovered and fb.glowTransparency or fb.dropshadowTransparency, opts)
						fFillColSp:setGoal(fHovered and fb.accent or fb.background, opts)
						fFill.BackgroundTransparency = fb.backgroundTransparency
						fBorder.Visible = fb.outlined == true
						fStroke.Color = fg
						joinIcon.ImageColor3 = fg
						joinIcon.ImageTransparency = fb.foregroundTransparency
					end

					fBtn.Activated:Connect(function()
						pcall(function()
							TeleportService:TeleportToPlaceInstance(friend.PlaceId, friend.GameId, LocalPlayer)
						end)
					end)
					fBtn.MouseEnter:Connect(function() fHovered = true; refreshFriend() end)
					fBtn.MouseLeave:Connect(function() fHovered = false; refreshFriend() end)
					refreshFriend()
				end

				local function refreshGameTheme()
					local fa = Store.getTheme().home.friendActivity
					gStroke.Color = fa.foreground
					gBorder.Visible = true
				end
				subscribe(function(k)
					if k == "dashboard:open" or k == "dashboard:page" then syncPos()
					elseif k == "options:theme" then refreshGameTheme() end
				end)
				syncPos()
			end
		end

		local function pollFriendActivity()
			local ok, list = pcall(function()
				return LocalPlayer:GetFriendsOnline()
			end)
			if not ok or type(list) ~= "table" then return end
			local byPlace: { [number]: { placeId: number, thumbnail: string, friends: { any } } } = {}
			local arr = {}
			for _, f in ipairs(list) do
				if f.PlaceId ~= nil and f.GameId ~= nil then
					local entry = byPlace[f.PlaceId]
					if not entry then
						entry = {
							placeId = f.PlaceId,
							thumbnail = "https://www.roblox.com/asset-thumbnail/image?assetId=" .. tostring(f.PlaceId) .. "&width=768&height=432&format=png",
							friends = {},
						}
						byPlace[f.PlaceId] = entry
						table.insert(arr, entry)
					end
					table.insert(entry.friends, f)
				end
			end
			if #arr > 0 then
				table.sort(arr, function(a, b) return #a.friends > #b.friends end)
				rebuildGames(arr)
			end
		end

		subscribe(function(k)
			if k == "options:theme" then
				titleLbl.TextColor3 = Store.getTheme().home.friendActivity.foreground
			end
		end)
		titleLbl.TextColor3 = Store.getTheme().home.friendActivity.foreground

		task.spawn(function()
			while ScreenGui.Parent do
				pollFriendActivity()
				task.wait(#scroll:GetChildren() == 0 and 5 or 30)
			end
		end)
	end
end

--------------------------------------------------------------------------------
-- Page 2: APPS (Players)
--------------------------------------------------------------------------------
do
	local appsCanvas = Instance.new("Frame")
	appsCanvas.Name = "AppsPage"
	appsCanvas.Size = scale(1, 1)
	appsCanvas.Position = scale(0, 1)
	appsCanvas.AnchorPoint = Vector2.new(0, 1)
	appsCanvas.BackgroundTransparency = 1
	appsCanvas.Parent = PagesContainer

	local appsScale = Instance.new("UIScale")
	appsScale.Parent = appsCanvas
	onScaleChanged(function(s) appsScale.Scale = s end)

	local content = createCard(appsCanvas, {
		index = 1,
		page = DashboardPage.Apps,
		size = px(326, 648),
		position = UDim2.new(0, 0, 1, 0),
		getTheme = function(t) return t.apps.players end,
	})

	-- Avatar
	local avWrap = Instance.new("Frame")
	avWrap.AnchorPoint = Vector2.new(0.5, 0)
	avWrap.Size = px(186, 186)
	avWrap.Position = UDim2.new(0.5, 0, 0, 24)
	avWrap.BackgroundTransparency = 1
	avWrap.Parent = content

	local avImg = Instance.new("ImageLabel")
	avImg.Size = px(150, 150)
	avImg.Position = px(18, 18)
	avImg.Parent = avWrap
	makeCorner(avImg, "circular")

	local _, avStroke = makeBorder(avWrap, 4, "circular", hex("#FFFFFF"), 0)
	local avGrad = Instance.new("UIGradient")
	avGrad.Parent = avStroke

	-- Username
	local nameWrap = Instance.new("Frame")
	nameWrap.AnchorPoint = Vector2.new(0.5, 0)
	nameWrap.Size = px(278, 49)
	nameWrap.Position = UDim2.new(0.5, 0, 0, 231)
	nameWrap.BackgroundTransparency = 1
	nameWrap.Parent = content

	local dispLbl = Instance.new("TextLabel")
	dispLbl.Font = Enum.Font.GothamBlack
	dispLbl.TextSize = 20
	dispLbl.TextXAlignment = Enum.TextXAlignment.Center
	dispLbl.TextYAlignment = Enum.TextYAlignment.Top
	dispLbl.Size = scale(1, 1)
	dispLbl.BackgroundTransparency = 1
	dispLbl.Parent = nameWrap

	local userLbl = Instance.new("TextLabel")
	userLbl.Font = Enum.Font.GothamBold
	userLbl.TextSize = 16
	userLbl.TextXAlignment = Enum.TextXAlignment.Center
	userLbl.TextYAlignment = Enum.TextYAlignment.Bottom
	userLbl.TextTransparency = 0.7
	userLbl.Size = scale(1, 1)
	userLbl.BackgroundTransparency = 1
	userLbl.Parent = nameWrap

	local function refreshSelectedPlayerHeader()
		local th = Store.getTheme().apps.players
		local sel = State.dashboard.playerSelected and Players:FindFirstChild(State.dashboard.playerSelected) :: Player? or nil
		local uid = sel and sel.UserId or LocalPlayer.UserId
		avImg.Image = "https://www.roblox.com/headshot-thumbnail/image?userId=" .. tostring(uid) .. "&width=150&height=150&format=png"
		avImg.BackgroundColor3 = th.avatar.background
		avImg.BackgroundTransparency = th.avatar.transparency
		avGrad.Color = th.avatar.gradient.color
		if th.avatar.gradient.transparency then avGrad.Transparency = th.avatar.gradient.transparency end
		avGrad.Rotation = th.avatar.gradient.rotation or 0
		dispLbl.Text = sel and sel.DisplayName or "N/A"
		dispLbl.TextColor3 = th.foreground
		userLbl.Text = sel and sel.Name or "Select a player"
		userLbl.TextColor3 = th.foreground
	end
	subscribe(function(k)
		if k == "dashboard:playerSelected" or k == "options:theme" then
			refreshSelectedPlayerHeader()
		end
	end)
	refreshSelectedPlayerHeader()

	-- Player Actions
	local actionsWrap = Instance.new("Frame")
	actionsWrap.AnchorPoint = Vector2.new(0.5, 0)
	actionsWrap.Size = px(278, 49)
	actionsWrap.Position = UDim2.new(0.5, 0, 0, 304)
	actionsWrap.BackgroundTransparency = 1
	actionsWrap.Parent = content

	local pActions = {
		{ action = "teleport", hint = "<font face='GothamBlack'>Teleport to</font> this player, tap again to cancel", image = "rbxassetid://8992042585", x = 0, canDeactivate = true },
		{ action = "hide", hint = "<font face='GothamBlack'>Hide</font> this player's character; persists between players", image = "rbxassetid://8992042653", x = 72, canDeactivate = true },
		{ action = "kill", hint = "<font face='GothamBlack'>Kill</font> this player with a tool handle", image = "rbxassetid://8992042471", x = 145, canDeactivate = false },
		{ action = "spectate", hint = "<font face='GothamBlack'>Spectate</font> this player", image = "rbxassetid://8992042721", x = 217, canDeactivate = true },
	}

	for _, act in ipairs(pActions) do
		local hovered = false
		local ab = createBrightButton(actionsWrap, {
			size = px(61, 49),
			position = px(act.x, 0),
			radius = 8,
			onActivate = function()
				local active = (State.jobs :: any)[act.action].active
				if active and act.canDeactivate then
					Store.setJobActive(act.action, false)
				elseif not active then
					Store.setJobActive(act.action, true)
				end
			end,
			onHover = function(isHover)
				hovered = isHover
				Store.setHint(isHover and act.hint or nil)
			end,
		})

		local ico = Instance.new("ImageLabel")
		ico.Image = act.image
		ico.Size = px(36, 36)
		ico.Position = px(12, 6)
		ico.BackgroundTransparency = 1
		ico.ZIndex = 4
		ico.Parent = ab.root

		local bgSp = createSpringAnimator(hex("#242424"), function(c)
			ab.glow.ImageColor3 = c
			ab.fill.BackgroundColor3 = c
		end)
		local fgSp = createSpringAnimator(hex("#FFFFFF"), function(c)
			ab.borderStroke.Color = c
			ico.ImageColor3 = c
		end)
		local trSp = createSpringAnimator(0.5, function(v) ico.ImageTransparency = v end)

		local function refresh()
			local th = Store.getTheme().apps.players
			local accent = th.highlight[act.action] or th.background
			local active = (State.jobs :: any)[act.action].active
			local targetBg = active and accent or (hovered and (th.button.backgroundHovered or th.button.background:Lerp(accent, 0.1)) or th.button.background)
			local targetFg = (active and th.button.foregroundAccent) and th.button.foregroundAccent or th.button.foreground
			local targetTr = active and 0 or (hovered and th.button.foregroundTransparency - 0.25 or th.button.foregroundTransparency)
			ab.glow.ImageTransparency = th.button.backgroundTransparency
			ab.fill.BackgroundTransparency = th.button.backgroundTransparency
			ab.border.Visible = th.button.outlined == true
			bgSp:setGoal(targetBg)
			fgSp:setGoal(targetFg)
			trSp:setGoal(targetTr)
		end

		trackConn(ab.button.MouseEnter:Connect(refresh))
		trackConn(ab.button.MouseLeave:Connect(refresh))
		subscribe(function(k)
			if k == "job:" .. act.action or k == "options:theme" then refresh() end
		end)
		refresh()
	end

	-- Player Selection ScrollingFrame
	local PADDING = 20
	local ENTRY_HEIGHT = 60
	local ENTRY_WIDTH = 326 - 24 * 2
	local AVATAR_SIZE = 60
	local TEXT_FADE = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 1),
		NumberSequenceKeypoint.new(0.05, 0),
		NumberSequenceKeypoint.new(0.9, 0),
		NumberSequenceKeypoint.new(0.95, 1),
		NumberSequenceKeypoint.new(1, 1),
	})

	local listWrap = Instance.new("Frame")
	listWrap.Size = px(326, 280)
	listWrap.Position = px(0, 368)
	listWrap.ClipsDescendants = true
	listWrap.BackgroundTransparency = 1
	listWrap.Parent = content

	local listPad = Instance.new("UIPadding")
	listPad.PaddingLeft = UDim.new(0, 24)
	listPad.PaddingRight = UDim.new(0, 24)
	listPad.PaddingTop = UDim.new(0, 8)
	listPad.Parent = listWrap

	local scroll = Instance.new("ScrollingFrame")
	scroll.Size = scale(1, 1)
	scroll.BackgroundTransparency = 1
	scroll.BorderSizePixel = 0
	scroll.ScrollBarImageTransparency = 1
	scroll.ScrollBarThickness = 0
	scroll.ClipsDescendants = false
	scroll.Parent = listWrap

	local playerRows: { [string]: { root: Frame, cleanup: () -> (), sync: (idx: number) -> () } } = {}

	local function createPlayerRow(plr: Player, idx: number)
		local pName = plr.Name
		local row = Instance.new("Frame")
		row.Name = pName
		row.Size = px(ENTRY_WIDTH, ENTRY_HEIGHT)
		row.Position = px(-ENTRY_WIDTH - 24, (PADDING + ENTRY_HEIGHT) * idx)
		row.ZIndex = idx
		row.BackgroundTransparency = 1
		row.Parent = scroll

		local glowImg = makeGlow(row, "Size70", UDim2.new(1, 36, 1, 36), px(-18, 5 - 18), hex("#000000"), 0.5)
		local fill = Instance.new("Frame")
		fill.Size = scale(1, 1)
		fill.BorderSizePixel = 0
		fill.Parent = row
		makeCorner(fill, 8)

		local labelText = "  " .. plr.DisplayName .. " (@" .. pName .. ")"
		local textSize = TextService:GetTextSize(labelText, 14, Enum.Font.GothamBold, Vector2.new(1000, ENTRY_HEIGHT))

		local lbl = Instance.new("TextLabel")
		lbl.Text = labelText
		lbl.Font = Enum.Font.GothamBold
		lbl.TextSize = 14
		lbl.TextXAlignment = Enum.TextXAlignment.Left
		lbl.TextYAlignment = Enum.TextYAlignment.Center
		lbl.BackgroundTransparency = 1
		lbl.Position = px(AVATAR_SIZE, 1)
		lbl.Size = UDim2.new(1, -AVATAR_SIZE, 1, -1)
		lbl.ClipsDescendants = true
		lbl.Parent = row

		local lblPad = Instance.new("UIPadding")
		lblPad.Parent = lbl
		local lblGrad = Instance.new("UIGradient")
		lblGrad.Transparency = TEXT_FADE
		lblGrad.Parent = lbl

local pHead = Instance.new("ImageLabel")
		pHead.Image = "https://www.roblox.com/headshot-thumbnail/image?userId=" .. tostring(plr.UserId) .. "&width=60&height=60&format=png"
		pHead.Size = px(ENTRY_HEIGHT, ENTRY_HEIGHT)
		pHead.BackgroundTransparency = 1
		pHead.Parent = row
		makeCorner(pHead, 8)

		local bFrame, bStroke = makeBorder(row, 1, 8, hex("#FFFFFF"), 0.8)

		local btn = Instance.new("TextButton")
		btn.Text = ""
		btn.Size = scale(1, 1)
		btn.BackgroundTransparency = 1
		btn.ZIndex = 4
		btn.Parent = row

		local hovered = false
		local currentIdx = idx
		local marqueeX = 0
		local marqueeGoal = 0
		local marqueeVel = 0

		local marqueeConn = RunService.RenderStepped:Connect(function(dt)
			if marqueeX ~= marqueeGoal then
				local step = marqueeVel * dt
				if math.abs(marqueeGoal - marqueeX) <= step then
					marqueeX = marqueeGoal
				else
					marqueeX += step * (marqueeGoal > marqueeX and 1 or -1)
				end
				lblPad.PaddingLeft = UDim.new(0, math.min(marqueeX, 0))
			end
		end)

		local posSp = createSpringAnimator(px(-ENTRY_WIDTH - 24, (PADDING + ENTRY_HEIGHT) * idx), function(v)
			row.Position = v
		end)
		local bgSp = createSpringAnimator(hex("#242424"), function(c) fill.BackgroundColor3 = c end)
		local glColSp = createSpringAnimator(hex("#000000"), function(c) glowImg.ImageColor3 = c end)
		local glTrSp = createSpringAnimator(0.5, function(v) glowImg.ImageTransparency = v end)
		local fgSp = createSpringAnimator(hex("#FFFFFF"), function(c)
			lbl.TextColor3 = c
			bStroke.Color = c
		end)
		local txTrSp = createSpringAnimator(0.5, function(v) lbl.TextTransparency = v end)

		local th: thread? = nil
		local function refresh(newIdx: number?)
			if newIdx ~= nil then
				currentIdx = newIdx
				row.ZIndex = currentIdx
			end
			local thm = Store.getTheme().apps.players.playerButton
			local selected = State.dashboard.playerSelected == pName
			local open = State.dashboard.isOpen and State.dashboard.page == DashboardPage.Apps

			if th then task.cancel(th); th = nil end
			th = task.delay(open and (0.17 + currentIdx * 0.04) or 0.15, function()
				posSp:setGoal(open and px(0, (PADDING + ENTRY_HEIGHT) * currentIdx) or px(-ENTRY_WIDTH - 24, (PADDING + ENTRY_HEIGHT) * currentIdx))
			end)

			local tBg = selected and th.accent or (hovered and (thm.backgroundHovered or thm.background:Lerp(thm.accent, 0.1)) or thm.background)
			local tGlCol = selected and th.accent or (hovered and (thm.backgroundHovered or thm.dropshadow:Lerp(thm.accent, 0.5)) or thm.dropshadow)
			local tGlTr = selected and th.glowTransparency or (hovered and lerpNumber(thm.dropshadowTransparency, thm.glowTransparency, 0.5) or thm.dropshadowTransparency)
			local tFg = (selected and thm.foregroundAccent) and thm.foregroundAccent or thm.foreground
			local tTxTr = selected and 0 or (hovered and thm.foregroundTransparency / 2 or thm.foregroundTransparency)

			fill.BackgroundTransparency = thm.backgroundTransparency
			bFrame.Visible = thm.outlined == true
			bgSp:setGoal(tBg)
			glColSp:setGoal(tGlCol)
			glTrSp:setGoal(tGlTr)
			fgSp:setGoal(tFg)
			txTrSp:setGoal(tTxTr)

			marqueeGoal = hovered and (ENTRY_WIDTH - AVATAR_SIZE - 20 - textSize.X) or 0
			marqueeVel = hovered and 40 or 150
		end

		btn.Activated:Connect(function()
			local target = Players:FindFirstChild(pName)
			if State.dashboard.playerSelected ~= pName and target and target:IsA("Player") then
				Store.selectPlayer(target)
			else
				Store.selectPlayer(nil)
			end
		end)
		btn.MouseEnter:Connect(function() hovered = true; refresh() end)
		btn.MouseLeave:Connect(function() hovered = false; refresh() end)

		local unsub = subscribe(function(k)
			if k == "dashboard:open" or k == "dashboard:page" or k == "dashboard:playerSelected" or k == "options:theme" then
				refresh()
			end
		end)
		refresh(idx)

		return {
			root = row,
			sync = refresh,
			cleanup = function()
				unsub()
				marqueeConn:Disconnect()
				row:Destroy()
			end,
		}
	end

	local function rebuildPlayerList()
		local all = Players:GetPlayers()
		local selName = State.dashboard.playerSelected
		local selPlayer: Player? = nil
		local others: { Player } = {}

		for _, plr in ipairs(all) do
			if plr.Name == selName then
				selPlayer = plr
			elseif plr ~= LocalPlayer or IS_STUDIO then
				table.insert(others, plr)
			end
		end
		table.sort(others, function(a, b)
			return string.lower(a.Name) < string.lower(b.Name)
		end)

		local ordered: { Player } = {}
		if selPlayer then
			table.insert(ordered, selPlayer)
		elseif selName ~= nil then
			Store.selectPlayer(nil)
		end
		for _, p in ipairs(others) do
			table.insert(ordered, p)
		end

		local keep: { [string]: boolean } = {}
		for idx, plr in ipairs(ordered) do
			keep[plr.Name] = true
			local existing = playerRows[plr.Name]
			if existing then
				existing.sync(idx - 1)
			else
				playerRows[plr.Name] = createPlayerRow(plr, idx - 1)
			end
		end

		for name, entry in pairs(playerRows) do
			if not keep[name] then
				entry.cleanup()
				playerRows[name] = nil
			end
		end

		scroll.CanvasSize = px(0, #ordered * (ENTRY_HEIGHT + PADDING) + PADDING)
	end

	trackConn(Players.PlayerAdded:Connect(rebuildPlayerList))
	trackConn(Players.PlayerRemoving:Connect(function()
		task.defer(rebuildPlayerList)
	end))
	subscribe(function(k)
		if k == "dashboard:playerSelected" then
			rebuildPlayerList()
		end
	end)
	rebuildPlayerList()
end

--------------------------------------------------------------------------------
-- Page 3: SCRIPTS
--------------------------------------------------------------------------------
do
	local BASE_WINDOW_HEIGHT = 880
	local BASE_PADDING = 48

	local scriptsCanvas = Instance.new("Frame")
	scriptsCanvas.Name = "ScriptsPage"
	scriptsCanvas.Size = scale(1, 1)
	scriptsCanvas.Position = scale(0, 1)
	scriptsCanvas.AnchorPoint = Vector2.new(0, 1)
	scriptsCanvas.BackgroundTransparency = 1
	scriptsCanvas.Visible = false
	scriptsCanvas.Parent = PagesContainer

	local function runRemoteScript(url: string, label: string)
		task.spawn(function()
			local ok, err = pcall(function()
				local code = httpGet(url)
				local fn, loadErr = loadstring(code, "@" .. label)
				assert(fn, "Failed to compile '" .. label .. "': " .. tostring(loadErr))
				task.defer(fn)
			end)
			if not ok then
				warn("Failed to run script '" .. label .. "' from '" .. url .. "': " .. tostring(err))
			end
		end)
	end

	local scriptCards = {
		{
			header = "Solaris", body = "A collection\nof your favorite\nscripts.", footer = "solarishub.dev",
			url = "https://solarishub.dev/script.lua", index = 4,
			bg = "rbxassetid://8992292705", bgSize = Vector2.new(1023, 682),
			ds = "rbxassetid://8992292536", dsSize = Vector2.new(1.15, 1.25), dsPos = Vector2.new(0.5, 0.55),
			anchor = Vector2.new(0, 0),
			size = UDim2.new(1 / 3, -BASE_PADDING * 2 / 3, (416 + BASE_PADDING / 2) / BASE_WINDOW_HEIGHT, -BASE_PADDING / 2),
			pos = scale(0, 0),
		},
		{
			header = "V.G Hub", body = "Featuring over\n100 games.", footer = "github.com/1201for",
			url = "https://raw.githubusercontent.com/1201for/V.G-Hub/main/V.Ghub", index = 1,
			bg = "rbxassetid://8992292381", bgSize = Vector2.new(1021, 1023),
			ds = "rbxassetid://8992291993", dsSize = Vector2.new(1.15, 1.25), dsPos = Vector2.new(0.5, 0.55),
			anchor = Vector2.new(0, 1),
			size = UDim2.new(1 / 3, -BASE_PADDING * 2 / 3, (416 + BASE_PADDING / 2) / BASE_WINDOW_HEIGHT, -BASE_PADDING / 2),
			pos = scale(0, 1),
		},
		{
			header = "CMD-X", body = nil, footer = "github.com/CMD-X",
			url = "https://raw.githubusercontent.com/CMD-X/CMD-X/master/Source", index = 5,
			bg = "rbxassetid://8992291779", bgSize = Vector2.new(818, 1023),
			ds = "rbxassetid://8992291581", dsSize = Vector2.new(1.15, 1.4), dsPos = Vector2.new(0.5, 0.6),
			anchor = Vector2.new(0.5, 0),
			size = UDim2.new(1 / 3, -BASE_PADDING * 2 / 3, (242 + BASE_PADDING / 2) / BASE_WINDOW_HEIGHT, -BASE_PADDING / 2),
			pos = scale(0.5, 0),
		},
		{
			header = "Infinite Yield", body = nil, footer = "github.com/EdgeIY",
			url = "https://raw.githubusercontent.com/EdgeIY/infiniteyield/master/source", index = 3,
			bg = "rbxassetid://8992291444", bgSize = Vector2.new(1023, 682),
			ds = "rbxassetid://8992291268", dsSize = Vector2.new(1.15, 1.4), dsPos = Vector2.new(0.5, 0.6),
			anchor = Vector2.new(0.5, 0),
			size = UDim2.new(1 / 3, -BASE_PADDING * 2 / 3, (242 + BASE_PADDING) / BASE_WINDOW_HEIGHT, -BASE_PADDING),
			pos = UDim2.new(0.5, 0, 1 - (590 + BASE_PADDING / 2) / BASE_WINDOW_HEIGHT, BASE_PADDING / 2),
		},
		{
			header = "Dex Explorer", body = nil, footer = "github.com/LorekeeperZinnia",
			url = "https://pastebin.com/raw/mMbsHWiQ", index = 1,
			bg = "rbxassetid://8992290931", bgSize = Vector2.new(818, 1023),
			ds = "rbxassetid://8992291101", dsSize = Vector2.new(1.15, 1.35), dsPos = Vector2.new(0.5, 0.55),
			anchor = Vector2.new(0.5, 1),
			size = UDim2.new(1 / 3, -BASE_PADDING * 2 / 3, (300 + BASE_PADDING / 2) / BASE_WINDOW_HEIGHT, -BASE_PADDING / 2),
			pos = scale(0.5, 1),
		},
		{
			header = "Unnamed ESP", body = nil, footer = "github.com/ic3w0lf22",
			url = "https://raw.githubusercontent.com/ic3w0lf22/Unnamed-ESP/master/UnnamedESP.lua", index = 6,
			bg = "rbxassetid://8992290714", bgSize = Vector2.new(1023, 682),
			ds = "rbxassetid://8992290570", dsSize = Vector2.new(1.15, 1.35), dsPos = Vector2.new(0.5, 0.55),
			anchor = Vector2.new(1, 0),
			size = UDim2.new(1 / 3, -BASE_PADDING * 2 / 3, (300 + BASE_PADDING / 2) / BASE_WINDOW_HEIGHT, -BASE_PADDING / 2),
			pos = scale(1, 0),
		},
		{
			header = "EvoV2", body = "Reliable cheats for\nRoblox's top shooter\ngames, reimagined.", footer = "projectevo.xyz",
			url = "https://projectevo.xyz/script/loader.lua", index = 2,
			bg = "rbxassetid://8992290314", bgSize = Vector2.new(682, 1023),
			ds = "rbxassetid://8992290105", dsSize = Vector2.new(1.15, 1.22), dsPos = Vector2.new(0.5, 0.53),
			anchor = Vector2.new(1, 1),
			size = UDim2.new(1 / 3, -BASE_PADDING * 2 / 3, (532 + BASE_PADDING / 2) / BASE_WINDOW_HEIGHT, -BASE_PADDING / 2),
			pos = scale(1, 1),
		},
	}

	for _, sc in ipairs(scriptCards) do
		local closedPos = sc.pos + UDim2.new(0, 0, 1, 48 * 3 + 56)
		local root = Instance.new("Frame")
		root.Name = "Script_" .. sc.header
		root.AnchorPoint = sc.anchor
		root.Size = sc.size
		root.Position = closedPos
		root.BackgroundTransparency = 1
		root.Parent = scriptsCanvas

		local inner = Instance.new("Frame")
		inner.AnchorPoint = Vector2.new(0.5, 0.5)
		inner.Size = scale(1, 1)
		inner.Position = scale(0.5, 0.5)
		inner.BackgroundTransparency = 1
		inner.Parent = root

		local ds = Instance.new("ImageLabel")
		ds.Image = sc.ds
		ds.AnchorPoint = Vector2.new(0.5, 0.5)
		ds.Size = scale(sc.dsSize.X, sc.dsSize.Y)
		ds.Position = scale(sc.dsPos.X, sc.dsPos.Y)
		ds.BackgroundTransparency = 1
		ds.Parent = inner

		local bgImg = Instance.new("ImageLabel")
		bgImg.Image = sc.bg
		bgImg.ImageRectSize = sc.bgSize - Vector2.new(100, 100)
		bgImg.ScaleType = Enum.ScaleType.Crop
		bgImg.Size = scale(1, 1)
		bgImg.BackgroundTransparency = 1
		bgImg.Parent = inner
		makeCorner(bgImg, 16)
		onParallax(function(off)
			bgImg.ImageRectOffset = Vector2.new(50, 50) + off * Vector2.new(50, 50)
		end)

		local contentWrap = Instance.new("Frame")
		contentWrap.Size = scale(1, 1)
		contentWrap.ClipsDescendants = true
		contentWrap.BackgroundTransparency = 1
		contentWrap.Parent = inner

		local contentPad = Instance.new("UIPadding")
		contentPad.Parent = contentWrap
		onScaleChanged(function(s)
			local p = UDim.new(0, s * 48)
			contentPad.PaddingTop = p
			contentPad.PaddingLeft = p
			contentPad.PaddingBottom = p
			contentPad.PaddingRight = p
		end)

		local hdr = Instance.new("TextLabel")
		hdr.Text = sc.header
		hdr.TextColor3 = hex("#FFFFFF")
		hdr.Font = Enum.Font.GothamBlack
		hdr.BackgroundTransparency = 1
		hdr.Parent = contentWrap
		local hdrScale = Instance.new("UIScale")
		hdrScale.Parent = hdr
		onScaleChanged(function(s) hdrScale.Scale = s end)

		if sc.body == nil then
			hdr.TextSize = 48
			hdr.TextXAlignment = Enum.TextXAlignment.Center
			hdr.TextYAlignment = Enum.TextYAlignment.Center
			hdr.AnchorPoint = Vector2.new(0.5, 0.5)
			hdr.Size = scale(1, 1)
			hdr.Position = scale(0.5, 0.5)
		else
			hdr.TextSize = 64
			hdr.TextXAlignment = Enum.TextXAlignment.Left
			hdr.TextYAlignment = Enum.TextYAlignment.Top
			hdr.Size = scale(1, 70 / 416)

			local bodyLbl = Instance.new("TextLabel")
			bodyLbl.Text = sc.body
			bodyLbl.TextColor3 = hex("#FFFFFF")
			bodyLbl.Font = Enum.Font.GothamBlack
			bodyLbl.TextSize = 36
			bodyLbl.TextXAlignment = Enum.TextXAlignment.Left
			bodyLbl.TextYAlignment = Enum.TextYAlignment.Top
			bodyLbl.Size = scale(1, 70 / 416)
			bodyLbl.BackgroundTransparency = 1
			bodyLbl.Parent = contentWrap
			local bScale = Instance.new("UIScale")
			bScale.Parent = bodyLbl
			onScaleChanged(function(s)
				bScale.Scale = s
				bodyLbl.Position = px(0, 110 * s)
			end)
		end

		local ftr = Instance.new("TextLabel")
		ftr.Text = sc.footer
		ftr.TextColor3 = hex("#FFFFFF")
		ftr.Font = Enum.Font.GothamBlack
		ftr.TextSize = 18
		ftr.TextXAlignment = Enum.TextXAlignment.Center
		ftr.TextYAlignment = Enum.TextYAlignment.Bottom
		ftr.AnchorPoint = Vector2.new(0.5, 1)
		ftr.Size = scale(1, 20 / 416)
		ftr.Position = scale(0.5, 1)
		ftr.BackgroundTransparency = 1
		ftr.Parent = contentWrap
		local ftrScale = Instance.new("UIScale")
		ftrScale.Parent = ftr
		onScaleChanged(function(s) ftrScale.Scale = s end)

		-- Hover sheen & glow border
		local sheen = Instance.new("Frame")
		sheen.Size = scale(1, 1)
		sheen.BackgroundColor3 = hex("#FFFFFF")
		sheen.BackgroundTransparency = 1
		sheen.BorderSizePixel = 0
		sheen.Parent = inner
		makeCorner(sheen, 16)
		local sheenGrad = Instance.new("UIGradient")
		sheenGrad.Transparency = NumberSequence.new(0.75, 1)
		sheenGrad.Rotation = 45
		sheenGrad.Offset = Vector2.new(-1, -1)
		sheenGrad.Parent = sheen

		local _, hoverStroke = makeBorder(inner, 3, 18, hex("#FFFFFF"), 1)
		local hoverGrad = Instance.new("UIGradient")
		hoverGrad.Transparency = NumberSequence.new(0.7, 0.9)
		hoverGrad.Rotation = 45
		hoverGrad.Offset = Vector2.new(-1, -1)
		hoverGrad.Parent = hoverStroke

		local _, baseStroke = makeBorder(inner, 1, 16, hex("#FFFFFF"), 0.8)

		local btn = Instance.new("TextButton")
		btn.Size = scale(1, 1)
		btn.Text = ""
		btn.BackgroundTransparency = 1
		btn.ZIndex = 5
		btn.Parent = root

		local isHovered = false
		local isPressed = false

		local posSp = createSpringAnimator(closedPos, function(v) root.Position = v end)
		local sizeSp = createSpringAnimator(scale(1, 1), function(v) inner.Size = v end)
		local sheenTrSp = createSpringAnimator(1, function(v)
			sheen.BackgroundTransparency = v
			hoverStroke.Transparency = v
		end)
		local sheenOffSp = createSpringAnimator(Vector2.new(-1, -1), function(v)
			sheenGrad.Offset = v
			hoverGrad.Offset = v
		end)
		local baseTrSp = createSpringAnimator(0.8, function(v) baseStroke.Transparency = v end)

		local function refreshHover()
			sizeSp:setGoal((isHovered and not isPressed) and UDim2.new(1, 48, 1, 48) or scale(1, 1), { frequency = 2 })
			local sheenOpts = { dampingRatio = 3, frequency = 2 }
			sheenTrSp:setGoal(isHovered and 0 or 1, sheenOpts)
			sheenOffSp:setGoal(isHovered and Vector2.new(0, 0) or Vector2.new(-1, -1), sheenOpts)
			baseTrSp:setGoal(isHovered and 1 or 0.8)
		end

		btn.Activated:Connect(function() runRemoteScript(sc.url, sc.header) end)
		btn.MouseEnter:Connect(function() isHovered = true; refreshHover() end)
		btn.MouseLeave:Connect(function() isHovered = false; isPressed = false; refreshHover() end)
		btn.MouseButton1Down:Connect(function() isPressed = true; refreshHover() end)
		btn.MouseButton1Up:Connect(function() isPressed = false; refreshHover() end)

		local th: thread? = nil
		subscribe(function(k)
			if k == "dashboard:open" or k == "dashboard:page" then
				local open = State.dashboard.isOpen and State.dashboard.page == DashboardPage.Scripts
				if th then task.cancel(th); th = nil end
				th = task.delay(sc.index * 0.03, function()
					posSp:setGoal(open and sc.pos or closedPos, { frequency = 2.2, dampingRatio = 0.75 })
				end)
			end
		end)
	end

	local hideScriptsThread: thread? = nil
	subscribe(function(k)
		if k == "dashboard:page" or k == "dashboard:open" then
			local shouldMount = State.dashboard.page == DashboardPage.Scripts and State.dashboard.isOpen
			if hideScriptsThread then task.cancel(hideScriptsThread); hideScriptsThread = nil end
			if shouldMount then
				scriptsCanvas.Visible = true
			else
				hideScriptsThread = task.delay(2, function()
					if State.dashboard.page ~= DashboardPage.Scripts or not State.dashboard.isOpen then
						scriptsCanvas.Visible = false
					end
				end)
			end
		end
	end)
end

--------------------------------------------------------------------------------
-- Page 4: OPTIONS (Config, Shortcuts, Themes)
--------------------------------------------------------------------------------
do
	local optionsCanvas = Instance.new("Frame")
	optionsCanvas.Name = "OptionsPage"
	optionsCanvas.Size = scale(1, 1)
	optionsCanvas.Position = scale(0, 1)
	optionsCanvas.AnchorPoint = Vector2.new(0, 1)
	optionsCanvas.BackgroundTransparency = 1
	optionsCanvas.Parent = PagesContainer

	local optScale = Instance.new("UIScale")
	optScale.Parent = optionsCanvas
	onScaleChanged(function(s) optScale.Scale = s end)

	local PADDING = 20
	local ENTRY_HEIGHT = 60
	local ENTRY_WIDTH = 326 - 24 * 2
	local TEXT_PAD = 16

	-- Card 0: Config (Acrylic Blur)
	do
		local content = createCard(optionsCanvas, {
			index = 0,
			page = DashboardPage.Options,
			size = px(326, 184),
			position = UDim2.new(0, 0, 1, -416 - 48),
			getTheme = function(t) return t.options.config end,
		})

		local titleLbl = Instance.new("TextLabel")
		titleLbl.Text = "Options"
		titleLbl.Font = Enum.Font.GothamBlack
		titleLbl.TextSize = 20
		titleLbl.TextXAlignment = Enum.TextXAlignment.Left
		titleLbl.TextYAlignment = Enum.TextYAlignment.Top
		titleLbl.Position = px(24, 24)
		titleLbl.Size = px(200, 24)
		titleLbl.BackgroundTransparency = 1
		titleLbl.Parent = content

		local wrap = Instance.new("Frame")
		wrap.Size = px(326, 348)
		wrap.Position = px(0, 68)
		wrap.ClipsDescendants = true
		wrap.BackgroundTransparency = 1
		wrap.Parent = content
		local wrapPad = Instance.new("UIPadding")
		wrapPad.PaddingLeft = UDim.new(0, 24)
		wrapPad.PaddingRight = UDim.new(0, 24)
		wrapPad.PaddingTop = UDim.new(0, 8)
		wrapPad.Parent = wrap

		local scroll = Instance.new("ScrollingFrame")
		scroll.Size = scale(1, 1)
		scroll.CanvasSize = px(0, 1 * (ENTRY_HEIGHT + PADDING) + PADDING)
		scroll.BackgroundTransparency = 1
		scroll.BorderSizePixel = 0
		scroll.ScrollBarImageTransparency = 1
		scroll.ScrollBarThickness = 0
		scroll.ClipsDescendants = false
		scroll.Parent = wrap

		local hovered = false
		local row = Instance.new("Frame")
		row.Size = px(ENTRY_WIDTH, ENTRY_HEIGHT)
		row.Position = px(0, 0)
		row.BackgroundTransparency = 1
		row.Parent = scroll

		local glow = makeGlow(row, "Size70", UDim2.new(1, 36, 1, 36), px(-18, 5 - 18), hex("#000000"), 0.5)
		local fill = Instance.new("Frame")
		fill.Size = scale(1, 1)
		fill.BorderSizePixel = 0
		fill.Parent = row
		makeCorner(fill, 8)

		local lbl = Instance.new("TextLabel")
		lbl.Text = "Acrylic background blurring"
		lbl.Font = Enum.Font.GothamBold
		lbl.TextSize = 16
		lbl.TextXAlignment = Enum.TextXAlignment.Left
		lbl.TextYAlignment = Enum.TextYAlignment.Center
		lbl.Position = px(TEXT_PAD, 1)
		lbl.Size = UDim2.new(1, -TEXT_PAD, 1, -1)
		lbl.BackgroundTransparency = 1
		lbl.ClipsDescendants = true
		lbl.Parent = row

		local bFrame, bStroke = makeBorder(row, 1, 8, hex("#FFFFFF"), 0.8)
		local btn = Instance.new("TextButton")
		btn.Text = ""
		btn.Size = scale(1, 1)
		btn.BackgroundTransparency = 1
		btn.ZIndex = 4
		btn.Parent = row

		local bgSp = createSpringAnimator(hex("#242424"), function(c) fill.BackgroundColor3 = c end)
		local glColSp = createSpringAnimator(hex("#000000"), function(c) glow.ImageColor3 = c end)
		local glTrSp = createSpringAnimator(0.5, function(v) glow.ImageTransparency = v end)
		local fgSp = createSpringAnimator(hex("#FFFFFF"), function(c) lbl.TextColor3 = c; bStroke.Color = c end)
		local txTrSp = createSpringAnimator(0.5, function(v) lbl.TextTransparency = v end)

		local function refresh()
			local cfg = Store.getTheme().options.config
			titleLbl.TextColor3 = cfg.foreground
			local bt = cfg.configButton
			local active = State.options.config.acrylicBlur == true
			local tBg = active and bt.accent or (hovered and (bt.backgroundHovered or bt.background:Lerp(bt.accent, 0.1)) or bt.background)
			local tGlCol = active and bt.accent or (hovered and (bt.backgroundHovered or bt.dropshadow:Lerp(bt.accent, 0.5)) or bt.dropshadow)
			local tGlTr = active and bt.glowTransparency or (hovered and lerpNumber(bt.dropshadowTransparency, bt.glowTransparency, 0.5) or bt.dropshadowTransparency)
			local tFg = (active and bt.foregroundAccent) and bt.foregroundAccent or bt.foreground
			local tTxTr = active and 0 or (hovered and bt.foregroundTransparency / 2 or bt.foregroundTransparency)
			fill.BackgroundTransparency = bt.backgroundTransparency
			bFrame.Visible = bt.outlined == true
			bgSp:setGoal(tBg)
			glColSp:setGoal(tGlCol)
			glTrSp:setGoal(tGlTr)
			fgSp:setGoal(tFg)
			txTrSp:setGoal(tTxTr)
		end

		local hint = "<font face='GothamBlack'>Toggle BG blur</font> in some themes. May be detectable when enabled."
		btn.Activated:Connect(function() Store.setConfig("acrylicBlur", not State.options.config.acrylicBlur) end)
		btn.MouseEnter:Connect(function() hovered = true; Store.setHint(hint); refresh() end)
		btn.MouseLeave:Connect(function() hovered = false; Store.setHint(nil); refresh() end)
		subscribe(function(k)
			if k == "options:config" or k == "options:theme" then refresh() end
		end)
		refresh()
	end

	-- Card 1: Shortcuts (Refresh & Godmode omitted, 6 shortcuts matching original)
	do
		local shortcutEntries = {
			{ action = "toggleDashboard", desc = "Open Orca", trigger = function() Store.toggleDashboard() end },
			{ action = "toggleFlight", desc = "Toggle flight", trigger = function() Store.setJobActive("flight", not State.jobs.flight.active) end },
			{ action = "setFreecam", desc = "Set freecam", trigger = function() Store.setJobActive("freecam", not State.jobs.freecam.active) end },
			{ action = "setGhost", desc = "Set ghost mode", trigger = function() Store.setJobActive("ghost", not State.jobs.ghost.active) end },
			{ action = "setSpeed", desc = "Set walk speed", trigger = function() Store.setJobActive("walkSpeed", not State.jobs.walkSpeed.active) end },
			{ action = "setJumpHeight", desc = "Set jump height", trigger = function() Store.setJobActive("jumpHeight", not State.jobs.jumpHeight.active) end },
		}

		local content = createCard(optionsCanvas, {
			index = 1,
			page = DashboardPage.Options,
			size = px(326, 416),
			position = UDim2.new(0, 0, 1, 0),
			getTheme = function(t) return t.options.shortcuts end,
		})

		local titleLbl = Instance.new("TextLabel")
		titleLbl.Text = "Shortcuts"
		titleLbl.Font = Enum.Font.GothamBlack
		titleLbl.TextSize = 20
		titleLbl.TextXAlignment = Enum.TextXAlignment.Left
		titleLbl.TextYAlignment = Enum.TextYAlignment.Top
		titleLbl.Position = px(24, 24)
		titleLbl.Size = px(200, 24)
		titleLbl.BackgroundTransparency = 1
		titleLbl.Parent = content

		local wrap = Instance.new("Frame")
		wrap.Size = px(326, 348)
		wrap.Position = px(0, 68)
		wrap.ClipsDescendants = true
		wrap.BackgroundTransparency = 1
		wrap.Parent = content
		local wrapPad = Instance.new("UIPadding")
		wrapPad.PaddingLeft = UDim.new(0, 24)
		wrapPad.PaddingRight = UDim.new(0, 24)
		wrapPad.PaddingTop = UDim.new(0, 8)
		wrapPad.Parent = wrap

		local scroll = Instance.new("ScrollingFrame")
		scroll.Size = scale(1, 1)
		scroll.CanvasSize = px(0, #shortcutEntries * (ENTRY_HEIGHT + PADDING) + PADDING)
		scroll.BackgroundTransparency = 1
		scroll.BorderSizePixel = 0
		scroll.ScrollBarImageTransparency = 1
		scroll.ScrollBarThickness = 0
		scroll.ClipsDescendants = false
		scroll.Parent = wrap

		local selectedItem: string? = nil

		-- Global shortcut dispatcher & rebind listener
		trackConn(UserInputService.InputBegan:Connect(function(input, processed)
			if processed or UserInputService:GetFocusedTextBox() then
				return
			end
			if selectedItem ~= nil then
				if input.UserInputType == Enum.UserInputType.MouseButton1 then
					selectedItem = nil
					emit("shortcuts:select")
					return
				end
				local kc = input.KeyCode
				if kc == Enum.KeyCode.Unknown then return end
				if kc == Enum.KeyCode.Escape or kc == Enum.KeyCode.Backspace then
					Store.setShortcut(selectedItem, nil)
					selectedItem = nil
					emit("shortcuts:select")
				elseif kc == Enum.KeyCode.Return then
					selectedItem = nil
					emit("shortcuts:select")
				else
					Store.setShortcut(selectedItem, kc.Value)
					selectedItem = nil
					emit("shortcuts:select")
				end
				return
			end

			for _, entry in ipairs(shortcutEntries) do
				local boundVal = State.options.shortcuts[entry.action]
				if boundVal ~= nil and input.KeyCode.Value == boundVal then
					entry.trigger()
				end
			end
		end))

		local function getKeyName(val: number?): string
			if val == nil then return "Not bound" end
			for _, kc in ipairs(Enum.KeyCode:GetEnumItems()) do
				if kc.Value == val then
					return kc.Name
				end
			end
			return "Not bound"
		end

		for i, entry in ipairs(shortcutEntries) do
			local idx = i - 1
			local hovered = false

			local row = Instance.new("Frame")
			row.Size = px(ENTRY_WIDTH, ENTRY_HEIGHT)
			row.Position = px(-ENTRY_WIDTH - 24, (PADDING + ENTRY_HEIGHT) * idx)
			row.ZIndex = idx
			row.BackgroundTransparency = 1
			row.Parent = scroll

			local glow = makeGlow(row, "Size70", UDim2.new(1, 36, 1, 36), px(-18, 5 - 18), hex("#000000"), 0.5)
			local fill = Instance.new("Frame")
			fill.Size = scale(1, 1)
			fill.BorderSizePixel = 0
			fill.Parent = row
			makeCorner(fill, 8)

			local lbl = Instance.new("TextLabel")
			lbl.Text = entry.desc
			lbl.Font = Enum.Font.GothamBold
			lbl.TextSize = 16
			lbl.TextXAlignment = Enum.TextXAlignment.Left
			lbl.TextYAlignment = Enum.TextYAlignment.Center
			lbl.Position = px(TEXT_PAD, 1)
			lbl.Size = UDim2.new(1, -TEXT_PAD, 1, -1)
			lbl.BackgroundTransparency = 1
			lbl.ClipsDescendants = true
			lbl.Parent = row

			local keyLbl = Instance.new("TextLabel")
			keyLbl.Font = Enum.Font.GothamBold
			keyLbl.TextSize = 16
			keyLbl.TextXAlignment = Enum.TextXAlignment.Center
			keyLbl.TextYAlignment = Enum.TextYAlignment.Center
			keyLbl.TextTruncate = Enum.TextTruncate.AtEnd
			keyLbl.AnchorPoint = Vector2.new(1, 0)
			keyLbl.Position = UDim2.new(1, 0, 0, 1)
			keyLbl.Size = UDim2.new(0, 124, 1, -1)
			keyLbl.BackgroundTransparency = 1
			keyLbl.ClipsDescendants = true
			keyLbl.Parent = row

			local sep = Instance.new("Frame")
			sep.BackgroundTransparency = 0.8
			sep.BorderSizePixel = 0
			sep.Parent = row

			local bFrame, bStroke = makeBorder(row, 1, 8, hex("#FFFFFF"), 0.8)
			local btn = Instance.new("TextButton")
			btn.Text = ""
			btn.Size = scale(1, 1)
			btn.BackgroundTransparency = 1
			btn.ZIndex = 4
			btn.Parent = row

			local posSp = createSpringAnimator(px(-ENTRY_WIDTH - 24, (PADDING + ENTRY_HEIGHT) * idx), function(v) row.Position = v end)
			local bgSp = createSpringAnimator(hex("#242424"), function(c) fill.BackgroundColor3 = c end)
			local glColSp = createSpringAnimator(hex("#000000"), function(c) glow.ImageColor3 = c end)
			local glTrSp = createSpringAnimator(0.5, function(v) glow.ImageTransparency = v end)
			local fgSp = createSpringAnimator(hex("#FFFFFF"), function(c)
				lbl.TextColor3 = c
				keyLbl.TextColor3 = c
				sep.BackgroundColor3 = c
				bStroke.Color = c
			end)
			local txTrSp = createSpringAnimator(0.5, function(v)
				lbl.TextTransparency = v
				keyLbl.TextTransparency = v
			end)

			local th: thread? = nil
			local function refresh()
				local sc = Store.getTheme().options.shortcuts
				titleLbl.TextColor3 = sc.foreground
				local bt = sc.shortcutButton
				local isSel = selectedItem == entry.action
				local open = State.dashboard.isOpen and State.dashboard.page == DashboardPage.Options

				if th then task.cancel(th); th = nil end
				th = task.delay(open and (0.25 + idx * 0.04) or 0.23, function()
					posSp:setGoal(open and px(0, (PADDING + ENTRY_HEIGHT) * idx) or px(-ENTRY_WIDTH - 24, (PADDING + ENTRY_HEIGHT) * idx))
				end)

				keyLbl.Text = isSel and "Press key..." or getKeyName(State.options.shortcuts[entry.action])
				sep.Size = bt.outlined and UDim2.new(0, 1, 1, -2) or UDim2.new(0, 1, 1, -36)
				sep.Position = bt.outlined and UDim2.new(1, -124, 0, 1) or UDim2.new(1, -124, 0, 18)

				local tBg = isSel and bt.accent or (hovered and (bt.backgroundHovered or bt.background:Lerp(bt.accent, 0.1)) or bt.background)
				local tGlCol = isSel and bt.accent or (hovered and (bt.backgroundHovered or bt.dropshadow:Lerp(bt.accent, 0.5)) or bt.dropshadow)
				local tGlTr = isSel and bt.glowTransparency or (hovered and lerpNumber(bt.dropshadowTransparency, bt.glowTransparency, 0.5) or bt.dropshadowTransparency)
				local tFg = (isSel and bt.foregroundAccent) and bt.foregroundAccent or bt.foreground
				local tTxTr = isSel and 0 or (hovered and bt.foregroundTransparency / 2 or bt.foregroundTransparency)

				fill.BackgroundTransparency = bt.backgroundTransparency
				bFrame.Visible = bt.outlined == true
				bgSp:setGoal(tBg)
				glColSp:setGoal(tGlCol)
				glTrSp:setGoal(tGlTr)
				fgSp:setGoal(tFg)
				txTrSp:setGoal(tTxTr)
			end

			btn.Activated:Connect(function()
				selectedItem = (selectedItem == entry.action) and nil or entry.action
				emit("shortcuts:select")
			end)
			btn.MouseEnter:Connect(function() hovered = true; refresh() end)
			btn.MouseLeave:Connect(function() hovered = false; refresh() end)
			subscribe(function(k)
				if k == "dashboard:open" or k == "dashboard:page" or k == "options:theme" or k == "options:shortcuts" or k == "shortcuts:select" then
					refresh()
				end
			end)
			refresh()
		end
	end

	-- Card 2: Themes
	do
		local content = createCard(optionsCanvas, {
			index = 2,
			page = DashboardPage.Options,
			size = px(326, 416),
			position = UDim2.new(0, 374, 1, 0),
			getTheme = function(t) return t.options.themes end,
		})

		local titleLbl = Instance.new("TextLabel")
		titleLbl.Text = "Themes"
		titleLbl.Font = Enum.Font.GothamBlack
		titleLbl.TextSize = 20
		titleLbl.TextXAlignment = Enum.TextXAlignment.Left
		titleLbl.TextYAlignment = Enum.TextYAlignment.Top
		titleLbl.Position = px(24, 24)
		titleLbl.Size = px(200, 24)
		titleLbl.BackgroundTransparency = 1
		titleLbl.Parent = content

		local wrap = Instance.new("Frame")
		wrap.Size = px(326, 348)
		wrap.Position = px(0, 68)
		wrap.ClipsDescendants = true
		wrap.BackgroundTransparency = 1
		wrap.Parent = content
		local wrapPad = Instance.new("UIPadding")
		wrapPad.PaddingLeft = UDim.new(0, 24)
		wrapPad.PaddingRight = UDim.new(0, 24)
		wrapPad.PaddingTop = UDim.new(0, 8)
		wrapPad.Parent = wrap

		local scroll = Instance.new("ScrollingFrame")
		scroll.Size = scale(1, 1)
		scroll.CanvasSize = px(0, #Themes * (ENTRY_HEIGHT + PADDING) + PADDING)
		scroll.BackgroundTransparency = 1
		scroll.BorderSizePixel = 0
		scroll.ScrollBarImageTransparency = 1
		scroll.ScrollBarThickness = 0
		scroll.ClipsDescendants = false
		scroll.Parent = wrap

		for i, thm in ipairs(Themes) do
			local idx = i - 1
			local hovered = false

			local row = Instance.new("Frame")
			row.Size = px(ENTRY_WIDTH, ENTRY_HEIGHT)
			row.Position = px(-ENTRY_WIDTH - 24, (PADDING + ENTRY_HEIGHT) * idx)
			row.ZIndex = idx
			row.BackgroundTransparency = 1
			row.Parent = scroll

			local glow = makeGlow(row, "Size70", UDim2.new(1, 36, 1, 36), px(-18, 5 - 18), hex("#000000"), 0.5)
			local fill = Instance.new("Frame")
			fill.Size = scale(1, 1)
			fill.BorderSizePixel = 0
			fill.Parent = row
			makeCorner(fill, 8)

			local lbl = Instance.new("TextLabel")
			lbl.Text = thm.name
			lbl.Font = Enum.Font.GothamBold
			lbl.TextSize = 16
			lbl.TextXAlignment = Enum.TextXAlignment.Left
			lbl.TextYAlignment = Enum.TextYAlignment.Center
			lbl.Position = px(TEXT_PAD, 1)
			lbl.Size = UDim2.new(1, -TEXT_PAD, 1, -1)
			lbl.BackgroundTransparency = 1
			lbl.ClipsDescendants = true
			lbl.Parent = row

			-- Theme preview swatches
			local preview = Instance.new("Frame")
			preview.AnchorPoint = Vector2.new(1, 0)
			preview.Size = UDim2.new(0, 114, 1, -4)
			preview.Position = UDim2.new(1, -2, 0, 2)
			preview.BackgroundTransparency = 1
			preview.BorderSizePixel = 0
			preview.Parent = row
			makeCorner(preview, 6)

			local swatches = {
				{ anchor = Vector2.new(0, 0.5), pos = UDim2.new(0, 12, 0.5, 0), info = thm.preview.foreground },
				{ anchor = Vector2.new(0.5, 0.5), pos = UDim2.new(0.5, 0, 0.5, 0), info = thm.preview.background },
				{ anchor = Vector2.new(1, 0.5), pos = UDim2.new(1, -12, 0.5, 0), info = thm.preview.accent },
			}
			for _, sw in ipairs(swatches) do
				local dot = Instance.new("Frame")
				dot.AnchorPoint = sw.anchor
				dot.Size = px(25, 25)
				dot.Position = sw.pos
				dot.BackgroundColor3 = hex("#ffffff")
				dot.BorderSizePixel = 0
				dot.Parent = preview
				makeCorner(dot, "circular")
				local grad = Instance.new("UIGradient")
				grad.Color = sw.info.color
				if sw.info.transparency then grad.Transparency = sw.info.transparency end
				if sw.info.rotation then grad.Rotation = sw.info.rotation end
				grad.Parent = dot
				local st = Instance.new("UIStroke")
				st.Color = getLuminance(sw.info.color) > 0.5 and hex("#000000") or hex("#ffffff")
				st.Transparency = 0.5
				st.Thickness = 2
				st.Parent = dot
			end

			local bFrame, bStroke = makeBorder(row, 1, 8, hex("#FFFFFF"), 0.8)
			local btn = Instance.new("TextButton")
			btn.Text = ""
			btn.Size = scale(1, 1)
			btn.BackgroundTransparency = 1
			btn.ZIndex = 4
			btn.Parent = row

			local posSp = createSpringAnimator(px(-ENTRY_WIDTH - 24, (PADDING + ENTRY_HEIGHT) * idx), function(v) row.Position = v end)
			local bgSp = createSpringAnimator(hex("#242424"), function(c) fill.BackgroundColor3 = c end)
			local glColSp = createSpringAnimator(hex("#000000"), function(c) glow.ImageColor3 = c end)
			local glTrSp = createSpringAnimator(0.5, function(v) glow.ImageTransparency = v end)
			local fgSp = createSpringAnimator(hex("#FFFFFF"), function(c) lbl.TextColor3 = c; bStroke.Color = c end)
			local txTrSp = createSpringAnimator(0.5, function(v) lbl.TextTransparency = v end)

			local th: thread? = nil
			local function refresh()
				local tSec = Store.getTheme().options.themes
				titleLbl.TextColor3 = tSec.foreground
				local bt = tSec.themeButton
				local isSel = State.options.currentTheme == thm.name
				local open = State.dashboard.isOpen and State.dashboard.page == DashboardPage.Options

				if th then task.cancel(th); th = nil end
				th = task.delay(open and (0.3 + idx * 0.04) or 0.28, function()
					posSp:setGoal(open and px(0, (PADDING + ENTRY_HEIGHT) * idx) or px(-ENTRY_WIDTH - 24, (PADDING + ENTRY_HEIGHT) * idx))
				end)

				local tBg = isSel and bt.accent or (hovered and (bt.backgroundHovered or bt.background:Lerp(bt.accent, 0.1)) or bt.background)
				local tGlCol = isSel and bt.accent or (hovered and (bt.backgroundHovered or bt.dropshadow:Lerp(bt.accent, 0.5)) or bt.dropshadow)
				local tGlTr = isSel and bt.glowTransparency or (hovered and lerpNumber(bt.dropshadowTransparency, bt.glowTransparency, 0.5) or bt.dropshadowTransparency)
				local tFg = (isSel and bt.foregroundAccent) and bt.foregroundAccent or bt.foreground
				local tTxTr = isSel and 0 or (hovered and bt.foregroundTransparency / 2 or bt.foregroundTransparency)

				fill.BackgroundTransparency = bt.backgroundTransparency
				bFrame.Visible = bt.outlined == true
				bgSp:setGoal(tBg)
				glColSp:setGoal(tGlCol)
				glTrSp:setGoal(tGlTr)
				fgSp:setGoal(tFg)
				txTrSp:setGoal(tTxTr)
			end

			btn.Activated:Connect(function()
				if State.options.currentTheme ~= thm.name then
					Store.setTheme(thm.name)
				end
			end)
			btn.MouseEnter:Connect(function() hovered = true; refresh() end)
			btn.MouseLeave:Connect(function() hovered = false; refresh() end)
			subscribe(function(k)
				if k == "dashboard:open" or k == "dashboard:page" or k == "options:theme" then
					refresh()
				end
			end)
			refresh()
		end
	end
end

--------------------------------------------------------------------------------
-- Startup Open Behavior (Auto-open in Studio or after load; toggle with K)
--------------------------------------------------------------------------------
if IS_STUDIO or time() > 3 then
	task.defer(function()
		Store.toggleDashboard()
	end)
end

-- Optional unload hook exposed cleanly
env._ORCA_UNLOAD = function()
	env._ORCA_STANDALONE_LOADED = nil
	Store.setJobActive("flight", false)
	Store.setJobActive("freecam", false)
	Store.setJobActive("ghost", false)
	Store.setJobActive("walkSpeed", false)
	Store.setJobActive("jumpHeight", false)
	Store.setJobActive("spectate", false)
	for _, c in ipairs(Connections) do
		c:Disconnect()
	end
	table.clear(Connections)
	for _, inst in ipairs(CreatedInstances) do
		if inst and inst.Parent then
			inst:Destroy()
		end
	end
	table.clear(CreatedInstances)
end
