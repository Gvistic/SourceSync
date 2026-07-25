--!strict
--[[
	SourceSync Builder: live DataModel -> Rojo/luau-lsp sourcemap (lowercase schema).

	Ported from the proven generator (see SourcemapGenerator.md). Two changes:
	  1) ROOT (disk path) is supplied by the caller (from the receiver handshake), not hardcoded.
	  2) build() honours `includeNonScripts`: when true, every instance under an included root
	     becomes a node (so game.Workspace.Part1 resolves); when false it prunes to scripts +
	     ancestor folders only (the original lean behaviour).

	File paths are derived from the Script Sync suffix convention and CONFIRMED against
	InstanceFileSyncService:GetSyncedInstance(absPath) == instance, so a path is only ever
	attached when it really maps to that instance on disk. Unsynced instances (Wally Packages,
	Workspace parts) become structural nodes with no filePaths.
]]

local HttpService = game:GetService("HttpService")

local Builder = {}

export type Node = {
	name: string,
	className: string,
	filePaths: { string }?,
	children: { Node }?,
}

export type Options = {
	include: { Instance },
	includeNonScripts: boolean,
	nonScriptDepth: number?, -- max depth of non-script instances below an included root; nil = unlimited
	projectName: string,
	root: string?, -- absolute disk path of the synced project; nil => structural only (no filePaths)
	maxNodes: number,
	ifs: Instance, -- InstanceFileSyncService
}

export type Stats = {
	overflow: boolean,
	nodeCount: number,
	mapped: number,
	bytes: number,
	estimate: number,
	truncated: boolean?, -- estimate is a lower bound (real tree exceeded the count ceiling), not exact
}

type Ctx = {
	ifs: any,
	root: string?,
	includeNonScripts: boolean,
	nonScriptDepth: number?,
	maxNodes: number,
	anchors: { [Instance]: string },
	mapped: number,
	nodeCount: number,
}

-- file suffix for a script instance, by class + RunContext
local function suffixFor(inst: Instance): string?
	if inst:IsA("ModuleScript") then
		return ".luau"
	elseif inst:IsA("LocalScript") then
		return ".local.luau"
	elseif inst:IsA("Script") then
		local rc = (inst :: Script).RunContext
		if rc == Enum.RunContext.Server then
			return ".server.luau"
		elseif rc == Enum.RunContext.Client then
			return ".client.luau"
		elseif rc == Enum.RunContext.Plugin then
			return ".plugin.luau"
		else
			return ".legacy.luau"
		end
	end
	return nil
end

--[[
	Build the instance -> on-disk-top-folder anchor map (Script Sync layout). Generous on
	purpose: confirm() rejects wrong guesses, so extra anchors never produce wrong paths.
]]
local function buildAnchors(): { [Instance]: string }
	local anchors: { [Instance]: string } = {}
	local directServices = {
		"Workspace",
		"ReplicatedStorage",
		"ReplicatedFirst",
		"ServerScriptService",
		"ServerStorage",
		"StarterGui",
		"StarterPack",
		"SoundService",
		"Chat",
		"Lighting",
		"Players",
		"TestService",
		"LocalizationService",
	}
	for _, name in directServices do
		local ok, svc = pcall(function()
			return game:GetService(name :: any)
		end)
		if ok and svc then
			anchors[svc] = name
		end
	end
	-- StarterPlayer children collapse to their own top-level folders on disk.
	local ok, sp = pcall(function()
		return game:GetService("StarterPlayer")
	end)
	if ok and sp then
		local sps = sp:FindFirstChild("StarterPlayerScripts")
		if sps then
			anchors[sps] = "StarterPlayerScripts"
		end
		local scs = sp:FindFirstChild("StarterCharacterScripts")
		if scs then
			anchors[scs] = "StarterCharacterScripts"
		end
	end
	return anchors
end

-- relative base path (anchorRoot/.../Name) or nil if not under a known anchor
local function relBase(inst: Instance, anchors: { [Instance]: string }): string?
	local parts: { string } = {}
	local node: Instance? = inst
	while node do
		local anchor = anchors[node]
		if anchor then
			table.insert(parts, 1, anchor)
			return table.concat(parts, "/")
		end
		table.insert(parts, 1, node.Name)
		node = node.Parent
	end
	return nil
end

local function confirm(ctx: Ctx, candidate: string, inst: Instance): boolean
	if not ctx.root then
		return false
	end
	local ok, got = pcall(function()
		return ctx.ifs:GetSyncedInstance(ctx.root .. "/" .. candidate)
	end)
	return ok and got == inst
end

-- Resolve the confirmed on-disk path for a script, or nil if not synced.
local function filePathFor(ctx: Ctx, inst: Instance): string?
	local suffix = suffixFor(inst)
	if not suffix then
		return nil
	end
	local base = relBase(inst, ctx.anchors)
	if not base then
		return nil
	end
	local hasKids = #inst:GetChildren() > 0
	-- a script WITH children serializes as `name/init<suffix>`; without, as `name<suffix>`
	local candidates = if hasKids
		then { base .. "/init" .. suffix, base .. suffix }
		else { base .. suffix, base .. "/init" .. suffix }
	for _, candidate in candidates do
		if confirm(ctx, candidate, inst) then
			ctx.mapped += 1
			return candidate
		end
	end
	return nil
end

--[[
	post-order build. `depth` = edges from the included root (root itself is 0).
	Scripts and any branch containing a script are always kept (so requires never break).
	A non-script branch with no scripts is kept only when includeNonScripts is on AND it's
	within nonScriptDepth — this is what keeps game.Workspace.Part1 while pruning deep geometry.
]]
local function build(ctx: Ctx, inst: Instance, depth: number): Node?
	local kids: { Node } = {}
	for _, child in inst:GetChildren() do
		local node = build(ctx, child, depth + 1)
		if node then
			table.insert(kids, node)
		end
	end

	local isScript = inst:IsA("LuaSourceContainer")
	local keep
	if isScript or #kids > 0 then
		keep = true
	elseif ctx.includeNonScripts and (ctx.nonScriptDepth == nil or depth <= ctx.nonScriptDepth) then
		keep = true
	else
		keep = false
	end
	if not keep then
		return nil
	end

	ctx.nodeCount += 1
	local node: Node = { name = inst.Name, className = inst.ClassName }
	if isScript then
		local fp = filePathFor(ctx, inst)
		if fp then
			node.filePaths = { fp }
		end
	end
	if #kids > 0 then
		node.children = kids
	end
	return node
end

-- Count descendants with an early-exit cap (avoids allocating a huge array on big places).
local function countDescendants(inst: Instance, cap: number): number
	local n = 0
	local stack: { Instance } = { inst }
	while #stack > 0 do
		local cur = table.remove(stack) :: Instance
		for _, child in cur:GetChildren() do
			n += 1
			if n > cap then
				return n
			end
			table.insert(stack, child)
		end
	end
	return n
end

-- Drop include entries that are descendants of another include entry (avoid double-adding).
local function normalizeInclude(include: { Instance }): { Instance }
	local valid: { Instance } = {}
	for _, inst in include do
		if typeof(inst) == "Instance" and inst ~= game and inst:IsDescendantOf(game) then
			table.insert(valid, inst)
		end
	end
	local result: { Instance } = {}
	for _, a in valid do
		local covered = false
		for _, b in valid do
			if a ~= b and a:IsDescendantOf(b) then
				covered = true
				break
			end
		end
		if not covered then
			table.insert(result, a)
		end
	end
	return result
end

-- Returns (json: string?, stats: Stats). json is nil only when the tree exceeds maxNodes.
function Builder.build(options: Options): (string?, Stats)
	local include = normalizeInclude(options.include)
	local ctx: Ctx = {
		ifs = options.ifs,
		root = options.root,
		includeNonScripts = options.includeNonScripts,
		nonScriptDepth = options.nonScriptDepth,
		maxNodes = options.maxNodes,
		anchors = buildAnchors(),
		mapped = 0,
		nodeCount = 0,
	}

	--[[
		Cheap pre-check so we never build/ship a multi-MB map silently. Only meaningful when we'd
		emit every instance (unlimited full-tree mode); a depth limit keeps the output small.

		Count the true tree size (bounded by a generous ceiling well above maxNodes) rather than
		stopping at the cap. If we stopped at maxNodes the reported count would always be ~maxNodes
		and march upward in lockstep every time the user raised the cap — sending them chasing
		maxNodes instead of trimming their tree. `truncated` says whether we hit the ceiling (so the
		number is a lower bound) or counted the whole tree (exact).
	]]
	if options.includeNonScripts and options.nonScriptDepth == nil then
		local ceiling = math.max(ctx.maxNodes * 4, 200000)
		local estimate = 0
		local truncated = false
		for _, inc in include do
			local remaining = ceiling - estimate
			local sub = countDescendants(inc, remaining)
			estimate += sub + 1
			if sub > remaining then -- countDescendants hit its cap: real subtree is larger than counted
				truncated = true
				break
			end
		end
		if estimate > ctx.maxNodes then
			return nil, {
				overflow = true,
				nodeCount = 0,
				mapped = 0,
				bytes = 0,
				estimate = estimate,
				truncated = truncated,
			}
		end
	end

	local rootNode: Node = { name = options.projectName, className = "DataModel", children = {} }
	local nodeByInstance: { [Instance]: Node } = {}

	-- Reuse-or-create a container node for an ancestor instance (between game and an include entry).
	local function ensureAncestor(inst: Instance): Node
		local existing = nodeByInstance[inst]
		if existing then
			return existing
		end
		local node: Node = { name = inst.Name, className = inst.ClassName }
		nodeByInstance[inst] = node
		local parent = inst.Parent
		local parentNode = if parent == nil or parent == game then rootNode else ensureAncestor(parent)
		parentNode.children = parentNode.children or {}
		table.insert(parentNode.children :: { Node }, node)
		return node
	end

	for _, inc in include do
		local subtree = build(ctx, inc, 0)
		if subtree then
			nodeByInstance[inc] = subtree
			local parent = inc.Parent
			local parentNode = if parent == nil or parent == game then rootNode else ensureAncestor(parent)
			parentNode.children = parentNode.children or {}
			table.insert(parentNode.children :: { Node }, subtree)
		end
	end

	-- Post-check guard for the depth-limited path (no cheap pre-estimate there).
	if ctx.nodeCount > ctx.maxNodes then
		return nil, { overflow = true, nodeCount = ctx.nodeCount, mapped = ctx.mapped, bytes = 0, estimate = ctx.nodeCount }
	end

	local json = HttpService:JSONEncode(rootNode)
	return json, {
		overflow = false,
		nodeCount = ctx.nodeCount,
		mapped = ctx.mapped,
		bytes = #json,
		estimate = ctx.nodeCount,
	}
end

--[[
	Returns true if `root` (absolute disk path) is the Script-Sync root for at least one of the
	given scripts. Used to auto-pick the right receiver among several. Stops at the first match.
]]
function Builder.rootMatchesScripts(root: string, scripts: { Instance }, ifs: any): boolean
	local anchors = buildAnchors()
	for _, inst in scripts do
		local suffix = suffixFor(inst)
		if suffix then
			local base = relBase(inst, anchors)
			if base then
				local hasKids = #inst:GetChildren() > 0
				local candidates = if hasKids
					then { base .. "/init" .. suffix, base .. suffix }
					else { base .. suffix, base .. "/init" .. suffix }
				for _, candidate in candidates do
					local ok, got = pcall(function()
						return ifs:GetSyncedInstance(root .. "/" .. candidate)
					end)
					if ok and got == inst then
						return true
					end
				end
			end
		end
	end
	return false
end

return Builder
