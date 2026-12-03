local BD = require("ui/bidi")
local ConfirmBox = require("ui/widget/confirmbox")
local InfoMessage = require("ui/widget/infomessage")
local UIManager = require("ui/uimanager")
local T = require("ffi/util").template
local _ = require("gettext")
local util = require("util")
local AO3DownloaderClient = require("AO3_downloader_client")
local Cancellable = require("cancellable")
local Config = require("fanfic_config")
local DownloadedFanfics = require("downloaded_fanfics")
local FanficReader = require("fanfic_reader")
local MenuStack = require("menu_stack")
local KVWindow = require("kv_window")
local UIResult = require("ui_result")

local unwrap = UIResult.unwrap

local FanficActions = {}

function FanficActions.generateFileName(metadata)
    local template = Config:readSetting("filename_template", "%I")
    local function sanitize(value)
        return util.getSafeFilename(tostring(value or ""))
    end

    local replace = {
        ["%I"] = sanitize(metadata.id),
        ["%T"] = sanitize(metadata.title):gsub("%s+", "_"),
        ["%A"] = sanitize(metadata.author):gsub("%s+", "_"),
    }
    return sanitize((template:gsub("(%%%a)", replace)))
end

function FanficActions.openReader(fanfic_path, current_fanfic, start_chapter)
    MenuStack.closeAll()
    FanficReader:show({
        fanfic_path = fanfic_path,
        current_fanfic = current_fanfic,
        chapter_opening_at = start_chapter,
    })
end

function FanficActions.browse(text, fetchPage, total)
    Cancellable.run(text, function()
        local pager = KVWindow.pager(fetchPage)
        if pager then
            -- required here: the browser requires this module
            require("fanficbrowser"):show(pager, pager.items.total or total)
        end
    end)
end

local function fetchWorkMetadata(id)
    local metadata = unwrap(AO3DownloaderClient:getWorkMetadata(id))
    if metadata and not metadata.epub_link then
        UIResult.showError("EPUB link not found for this work")
        return
    end
    return metadata
end

local function saveWork(fanfic, metadata)
    if not unwrap(AO3DownloaderClient:downloadEpub(metadata.epub_link, fanfic.path)) then
        return false
    end
    DownloadedFanfics.storeDownload(fanfic, metadata)
    return true
end

FanficActions.downloadWork = Cancellable.wrap(_("Downloading work…"), function(id, onSaved)
    local metadata = fetchWorkMetadata(id)
    if not metadata then
        return
    end

    local fanfic = {
        id = id,
        path = Config:readSetting("fanfic_folder_path") .. "/" .. FanficActions.generateFileName(metadata) .. ".epub",
    }
    if not saveWork(fanfic, metadata) then
        return
    end
    if onSaved then
        onSaved()
    end

    UIManager:show(ConfirmBox:new{
        text = T(_("File saved to:\n%1\nWould you like to read the downloaded work now?"), BD.filepath(fanfic.path)),
        ok_text = _("Read now"),
        ok_callback = function()
            FanficActions.openReader(fanfic.path, fanfic)
        end,
    })
end)

FanficActions.updateWork = Cancellable.wrap(_("Downloading work…"), function(fanfic)
    local metadata = fetchWorkMetadata(fanfic.id)
    if not metadata or not saveWork(fanfic, metadata) then
        return
    end

    UIManager:show(InfoMessage:new{
        text = T(_("Fanfic '%1' has been updated successfully."), fanfic.title),
    })
end)

FanficActions.showUser = Cancellable.wrap(_("Loading profile…"), function(username, pseud)
    local user_data = unwrap(AO3DownloaderClient:getUserData(username, pseud))
    if user_data then
        -- required here: the user browser requires this module
        require("AO3_user_browser"):show(user_data)
    end
end)

return FanficActions
