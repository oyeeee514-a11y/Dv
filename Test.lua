--// Universal Silent Aim System v5.0 - FULL REWRITE

local Services = {
    Players = game:GetService("Players"),
    RunService = game:GetService("RunService"),
    UserInputService = game:GetService("UserInputService"),
    CoreGui = game:GetService("CoreGui"),
    StarterGui = game:GetService("StarterGui"),
    HttpService = game:GetService("HttpService"),
    ReplicatedStorage = game:GetService("ReplicatedStorage")
}

local LocalPlayer = Services.Players.LocalPlayer
local Camera = workspace.CurrentCamera
local Mouse = LocalPlayer:GetMouse()

local function createState(initialValue)
    local state = { _value = initialValue, _listeners = {} }
    function state:get() return self._value end
    function state:set(newValue)
        if self._value ~= newValue then
            self._value = newValue
            for _, callback in ipairs(self._listeners) do
                pcall(callback, newValue)
            end
        end
    end
    function state:onChange(callback)
        table.insert(self._listeners, callback)
    end
    return state
end

local Settings = {
    SilentAim = {
        Enabled = createState(false),
        TeamCheck = createState(true),
        HitChance = createState(100),
        AutoShoot = createState(false),
        ShootDelay = createState(100)
    },
    AimAssist = {
        FOV = createState(150),
        Smoothness = createState(1),
        PredictionAmount = createState(0.135)
    },
    Targeting = {
        AimPart = createState("Head"),
        MaxDistance = createState(2000),
        VisibilityCheck = createState(false),
        TargetLock = createState(false)
    },
    AntiCheat = {
        PositionJitter = createState(false),
        JitterAmount = createState(2),
        MissChance = createState(0),
        SafeMode = createState(true)
    },
    Visuals = {
        ShowFOV = createState(true),
        FOVColor = createState(Color3.fromRGB(255, 50, 50)),
        FOVFilled = createState(false),
        FOVAlpha = createState(0.3)
    }
}

local CombatState = {
    CurrentTarget = nil,
    LastPredictedPosition = nil,
    LastShotTime = 0,
    WeaponRemote = nil,
    HookedRemotes = {},
    IsInitialized = false,
    MouseDown = false
}

local WeaponDetector = {
    ScannedTools = {},
    ActiveWeapons = {},
    CurrentWeapon = nil
}

function WeaponDetector:Scan()
    self.ActiveWeapons = {}
    local character = LocalPlayer.Character
    if not character then return end
    
    local function scanTool(tool)
        if not tool or self.ScannedTools[tool] then return end
        self.ScannedTools[tool] = true
        
        for _, child in ipairs(tool:GetDescendants()) do
            if child:IsA("RemoteEvent") then
                table.insert(self.ActiveWeapons, {
                    Remote = child,
                    Type = "Event",
                    Tool = tool,
                    Name = tool.Name
                })
                self.CurrentWeapon = child
            elseif child:IsA("RemoteFunction") then
                table.insert(self.ActiveWeapons, {
                    Remote = child,
                    Type = "Function",
                    Tool = tool,
                    Name = tool.Name
                })
                self.CurrentWeapon = child
            end
        end
    end
    
    local tool = character:FindFirstChildOfClass("Tool")
    if tool then scanTool(tool) end
    
    local backpack = LocalPlayer:FindFirstChild("Backpack")
    if backpack then
        for _, item in ipairs(backpack:GetChildren()) do
            if item:IsA("Tool") then scanTool(item) end
        end
    end
end

WeaponDetector:Scan()
LocalPlayer.CharacterAdded:Connect(function()
    WeaponDetector.ScannedTools = {}
    task.wait(0.5)
    WeaponDetector:Scan()
end)

local function predictPosition(target)
    if not target or not target.Part then return nil end
    local velocity = target.Part.Velocity or Vector3.zero
    local prediction = Settings.AimAssist.PredictionAmount:get()
    local predictedPosition = target.Part.Position + (velocity * prediction)
    
    if Settings.AntiCheat.PositionJitter:get() then
        local jitter = Settings.AntiCheat.JitterAmount:get() / 100
        predictedPosition = predictedPosition + Vector3.new(
            (math.random() - 0.5) * jitter,
            (math.random() - 0.5) * jitter,
            (math.random() - 0.5) * jitter
        )
    end
    
    return predictedPosition
end

local function getBestTarget()
    if not Camera or not Camera.CFrame then return nil end
    local localCharacter = LocalPlayer.Character
    if not localCharacter then return nil end
    local localRoot = localCharacter:FindFirstChild("HumanoidRootPart")
    if not localRoot then return nil end
    
    local screenCenter = Vector2.new(Camera.ViewportSize.X / 2, Camera.ViewportSize.Y / 2)
    local fovSize = Settings.AimAssist.FOV:get()
    local bestTarget = nil
    local bestDistance = fovSize
    
    local players = Services.Players:GetPlayers()
    for _, player in ipairs(players) do
        if player == LocalPlayer then continue end
        if Settings.SilentAim.TeamCheck:get() and player.Team == LocalPlayer.Team then continue end
        
        local character = player.Character
        if not character then continue end
        local humanoid = character:FindFirstChildOfClass("Humanoid")
        if not humanoid or humanoid.Health <= 0 then continue end
        
        local partName = Settings.Targeting.AimPart:get()
        local targetPart = character:FindFirstChild(partName) or character:FindFirstChild("Head")
        if not targetPart then continue end
        
        local worldDistance = (targetPart.Position - localRoot.Position).Magnitude
        if worldDistance > Settings.Targeting.MaxDistance:get() then continue end
        
        local screenPos, onScreen = Camera:WorldToViewportPoint(targetPart.Position)
        if not onScreen then continue end
        
        local screenDistance = (Vector2.new(screenPos.X, screenPos.Y) - screenCenter).Magnitude
        if screenDistance < bestDistance then
            bestDistance = screenDistance
            bestTarget = {
                Player = player,
                Character = character,
                Part = targetPart,
                Humanoid = humanoid,
                Position = targetPart.Position,
                Velocity = targetPart.Velocity or Vector3.zero,
                Distance = worldDistance,
                ScreenDistance = screenDistance
            }
        end
    end
    
    return bestTarget
end

local function fireWeapon(targetPosition)
    if not targetPosition then return false end
    
    local weaponRemotes = WeaponDetector.ActiveWeapons
    if #weaponRemotes == 0 then
        WeaponDetector:Scan()
        weaponRemotes = WeaponDetector.ActiveWeapons
        if #weaponRemotes == 0 then return false end
    end
    
    local currentTime = os.clock() * 1000
    if currentTime - CombatState.LastShotTime < Settings.SilentAim.ShootDelay:get() then
        return false
    end
    
    if math.random(1, 100) > Settings.SilentAim.HitChance:get() then
        CombatState.LastShotTime = currentTime
        return false
    end
    
    if math.random(1, 100) <= Settings.AntiCheat.MissChance:get() then
        CombatState.LastShotTime = currentTime
        return false
    end
    
    local success = false
    for _, weapon in ipairs(weaponRemotes) do
        if success then break end
        pcall(function()
            if weapon.Type == "Function" then
                weapon.Remote:InvokeServer(targetPosition)
            else
                weapon.Remote:FireServer(targetPosition)
            end
            success = true
        end)
    end
    
    if success then
        CombatState.LastShotTime = currentTime
    end
    
    return success
end

local function setupNamecallHook()
    local success = pcall(function()
        local mt = getrawmetatable(game)
        local oldNamecall = mt.__namecall
        
        setreadonly(mt, false)
        
        mt.__namecall = newcclosure(function(self, ...)
            local method = getnamecallmethod()
            local args = {...}
            
            if Settings.SilentAim.Enabled:get() and CombatState.LastPredictedPosition then
                if method == "FireServer" or method == "InvokeServer" then
                    if WeaponDetector.CurrentWeapon and self == WeaponDetector.CurrentWeapon then
                        return oldNamecall(self, CombatState.LastPredictedPosition)
                    end
                end
            end
            
            return oldNamecall(self, ...)
        end)
        
        setreadonly(mt, true)
        CombatState.IsInitialized = true
        return true
    end)
    
    return success
end

setupNamecallHook()

local FOVCircle = Drawing.new("Circle")
FOVCircle.Visible = false
FOVCircle.Thickness = 2
FOVCircle.Radius = Settings.AimAssist.FOV:get()
FOVCircle.Position = Vector2.new(Camera.ViewportSize.X / 2, Camera.ViewportSize.Y / 2)
FOVCircle.Color = Settings.Visuals.FOVColor:get()
FOVCircle.Transparency = Settings.Visuals.FOVAlpha:get()

local function updateFOVCircle()
    if not Settings.Visuals.ShowFOV:get() then
        FOVCircle.Visible = false
        return
    end
    
    FOVCircle.Visible = Settings.SilentAim.Enabled:get()
    FOVCircle.Radius = Settings.AimAssist.FOV:get()
    FOVCircle.Position = Vector2.new(Camera.ViewportSize.X / 2, Camera.ViewportSize.Y / 2)
    FOVCircle.Color = Settings.Visuals.FOVColor:get()
    FOVCircle.Transparency = Settings.Visuals.FOVAlpha:get()
    FOVCircle.Filled = Settings.Visuals.FOVFilled:get()
end

Services.UserInputService.InputBegan:Connect(function(input, gameProcessed)
    if input.UserInputType == Enum.UserInputType.MouseButton1 then
        CombatState.MouseDown = true
        if Settings.SilentAim.Enabled:get() and Settings.SilentAim.AutoShoot:get() then
            if CombatState.LastPredictedPosition then
                fireWeapon(CombatState.LastPredictedPosition)
            end
        end
    end
end)

Services.UserInputService.InputEnded:Connect(function(input)
    if input.UserInputType == Enum.UserInputType.MouseButton1 then
        CombatState.MouseDown = false
    end
end)

Services.RunService.RenderStepped:Connect(function(deltaTime)
    if not Settings.SilentAim.Enabled:get() then
        CombatState.LastPredictedPosition = nil
        CombatState.CurrentTarget = nil
        updateFOVCircle()
        return
    end
    
    updateFOVCircle()
    
    if not Camera or not Camera.CFrame then return end
    
    local target = getBestTarget()
    CombatState.CurrentTarget = target
    
    if target then
        CombatState.LastPredictedPosition = predictPosition(target)
    else
        CombatState.LastPredictedPosition = nil
    end
    
    if Settings.SilentAim.AutoShoot:get() and CombatState.MouseDown then
        if CombatState.LastPredictedPosition then
            fireWeapon(CombatState.LastPredictedPosition)
        end
    end
end)

local function createGUI()
    local screenGui = Instance.new("ScreenGui")
    screenGui.Name = "SilentAimGUI_v5"
    screenGui.Parent = Services.CoreGui
    screenGui.ResetOnSpawn = false
    screenGui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
    
    local menuBtn = Instance.new("TextButton")
    menuBtn.Name = "MenuButton"
    menuBtn.Size = UDim2.new(0, 45, 0, 45)
    menuBtn.Position = UDim2.new(0, 20, 0, 20)
    menuBtn.BackgroundColor3 = Color3.fromRGB(255, 50, 50)
    menuBtn.BackgroundTransparency = 0.2
    menuBtn.BorderSizePixel = 0
    menuBtn.Text = "🎯"
    menuBtn.TextSize = 22
    menuBtn.Font = Enum.Font.GothamBlack
    menuBtn.ZIndex = 10
    menuBtn.Parent = screenGui
    
    local btnCorner = Instance.new("UICorner")
    btnCorner.CornerRadius = UDim.new(1, 0)
    btnCorner.Parent = menuBtn
    
    local mainFrame = Instance.new("Frame")
    mainFrame.Name = "MainFrame"
    mainFrame.Size = UDim2.new(0, 350, 0, 280)
    mainFrame.Position = UDim2.new(0.5, -175, 0.5, -140)
    mainFrame.BackgroundColor3 = Color3.fromRGB(15, 15, 25)
    mainFrame.BackgroundTransparency = 0.05
    mainFrame.BorderSizePixel = 0
    mainFrame.Active = true
    mainFrame.Draggable = true
    mainFrame.Visible = false
    mainFrame.ZIndex = 5
    mainFrame.Parent = screenGui
    
    local corner = Instance.new("UICorner")
    corner.CornerRadius = UDim.new(0, 12)
    corner.Parent = mainFrame
    
    local titleBar = Instance.new("Frame")
    titleBar.Size = UDim2.new(1, 0, 0, 40)
    titleBar.BackgroundColor3 = Color3.fromRGB(255, 50, 50)
    titleBar.BackgroundTransparency = 0.3
    titleBar.BorderSizePixel = 0
    titleBar.Parent = mainFrame
    
    local titleCorner = Instance.new("UICorner")
    titleCorner.CornerRadius = UDim.new(0, 12)
    titleCorner.Parent = titleBar
    
    local title = Instance.new("TextLabel")
    title.Size = UDim2.new(1, 0, 1, 0)
    title.BackgroundTransparency = 1
    title.Text = "  Silent Aim v5.0"
    title.TextColor3 = Color3.fromRGB(255, 255, 255)
    title.TextSize = 16
    title.Font = Enum.Font.GothamBold
    title.TextXAlignment = Enum.TextXAlignment.Left
    title.Parent = titleBar
    
    local tabHolder = Instance.new("Frame")
    tabHolder.Size = UDim2.new(1, 0, 0, 35)
    tabHolder.Position = UDim2.new(0, 0, 0, 45)
    tabHolder.BackgroundTransparency = 1
    tabHolder.Parent = mainFrame
    
    local contentFrame = Instance.new("Frame")
    contentFrame.Size = UDim2.new(1, -20, 1, -90)
    contentFrame.Position = UDim2.new(0, 10, 0, 85)
    contentFrame.BackgroundTransparency = 1
    contentFrame.Parent = mainFrame
    
    local toggleBtn = Instance.new("TextButton")
    toggleBtn.Size = UDim2.new(0, 200, 0, 45)
    toggleBtn.Position = UDim2.new(0.5, -100, 0.1, 0)
    toggleBtn.BackgroundColor3 = Color3.fromRGB(255, 50, 50)
    toggleBtn.Text = "ENABLE SILENT AIM"
    toggleBtn.TextColor3 = Color3.fromRGB(255, 255, 255)
    toggleBtn.TextSize = 15
    toggleBtn.Font = Enum.Font.GothamBold
    toggleBtn.Parent = contentFrame
    
    local btnCorner2 = Instance.new("UICorner")
    btnCorner2.CornerRadius = UDim.new(0, 8)
    btnCorner2.Parent = toggleBtn
    
    local statusLabel = Instance.new("TextLabel")
    statusLabel.Size = UDim2.new(1, 0, 0, 25)
    statusLabel.Position = UDim2.new(0, 0, 0.35, 0)
    statusLabel.BackgroundTransparency = 1
    statusLabel.Text = "🔴 DISABLED"
    statusLabel.TextColor3 = Color3.fromRGB(255, 100, 100)
    statusLabel.TextSize = 14
    statusLabel.Font = Enum.Font.Gotham
    statusLabel.Parent = contentFrame
    
    local infoLabel = Instance.new("TextLabel")
    infoLabel.Size = UDim2.new(1, 0, 0, 60)
    infoLabel.Position = UDim2.new(0, 0, 0.55, 0)
    infoLabel.BackgroundTransparency = 1
    infoLabel.Text = "Right Shift to toggle menu\nLeft Click to shoot\nAuto-detects weapon remotes"
    infoLabel.TextColor3 = Color3.fromRGB(150, 150, 150)
    infoLabel.TextSize = 12
    infoLabel.Font = Enum.Font.Gotham
    infoLabel.TextWrapped = true
    infoLabel.Parent = contentFrame
    
    menuBtn.MouseButton1Click:Connect(function()
        mainFrame.Visible = not mainFrame.Visible
    end)
    
    Services.UserInputService.InputBegan:Connect(function(input)
        if input.KeyCode == Enum.KeyCode.RightShift then
            mainFrame.Visible = not mainFrame.Visible
        end
    end)
    
    toggleBtn.MouseButton1Click:Connect(function()
        local enabled = not Settings.SilentAim.Enabled:get()
        Settings.SilentAim.Enabled:set(enabled)
        
        if enabled then
            toggleBtn.BackgroundColor3 = Color3.fromRGB(50, 200, 50)
            toggleBtn.Text = "DISABLE SILENT AIM"
            statusLabel.Text = "🟢 ENABLED"
            statusLabel.TextColor3 = Color3.fromRGB(100, 255, 100)
        else
            toggleBtn.BackgroundColor3 = Color3.fromRGB(255, 50, 50)
            toggleBtn.Text = "ENABLE SILENT AIM"
            statusLabel.Text = "🔴 DISABLED"
            statusLabel.TextColor3 = Color3.fromRGB(255, 100, 100)
            CombatState.LastPredictedPosition = nil
            CombatState.CurrentTarget = nil
        end
    end)
end

createGUI()

local notification = Instance.new("TextLabel")
notification.Size = UDim2.new(0, 300, 0, 40)
notification.Position = UDim2.new(0.5, -150, 0.1, 0)
notification.BackgroundColor3 = Color3.fromRGB(0, 0, 0)
notification.BackgroundTransparency = 0.3
notification.BorderSizePixel = 0
notification.Text = "Silent Aim v5.0 Loaded Successfully"
notification.TextColor3 = Color3.fromRGB(255, 255, 255)
notification.TextSize = 14
notification.Font = Enum.Font.Gotham
notification.Parent = Services.CoreGui

local notifCorner = Instance.new("UICorner")
notifCorner.CornerRadius = UDim.new(0, 8)
notifCorner.Parent = notification

task.wait(3)
notification:Destroy()

print("Silent Aim v5.0 - Loaded")
print("FOV:", Settings.AimAssist.FOV:get())
print("Prediction:", Settings.AimAssist.PredictionAmount:get())
print("Target Part:", Settings.Targeting.AimPart:get())
