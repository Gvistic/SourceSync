--- SourceSync configuration
--- This module is cloned into TestService as `SourceSync_Settings` the first time the
--- plugin runs. Edit it there (TestService > SourceSync_Settings) — changes apply live,
--- a second or so after you stop typing. Use the "Edit Settings" toolbar button to open it.

return {
	--- The host of the SourceSync VS Code receiver.
	host = "http://localhost",

	--- Starting port of the SourceSync receiver range. The plugin probes `port`..`port+19` and
	--- auto-connects to the receiver matching this place (so multiple Studios "just work" — each
	--- VS Code window auto-grabs its own free port in that range). Keep this equal to the
	--- extension's `sourcesync.port` (default 3669; distinct from luau-lsp's studioPlugin 3667).
	port = 3669,

	--- Connect automatically when Studio opens.
	startAutomatically = false,

	--- Log verbosity: "DEBUG" | "INFO" | "WARN" | "ERROR".
	logLevel = "INFO",

	--- Instances whose subtrees are mapped into the sourcemap. Any Instance works (not just
	--- services) — to keep a huge Workspace manageable you can list a specific subtree such as
	--- `game.Workspace.Map` instead of the whole service.
	include = {
		game:GetService("Workspace"), -- kept so game.Workspace.Part1 etc. resolve
		game:GetService("ReplicatedStorage"),
		game:GetService("ReplicatedFirst"),
		game:GetService("ServerScriptService"),
		game:GetService("ServerStorage"),
		game:GetService("StarterGui"),
		game:GetService("StarterPack"),
		game:GetService("StarterPlayer"),
	},

	--- true  = full instance tree: every named instance becomes a node (Workspace parts, GUIs,
	---         models all autocomplete). Mirrors luau-lsp's own `includeNonScripts`.
	--- false = lean: scripts + their ancestor folders only (smallest map; parts won't resolve).
	includeNonScripts = true,

	--- Max depth of NON-script instances below each included root (root = 0, its children = 1).
	--- Scripts and any branch containing a script are ALWAYS included at full depth, so requires
	--- never break — this only trims deep geometry. nil = unlimited (full tree).
	--- Tip: on a place with a large Workspace, set this to 1 or 2 so game.Workspace.Part1 still
	--- resolves without mapping hundreds of thousands of mesh/part nodes.
	nonScriptDepth = nil,

	--- Absolute disk path of the synced project. Leave nil to auto-discover it from the
	--- receiver's /root handshake (recommended). Set a string to override.
	projectRoot = nil,

	--- Seconds to wait after the last change before rebuilding + resending.
	debounce = 0.75,

	--- Safety cap: if the included tree would exceed this many nodes, SourceSync refuses to
	--- build and asks you to scope `include` or raise this. Prevents shipping a giant sourcemap.
	maxNodes = 75000,

	--- Optional override for the root node's display name. nil = derive from the project folder
	--- name (falls back to the place name). Cosmetic only; does not affect resolution.
	projectName = nil,
}
