// HTTP receiver for the SourceSync Studio plugin. Deliberately free of any `vscode`
// imports so it can be unit-tested headless; extension.ts injects the handlers.

import * as http from "http";

export type LogLevel = "info" | "warn" | "error";

export interface ReceiverHandlers {
	/** Absolute path the plugin should use as the project root (for GetSyncedInstance). */
	getRoot: () => string | undefined;
	/** Persist a posted sourcemap JSON string. Returns the node count for the status bar. */
	writeSourcemap: (body: string) => Promise<number>;
	/** Reset the sourcemap to an empty DataModel. */
	clear: () => Promise<void>;
	log: (level: LogLevel, message: string) => void;
	version: string;
}

export interface Receiver {
	start: (port: number) => Promise<void>;
	stop: () => Promise<void>;
}

const MAX_BODY = 64 * 1024 * 1024; // 64 MB ceiling; full Workspace maps can be several MB

export function createReceiver(handlers: ReceiverHandlers): Receiver {
	let server: http.Server | undefined;

	function sendJson(res: http.ServerResponse, status: number, body: unknown) {
		const text = JSON.stringify(body);
		res.writeHead(status, { "Content-Type": "application/json" });
		res.end(text);
	}

	function readBody(
		req: http.IncomingMessage,
		res: http.ServerResponse,
		next: (body: string) => void,
	) {
		const chunks: Buffer[] = [];
		let size = 0;
		req.on("data", (chunk: Buffer) => {
			size += chunk.length;
			if (size > MAX_BODY) {
				sendJson(res, 413, { error: "request body too large" });
				req.destroy();
				return;
			}
			chunks.push(chunk);
		});
		req.on("end", () => next(Buffer.concat(chunks).toString("utf8")));
		req.on("error", () => sendJson(res, 400, { error: "read error" }));
	}

	function handle(req: http.IncomingMessage, res: http.ServerResponse) {
		const url = req.url ?? "";
		const method = req.method ?? "GET";

		if (method === "GET" && url === "/ping") {
			return sendJson(res, 200, { ok: true, version: handlers.version });
		}

		if (method === "GET" && url === "/root") {
			const root = handlers.getRoot();
			if (!root) {
				return sendJson(res, 409, { error: "no workspace folder is open" });
			}
			return sendJson(res, 200, { root, version: handlers.version });
		}

		if (method === "POST" && url === "/sourcemap") {
			return readBody(req, res, async (body) => {
				try {
					const nodes = await handlers.writeSourcemap(body);
					handlers.log("info", `Wrote sourcemap (${nodes} nodes).`);
					sendJson(res, 200, { ok: true, nodes });
				} catch (err: any) {
					handlers.log("error", `Failed to write sourcemap: ${err?.message ?? err}`);
					sendJson(res, 400, { error: String(err?.message ?? err) });
				}
			});
		}

		if (method === "POST" && url === "/clear") {
			return readBody(req, res, async () => {
				try {
					await handlers.clear();
					handlers.log("info", "Cleared sourcemap.");
					sendJson(res, 200, { ok: true });
				} catch (err: any) {
					sendJson(res, 400, { error: String(err?.message ?? err) });
				}
			});
		}

		sendJson(res, 404, { error: "not found" });
	}

	function start(port: number): Promise<void> {
		return new Promise((resolve, reject) => {
			const s = http.createServer(handle);
			s.on("error", reject);
			s.listen(port, "127.0.0.1", () => {
				server = s;
				resolve();
			});
		});
	}

	function stop(): Promise<void> {
		return new Promise((resolve) => {
			const s = server;
			if (!s) {
				return resolve();
			}
			server = undefined;
			s.close(() => resolve());
			// Force-close lingering keep-alive connections so the port frees immediately
			// (otherwise a restart on the same port can hit EADDRINUSE).
			(s as { closeAllConnections?: () => void }).closeAllConnections?.();
		});
	}

	return { start, stop };
}
