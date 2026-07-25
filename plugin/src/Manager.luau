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

--[[
	True if two disk paths point at the same place. Tolerant of separator style ("\" vs "/") and,
	as a fallback, of MISSING separators: a projectRoot typed with single backslashes loses them to
	Luau string escapes ("h:\Foo\Bar" becomes "h:FooBar"), so we also compare with all separators
	stripped. The extra parens keep only gsub's first return (the string, not the count).
]]
local function pathsEqual(a: string, b: string): boolean
	if normalizePath(a) == normalizePath(b) then
		return true
	end
	local stripA = string.lower((string.gsub(a, "[/\\]", "")))
	local stripB = string.lower((string.gsub(b, "[/\\]", "")))
	return stripA == stripB
end

-- plugin:SetSetting key under which we remember this place's chosen receiver root.
local REMEMBER_PREFIX = "receiverRoot_"

function Manager.new(settings, plugin)
	local self = setmetatable({
		settings = settings,
		plugin = plugin, -- used to remember the picked receiver per place; may be nil in tests
		net = nil,
		root = nil, -- absolute disk path of the chosen receiver (from its /root handshake)
		connected = false,
		_onConn = {},
		_onNeedsChoice = {}, -- fired with the candidate list when we can't auto-pick a receiver
		_pendingFound = nil, -- receivers awaiting a user pick (kept so chooseReceiver can match)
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

-- Register a handler for when several receivers are live and none can be auto-matched. It is
-- called with a list of `{ port = number, root = string }` candidates; call `chooseReceiver(root)`
-- with the one the user picks.
function Manager:onNeedsChoice(callback)
	table.insert(self._onNeedsChoice, callback)
end

function Manager:_rememberKey(): string
	return REMEMBER_PREFIX .. tostring(game.PlaceId)
end

-- The receiver root the user last picked for this place, if any.
function Manager:_remembered(): string?
	if not self.plugin then
		return nil
	end
	local ok, value = pcall(function()
		return self.plugin:GetSetting(self:_rememberKey())
	end)
	if ok and type(value) == "string" and value ~= "" then
		return value
	end
	return nil
end

function Manager:_remember(root: string)
	if not self.plugin then
		return
	end
	pcall(function()
		self.plugin:SetSetting(self:_rememberKey(), root)
	end)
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

	local projectName = cfg.projectName or (self.root and basename(self.root)) or game.Name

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
			local count = string.format(if stats.truncated then "over %d" else "~%d", stats.estimate)
			Log.warn(
				string.format(
					"Included tree is too large (%s nodes > maxNodes %d). Lower `nonScriptDepth` (e.g. 1 or 2) to trim deep geometry, scope `include` (e.g. game.Workspace.Map), or raise maxNodes, then Regenerate.",
					count,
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

	-- Routine per-change confirmation: demote to debug when the user has muted change logging.
	local sink = if cfg.logChanges == false then Log.debug else Log.info
	sink(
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

--[[
	Sample up to `limit` scripts, taken fairly from EVERY included root (Workspace last), so we
	don't fill the sample from one unsynced service (e.g. ReplicatedStorage) and miss the synced
	ones — that would make even the correct receiver root look like a non-match.
]]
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

--[[
	Pick the receiver this place should talk to, in priority order:
	  1. explicit projectRoot from settings (matched tolerantly, see pathsEqual),
	  2. the receiver the user previously picked for this place (remembered across sessions),
	  3. the one whose root resolves this place's synced scripts,
	  4. the only one, if there's just one.
	Returns nil when several are live and none of the above decide it — the caller then asks the
	user (via the picker) rather than guessing.
]]
function Manager:_chooseReceiver(cfg, found)
	if cfg.projectRoot and cfg.projectRoot ~= "" then
		for _, r in found do
			if pathsEqual(r.root, cfg.projectRoot) then
				return r
			end
		end
		Log.warn("projectRoot is set but no live receiver serves it: " .. cfg.projectRoot)
	end

	local remembered = self:_remembered()
	if remembered then
		for _, r in found do
			if pathsEqual(r.root, remembered) then
				return r
			end
		end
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

	return nil
end

-- Strip the internal `net` field so the choice list handed to the UI is plain data.
function Manager:_candidates(found)
	local out = {}
	for _, r in found do
		table.insert(out, { port = r.port, root = r.root })
	end
	return out
end

-- Last-resort log when several receivers are live, none auto-matched, and no picker is wired up.
function Manager:_warnAmbiguous(found)
	local summaries = {}
	for _, r in found do
		table.insert(summaries, string.format("%d->%s", r.port, r.root))
	end
	Log.warn(
		"Multiple receivers found and none match this place's synced files. Set `projectRoot` in SourceSync_Settings to pick one. Receivers: "
			.. table.concat(summaries, ", ")
	)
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
	if chosen then
		self:_connectTo(chosen, cfg)
		return
	end

	-- Couldn't auto-pick. Ask the user via the picker if one is wired up; otherwise just log.
	if #self._onNeedsChoice > 0 then
		self._pendingFound = found
		local candidates = self:_candidates(found)
		for _, cb in self._onNeedsChoice do
			task.spawn(cb, candidates)
		end
		Log.info("Multiple receivers are live — pick which project to sync in the SourceSync window.")
	else
		self:_warnAmbiguous(found)
	end
end

-- The user picked a receiver in the picker: remember it for this place and connect to it.
function Manager:chooseReceiver(root: string)
	local found = self._pendingFound
	if not found then
		return
	end
	for _, r in found do
		if pathsEqual(r.root, root) then
			self._pendingFound = nil
			self:_remember(r.root)
			self:_connectTo(r, self.settings:get())
			return
		end
	end
	Log.warn("That receiver is no longer available. Press SourceSync again to rescan.")
end

-- Wire up the tracker and go live against an already-chosen receiver.
function Manager:_connectTo(chosen, cfg)
	self.net = chosen.net
	-- Always the receiver's real disk root from the /root handshake — it's the ground truth for
	-- InstanceFileSyncService:GetSyncedInstance. (projectRoot only *selects* a receiver; using it
	-- as the disk path would silently resolve zero files if it didn't match exactly.)
	self.root = chosen.root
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
