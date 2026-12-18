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

-- =========================
-- Settings
-- =========================

local TWEEN_SPEED = 22
local SAFE_RADIUS = 300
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
if oldGui then
    oldGui:Destroy()
end

local ScreenGui = Instance.new("ScreenGui")
ScreenGui.Name = "MM2AutoFarmGui"
ScreenGui.ResetOnSpawn = false
ScreenGui.Parent = PlayerGui

local MainFrame = Instance.new("Frame")
MainFrame.Size = UDim2.new(0, 290, 0, 88)
MainFrame.Position = UDim2.new(0.5, -145, 0.13, 0)
MainFrame.BackgroundColor3 = Color3.fromRGB(25, 25, 30)
MainFrame.BackgroundTransparency = 0.08
MainFrame.BorderSizePixel = 0
MainFrame.Parent = ScreenGui

local FrameCorner = Instance.new("UICorner")
FrameCorner.CornerRadius = UDim.new(0, 9)
FrameCorner.Parent = MainFrame

local Status = Instance.new("TextLabel")
Status.Size = UDim2.new(1, -12, 0, 35)
Status.Position = UDim2.new(0, 6, 0, 4)
Status.BackgroundTransparency = 1
Status.TextColor3 = Color3.fromRGB(245, 245, 245)
Status.TextSize = 14
Status.Font = Enum.Font.GothamBold
Status.Text = "Auto Farm: Starting..."
Status.Parent = MainFrame

local SpawnButton = Instance.new("TextButton")
SpawnButton.Size = UDim2.new(1, -16, 0, 38)
SpawnButton.Position = UDim2.new(0, 8, 0, 43)
SpawnButton.BackgroundColor3 = Color3.fromRGB(45, 115, 75)
SpawnButton.BorderSizePixel = 0
SpawnButton.TextColor3 = Color3.new(1, 1, 1)
SpawnButton.TextSize = 14
SpawnButton.Font = Enum.Font.GothamBold
SpawnButton.Text = SpawnPosition and "Update Safe Spawn" or "Set Safe Spawn"
SpawnButton.Parent = MainFrame

local ButtonCorner = Instance.new("UICorner")
ButtonCorner.CornerRadius = UDim.new(0, 7)
ButtonCorner.Parent = SpawnButton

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
        SpawnButton.Text = "Safe Spawn Saved"
        Status.Text = "Safe Zone: 300 studs"
    else
        SpawnButton.Text = "Save Failed - File API?"
        Status.Text = "Auto Farm: Config not saved"
    end

    task.delay(2, function()
        if SpawnButton and SpawnButton.Parent then
            SpawnButton.Text = "Update Safe Spawn"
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

local function ServerHop(reason)
    if ServerHopRunning then
        return
    end

    if os.clock() - LastServerHopAttempt < SERVER_HOP_RETRY_DELAY then
        return
    end

    ServerHopRunning = true
    LastServerHopAttempt = os.clock()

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

-- Hop after each 15-minute interval.
task.spawn(function()
    while Running do
        task.wait(SERVER_HOP_INTERVAL)

        if Running then
            ServerHop("15-minute timer")
        end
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
