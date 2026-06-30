--!strict
-- Leveled logging for SourceSync. Configured level comes from settings (logLevel).

local Log = {}

local ORDER = { DEBUG = 1, INFO = 2, WARN = 3, ERROR = 4 }
local current = "INFO"

local function enabled(messageLevel: string): boolean
	return (ORDER[messageLevel] or 2) >= (ORDER[current] or 2)
end

function Log.setLevel(level: string?)
	if level and ORDER[level] then
		current = level
	end
end

function Log.debug(...: any)
	if enabled("DEBUG") then
		print("[SourceSync]", ...)
	end
end

function Log.info(...: any)
	if enabled("INFO") then
		print("[SourceSync]", ...)
	end
end

function Log.warn(...: any)
	if enabled("WARN") then
		warn("[SourceSync]", ...)
	end
end

function Log.error(...: any)
	if enabled("ERROR") then
		warn("[SourceSync] ERROR:", ...)
	end
end

return Log
