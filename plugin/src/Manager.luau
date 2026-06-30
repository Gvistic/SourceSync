--!nonstrict
-- Orchestrates connect/disconnect, the receiver handshake, building, posting, and live updates.

local Builder = require(script.Parent.Builder)
local Tracker = require(script.Parent.Tracker)
local Net = require(script.Parent.Net)
local Log = require(script.Parent.Log)

local RunService = game:GetService("RunService")

local Manager = {}
Manager.__index = Manager

-- Number of ports probed starting at the configured `port` (must match the extension's range).
local RANGE = 20

local function basename(path: string): string?
	local name = string.match(path, "([^/\\]+)[/\\]?$")
	return name
end

local function normalizePath(path: string): string
	local s = string.gsub(path, "\\", "/")
	s = string.gsub(s, "/+$", "")
	return string.lower(s)
end

function Manager.new(settings)
	local self = setmetatable({
		settings = settings,
		net = nil,
		root = nil, -- absolute disk path from handshake (or config override)
		connected = false,
		_onConn = {},
	}, Manager)

	self.tracker = Tracker.new(function()
		self:_rebuild()
	end, 0.75)

	-- If settings change while connected, re-apply (debounce + re-resolve roots).
	settings:onChanged(function(value)
		if self.connected then
			self.tracker.debounce = value.debounce or 0.75
			self:_rebuild()
			self.tracker:watch(self:_resolveRoots())
		end
	end)

	return self
end

function Manager:onConnectionChanged(callback)
	table.insert(self._onConn, callback)
end

function Manager:_fireConn()
	for _, cb in self._onConn do
		task.spawn(cb, self.connected)
	end
end

function Manager:isConnected(): boolean
	return self.connected
end

function Manager:_resolveRoots(): { Instance }
	local cfg = self.settings:get()
	local roots = {}
	if cfg and type(cfg.include) == "table" then
		for _, inst in cfg.include do
			if typeof(inst) == "Instance" then
				table.insert(roots, inst)
			end
		end
	end
	return roots
end

-- Build the sourcemap and POST it. Returns true on success.
function Manager:_rebuild(): boolean
	local cfg = self.settings:get()
	if not cfg or not self.net then
		return false
	end
	if not RunService:IsEdit() then
		return false -- only build from the edit-time DataModel, never during a playtest
	end

	local projectName = cfg.projectName
		or (self.root and basename(self.root))
		or game.Name

	local json, stats = Builder.build({
		include = self:_resolveRoots(),
		includeNonScripts = cfg.includeNonScripts,
		nonScriptDepth = cfg.nonScriptDepth,
		projectName = projectName,
		root = self.root,
		maxNodes = cfg.maxNodes or 75000,
		ifs = game:GetService("InstanceFileSyncService"),
	})

	if not json then
		if stats.overflow then
			Log.warn(
				string.format(
					"Included tree is too large (~%d nodes > maxNodes %d). Scope `include` (e.g. game.Workspace.Map) or raise maxNodes, then Regenerate.",
					stats.estimate,
					cfg.maxNodes or 75000
				)
			)
		end
		return false
	end

	local ok, err = self.net:postSourcemap(json)
	if not ok then
		Log.warn("Failed to send sourcemap to the receiver: " .. tostring(err))
		return false
	end

	Log.info(
		string.format(
			"Sourcemap sent: %d nodes, %d file mappings, %d bytes.",
			stats.nodeCount,
			stats.mapped,
			stats.bytes
		)
	)
	return true
end

-- Probe host:port .. host:port+RANGE-1 for live receivers. Returns { {port, root, net}, ... }.
function Manager:_discoverReceivers(cfg): { { port: number, root: string, net: any } }
	local found = {}
	for p = cfg.port, cfg.port + RANGE - 1 do
		local net = Net.new(cfg.host, p)
		local root = net:getRoot()
		if root then
			table.insert(found, { port = p, root = root, net = net })
		end
	end
	return found
end

-- Sample up to `limit` scripts, taken fairly from EVERY included root (Workspace last), so we
-- don't fill the sample from one unsynced service (e.g. ReplicatedStorage) and miss the synced
-- ones — that would make even the correct receiver root look like a non-match.
function Manager:_collectScripts(limit: number): { Instance }
	local roots = self:_resolveRoots()
	local ordered = {}
	for _, r in roots do
		if r.ClassName ~= "Workspace" then
			table.insert(ordered, r)
		end
	end
	for _, r in roots do
		if r.ClassName == "Workspace" then
			table.insert(ordered, r)
		end
	end

	local perRoot = math.max(6, math.ceil(limit / math.max(1, #ordered)))
	local out = {}
	for _, root in ordered do
		if #out >= limit then
			break
		end
		local taken = 0
		local stack = { root :: Instance }
		while #stack > 0 and taken < perRoot and #out < limit do
			local cur = table.remove(stack) :: Instance
			for _, child in cur:GetChildren() do
				if child:IsA("LuaSourceContainer") then
					table.insert(out, child)
					taken += 1
					if taken >= perRoot or #out >= limit then
						break
					end
				end
				table.insert(stack, child)
			end
		end
	end
	return out
end

-- Pick the receiver this place should talk to: explicit projectRoot, else the one whose root
-- resolves this place's synced scripts, else the only one, else ambiguous (logged).
function Manager:_chooseReceiver(cfg, found)
	if cfg.projectRoot and cfg.projectRoot ~= "" then
		for _, r in found do
			if normalizePath(r.root) == normalizePath(cfg.projectRoot) then
				return r
			end
		end
		Log.warn("projectRoot is set but no receiver serves it: " .. cfg.projectRoot)
	end

	if #found > 1 then
		local scripts = self:_collectScripts(64)
		if #scripts > 0 then
			local ifs = game:GetService("InstanceFileSyncService")
			for _, r in found do
				if Builder.rootMatchesScripts(r.root, scripts, ifs) then
					return r
				end
			end
		end
	end

	if #found == 1 then
		return found[1]
	end

	local summaries = {}
	for _, r in found do
		table.insert(summaries, string.format("%d->%s", r.port, r.root))
	end
	Log.warn(
		"Multiple receivers found and none match this place's synced files. Set `projectRoot` in SourceSync_Settings to pick one. Receivers: "
			.. table.concat(summaries, ", ")
	)
	return nil
end

function Manager:connect()
	if self.connected then
		return
	end
	local cfg = self.settings:get()
	if not cfg then
		Log.warn("Settings not loaded yet; cannot connect.")
		return
	end
	if not RunService:IsEdit() then
		Log.warn("SourceSync only runs in Edit mode — stop the playtest, then connect.")
		return
	end

	local found = self:_discoverReceivers(cfg)
	if #found == 0 then
		Log.warn(
			string.format(
				"No SourceSync receiver found on %s:%d-%d. Start it in VS Code (SourceSync: Start Receiver) and try again.",
				cfg.host,
				cfg.port,
				cfg.port + RANGE - 1
			)
		)
		return
	end

	local chosen = self:_chooseReceiver(cfg, found)
	if not chosen then
		return -- _chooseReceiver logged why
	end

	self.net = chosen.net
	self.root = (cfg.projectRoot ~= nil and cfg.projectRoot ~= "" and cfg.projectRoot) or chosen.root
	Log.info(string.format("Connected to receiver on port %d (root: %s).", chosen.port, self.root))

	self.tracker.debounce = cfg.debounce or 0.75
	if not self:_rebuild() then
		self.net = nil
		return -- error already logged (overflow or post failure)
	end

	self.tracker:watch(self:_resolveRoots())
	self.connected = true
	self:_fireConn()
	Log.info("Watching for changes.")
end

function Manager:disconnect()
	if not self.connected then
		return
	end
	self.tracker:unwatch()
	if self.net then
		self.net:clear()
	end
	self.connected = false
	self:_fireConn()
	Log.info("Disconnected.")
end

function Manager:regenerate()
	if not self.connected then
		Log.warn("Not connected — press the SourceSync toolbar button to connect first.")
		return
	end
	self:_rebuild()
end

return Manager
