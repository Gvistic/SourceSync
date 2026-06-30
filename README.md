# SourceSync

Live-DataModel `sourcemap.json` for [luau-lsp](https://github.com/JohnnyMorganz/luau-lsp) on **non-Rojo** projects that use **Roblox's built-in Studio Script Sync**.

Script Sync only mirrors the scripts you edit to disk, so the full tree (Wally `Packages`, all of Workspace, and so on) lives only in the live Studio DataModel, where no file-based generator can see it. SourceSync builds the sourcemap straight from that live DataModel, so luau-lsp sees the whole tree, including instances like `game.Workspace.Part1`.

Because a Studio plugin can't write files, it comes in two pieces:

```
Studio plugin  ->HTTP->  VS Code extension (receiver)  ->writes->  sourcemap.json  ->  luau-lsp
 walk DataModel          localhost:3669                 workspace root    (file watch)
 derive + confirm paths  GET /root, POST /sourcemap
 via InstanceFileSyncService
```

The plugin walks the included roots, derives each script's on-disk path from the Script-Sync naming convention and confirms it with `InstanceFileSyncService:GetSyncedInstance(path) == instance` (unsynced instances become structural nodes), then POSTs the standard Rojo-schema sourcemap to the extension, which writes `sourcemap.json`. Writing the file ourselves keeps the file-less Workspace nodes that luau-lsp would otherwise prune.

## Layout

- `plugin/`: the Studio plugin (Luau), built to `SourceSync.rbxmx` with Rojo.
- `extension/`: the VS Code extension that hosts the receiver and writes the file.
- `build.ps1`: builds the plugin and installs it into your local Plugins folder.

## Install

### 1. Plugin

```powershell
./build.ps1   # rojo build + copy SourceSync.rbxmx into %LOCALAPPDATA%\Roblox\Plugins
```

Then reload Roblox Studio. A **SourceSync** toolbar appears with **SourceSync** (connect toggle), **Settings**, and **Regenerate** buttons.

### 2. Extension

Quickest (dev): open `extension/` in VS Code and press **F5** for an Extension Development Host with the receiver running.

Permanent install:

```powershell
cd extension
npm install
npm run build
npx @vscode/vsce package          # produces sourcesync-0.2.0.vsix
code --install-extension sourcesync-0.2.0.vsix
```

## Usage

1. Open your synced project folder in VS Code (the folder Script Sync writes to). The extension auto-starts the receiver; the status bar shows `SourceSync: listening`.
2. Run **SourceSync: Configure luau-lsp for SourceSync** once (sets `sourcemap.autogenerate=false`, `sourcemap.enabled=true`, `useVSCodeWatcher=true`).
3. In Studio, make sure Script Sync is connected, then click the **SourceSync** toolbar button. It builds the sourcemap, POSTs it, and watches for changes; `sourcemap.json` appears in your workspace root and luau-lsp hot-reloads it.
4. Edit settings with the **Settings** button (opens `TestService.SourceSync_Settings`); changes apply live. Use **Regenerate** to force a rebuild.

## Settings (`TestService.SourceSync_Settings`)

| Key | Default | Meaning |
|---|---|---|
| `host` / `port` | `http://localhost` / `3669` | Start of the receiver port range. The plugin probes `port`..`port+19` and auto-connects to the receiver serving this project. Keep equal to the extension's `sourcesync.port`. |
| `startAutomatically` | `false` | Connect when Studio opens. |
| `include` | services + Workspace | Instances to map. Any instance works, so you can scope a huge Workspace with e.g. `game.Workspace.Map`. |
| `includeNonScripts` | `true` | Keep non-script instances so `game.Workspace.Part1` shows up. |
| `nonScriptDepth` | `nil` | Max depth of non-script instances per root (scripts are always full-depth). Set `1` or `2` on big-Workspace places to avoid mapping all geometry. |
| `logLevel` | `INFO` | `DEBUG`, `INFO`, `WARN`, `ERROR`. |
| `debounce` | `0.75` | Seconds to coalesce changes before rebuilding. |
| `maxNodes` | `75000` | Refuse to build beyond this; scope `include` or set `nonScriptDepth`. |
| `projectRoot` | `nil` | Auto-discovered from the receiver's `/root`; set to override. |

## Notes

- **Wally `Packages`** aren't on disk under Script Sync, so they appear as structural nodes with no file paths (their types stay `any` until you add the source, e.g. `wally install`).
- **Big Workspaces**: full-depth Workspace can be hundreds of thousands of nodes. Use `nonScriptDepth` (e.g. `1`) or scope `include` to specific subtrees.
- **Multiple Studios / projects**: ports are automatic. Each VS Code window grabs the first free port in 3669-3688; the plugin probes that range and auto-connects to the receiver whose root matches this place's synced scripts. You never set a port. Run **SourceSync: List Receivers** (or the status-bar menu) to see which port serves which project. If a place has no synced scripts yet and several receivers are up, set `projectRoot` in `SourceSync_Settings` to disambiguate. (3669 stays clear of luau-lsp's `studioPlugin.port` 3667.)
