local Cancellable = require("cancellable")
local Config = require("fanfic_config")
local FFIUtil = require("ffi/util")
local https = require("ssl.https")
local ltn12 = require("ltn12")
local logger = require("logger")
local socketutil = require("socketutil")
local URL = require("socket.url")

local HTTP = {}

local cookies = Config:readSetting("cookies") or {}

local function originOf(url)
    return url:match("^(https?://[^/?#]+)")
end

local function cookieHeader(origin, custom_cookies)
    local header = {}
    for name, cookie in pairs(cookies[origin] or {}) do
        if not custom_cookies or custom_cookies[name] == nil then
            table.insert(header, cookie.name .. "=" .. cookie.value)
        end
    end
    for name, value in pairs(custom_cookies or {}) do
        table.insert(header, name .. "=" .. value)
    end
    return table.concat(header, "; ")
end

local function storeCookies(value, origin)
    local jar = cookies[origin] or {}
    cookies[origin] = jar
    -- LuaSocket joins repeated Set-Cookie headers with commas. An Expires date contains a comma but no equals sign.
    for entry in value:gsub(",%s*([^%s,;=]+)=", "\n%1="):gmatch("[^\n]+") do
        local name, cookie_value = entry:match("^%s*([^;%s=]+)=([^;]*)")
        if name then
            local max_age = tonumber(entry:lower():match(";%s*max%-age%s*=%s*([+-]?%d+)"))
            if cookie_value == "" or (max_age and max_age <= 0) then
                jar[name] = nil
            else
                jar[name] = { name = name, value = cookie_value }
            end
        end
    end
end

local DEFAULT_HEADERS = {
    ["User-Agent"] = "AO3Downloader.koplugin (KOReader; +https://github.com/IntrovertedMage/AO3Downloader.koplugin)",
    ["Accept"] = "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8",
    ["Accept-Language"] = "en-US,en;q=0.5",
    ["Sec-GPC"] = "1",
    ["Connection"] = "keep-alive",
    ["DNT"] = "1",
}

local REDIRECT = { [301] = true, [302] = true, [303] = true, [307] = true, [308] = true }
local MAX_ATTEMPTS = 3
local MAX_REDIRECTS = 5
local MAX_RETRY_WAIT = 10

local function fetchOnce(request, filepath)
    local file, buffer, sink
    if filepath then
        local open_error
        file, open_error = io.open(filepath, "wb")
        if not file then
            return nil, open_error
        end
        sink = function(chunk)
            if chunk then
                local written, err = file:write(chunk)
                if not written then
                    return nil, err
                end
            end
            return 1
        end
    else
        buffer = {}
        sink = ltn12.sink.table(buffer)
    end

    request.sink = sink
    socketutil:set_timeout(socketutil.FILE_BLOCK_TIMEOUT, socketutil.FILE_TOTAL_TIMEOUT)
    local ok, response, status, headers = pcall(https.request, request)
    socketutil:reset_timeout()
    if file then
        local closed, err = file:close()
        if not closed then
            return nil, err
        end
    end
    if not ok then
        return nil, tostring(response)
    end
    return response, status, headers, buffer and table.concat(buffer)
end

local function makeHeaders(overrides, body)
    local headers = {}
    for key, value in pairs(DEFAULT_HEADERS) do
        headers[key] = value
    end
    if body then
        headers["Content-Type"] = "application/x-www-form-urlencoded; charset=UTF-8"
        headers["Content-Length"] = tostring(#body)
    end
    for key, value in pairs(overrides or {}) do
        headers[key] = value
    end
    return headers
end

local function fetch(url, method, body, opts)
    local original_origin = originOf(url)
    local response, status, response_headers, response_body, err
    local cookies_changed = false
    local attempt, redirects = 1, 0
    while true do
        local origin = originOf(url)
        if not origin then
            err = "Invalid request URL"
            break
        end

        local same_origin = origin == original_origin
        local headers = makeHeaders(same_origin and opts.headers, body)
        if not same_origin and opts.headers and opts.headers.Accept then
            headers.Accept = opts.headers.Accept
        end
        headers["Cookie"] = cookieHeader(origin, same_origin and opts.cookies)
        logger.dbg("AO3Downloader.koplugin: Performing HTTP request to: " .. url)
        response, status, response_headers, response_body = fetchOnce({
            url = url,
            method = method,
            headers = headers,
            source = body and ltn12.source.string(body),
            redirect = false,
            protocol = "any",
            options = "all",
        }, opts.filepath)

        if response_headers and response_headers["set-cookie"] then
            storeCookies(response_headers["set-cookie"], origin)
            cookies_changed = true
        end

        if method ~= "GET" then
            break
        end
        if REDIRECT[status] and response_headers and response_headers.location then
            local target = URL.absolute(url, response_headers.location)
            local target_origin = originOf(target)
            if redirects >= MAX_REDIRECTS or not target_origin
                or (origin:sub(1, 6) == "https:" and target_origin:sub(1, 6) ~= "https:") then
                err = "Invalid or excessive redirects"
                break
            end
            url = target
            redirects = redirects + 1
            attempt = 1
        elseif attempt >= MAX_ATTEMPTS or status == 418 or (response == 1 and status ~= 429) then
            break
        else
            if status == 429 then
                local retry_after = response_headers and response_headers["retry-after"]
                local wait = tonumber(retry_after)
                if retry_after and (not wait or wait < 0 or wait > MAX_RETRY_WAIT) then
                    break
                end
                FFIUtil.sleep(wait or 2 ^ attempt)
            end
            attempt = attempt + 1
        end
    end

    local success = not err and response == 1 and type(status) == "number" and
        (opts.filepath and status == 200 or not opts.filepath and status < 400)
    return {
        success = success,
        response = response,
        response_headers = response_headers,
        status = status,
        error = err or (type(status) == "string" and status or nil),
        cookies = cookies_changed and cookies or nil,
    }, response_body
end

local function performRequest(url, method, body, opts)
    opts = opts or {}
    local function request()
        return fetch(url, method, body, opts)
    end
    local ok, result, response_body
    if Cancellable.isActive() then
        ok, result, response_body = pcall(Cancellable.call, request)
    else
        ok, result, response_body = pcall(request)
    end
    if opts.filepath and (not ok or not result or not result.success) then
        os.remove(opts.filepath)
    end
    if not ok then
        if result == Cancellable.CANCELLED and opts.on_cancel then
            opts.on_cancel()
        end
        error(result, 0)
    end
    if not result then
        return { success = false, error = "request subprocess failed" }
    end
    if result.cookies then
        cookies = result.cookies
        Config:saveSetting("cookies", cookies)
        result.cookies = nil
    end
    return result, response_body
end

function HTTP.get(url, opts)
    return performRequest(url, "GET", nil, opts)
end

function HTTP.post(url, body, opts)
    return performRequest(url, "POST", body, opts)
end

function HTTP.urlEncode(value)
    return (tostring(value):gsub("[^%w%-%.%_%~]", function(c)
        return string.format("%%%02X", string.byte(c))
    end))
end

function HTTP.encodeQuery(params)
    local parts = {}
    for key, value in pairs(params) do
        if value ~= nil then
            local encoded_key = HTTP.urlEncode(key)
            if type(value) == "table" then
                for _, sub in ipairs(value) do
                    parts[#parts + 1] = encoded_key .. "=" .. HTTP.urlEncode(sub)
                end
            else
                parts[#parts + 1] = encoded_key .. "=" .. HTTP.urlEncode(value)
            end
        end
    end
    return table.concat(parts, "&")
end

function HTTP.postForm(url, params, opts)
    return HTTP.post(url, (HTTP.encodeQuery(params):gsub("%%20", "+")), opts)
end

return HTTP
