// SourceSync VS Code extension: hosts the HTTP receiver, writes sourcemap.json into the
// workspace, shows a status-bar toggle, and can configure luau-lsp for the file-based flow.

import * as vscode from "vscode";
import * as fs from "fs";
import * as path from "path";
import * as http from "http";
import { createReceiver, Receiver } from "./receiver";

const VERSION = "0.2.0";
// Ports probed/auto-bound starting at sourcesync.port. Must match the plugin's RANGE.
const PORT_RANGE = 20;

let receiver: Receiver | undefined;
let statusBar: vscode.StatusBarItem;
let output: vscode.OutputChannel;
let running = false;
let portBusy = false;
let boundPort = 0;
let lastNodeCount = 0;

interface Config {
	port: number;
	sourcemapFile: string;
	autoStart: boolean;
	prettyPrint: boolean;
}

function getConfig(): Config {
	const c = vscode.workspace.getConfiguration("sourcesync");
	return {
		port: c.get<number>("port", 3669),
		sourcemapFile: c.get<string>("sourcemapFile", "sourcemap.json"),
		autoStart: c.get<boolean>("autoStart", true),
		prettyPrint: c.get<boolean>("prettyPrint", true),
	};
}

function workspaceRoot(): string | undefined {
	const folders = vscode.workspace.workspaceFolders;
	if (!folders || folders.length === 0) {
		return undefined;
	}
	return folders[0].uri.fsPath;
}

function sourcemapTarget(): string | undefined {
	const root = workspaceRoot();
	if (!root) {
		return undefined;
	}
	const file = getConfig().sourcemapFile;
	return path.isAbsolute(file) ? file : path.join(root, file);
}

function countNodes(node: any): number {
	let total = 1;
	if (Array.isArray(node.children)) {
		for (const child of node.children) {
			total += countNodes(child);
		}
	}
	return total;
}

async function atomicWrite(target: string, contents: string): Promise<void> {
	const tmp = `${target}.${process.pid}.tmp`;
	await fs.promises.writeFile(tmp, contents, "utf8");
	await fs.promises.rename(tmp, target);
}

async function writeSourcemap(body: string): Promise<number> {
	const target = sourcemapTarget();
	if (!target) {
		throw new Error("no workspace folder is open");
	}
	let parsed: any;
	try {
		parsed = JSON.parse(body);
	} catch {
		throw new Error("payload is not valid JSON");
	}
	if (!parsed || parsed.className !== "DataModel") {
		throw new Error('payload root className must be "DataModel"');
	}
	const nodes = countNodes(parsed);
	const out = getConfig().prettyPrint ? JSON.stringify(parsed, null, 2) : JSON.stringify(parsed);
	await atomicWrite(target, out);
	lastNodeCount = nodes;
	updateStatus();
	return nodes;
}

async function clearSourcemap(): Promise<void> {
	const target = sourcemapTarget();
	if (!target) {
		throw new Error("no workspace folder is open");
	}
	const empty = { name: "Game", className: "DataModel", children: [] };
	await atomicWrite(target, JSON.stringify(empty, null, 2));
	lastNodeCount = 0;
	updateStatus();
}

function updateStatus() {
	if (!statusBar) {
		return;
	}
	if (running) {
		statusBar.text =
			lastNodeCount > 0
				? `$(sync) SourceSync :${boundPort} (${lastNodeCount})`
				: `$(broadcast) SourceSync :${boundPort}`;
		statusBar.tooltip = `SourceSync receiver on port ${boundPort}. Click for options.`;
	} else if (portBusy) {
		statusBar.text = "$(circle-slash) SourceSync: ports busy";
		statusBar.tooltip = `All ports in the SourceSync range are in use. Click for options.`;
	} else {
		statusBar.text = "$(circle-slash) SourceSync: off";
		statusBar.tooltip = "SourceSync receiver stopped. Click to start.";
	}
	statusBar.show();
}

// All lifecycle ops run on one serial chain so autoStart, a config-change restart, and a
// manual start/stop can never overlap and orphan a listening server (which surfaced as a
// spurious EADDRINUSE on the configured port).
let opChain: Promise<unknown> = Promise.resolve();
function serialize<T>(op: () => Promise<T>): Promise<T> {
	const result = opChain.then(op, op);
	opChain = result.catch(() => undefined);
	return result;
}

async function doStart(auto: boolean): Promise<void> {
	if (running) {
		return;
	}
	const startPort = getConfig().port;
	let lastErr: any;
	// Grab the first free port in the range so multiple windows/Studios each get their own.
	for (let p = startPort; p < startPort + PORT_RANGE; p++) {
		const r = createReceiver({
			getRoot: workspaceRoot,
			writeSourcemap,
			clear: clearSourcemap,
			version: VERSION,
			log: (level, message) => {
				output.appendLine(`[${level}] ${message}`);
			},
		});
		try {
			await r.start(p);
			receiver = r; // adopt only once the bind actually succeeded
			running = true;
			portBusy = false;
			boundPort = p;
			output.appendLine(`SourceSync receiver listening on http://localhost:${p}`);
			updateStatus();
			return;
		} catch (err: any) {
			lastErr = err;
			if (err?.code !== "EADDRINUSE") {
				break; // a real error, not just a taken port — stop trying
			}
		}
	}

	if (lastErr?.code === "EADDRINUSE") {
		portBusy = true;
		updateStatus();
		const note = `All ports ${startPort}-${startPort + PORT_RANGE - 1} are in use. Close some windows, or raise sourcesync.port.`;
		output.appendLine(note);
		if (!auto) {
			void vscode.window.showWarningMessage(`SourceSync: ${note}`);
		}
		return;
	}
	const message = `SourceSync could not start a receiver: ${lastErr?.message ?? lastErr}`;
	output.appendLine(message);
	void vscode.window.showErrorMessage(message);
}

async function doStop(): Promise<void> {
	if (receiver) {
		await receiver.stop();
		receiver = undefined;
	}
	if (running) {
		output.appendLine("SourceSync receiver stopped.");
	}
	running = false;
	portBusy = false;
	boundPort = 0;
	updateStatus();
}

function httpGetJson(url: string, timeoutMs: number): Promise<any> {
	return new Promise((resolve, reject) => {
		const req = http.get(url, (res) => {
			const chunks: Buffer[] = [];
			res.on("data", (c: Buffer) => chunks.push(c));
			res.on("end", () => {
				try {
					resolve(JSON.parse(Buffer.concat(chunks).toString("utf8")));
				} catch (e) {
					reject(e);
				}
			});
		});
		req.setTimeout(timeoutMs, () => req.destroy(new Error("timeout")));
		req.on("error", reject);
	});
}

async function listReceivers(): Promise<void> {
	const startPort = getConfig().port;
	const items: vscode.QuickPickItem[] = [];
	await Promise.all(
		Array.from({ length: PORT_RANGE }, (_unused, i) => startPort + i).map(async (p) => {
			try {
				const info = await httpGetJson(`http://127.0.0.1:${p}/root`, 500);
				items.push({
					label: `$(broadcast) ${p}${p === boundPort ? "  (this window)" : ""}`,
					description: `v${info?.version ?? "?"}`,
					detail: info?.root ?? "(no workspace folder open)",
				});
			} catch {
				/* nothing listening on this port */
			}
		}),
	);
	if (items.length === 0) {
		void vscode.window.showInformationMessage(
			`SourceSync: no receivers found on ports ${startPort}-${startPort + PORT_RANGE - 1}.`,
		);
		return;
	}
	items.sort((a, b) => a.label.localeCompare(b.label));
	await vscode.window.showQuickPick(items, { placeHolder: "Active SourceSync receivers (port → project)" });
}

function start(auto = false): Promise<void> {
	return serialize(() => doStart(auto));
}

function stop(): Promise<void> {
	return serialize(doStop);
}

function restart(): Promise<void> {
	return serialize(async () => {
		await doStop();
		await doStart(false);
	});
}

function toggle(): Promise<void> {
	return serialize(async () => {
		if (running) {
			await doStop();
		} else {
			await doStart(false);
		}
	});
}

async function showMenu(): Promise<void> {
	const items: vscode.QuickPickItem[] = [
		{ label: running ? "$(debug-stop) Stop receiver" : "$(play) Start receiver" },
		{ label: "$(list-unordered) List receivers" },
		{ label: "$(gear) Configure luau-lsp for SourceSync" },
		{ label: "$(go-to-file) Open sourcemap.json" },
		{ label: "$(output) Show SourceSync log" },
	];
	const pick = await vscode.window.showQuickPick(items, { placeHolder: "SourceSync" });
	if (!pick) {
		return;
	}
	if (pick.label.includes("List receivers")) {
		await listReceivers();
	} else if (pick.label.includes("receiver")) {
		await toggle();
	} else if (pick.label.includes("Configure")) {
		await configureLuauLsp();
	} else if (pick.label.includes("sourcemap.json")) {
		const target = sourcemapTarget();
		if (target && fs.existsSync(target)) {
			const doc = await vscode.workspace.openTextDocument(target);
			await vscode.window.showTextDocument(doc);
		} else {
			void vscode.window.showWarningMessage("sourcemap.json doesn't exist yet — connect the Studio plugin first.");
		}
	} else if (pick.label.includes("log")) {
		output.show();
	}
}

async function configureLuauLsp(): Promise<void> {
	const lsp = vscode.workspace.getConfiguration("luau-lsp");
	const target = vscode.ConfigurationTarget.Workspace;
	await lsp.update("sourcemap.enabled", true, target);
	await lsp.update("sourcemap.autogenerate", false, target);
	await lsp.update("sourcemap.useVSCodeWatcher", true, target);
	await lsp.update("sourcemap.includeNonScripts", true, target);
	await lsp.update("sourcemap.sourcemapFile", getConfig().sourcemapFile, target);
	void vscode.window.showInformationMessage(
		"luau-lsp configured for SourceSync (autogenerate off, file-based sourcemap on).",
	);
}

export function activate(context: vscode.ExtensionContext) {
	output = vscode.window.createOutputChannel("SourceSync");

	statusBar = vscode.window.createStatusBarItem(vscode.StatusBarAlignment.Right, 100);
	statusBar.command = "sourcesync.menu";
	context.subscriptions.push(statusBar);
	updateStatus();

	context.subscriptions.push(
		vscode.commands.registerCommand("sourcesync.start", start),
		vscode.commands.registerCommand("sourcesync.stop", stop),
		vscode.commands.registerCommand("sourcesync.toggle", toggle),
		vscode.commands.registerCommand("sourcesync.menu", showMenu),
		vscode.commands.registerCommand("sourcesync.configureLuauLsp", configureLuauLsp),
		vscode.commands.registerCommand("sourcesync.listReceivers", listReceivers),
	);

	// Rebind cleanly on a port change (serialized; a no-op restart is harmless if stopped).
	context.subscriptions.push(
		vscode.workspace.onDidChangeConfiguration(async (e) => {
			if (e.affectsConfiguration("sourcesync.port")) {
				await restart();
			}
		}),
	);

	if (getConfig().autoStart && workspaceRoot()) {
		void start(true);
	}
}

export function deactivate() {
	if (receiver) {
		void receiver.stop();
	}
}
