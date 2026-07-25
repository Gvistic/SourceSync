--!nonstrict
--[[
	Watches the included roots and fires a debounced onChanged when the sourcemap could have
	changed. Structural changes (add/remove) are watched on each root cheaply. Name/RunContext/
	reparent changes are watched per-script only (bounded to script count, not the whole tree),
	which fixes the rename-staleness issue without connecting to tens of thousands of parts.
	Renaming/moving a *non-script* instance won't auto-update — use the Regenerate button for that.
]]

local RunService = game:GetService("RunService")

local Tracker = {}
Tracker.__index = Tracker

function Tracker.new(onChanged, debounce: number?)
	return setmetatable({
		onChanged = onChanged,
		debounce = debounce or 0.75,
		_rootConns = {},
		_scriptConns = {},
		_watching = false,
		_token = 0,
	}, Tracker)
end

function Tracker:_bump()
	--[[
		Stay idle outside Edit mode: during a playtest the DataModel is runtime state, not the
		structure we map, so rebuilding then would be noisy and wrong.
	]]
	if not self._watching or not RunService:IsEdit() then
		return
	end
	self._token += 1
	local token = self._token
	task.delay(self.debounce, function()
		if token == self._token and self._watching then
			self.onChanged()
		end
	end)
end

function Tracker:_watchScript(inst: Instance)
	if not inst:IsA("LuaSourceContainer") then
		return
	end
	if self._scriptConns[inst] then
		return
	end
	local conns = {}
	table.insert(conns, inst:GetPropertyChangedSignal("Name"):Connect(function()
		self:_bump()
	end))
	table.insert(conns, inst.AncestryChanged:Connect(function()
		self:_bump()
	end))
	if inst:IsA("Script") then
		table.insert(conns, inst:GetPropertyChangedSignal("RunContext"):Connect(function()
			self:_bump()
		end))
	end
	self._scriptConns[inst] = conns
end

function Tracker:_unwatchScript(inst: Instance)
	local conns = self._scriptConns[inst]
	if conns then
		for _, c in conns do
			c:Disconnect()
		end
		self._scriptConns[inst] = nil
	end
end

function Tracker:watch(roots: { Instance })
	self:unwatch()
	self._watching = true

	for _, root in roots do
		table.insert(self._rootConns, root.DescendantAdded:Connect(function(descendant)
			self:_watchScript(descendant)
			self:_bump()
		end))
		table.insert(self._rootConns, root.DescendantRemoving:Connect(function(descendant)
			self:_unwatchScript(descendant)
			self:_bump()
		end))
		for _, descendant in root:GetDescendants() do
			self:_watchScript(descendant)
		end
	end
end

function Tracker:unwatch()
	self._watching = false
	for _, c in self._rootConns do
		c:Disconnect()
	end
	self._rootConns = {}
	for inst in self._scriptConns do
		self:_unwatchScript(inst)
	end
	self._scriptConns = {}
end

return Tracker
