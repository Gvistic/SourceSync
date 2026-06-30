# SourceSync

Live-DataModel `sourcemap.json` for [luau-lsp](https://github.com/JohnnyMorganz/luau-lsp) on
**non-Rojo** projects that use **Roblox's built-in Studio Script Sync**.

luau-lsp resolves `require()` and DataModel types from a `sourcemap.json`. Rojo generates that
file from disk — but Script Sync only mirrors the scripts you edit, so the full tree (Wally
`Packages`, `Knit`, all of Workspace, …) lives only in the live Studio DataModel, where no
file-based generator can see it. The official luau-lsp Companion plugin can't fill it either: it
gets file paths from the VS Code extension, which knows nothing about Script Sync, so every node
comes back file-less — and luau-lsp prunes file-less nodes when it writes a sourcemap, dropping
your Workspace parts.

SourceSync fixes this with two pieces (a Studio plugin can't write files, so a receiver must):

```
Studio plugin  ──HTTP──▶  VS Code extension (receiver)  ──writes──▶  sourcemap.json  ──▶  luau-lsp
 walk DataModel            localhost:3669                 workspace root      (file watch)
 derive+confirm paths      GET /root, POST /sourcemap
 via InstanceFileSyncService
```

The plugin walks the included roots, derives each script's on-disk path from the Script-Sync suffix
convention and **confirms** it with `InstanceFileSyncService:GetSyncedInstance(path) == instance`
(so paths are exact; unsynced instances become structural nodes), and POSTs the standard Rojo-schema
sourcemap to the extension, which writes `sourcemap.json`. Because *we* write the file, file-less
Workspace nodes survive — so `game.Workspace.Part1` resolves.

## Layout

- `plugin/` — the Studio plugin (Luau), built to `SourceSync.rbxmx` with Rojo.
- `extension/` — the VS Code extension that hosts the receiver and writes the file.
- `build.ps1` — builds the plugin and installs it into your local Plugins folder.

## Install

### 1. Plugin

```powershell
./build.ps1   # rojo build + copy SourceSync.rbxmx into %LOCALAPPDATA%\Roblox\Plugins
```

Then reload Roblox Studio. A **SourceSync** toolbar appears with **SourceSync** (connect toggle),
**Settings**, and **Regenerate** buttons.

### 2. Extension

Quickest (dev): open `extension/` in VS Code and press **F5** — an Extension Development Host opens
with the receiver running.

Permanent install:

```powershell
cd extension
npm install
npm run build
npx @vscode/vsce package          # produces sourcesync-0.1.0.vsix
code --install-extension sourcesync-0.1.0.vsix
```

## Usage

1. Open your synced project folder in VS Code (the folder Script Sync writes to). The extension
   auto-starts the receiver on port **3669**; the status bar shows `SourceSync: listening`.
2. Run **SourceSync: Configure luau-lsp for SourceSync** once (sets `sourcemap.autogenerate=false`,
   `sourcemap.enabled=true`, `useVSCodeWatcher=true`). On this machine these are already set globally.
3. In Studio, make sure Script Sync is connected, then click the **SourceSync** toolbar button to
   connect. It builds the sourcemap, POSTs it, and watches for changes. The status bar shows the node
   count; `sourcemap.json` appears in your workspace root and luau-lsp hot-reloads it.
4. Edit settings via the **Settings** button (opens `TestService.SourceSync_Settings`) — changes
   apply live. Use **Regenerate** to force a rebuild.

## Settings (`TestService.SourceSync_Settings`)

| Key | Default | Meaning |
|---|---|---|
| `host` / `port` | `http://localhost` / `3669` | Start of the receiver port range. The plugin probes `port`..`port+19` and auto-connects to the receiver serving this project. Keep equal to the extension's `sourcesync.port`. |
| `startAutomatically` | `false` | Connect when Studio opens. |
| `include` | services + Workspace | Instances to map. Any instance works — scope a huge Workspace with e.g. `game.Workspace.Map`. |
| `includeNonScripts` | `true` | Keep non-script instances (so `game.Workspace.Part1` resolves). |
| `nonScriptDepth` | `nil` | Max depth of non-script instances per root (scripts always full-depth). Set `1`–`2` on big-Workspace places to avoid mapping all geometry. |
| `logLevel` | `INFO` | `DEBUG`/`INFO`/`WARN`/`ERROR`. |
| `debounce` | `0.75` | Seconds to coalesce changes before rebuilding. |
| `maxNodes` | `75000` | Refuse to build beyond this; scope `include` or set `nonScriptDepth`. |
| `projectRoot` | `nil` | Auto-discovered from the receiver's `/root`; set to override. |

## Notes

- **Wally `Packages`** aren't on disk under Script Sync, so they're file-less nodes: the require path
  resolves but types stay `any`. Fold in `wally install` source to fully type them.
- **Big Workspaces**: full-depth Workspace can be hundreds of thousands of nodes. Use `nonScriptDepth`
  (e.g. `1`) or scope `include` to specific subtrees.
- **Multiple Studios / projects**: ports are automatic. Each VS Code window grabs the first free
  port in **3669–3688**; the plugin probes that range and auto-connects to the receiver whose root
  resolves this place's synced scripts (via `InstanceFileSyncService`). You never set a port. Run
  **SourceSync: List Receivers** (or the status-bar menu) to see which port serves which project.
  If a place has no synced scripts yet and several receivers are up, set `projectRoot` in
  `SourceSync_Settings` to disambiguate. (3669 stays clear of luau-lsp's `studioPlugin.port` 3667.)
