--!nonstrict
-- SourceSync plugin entry point: toolbar + buttons, wired to the Manager.

local RunService = game:GetService("RunService")

local Settings = require(script.Settings)
local Manager = require(script.Manager)
local ReceiverPicker = require(script.ReceiverPicker)
local Assets = require(script.Assets)
local Log = require(script.Log)

local settings = Settings.new()
settings:load()

local manager = Manager.new(settings, plugin)

-- When several receivers are live and none can be auto-matched, let the user pick one.
local picker = ReceiverPicker.new(plugin)
manager:onNeedsChoice(function(candidates)
	picker:show(candidates, function(root)
		manager:chooseReceiver(root)
	end)
end)

local toolbar = plugin:CreateToolbar("SourceSync")

local connectButton =
	toolbar:CreateButton("SourceSync", "Toggle live sourcemap sync to the VS Code receiver", Assets.Idle, "SourceSync")
connectButton.ClickableWhenViewportHidden = true

local editButton =
	toolbar:CreateButton("EditSettings", "Open TestService.SourceSync_Settings", Assets.Settings, "Settings")
editButton.ClickableWhenViewportHidden = true

local regenButton =
	toolbar:CreateButton("Regenerate", "Rebuild and resend the sourcemap now", Assets.Regenerate, "Regenerate")
regenButton.ClickableWhenViewportHidden = true

manager:onConnectionChanged(function(connected)
	connectButton:SetActive(connected)
	connectButton.Icon = if connected then Assets.Connected else Assets.Idle
end)

connectButton.Click:Connect(function()
	if manager:isConnected() then
		manager:disconnect()
	else
		manager:connect()
	end
	connectButton:SetActive(manager:isConnected())
end)

editButton.Click:Connect(function()
	local moduleScript = settings:getModule()
	if moduleScript then
		game:GetService("Selection"):Set({ moduleScript })
		plugin:OpenScript(moduleScript)
	else
		Log.warn("Settings module not available yet.")
	end
end)

regenButton.Click:Connect(function()
	manager:regenerate()
end)

if settings:get() and settings:get().startAutomatically and RunService:IsEdit() then
	task.defer(function()
		manager:connect()
		connectButton:SetActive(manager:isConnected())
	end)
end

plugin.Unloading:Connect(function()
	if manager:isConnected() then
		manager:disconnect()
	end
end)

Log.debug("SourceSync plugin loaded.")
