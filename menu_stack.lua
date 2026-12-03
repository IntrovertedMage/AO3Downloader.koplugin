-- Widgets untrack themselves in onClose; replacing one by hand must untrack it too,
-- because UIManager:close doesn't call onClose.
local UIManager = require("ui/uimanager")

local MenuStack = {}

local open = {}

function MenuStack.track(widget)
    open[widget] = true
end

function MenuStack.untrack(widget)
    open[widget] = nil
end

function MenuStack.closeAll()
    for widget in pairs(open) do
        UIManager:close(widget)
    end
    open = {}
end

return MenuStack
