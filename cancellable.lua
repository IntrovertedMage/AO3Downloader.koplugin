local ButtonDialog = require("ui/widget/buttondialog")
local Trapper = require("ui/trapper")
local UIManager = require("ui/uimanager")
local _ = require("gettext")

local Cancellable = {
    CANCELLED = {},
}

local widget
local action_coroutine

function Cancellable.isBusy()
    return widget ~= nil
end

function Cancellable.isActive()
    return widget ~= nil and coroutine.running() == action_coroutine
end

function Cancellable.run(text, fn)
    if widget then
        error("AO3Downloader.koplugin: action started inside a running action", 2)
    end
    local NetworkMgr = require("ui/network/manager")
    if not NetworkMgr:isConnected() then
        NetworkMgr:runWhenConnected(function()
            Cancellable.run(text, fn)
        end)
        return
    end
    Trapper:wrap(function()
        local dialog
        local cancelled = false
        dialog = ButtonDialog:new{
            title = text,
            dismissable = false,
            buttons = { { {
                text = _("Cancel"),
                callback = function()
                    cancelled = true
                    UIManager:close(dialog)
                    if dialog.dismiss_callback then
                        dialog.dismiss_callback()
                    end
                end,
            } } },
        }
        UIManager:show(dialog)
        UIManager:forceRePaint()
        widget = dialog
        action_coroutine = coroutine.running()
        local ok, err = xpcall(fn, function(e)
            return e == Cancellable.CANCELLED and e or debug.traceback(e)
        end)
        widget = nil
        action_coroutine = nil
        if not cancelled then
            UIManager:close(dialog)
        end
        if not ok and err ~= Cancellable.CANCELLED then
            error(err, 0)
        end
    end)
end

function Cancellable.wrap(text, fn)
    return function(...)
        local args, n = { ... }, select("#", ...)
        Cancellable.run(text, function()
            fn(unpack(args, 1, n))
        end)
    end
end

function Cancellable.call(fn)
    if not Cancellable.isActive() then
        error("AO3Downloader.koplugin: request outside Cancellable.run", 2)
    end
    local dialog = widget
    local completed, a, b = Trapper:dismissableRunInSubprocess(fn, dialog)
    dialog.dismiss_callback = nil
    if not completed then
        error(Cancellable.CANCELLED, 0)
    end
    return a, b
end

return Cancellable
