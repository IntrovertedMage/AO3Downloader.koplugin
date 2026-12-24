-- Pure Lua/LuaJIT AO3 HTML to EPUB 2.0 converter
-- Zero external dependencies (includes pure Lua ZIP writer with CRC32)

local AO3HtmlToEpub = {}

--------------------------------------------------------------------------------
-- Pure Lua CRC32 + ZIP Writer (STORE method, EPUB OCF compliant)
--------------------------------------------------------------------------------

local has_bit, bit = pcall(require, "bit")

local crc32_table = {}
for i = 0, 255 do
    local c = i
    for _ = 1, 8 do
        if has_bit then
            if bit.band(c, 1) ~= 0 then
                c = bit.bxor(bit.rshift(c, 1), 0xEDB88320)
            else
                c = bit.rshift(c, 1)
            end
        else
            if c % 2 == 1 then
                c = math.floor(c / 2)
                -- XOR with 0xEDB88320
                local res, p = 0, 1
                local a, b = c, 0xEDB88320
                while a > 0 or b > 0 do
                    if (a % 2) ~= (b % 2) then
                        res = res + p
                    end
                    a = math.floor(a / 2)
                    b = math.floor(b / 2)
                    p = p * 2
                end
                c = res
            else
                c = math.floor(c / 2)
            end
        end
    end
    crc32_table[i] = c
end

local function bxor32(a, b)
    if has_bit then
        local r = bit.bxor(a, b)
        if r < 0 then r = r + 4294967296 end
        return r
    end
    local res, p = 0, 1
    while a > 0 or b > 0 do
        if (a % 2) ~= (b % 2) then
            res = res + p
        end
        a = math.floor(a / 2)
        b = math.floor(b / 2)
        p = p * 2
    end
    return res
end

local function crc32(str)
    local c = 0xFFFFFFFF
    for i = 1, #str do
        local byte = str:byte(i)
        if has_bit then
            local idx = bit.band(bit.bxor(c, byte), 0xFF)
            c = bit.bxor(bit.rshift(c, 8), crc32_table[idx])
        else
            local idx = bxor32(c % 256, byte) % 256
            c = bxor32(math.floor(c / 256), crc32_table[idx])
        end
    end
    local res = bxor32(c, 0xFFFFFFFF)
    if res < 0 then res = res + 4294967296 end
    return res
end

local function u16(n)
    n = n % 65536
    return string.char(n % 256, math.floor(n / 256) % 256)
end

local function u32(n)
    if n < 0 then n = n + 4294967296 end
    return string.char(
        n % 256,
        math.floor(n / 256) % 256,
        math.floor(n / 65536) % 256,
        math.floor(n / 16777216) % 256
    )
end

local function buildZip(entries)
    local parts = {}
    local central = {}
    local offset = 0

    for _, entry in ipairs(entries) do
        local name = entry.name
        local data = entry.data or ""
        local crc = crc32(data)
        local size = #data

        -- Local file header (30 bytes + filename)
        local local_header = table.concat({
            "PK\003\004",
            u16(20),      -- version needed to extract (2.0)
            u16(0x0800),  -- UTF-8 filename flag
            u16(0),       -- compression method: 0 (STORE)
            u16(0),       -- mod time
            u16(0),       -- mod date
            u32(crc),
            u32(size),    -- compressed size
            u32(size),    -- uncompressed size
            u16(#name),
            u16(0),       -- extra field length
            name,
        })

        parts[#parts + 1] = local_header
        parts[#parts + 1] = data

        -- Central directory header (46 bytes + filename)
        local cd_header = table.concat({
            "PK\001\002",
            u16(20),      -- version made by
            u16(20),      -- version needed
            u16(0x0800),  -- UTF-8 flag
            u16(0),       -- method: STORE
            u16(0),       -- mod time
            u16(0),       -- mod date
            u32(crc),
            u32(size),
            u32(size),
            u16(#name),
            u16(0),       -- extra length
            u16(0),       -- comment length
            u16(0),       -- disk number start
            u16(0),       -- internal attrs
            u32(0),       -- external attrs
            u32(offset),  -- relative offset of local header
            name,
        })
        central[#central + 1] = cd_header

        offset = offset + #local_header + size
    end

    local cd_data = table.concat(central)
    local eocd = table.concat({
        "PK\005\006",
        u16(0),          -- disk number
        u16(0),          -- disk with central dir
        u16(#entries),   -- entries on this disk
        u16(#entries),   -- total entries
        u32(#cd_data),   -- size of central dir
        u32(offset),     -- offset of central dir
        u16(0),          -- comment length
    })

    parts[#parts + 1] = cd_data
    parts[#parts + 1] = eocd

    return table.concat(parts)
end

--------------------------------------------------------------------------------
-- XML / XHTML Helpers
--------------------------------------------------------------------------------

local function escapeXml(str)
    if not str then return "" end
    return (tostring(str)
        :gsub("&", "&amp;")
        :gsub("<", "&lt;")
        :gsub(">", "&gt;")
        :gsub('"', "&quot;")
        :gsub("'", "&apos;"))
end

local HTML_ENTITIES = {
    nbsp = "&#160;", iexcl = "&#161;", cent = "&#162;", pound = "&#163;",
    curren = "&#164;", yen = "&#165;", brvbar = "&#166;", sect = "&#167;",
    uml = "&#168;", copy = "&#169;", ordf = "&#170;", laquo = "&#171;",
    ["not"] = "&#172;", shy = "&#173;", reg = "&#174;", macr = "&#175;",
    deg = "&#176;", plusmn = "&#177;", sup2 = "&#178;", sup3 = "&#179;",
    acute = "&#180;", micro = "&#181;", para = "&#182;", middot = "&#183;",
    cedil = "&#184;", sup1 = "&#185;", ordm = "&#186;", raquo = "&#187;",
    frac14 = "&#188;", frac12 = "&#189;", frac34 = "&#190;", iquest = "&#191;",
    times = "&#215;", divide = "&#247;",
    ndash = "&#8211;", mdash = "&#8212;",
    lsquo = "&#8216;", rsquo = "&#8217;", sbquo = "&#8218;",
    ldquo = "&#8220;", rdquo = "&#8221;", bdquo = "&#8222;",
    dagger = "&#8224;", Dagger = "&#8225;", bull = "&#8226;",
    hellip = "&#8230;", permil = "&#8240;", prime = "&#8242;", Prime = "&#8243;",
    lsaquo = "&#8249;", rsaquo = "&#8250;", oline = "&#8254;",
    euro = "&#8364;", trade = "&#8482;",
    larr = "&#8592;", uarr = "&#8593;", rarr = "&#8594;", darr = "&#8595;", harr = "&#8596;",
    spades = "&#9824;", clubs = "&#9827;", hearts = "&#9829;", diams = "&#9830;",
    ensp = "&#8194;", emsp = "&#8195;", thinsp = "&#8201;", zwnj = "&#8204;", zwj = "&#8205;",
}

local XML_VALID_ENTITIES = {
    amp = true, lt = true, gt = true, quot = true, apos = true,
}

local VOID_TAGS = {
    area = true, base = true, br = true, col = true, embed = true,
    hr = true, img = true, input = true, link = true, meta = true,
    param = true, source = true, track = true, wbr = true,
}

local function sanitizeEntities(str)
    return (str:gsub("&([#a-zA-Z0-9]+);", function(ent)
        if XML_VALID_ENTITIES[ent] then
            return "&" .. ent .. ";"
        elseif ent:sub(1, 1) == "#" then
            return "&" .. ent .. ";"
        elseif HTML_ENTITIES[ent] then
            return HTML_ENTITIES[ent]
        else
            return "&amp;" .. ent .. ";"
        end
    end):gsub("&([^#a-zA-Z])", "&amp;%1")
        :gsub("&([a-zA-Z0-9]+[^;a-zA-Z0-9])", "&amp;%1")
        :gsub("&$", "&amp;"))
end

local function sanitizeAttributes(attr_str)
    if not attr_str or attr_str == "" then return "" end
    local out = {}
    local i = 1
    local len = #attr_str
    while i <= len do
        -- skip whitespace
        local ws_end = attr_str:find("%S", i)
        if not ws_end then break end
        i = ws_end

        -- read attribute name
        local name_s, name_e = attr_str:find("^[%a_:][%w%._:%-]*", i)
        if not name_s then
            i = i + 1
        else
            local name = attr_str:sub(name_s, name_e):lower()
            i = name_e + 1
            -- skip whitespace
            local eq_pos = attr_str:find("^%s*=", i)
            if eq_pos then
                local _, eq_end = attr_str:find("^%s*=%s*", i)
                i = eq_end + 1
                local quote = attr_str:sub(i, i)
                local val = ""
                if quote == '"' or quote == "'" then
                    local close_q = attr_str:find(quote, i + 1, true)
                    if close_q then
                        val = attr_str:sub(i + 1, close_q - 1)
                        i = close_q + 1
                    else
                        val = attr_str:sub(i + 1)
                        i = len + 1
                    end
                else
                    local val_s, val_e = attr_str:find("^[^%s/>]+", i)
                    if val_s then
                        val = attr_str:sub(val_s, val_e)
                        i = val_e + 1
                    end
                end
                val = sanitizeEntities(val):gsub('"', "&quot;"):gsub("<", "&lt;"):gsub(">", "&gt;")
                out[#out + 1] = string.format(' %s="%s"', name, val)
            else
                -- boolean attribute -> name="name"
                out[#out + 1] = string.format(' %s="%s"', name, name)
            end
        end
    end
    return table.concat(out)
end

-- Converts an HTML fragment into well-formed XHTML with balanced tags
local function htmlFragmentToXhtml(html)
    if not html or html == "" then return "" end

    -- Strip scripts, styles, comments, and control chars illegal in XML 1.0
    html = html:gsub("<[Ss][Cc][Rr][Ii][Pp][Tt][^>]*>.-</[Ss][Cc][Rr][Ii][Pp][Tt]>", "")
    html = html:gsub("<[Ss][Tt][Yy][Ll][Ee][^>]*>.-</[Ss][Tt][Yy][Ll][Ee]>", "")
    html = html:gsub("<!%-%-.-%-%->", "")
    html = html:gsub("[%z\1-\8\11\12\14-\31]", "")

    local out = {}
    local stack = {}
    local pos = 1
    local len = #html

    while pos <= len do
        local lt = html:find("<", pos, true)
        if not lt then
            out[#out + 1] = sanitizeEntities(html:sub(pos))
            break
        end

        if lt > pos then
            out[#out + 1] = sanitizeEntities(html:sub(pos, lt - 1))
        end

        local gt = html:find(">", lt + 1, true)
        if not gt then
            out[#out + 1] = sanitizeEntities(html:sub(lt))
            break
        end

        local tag_body = html:sub(lt + 1, gt - 1)
        pos = gt + 1

        -- Ignore declarations like <!DOCTYPE ...> or <?xml ...?>
        if tag_body:sub(1, 1) == "!" or tag_body:sub(1, 1) == "?" then
            -- skip
        elseif tag_body:sub(1, 1) == "/" then
            -- Closing tag
            local name = tag_body:match("^/%s*([%a][%w%-:]*)")
            if name then
                name = name:lower()
                if not VOID_TAGS[name] then
                    -- Find matching open tag in stack
                    local found = nil
                    for k = #stack, 1, -1 do
                        if stack[k] == name then
                            found = k
                            break
                        end
                    end
                    if found then
                        for k = #stack, found, -1 do
                            out[#out + 1] = "</" .. stack[k] .. ">"
                            stack[k] = nil
                        end
                    end
                end
            end
        else
            -- Opening or self-closing tag
            local self_close = tag_body:sub(-1) == "/"
            if self_close then
                tag_body = tag_body:sub(1, -2)
            end
            local name, rest = tag_body:match("^%s*([%a][%w%-:]*)(.*)")
            if name then
                name = name:lower()
                local attrs = sanitizeAttributes(rest)
                if VOID_TAGS[name] or self_close then
                    out[#out + 1] = "<" .. name .. attrs .. "/>"
                else
                    out[#out + 1] = "<" .. name .. attrs .. ">"
                    stack[#stack + 1] = name
                end
            else
                out[#out + 1] = "&lt;" .. sanitizeEntities(tag_body) .. "&gt;"
            end
        end
    end

    -- Close any remaining open tags
    for k = #stack, 1, -1 do
        out[#out + 1] = "</" .. stack[k] .. ">"
    end

    return table.concat(out)
end

local function stripTags(str)
    if not str then return "" end
    local s = str:gsub("<[^>]+>", "")
    s = s:gsub("&amp;", "&"):gsub("&lt;", "<"):gsub("&gt;", ">")
        :gsub("&quot;", '"'):gsub("&#39;", "'"):gsub("&apos;", "'")
        :gsub("&nbsp;", " "):gsub("&#160;", " ")
    return (s:gsub("%s+", " "):gsub("^%s+", ""):gsub("%s+$", ""))
end

--------------------------------------------------------------------------------
-- Balanced <div> Extraction for AO3 HTML
--------------------------------------------------------------------------------

-- Finds a <div ...> matching `open_pattern` starting from `start_pos`,
-- returning inner_html, end_pos (after </div>), full_div
local function extractDiv(html, open_pattern, start_pos)
    local s, e = html:find(open_pattern, start_pos or 1)
    if not s then return nil end

    local depth = 1
    local pos = e + 1
    while depth > 0 do
        local next_open_s, next_open_e = html:find("<[Dd][Ii][Vv][%s>]", pos)
        local next_close_s, next_close_e = html:find("</[Dd][Ii][Vv]%s*>", pos)
        if not next_close_s then
            -- Unclosed div; take until end
            return html:sub(e + 1), #html + 1, html:sub(s)
        end
        if next_open_s and next_open_s < next_close_s then
            depth = depth + 1
            pos = next_open_e + 1
        else
            depth = depth - 1
            if depth == 0 then
                return html:sub(e + 1, next_close_s - 1), next_close_e + 1, html:sub(s, next_close_e)
            end
            pos = next_close_e + 1
        end
    end
    return nil
end

--------------------------------------------------------------------------------
-- AO3 HTML Parsing & Chapter Splitting
--------------------------------------------------------------------------------

local function extractChapters(chapters_html)
    local chapters = {}

    -- Check if there are multi-chapter headers: <div class="meta group">
    if chapters_html:find('<div[^>]-class="[^"]*meta%s+group[^"]*"') then
        local pos = 1
        local ch_idx = 0
        while true do
            local meta_inner, next_pos, meta_full = extractDiv(
                chapters_html,
                '<div[^>]-class="[^"]*meta%s+group[^"]*"[^>]*>',
                pos
            )
            if not meta_inner then break end
            ch_idx = ch_idx + 1

            local heading = meta_inner:match("<h2[^>]*>(.-)</h2>")
            local ch_title = heading and stripTags(heading) or ("Chapter " .. ch_idx)
            if ch_title == "" then ch_title = "Chapter " .. ch_idx end

            -- Find where the next chapter starts (or end of chapters_html)
            local next_meta_s = chapters_html:find('<div[^>]-class="[^"]*meta%s+group[^"]*"[^>]*>', next_pos)
            local body_chunk
            if next_meta_s then
                body_chunk = chapters_html:sub(next_pos, next_meta_s - 1)
                pos = next_meta_s
            else
                body_chunk = chapters_html:sub(next_pos)
                pos = #chapters_html + 1
            end

            chapters[#chapters + 1] = {
                title = ch_title,
                html = meta_full .. "\n" .. body_chunk,
            }
        end
    end

    -- Fallback: single-chapter work
    if #chapters == 0 then
        local heading = chapters_html:match("<h2[^>]*>(.-)</h2>")
        local ch_title = heading and stripTags(heading) or "Chapter 1"
        if ch_title == "" then ch_title = "Chapter 1" end
        chapters[1] = {
            title = ch_title,
            html = chapters_html,
        }
    end

    return chapters
end

--------------------------------------------------------------------------------
-- EPUB Document Templates
--------------------------------------------------------------------------------

local STYLE_CSS = [[
body {
  font-family: serif;
  line-height: 1.5;
  margin: 0.8em;
}
h1, h2, h3 {
  line-height: 1.25;
  margin-top: 1em;
  margin-bottom: 0.5em;
}
h1 { font-size: 1.5em; text-align: center; }
h2 { font-size: 1.25em; }
.byline { text-align: center; font-style: italic; margin-bottom: 1em; }
.meta { margin-bottom: 1.2em; }
dl.tags dt { font-weight: bold; margin-top: 0.4em; }
dl.tags dd { margin-left: 1em; margin-bottom: 0.3em; }
blockquote.userstuff {
  margin: 0.8em 1em;
  padding-left: 0.6em;
  border-left: 2px solid #888;
}
hr {
  border: 0;
  border-top: 1px solid #888;
  margin: 1.2em 20%;
}
p {
  margin-top: 0.5em;
  margin-bottom: 0.5em;
}
]]

local function wrapXhtml(title, body_xhtml)
    return table.concat({
        '<?xml version="1.0" encoding="UTF-8"?>\n',
        '<!DOCTYPE html PUBLIC "-//W3C//DTD XHTML 1.1//EN" "http://www.w3.org/TR/xhtml11/DTD/xhtml11.dtd">\n',
        '<html xmlns="http://www.w3.org/1999/xhtml">\n',
        '<head>\n',
        '  <meta http-equiv="Content-Type" content="text/html; charset=UTF-8"/>\n',
        '  <title>', escapeXml(title), '</title>\n',
        '  <link rel="stylesheet" type="text/css" href="style.css"/>\n',
        '</head>\n',
        '<body>\n',
        body_xhtml, '\n',
        '</body>\n',
        '</html>\n',
    })
end

local function buildContainerXml()
    return table.concat({
        '<?xml version="1.0" encoding="UTF-8"?>\n',
        '<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">\n',
        '  <rootfiles>\n',
        '    <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>\n',
        '  </rootfiles>\n',
        '</container>\n',
    })
end

local function buildContentOpf(meta, sections)
    local manifest = {
        '    <item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>',
        '    <item id="css" href="style.css" media-type="text/css"/>',
    }
    local spine = {}
    for _, sec in ipairs(sections) do
        manifest[#manifest + 1] = string.format(
            '    <item id="%s" href="%s" media-type="application/xhtml+xml"/>',
            sec.id, sec.href
        )
        spine[#spine + 1] = string.format('    <itemref idref="%s"/>', sec.id)
    end

    return table.concat({
        '<?xml version="1.0" encoding="UTF-8"?>\n',
        '<package xmlns="http://www.idpf.org/2007/opf" unique-identifier="BookId" version="2.0">\n',
        '  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:opf="http://www.idpf.org/2007/opf">\n',
        '    <dc:title>', escapeXml(meta.title), '</dc:title>\n',
        '    <dc:creator opf:role="aut">', escapeXml(meta.author), '</dc:creator>\n',
        '    <dc:language>', escapeXml(meta.language), '</dc:language>\n',
        '    <dc:identifier id="BookId">', escapeXml(meta.identifier), '</dc:identifier>\n',
        meta.summary and meta.summary ~= "" and ('    <dc:description>' .. escapeXml(meta.summary) .. '</dc:description>\n') or '',
        '  </metadata>\n',
        '  <manifest>\n',
        table.concat(manifest, "\n"), '\n',
        '  </manifest>\n',
        '  <spine toc="ncx">\n',
        table.concat(spine, "\n"), '\n',
        '  </spine>\n',
        '</package>\n',
    })
end

local function buildTocNcx(meta, sections)
    local nav_points = {}
    for idx, sec in ipairs(sections) do
        nav_points[#nav_points + 1] = table.concat({
            string.format('    <navPoint id="navPoint-%d" playOrder="%d">', idx, idx),
            '      <navLabel><text>' .. escapeXml(sec.title) .. '</text></navLabel>',
            '      <content src="' .. sec.href .. '"/>',
            '    </navPoint>',
        }, "\n")
    end

    return table.concat({
        '<?xml version="1.0" encoding="UTF-8"?>\n',
        '<!DOCTYPE ncx PUBLIC "-//NISO//DTD ncx 2005-1//EN" "http://www.daisy.org/z3986/2005/ncx-2005-1.dtd">\n',
        '<ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">\n',
        '  <head>\n',
        '    <meta name="dtb:uid" content="', escapeXml(meta.identifier), '"/>\n',
        '    <meta name="dtb:depth" content="1"/>\n',
        '    <meta name="dtb:totalPageCount" content="0"/>\n',
        '    <meta name="dtb:maxPageNumber" content="0"/>\n',
        '  </head>\n',
        '  <docTitle><text>', escapeXml(meta.title), '</text></docTitle>\n',
        '  <navMap>\n',
        table.concat(nav_points, "\n"), '\n',
        '  </navMap>\n',
        '</ncx>\n',
    })
end

--------------------------------------------------------------------------------
-- Public API
--------------------------------------------------------------------------------

--- Converts AO3 downloaded HTML string into an EPUB file at `output_filepath`.
-- @param html_content string Raw HTML downloaded from AO3
-- @param output_filepath string Destination `.epub` path
-- @param work_metadata table|nil Optional metadata table from AO3WebParser:parseWorkPage
-- @return boolean success, string|nil error_message
function AO3HtmlToEpub:convert(html_content, output_filepath, work_metadata)
    if not html_content or html_content == "" then
        return false, "Empty HTML content"
    end
    if not output_filepath or output_filepath == "" then
        return false, "Missing output filepath"
    end

    work_metadata = work_metadata or {}

    -- Extract fallback metadata from HTML if not provided
    local html_title = html_content:match("<h1[^>]*>(.-)</h1>")
        or html_content:match("<title[^>]*>(.-)</title>")
    local html_author = html_content:match('<div[^>]-class="[^"]*byline[^"]*"[^>]*>(.-)</div>')

    local title = (work_metadata.title and work_metadata.title ~= "")
        and work_metadata.title
        or (html_title and stripTags(html_title))
        or "Untitled Work"

    local author = (work_metadata.author and work_metadata.author ~= "")
        and work_metadata.author
        or (html_author and stripTags(html_author):gsub("^by%s+", ""))
        or "Unknown Author"

    local language = (work_metadata.language and work_metadata.language ~= "")
        and work_metadata.language
        or "en"

    local identifier = work_metadata.id
        and ("ao3-work-" .. tostring(work_metadata.id))
        or ("ao3-" .. tostring(crc32(title .. author)))

    local meta = {
        title = title,
        author = author,
        language = language,
        identifier = identifier,
        summary = work_metadata.summary or "",
    }

    local preface_inner = extractDiv(html_content, '<div[^>]-id="preface"[^>]*>')
    local chapters_inner = extractDiv(html_content, '<div[^>]-id="chapters"[^>]*>')
    local afterword_inner = extractDiv(html_content, '<div[^>]-id="afterword"[^>]*>')

    -- If the HTML doesn't have AO3's #chapters div, fall back to <body>
    if not chapters_inner then
        chapters_inner = html_content:match("<[Bb][Oo][Dd][Yy][^>]*>(.-)</[Bb][Oo][Dd][Yy]>") or html_content
    end

    local sections = {}
    local zip_entries = {
        -- EPUB spec requires mimetype to be the very first entry, uncompressed
        { name = "mimetype", data = "application/epub+zip" },
        { name = "META-INF/container.xml", data = buildContainerXml() },
        { name = "OEBPS/style.css", data = STYLE_CSS },
    }

    if preface_inner and preface_inner:match("%S") then
        local sec = { id = "preface", href = "preface.xhtml", title = "Preface" }
        sections[#sections + 1] = sec
        zip_entries[#zip_entries + 1] = {
            name = "OEBPS/" .. sec.href,
            data = wrapXhtml(title .. " - Preface", htmlFragmentToXhtml(preface_inner)),
        }
    end

    local chapters = extractChapters(chapters_inner)
    for idx, ch in ipairs(chapters) do
        local sec = {
            id = string.format("chapter_%03d", idx),
            href = string.format("chapter_%03d.xhtml", idx),
            title = ch.title,
        }
        sections[#sections + 1] = sec
        zip_entries[#zip_entries + 1] = {
            name = "OEBPS/" .. sec.href,
            data = wrapXhtml(ch.title, htmlFragmentToXhtml(ch.html)),
        }
    end

    if afterword_inner and afterword_inner:match("%S") then
        local sec = { id = "afterword", href = "afterword.xhtml", title = "Afterword" }
        sections[#sections + 1] = sec
        zip_entries[#zip_entries + 1] = {
            name = "OEBPS/" .. sec.href,
            data = wrapXhtml(title .. " - Afterword", htmlFragmentToXhtml(afterword_inner)),
        }
    end

    -- Add OPF and NCX
    zip_entries[#zip_entries + 1] = {
        name = "OEBPS/content.opf",
        data = buildContentOpf(meta, sections),
    }
    zip_entries[#zip_entries + 1] = {
        name = "OEBPS/toc.ncx",
        data = buildTocNcx(meta, sections),
    }

    local epub_bytes = buildZip(zip_entries)

    local file, err = io.open(output_filepath, "wb")
    if not file then
        return false, "Failed to open EPUB file for writing: " .. tostring(err)
    end
    local ok, write_err = file:write(epub_bytes)
    file:close()
    if not ok then
        return false, "Failed to write EPUB file: " .. tostring(write_err)
    end

    return true, nil
end

return AO3HtmlToEpub
