-- MM2 Auto Farm for executor environments (Delta-style)
-- Features:
--   * Closest coin collection
--   * Safe spawn position saved to executor file
--   * 300-stud safe zone (farm and active movement are cancelled inside it)
--   * Noclip
--   * Server hop every 15 minutes
--   * If the current server has fewer than 3 players, prefer a server with more players
--
-- Note: executor APIs (readfile/writefile/request) and Roblox teleport permissions
-- vary by executor/version. This script cannot guarantee they are available.

local Players = game:GetService("Players")
local HttpService = game:GetService("HttpService")
local TeleportService = game:GetService("TeleportService")

local LocalPlayer = Players.LocalPlayer

-- Wait until the client and character are ready, then set the last device to Tablet.
task.spawn(function()
    if not game:IsLoaded() then
        game.Loaded:Wait()
    end

    local character = LocalPlayer.Character or LocalPlayer.CharacterAdded:Wait()
    if not character then return end

    local remotes = game:GetService("ReplicatedStorage"):WaitForChild("Remotes")
    local extras = remotes:WaitForChild("Extras")
    local changeLastDevice = extras:WaitForChild("ChangeLastDevice")

    -- Send the Tablet device signal once every 5 seconds.
    task.wait(1)
    while true do
        pcall(function()
            changeLastDevice:FireServer("Tablet")
        end)
        task.wait(5)
    end
end)

-- =========================
-- Settings
-- =========================

local TWEEN_SPEED = 22
local SAFE_RADIUS = 100
local COIN_LIMIT = 50

local SERVER_HOP_INTERVAL = 15 * 60
local LOW_PLAYER_THRESHOLD = 3
local SERVER_CHECK_INTERVAL = 10
local SERVER_HOP_RETRY_DELAY = 30

local LOBBY_RETURN_POSITION = Vector3.new(-4981.51, 308.51, 3.79)
local CONFIG_FILE = "MM2_AutoFarm_Config.json"

local Running = true
local Map = nil
local SpawnPosition = nil

local TweenRunning = false
local MovementToken = 0
local ServerHopRunning = false
local LastServerHopAttempt = 0
local NextServerHopAt = os.clock() + SERVER_HOP_INTERVAL

-- =========================
-- Executor file helpers
-- =========================

local function HasFileAPI()
    return type(isfile) == "function"
        and type(readfile) == "function"
        and type(writefile) == "function"
end

local function LoadConfig()
    if not HasFileAPI() then
        warn("[AutoFarm] Executor file API unavailable; spawn config won't persist.")
        return
    end

    if not isfile(CONFIG_FILE) then
        return
    end

    local ok, data = pcall(function()
        return HttpService:JSONDecode(readfile(CONFIG_FILE))
    end)

    if not ok or type(data) ~= "table" then
        warn("[AutoFarm] Config file is invalid.")
        return
    end

    -- Keep separate spawn positions for different Roblox experiences.
    if data.PlaceId ~= game.PlaceId then
        return
    end

    local p = data.SpawnPosition
    if type(p) == "table"
        and type(p.X) == "number"
        and type(p.Y) == "number"
        and type(p.Z) == "number" then

        SpawnPosition = Vector3.new(p.X, p.Y, p.Z)
        print("[AutoFarm] Safe spawn loaded:", SpawnPosition)
    end
end

local function SaveConfig()
    if not HasFileAPI() then
        warn("[AutoFarm] writefile/readfile/isfile unavailable.")
        return false
    end

    if not SpawnPosition then
        return false
    end

    local data = {
        PlaceId = game.PlaceId,
        SpawnPosition = {
            X = SpawnPosition.X,
            Y = SpawnPosition.Y,
            Z = SpawnPosition.Z
        }
    }

    local ok, err = pcall(function()
        writefile(CONFIG_FILE, HttpService:JSONEncode(data))
    end)

    if not ok then
        warn("[AutoFarm] Could not save config:", err)
        return false
    end

    return true
end

LoadConfig()

-- =========================
-- GUI
-- =========================

local PlayerGui = LocalPlayer:WaitForChild("PlayerGui")

local oldGui = PlayerGui:FindFirstChild("MM2AutoFarmGui")
if oldGui then oldGui:Destroy() end

local ScreenGui = Instance.new("ScreenGui")
ScreenGui.Name = "MM2AutoFarmGui"
ScreenGui.ResetOnSpawn = false
ScreenGui.Parent = PlayerGui

local MainFrame = Instance.new("Frame")
MainFrame.Size = UDim2.new(0, 340, 0, 218)
MainFrame.Position = UDim2.new(0.5, -170, 0.12, 0)
MainFrame.BackgroundColor3 = Color3.fromRGB(15, 17, 30)
MainFrame.BackgroundTransparency = 0.04
MainFrame.BorderSizePixel = 0
MainFrame.Parent = ScreenGui

local FrameCorner = Instance.new("UICorner")
FrameCorner.CornerRadius = UDim.new(0, 14)
FrameCorner.Parent = MainFrame

local FrameStroke = Instance.new("UIStroke")
FrameStroke.Color = Color3.fromRGB(105, 91, 220)
FrameStroke.Transparency = 0.28
FrameStroke.Thickness = 1.4
FrameStroke.Parent = MainFrame

local Header = Instance.new("TextLabel")
Header.Size = UDim2.new(1, -24, 0, 27)
Header.Position = UDim2.new(0, 13, 0, 9)
Header.BackgroundTransparency = 1
Header.Text = "✦  MM2  /  AUTO FARM"
Header.TextColor3 = Color3.fromRGB(220, 222, 255)
Header.TextSize = 16
Header.Font = Enum.Font.GothamBold
Header.TextXAlignment = Enum.TextXAlignment.Left
Header.Parent = MainFrame

local Status = Instance.new("TextLabel")
Status.Size = UDim2.new(1, -24, 0, 25)
Status.Position = UDim2.new(0, 13, 0, 40)
Status.BackgroundTransparency = 1
Status.TextColor3 = Color3.fromRGB(164, 174, 202)
Status.TextSize = 12
Status.Font = Enum.Font.Gotham
Status.Text = "Auto Farm: Starting..."
Status.TextXAlignment = Enum.TextXAlignment.Left
Status.Parent = MainFrame

local TimerLabel = Instance.new("TextLabel")
TimerLabel.Size = UDim2.new(1, -24, 0, 22)
TimerLabel.Position = UDim2.new(0, 13, 0, 64)
TimerLabel.BackgroundTransparency = 1
TimerLabel.TextColor3 = Color3.fromRGB(117, 207, 255)
TimerLabel.TextSize = 12
TimerLabel.Font = Enum.Font.GothamSemibold
TimerLabel.Text = "NEXT SERVER HOP  ·  15:00"
TimerLabel.TextXAlignment = Enum.TextXAlignment.Left
TimerLabel.Parent = MainFrame

local function MakeButton(name, text, position, size, color)
    local button = Instance.new("TextButton")
    button.Name = name
    button.Size = size
    button.Position = position
    button.BackgroundColor3 = color
    button.BorderSizePixel = 0
    button.Text = text
    button.TextColor3 = Color3.fromRGB(245, 246, 255)
    button.TextSize = 12
    button.Font = Enum.Font.GothamBold
    button.AutoButtonColor = true
    button.Parent = MainFrame

    local corner = Instance.new("UICorner")
    corner.CornerRadius = UDim.new(0, 8)
    corner.Parent = button
    return button
end

local SpawnButton = MakeButton(
    "SpawnButton",
    SpawnPosition and "UPDATE SAFE SPAWN" or "SET SAFE SPAWN",
    UDim2.new(0, 12, 0, 96),
    UDim2.new(1, -24, 0, 34),
    Color3.fromRGB(48, 91, 132)
)

local NoRenderButton = MakeButton(
    "NoRenderButton",
    "NO RENDER: OFF",
    UDim2.new(0, 12, 0, 138),
    UDim2.new(0.5, -18, 0, 34),
    Color3.fromRGB(69, 57, 125)
)

local ForceHopButton = MakeButton(
    "ForceHopButton",
    "FORCE SERVER HOP",
    UDim2.new(0.5, 6, 0, 138),
    UDim2.new(0.5, -18, 0, 34),
    Color3.fromRGB(120, 65, 145)
)

local Footer = Instance.new("TextLabel")
Footer.Size = UDim2.new(1, -24, 0, 20)
Footer.Position = UDim2.new(0, 12, 0, 184)
Footer.BackgroundTransparency = 1
Footer.Text = "OPTIMIZED CLIENT  •  COSMIC MODE"
Footer.TextColor3 = Color3.fromRGB(103, 113, 145)
Footer.TextSize = 9
Footer.Font = Enum.Font.GothamMedium
Footer.Parent = MainFrame

-- Keep text and controls above the animated background web.
for _, guiObject in ipairs({Header, Status, TimerLabel, SpawnButton, NoRenderButton, ForceHopButton, Footer}) do
    guiObject.ZIndex = 5
end

-- =========================
-- Utility functions
-- =========================

local function IsValid(object)
    return object ~= nil and object.Parent ~= nil
end

local function GetCharacterParts()
    local character = LocalPlayer.Character
    if not character then
        return nil, nil
    end

    return character, character:FindFirstChild("HumanoidRootPart")
end

local function IsInsideSafeZone(root)
    if not SpawnPosition or not root then
        return false
    end

    return (root.Position - SpawnPosition).Magnitude <= SAFE_RADIUS
end

local function CancelMovement()
    MovementToken = MovementToken + 1
    TweenRunning = false
end

local function SetNoclip()
    local character = LocalPlayer.Character
    if not character then
        return
    end

    for _, object in ipairs(character:GetDescendants()) do
        if object:IsA("BasePart") then
            object.CanCollide = false
        end
    end
end

local function GetMap()
    for _, object in ipairs(workspace:GetChildren()) do
        if object.Name ~= "Lobby" and object:FindFirstChild("Spawns") then
            return object
        end
    end

    return nil
end

local function GetCoinCounter()
    local ok, result = pcall(function()
        return LocalPlayer.PlayerGui.MainGUI.Game.CoinBags.Container
            .Candy.CurrencyFrame.Icon.Coins
    end)

    if ok then
        return result
    end

    return nil
end

local function GetClosestCoin()
    local _, root = GetCharacterParts()
    if not root or not IsValid(Map) then
        return nil, math.huge
    end

    local container = Map:FindFirstChild("CoinContainer")
    if not container then
        return nil, math.huge
    end

    local closestCoin = nil
    local closestDistance = math.huge

    for _, coin in ipairs(container:GetChildren()) do
        if IsValid(coin)
            and coin:IsA("BasePart")
            and coin:FindFirstChild("TouchInterest")
            and coin:FindFirstChild("CoinVisual") then

            local distance = (coin.Position - root.Position).Magnitude
            if distance < closestDistance then
                closestDistance = distance
                closestCoin = coin
            end
        end
    end

    return closestCoin, closestDistance
end

-- =========================
-- Movement
-- =========================

local function TweenToCoin(target, duration)
    if TweenRunning or not IsValid(target) then
        return
    end

    local _, root = GetCharacterParts()
    if not root or IsInsideSafeZone(root) then
        return
    end

    TweenRunning = true
    MovementToken = MovementToken + 1
    local myToken = MovementToken

    local startPosition = root.Position
    local startTime = os.clock()
    duration = math.max(duration, 0.03)

    while Running and myToken == MovementToken do
        if not IsValid(root) or not IsValid(target) then
            break
        end

        if IsInsideSafeZone(root) then
            break
        end

        local alpha = math.clamp((os.clock() - startTime) / duration, 0, 1)
        root.Position = startPosition:Lerp(target.Position, alpha)
        root.Velocity = Vector3.zero

        if alpha >= 1 then
            break
        end

        task.wait()
    end

    if myToken == MovementToken and IsValid(root) then
        if IsValid(target) and not IsInsideSafeZone(root) then
            root.Position = target.Position
        end
        root.Velocity = Vector3.zero
        TweenRunning = false
    end
end

-- =========================
-- No-render / lightweight optimization
-- =========================

local NoRenderEnabled = false
local OriginalVisualProperties = {}
local OriginalLighting = {}
local CosmicGui = Instance.new("ScreenGui")
CosmicGui.Name = "MM2CosmicWeb"
CosmicGui.ResetOnSpawn = false
CosmicGui.IgnoreGuiInset = true
CosmicGui.DisplayOrder = 20
CosmicGui.Enabled = false
CosmicGui.Parent = PlayerGui

local function RememberProperty(object, property)
    if not OriginalVisualProperties[object] then
        OriginalVisualProperties[object] = {}
    end
    if OriginalVisualProperties[object][property] == nil then
        local ok, value = pcall(function() return object[property] end)
        if ok then OriginalVisualProperties[object][property] = value end
    end
end

local function SetVisualProperty(object, property, value)
    RememberProperty(object, property)
    pcall(function() object[property] = value end)
end

local CosmicAnimationConnection = nil

local function StopCosmicWeb()
    if CosmicAnimationConnection then
        CosmicAnimationConnection:Disconnect()
        CosmicAnimationConnection = nil
    end
    CosmicGui.Enabled = false
    local oldCanvas = MainFrame:FindFirstChild("CosmicWebCanvas")
    if oldCanvas then oldCanvas:Destroy() end
end

local function BuildCosmicWeb()
    StopCosmicWeb()

    -- Draw directly over the panel background, not in a separate ScreenGui.
    -- This keeps the effect aligned with the GUI and avoids covering its buttons.
    CosmicGui.Enabled = false

    local canvas = Instance.new("Frame")
    canvas.Name = "CosmicWebCanvas"
    canvas.BackgroundTransparency = 1
    canvas.BorderSizePixel = 0
    canvas.Position = UDim2.fromScale(0, 0)
    canvas.Size = UDim2.fromScale(1, 1)
    canvas.ZIndex = 2
    canvas.Active = false
    canvas.Parent = MainFrame

    local rng = Random.new()
    local nodes = {}
    local lines = {}
    local nodeCount = 22
    local canvasWidth, canvasHeight = 340, 218

    for i = 1, nodeCount do
        local dot = Instance.new("Frame")
        dot.Name = "WebNode"
        dot.AnchorPoint = Vector2.new(0.5, 0.5)
        dot.Size = UDim2.fromOffset(rng:NextInteger(2, 4), rng:NextInteger(2, 4))
        dot.Position = UDim2.fromOffset(rng:NextNumber(8, canvasWidth - 8), rng:NextNumber(8, canvasHeight - 8))
        dot.BackgroundColor3 = Color3.fromRGB(143, 196, 255)
        dot.BackgroundTransparency = 0.12
        dot.BorderSizePixel = 0
        dot.ZIndex = 3
        dot.Parent = canvas

        local round = Instance.new("UICorner")
        round.CornerRadius = UDim.new(1, 0)
        round.Parent = dot

        local glow = Instance.new("UIStroke")
        glow.Color = Color3.fromRGB(115, 145, 255)
        glow.Thickness = 1
        glow.Transparency = 0.45
        glow.Parent = dot

        nodes[i] = {
            x = rng:NextNumber(8, canvasWidth - 8),
            y = rng:NextNumber(8, canvasHeight - 8),
            vx = rng:NextNumber(-10, 10),
            vy = rng:NextNumber(-8, 8),
            phase = rng:NextNumber(0, math.pi * 2),
            gui = dot,
            glow = glow
        }
    end

    -- A reusable line pool avoids creating/destroying Instances every frame.
    local maxLines = nodeCount * 3
    for i = 1, maxLines do
        local line = Instance.new("Frame")
        line.Name = "WebLine"
        line.AnchorPoint = Vector2.new(0, 0.5)
        line.BorderSizePixel = 0
        line.BackgroundColor3 = Color3.fromRGB(105, 143, 255)
        line.BackgroundTransparency = 1
        line.Size = UDim2.fromOffset(0, 1)
        line.ZIndex = 2
        line.Parent = canvas
        lines[i] = line
    end

    local RunService = game:GetService("RunService")
    local elapsed = 0

    CosmicAnimationConnection = RunService.RenderStepped:Connect(function(dt)
        if not NoRenderEnabled or not canvas.Parent then
            StopCosmicWeb()
            return
        end

        -- Keep the canvas sized to the actual panel.
        canvasWidth = math.max(MainFrame.AbsoluteSize.X, 1)
        canvasHeight = math.max(MainFrame.AbsoluteSize.Y, 1)
        elapsed = elapsed + math.min(dt, 0.05)

        for _, node in ipairs(nodes) do
            node.x = node.x + node.vx * dt
            node.y = node.y + node.vy * dt

            -- Softly bounce from the panel edges.
            if node.x < 7 then node.x = 7; node.vx = math.abs(node.vx) end
            if node.x > canvasWidth - 7 then node.x = canvasWidth - 7; node.vx = -math.abs(node.vx) end
            if node.y < 7 then node.y = 7; node.vy = math.abs(node.vy) end
            if node.y > canvasHeight - 7 then node.y = canvasHeight - 7; node.vy = -math.abs(node.vy) end

            node.gui.Position = UDim2.fromOffset(node.x, node.y)
            local pulse = (math.sin(elapsed * 1.8 + node.phase) + 1) * 0.5
            node.gui.BackgroundTransparency = 0.12 + pulse * 0.42
            node.glow.Transparency = 0.28 + pulse * 0.48
        end

        local lineIndex = 0
        local maxDistance = 112
        for i = 1, #nodes do
            local a = nodes[i]
            for j = i + 1, #nodes do
                local b = nodes[j]
                local dx, dy = b.x - a.x, b.y - a.y
                local distance = math.sqrt(dx * dx + dy * dy)

                if distance < maxDistance and lineIndex < maxLines then
                    lineIndex = lineIndex + 1
                    local line = lines[lineIndex]
                    line.Position = UDim2.fromOffset(a.x, a.y)
                    line.Size = UDim2.fromOffset(distance, 1)
                    line.Rotation = math.deg(math.atan2(dy, dx))
                    line.BackgroundTransparency = 0.76 + 0.2 * (distance / maxDistance)
                end
            end
        end

        for i = lineIndex + 1, maxLines do
            lines[i].BackgroundTransparency = 1
            lines[i].Size = UDim2.fromOffset(0, 1)
        end
    end)
end

local function SetNoRender(enabled)
    NoRenderEnabled = enabled

    if enabled then
        -- Disable 3D rendering where the client exposes this API.
        pcall(function()
            game:GetService("RunService"):Set3dRenderingEnabled(false)
        end)

        for _, object in ipairs(game:GetDescendants()) do
            if object:IsA("BasePart") then
                SetVisualProperty(object, "Material", Enum.Material.SmoothPlastic)
                SetVisualProperty(object, "Reflectance", 0)
                SetVisualProperty(object, "CastShadow", false)
            elseif object:IsA("Decal") or object:IsA("Texture") then
                SetVisualProperty(object, "Transparency", 1)
            elseif object:IsA("ParticleEmitter") or object:IsA("Trail")
                or object:IsA("Beam") or object:IsA("Fire")
                or object:IsA("Smoke") or object:IsA("Sparkles") then
                SetVisualProperty(object, "Enabled", false)
            elseif object:IsA("PostEffect") then
                SetVisualProperty(object, "Enabled", false)
            end
        end

        local lighting = game:GetService("Lighting")
        OriginalLighting.GlobalShadows = lighting.GlobalShadows
        OriginalLighting.FogEnd = lighting.FogEnd
        lighting.GlobalShadows = false
        lighting.FogEnd = 1000000

        BuildCosmicWeb()
        NoRenderButton.Text = "NO RENDER: ON"
        NoRenderButton.BackgroundColor3 = Color3.fromRGB(34, 125, 133)
    else
        pcall(function()
            game:GetService("RunService"):Set3dRenderingEnabled(true)
        end)

        for object, properties in pairs(OriginalVisualProperties) do
            if object and object.Parent then
                for property, value in pairs(properties) do
                    pcall(function() object[property] = value end)
                end
            end
        end
        OriginalVisualProperties = {}

        local lighting = game:GetService("Lighting")
        for property, value in pairs(OriginalLighting) do
            pcall(function() lighting[property] = value end)
        end
        OriginalLighting = {}

        StopCosmicWeb()
        NoRenderButton.Text = "NO RENDER: OFF"
        NoRenderButton.BackgroundColor3 = Color3.fromRGB(69, 57, 125)
    end
end

NoRenderButton.MouseButton1Click:Connect(function()
    SetNoRender(not NoRenderEnabled)
end)

-- =========================
-- Safe spawn button
-- =========================

SpawnButton.MouseButton1Click:Connect(function()
    local _, root = GetCharacterParts()

    if not root then
        Status.Text = "Auto Farm: Character not ready"
        return
    end

    SpawnPosition = root.Position
    CancelMovement()

    if SaveConfig() then
        SpawnButton.Text = "SAFE SPAWN SAVED"
        Status.Text = "Safe Zone: 300 studs"
    else
        SpawnButton.Text = "SAVE FAILED"
        Status.Text = "Auto Farm: Config not saved"
    end

    task.delay(2, function()
        if SpawnButton and SpawnButton.Parent then
            SpawnButton.Text = "UPDATE SAFE SPAWN"
        end
    end)
end)

-- Keep lightweight settings applied to newly spawned map/character effects.
game.DescendantAdded:Connect(function(object)
    if not NoRenderEnabled then return end
    task.defer(function()
        if not object or not object.Parent then return end
        if object:IsA("Decal") or object:IsA("Texture") then
            SetVisualProperty(object, "Transparency", 1)
        elseif object:IsA("ParticleEmitter") or object:IsA("Trail")
            or object:IsA("Beam") or object:IsA("Fire")
            or object:IsA("Smoke") or object:IsA("Sparkles")
            or object:IsA("PostEffect") then
            SetVisualProperty(object, "Enabled", false)
        elseif object:IsA("BasePart") then
            SetVisualProperty(object, "Reflectance", 0)
            SetVisualProperty(object, "CastShadow", false)
        end
    end)
end)

-- Reapply noclip after respawn.
LocalPlayer.CharacterAdded:Connect(function()
    task.wait(0.5)
    SetNoclip()
end)

-- =========================
-- Auto farm
-- =========================

local function UpdateAutoFarm()
    Map = GetMap()
    SetNoclip()

    local _, root = GetCharacterParts()
    if not root then
        Status.Text = "Auto Farm: Waiting for character"
        return
    end

    -- Safe zone is checked before coin logic and also inside the tween.
    if IsInsideSafeZone(root) then
        CancelMovement()
        root.Velocity = Vector3.zero
        Status.Text = "Auto Farm: Safe Spawn Zone"
        return
    end

    local coins = GetCoinCounter()
    if not coins then
        Status.Text = "Auto Farm: Waiting for coin counter"
        return
    end

    local coinCount = tonumber(coins.Text) or 0

    if IsValid(Map) and coinCount < COIN_LIMIT then
        local closestCoin, distance = GetClosestCoin()

        if IsValid(closestCoin) then
            Status.Text = "Auto Farm: Collecting " .. tostring(coinCount) .. "/" .. COIN_LIMIT
            root.Velocity = Vector3.zero

            if not TweenRunning then
                task.spawn(function()
                    TweenToCoin(closestCoin, distance / TWEEN_SPEED)
                end)
            end
        else
            Status.Text = "Auto Farm: Searching for coins"
        end
    else
        if coinCount >= COIN_LIMIT then
            Status.Text = "Auto Farm: Coin Full"
        else
            Status.Text = "Auto Farm: Idle"
        end

        root.Velocity = Vector3.zero
        root.Position = LOBBY_RETURN_POSITION
    end
end

-- =========================
-- Server hopping
-- =========================

local function GetHttpResponse(url)
    -- Prefer executor request APIs, then try game:HttpGet.
    local requestFunction = nil

    if type(request) == "function" then
        requestFunction = request
    elseif type(http_request) == "function" then
        requestFunction = http_request
    elseif syn and type(syn.request) == "function" then
        requestFunction = syn.request
    end

    if requestFunction then
        local response = requestFunction({
            Url = url,
            Method = "GET"
        })

        if response and response.Body then
            return response.Body
        end

        error("HTTP request returned no response body")
    end

    return game:HttpGet(url)
end

local function FetchPublicServers()
    local url = "https://games.roblox.com/v1/games/"
        .. tostring(game.PlaceId)
        .. "/servers/Public?sortOrder=Desc&limit=100"

    local ok, body = pcall(function()
        return GetHttpResponse(url)
    end)

    if not ok then
        warn("[ServerHop] HTTP failed:", body)
        return {}
    end

    local decodedOk, data = pcall(function()
        return HttpService:JSONDecode(body)
    end)

    if not decodedOk or type(data) ~= "table" or type(data.data) ~= "table" then
        warn("[ServerHop] Invalid server list response")
        return {}
    end

    return data.data
end

local function ServerHop(reason, force)
    if ServerHopRunning then
        return
    end

    if not force and os.clock() - LastServerHopAttempt < SERVER_HOP_RETRY_DELAY then
        return
    end

    ServerHopRunning = true
    LastServerHopAttempt = os.clock()
    NextServerHopAt = os.clock() + SERVER_HOP_INTERVAL

    Status.Text = "Server Hop: Finding a server..."
    print("[ServerHop] Reason:", reason)

    local currentPlayers = #Players:GetPlayers()
    local servers = FetchPublicServers()
    local candidates = {}

    for _, server in ipairs(servers) do
        local playing = tonumber(server.playing) or 0
        local maxPlayers = tonumber(server.maxPlayers) or 0

        if type(server.id) == "string"
            and server.id ~= game.JobId
            and playing >= LOW_PLAYER_THRESHOLD
            and playing < maxPlayers then

            -- When the current server is underpopulated, only choose
            -- a server with strictly more players than the current one.
            if currentPlayers >= LOW_PLAYER_THRESHOLD or playing > currentPlayers then
                table.insert(candidates, server)
            end
        end
    end

    table.sort(candidates, function(a, b)
        return (tonumber(a.playing) or 0) > (tonumber(b.playing) or 0)
    end)

    if #candidates == 0 then
        warn("[ServerHop] No suitable public server found.")
        Status.Text = "Server Hop: No server found"
        ServerHopRunning = false
        return
    end

    local target = candidates[1]
    print("[ServerHop] Joining:", target.id, "Players:", target.playing)

    local teleportOk, teleportError = pcall(function()
        TeleportService:TeleportToPlaceInstance(
            game.PlaceId,
            target.id,
            LocalPlayer
        )
    end)

    if not teleportOk then
        warn("[ServerHop] Teleport failed:", teleportError)
        Status.Text = "Server Hop: Teleport failed"
        ServerHopRunning = false
        return
    end

    -- If teleport does not start, allow another attempt after the retry delay.
    task.delay(20, function()
        ServerHopRunning = false
    end)
end

ForceHopButton.MouseButton1Click:Connect(function()
    ForceHopButton.Text = "SEARCHING..."
    task.spawn(function()
        ServerHop("Manual force server hop", true)
        task.wait(2)
        if ForceHopButton and ForceHopButton.Parent then
            ForceHopButton.Text = "FORCE SERVER HOP"
        end
    end)
end)

TeleportService.TeleportInitFailed:Connect(function(player, result, message)
    if player == LocalPlayer then
        warn("[ServerHop] TeleportInitFailed:", result, message)
        ServerHopRunning = false
        Status.Text = "Server Hop: Teleport failed"
    end
end)

-- Check low population periodically.
task.spawn(function()
    while Running do
        task.wait(SERVER_CHECK_INTERVAL)

        if #Players:GetPlayers() < LOW_PLAYER_THRESHOLD then
            ServerHop("Current server has fewer than 3 players")
        end
    end
end)

-- Live countdown and automatic 15-minute server hop.
task.spawn(function()
    while Running do
        local remaining = math.max(0, math.ceil(NextServerHopAt - os.clock()))
        local minutes = math.floor(remaining / 60)
        local seconds = remaining % 60
        TimerLabel.Text = string.format("NEXT SERVER HOP  ·  %02d:%02d", minutes, seconds)

        if remaining <= 0 then
            ServerHop("15-minute timer")
            NextServerHopAt = os.clock() + SERVER_HOP_INTERVAL
        end
        task.wait(1)
    end
end)

-- =========================
-- Main loop
-- =========================

while Running do
    local ok, err = pcall(UpdateAutoFarm)

    if not ok then
        warn("[AutoFarm] Update error:", err)
        Status.Text = "Auto Farm: Error (see console)"
    end

    task.wait(0.1)
end
