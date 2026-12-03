local url = {}

function url.encode(str)
    return (tostring(str):gsub("[^%w%-%.%_%~]", function(c)
        return string.format("%%%02X", string.byte(c))
    end))
end

-- fields as a form-encoded string; a list value repeats its key, false values are left out.
function url.encodeParams(fields)
    local parts = {}
    for key, value in pairs(fields) do
        for _, item in ipairs(type(value) == "table" and value or { value }) do
            if item ~= false then
                table.insert(parts, url.encode(key) .. "=" .. url.encode(item))
            end
        end
    end
    return table.concat(parts, "&")
end

function url.withQuery(base, fields)
    return base .. (base:find("?", 1, true) and "&" or "?") .. url.encodeParams(fields)
end

return url
