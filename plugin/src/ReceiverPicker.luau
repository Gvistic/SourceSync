--!nonstrict
--[[
	A floating dock-widget shown when several SourceSync receivers are live and the plugin can't
	tell which one this place belongs to. It lists every receiver (its port + the disk root it
	writes into); clicking one connects to it and remembers the choice for this place, so the
	picker never appears again for that pairing. Follows the current Studio theme.
]]

local ReceiverPicker = {}
ReceiverPicker.__index = ReceiverPicker

local WIDGET_ID = "SourceSyncReceiverPicker"
local Color = Enum.StudioStyleGuideColor
local Modifier = Enum.StudioStyleGuideModifier

local function theme()
	return settings().Studio.Theme
end

function ReceiverPicker.new(plugin)
	return setmetatable({
		plugin = plugin,
		widget = nil,
		root = nil, -- the content Frame, rebuilt on each show()
		_onPick = nil,
		_candidates = nil,
		_themeConn = nil,
	}, ReceiverPicker)
end

function ReceiverPicker:_ensureWidget()
	if self.widget then
		return self.widget
	end
	-- Float, initially hidden; sensible min/floating size for a short path list.
	local info = DockWidgetPluginGuiInfo.new(Enum.InitialDockState.Float, false, true, 460, 280, 340, 180)
	local widget = self.plugin:CreateDockWidgetPluginGui(WIDGET_ID, info)
	widget.Name = WIDGET_ID
	widget.Title = "SourceSync — pick a receiver"
	widget.ZIndexBehavior = Enum.ZIndexBehavior.Sibling

	-- Re-theme live if the user flips Studio between light and dark while it's open.
	self._themeConn = settings().Studio.ThemeChanged:Connect(function()
		if widget.Enabled and self._candidates then
			self:_render()
		end
	end)

	self.widget = widget
	return widget
end

-- One clickable row per receiver: big path line + a dim "port NNNN" caption.
function ReceiverPicker:_row(candidate, order)
	local button = Instance.new("TextButton")
	button.LayoutOrder = order
	button.Size = UDim2.new(1, 0, 0, 48)
	button.AutoButtonColor = false
	button.BackgroundColor3 = theme():GetColor(Color.Item)
	button.BorderSizePixel = 0
	button.Text = ""

	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0, 4)
	corner.Parent = button

	local pad = Instance.new("UIPadding")
	pad.PaddingLeft = UDim.new(0, 10)
	pad.PaddingRight = UDim.new(0, 10)
	pad.PaddingTop = UDim.new(0, 6)
	pad.PaddingBottom = UDim.new(0, 6)
	pad.Parent = button

	local path = Instance.new("TextLabel")
	path.BackgroundTransparency = 1
	path.Size = UDim2.new(1, 0, 0, 20)
	path.Position = UDim2.fromOffset(0, 0)
	path.Font = Enum.Font.SourceSansSemibold
	path.TextSize = 15
	path.TextXAlignment = Enum.TextXAlignment.Left
	path.TextTruncate = Enum.TextTruncate.AtEnd
	path.TextColor3 = theme():GetColor(Color.MainText)
	path.Text = candidate.root
	path.Parent = button

	local caption = Instance.new("TextLabel")
	caption.BackgroundTransparency = 1
	caption.Size = UDim2.new(1, 0, 0, 14)
	caption.Position = UDim2.fromOffset(0, 22)
	caption.Font = Enum.Font.SourceSans
	caption.TextSize = 13
	caption.TextXAlignment = Enum.TextXAlignment.Left
	caption.TextColor3 = theme():GetColor(Color.DimmedText)
	caption.Text = "port " .. tostring(candidate.port)
	caption.Parent = button

	-- Hover feedback via the theme's Hover modifier so it reads native in either theme.
	button.MouseEnter:Connect(function()
		button.BackgroundColor3 = theme():GetColor(Color.Item, Modifier.Hover)
	end)
	button.MouseLeave:Connect(function()
		button.BackgroundColor3 = theme():GetColor(Color.Item)
	end)
	button.Activated:Connect(function()
		self:_pick(candidate.root)
	end)

	return button
end

function ReceiverPicker:_pick(root)
	self.widget.Enabled = false
	local cb = self._onPick
	if cb then
		cb(root)
	end
end

function ReceiverPicker:_render()
	local widget = self.widget
	if self.root then
		self.root:Destroy()
	end

	local frame = Instance.new("Frame")
	frame.Size = UDim2.fromScale(1, 1)
	frame.BackgroundColor3 = theme():GetColor(Color.MainBackground)
	frame.BorderSizePixel = 0
	frame.Parent = widget
	self.root = frame

	local pad = Instance.new("UIPadding")
	pad.PaddingLeft = UDim.new(0, 12)
	pad.PaddingRight = UDim.new(0, 12)
	pad.PaddingTop = UDim.new(0, 12)
	pad.PaddingBottom = UDim.new(0, 12)
	pad.Parent = frame

	local layout = Instance.new("UIListLayout")
	layout.FillDirection = Enum.FillDirection.Vertical
	layout.SortOrder = Enum.SortOrder.LayoutOrder
	layout.Padding = UDim.new(0, 8)
	layout.Parent = frame

	local heading = Instance.new("TextLabel")
	heading.LayoutOrder = 0
	heading.BackgroundTransparency = 1
	heading.Size = UDim2.new(1, 0, 0, 34)
	heading.Font = Enum.Font.SourceSans
	heading.TextSize = 14
	heading.TextWrapped = true
	heading.TextXAlignment = Enum.TextXAlignment.Left
	heading.TextYAlignment = Enum.TextYAlignment.Top
	heading.TextColor3 = theme():GetColor(Color.DimmedText)
	heading.Text =
		"Several receivers are running. Pick the project this place syncs to — SourceSync will remember it."
	heading.Parent = frame

	local list = Instance.new("ScrollingFrame")
	list.LayoutOrder = 1
	list.Size = UDim2.new(1, 0, 1, -42)
	list.BackgroundTransparency = 1
	list.BorderSizePixel = 0
	list.ScrollBarThickness = 6
	list.CanvasSize = UDim2.new()
	list.AutomaticCanvasSize = Enum.AutomaticSize.Y
	list.Parent = frame

	local listLayout = Instance.new("UIListLayout")
	listLayout.FillDirection = Enum.FillDirection.Vertical
	listLayout.SortOrder = Enum.SortOrder.LayoutOrder
	listLayout.Padding = UDim.new(0, 6)
	listLayout.Parent = list

	for i, candidate in self._candidates do
		local row = self:_row(candidate, i)
		row.Parent = list
	end
end

--[[
	Show the picker for the given candidates (each `{ port = number, root = string }`).
	`onPick(root)` is called with the selected receiver's root when the user clicks a row.
]]
function ReceiverPicker:show(candidates, onPick)
	self:_ensureWidget()
	self._candidates = candidates
	self._onPick = onPick
	self:_render()
	self.widget.Enabled = true
end

return ReceiverPicker
