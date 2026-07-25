--!nonstrict
--[[
	Settings manager. Mirrors the luau-lsp Companion's UX: a ModuleScript named
	`SourceSync_Settings` lives in TestService, is created from Default on first run, is kept
	parented to TestService, live-reloads on edit (debounced), and is type-validated against
	Default (a key whose type doesn't match the default is rejected with a warning).
]]

local TestService = game:GetService("TestService")
local Log = require(script.Parent.Log)
local Default = require(script.Default)

local MODULE_NAME = "SourceSync_Settings"
local RELOAD_DEBOUNCE = 0.75

local Settings = {}
Settings.__index = Settings

function Settings.new()
	return setmetatable({
		_module = nil,
		_value = nil,
		_loaded = false,
		_changed = {},
		_sourceConn = nil,
		_reloadToken = 0,
	}, Settings)
end

function Settings:onChanged(callback)
	table.insert(self._changed, callback)
end

function Settings:_fireChanged()
	for _, cb in self._changed do
		task.spawn(cb, self._value)
	end
end

function Settings:isLoaded(): boolean
	return self._loaded
end

function Settings:get()
	return self._value
end

function Settings:getModule()
	return self._module
end

function Settings:_ensureModule()
	local existing = TestService:FindFirstChild(MODULE_NAME)
	if existing and existing:IsA("ModuleScript") then
		self._module = existing
		return
	end

	local clone = (script.Default :: ModuleScript):Clone()
	clone.Name = MODULE_NAME
	clone.Parent = TestService
	self._module = clone
	Log.debug("Created TestService." .. MODULE_NAME .. " (edit it to configure SourceSync).")
end

--[[
	Re-evaluate the user's module. ModuleScript results are cached by `require`, so to pick up
	edits we clone the module (a fresh instance is not cached), require the clone, then destroy it.
]]
function Settings:_evaluate()
	local clone = self._module:Clone()
	clone.Parent = script -- a valid parent so require() resolves
	local ok, result = pcall(require, clone)
	clone:Destroy()

	if not ok then
		Log.warn("Settings module has an error; keeping previous values: " .. tostring(result))
		return nil
	end
	if type(result) ~= "table" then
		Log.warn("Settings module did not return a table; keeping previous values.")
		return nil
	end
	return result
end

function Settings:_merge(userTable)
	local merged = {}
	for key, value in Default do
		merged[key] = value
	end
	for key, value in userTable do
		local defaultValue = Default[key]
		if defaultValue == nil then
			merged[key] = value -- extra key not in Default: accept as-is
		elseif typeof(value) == typeof(defaultValue) then
			merged[key] = value
		else
			Log.warn(
				string.format(
					"Setting '%s' has the wrong type (expected %s, got %s); using default.",
					tostring(key),
					typeof(defaultValue),
					typeof(value)
				)
			)
		end
	end
	return merged
end

function Settings:_reload()
	local userTable = self:_evaluate()
	if not userTable then
		return
	end
	self._value = self:_merge(userTable)
	self._loaded = true
	Log.setLevel(self._value.logLevel)
	self:_fireChanged()
	Log.debug("Settings reloaded.")
end

function Settings:_deferredReload()
	self._reloadToken += 1
	local token = self._reloadToken
	task.delay(RELOAD_DEBOUNCE, function()
		if token == self._reloadToken then
			self:_reload()
		end
	end)
end

function Settings:load()
	self:_ensureModule()

	-- Keep it parented to TestService if the user moves it (but allow deletion).
	self._module.AncestryChanged:Connect(function()
		if self._module.Parent ~= nil and self._module.Parent ~= TestService then
			self._module.Parent = TestService
		end
	end)

	if self._sourceConn then
		self._sourceConn:Disconnect()
	end
	self._sourceConn = self._module:GetPropertyChangedSignal("Source"):Connect(function()
		self:_deferredReload()
	end)

	self:_reload()
end

return Settings
