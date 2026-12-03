local InfoMessage = require("ui/widget/infomessage")
local KeyValuePage = require("ui/widget/keyvaluepage")
local UIManager = require("ui/uimanager")
local T = require("ffi/util").template
local _ = require("gettext")
local Cancellable = require("cancellable")
local MenuStack = require("menu_stack")
local UIResult = require("ui_result")

local KVWindow = KeyValuePage:extend{
    title_bar_fm_style = true,
    is_popout = false,
    is_borderless = true,
    max_items_per_page = nil, -- caps KeyValuePage's screen-sized page
}

function KVWindow:onClose()
    MenuStack.untrack(self)
    return KeyValuePage.onClose(self)
end

function KVWindow.replace(old, props, keep_page)
    props.show_page = keep_page and old and old.show_page or 1
    local window = KVWindow:new(props)
    local max = window.max_items_per_page
    if max and window.items_per_page > max then
        window.items_per_page = max
        window.pages = math.ceil(#window.kv_pairs / max)
    end
    -- KeyValuePage doesn't clamp show_page, and a rebuild can drop a "Load more" row that was alone on the last page
    window.show_page = math.max(1, math.min(window.show_page, window.pages))
    window:_populateItems()
    MenuStack.track(window)
    UIManager:show(window)
    if old then
        MenuStack.untrack(old)
        UIManager:close(old)
    end
    return window
end

local Pager = {}
Pager.__index = Pager

function KVWindow.pager(fetchPage)
    local items = UIResult.unwrap(fetchPage(1))
    if not items then
        return nil
    end
    return setmetatable({ fetchPage = fetchPage, items = items, page = 1, done = false }, Pager)
end

function Pager:moreRow(noun, onLoaded)
    if self.done then
        return nil
    end
    return {
        T(_("Load more %1…"), noun),
        "",
        callback = Cancellable.wrap(T(_("Loading more %1…"), noun), function()
            local more = UIResult.unwrap(self.fetchPage(self.page + 1))
            if not more then
                return
            end
            if #more == 0 then
                self.done = true
                UIManager:show(InfoMessage:new{ text = T(_("No more %1."), noun), timeout = 2 })
            end
            self.page = self.page + 1
            for __, item in ipairs(more) do
                table.insert(self.items, item)
            end
            onLoaded()
        end),
    }
end

return KVWindow
