# SourceSync — Live DataModel → sourcemap.json generator (reference script)

This is the **actual Luau** that produced a working `sourcemap.json` for a Script-Sync project
(1,171 nodes, 254 file mappings). It's the core logic for the **plugin half** of SourceSync.

## What it does
- Walks the script-holding services in the live DataModel.
- Prunes to **LuaSourceContainers + their ancestor folders** (skips geometry — games hit 100k–250k instances).
- Derives each script's on-disk path from the Script Sync suffix convention, then **confirms** it against
  `InstanceFileSyncService:GetSyncedInstance(...) == instance` (so paths are exact; non-synced instances
  like `Packages.Knit` become nodes with **no** `filePaths`).
- Returns the `sourcemap.json` text via `HttpService:JSONEncode`.

## How to run it (and the catch)
Studio Luau **cannot write to disk**. So this script only *produces* the JSON — something external must
write it to `sourcemap.json`. Three ways:
1. **MCP / tooling** that captures the return value and writes the file (how the working copy was made).
2. **Uncomment the POST block** at the bottom to send it to a local receiver you run (the real tool design).
   You can even POST luau-lsp's own `EncodedInstance` shape to its `POST /full` on port 3667 and skip
   writing a file entirely (see NOTES → architecture).
3. Command bar / plugin button that copies the result to the clipboard (`plugin:SetClipboard` — manual).

> Requires `HttpService.HttpEnabled = true` if you use the POST path. Plugins can request without it;
> a plain script needs it enabled (Game Settings → Security, or set it in Studio).

```lua
--!strict
-- SourceSync: live DataModel -> Rojo/luau-lsp sourcemap.json
-- Run inside Studio (Edit). Returns the sourcemap JSON string.

local HttpService = game:GetService("HttpService")
local ifs = game:GetService("InstanceFileSyncService") -- Roblox Script Sync service

-------------------------------------------------------------------------------
-- CONFIG
-------------------------------------------------------------------------------
-- Absolute path of the synced project folder on disk (forward slashes are fine).
local ROOT = "H:/RobloxDevNVME/MonsterVerzeRepos/MonsterVerzeAdminPanel"

-- Services to include. Keep it lean — do NOT add Workspace/whole geometry on big places.
local SERVICE_NAMES = {
	"ReplicatedStorage",
	"ServerScriptService",
	"ServerStorage",
	"StarterPlayer",
	"StarterGui",
}

local PROJECT_NAME = "MonsterVerzeAdminPanel" -- becomes the root node "name"

-- Optional: POST the result to a local receiver instead of just returning it.
local POST_TO = nil -- e.g. "http://localhost:3667/sourcemap"

-------------------------------------------------------------------------------
-- Disk-root anchors: instance -> on-disk top folder name (Script Sync layout).
-- Note StarterPlayer.StarterPlayerScripts collapses to "StarterPlayerScripts".
-------------------------------------------------------------------------------
local SP = game:GetService("StarterPlayer")
local anchors: { [Instance]: string } = {
	[game:GetService("ReplicatedStorage")] = "ReplicatedStorage",
	[game:GetService("ServerScriptService")] = "ServerScriptService",
	[game:GetService("ServerStorage")] = "ServerStorage",
}
do
	local sps = SP:FindFirstChild("StarterPlayerScripts")
	if sps then anchors[sps] = "StarterPlayerScripts" end
	local scs = SP:FindFirstChild("StarterCharacterScripts")
	if scs then anchors[scs] = "StarterCharacterScripts" end
end

-- file suffix for a script instance, by class + RunContext
local function suffixFor(inst: Instance): string?
	if inst:IsA("ModuleScript") then return ".luau" end
	if inst:IsA("LocalScript") then return ".local.luau" end
	if inst:IsA("Script") then
		local rc = inst.RunContext
		if rc == Enum.RunContext.Server then return ".server.luau"
		elseif rc == Enum.RunContext.Client then return ".client.luau"
		elseif rc == Enum.RunContext.Plugin then return ".plugin.luau"
		else return ".legacy.luau" end
	end
	return nil
end

-- relative base path (anchorRoot/.../Name) or nil if not under a known anchor
local function relBase(inst: Instance): string?
	local parts = {}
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

local function confirm(candidate: string, inst: Instance): boolean
	local ok, got = pcall(function()
		return ifs:GetSyncedInstance(ROOT .. "/" .. candidate)
	end)
	return ok and got == inst
end

local mapped = 0
-- Resolve the on-disk file path for a script (exact, confirmed). nil if not synced.
local function filePathFor(inst: Instance): string?
	local suffix = suffixFor(inst)
	local base = suffix and relBase(inst)
	if not base then return nil end
	local hasKids = #inst:GetChildren() > 0
	-- a script WITH children serializes as `name/init<suffix>`; without, as `name<suffix>`
	local cands = hasKids
		and { base .. "/init" .. suffix, base .. suffix }
		or { base .. suffix, base .. "/init" .. suffix }
	for _, c in cands do
		if confirm(c, inst) then mapped += 1; return c end
	end
	return nil
end

-- post-order prune: emit a node only if it's a script or has a script descendant
local function build(inst: Instance)
	local kids = {}
	for _, c in inst:GetChildren() do
		local n = build(c)
		if n then table.insert(kids, n) end
	end
	if not inst:IsA("LuaSourceContainer") and #kids == 0 then
		return nil
	end
	local node: { [string]: any } = { name = inst.Name, className = inst.ClassName }
	if inst:IsA("LuaSourceContainer") then
		local fp = filePathFor(inst)
		if fp then node.filePaths = { fp } end
	end
	if #kids > 0 then node.children = kids end
	return node
end

-------------------------------------------------------------------------------
-- MAIN
-------------------------------------------------------------------------------
local rootChildren = {}
for _, sn in SERVICE_NAMES do
	local ok, svc = pcall(function() return game:GetService(sn) end)
	if ok and svc then
		local n = build(svc)
		if n then table.insert(rootChildren, n) end
	end
end

local root = { name = PROJECT_NAME, className = "DataModel", children = rootChildren }
local json = HttpService:JSONEncode(root)

print(("[SourceSync] %d files mapped, %d bytes"):format(mapped, #json))

-- Optional: ship it to a local receiver that writes sourcemap.json to disk.
if POST_TO then
	local ok, err = pcall(function()
		HttpService:PostAsync(POST_TO, json, Enum.HttpContentType.ApplicationJson)
	end)
	if not ok then warn("[SourceSync] POST failed: " .. tostring(err)) end
end

return json
```

## Turning this into the real tool (next steps)
1. **Wrap as a plugin** (`plugin/`): add a toolbar button + run this on demand, and on
   `DescendantAdded` / `DescendantRemoving` / `AncestryChanged` (debounced) for live updates.
2. **Build the receiver** (Node/Bun/Rust): tiny localhost server that takes the POST and writes
   `sourcemap.json` at the workspace root. OR reuse luau-lsp's `POST /full` by sending its
   `EncodedInstance` shape `{ Name, ClassName, FilePaths, Children }` (capitalized keys!) and skip the file.
3. **Caveats live in** `luau-live-sourcemap-NOTES.md` — read them (Packages-not-on-disk, port match,
   `autogenerate:false`, scripts-only walk, derive-and-confirm).
