local json = require("rapidjson")
local Paths = require("FanficPaths")
local logger = require("logger")
local ffiUtil = require("ffi/util")
local Device = require("device")
local util = require("util")

local DownloadedFanfics = {}

local history_file_path = Paths.getHomeDirectory() .. "/fanfic_history.json"
local downloaded_fanfics = {}
local save_blocked = false

-- From: http://lua-users.org/wiki/CopyTable
local function deepcopy(orig, copies)
    copies = copies or {}
    local orig_type = type(orig)
    local copy
    if orig_type == "table" then
        if copies[orig] then
            copy = copies[orig]
        else
            copy = {}
            copies[orig] = copy
            for orig_key, orig_value in next, orig, nil do
                copy[deepcopy(orig_key, copies)] = deepcopy(orig_value, copies)
            end
            setmetatable(copy, deepcopy(getmetatable(orig), copies))
        end
    else -- number, string, boolean, etc
        copy = orig
    end
    return copy
end

-- Helper function to ensure a field is always a table
local function normalizeField(field)
    if type(field) == "string" then
        return { field } -- Convert single string to a table
    elseif type(field) == "table" then
        return field     -- Already a table
    else
        return {}        -- Default to an empty table
    end
end

-- Save the downloaded fanfic history to a file
function DownloadedFanfics.save()
    if save_blocked then
        logger.err("Not saving fanfic history: the existing history could not be read or backed up")
        return
    end

    local ok, content, encode_err = pcall(json.encode, downloaded_fanfics, { pretty = true })
    if not ok or not content then
        logger.err("Failed to encode fanfic history:", ok and encode_err or content)
        return
    end

    local tmp_path = history_file_path .. ".tmp"
    local file, err = io.open(tmp_path, "w")
    if not file then
        logger.err("Failed to save fanfic history:", err)
        return
    end

    local written, write_err = file:write(content)
    local closed, close_err = file:close()
    local renamed, rename_err
    if written and closed then
        renamed, rename_err = os.rename(tmp_path, history_file_path)
    end
    if not renamed then
        os.remove(tmp_path)
        logger.err("Failed to save fanfic history:", write_err or close_err or rename_err)
        return
    end
    logger.dbg("Fanfic history saved successfully.")
end

function DownloadedFanfics.updateDownloadFile_1()
    DownloadedFanfics.load()

    local new_fanfics_set = {}

    for __, fanfic in pairs(downloaded_fanfics) do
        new_fanfics_set[fanfic.id] = fanfic
    end

    downloaded_fanfics = new_fanfics_set

    DownloadedFanfics.save()
end

-- Load the downloaded fanfic history from a file
function DownloadedFanfics.load()
    local file, err, errno = io.open(history_file_path, "r")
    if not file then
        save_blocked = errno ~= 2
        if save_blocked then
            logger.err("Failed to open fanfic history:", err)
        end
        return
    end

    local content, read_err = file:read("*a")
    file:close()
    if not content then
        save_blocked = true
        logger.err("Failed to read fanfic history:", read_err)
        return
    end

    local ok, history, decode_err = pcall(json.decode, content)
    local valid = ok and type(history) == "table"
    if valid then
        for _, fanfic in pairs(history) do
            if type(fanfic) ~= "table" or fanfic.id == nil then
                valid = false
                break
            end
        end
    end
    if not valid then
        local backup_base = history_file_path .. "." .. os.date("%Y%m%d-%H%M%S")
        local backup_path = backup_base .. ".bak"
        local index = 1
        while util.fileExists(backup_path) do
            backup_path = backup_base .. "-" .. index .. ".bak"
            index = index + 1
        end
        local renamed, rename_err = os.rename(history_file_path, backup_path)
        save_blocked = not renamed
        logger.err("Failed to decode fanfic history:", (ok and decode_err or history),
            renamed and ("kept as " .. backup_path) or ("could not back it up: " .. tostring(rename_err)))
        return
    end
    save_blocked = false

    -- Normalize fields for all loaded fanfics
    for _, fanfic in pairs(history) do
        fanfic.id = tostring(fanfic.id)
        fanfic.fandoms = normalizeField(fanfic.fandoms) -- Ensure fandoms is a table
        fanfic.relationships = normalizeField(fanfic.relationships)
        fanfic.characters = normalizeField(fanfic.characters)
        fanfic.tags = normalizeField(fanfic.tags)
    end

    downloaded_fanfics = history
    logger.dbg("Fanfic history loaded successfully.")
end

-- Get all downloaded fanfics
function DownloadedFanfics.getAll()
    return deepcopy(downloaded_fanfics)
end

-- Add a new fanfic to the downloaded list
function DownloadedFanfics.add(fanfic)
    fanfic.fandoms = normalizeField(fanfic.fandoms)             -- Ensure fandoms is a table
    fanfic.relationships = normalizeField(fanfic.relationships) -- Ensure relationships is a table
    fanfic.characters = normalizeField(fanfic.characters)       -- Ensure characters is a table
    fanfic.tags = normalizeField(fanfic.tags)                   -- Ensure tags is a table
    downloaded_fanfics[tostring(fanfic.id)] = fanfic
    DownloadedFanfics.save()
end

-- Update an existing fanfic in the downloaded list
function DownloadedFanfics.update(fanfic, notSave)
    fanfic.fandoms = normalizeField(fanfic.fandoms)             -- Ensure fandoms is a table
    fanfic.relationships = normalizeField(fanfic.relationships) -- Ensure relationships is a table
    fanfic.characters = normalizeField(fanfic.characters)       -- Ensure characters is a table
    fanfic.tags = normalizeField(fanfic.tags)                   -- Ensure tags is a table
    downloaded_fanfics[tostring(fanfic.id)] = fanfic
    if notSave then
        return
    end
    DownloadedFanfics.save()
end

-- Delete a fanfic from the downloaded list
function DownloadedFanfics.delete(fanficId)
    if not downloaded_fanfics[tostring(fanficId)] then
        return false
    end
    downloaded_fanfics[tostring(fanficId)] = nil
    DownloadedFanfics.save()
    return true
end

function DownloadedFanfics.markChapterAsRead(fanficId, chapter_id)
    downloaded_fanfics[tostring(fanficId)].chapter_data[chapter_id].read = true
    DownloadedFanfics.save()
    return deepcopy(downloaded_fanfics[tostring(fanficId)])
end

function DownloadedFanfics.markWorkAsRead(fanficId)
    downloaded_fanfics[tostring(fanficId)].read = true
    DownloadedFanfics.save()
    return deepcopy(downloaded_fanfics[tostring(fanficId)])
end

function DownloadedFanfics.checkIfStored(fanficId)
    return downloaded_fanfics[tostring(fanficId)]
end





local mv_bin = Device:isAndroid() and "/system/bin/mv" or "/bin/mv"
local function moveFile(from, to)
    return ffiUtil.execute(mv_bin, from, to) == 0
end

function DownloadedFanfics.changePath(fanficId, newPath, notSave)
    local fanfic = downloaded_fanfics[tostring(fanficId)]
    if fanfic.path ~= newPath then
        local sdrFilePath = fanfic.path:sub(1, -5) .. "sdr"
        local newSdrFilePath = newPath:sub(1, -5) .. "sdr"
        moveFile(fanfic.path, newPath)
        moveFile(sdrFilePath, newSdrFilePath)
        fanfic.path = newPath
    end

    DownloadedFanfics.update(fanfic, notSave)
end


return DownloadedFanfics
