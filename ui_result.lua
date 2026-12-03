local InfoMessage = require("ui/widget/infomessage")
local UIManager = require("ui/uimanager")
local T = require("ffi/util").template

local UIResult = {}

function UIResult.showError(err)
    UIManager:show(InfoMessage:new{
        text = T("Error: %1", err or "Unknown error"),
        icon = "notice-warning",
    })
end

function UIResult.unwrap(value, err)
    if value == nil then
        UIResult.showError(err)
    end
    return value
end

return UIResult
