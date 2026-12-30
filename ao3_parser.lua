local T = require("ffi/util").template
local Config = require("fanfic_config")
local util = require("util")

local AO3WebParser = {}

local unescape_map = {
    ["lt"] = "<",
    ["gt"] = ">",
    ["amp"] = "&",
    ["quot"] = '"',
    ["apos"] = "'",
}

local function getAO3URL()
    return Config:readSetting("AO3_domain")
end

local function trim(str)
    return (str:gsub("^%s*(.-)%s*$", "%1"))
end

function AO3WebParser.unescapeText(str)
    local gsub = string.gsub
    return (gsub(str, "(&(#?)([%d%a]+);)", function(orig, n, s)
        if unescape_map[s] then
            return unescape_map[s]
        elseif n == "#" then -- unescape unicode
            local codepoint
            -- Determine if the code point is written as a decimal or hexadecimal number
            if string.sub(s, 1, 1) == "x" then
                codepoint = tonumber(string.sub(s, 2), 16)
            else
                codepoint = tonumber(s)
            end
            return codepoint and util.unicodeCodepointToUtf8(codepoint) or orig
        else
            return orig
        end
    end))
end

local function parseFromHTML(str)
    return AO3WebParser.unescapeText(
        trim(
            str
                :gsub("<br%s*/?>", "\n") -- Replace <br> tags with new lines
                :gsub("</p>", "\n\n") -- Add double new lines for paragraph breaks
                :gsub("<[^>]+>", "") -- Remove other HTML tags
        )
    )
end

local function collect(elements, transform)
    local out = {}
    for _, el in pairs(elements or {}) do
        local content = el:getcontent()
        if content then
            if transform then
                content = transform(content)
            end
            table.insert(out, AO3WebParser.unescapeText(content))
        end
    end
    return out
end

local function collectFrom(element, selector, transform)
    if not element then
        return {}
    end
    return collect(element:select(selector), transform)
end

local function collectTagSets(sets, selector)
    local out = {}
    for _, set in pairs(sets or {}) do
        for _, item in ipairs(collect(set:select(selector))) do
            table.insert(out, item)
        end
    end
    return out
end

local function joinText(elements, sep, transform)
    local parts = {}
    for _, el in pairs(elements or {}) do
        local content = el:getcontent()
        if content then
            if transform then
                content = transform(content)
            end
            table.insert(parts, AO3WebParser.unescapeText(content))
        end
    end
    return #parts > 0 and table.concat(parts, sep or ", ") or nil
end

local function elemText(element, default, plain)
    if not element then
        return default
    end
    local content = element:getcontent()
    if plain then
        content = content:gsub("<[^>]+>", "")
    end
    return AO3WebParser.unescapeText(content)
end

local function cleanTitle(element, default)
    if not element then
        return default
    end
    return trim(AO3WebParser.unescapeText(element:getcontent():gsub("<[^>]+>", "")))
end

local function intText(element, default)
    return element and tonumber(element:getcontent():gsub(",", ""), 10) or default
end

local function countFromLabel(element, label)
    if not element then
        return nil
    end
    local count = element:getcontent():match(label)
    return count and tonumber(count:gsub(",", ""), 10) or nil
end

local function countFromSelector(root, selector, label, index)
    local element = root:select(selector)[index or 1]
    if not element then
        return nil
    end
    return tonumber(element:getcontent():match(label .. "%s*%((%d+)%)"))
end

local function countFromHeader(root, selector, patterns)
    local element = root:select(selector)[1]
    if not element then
        return nil
    end
    local text = element:getcontent()
    for _, pattern in ipairs(patterns) do
        local count = text:match(pattern)
        if count then
            return tonumber(count:gsub(",", ""), 10)
        end
    end
    return nil
end

local function attrValue(element, attr)
    return element and element.attributes and element.attributes[attr] or nil
end

local function matchAttr(element, attr, pattern)
    local value = attrValue(element, attr)
    return value and value:match(pattern) or false
end

local function collectWorks(self, elements)
    local works = {}
    for _, element in ipairs(elements) do
        local work = self:parseWorkElement(element)
        if work then
            table.insert(works, work)
        end
    end
    return works
end

local function splitCommaList(str)
    local items = {}
    for item in str:gmatch("([^,]+)") do
        local trimmed = trim(item)
        if trimmed ~= "" then
            table.insert(items, trimmed)
        end
    end
    return table.concat(items, ", ")
end

function AO3WebParser:parseWorkSearchResults(root)
    local searchResult = { works = {} }

    searchResult.count = countFromHeader(root, "#main > h3", { "^%s*([%d,]+) Found" })
        or countFromHeader(root, "#main > h2", { "of%s*([%d,]+)%s*Works", "^%s*([%d,]+)%s*Works" })

    searchResult.works = collectWorks(self, root:select("li.work"))

    return searchResult
end

function AO3WebParser:parseSeries(root, header)
    local searchResult = { works = {} }

    local worksCountElement = root:select("dd.works")[1]
    if worksCountElement then
        local worksCount = worksCountElement:getcontent()
        if worksCount then
            searchResult.count = tonumber(worksCount:gsub(",", ""), 10)
        end
    end

    if header then
        local series_meta = {
            author = joinText(root:select('dl.series.meta.group dd a[rel="author"]')) or "",
        }

        local dts = root:select('dl.series.meta.group dt')
        local dds = root:select('dl.series.meta.group dd')
        for i, dt in pairs(dts) do
            local content = dt:getcontent()
            local value = dds[i]:getcontent()

            if content == "Series Begun:" then
                series_meta.published = value
            elseif content == "Series Updated:" then
                series_meta.updated = value
            elseif content == "Description:" then
                series_meta.summary = "Summary: \n\n" .. parseFromHTML(value)
            elseif content == "Notes:" then
                series_meta.summary = (series_meta.summary or "") .. "\n\nNotes: \n\n" .. parseFromHTML(value)
            elseif content == "Complete:" then
                series_meta.iswip = "Complete: " .. (value or "?")
            end
        end

        series_meta.title = parseFromHTML(root:select("h2.heading")[1]:getcontent())
        series_meta.is_restricted = root:select("h2.heading > img[title='Restricted']")[1] and true or false

        local series_element = root:select("dl.series")[1]
        series_meta.wordcount = elemText(series_element:select("dd.words")[1], "0")
        series_meta.bookmarks = elemText(series_element:select("dd.bookmarks")[1], "0", true)
        series_meta.id = nil
        series_meta.relationships = {}
        series_meta.characters = {}
        series_meta.warnings = {}
        series_meta.fandoms = {}
        series_meta.series = {}

        searchResult.cover_page = series_meta
    end

    searchResult.works = collectWorks(self, root:select("li.work"))

    return searchResult
end

function AO3WebParser:parseCollectionMeta(root)
    local collection_meta = {}

    local titleElement = root:select("h3.heading span.title")[1]
    collection_meta.title = trim(titleElement:getcontent())

    local meta_group = root:select(".meta.group")[1]
    collection_meta.published = meta_group:getcontent():match("%d%d%d%d%-%d%d%-%d%d")
    collection_meta.author = joinText(meta_group:select("li > a"), ", ", trim) or ""

    collection_meta.summary = table.concat(collect(root:select(".primary > blockquote.userstuff > p"), trim), "\n")
    collection_meta.language = trim(root:select("p.type")[1]:getcontent())

    local tags = collect(root:select("ul.tags li a.tag"), trim)
    collection_meta.tags = #tags > 0 and table.concat(tags, ", ") or nil

    collection_meta.is_restricted = false

    collection_meta.id = nil
    collection_meta.relationships = {}
    collection_meta.characters = {}
    collection_meta.warnings = {}
    collection_meta.fandoms = {}
    collection_meta.series = {}

    return collection_meta
end

function AO3WebParser:parseUserBookmarks(root)
    local searchResult = { works = {} }

    searchResult.count = countFromHeader(root, "#main > h2", {
        "of%s*([%d,]+)%s*Bookmarks",
        "^%s*([%d,]+)%s*Bookmark",
    })

    for _, element in ipairs(root:select("li.bookmark")) do
        -- Check if bookmark is for deleted fic, if so, set title accordingly
        local deletedElement = element:select(".message")[1]
        if deletedElement and deletedElement:getcontent():find("This has been deleted, sorry!") then
            table.insert(searchResult.works, { title = "Deleted Work", id = nil, is_deleted = true })
        else
            local work = self:parseWorkElement(element)
            if work then
                table.insert(searchResult.works, work)
            end
        end
    end

    return searchResult
end

function AO3WebParser:parseUserSeriesPage(root)
    local series_list = {}

    for _, element in ipairs(root:select("li.series")) do
        local titleElement = element:select(".heading > a")[1]
        if titleElement then
            local summaryElement = element:select(".summary")[1]
            local authorElement = element:select(".heading > a[rel='author']")[1]
            local href = titleElement.attributes.href

            local series = {
                id = tonumber(href:match("/series/(%d+)")),
                title = titleElement:getcontent(),
                author = authorElement and AO3WebParser.unescapeText(authorElement:getcontent()) or nil,
                date_posted = elemText(element:select(".datetime")[1], ""),
                fandoms = collectFrom(element, ".fandoms > a"),
                warnings = collectFrom(element, ".warnings > strong > a"),
                relationships = collectFrom(element, ".relationships > a"),
                characters = collectFrom(element, ".characters > a"),
                tags = collectFrom(element, ".freeforms > a"),
                summary = summaryElement and parseFromHTML(summaryElement:getcontent()) or nil,
                word_count = intText(element:select("dd.words")[1], 0),
                work_count = intText(element:select("dd.works")[1], 0),
                bookmark_count = intText(element:select("dd.bookmarks")[1], 0),
            }

            table.insert(series_list, series)
        end
    end

    return series_list
end

function AO3WebParser:parseUserCollectionsPage(root)
    local collection_list = {}

    for _, element in ipairs(root:select("li.collection")) do
        local titleElement = element:select(".heading > a:not([class])")[1]
        if titleElement then
            local author_parts = {}
            for _, selector in ipairs({ ".heading > a.owner", ".heading > a.mod" }) do
                local owners = joinText(element:select(selector))
                if owners then
                    table.insert(author_parts, owners)
                end
            end

            local typeElement = element:select("p.type")[1]
            local type = typeElement and trim(typeElement:getcontent())
            local summaryElement = element:select(".summary")[1]
            local summary = (type and (type .. " ") or "")
                .. (summaryElement and parseFromHTML(summaryElement:getcontent()) or "")

            local workCountElement = element:select("dd.works > a")[1]

            local collection = {
                id = titleElement.attributes.href:match("/collections/([%w_-]+)"),
                title = titleElement:getcontent(),
                author = #author_parts > 0 and table.concat(author_parts, ", ") or nil,
                date_posted = elemText(element:select(".datetime")[1], ""),
                tags = collectFrom(element, ".tags > a.tag"),
                summary = summary,
                work_count = workCountElement and tonumber(workCountElement:getcontent():gsub(",", ""), 10) or 0,
            }

            table.insert(collection_list, collection)
        end
    end

    return collection_list
end

function AO3WebParser:parseAccountHistory(root)
    return { works = collectWorks(self, root:select("li.work")) }
end

local function parseSeriesList(element, selector, pattern)
    local series = {}
    local seriesElement = element:select(selector)[1]
    if not seriesElement then
        return series
    end
    for _, position in ipairs(seriesElement:select("li")) do
        local strong = position:select("strong")[1]
        local link = position:select("a")[1]

        local part = strong and strong:getcontent()
        local title = link and link:getcontent()
        local series_id = link and link.attributes.href:match(pattern)
        if part and title and series_id then
            table.insert(series, { part = part, title = title, id = series_id })
        end
    end
    return series
end

function AO3WebParser:parseWorkElement(element)
    local titleElement = element:select("h4.heading > a")[1] or element:select("h4.heading")[1]
    if not titleElement then
        return nil
    end

    local href = titleElement.attributes.href or ""
    local summaryElement = element:select(".summary")[1]
    local languageElement = element:select("dd.language")[1]

    local work = {
        id = tonumber(href:match("/works/(%d+)")),
        title = cleanTitle(titleElement, "Unknown title"),
        rating = attrValue(element:select(".rating")[1], "title") or "N/A",
        category = attrValue(element:select(".category")[1], "title") or "N/A",
        iswip = attrValue(element:select(".iswip")[1], "title") or "N/A",
        link = getAO3URL() .. href,
        author = joinText(element:select(".heading > a[rel='author']")),
        gifted_to = joinText(element:select(".heading > a[href$='/gifts']")),
        summary = summaryElement and parseFromHTML(summaryElement:getcontent()) or "No summary available",
        tags = collectTagSets(element:select(".tags > .freeforms"), "a"),
        relationships = collectTagSets(element:select(".tags > .relationships"), "a"),
        characters = collectTagSets(element:select(".tags > .characters"), "a"),
        warnings = collectTagSets(element:select(".tags > .warnings"), "strong > a"),
        fandoms = collectFrom(element:select(".fandoms")[1], "a"),
        series = parseSeriesList(element, "ul.series", "/series/(%d+)"),
        updated = elemText(element:select(".datetime")[1], "N/A"),
        language = languageElement and AO3WebParser.unescapeText(languageElement:getcontent():gsub("%s+", "")) or "N/A",
        wordcount = elemText(element:select("dd.words")[1], "N/A"),
        chapters = elemText(element:select("dd.chapters")[1], "N/A", true),
        hits = elemText(element:select("dd.hits")[1], "0", true),
        comments = elemText(element:select("dd.comments")[1], "0", true),
        kudos = elemText(element:select("dd.kudos")[1], "0", true),
        bookmarks = elemText(element:select("dd.bookmarks")[1], "0", true),
        is_restricted = element:select("img[title='Restricted']")[1] and true or false,
    }

    return work
end

function AO3WebParser:parseTagSearchResults(root)
    local fandom_elements = root:select("li > span > a.tag")

    local fandoms = {}
    for _, element in ipairs(fandom_elements) do
        local fandom_name = element:getcontent()

        local parent_span = element.parent
        if parent_span then
            local parent_content = parent_span:getcontent()
            local uses_text = parent_content:match(".*%((%d+)%)$") -- Match the last number in parentheses

            if fandom_name and uses_text then
                table.insert(fandoms, {
                    name = AO3WebParser.unescapeText(fandom_name),
                    uses = tonumber(uses_text),
                })
            end
        end
    end

    return fandoms
end

local function parseChapterData(root)
    local chapterData = {}
    for __, option in pairs(root:select("#chapter_index > li > form > p > select > option")) do
        if option.attributes.value then
            table.insert(chapterData, { id = option.attributes.value, #chapterData + 1, name = option:getcontent() })
        end
    end

    if #chapterData == 0 then
        for _, chapter_title_element in pairs(root:select(".chapter.preface.group > h3.title")) do
            local content = chapter_title_element:getcontent()
            local chapter_title = string.match(content, "</a>:%s*(.+)") or ("Chapter " .. (#chapterData + 1))
            local chapter_id = string.match(content, "/chapters/(%d+)")
            table.insert(chapterData, {
                id = chapter_id,
                #chapterData + 1,
                name = tostring(#chapterData + 1) .. ". " .. chapter_title,
            })
        end
    end

    return chapterData
end

function AO3WebParser:parseWorkPage(root)
    local titleElement = root:select(".title")[1]
    local summaryElement = root:select(".summary > blockquote")[1]
    local seriesElement = root:select("dd.series")[1]
    local languageElement = root:select("dd.language")[1]
    local wordCountElement = root:select("dd.words")[1]

    local author = joinText(root:select("div#workskin > div.preface.group > h3.byline.heading a[rel='author']")) or ""

    local gifted_to = joinText(root:select(".associations > li > a[href$='/gifts']"))

    local series = {}
    if seriesElement then
        for _, position in ipairs(seriesElement:select("span.series > span.position")) do
            local content = position:getcontent()
            local part = content:match("^Part%s+(%d+)%s+of")
            local title = position:select("a")[1]:getcontent()
            local series_id = content:match("/series/(%d+)")
            if part and title and series_id then
                table.insert(series, { part = part, title = title, id = series_id })
            end
        end
    end

    local iswipElement = root:select("dt.status")[1]
    local iswip = iswipElement and iswipElement:getcontent():gsub(":", "") -- Remove colon
    if iswip == "Completed" then
        iswip = "Complete"
    elseif iswip == "Updated" then
        iswip = "Work in Progress"
    end

    -- Extract EPUB link
    local epub_link = nil
    for _, e in ipairs(root:select(".download > .expandable > li > a")) do
        if AO3WebParser.unescapeText(e:getcontent()):lower() == "epub" then
            epub_link = getAO3URL() .. e.attributes.href
            break
        end
    end

    local markedForLaterElement = root:select(".mark > form > button")[1]
    local markedForLater = markedForLaterElement ~= nil
        and AO3WebParser.unescapeText(markedForLaterElement:getcontent()) == "Mark as Read"

    local bookmarkNotesElement = root:select("#bookmark_notes")[1]
    local bookmarkContent = {
        notes = bookmarkNotesElement and parseFromHTML(bookmarkNotesElement:getcontent()) or "",
        tags = attrValue(root:select("#bookmark_tag_string")[1], "value") or "",
        collections = attrValue(root:select("#bookmark_collection_names")[1], "value") or "",
        private = attrValue(root:select("#bookmark_private")[1], "checked") == "checked",
        rec = attrValue(root:select("#bookmark_rec")[1], "checked") == "checked",
    }

    local ratingElement = root:select(".rating > ul > li > a")[1]
    local categoryElement = root:select(".category > ul > li > a")[1]

    local work = {
        title = cleanTitle(titleElement, "Unknown title"),
        author = author,
        gifted_to = gifted_to,
        chapterData = parseChapterData(root),
        summary = summaryElement and parseFromHTML(summaryElement:getcontent()) or "No summary available",
        tags = collectFrom(root:select(".freeform > ul")[1], "li > a"),
        relationships = collectFrom(root:select(".relationship > ul")[1], "li > a"),
        characters = collectFrom(root:select(".character > ul")[1], "li > a"),
        warnings = collectFrom(root:select(".warning > ul")[1], "li > a"),
        fandoms = collectFrom(root:select(".fandom > ul")[1], "li > a"),
        series = series,
        published = elemText(root:select("dd.published")[1], "Unknown date"),
        updated = elemText(root:select("dd.status")[1], "Unknown date"),
        wordcount = wordCountElement and wordCountElement:getcontent():gsub(",", "") or "unknown",
        chapters = elemText(root:select("dd.chapters")[1], "Unknown chapters", true),
        language = languageElement and AO3WebParser.unescapeText(languageElement:getcontent():gsub("%s+", "")) or "Unknown language",
        epub_link = epub_link or nil,
        hits = elemText(root:select("dd.hits")[1], "0", true),
        kudos = elemText(root:select("dd.kudos")[1], "0", true),
        comments = elemText(root:select("dd.comments")[1], "0", true),
        bookmarks = elemText(root:select("dd.bookmarks > a")[1], "0", true),
        rating = ratingElement and ratingElement:getcontent(),
        category = categoryElement and categoryElement:getcontent(),
        iswip = iswip,
        markedForLater = markedForLater,
        subscriptionID = matchAttr(root:select(".subscribe > form")[1], "id", "edit_subscription_(%d+)"),
        bookmarkID = matchAttr(root:select("#bookmark-form > form")[1], "action", "/bookmarks/(%d+)"),
        bookmarkContent = bookmarkContent,
    }

    return work
end

function AO3WebParser:parseUserPage(root)
    local fandom_list = {}

    for _, fandom in pairs(root:select("div #user-fandoms > ol > li")) do
        local link = fandom:select("a")[1]
        local name = AO3WebParser.unescapeText(link:getcontent())
        local count = fandom:getcontent():gsub("<a[^>]*>.-</a>", ""):match("%((%d+)%)")
        local fandom_id = link.attributes.href:match("fandom_id=(%d+)")
        if name then
            table.insert(fandom_list, { name = name, count = count and tonumber(count) or 0, id = fandom_id })
        end
    end

    local username_element = root:select("div.primary > h2.heading")[1]
    local author_full = username_element and AO3WebParser.unescapeText(username_element:getcontent())
    author_full = author_full and author_full:gsub("%s+", "") or "Unknown User"

    local username, pseud
    if string.find(author_full, "%(") and string.find(author_full, "%)") then
        username = string.match(author_full, "%((.-)%)")
        pseud = string.match(author_full, "^(.-)%s*%(")
    else
        username = author_full
        pseud = author_full
    end

    local bookmarks_selector = T("[href$='%1/bookmarks']", pseud)

    return {
        username = username,
        pseud = pseud,
        fandoms = fandom_list,
        total_pseuds = countFromSelector(root, T("a[href$='%1/pseuds']", username), "All Pseuds") or 1,
        total_works = countFromSelector(root, T("[href$='%1/works']", pseud), "Works") or 0,
        total_series = countFromSelector(root, T("[href$='%1/series']", pseud), "Series") or 0,
        -- "My Bookmarks" in the header can shadow the user's own count when logged in; fall back to the second link
        total_bookmarks = countFromSelector(root, bookmarks_selector, "Bookmarks")
            or countFromSelector(root, bookmarks_selector, "Bookmarks", 2)
            or 0,
        total_collections = countFromSelector(root, T("[href$='%1/collections']", username), "Collections") or 0,
        total_gifts = countFromSelector(root, T("[href$='%1/gifts']", username), "Gifts") or 0,
    }
end

function AO3WebParser:parseUserPseuds(root)
    local pseuds = {}

    for _, element in ipairs(root:select("li.pseud")) do
        local pseudElement = element:select("h4.heading > a")[1]
        if pseudElement then
            local pseud = {
                name = AO3WebParser.unescapeText(pseudElement:getcontent()),
                works_count = countFromLabel(element:select("h5.heading > a[href$='/works']")[1], "([%d,]+) work") or 0,
                recs_count = countFromLabel(element:select("h5.heading > a[href$='recs_only=true']")[1], "([%d,]+) rec") or 0,
            }

            table.insert(pseuds, pseud)
        end
    end

    return pseuds
end

function AO3WebParser:parseAccountPseudID(root)
    return matchAttr(root:select(".edit_pseud")[1], "id", "edit_pseud_(%d+)")
end

function AO3WebParser:parseUserSearchResults(root)
    local users = {}

    for _, element in ipairs(root:select("li.user")) do
        local usernameElements = element:select("h4.heading > a")
        if usernameElements then
            local username, pseud
            if usernameElements[2] == nil then
                username = AO3WebParser.unescapeText(usernameElements[1]:getcontent())
                pseud = username
            else
                username = AO3WebParser.unescapeText(usernameElements[2]:getcontent())
                pseud = usernameElements[1]:getcontent()
            end

            local user = {
                username = username,
                pseud = pseud,
                works_count = countFromLabel(element:select("h5.heading > a[href$='/works']")[1], "([%d,]+) works") or 0,
                bookmarks_count = countFromLabel(element:select("h5.heading > a[href$='/bookmarks']")[1], "([%d,]+) bookmarks") or 0,
            }

            table.insert(users, user)
        end
    end

    return users
end

function AO3WebParser:parseUsersWorkBookmark(root)
    local bookmark_details = {
        notes = "",
        tags = "",
        collections = "",
        private = false,
        rec = false,
    }

    local bookmarkForm = root:select("#bookmark-form > form")[1]
    if not bookmarkForm then
        return bookmark_details
    end

    local notes = bookmarkForm:select("textarea#bookmark_notes")[1]
    bookmark_details.notes = notes and parseFromHTML(notes:getcontent()) or ""

    local tags_value = attrValue(bookmarkForm:select("input#bookmark_tag_string")[1], "value")
    if tags_value then
        bookmark_details.tags = splitCommaList(tags_value)
    end

    local collections_value = attrValue(bookmarkForm:select("input#bookmark_collection_names")[1], "value")
    if collections_value then
        bookmark_details.collections = splitCommaList(collections_value)
    end

    bookmark_details.private = attrValue(bookmarkForm:select("input#bookmark_private")[1], "checked") == "checked"
    bookmark_details.rec = attrValue(bookmarkForm:select("input#bookmark_rec")[1], "checked") == "checked"

    return bookmark_details
end

return AO3WebParser
