
local DataStorage = require("datastorage")
local logger = require("logger")
local DownloadedFanfics = require("downloaded_fanfics")
local util = require("util")
local Paths = require("FanficPaths")
local LuaSettings = require("luasettings")

local settings_path = DataStorage:getSettingsDir() .. "/fanfic.lua"

local config_instance = nil

local function createConfig()
    local config = {}

    config.default_settings = {
        AO3_domain = "https://archiveofourown.org",
        show_adult_warning = true,
        version = 1,
        bookmarkedFandoms = {
            "原神 | Genshin Impact (Video Game)",
            "Miraculous Ladybug",
            "Marvel Cinematic Universe",
            "Star Wars - All Media Types",
        },
        filename_template = "%I",
        fanfic_folder_path = Paths.getHomeDirectory() .. "/Downloads",
        show_current_chapter = true
    }

    function config:init()
        if not util.fileExists(settings_path) then
            self:setup()
            self:saveSetting("version", self.default_settings.version)
        elseif LuaSettings:open(settings_path):hasNot("version") then
            self:updateSettingsFile_1()
        end
    end

    function config:setup()
        util.makePath(Paths:getHomeDirectory())
        util.makePath(Paths:getHomeDirectory().."/Downloads/")
    end

    function config:updateSettingsFile_1()
        -- update filter menu
        local filter_set = config:readSetting("saved_filters", {} )
        local new_filter_set = {}

        for __, filter in pairs(filter_set) do
            logger.dbg(filter)
            new_filter_set[filter.title] = filter
        end

        config:saveSetting("saved_filters", new_filter_set)

        -- update chapter menu
        DownloadedFanfics.updateDownloadFile_1()
        config:saveSetting("version", 1)

    end

    function config:readSetting(key, default)
        local value = LuaSettings:open(settings_path):readSetting(key)
        if value ~= nil then
            return value
        end
        if default ~= nil then
            return default
        end
        return self.default_settings[key]
    end

    function config:saveSetting(key, value)
        LuaSettings:open(settings_path):saveSetting(key, value):close()
    end

    return config

end

-- Return the singleton instance
return (function()
    if not config_instance then
        config_instance = createConfig()
        config_instance:init()
    end
    return config_instance
end)()
