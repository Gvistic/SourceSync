--!nonstrict
--[[
	Thin HTTP client around HttpService:RequestAsync for talking to the SourceSync
	VS Code receiver. Plugins may make HTTP requests without HttpService.HttpEnabled.
]]

local HttpService = game:GetService("HttpService")
local Log = require(script.Parent.Log)

local Net = {}
Net.__index = Net

function Net.new(host: string, port: number)
	return setmetatable({
		base = string.format("%s:%d", host, port),
	}, Net)
end

-- Returns (ok: boolean, bodyOrError: string)
function Net:request(method: string, path: string, body: string?)
	local options: { [string]: any } = {
		Url = self.base .. path,
		Method = method,
		Headers = { ["Content-Type"] = "application/json" },
	}
	if body ~= nil then
		options.Body = body
	end

	local ok, response = pcall(function()
		return HttpService:RequestAsync(options)
	end)
	if not ok then
		return false, tostring(response)
	end
	if not response.Success then
		return false, string.format("HTTP %s %s", tostring(response.StatusCode), tostring(response.StatusMessage))
	end
	return true, response.Body
end

--[[
	Handshake: ask the receiver for the absolute workspace root it writes into.
	Returns (root: string?, error: string?)
]]
function Net:getRoot(): (string?, string?)
	local ok, body = self:request("GET", "/root")
	if not ok then
		return nil, body
	end
	local decodeOk, decoded = pcall(function()
		return HttpService:JSONDecode(body)
	end)
	if not decodeOk or type(decoded) ~= "table" then
		return nil, "could not decode /root response"
	end
	if type(decoded.root) ~= "string" or decoded.root == "" then
		return nil, "/root response had no root path"
	end
	return decoded.root, nil
end

function Net:postSourcemap(json: string)
	return self:request("POST", "/sourcemap", json)
end

function Net:clear()
	return self:request("POST", "/clear")
end

function Net:ping()
	return self:request("GET", "/ping")
end

return Net
