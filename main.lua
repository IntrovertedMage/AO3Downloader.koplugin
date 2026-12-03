local WidgetContainer = require("ui/widget/container/widgetcontainer")
local _ = require("gettext")
local UIManager = require("ui/uimanager")
local DownloadedFanfics = require("downloaded_fanfics")
local FanficMenu = require("fanfic_menu")
local FanficBrowser = require("fanficbrowser")
local FanficReader = require("fanfic_reader")
local Event = require("ui/event")
local Dispatcher = require("dispatcher")

local Fanfic = WidgetContainer:extend{
    name = "AO3 downloader",
    is_doc_only = false,
}

function Fanfic:init()
    if self.ui.name == "ReaderUI" then
        FanficReader:initializeFromReaderUI(self.ui)
    else
        self.ui.menu:registerToMainMenu(self)
    end

    self:onDispatcherRegisterActions()
    self.ui.menu:registerToMainMenu(self)
    DownloadedFanfics.load() -- Load fanfic history
end

function Fanfic:addToMainMenu(menu_items)
    if self.ui.file_chooser then
        menu_items.AO3_downloader = {
            text = "AO3 Downloader",
            sorting_hint = "search",
            callback = function()
                self.ui:handleEvent(Event:new("OpenAO3DownloaderMenu"))
            end,
        }
    end
end

function Fanfic:onDispatcherRegisterActions()
    Dispatcher:registerAction("AO3Downloader_openPluginMenu", {
        category = "none",
        event = "OpenAO3DownloaderMenu",
        title = _("AO3 Downloader: open menu"),
        general = true,
    })

    Dispatcher:registerAction("AO3Downloader_ShowFanficReader", {
        category = "none",
        event = "OpenAO3FanficReader",
        title = _("AO3 Downloader: open fanfic"),
        general = true,
    })
    
    Dispatcher:registerAction("AO3Downloader_ShowFanficBrowser", {
        category = "none",
        event = "OpenAO3FanficBrowser",
        title = _("AO3 Downloader: open fanfic details"),
        general = true,
    })

end

function Fanfic:onOpenAO3DownloaderMenu()
    if not self.ui.file_chooser then
        self.ui:handleEvent(Event:new("Home"))
    end

    self.menu = FanficMenu:show()
    UIManager:show(self.menu)
end

function Fanfic:onOpenAO3FanficReader(options)
    FanficReader:show(options)
end

function Fanfic:onOpenAO3FanficBrowser(searchResult)
    FanficBrowser:show(searchResult)
end

return Fanfic
