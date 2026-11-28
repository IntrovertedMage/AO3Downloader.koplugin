local ButtonDialog = require("ui/widget/buttondialog")
local UIManager = require("ui/uimanager")
local DownloadedFanfics = require("downloaded_fanfics")
local InfoMessage = require("ui/widget/infomessage")
local Config = require("fanfic_config")
local MenuStack = require("menu_stack")
local _ = require("gettext")
local util = require("util")
local FFIUtil = require("ffi/util")
local AO3Manager = require("AO3_manager")
local CustomFilterMenu = require("custom_filter_menu")
local FanficBookmarkDialog = require("fanfic_bookmark_dialog")
local T = FFIUtil.template

local KeyValuePage = require("ui/widget/keyvaluepage")
local TextBoxWidget = require("ui/widget/textboxwidget")
local ImageWidget = require("ui/widget/imagewidget")
local TextViewer = require("ui/widget/textviewer")
local FrameContainer = require("ui/widget/container/framecontainer")
local InputContainer = require("ui/widget/container/inputcontainer")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local LineWidget = require("ui/widget/linewidget")
local Button = require("ui/widget/button")
local Size = require("ui/size")
local Font = require("ui/font")
local Device = require("device")
local Screen = Device.screen
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local Blitbuffer = require("ffi/blitbuffer")
local FanficReader = require("fanfic_reader")

local FanficBrowser = {}

-- Split a comma-separated string into a table, or return the table as-is.
-- Needed because AO3 API sometimes returns strings instead of arrays.
local function normalizeField(field)
    if type(field) == "string" then
        local result = {}
        for item in string.gmatch(field, "([^,]+)") do
            table.insert(result, util.trim(item))
        end
        return result
    elseif type(field) == "table" then
        return field
    else
        return {}
    end
end

-- Format a number with comma separators for readability (e.g. 45231 -> "45,231").
-- Strips any existing commas first because AO3 sometimes returns pre-formatted strings.
local function formatNumber(n)
    if not n then return "0" end
    local s = tostring(n):gsub(",", "")
    local result = s:reverse():gsub("(%d%d%d)", "%1,"):reverse()
    if result:sub(1, 1) == "," then
        result = result:sub(2)
    end
    return result
end

-- Wrap a widget in an InputContainer that fires callback on tap.
-- The widget must already have a size so the gesture range can be set.
local function makeTappable(widget, callback)
    local size = widget:getSize()
    local container = InputContainer:new{
        dimen = Geom:new{ w = size.w, h = size.h },
        widget,
    }
    if Device:isTouchDevice() then
        container.ges_events = {
            Tap = {
                GestureRange:new{
                    ges = "tap",
                    range = container.dimen,
                },
            },
        }
        container.onTap = function()
            callback()
            return true
        end
    end
    return container
end

local function showAuthorInfoCallback(author)
    -- Parse pseud from "pseud (username)" format if present
    local username = author
    local pseud = author
    if string.find(author, "%(") and string.find(author, "%)") then
        username = string.match(author, "%((.-)%)")
        pseud = string.match(author, "^(.-)%s*%(")
    end
    
    UIManager:scheduleIn(1, function()
        AO3Manager:showUserInfo(username, pseud)
    end)
    UIManager:show(InfoMessage:new{
        text = _("Opening Author: " .. author),
        timeout = 1,
    })
end

local function searchByTagCallback(tag)
    -- Search by tag from the card view. Uses "revised_at" (date updated)
    -- as the default sort because it matches AO3's default tag page order.
    UIManager:scheduleIn(1, function()
        local status, searchResult = AO3Manager:fetchFanficsByTag(tag, "revised_at")
        if status then
            FanficBrowser:show(searchResult)
        end
    end)
    UIManager:show(InfoMessage:new{
        text = _("Searching works by tag: " .. tag),
        timeout = 1,
    })
end

local function openSeriesCallback(series)
    -- Search by series
    UIManager:scheduleIn(1, function()
        local status, searchResult = AO3Manager:getWorksFromSeries(series.id)
        if status then
            FanficBrowser:show(searchResult)
        end
    end)
    UIManager:show(InfoMessage:new{
        text = _("Opening series: " .. series.title),
        timeout = 1,
    })
end

-- Card page widget extending KeyValuePage. Inherits the nav bar, title bar,
-- gesture handling, keyboard support, and screen refresh logic. Only the
-- content area rendering is customized to show one fanfic card per page.
local FanficCardPage = KeyValuePage:extend{}

function FanficCardPage:init()

    self.page_info_text = Button:new{
        text = "",
        hold_input = {
            title = _("Enter page number"),
            input_type = "number",
            hint_func = function()
                return T("(%1 - %2)", (self.searchResult.cover_page and 0 or 1), self.pages - (self.searchResult.cover_page and 1 or 0))
            end,
            callback = function(input)
                local page = tonumber(input) + (self.searchResult.cover_page and 1 or 0)
                if page and page >= 1 and page <= self.pages then
                    self:goToPage(page)
                end
            end,
            ok_text = _("Go to page"),
        },
        call_hold_input_on_tap = true,
        bordersize = 0,
        text_font_face = "pgfont",
        text_font_bold = false,
    }

    if self.searchResult.filter then
        self.title_bar_left_icon = "../plugins/AO3Downloader.koplugin/icons/filter-solid-full"
        self.title_bar_left_icon_tap_callback = function ()
            CustomFilterMenu:showEditor(self.searchResult.filter, function(filter) self:update(filter) end)
        end
    end

    -- Build a dummy kv_pairs array for the parent
    self.kv_pairs = {}

    -- Prevent the parent's _populateItems call during init from doing real
    -- work, since items_per_page and pages haven't been corrected yet.
    self._card_init_done = false
    KeyValuePage.init(self)
    self._card_init_done = true

    -- One fanfic per page instead of the parent's multi-row layout.
    self.items_per_page = 1
    self.pages = #self.fanfics + (self.searchResult.cover_page and 1 or 0)
    if self.searchResult.cover_page then
        self.fanfics[0] = self.searchResult.cover_page
    end

    -- The parent init computes available_height as a local. Recompute it
    -- here so buildCard knows how much vertical space the content area has.
    self.content_height = self.dimen.h
        - self.title_bar:getHeight()
        - Size.span.vertical_large
        - self.page_info:getSize().h
        - 2 * Size.line.thick

    self:_populateItems()
end

function FanficCardPage:_populateItems(selfCall)
    if not self._card_init_done then return end

    -- When at last loaded fic fetch next page if function is available and not on the last page and sanity check not in a recursive call 
    if self.show_page == self.pages and self.searchResult.fetchNextPage and self.show_page ~= (self.totalFanfics and self.totalFanfics + (self.searchResult.cover_page and 1 or 0) or nil) and not selfCall then
        UIManager:scheduleIn(1, function()
            local new_fics = self.searchResult.fetchNextPage()
            if new_fics and #new_fics > 0 then
                for _, fic in ipairs(new_fics) do
                    table.insert(self.fanfics, fic)
                end
                self.pages = #self.fanfics + (self.searchResult.cover_page and 1 or 0)
            end
            self:_populateItems(true)
        end)
    end

    self.layout = {}
    self.page_info:resetLayout()
    self.return_button:resetLayout()
    self.main_content:clear()

    local fanfic = self.fanfics[self.show_page - (self.searchResult.cover_page and 1 or 0)]
    if fanfic then
        local card = self:buildCard(fanfic)
        table.insert(self.main_content, card)
    end

    -- Nav bar update - identical to KeyValuePage._populateItems
    if self.pages > 1 then
        if self.searchResult.cover_page and self.show_page == 1 then
            self.page_info_text:setText("Description")
        else
            self.page_info_text:setText(T(_("Work %1 of %2"), self.show_page - (self.searchResult.cover_page and 1 or 0), self.pages - (self.searchResult.cover_page and 1 or 0)))
        end
        
        self.page_info_text:enable()

        self.page_info_left_chev:show()
        self.page_info_right_chev:show()
        self.page_info_first_chev:show()
        self.page_info_last_chev:show()

        self.page_info_left_chev:enableDisable(self.show_page > 1)
        self.page_info_right_chev:enableDisable(self.show_page < self.pages)
        self.page_info_first_chev:enableDisable(self.show_page > 1)
        self.page_info_last_chev:enableDisable(self.show_page < self.pages)
    else
        if self.pages < 1 then
            self.page_info_text:setText(_("No items"))
        end
        
        self.page_info_text:disableWithoutDimming()
        self.page_info_left_chev:hide()
        self.page_info_right_chev:hide()
        self.page_info_first_chev:hide()
        self.page_info_last_chev:hide()
    end

    UIManager:setDirty(self, function()
        return "ui", self.dimen
    end)
end

function FanficCardPage:update(filter)

    local status, searchResult = AO3Manager:executeSearch(filter)

    searchResult.filter = filter
    searchResult.count_suffix = self.searchResult.count_suffix
    if status then
        self.searchResult = searchResult
        self.title = (searchResult.title or "AO3 Works") .. (searchResult.count and (" | " .. searchResult.count .." " .. searchResult.count_suffix) or "")
        self.fanfics = searchResult.works
        self.totalFanfics = searchResult.count
        self.show_page = 1
        self:init()
        self:_populateItems()
    end

    return searchResult
end

-- Show a dialog listing values in buttons with callbacks. 
-- Used for authors, fandoms, relationships, and characters.
function FanficCardPage:showPickerDialog(category, values, callback)

    if callback == nil then
        callback = function(value)
            UIManager:close(self._picker_dialog)
            if category == "Series" then
                openSeriesCallback(value)
                return
            end
            searchByTagCallback(value)
        end
    end

    -- close is at the top so it is easy to use when there is so many values it goes off the screen
    local buttons = {
        { {
            text = _("Close"),
            callback = function()
                UIManager:close(self._picker_dialog)
            end,
        } }
    }

    for _, value in ipairs(values) do
        table.insert(buttons, {{
            text = value,
            callback = function()
                UIManager:close(self._picker_dialog)
                callback(value)
            end,
        }})
    end

    self._picker_dialog = ButtonDialog:new{
        title = T("Search by %1", category),
        buttons = buttons,
    }
    UIManager:show(self._picker_dialog)
end

--- Build the full card widget for a single fanfic.
-- Returns a VerticalGroup that fits within the content area established
-- by the parent KeyValuePage layout.
function FanficCardPage:buildCard(fanfic)
    local content_width = self.item_width

    local title_face = Font:getFace("tfont", 22)
    local body_face = Font:getFace("cfont", 18)
    local stats_face = Font:getFace("ffont", 18)

    -- Normalize fields that may arrive as comma-separated strings
    fanfic.fandoms = normalizeField(fanfic.fandoms)
    fanfic.warnings = normalizeField(fanfic.warnings)
    fanfic.relationships = normalizeField(fanfic.relationships)
    fanfic.characters = normalizeField(fanfic.characters)
    fanfic.tags = normalizeField(fanfic.tags)

    local used_height = 0
    local elements = {}

    local function addElement(widget)
        table.insert(elements, widget)
        used_height = used_height + widget:getSize().h
    end

    local function addSpacing(height)
        local span = VerticalSpan:new{ width = height or Size.padding.default }
        addElement(span)
    end

    -- Truncate text with ellipsis if it would overflow max_height when
    -- rendered. Uses actual TextBoxWidget measurement so DPI scaling
    -- cannot cause silent clipping. Binary searches for the longest
    -- substring that fits so the ellipsis appears near the right edge.
    local function truncateToFit(text, face, max_height, width)
        local probe = TextBoxWidget:new{ text = text, face = face, width = width or content_width }
        local actual_height = probe:getSize().h
        probe:free()
        if actual_height <= max_height then
            return text
        end
        -- Start from a proportional estimate, then binary search upward
        -- to find the longest substring that still fits with "..." appended.
        local lo = math.max(1, math.floor(#text * (max_height / actual_height)))
        local hi = #text
        while lo < hi do
            local mid = math.ceil((lo + hi) / 2)
            probe = TextBoxWidget:new{
                text = text:sub(1, mid) .. "...",
                face = face,
                width = width or content_width,
            }
            local fits = probe:getSize().h <= max_height
            probe:free()
            if fits then
                lo = mid
            else
                hi = mid - 1
            end
        end
        return text:sub(1, lo) .. "..."
    end

    local function truncateToFitLines(text, face, max_lines, width)
        width = width or content_width

        -- Determine actual single-line height using KOReader's layout.
        local probe = TextBoxWidget:new{
            text = "Ag",
            face = face,
            width = width,
        }
        local line_height = probe:getSize().h
        probe:free()

        local max_height = line_height * max_lines

        local function fits(str)
            local widget = TextBoxWidget:new{
                text = str,
                face = face,
                width = width,
            }
            local height = widget:getSize().h
            widget:free()
            return height <= max_height
        end

        if fits(text) then
            return text
        end

        -- Binary search for the longest substring that fits with "...".
        local lo = 0
        local hi = #text

        while lo < hi do
            local mid = math.ceil((lo + hi) / 2)

            if fits(text:sub(1, mid) .. "...") then
                lo = mid
            else
                hi = mid - 1
            end
        end

        return text:sub(1, lo) .. "..."
    end

    -- Build a tappable single-line text element. If the full text was
    -- truncated, tapping expands it in a TextViewer popup.
    local function addTappableField(display_text, full_text, face, height, tap_callback)
        local widget = TextBoxWidget:new{
            text = display_text,
            face = face,
            width = content_width,
            height = height,
        }
        if tap_callback then
            addElement(makeTappable(widget, tap_callback))
        elseif display_text ~= full_text then
            -- Text was truncated, tap to expand in a popup
            addElement(makeTappable(widget, function()
                UIManager:show(TextViewer:new{
                    title = _("Full text"),
                    text = full_text,
                    width = content_width,
                })
            end))
        else
            addElement(widget)
        end
    end

    -- == TITLE ==
    local title_text
    if fanfic.is_deleted then
        title_text = "DELETED WORK"
    else
        title_text = fanfic.title or "Untitled"
        if fanfic.is_restricted then
            title_text = "🔒 " .. title_text
        end
    end

    local title_width = content_width - Screen:scaleBySize(72) - Size.padding.small - Size.padding.default

    local title_widget = TextBoxWidget:new{
        text = title_text,
        face = title_face,
        width = title_width,
        bold = true,
        adjust_height = true
    }
    -- if not fanfic.is_deleted then
    --     addElement(makeTappable(title_widget, function()
    --         self:onTitleTap(fanfic)
    --     end))
    -- else
    --     addElement(title_widget)
    -- end

    -- == AUTHOR LINE ==
    local author_text = "by " .. (fanfic.author or "Anonymous")
    if fanfic.gifted_to then
        author_text = author_text .. " (Gifted to: " .. fanfic.gifted_to .. ")"
    end
    local author_widget = TextBoxWidget:new{
        text = author_text,
        face = stats_face,
        width = title_width,
    }

    local saved_parts = {}
    if DownloadedFanfics.checkIfStored(fanfic.id) then table.insert(saved_parts, "\u{f00c}") end
    if fanfic.bookmarkID then table.insert(saved_parts, fanfic.bookmarkID and "\u{f02e}") end
    if fanfic.markedForLater then table.insert(saved_parts, fanfic.markedForLater and "\u{f1da}") end
    if fanfic.subscriptionID then table.insert(saved_parts, fanfic.subscriptionID and "\u{f0f3}") end

    local title_group_widgets = {title_widget}

    if #saved_parts > 0 then
        table.insert(title_group_widgets,TextBoxWidget:new{
            text = table.concat(saved_parts, "   "),
            face = stats_face,
            width = title_width,
        })
    end

    table.insert(title_group_widgets, author_widget)
   
    local title_group_widget = makeTappable(VerticalGroup:new(title_group_widgets), function() self:onTitleTap(fanfic) end)

    -- warning serious spaghetti related to determining icons from inconsistent metadata
    local rating_paths = {
        ["Not Rated"] = "plugins/AO3Downloader.koplugin/icons/rating-notrated.png",
        ["General Audiences"] = "plugins/AO3Downloader.koplugin/icons/rating-general-audience.png",
        ["Teen And Up Audiences"] = "plugins/AO3Downloader.koplugin/icons/rating-teen.png",
        ["Mature"] = "plugins/AO3Downloader.koplugin/icons/rating-mature.png",
        ["Explicit"] = "plugins/AO3Downloader.koplugin/icons/rating-explicit.png",
    }

    local warning_paths = {
        ["Creator Chose Not To Use Archive Warnings"] = "plugins/AO3Downloader.koplugin/icons/warning-chosenotto.png",
        ["External Work"] = "plugins/AO3Downloader.koplugin/icons/warning-external-work.png",
        ["No Archive Warnings Apply"] = "plugins/AO3Downloader.koplugin/icons/warning-no.png",
        ["Yes"] = "plugins/AO3Downloader.koplugin/icons/warning-yes.png",
    }

    local complete_paths = {
        ["Complete"] = "plugins/AO3Downloader.koplugin/icons/complete-yes.png",
        ["Complete Work"] = "plugins/AO3Downloader.koplugin/icons/complete-yes.png",
        ["Work in Progress"] = "plugins/AO3Downloader.koplugin/icons/complete-no.png",
        ["N/A"] = "plugins/AO3Downloader.koplugin/icons/warning-no.png"
    }

    local category_paths = {
        ["f/m"] = "plugins/AO3Downloader.koplugin/icons/category-het.png",
        ["m/f"] = "plugins/AO3Downloader.koplugin/icons/category-het.png",
        ["het"] = "plugins/AO3Downloader.koplugin/icons/category-het.png",
        ["m/m"] = "plugins/AO3Downloader.koplugin/icons/category-slash.png",
        ["slash"] = "plugins/AO3Downloader.koplugin/icons/category-slash.png",
        ["f/f"] = "plugins/AO3Downloader.koplugin/icons/category-femslash.png",
        ["femslash"] = "plugins/AO3Downloader.koplugin/icons/category-femslash.png",
        ["gen"] = "plugins/AO3Downloader.koplugin/icons/category-gen.png",
        ["multi"] = "plugins/AO3Downloader.koplugin/icons/category-multi.png",
        ["other"] = "plugins/AO3Downloader.koplugin/icons/category-other.png",
        ["none"] = "plugins/AO3Downloader.koplugin/icons/category-none.png",
        ["N/A"] = "plugins/AO3Downloader.koplugin/icons/category-none.png",
    }

    -- Icons, title, author and saved status
    addElement(HorizontalGroup:new {
        align = "top",
        VerticalGroup:new {
            VerticalSpan:new { width = Size.padding.default },
            ImageWidget:new {
                file = rating_paths[fanfic.rating or "Not Rated"],
                width = Screen:scaleBySize(36),
                height = Screen:scaleBySize(36),
                image_disposable = false
            },
            VerticalSpan:new { width = Size.padding.small },
            ImageWidget:new {
                file = (#fanfic.warnings > 0) and (warning_paths[fanfic.warnings[1]] or warning_paths["Yes"]) or (warning_paths["No Archive Warnings Apply"]),
                width = Screen:scaleBySize(36),
                height = Screen:scaleBySize(36),
                image_disposable = false
            },
            VerticalSpan:new { width = Size.padding.default},
        },
        HorizontalSpan:new { width = Size.padding.small },
        VerticalGroup:new {
            VerticalSpan:new { width = Size.padding.default},
            ImageWidget:new {
                file = fanfic.category and (category_paths[fanfic.category:lower()] or category_paths["other"]) or category_paths["none"],
                width = Screen:scaleBySize(36),
                height = Screen:scaleBySize(36),
                image_disposable = false
            },
            VerticalSpan:new { width = Size.padding.small },
            ImageWidget:new {
                file = complete_paths[fanfic.iswip] or complete_paths["N/A"],
                width = Screen:scaleBySize(36),
                height = Screen:scaleBySize(36),
                image_disposable = false
            },
            VerticalSpan:new { width = Size.padding.default},
        },
        HorizontalSpan:new { width = Size.padding.default },
        title_group_widget
    })

    addSpacing(Size.padding.small)
    addElement(LineWidget:new{
        dimen = Geom:new{ w = content_width, h = Size.line.medium },
        background = Blitbuffer.COLOR_DARK_GRAY,
    })
    addSpacing(Size.padding.small)

    if not fanfic.is_deleted then

        local document_parts = {}

        if fanfic.language then
            table.insert(document_parts, fanfic.language)
        end

        if fanfic.wordcount then
            table.insert(document_parts, "Words: " .. formatNumber(fanfic.wordcount))
        end
        if fanfic.chapters then
            table.insert(document_parts, "Chapters: " .. fanfic.chapters)
        end

        -- table.insert(document_parts, fanfic.iswip or "Unknown")
        addElement(TextBoxWidget:new{
            text = table.concat(document_parts, "   "),
            face = stats_face,
            width = content_width,
        })

        local engagement_parts = {}

        if fanfic.comments then table.insert(engagement_parts, "\u{f0e6} " .. formatNumber(fanfic.comments)) end
        if fanfic.kudos then table.insert(engagement_parts, "\u{f08a} " .. formatNumber(fanfic.kudos)) end

        if fanfic.bookmarks then table.insert(engagement_parts, "\u{f097} " .. formatNumber(fanfic.bookmarks)) end
        if fanfic.hits then table.insert(engagement_parts, "\u{f080}  " .. formatNumber(fanfic.hits)) end

        if fanfic.updated and fanfic.updated ~= "Unknown date" then
            table.insert(engagement_parts, "\u{f040} " .. fanfic.updated)
        elseif fanfic.published then
            table.insert(engagement_parts, "\u{f093} " .. fanfic.published)
        end
        
        if #engagement_parts > 0 then
            addElement(TextBoxWidget:new{
                text = table.concat(engagement_parts, "   "),
                face = stats_face,
                width = content_width,
            })
        end

        -- == SEPARATOR ==
        addSpacing(Size.padding.small)
        addElement(LineWidget:new{
            dimen = Geom:new{ w = content_width, h = Size.line.medium },
            background = Blitbuffer.COLOR_DARK_GRAY,
        })
        addSpacing(Size.padding.small)

        -- == TAG SECTIONS ==
        -- Measure one line height for truncation constraints.
        local tag_line_height = TextBoxWidget:new{
            text = "X",
            face = stats_face,
            width = content_width,
        }:getSize().h

        local tag_section_widget = VerticalGroup:new{}

        -- Fandom
        if #fanfic.fandoms > 0 then 
            local fandom_full = table.concat(fanfic.fandoms, ", ")
            local fandom_display = truncateToFitLines(fandom_full, stats_face, 3, content_width)
            table.insert(tag_section_widget, TextBoxWidget:new{
                text = fandom_display,
                face = stats_face,
                width = content_width,
            })
        end

        -- Warnings
        if #fanfic.warnings > 0  then
            local warnings_full = table.concat(fanfic.warnings, ", ")
            local warnings_display = truncateToFitLines(warnings_full, stats_face, 3, content_width)
            table.insert(tag_section_widget, TextBoxWidget:new{
                text = warnings_display,
                face = stats_face,
                width = content_width,
            })
        end

        -- Relationships
        if fanfic.category or #fanfic.relationships > 0 then
            local rel_full = ""
            if fanfic.category and fanfic.category ~= "" then
                rel_full = rel_full .. "(" .. fanfic.category .. ") "
            end
            rel_full = rel_full .. (#fanfic.relationships > 0 and table.concat(fanfic.relationships, ", ") or "")
            local rel_display = truncateToFitLines(rel_full, stats_face, 3, content_width)
            table.insert(tag_section_widget, TextBoxWidget:new{
                text = rel_display,
                face = stats_face,
                width = content_width,
            })
        end 

        -- Characters
        if #fanfic.characters > 0 then
            local char_full = table.concat(fanfic.characters, ", ")
            local char_display = truncateToFitLines(char_full, stats_face, 3, content_width)
            table.insert(tag_section_widget, TextBoxWidget:new{
                text = char_display,
                face = stats_face,
                width = content_width,
            })
        end

        -- Tags
        if #fanfic.tags > 0 then
            local tags_full = table.concat(fanfic.tags, ", ")
            local tags_display = truncateToFitLines(tags_full, stats_face, 3, content_width)
            table.insert(tag_section_widget, TextBoxWidget:new{
                text = tags_display,
                face = stats_face,
                width = content_width,
            })
        end

        -- Series
        if fanfic.series and #fanfic.series > 0 then
            local parts = {}
            for _, s in ipairs(fanfic.series) do
                table.insert(parts, ("Part %s of %s"):format(s.part, s.title))
            end
            local series_full = table.concat(parts, ", ")
            local series_display = truncateToFit(series_full, stats_face, tag_line_height)
            table.insert(tag_section_widget, TextBoxWidget:new{
                text = series_display,
                face = stats_face,
                width = content_width,
            })
        end

        addElement(makeTappable(tag_section_widget,function()
            self:onTagTap(fanfic)
        end))

        -- Subcollections in a collection
        if fanfic.subcollections then
            local full = fanfic.subcollections
            local display = truncateToFit(full, stats_face, tag_line_height)
            local callback = function()
                    -- todo open the collections list here
            end
            addTappableField(display, full, stats_face, tag_line_height,callback)
        end

        -- Parent collection to a subcollection
        if fanfic.parent_collection then
            local series_full = "Parent Collection: "..fanfic.parent_collection
            local series_display = truncateToFit(series_full, stats_face, tag_line_height)
            local collection_callback = function()
                UIManager:scheduleIn(1, function()
                    local status, searchResult = AO3Manager:getWorksFromCollection(fanfic.parent_collection)
                    if not status then
                        return
                    end
                    FanficBrowser:show(searchResult)
                end)
                UIManager:show(InfoMessage:new{
                    text = _("Opening Parent Collection: " .. fanfic.parent_collection),
                    timeout = 1,
                })
            end
            addTappableField(series_display, series_full, stats_face, tag_line_height,collection_callback)
        end

        -- Fandoms in a collection
        if fanfic.fandom_count then
            local full = fanfic.fandom_count
            local display = truncateToFit(full, stats_face, tag_line_height)
            local callback = function()
                    -- todo maybe open the fandoms list here
            end
            addTappableField(display, full, stats_face, tag_line_height,callback)
        end

        -- Bookmarked items in a collection
        if fanfic.bookmarked_items then
            local series_full = fanfic.bookmarked_items
            local series_display = truncateToFit(series_full, stats_face, tag_line_height)

            local callback = function()
                UIManager:scheduleIn(1, function()
                    local status, searchResult = AO3Manager:getBookmarksFromCollection(self.searchResult.filter.collection_id)
                    if not status then
                        return
                    end
                    FanficBrowser:show(searchResult)
                end)
                UIManager:show(InfoMessage:new {
                    text = _("Opening Collection Bookmarks: "),
                    timeout = 1,
                })
            end
            addTappableField(series_display, series_full, stats_face, tag_line_height, callback)
        end

        -- == SEPARATOR before summary ==
        addSpacing(Size.padding.small)
        addElement(LineWidget:new{
            dimen = Geom:new{ w = content_width, h = Size.line.medium },
            background = Blitbuffer.COLOR_DARK_GRAY,
        })
        addSpacing(Size.padding.small)
    end

    -- == SUMMARY ==
    -- Gets all remaining vertical space after the elements above.
    local available_for_summary = self.content_height - used_height
    if available_for_summary < Screen:scaleBySize(60) then
        available_for_summary = Screen:scaleBySize(60)
    end

    local raw_summary = fanfic.summary or "No summary available"
    local summary_display = truncateToFit(raw_summary, body_face, available_for_summary)

    -- Tap to expand in a popup if the summary was truncated
    addTappableField(summary_display, raw_summary, body_face, available_for_summary)

    local card_content = VerticalGroup:new{ align = "left" }
    for _, elem in ipairs(elements) do
        table.insert(card_content, elem)
    end

    return FrameContainer:new{
        bordersize = 0,
        radius = 0,
        padding = 0,
        padding_top = -Size.padding.large,
        margin = 0,
        card_content,
    }
end

-- Actions when tapping the title area to the right of the icons
--   Download or Update / Open
--   Go to author / authors
--   Bookmark / Mark for later
--   Calcel / Subscribe
function FanficCardPage:onTitleTap(fanfic)
    if fanfic.id == nil then
        return
    end
    local downloaded = DownloadedFanfics.checkIfStored(fanfic.id)
    local dialog
    dialog = ButtonDialog:new {
        title = T("Actions for: %1 by %2", fanfic.title, fanfic.author or "Anonymous"),
        buttons = {
            downloaded and {
                {
                    text = _("Update"),
                    callback = function()
                        UIManager:close(dialog)
                        UIManager:scheduleIn(1, function()
                            AO3Manager:UpdateFanfic(downloaded)
                        end)
                        UIManager:show(InfoMessage:new {
                            text = _("Downloading work may take some time."),
                            timeout = 1,
                        })
                    end,
                },
                {
                    text = _("Open"),
                    callback = function()
                        UIManager:close(dialog)
                        FanficReader:show({
                            fanfic = downloaded,
                            chapter_opening_at = nil,
                        })
                    end,
                },
            } or {
                {
                    text = "Download",
                    callback = function()
                        if Config:readSetting("show_adult_warning")
                            and (fanfic.rating == "Explicit" or fanfic.rating == "Mature" or fanfic.rating == "Not Rated")
                        then
                            local warningDialog
                            warningDialog = ButtonDialog:new({
                                title =
                                "This work could have adult content. If you continue, you have agreed that you are willing to see such content",
                                buttons = {
                                    {
                                        {
                                            text = "Cancel",
                                            callback = function()
                                                UIManager:close(warningDialog)
                                            end,
                                        },
                                        {
                                            text = "Download",
                                            callback = function()
                                                UIManager:close(warningDialog)
                                                AO3Manager:DownloadFanfic(fanfic.id)
                                            end,
                                        },
                                    },
                                },
                            })
                            UIManager:show(warningDialog)
                        else
                            AO3Manager:DownloadFanfic(fanfic.id)
                        end
                    end,
                }
            },
            {
                {
                    text = fanfic.bookmarkID and "Edit Bookmark" or "Bookmark Work",
                    callback = function ()
                        UIManager:close(dialog)
                        FanficBookmarkDialog:show(fanfic)
                        self:_populateItems(true)
                    end
                },
                {
                    text = fanfic.markedForLater and "Mark as read" or "Mark for later",
                    callback = function ()
                        UIManager:close(dialog)
                        AO3Manager:toggleWorkMarkedForLater(fanfic)
                        self:_populateItems(true)
                    end
                }
            },
            {
                {
                    text="View Author",
                    callback = function ()
                        self:onAuthorTap(fanfic)
                        UIManager:close(dialog)
                    end
                },
                {
                    text=fanfic.subscriptionID and "Unsubscribe" or "Subscribe",
                    callback = function ()
                        UIManager:close(dialog)
                        AO3Manager:toggleWorkSubscription(fanfic)
                        self:_populateItems(true)
                    end
                }
            },
            {
                {
                    text="Cancel",
                    callback = function ()
                        UIManager:close(dialog)
                    end
                },
                {
                    text="Delete",
                    callback = function ()
                        UIManager:close(dialog)
                    end
                }
            }
        },
    }
    UIManager:show(dialog)
end

function FanficCardPage:onTagTap(fanfic)

    local everythingText = ((fanfic.category and fanfic.category ~= "") and ("(" .. fanfic.category .. ")") or "")
        .. " " .. table.concat(fanfic.warnings, ", ") 
        .. ", " .. table.concat(fanfic.relationships, ", ") 
        .. ", " .. table.concat(fanfic.characters, ", ")
        .. ", " .. table.concat(fanfic.tags, ", ")

    local tagTextViewer 
    tagTextViewer = TextViewer:new{
        title = "All Tags",
        text = everythingText,
        buttons_table = {{
            {
                text = _("Character"),
                callback = function()
                    UIManager:close(tagTextViewer)
                    self:showPickerDialog("Character",fanfic.characters)
                end,
            },
            {
                text = _("Relationship"),
                callback = function()
                    UIManager:close(tagTextViewer)
                    self:showPickerDialog("Relationship",fanfic.relationships)
                end,
            },
            {
                text = _("Freeform"),
                callback = function()
                    UIManager:close(tagTextViewer)
                    self:showPickerDialog("Freeform",fanfic.tags)
                end,
            },
        },{
            {
                text = _("Fandom"),
                callback = function()
                    UIManager:close(tagTextViewer)
                    self:showPickerDialog("Fandom",fanfic.fandoms)
                end,
            },
            {
                text = _("Series"),
                callback = function()
                    UIManager:close(tagTextViewer)
                    self:showPickerDialog("Series",fanfic.series)
                end,
            },
            {
                text = _("Close"),
                callback = function()
                    UIManager:close(tagTextViewer)
                end,
            },
        }}
    }
    UIManager:show(tagTextViewer)
end

-- Show author profile, handle multiple authors / giftee with the picker dialog
function FanficCardPage:onAuthorTap(fanfic)
    local people = {}
    if fanfic.author then
        for author in string.gmatch(fanfic.author, "([^,]+)") do
            table.insert(people, util.trim(author))
        end
    end
    if fanfic.gifted_to then
        for giftee in string.gmatch(fanfic.gifted_to, "([^,]+)") do
            table.insert(people, util.trim(giftee) .. " (Giftee)")
        end
    end

    if #people == 1 then
        showAuthorInfoCallback(people[1])
    elseif #people > 1 then
        self:showPickerDialog(
            "Author",
            people,
            function(selected)
                -- Strip " (Giftee)" suffix before looking up
                local name = selected:gsub(" %(Giftee%)$", "")
                showAuthorInfoCallback(name)
            end
        )
    end
end

--- Main entry point - called by main.lua and fanfic_menu.lua
function FanficBrowser:show(searchResult)
    
    local title = (searchResult.title or "AO3 Works") .. (searchResult.count and (" | " .. searchResult.count .. " " .. (searchResult.count_suffix or "")) or "")

    local browse_window = FanficCardPage:new{
        title = title,
        fanfics = searchResult.works,
        totalFanfics = searchResult.count,
        searchResult = searchResult
    }

    -- Assigned after construction so the closure captures the populated
    -- local rather than a nil upvalue from inside the constructor table.
    browse_window.close_callback = function()
        MenuStack.menu_stack[browse_window] = nil
    end

    MenuStack.menu_stack[browse_window] = true
    UIManager:show(browse_window)
end

return FanficBrowser
