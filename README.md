# SourceSync

A Roblox Studio plugin and VS Code extension that generate a `sourcemap.json` for [luau-lsp](https://github.com/JohnnyMorganz/luau-lsp) on projects that sync with **Roblox's built-in Studio Script Sync** instead of Rojo.

## Why

luau-lsp uses a `sourcemap.json` to understand your game's tree: its instances, its scripts, and where each one lives on disk. With **Rojo this works great.** Rojo keeps the whole project on disk and hands luau-lsp a complete sourcemap, so everything resolves.

Non-Rojo projects are where it falls apart. Roblox's built-in Script Sync only writes the scripts you actually edit to disk, so most of your game (folders, modules you haven't touched, all of Workspace) never leaves the live Studio session. A disk-based generator like Rojo can't see what isn't on disk, and luau-lsp has no way to build a full sourcemap on its own, so you end up with an incomplete tree and patchy intellisense.

SourceSync fills that gap. It reads your tree straight from the live Studio DataModel and writes a standard sourcemap from it, so luau-lsp gets the full picture even though only part of the project is on disk.

## How it works

A Studio plugin can't write files, so SourceSync comes in two pieces:

```
Studio plugin  ->  VS Code extension (receiver)  ->  sourcemap.json  ->  luau-lsp
 reads DataModel    localhost:3669, writes file       workspace root     (auto-reload)
```

- The **plugin** walks the live DataModel, works out where each synced script lives on disk (using Roblox's Script Sync API), and sends the tree to the extension.
- The **extension** receives it and writes `sourcemap.json` into your workspace, which luau-lsp picks up automatically.

It writes the exact same sourcemap format Rojo produces, so the editor behaves the same way it would on a Rojo project.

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
3. In Studio, make sure Script Sync is connected, then click the **SourceSync** toolbar button. It builds the sourcemap, sends it, and watches for changes; `sourcemap.json` appears in your workspace root and luau-lsp reloads it.
4. Edit settings with the **Settings** button (opens `TestService.SourceSync_Settings`); changes apply live. Use **Regenerate** to force a rebuild.

## Settings (`TestService.SourceSync_Settings`)

| Key | Default | Meaning |
|---|---|---|
| `host` / `port` | `http://localhost` / `3669` | Start of the receiver port range. The plugin probes `port`..`port+19` and connects to the receiver serving this project. Keep equal to the extension's `sourcesync.port`. |
| `startAutomatically` | `false` | Connect when Studio opens. |
| `include` | services + Workspace | Which parts of the tree to map. Any instance works, so you can scope a large subtree (e.g. `game.Workspace.Map`). |
| `includeNonScripts` | `true` | Include non-script instances (parts, models, GUIs) so they show up in the tree, not just scripts. |
| `nonScriptDepth` | `nil` | How deep to include non-script instances (scripts are always full-depth). Set `1` or `2` on places with a large Workspace to avoid mapping all the geometry. |
| `logLevel` | `INFO` | `DEBUG`, `INFO`, `WARN`, `ERROR`. |
| `debounce` | `0.75` | Seconds to coalesce changes before rebuilding. |
| `maxNodes` | `75000` | Refuse to build beyond this; scope `include` or lower `nonScriptDepth`. |
| `projectRoot` | `nil` | Auto-discovered from the receiver; set to override. |

## Multiple Studios

Ports are automatic. Each VS Code window grabs the first free port in 3669-3688, and each plugin probes that range and connects to the receiver serving its own project, so several Studios and projects can run at once without you setting anything. Run **SourceSync: List Receivers** (or the status-bar menu) to see which port serves which project.
