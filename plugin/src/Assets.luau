--!strict
--[[
	Toolbar icons. Source art lives in `plugin/icons/*.png` (generated 256x256, transparent) and is
	uploaded to Roblox; the ids below point at those uploads. The SourceSync button swaps Idle ->
	Connected while syncing (and PluginToolbarButton:SetActive(true) also highlights it). To restyle,
	edit the PNGs, re-upload, and paste the new ids here.
]]

return {
	Idle = "rbxassetid://128648854803958", -- grey sync arrows
	Connected = "rbxassetid://87270566180308", -- green sync arrows
	Settings = "rbxassetid://82514350250936", -- gear
	Regenerate = "rbxassetid://86657096818725", -- refresh loop
}
