local logger = require("logger")
local T = require("ffi/util").template
local Config = require("fanfic_config")
local AO3WebParser = require("ao3_parser")
local HTTP = require("ao3_http")
local json = require("rapidjson")
local socket_url = require("socket.url")
local htmlparser = require("htmlparser")
htmlparser_looplimit = 1000000000

local function getAO3URL()
    return Config:readSetting("AO3_domain")
end

local AO3DownloaderClient = {}

local function urlEncode(value)
    return (tostring(value):gsub("[^%w%-%.%_%~]", function(c)
        return string.format("%%%02X", string.byte(c))
    end))
end

local function encodeForm(params)
    local parts = {}
    for key, value in pairs(params) do
        local encoded = urlEncode(value):gsub("%%20", "+")
        parts[#parts + 1] = urlEncode(key) .. "=" .. encoded
    end
    return table.concat(parts, "&")
end

function AO3DownloaderClient:requestAO3Token()
    logger.dbg("AO3Downloader.koplugin: Requesting AO3 token...")
    local tokenRequestURL = getAO3URL() .. "/token_dispenser.json"

    local headers = {
        ["Accept"] = "application/json, text/javascript, */*; q=0.01",
    }

    local request_result, body = HTTP.get(tokenRequestURL, { headers = headers })

    if not request_result.success then
        return {
            success = false,
            error = T("Failed to request AO3 token. Status: %1", request_result.error or request_result.status or "unknown error"),
        }
    end

    local token_data = json.decode(body)

    if type(token_data) ~= "table" then
        return {
            success = false,
            error = T("Failed to parse AO3 token response."),
        }
    end

    if type(token_data.token) == "string" and token_data.token ~= "" then
        return {
            success = true,
            token = token_data.token,
        }
    else
        return {
            success = false,
            error = T("AO3 token not found in response."),
        }
    end
end

function AO3DownloaderClient:startLoggedInSession(username, password)
    local homepage_url = getAO3URL()

    local request_result = HTTP.get(homepage_url)

    if not request_result.success then
        return {
            success = false,
            error = T("Failed to access AO3 homepage. Status: %1", request_result.error or request_result.status or "unknown error"),
        }
    end

    local ao3_token = self:requestAO3Token()

    if not ao3_token.success then
        return {
            success = false,
            error = T("Failed to retrieve AO3 token: %1", ao3_token.error or "unknown error"),
        }
    end

    local headers = {
        ["Content-Type"] = "application/x-www-form-urlencoded",
    }

    local form_data = encodeForm({
        ["authenticity_token"] = ao3_token.token,
        ["user[login]"] = username,
        ["user[password]"] = password,
        ["commit"] = "Log In",
    })

    request_result = HTTP.post(homepage_url .. "/users/login", form_data, { headers = headers })

    if not request_result.success or request_result.status ~= 302 then
        return {
            success = false,
            error = T("Login failed. Status: %1", request_result.error or request_result.status or "unknown error"),
        }
    end

    local location = request_result.response_headers and request_result.response_headers.location
    local redirect_url = socket_url.absolute(homepage_url, location or homepage_url)

    local redirect_result, body_content = HTTP.get(redirect_url)

    if not redirect_result.success then
        return {
            success = false,
            error = T("Failed to complete login redirect. Status: %1", redirect_result.status or "unknown error"),
        }
    end

    if body_content:find('<body[^>]*class="[^"]*logged%-in[^"]*"') then
        return {
            success = true,
        }
    else
        return {
            success = false,
            error = T("Login failed. Please check your credentials."),
        }
    end
end

function AO3DownloaderClient:endLoggedInSession()
    logger.dbg("AO3Downloader.koplugin: Ending logged-in AO3 session...")
    local authenticity_token = self:requestAO3Token()

    if not authenticity_token.success then
        return {
            success = false,
            error = T("Failed to retrieve AO3 token for logout: %1", authenticity_token.error or "unknown error"),
        }
    end

    local logout_url = T("%1/users/logout", getAO3URL())

    local headers = {
        ["Content-Type"] = "application/x-www-form-urlencoded",
    }

    local form_data = encodeForm({
        ["_method"] = "delete",
        ["authenticity_token"] = authenticity_token.token,
    })

    local request_result = HTTP.post(logout_url, form_data, { headers = headers })

    if not request_result.success or request_result.status ~= 302 then
        return {
            success = false,
            error = T("Failed to perform logout request. Status: %1", request_result.error or request_result.status or "unknown error"),
        }
    end

    local location = request_result.response_headers and request_result.response_headers.location
    local redirect_url = socket_url.absolute(logout_url, location or getAO3URL())

    local redirect_result, body_content = HTTP.get(redirect_url)
    if not redirect_result.success then
        return {
            success = false,
            error = T("Failed to complete logout redirect. Status: %1", redirect_result.status or "unknown error"),
        }
    end

    if body_content:find('<body[^>]*class="[^"]*logged%-out[^"]*"') then
        return {
            success = true,
        }
    else
        return {
            success = false,
            error = T("Logout may have failed; still appears to be logged in."),
        }
    end
end

function AO3DownloaderClient:GetSessionStatus()
    logger.dbg("AO3Downloader.koplugin: Checking AO3 session status...")
    local homepage_url = getAO3URL()

    local request_result, body_content = HTTP.get(homepage_url)

    if not request_result.success then
        return {
            success = false,
            error = T("Failed to access AO3 homepage. Status: %1", request_result.error or request_result.status or "unknown error"),
        }
    end

    local root = htmlparser.parse(body_content)

    local is_logged_in = #root:select('body.logged-in') > 0

    if is_logged_in then
        local usernames_select = root:select('a[href^="/users/"]')

        -- Filter out any links that do not match the expected "/users/username" pattern
        for index = #usernames_select, 1, -1 do
            local href = usernames_select[index].attributes and usernames_select[index].attributes.href
            if not href or not href:match('^/users/[^/]+$') then
                table.remove(usernames_select, index)
            end
        end

        if  #usernames_select == 0 then
            return {
                session_exists = true,
                success = false,
                error = T("Failed to parse username from AO3 homepage."),
            }
        end

        -- parse username from "/users/username" href
        local username = usernames_select[1].attributes.href:match("/users/([^/]+)")

        return {
            session_exists = true,
            logged_in = true,
            username = username,
            success = true,
        }
    else
        return {
            session_exists = true,
            logged_in = false,
            username = nil,
            success = true,
        }

    end
end

function AO3DownloaderClient:getWorkMetadata(work_id)
    logger.dbg("AO3Downloader.koplugin: Fetching metadata for work ID: " .. tostring(work_id))
    local url = T("%1/works/%2", getAO3URL(), work_id)

    local request_result, body = HTTP.get(url, { cookies = {["view_adult"] = "true" } })

    if not request_result.success then
        return {
            success = false,
            error = T("Failed to fetch work metadata. Status: %1", request_result.error or request_result.status or "unknown error");
        }
    end

    local html_root = htmlparser.parse(body)

    local work_metadata = AO3WebParser:parseWorkPage(html_root);
    work_metadata.id = work_id

    return {
        success = true,
        work_metadata = work_metadata,
    }

end

local function hasZipDirectory(filepath)
    local file = io.open(filepath, "rb")
    if not file then
        return false
    end
    local signature = file:read(4)
    local size = file:seek("end")
    local tail
    if signature == "PK\003\004" and size and file:seek("set", math.max(0, size - 65557)) then
        tail = file:read("*a")
    end
    file:close()
    if not tail then
        return false
    end

    -- Libarchive can read local ZIP entries even when the central directory was truncated.
    local footer = tail:find("PK\005\006", 1, true)
    while footer and footer + 21 <= #tail do
        local low, high = tail:byte(footer + 20, footer + 21)
        if footer + 21 + low + high * 256 == #tail then
            return true
        end
        footer = tail:find("PK\005\006", footer + 1, true)
    end
    return false
end

local function isEpub(filepath)
    if not hasZipDirectory(filepath) then
        return false
    end
    local archive = require("ffi/archiver").Reader:new()
    if not archive:open(filepath) then
        return false
    end

    local mimetype, container
    for entry in archive:iterate() do
        if entry.mode == "file" and entry.path == "mimetype" and entry.size == 20 then
            mimetype = archive:extractToMemory(entry.path)
        elseif entry.mode == "file" and entry.path == "META-INF/container.xml" and entry.size <= 65536 then
            container = archive:extractToMemory(entry.path)
        end
    end

    local valid = false
    if not archive.err and mimetype == "application/epub+zip" and container then
        local rootfile = container:match("<rootfile(%s[^>]*)>")
            or container:match("<[%w_%-%.]+:rootfile(%s[^>]*)>")
        local _, package_path
        if rootfile then
            _, package_path = rootfile:match("%sfull%-path%s*=%s*([\"'])(.-)%1")
        end
        local package_entry = package_path and archive:seek(AO3WebParser.unescapeText(package_path))
        valid = package_entry and package_entry.mode == "file" and package_entry.size > 0
    end
    archive:close()
    return valid
end

function AO3DownloaderClient:downloadEpub(download_link, filepath)
    if not download_link or not download_link:match("^https://") then
        return {
            success = false,
            error = T("Invalid or missing HTTPS URL for EPUB download: %1", tostring(download_link)),
        }
    end

    local part_path = filepath .. ".part"
    local result = HTTP.get(download_link, {
        headers = { ["Accept"] = "application/epub+zip" },
        filepath = part_path,
    })
    if not result.success then
        return {
            success = false,
            error = T("Failed to download EPUB. Status: %1", result.error or result.status or "unknown error"),
        }
    end

    local checked, valid = pcall(isEpub, part_path)
    if not checked or not valid then
        os.remove(part_path)
        return {
            success = false,
            error = "Downloaded file is not a complete EPUB.",
        }
    end

    local renamed, err = os.rename(part_path, filepath)
    if not renamed then
        os.remove(part_path)
        return {
            success = false,
            error = T("Failed to save EPUB. Error: %1", err),
        }
    end

    return {
        success = true,
        filepath = filepath,
    }
end

function AO3DownloaderClient:searchByFilter(filter, page_no)
    local page = page_no or 1 -- Default to the first page if no page is specified
    logger.dbg("AO3Downloader.koplugin: Executing work search by parameters. Page no: " .. tostring(page_no))

    local searchURL = getAO3URL()

    local parameters
    if filter.type == "works" then
        parameters = {
            ["work_search[complete]"] = filter.completion_status or nil,
            ["work_search[crossover]"] = filter.crossovers or nil,
            ["work_search[single_chapter]"] = filter.single_chapter or nil,
            ["work_search[word_count]"] = filter.word_count or nil,
            ["work_search[language_id]"] = filter.language_id or nil,
            ["work_search[date_from]"] = filter.date_from or nil,
            ["work_search[date_to]"] = filter.date_to or nil,
            ["work_search[fandom_names]"] = filter.fandom_names and table.concat(filter.fandom_names, ",") or nil,
            ["work_search[rating_ids]"] = filter.rating or nil,
            ["work_search[archive_warning_ids][]"] = filter.warnings or nil,
            ["exclude_work_search[archive_warning_ids][]"] = filter.exclude_warnings or nil,
            ["work_search[category_ids][]"] = filter.categories or nil,
            ["exclude_work_search[category_ids][]"] = filter.exclude_categories or nil,
            ["work_search[character_names]"] = filter.characters and table.concat(filter.characters, ",") or nil,
            ["work_search[relationship_names]"] = filter.relationships and table.concat(filter.relationships, ",") or nil,
            ["work_search[freeform_names]"] = filter.additional_tags and table.concat(filter.additional_tags, ",") or nil,
            ["work_search[hits]"] = filter.hits or nil,
            ["work_search[kudos_count]"] = filter.kudos or nil,
            ["work_search[comments_count]"] = filter.comments or nil,
            ["work_search[bookmarks_count]"] = filter.bookmarks or nil,
            ["work_search[sort_column]"] = filter.sort_by or nil,
            ["work_search[sort_direction]"] = filter.sort_direction or nil,

            ["work_search[excluded_tag_names]"] = table.concat({
                filter.exclude_fandom_names and table.concat(filter.exclude_fandom_names, ",") or "",
                filter.exclude_characters and table.concat(filter.exclude_characters, ",") or "",
                filter.exclude_relationships and table.concat(filter.exclude_relationships, ",") or "",
                filter.exclude_additional_tags and table.concat(filter.exclude_additional_tags, ",") or "",
            }, ","),
        }
    elseif filter.type == "bookmarks" then
        parameters = {
            ["bookmark_search[complete]"] = filter.completion_status or nil,
            ["bookmark_search[crossover]"] = filter.crossovers or nil,
            ["bookmark_search[single_chapter]"] = filter.single_chapter or nil,
            ["bookmark_search[word_count]"] = filter.word_count or nil,
            ["bookmark_search[language_id]"] = filter.language_id or nil,
            ["bookmark_search[date_from]"] = filter.date_from or nil,
            ["bookmark_search[date_to]"] = filter.date_to or nil,
            ["bookmark_search[fandom_names]"] = filter.fandom_names and table.concat(filter.fandom_names, ",") or nil,
            ["bookmark_search[rating_ids]"] = filter.rating or nil,
            ["bookmark_search[archive_warning_ids][]"] = filter.warnings or nil,
            ["exclude_bookmark_search[archive_warning_ids][]"] = filter.exclude_warnings or nil,
            ["bookmark_search[category_ids][]"] = filter.categories or nil,
            ["exclude_bookmark_search[category_ids][]"] = filter.exclude_categories or nil,
            ["bookmark_search[character_names]"] = filter.characters and table.concat(filter.characters, ",") or nil,
            ["bookmark_search[relationship_names]"] = filter.relationships and table.concat(filter.relationships, ",") or nil,
            ["bookmark_search[freeform_names]"] = filter.additional_tags and table.concat(filter.additional_tags, ",") or nil,
            ["bookmark_search[hits]"] = filter.hits or nil,
            ["bookmark_search[kudos_count]"] = filter.kudos or nil,
            ["bookmark_search[comments_count]"] = filter.comments or nil,
            ["bookmark_search[bookmarks_count]"] = filter.bookmarks or nil,
            ["bookmark_search[sort_column]"] = filter.sort_by or nil,
            ["bookmark_search[sort_direction]"] = filter.sort_direction or nil,

            ["bookmark_search[excluded_tag_names]"] = table.concat({
                filter.exclude_fandom_names and table.concat(filter.exclude_fandom_names, ",") or "",
                filter.exclude_characters and table.concat(filter.exclude_characters, ",") or "",
                filter.exclude_relationships and table.concat(filter.exclude_relationships, ",") or "",
                filter.exclude_additional_tags and table.concat(filter.exclude_additional_tags, ",") or "",
            }, ","),
            ["bookmark_search[with_notes]"] = filter.with_notes or nil,
            ["bookmark_search[rec]"] = filter.rec or nil,
        }
    else
        return false, {error = "Invalid filter search type"}
    end

    if filter.main_tag then
        parameters["tag_id"] = filter.main_tag or nil
    elseif filter.user_id then
        parameters["user_id"] = filter.user_id
        if filter.pseud_id then
            parameters["user_pseud"] = filter.pseud_id
        end
    elseif filter.collection_id then
        searchURL = searchURL .. "/collections/" .. filter.collection_id
    end

    -- Build the query string from the parameters
    local query = {}
    for key, value in pairs(parameters) do
        if value == "" then
            table.insert(query, string.format("%s=", urlEncode(key))) -- Include empty parameters
        elseif type(value) == "table" then
            -- Handle nested parameters (e.g., include_work_search[character_ids][])
            for _, subValue in ipairs(value) do
                table.insert(query, string.format("%s=%s", urlEncode(key), urlEncode(subValue))) -- Encode [] as %5B%5D
            end
        else
            table.insert(query, string.format("%s=%s", urlEncode(key), urlEncode(value)))
        end
    end
    table.insert(query, "page=" .. page)
    local queryString = table.concat(query, "&")

    -- Construct the full URL
    local url = string.format("%s/%s?commit=Sort+and+Filter&%s", searchURL, filter.type, queryString)

    local response_result, html_body = HTTP.get(url)

    if not response_result.success then
        return false, {
            error = T("Failed to search AO3. Status: %1", response_result.error or response_result.status or "unknown error"),
        }
    end

    local root = htmlparser.parse(html_body)

    local searchResult = {}
    if filter.type == "bookmarks" then
        searchResult = AO3WebParser:parseUserBookmarks(root)
    elseif filter.type == "works" then
        searchResult = AO3WebParser:parseWorkSearchResults(root)
    end

    searchResult.filter = filter
    searchResult.parameters = parameters
    searchResult.count_suffix = "Results"

    -- Grab collection metadata if searching a collection
    if filter.collection_id and filter.type == "works" and page == 1 then
        local meta_request_result, meta_body = HTTP.get(T("%1/collections/%2/profile", getAO3URL(), filter.collection_id))
        if not meta_request_result.success then
            return false, {
                error = T("Failed to fetch collection metadata. Status: %1", meta_request_result.error or meta_request_result.status or "unknown error"),
            }
        end
        local meta_root = htmlparser.parse(meta_body)
        searchResult.cover_page = AO3WebParser:parseCollectionMeta(meta_root)

        searchResult.title = "AO3 Collection"
        searchResult.count_suffix = "Works"
    end

    return true, searchResult
end

function AO3DownloaderClient:searchForTags(search_query, tag_type)
    logger.dbg("AO3Downloader.koplugin: Executing tag search for query: " .. tostring(search_query) .. ", tag type: " .. tostring(tag_type))
    if not search_query or search_query == "" then
        return {
            success = false,
            error = "Tag search query cannot be empty"
        }
    end

    tag_type = tag_type or "Fandom"

    local encoded_query = urlEncode(search_query)

    local url = string.format(
        "%s/tags/search?tag_search%%5Bname%%5D=%s&tag_search%%5Bfandoms%%5D=&tag_search%%5Btype%%5D=%s&tag_search%%5Bwrangling_status%%5D=canonical&tag_search%%5Bsort_column%%5D=uses&tag_search%%5Bsort_direction%%5D=desc&commit=Search+Tags",
        getAO3URL(),
        encoded_query,
        tag_type
    )

    local request_result, body = HTTP.get(url)

    if not request_result.success then
        return {
            success = false,
            error = T("HTTP tag search request failed. Status: %1", request_result.error or request_result.status or "unknown error"),
        }
    end

    local html_root = htmlparser.parse(body)

    local fandoms = AO3WebParser:parseTagSearchResults(html_root)

    return {
        success = true,
        result_tags = fandoms,
    }

end

function AO3DownloaderClient:getWorksFromSeries(series_id, page_no)
    logger.dbg("AO3Downloader.koplugin: Fetching works from series ID: " .. tostring(series_id) .. ", page no: " .. tostring(page_no))
    page_no = page_no or 1
    local url = T("%1/series/%2?page=%3", getAO3URL(), series_id, page_no)

    local request_result, html_body = HTTP.get(url)

    if not request_result.success then
        return false, {
            error = T("Failed to fetch series works. Status: %1", request_result.error or request_result.status or "unknown error"),
        }
    end

    local root = htmlparser.parse(html_body)

    local searchResult = AO3WebParser:parseSeries(root, page_no==1)

    searchResult.title = "AO3 Series"
    searchResult.count_suffix = "Works"

    return true, searchResult
end

function AO3DownloaderClient:getWorksFromUserGifts(username, page_no)
    local url = T("%1/users/%2/gifts", getAO3URL(), username)

    page_no = page_no or 1

    logger.dbg("AO3Downloader.koplugin: Fetching works from user gifts page. Username: " .. tostring(username) .. ", page no: " .. tostring(page_no))
    local parameters = {["page"] = page_no}

    local parameter_string = table.concat(
        (function()
            local parts = {}
            for key, value in pairs(parameters) do
                if value then
                    table.insert(parts, string.format("%s=%s", key, value))
                end
            end
            return parts
        end)(),
        "&"
    )

    url = url .. "?" .. parameter_string

    local request_result, html_body = HTTP.get(url)

    if not request_result.success then
        return false, {
            error = T("Failed to fetch user works. Status: %1", request_result.error or request_result.status or "unknown error"),
        }
    end

    local root = htmlparser.parse(html_body)

    local searchResult = AO3WebParser:parseWorkSearchResults(root)

    local total_gifts_element = root:select("ul.actions > li > span.current")[1]
    if total_gifts_element then
        searchResult.count = tonumber(total_gifts_element:getcontent():match("Gifts%s*%((%d+)%)"))
    end

    searchResult.title = "AO3 Author Gifts"
    searchResult.count_suffix = "Works"

    return true, searchResult

end

function AO3DownloaderClient:getWorksFromAccountHistory(marked_for_later, page_no)

    local login_status = self:GetSessionStatus()

    if not login_status.success or not login_status.logged_in then
        return false, {
            error = T("User is not logged in. Please log in to access " .. (marked_for_later and "marked for later list." or "account history.")),
        }
    end

    local username = login_status.username

    local url

    url = T("%1/users/%2/readings", getAO3URL(), username)

    page_no = page_no or 1

    logger.dbg("AO3Downloader.koplugin: Fetching works from account history page. Username: " .. tostring(username) .. ", page no: " .. tostring(page_no))
    local parameters = {["show"] = marked_for_later and "to-read" or "",["page"] = page_no}

    local parameter_string = table.concat(
        (function()
            local parts = {}
            for key, value in pairs(parameters) do
                if value then
                    table.insert(parts, string.format("%s=%s", key, value))
                end
            end
            return parts
        end)(),
        "&"
    )

    url = url .. "?" .. parameter_string

    local request_result, html_body = HTTP.get(url)

    if not request_result.success then
        return false, {
            error = T("Failed to fetch account history. Status: %1", request_result.error or request_result.status or "unknown error"),
        }
    end

    local root = htmlparser.parse(html_body)

    local searchResult = AO3WebParser:parseAccountHistory(root)

    searchResult.title = marked_for_later and "AO3 Account Marked For Later" or "AO3 Account History"

    return true, searchResult

end

function AO3DownloaderClient:getUserSeries(username, pseud, page_no)
    page_no = page_no or 1
    logger.dbg("AO3Downloader.koplugin: Fetching series for user: " .. tostring(username) .. ", page no: " .. tostring(page_no))
    local url = T("%1/users/%2/pseuds/%3/series?page=%4", getAO3URL(), username, pseud, page_no)

    local request_result, html_body = HTTP.get(url)

    if not request_result.success then
        return {
            success = false,
            error = T("Failed to fetch user series. Status: %1", request_result.error or request_result.status or "unknown error"),
        }
    end

    local root = htmlparser.parse(html_body)

    local series = AO3WebParser:parseUserSeriesPage(root)

    return {
        success = true,
        series = series,
    }
end

function AO3DownloaderClient:getUserCollections(username, page_no)
    page_no = page_no or 1
    logger.dbg("AO3Downloader.koplugin: Fetching collections for user: " .. tostring(username) .. ", page no: " .. tostring(page_no))
    local url = T("%1/users/%2/collections?page=%3", getAO3URL(), username, page_no)

    local request_result, html_body = HTTP.get(url)

    if not request_result.success then
        return {
            success = false,
            error = T("Failed to fetch user collections. Status: %1", request_result.error or request_result.status or "unknown error"),
        }
    end

    local root = htmlparser.parse(html_body)

    local collections = AO3WebParser:parseUserCollectionsPage(root)

    return {
        success = true,
        collections = collections,
    }
end

function AO3DownloaderClient:getUserData(username, pseud)
    local url = T("%1/users/%2/pseuds/%3", getAO3URL(),username, pseud)

    local request_result, html_body = HTTP.get(url)

    if request_result.status == 404 then
        return {
            success = false,
            error = T("User '%1' not found.", username),
        }
    end

    if not request_result.success then
        return {
            success = false,
            error = T("Failed to fetch user data. Status: %1", request_result.error or request_result.status or "unknown error"),
        }
    end

    local root = htmlparser.parse(html_body)
    local user_data = AO3WebParser:parseUserPage(root)
    user_data.username = username

    return {
        success = true,
        user_data = user_data,
    }

end

function AO3DownloaderClient:getUserPseuds(username)
    local url = T("%1/users/%2/pseuds", getAO3URL(), username)

    local request_result, html_body = HTTP.get(url)

    if request_result.status == 404 then
        return {
            success = false,
            error = T("User '%1' not found.", username),
        }
    end

    if not request_result.success then
        return {
            success = false,
            error = T("Failed to fetch user pseuds. Status: %1", request_result.error or request_result.status or "unknown error"),
        }
    end

    local root = htmlparser.parse(html_body)
    local pseuds = AO3WebParser:parseUserPseuds(root)

    return {
        success = true,
        pseuds = pseuds,
    }
end

function AO3DownloaderClient:getAccountPseudID(username)
    local url = T("%1/users/%2/pseuds/%2/edit", getAO3URL(), username)

    local request_result, html_body = HTTP.get(url)

    if request_result.status == 404 then
        return {
            success = false,
            error = T("Pseud edit page for '%1' not found.", username),
        }
    end

    if not request_result.success then
        return {
            success = false,
            error = T("Failed to fetch accound pseud ID. Status: %1", request_result.error or request_result.status or "unknown error"),
        }
    end

    local root = htmlparser.parse(html_body)
    local pseud_id = AO3WebParser:parseAccountPseudID(root)

    if not pseud_id then
        return {
            success = false,
            error = T("Failed to parse accound pseud ID"),
        }
    end

    return {
        success = true,
        pseud_id = pseud_id,
    }
end

function AO3DownloaderClient:searchForUsers(search_query, page_no)
    logger.dbg("AO3Downloader.koplugin: Executing user search for query: " .. tostring(search_query) .. ", page no: " .. tostring(page_no))
    if not search_query or search_query == "" then
        return {
            success = false,
            error = "User search query cannot be empty"
        }
    end

    page_no = page_no or 1

    local encoded_query = urlEncode(search_query)

    local url = string.format(
        "%s/people/search?people_search%%5Bquery%%5D=%s&page=%d",
        getAO3URL(),
        encoded_query,
        page_no
    )

    local request_result, body = HTTP.get(url)

    if not request_result.success then
        return {
            success = false,
            error = T("HTTP user search request failed. Status: %1", request_result.error or request_result.status or "unknown error"),
        }
    end

    local html_root = htmlparser.parse(body)

    local users = AO3WebParser:parseUserSearchResults(html_root)

    return {
        success = true,
        result_users = users,
    }
end

function AO3DownloaderClient:searchForCollections(search_query)
    logger.dbg("AO3Downloader.koplugin: Executing collection search for query: " .. tostring(search_query))
    if (not search_query or search_query == "") then
        return {
            success = false,
            error = "Collection search query cannot be empty"
        }
    end

    local encoded_query = urlEncode(search_query)

    local url = string.format(
        "%s/autocomplete/collection_title?term=%s",
        getAO3URL(),
        encoded_query
    )

    local headers = {
        ["Accept"] = "application/json, text/javascript, */*; q=0.01",
        ["X-Requested-With"] = "XMLHttpRequest",
    }

    local request_result, results = HTTP.get(url, { headers = headers })

    if not request_result.success then
        return {
            success = false,
            error = T("HTTP collection search request failed. Status: %1", request_result.error or request_result.status or "unknown error"),
        }
    end

    local collection_results = json.decode(results)

    if type(collection_results) ~= "table" then
        return {
            success = false,
            error = T("Failed to parse collection search results."),
        }
    end

    return {
        success = true,
        collections = collection_results,
    }

end

function AO3DownloaderClient:kudosWork(work_id)
    logger.dbg("AO3Downloader.koplugin: Sending kudos to work. Work ID: " .. tostring(work_id))
    local login_status = self:GetSessionStatus()
    if not login_status.success then
        return {
            success = false,
            error = T("Failed to check login status: %1", login_status.error or "unknown error"),
        }
    end

    if not login_status.logged_in then
        return {
            success = false,
            error = T("User must be logged in to kudos works."),
        }
    end

    local authenticity_token_request = self:requestAO3Token()

    if not authenticity_token_request.success then
        return {
            success = false,
            error = T("Failed to retrieve AO3 token for kudos: %1", authenticity_token_request.error or "unknown error"),
        }
    end

    local authenticity_token = authenticity_token_request.token

    local kudos_url = T("%1/kudos.js", getAO3URL())

    local headers = {
        ["Content-Type"] = "application/x-www-form-urlencoded",
    }

    local form_data = encodeForm({
        ["authenticity_token"] = authenticity_token,
        ["kudo[commentable_id]"] = tostring(work_id),
        ["kudo[commentable_type]"] = "Work",
    })

    local request_result = HTTP.post(kudos_url, form_data, { headers = headers })

    if request_result.status == 201 then
        return {
            success = true,
        }
    end

    if request_result.status == 422 then
        return {
            success = false,
            error = T("You have already left kudos here. :)"),
        }
    end

    return {
        success = false,
        error = T("Failed to kudos work. Status: %1", request_result.error or request_result.status or "unknown error"),
    }
end

function AO3DownloaderClient:commentOnWork(comment_content, work_id, chapter_id, onPostCancelled)
    logger.dbg("AO3Downloader.koplugin: Posting comment on work. Work ID: " .. tostring(work_id) .. ", chapter ID: " .. tostring(chapter_id))

    if not comment_content or comment_content == "" then
        return {
            success = false,
            error = T("Comment content cannot be empty."),
        }
    end

    if comment_content:len() > 10000 then
        return {
            success = false,
            error = T("Comment content exceeds maximum length of 10,000 characters."),
        }
    end

    local login_status = self:GetSessionStatus()
    if not login_status.success then
        return {
            success = false,
            error = T("Failed to check login status: %1", login_status.error or "unknown error"),
        }
    end

    if not login_status.logged_in then
        return {
            success = false,
            error = T("User must be logged in to comment on works."),
        }
    end

    local comment_url = getAO3URL()
        .. ((chapter_id and ("/chapters/" .. chapter_id)) or ("/works/" .. work_id))
        .. "/comments"

    local request_result, body = HTTP.get(comment_url, { cookies = { ["view_adult"] = "true"} })

    if not request_result.success then
        return {
            success = false,
            error = T("Failed to fetch comment comment form. Status: %1", request_result.error or request_result.status or "unknown error"),
        }
    end

    local html_root = htmlparser.parse(body)

    local form = html_root:select("#comment_for_" .. (chapter_id or work_id))[1]
    local token_input = form and form:select("[name='authenticity_token']")[1]
    local pseud_input = form and form:select("[name='comment[pseud_id]']")[1]
    local authenticity_token = token_input and token_input.attributes.value
    local pseud_id = pseud_input and pseud_input.attributes.value

    if not authenticity_token or not pseud_id then
        return {
            success = false,
            error = T("Failed to retrieve necessary tokens for commenting from comment form."),
        }
    end

    local headers = {
        ["Content-Type"] = "application/x-www-form-urlencoded",
        ["Referer"] = comment_url,
    }

    local custom_cookies = {
        ["user_credentials"] = "1",
        ["view_adult"] = "true",
    }

    local form_data  = encodeForm({
        ["authenticity_token"] = authenticity_token,
        ["comment[pseud_id]"] = pseud_id,
        ["comment[comment_content]"] = comment_content,
        ["controller_name"] = "comments",
        ["commit"] = "Comment",
    })

    request_result = HTTP.post(comment_url, form_data, {
        headers = headers,
        cookies = custom_cookies,
        on_cancel = onPostCancelled,
    })

    if type(request_result.status) ~= "number" then
        return {
            success = false,
            error = T("AO3 may have received your comment. Check the work before posting again."),
        }
    end
    if not request_result.success then
        return {
            success = false,
            error = T("Failed to post comment. Status: %1", request_result.error or request_result.status or "unknown error"),
        }
    end

    if request_result.response == 1 then
        return {
            success = true,
        }
    end

    return {
        success = false;
        error = T("Failed to post comment. Status: %1", request_result.error or request_result.status or "unknown error"),
    }
end

function AO3DownloaderClient:markForLaterWork(work_id, later_or_read)
    logger.dbg("AO3Downloader.koplugin: Marking work. Work ID: " .. tostring(work_id))
    local login_status = self:GetSessionStatus()
    if not login_status.success then
        return {
            success = false,
            error = T("Failed to check login status: %1", login_status.error or "unknown error"),
        }
    end

    if not login_status.logged_in then
        return {
            success = false,
            error = T("User must be logged in to mark work."),
        }
    end

    local authenticity_token_request = self:requestAO3Token()

    if not authenticity_token_request.success then
        return {
            success = false,
            error = T("Failed to retrieve AO3 token for marking work: %1", authenticity_token_request.error or "unknown error"),
        }
    end

    local authenticity_token = authenticity_token_request.token

    -- Mark As Read True, Mark For Later False
    local kudos_url = T("%1/works/%2/%3", getAO3URL(), work_id, later_or_read and "mark_as_read" or "mark_for_later")

    local headers = {
        ["Content-Type"] = "application/x-www-form-urlencoded",
    }

    local form_data = encodeForm({
        ["authenticity_token"] = authenticity_token,
        ["_method"] = "patch"
    })

    local request_result = HTTP.post(kudos_url, form_data, { headers = headers })

    if request_result.status == 302 then
        return {
            success = true,
        }
    end

    return {
        success = false,
        error = T("Failed to mark work. Status: %1", request_result.error or request_result.status or "unknown error"),
    }
end

function AO3DownloaderClient:setWorkSubscription(work_id, subscription_id)
    logger.dbg("AO3Downloader.koplugin: Setting subscription. Work ID: " .. tostring(work_id))

    local login_status = self:GetSessionStatus()
    if not login_status.success then
        return {
            success = false,
            error = T("Failed to check login status: %1", login_status.error or "unknown error"),
        }
    end

    if not login_status.logged_in then
        return {
            success = false,
            error = T("User must be logged in to subscribe."),
        }
    end

    local token_request = self:requestAO3Token()
    if not token_request.success then
        return {
            success = false,
            error = T("Failed to retrieve AO3 token: %1", token_request.error or "unknown error"),
        }
    end

    local authenticity_token = token_request.token

    local url
    local form

    if not subscription_id then
        url = T("%1/users/%2/subscriptions", getAO3URL(), login_status.username)

        form = encodeForm({
            ["authenticity_token"] = authenticity_token,
            ["subscription[subscribable_id]"] = tostring(work_id),
            ["subscription[subscribable_type]"] = "Work",
        })
    else
        if not subscription_id then
            return {
                success = false,
                error = T("Subscription ID required to unsubscribe."),
            }
        end

        url = T("%1/users/%2/subscriptions/%3",
            getAO3URL(),
            login_status.username,
            subscription_id
        )

        form = encodeForm({
            ["authenticity_token"] = authenticity_token,
            ["_method"] = "delete",
            ["subscription[subscribable_id]"] = tostring(work_id),
            ["subscription[subscribable_type]"] = "Work",
        })
    end

    local headers = {
        ["Content-Type"] = "application/x-www-form-urlencoded; charset=UTF-8",
        ["Accept"] = "application/json, text/javascript, */*; q=0.01",
        ["X-Requested-With"] = "XMLHttpRequest",
        ["X-CSRF-Token"] = authenticity_token,
    }

    local result, response_text = HTTP.post(url, form, { headers = headers })

    if result.status == 201 then
        local decoded = json.decode(response_text)

        if type(decoded) == "table" and decoded.item_id then
            return {
                success = true,
                subscription_id = tostring(decoded.item_id),
            }
        end

        return {
            success = true,
        }
    end
    if result.status == 302 or result.status == 200 then
        return {
            success = true
        }
    end

    return {
        success = false,
        error = T("Failed to update subscription. Status: %1", result.error or result.status or "unknown error"),
    }
end

function AO3DownloaderClient:getUsersWorkBookmark(work_id)
    logger.dbg("AO3Downloader.koplugin: Fetching bookmark for work. Work ID: " .. tostring(work_id))

    local login_status = self:GetSessionStatus()
    if not login_status.success then
        return {
            success = false,
            error = T("Failed to check login status: %1", login_status.error or "unknown error"),
        }
    end

    if not login_status.logged_in then
        return {
            success = false,
            error = T("User must be logged in to fetch bookmarks."),
        }
    end

    local url = T("%1/works/%2/bookmarks", getAO3URL(), work_id)

    local result, html_body = HTTP.get(url)

    if not result.success then
        return {
            success = false,
            error = T("Failed to fetch bookmark. Status: %1", result.error or result.status or "unknown error"),
        }
    end

    local root = htmlparser.parse(html_body)

    local bookmark_trigger_button = root:select("a.bookmark_form_trigger_for_" .. work_id)[1]
    local href = bookmark_trigger_button and bookmark_trigger_button.attributes.href
    local bookmark_id = href and href:match("/bookmarks/(%d+)/edit")
    if not bookmark_id then
        return {
            success = false,
            error = T("Bookmark not found from this user for work ID: %1", work_id),
        }
    end

    local bookmark_form_url = socket_url.absolute(url, href)

    result, html_body = HTTP.get(bookmark_form_url)

    if not result.success then
        return {
            success = false,
            error = T("Failed to fetch bookmark form. Status: %1", result.error or result.status or "unknown error"),
        }
    end

    root = htmlparser.parse(html_body)

    local bookmark_data = AO3WebParser:parseUsersWorkBookmark(root)

    return {
        success = true,
        bookmark_data = bookmark_data,
        bookmark_id = bookmark_id,
    }
end

function AO3DownloaderClient:updateBookmark(work_id, bookmark_id, notes, tags, collections, private, rec)
    logger.dbg("AO3Downloader.koplugin: Updating bookmark. Work ID: " .. tostring(work_id))

    local login_status = self:GetSessionStatus()
    if not login_status.success then
        return {
            success = false,
            error = T("Failed to check login status: %1", login_status.error or "unknown error"),
        }
    end

    if not login_status.logged_in then
        return {
            success = false,
            error = T("User must be logged in to edit bookmarks."),
        }
    end

    local token_request = self:requestAO3Token()
    if not token_request.success then
        return {
            success = false,
            error = T("Failed to retrieve AO3 token: %1", token_request.error or "unknown error"),
        }
    end

    local authenticity_token = token_request.token

    local url
    local form_data = {
        ["authenticity_token"] = authenticity_token,
        ["bookmark[bookmarker_notes]"] = notes or "",
        ["bookmark[tag_string]"] = tags or "",
        ["bookmark[collection_names]"] = collections or "",
        ["bookmark[private]"] = private and "1" or "0",
        ["bookmark[rec]"] = rec and "1" or "0",
    }

    if bookmark_id then
        url = T("%1/bookmarks/%2", getAO3URL(), bookmark_id)
        form_data["_method"] = "put"
        form_data["commit"] = "Update"
    else
        url = T("%1/works/%2/bookmarks", getAO3URL(), work_id)
        form_data["commit"] = "Create"

        local pseud_result = AO3DownloaderClient:getAccountPseudID(login_status.username)

        if not pseud_result.success then
            return {
                success = false,
                error = T("Error: %1", pseud_result.error)
            }
        end

        form_data["bookmark[pseud_id]"] = tostring(pseud_result.pseud_id)
    end

    local form = encodeForm(form_data)

    local headers = {
        ["Content-Type"] = "application/x-www-form-urlencoded; charset=UTF-8",
        ["X-CSRF-Token"] = authenticity_token,
    }

    local result, body_content = HTTP.post(url, form, { headers = headers })

    if result.status == 302 or result.status == 200 then
        local root = htmlparser.parse(body_content)

        local error_element = root:select("div#error")[1]
        if error_element then
            local error_message = AO3WebParser.unescapeText(error_element:getcontent():gsub("<[^>]+>", ""))

            return {
                success = false,
                error = T("Failed to update bookmark. Error message: %1", error_message or "unknown error"),
            }
        end

        local location = result.response_headers and result.response_headers.location
        return {
            success = true,
            bookmark_id = location and location:match("/bookmarks/(%d+)") or bookmark_id,
        }
    end

    return {
        success = false,
        error = T("Failed to update bookmark. Status: %1", result.error or result.status or "unknown error"),
    }
end

function AO3DownloaderClient:deleteBookmark(bookmark_id)
    logger.dbg("AO3Downloader.koplugin: Deleting bookmark. Bookmark ID: " .. tostring(bookmark_id))

    local login_status = self:GetSessionStatus()
    if not login_status.success then
        return {
            success = false,
            error = T("Failed to check login status: %1", login_status.error or "unknown error"),
        }
    end

    if not login_status.logged_in then
        return {
            success = false,
            error = T("User must be logged in to delete bookmarks."),
        }
    end

    local token_request = self:requestAO3Token()
    if not token_request.success then
        return {
            success = false,
            error = T("Failed to retrieve AO3 token: %1", token_request.error or "unknown error"),
        }
    end

    local authenticity_token = token_request.token

    local url = T("%1/bookmarks/%2", getAO3URL(), bookmark_id)
    local form_data = {
        ["authenticity_token"] = authenticity_token,
        ["_method"] = "delete"
    }

    local form = encodeForm(form_data)

    local headers = {
        ["Content-Type"] = "application/x-www-form-urlencoded; charset=UTF-8",
        ["X-CSRF-Token"] = authenticity_token,
    }

    local result = HTTP.post(url, form, { headers = headers })

    if result.status == 302 then
        return {
            success = true,
        }
    end

    return {
        success = false,
        error = T("Failed to update bookmark. Status: %1", result.error or result.status or "unknown error"),
    }
end

return AO3DownloaderClient
