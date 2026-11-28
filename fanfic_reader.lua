-- Based upon code found in rakuyomi.koplugin maintained by hanatsumi , https://github.com/hanatsumi/rakuyomi
local ReaderUI = require("apps/reader/readerui")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local Event = require("ui/event")
local Notification = require("ui/widget/notification")
local DownloadedFanfics = require("downloaded_fanfics")
local AO3DownloaderClient = require("AO3_downloader_client")
local InfoMessage = require("ui/widget/infomessage")
local InputDialog = require("ui/widget/inputdialog")
local ButtonDialog = require("ui/widget/buttondialog")
local FanficBookmarkDialog = require("fanfic_bookmark_dialog")
local logger = require("logger")
local MenuStack = require("menu_stack")
local util = require("util")
local Device = require("device")
local NetworkMgr = require("ui/network/manager")
local AO3Manager = require("AO3_manager")

local FFIUtil = require("ffi/util")
local T = FFIUtil.template

local FanficReader = {
    on_return_callback = nil,
    on_end_of_book_callback = nil,
    is_showing = false,
    current_fanfic = nil,
    current_chapter = nil,
}

function FanficReader:giveKudosToWork(fanfic_id)

    if not NetworkMgr:isConnected() then
        NetworkMgr:runWhenConnected()
        return
    end

    local request_result = AO3DownloaderClient:kudosWork(fanfic_id)

    if request_result.success then
        UIManager:show(InfoMessage:new({
            text = "Thank you for leaving kudos!",
        }))
        return
    end

    UIManager:show(InfoMessage:new({
        text = "Error: " .. request_result.error,
    }))
end

function FanficReader:onEndOfFic()
    Device:performHapticFeedback("CONTEXT_CLICK")

    local button_dialog
    local buttons = {
        {
            {
                text_func = function ()
                    return self.current_fanfic.bookmarkID and "Edit Bookmark" or "Bookmark Work"
                end,
                callback = function()
                    FanficBookmarkDialog:show(self.current_fanfic)
                end,
            },
            {
                text_func = function ()
                    return self.current_fanfic.markedForLater and "Mark as read" or "Mark for later"
                end,
                callback = function()
                    AO3Manager:toggleWorkMarkedForLater(self.current_fanfic)              
                end,
            },
        },
        {
            {
                text = "Leave Comment",
                callback = function()
                    
                end,
            },
            {
                text_func = function ()
                    return self.current_fanfic.subscriptionID and "Unsubscribe" or "Subscribe"
                end,
                callback = function()
                    AO3Manager:toggleWorkSubscription(self.current_fanfic)
                end,
            },
        },
        {
            {
                text = "Kudos ♥",
                callback = function ()
                    self:giveKudosToWork(self.current_fanfic.id)
                end,
            },
            {
                text = "Update",
                callback = function()
                    UIManager:scheduleIn(1, function()
                        -- Update the fanfic
                        AO3Manager:UpdateFanfic(self.current_fanfic)
                        UIManager:close(button_dialog)

                        -- Reopen the work
                        FanficReader:show({
                            fanfic = self.current_fanfic,
                            chapter_opening_at = -(ReaderUI.instance:getCurrentPage()),
                        })
                    end)
                    UIManager:show(InfoMessage:new({
                        text = "Downloading work may take some time…",
                        timeout = 1,
                    }))
                end,
            },
        },
        {
            {
                text = "Go to beginning",
                callback = function()
                    UIManager:close(button_dialog)
                    self.ui.gotopage:onGoToBeginning()
                end,
            },
            {
                text = "AO3 Downloader",
                callback = function()
                    UIManager:close(button_dialog)
                    UIManager:broadcastEvent(Event:new("OpenAO3DownloaderMenu"))
                end,
            },
        },
        {
            {
                text = "Delete",
                callback = function()
                    local confirmDialog
                    -- Confirm deletion
                    confirmDialog = ButtonDialog:new({
                        title = "Are you sure you want to delete '"..self.current_fanfic.title.."'?",
                        buttons = {
                            {
                                {
                                    text = "Delete",
                                    callback = function()
                                        local success, err = util.removeFile(self.current_fanfic.path)
                                        if success then
                                            DownloadedFanfics.delete(self.current_fanfic.id)
                                            UIManager:show(
                                                InfoMessage:new({
                                                    text = "'"..self.current_fanfic.title.."' has been deleted."
                                                })
                                            )
                                            UIManager:close(confirmDialog)
                                            
                                            UIManager:broadcastEvent(Event:new("OpenAO3DownloaderMenu"))
                                        else
                                            UIManager:close(confirmDialog)
                                            logger.err("Failed to delete file:", err)
                                            UIManager:show(
                                                InfoMessage:new({
                                                    text = "Failed to delete file for '"..self.current_fanfic.title.."': "..err
                                                })
                                            )
                                        end
                                    end,
                                },
                                {
                                    text = "Cancel",
                                    callback = function()
                                        UIManager:close(confirmDialog)
                                    end,
                                },
                            },
                        },
                    })
                    UIManager:show(confirmDialog)
                    UIManager:close(button_dialog)
                end,
            },
            {
                text = "File browser",
                callback = function()
                    UIManager:close(button_dialog)
                    -- Ditto
                    UIManager:nextTick(function()
                        self:openFileBrowser()
                    end)
                end,
            },
        },
    }
    button_dialog = ButtonDialog:new{
        name = "end_document",
        title = "You've reached the end of the fic.\nWhat would you like to do?",
        title_align = "center",
        buttons = buttons,
    }
    UIManager:show(button_dialog)

end

function FanficReader:show(options)

    if not util.fileExists(options.fanfic.path) then
        UIManager:show(InfoMessage:new({
            text = "Error: File does not exist, update the fic or delete its entry",
        }))
        return
    end

    MenuStack:closeAllMenus()

    self.chapter_offset = 0
    if options.fanfic.path:sub(-5) == ".html" then
        self.chapter_offset = 2
    end

    self.current_fanfic = options.fanfic
    self.chapter_opening_at = options.chapter_opening_at

    if self.is_showing then
        -- if we're showing, just switch the document
        ReaderUI.instance:switchDocument(self.current_fanfic.path)
    else
        -- took this from opds reader
        local Event = require("ui/event")
        UIManager:broadcastEvent(Event:new("SetupShowReader"))

        ReaderUI:showReader(self.current_fanfic.path)
    end

    self.is_showing = true
end

function FanficReader:addToMainMenu(menu_items)
    local function showCommentDialog(chapter_index)
        local chapter = self.current_fanfic.chapter_data and self.current_fanfic.chapter_data[chapter_index]
        local chapter_id = chapter and chapter.id or nil
        self.input_dialog = InputDialog:new({
            title = "Type out your comment:",
            input = "",
            input_type = "text",
            allow_newline = true,
            buttons = {
                {
                    {
                        text = "Cancel",
                        id = "close",
                        callback = function()
                            UIManager:close(self.input_dialog)
                        end,
                    },
                    {
                        text = "Comment",
                        is_enter_default = true,
                        callback = function()
                            local NetworkMgr = require("ui/network/manager")

                            if not NetworkMgr:isConnected() then
                                NetworkMgr:runWhenConnected()
                                return
                            end

                            if self.input_dialog:getInputText() == "" then
                                return
                            end
                            local request_result = AO3DownloaderClient:commentOnWork(
                                self.input_dialog:getInputText(),
                                self.current_fanfic.id,
                                chapter_id
                            )
                            if request_result.success then
                                UIManager:show(InfoMessage:new({
                                    text = "Successfuly commented on work",
                                }))
                                UIManager:close(self.input_dialog)
                                return
                            end

                            UIManager:show(InfoMessage:new({
                                text = "Error: " .. request_result.error,
                            }))
                        end,
                    },
                },
            },
        })
        UIManager:show(self.input_dialog)
        self.input_dialog:onShowKeyboard()
    end

    menu_items.AO3_manage_work = {
        text = "Manage work",
        sorting_hint = "main",
        keep_menu_open = false,
        callback = function()
            local dialog
            dialog = ButtonDialog:new({
                title = T("Options for '%1'", self.current_fanfic.title),
                buttons = {
                {
                    {
                        text = self.current_fanfic.markedForLater and "Mark as read" or "Mark for later",
                        callback = function()
                            AO3Manager:toggleWorkMarkedForLater(self.current_fanfic)
                            UIManager:close(dialog)
                        end,
                    }
                    },
                    {
                        {
                            text = self.current_fanfic.subscriptionID and "Unsubscribe from work" or "Subscribe to work",
                            callback = function()
                                AO3Manager:toggleWorkSubscription(self.current_fanfic)
                                UIManager:close(dialog)
                            end,
                        }
                    },
                    {
                        {
                            text = self.current_fanfic.bookmarkID and "Edit Bookmark" or "Bookmark Work",
                            callback = function ()
                                FanficBookmarkDialog:show(self.current_fanfic)
                                UIManager:close(dialog)
                            end
                        }
                    }
                },
            })
            UIManager:show(dialog)
        end
    }
    menu_items.AO3_downloader_kudos_work = {
        text = "Give kudos to work ♥",
        sorting_hint = "main",
        keep_menu_open = true,
        callback = function ()
            self:giveKudosToWork(self.current_fanfic.id)
        end,
    }

    menu_items.AO3_downloader_comment_work = {
        text = "Comment on work",
        sorting_hint = "main",
        keep_menu_open = true,
    }

    if self.current_fanfic.chapter_data and #self.current_fanfic.chapter_data > 0 then
        local chapter_menu_options = {}
        for idx, chapter in pairs(self.current_fanfic.chapter_data) do
            local option = {
                text = chapter.name,
                callback = function()
                    showCommentDialog(idx)
                end,
                keep_menu_open = true,
            }
            table.insert(chapter_menu_options, option)
        end
        menu_items.AO3_downloader_comment_work.sub_item_table = chapter_menu_options
    else
        menu_items.AO3_downloader_comment_work.callback = function()
            showCommentDialog(nil)
        end
    end

end

function FanficReader:initializeFromReaderUI(ui)

    self.ui = ui

    if self.is_showing then
        ui.menu:registerToMainMenu(FanficReader)
    end

    ui:registerPostInitCallback(function()
        self:hookWithPriorityOntoReaderUiEvents(ui)
    end)
end

function FanficReader:onReaderReady()
    if self.is_showing then
        UIManager:nextTick(function()
            if self.chapter_opening_at then
                if self.chapter_opening_at > 0 then
                    local toc = ReaderUI.instance.document:getToc()
                    UIManager:broadcastEvent(Event:new("GotoPage", toc[self.chapter_opening_at + self.chapter_offset + 1].page))
                else
                    UIManager:broadcastEvent(Event:new("GotoPage", -(self.chapter_opening_at)))
                end
            end
        end)
    end
end

function FanficReader:hookWithPriorityOntoReaderUiEvents(ui)
    -- We need to reorder the `ReaderUI` children such that we are the first children,
    -- in order to receive events before all other widgets
    assert(ui.name == "ReaderUI", "expected to be inside ReaderUI")

    local eventListener = WidgetContainer:new({})
    eventListener.onCloseWidget = function()
        self:onReaderUiCloseWidget()
    end
    eventListener.onPageUpdate = function(__, pageno)
        self:onPageUpdate(pageno)
    end
    eventListener.onReaderReady = function()
        self:onReaderReady()
    end
    eventListener.onEndOfBook = function ()
        if self.is_showing then
            self:onEndOfFic()
        end  
    end

    table.insert(ui, 2, eventListener)
end

function FanficReader:onFinishChapter(chapter_index)
    if not self.current_fanfic.chapter_data then
        return
    end
    if self.current_fanfic.chapter_data[chapter_index].read then
        return
    end

    UIManager:show(Notification:new({
        text = "Finished chapter: " .. tostring(self.current_fanfic.chapter_data[chapter_index].name),
    }))

    -- Update fanfic chapter read status
    self.current_fanfic = DownloadedFanfics.markChapterAsRead(self.current_fanfic.id, chapter_index)
end

function FanficReader:onFinishSingleChapterWork()
    if self.current_fanfic.read then
        return
    end

    UIManager:show(Notification:new({
        text = "Finished work: " .. tostring(self.current_fanfic.title),
    }))

    self.current_fanfic = DownloadedFanfics.markWorkAsRead(self.current_fanfic.id)
end

function FanficReader:onPageUpdate(pageno)
    if self.is_showing then
        if ReaderUI.instance then
            logger.dbg(self.current_fanfic)
            local document_chapter_index = ReaderUI.instance.toc:getTocIndexByPage(pageno) - self.chapter_offset
            if #self.current_fanfic.chapter_data ~= 0 then
                if
                    document_chapter_index > 1
                    and (document_chapter_index - 1) <= #self.current_fanfic.chapter_data
                    and ReaderUI.instance.toc:isChapterEnd(pageno)
                then
                    FanficReader:onFinishChapter(document_chapter_index - 1)
                end
            else
                if document_chapter_index == 2 and ReaderUI.instance.toc:isChapterEnd(pageno) then
                    FanficReader:onFinishSingleChapterWork()
                end
            end
        end
    end
end

--- @private
function FanficReader:onReaderUiCloseWidget()
    self.is_showing = false
end

return FanficReader
