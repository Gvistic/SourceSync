# Live-DataModel Sourcemap for luau-lsp — Problem, Working Fix, and Tool Spec

> Handoff notes for building a tool that gives luau-lsp a complete `sourcemap.json`
> when using **Roblox Studio Script Sync** (partial, non-Rojo sync) instead of Rojo.
> Written 2026-06-29 from a working manual fix on `MonsterVerzeAdminPanel` / place "Eerie High".

---

## TL;DR

- **Goal:** kill `require()` red-underline errors in VS Code when your project is synced with
  **Roblox's official Studio Script Sync** (not Rojo). Those errors come from a missing/incomplete
  `sourcemap.json` — luau-lsp resolves requires via the sourcemap.
- **Why it's hard:** Script Sync only mirrors the scripts you edit to disk. The *full* tree
  (Wally `Packages`, `Knit`, etc.) lives only in the **live Studio DataModel**. No file-based
  generator (Rojo/Argon/Lync) can see it. And **Studio plugins can't write files to disk.**
- **What already exists upstream:** luau-lsp **v1.60.0+** + the **Companion plugin** are *supposed*
  to do this (walk the DataModel, map Script-Sync files, write `sourcemap.json`). In practice it
  didn't fire here (see Caveats). The tool you build is the durable version of the manual fix below.
- **Working manual fix:** turn off Rojo autogen, then generate `sourcemap.json` directly from the
  live DataModel. Details below.

---

## The problem (root cause chain)

1. luau-lsp require resolution is **sourcemap-based**. No sourcemap (or an empty one) ⇒ requires can't resolve ⇒ red errors.
2. By default `luau-lsp.sourcemap.autogenerate = true` ⇒ the VS Code extension shells out to
   `rojo sourcemap`. If Rojo isn't installed / there's no `default.project.json`, that call fails and
   leaves an **empty `sourcemap.json`** (0 bytes), which then fails to load.
3. Even if Rojo ran, a **file-based sourcemap is incomplete**: `Packages`/`Knit`/etc. aren't on disk
   under Script Sync, so file-walkers can't include them. And Script Sync's filenames
   (`.legacy.luau`, `.local.luau`) aren't Rojo's convention (`.server`/`.client`), so Rojo would misname them.
4. ⇒ The only complete source of truth is the **live DataModel in Studio**.

---

## The working fix (reference implementation)

### Step 1 — Settings (`%APPDATA%\Code\User\settings.json`)
```jsonc
"luau-lsp.sourcemap.autogenerate": false,  // stop the (failing) Rojo spawn; we provide the file
"luau-lsp.sourcemap.enabled": true,        // keep sourcemap-based require resolution on
"luau-lsp.studioPlugin.enabled": true      // optional: live DataModel *types* (autocomplete)
```
With `autogenerate:false`, luau-lsp simply **watches/reads a static `sourcemap.json`** at the workspace root.

### Step 2 — Generate `sourcemap.json` from the live DataModel
Run Luau **inside Studio** (command bar / plugin / MCP `execute_luau`) that:
1. Walks the script-holding services.
2. Prunes to **LuaSourceContainers + their ancestor folders** (skip geometry — games can be 250k instances).
3. For each script, derives its on-disk path from the **Script Sync suffix convention** and
   **confirms** it with `InstanceFileSyncService:GetSyncedInstance(absPath) == instance`.
   Non-synced instances (e.g. `Packages.Knit`) become nodes **without** `filePaths`.
4. `HttpService:JSONEncode` the tree and write it to `sourcemap.json` at the workspace root.

Because Studio Luau **cannot write to disk**, the write has to happen in an external process
(that's the whole reason a tool is needed — see Architecture). In the manual fix, the Luau return
value was captured by the MCP and copied to `sourcemap.json`.

Result on this project: 1,171 nodes, 254 file mappings; own-module requires resolve & type-check.

---

## Tool architecture to build

Studio plugins can't write files, so the tool is **two pieces** (mirrors how luau-lsp's own Companion works):

```
┌──────────────────────────┐   HTTP POST (localhost)   ┌───────────────────────────┐
│  Roblox Studio PLUGIN     │ ───────────────────────▶  │  Local RECEIVER (CLI/ext) │
│  - walk DataModel         │   { tree / sourcemap }    │  - writes sourcemap.json  │
│  - map files via          │                            │  - (optional) VS Code ext │
│    InstanceFileSyncService│                            └───────────────────────────┘
│  - serialize JSON         │
└──────────────────────────┘
```

- **Plugin side (Luau):** the generation logic above. Use `HttpService:RequestAsync` to POST.
  Make the **include set configurable** and default it to script-holding services only
  (ReplicatedStorage, ServerScriptService, ServerStorage, StarterPlayer, StarterGui) — NOT Workspace.
- **Receiver side (Node/Bun/Rust/etc.):** tiny localhost HTTP server that receives the payload and
  writes `sourcemap.json` to the workspace root. Re-write on each push (debounced) for live updates.
- **Reuse option:** luau-lsp's extension already runs this receiver on **port 3667** with a `POST /full`
  endpoint accepting `{ tree: EncodedInstance }` where
  `EncodedInstance = { Name, ClassName, FilePaths: {string}, Children: {EncodedInstance} }`
  (note **capitalized** keys, unlike sourcemap's lowercase). If you send that *with* `FilePaths`,
  luau-lsp hydrates its in-memory sourcemap and resolves requires — without you writing a file at all.
  You can build *just the plugin* and reuse the stock extension as the receiver.

---

## Key technical reference

### Script Sync filename → instance class
| File pattern | Instance |
|---|---|
| `name.luau` | `ModuleScript` |
| `name.server.luau` | `Script` (RunContext **Server**) |
| `name.client.luau` | `Script` (RunContext **Client**) |
| `name.local.luau` | `LocalScript` |
| `name.legacy.luau` | `Script` (RunContext **Legacy**) |
| `name.plugin.luau` | `Script` (RunContext **Plugin**) |
| `init.<suffix>.luau` | the **folder itself** becomes that instance (script with children) |

Disk root mapping is collapsed: `StarterPlayer.StarterPlayerScripts.*` ⇒ folder `StarterPlayerScripts/`.

### The one Studio API that makes this possible
`game:GetService("InstanceFileSyncService"):GetSyncedInstance(absoluteFilePath) -> Instance?`
Returns the live instance a synced file maps to. Works with both `\\` and `/` paths.
**There is no inverse** (instance → path) API, so you either confirm derived paths against this, or
maintain the file list yourself. (Other guessed methods — `IsSyncing`, `GetSyncedInstances`,
`GetSyncedFilePath` — do **not** exist.)

### sourcemap.json format (what luau-lsp reads)
Each node: `name`, `className`, optional `filePaths` (array, workspace-relative), optional `children`.
**Root `className` MUST be `"DataModel"`.** Container/folder nodes usually omit `filePaths`.
```json
{ "name": "Game", "className": "DataModel", "children": [
  { "name": "ServerScriptService", "className": "ServerScriptService", "children": [
    { "name": "ServerHandler", "className": "Script",
      "filePaths": ["ServerScriptService/ServerHandler.legacy.luau"] }
  ]}
]}
```

### Relevant luau-lsp settings
| Setting | Default | Note |
|---|---|---|
| `sourcemap.enabled` | true | use a sourcemap at all |
| `sourcemap.autogenerate` | true | **set false** to read a static file instead of running Rojo |
| `sourcemap.sourcemapFile` | `sourcemap.json` | the file luau-lsp watches |
| `sourcemap.generatorCommand` | null | custom generator instead of `rojo` (alt hook for your CLI) |
| `studioPlugin.enabled` | false | live DataModel types from the Companion plugin |
| `studioPlugin.port` | 3667 | **must match the plugin's port** |
| `studioPlugin.maximumRequestBodySize` | 3mb | raise (e.g. 20mb) for big trees |

---

## CAVEATS (read before building)

1. **Studio plugins cannot write files to disk.** This is a hard platform limit and the entire reason
   for the two-piece (plugin + local receiver) design. Don't design around the plugin writing the file.
2. **Wally `Packages` aren't on disk under Script Sync.** Script Sync only mirrors the scripts you edit.
   So `Packages.Knit`/`Promise`/`Signal`/etc. become **nodes without `filePaths`** — the require *path*
   resolves (no "unknown module") but luau-lsp can't read the source, so it stays `any` and **may still
   warn**. To fully type them you need their source on disk (`wally install`) folded into the sourcemap.
3. **Snapshots go stale.** A one-shot dump is only correct until you add/rename/move scripts. The tool
   must re-push on change (the plugin can watch `DescendantAdded`/`Removed`/`AncestryChanged` and the
   Script-Sync events) — otherwise it's no better than running it by hand.
4. **DataModels are huge.** Real games hit 100k–250k instances (Workspace/ServerStorage geometry).
   Walk **scripts + ancestors only**; don't serialize geometry. The stock Companion's default include
   set covers Workspace, which can blow past the HTTP body-size limit — a likely reason it silently
   does nothing on big places. Make include configurable and lean.
5. **Port mismatch is easy to cause.** Plugin port and `luau-lsp.studioPlugin.port` must match
   (default 3667). Running two ports/instances at once will look "connected" but talk past each other.
6. **`autogenerate:true` clobbers everything.** If left on with Rojo missing, it keeps recreating an
   empty `sourcemap.json` over whatever you write. Always set it `false` for this workflow.
7. **The stock feature may already cover you.** luau-lsp **v1.60.0+** + a **current** Companion plugin
   is designed to do exactly this. Before building from scratch, try **updating the in-Studio Companion
   plugin** (marketplace id `10913122509`) — its version, not the extension's, is the usual gap. The
   extension here was 1.68.1 (fine); the plugin appeared older. If updating fixes it, you don't need a tool.
8. **luau-lsp is MIT** (© JohnnyMorganz). Forking/vendoring is allowed. Repo layout: `plugin/` (Luau
   companion), `editors/code/` (TS extension/receiver), `src/` (C++ language server). You almost
   certainly only need to touch/replace `plugin/` and reuse the rest.
9. **Filename derivation is ambiguous without confirmation.** A script *with children* serializes as
   `name/init<suffix>.luau`; *without* children as `name<suffix>.luau`. Always confirm a derived path
   with `GetSyncedInstance(...) == instance` before attaching it, or you'll attach paths to files that
   don't exist.

---

## Prior art / references
- luau-lsp repo (MIT): https://github.com/JohnnyMorganz/luau-lsp — see `plugin/`, `editors/code/src/roblox.ts`,
  `src/platform/roblox/RobloxSourcemap.cpp`, `RobloxFileResolver.cpp`, `RobloxStudioPlugin.cpp`.
- CHANGELOG: **1.60.0** "support for Studio Script Sync via the Studio Plugin … filePaths … written to sourcemap.json";
  **1.56.0** "server accepts DataModel from the plugin even with no sourcemap present".
- Companion protocol (`editors/README.md`): plugin POSTs `/full` `{tree}`, `/clear`; extension serves `GET /get-file-paths`.
- Script Sync convention: https://create.roblox.com/docs/scripting/sync (Roblox official, `InstanceFileSyncService`).
- Studio plugins can't export files: https://devforum.roblox.com/t/plugin-file-exporting/612058
- No existing tool builds a sourcemap from a *live* DataModel (Rojo/Argon/Lync/RbxSync are all file-based).
