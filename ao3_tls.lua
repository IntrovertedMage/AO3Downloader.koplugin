local ffi = require("ffi")
local http = require("socket.http")
local https = require("ssl.https")
local Paths = require("FanficPaths")
local URL = require("socket.url")
local util = require("util")

local TLS = {}
local bundled_cafile = Paths.getPluginDirectory() .. "/ca-certificates.pem"
local system_cafiles = {
    "/etc/ssl/certs/ca-certificates.crt",
    "/etc/ssl/cert.pem",
    "/etc/ssl/ca-bundle.pem",
    "/etc/pki/tls/certs/ca-bundle.crt",
}

local function getCAFile()
    local override = os.getenv("SSL_CERT_FILE")
    if override and override ~= "" then
        return override
    end
    for _, file in ipairs(system_cafiles) do
        if util.fileExists(file) then
            return file
        end
    end
    return bundled_cafile
end

ffi.cdef[[
    void *BIO_new_mem_buf(const void *buf, int len);
    int BIO_free(void *bio);
    void *PEM_read_bio_X509(void *bio, void *cert, void *password_cb, void *userdata);
    void X509_free(void *cert);
    int X509_check_host(void *cert, const char *host, size_t len, unsigned int flags, char **peername);
    int X509_check_ip_asc(void *cert, const char *address, unsigned int flags);
]]

local crypto

local function matchesHost(certificate, host)
    -- Older KOReader builds expose the peer certificate through LuaSec without its hostname checker.
    crypto = crypto or ffi.loadlib("ssl", 60, "ssl", 59, "ssl", 58, "ssl", 57, "ssl", 56,
        "ssl", 55, "ssl", 54, "ssl", 53, "ssl", 3, "ssl", "1.1", "ssl")
    local pem = certificate:pem()
    local bio = crypto.BIO_new_mem_buf(pem, #pem)
    if bio == nil then
        return false
    end
    local cert = crypto.PEM_read_bio_X509(bio, nil, nil, nil)
    crypto.BIO_free(bio)
    if cert == nil then
        return false
    end
    cert = ffi.gc(cert, crypto.X509_free)
    local matched
    if host:find(":", 1, true) or host:match("^%d+%.%d+%.%d+%.%d+$") then
        matched = crypto.X509_check_ip_asc(cert, host, 0)
    else
        local no_partial_wildcards = 4
        matched = crypto.X509_check_host(cert, host, #host, no_partial_wildcards, nil)
    end
    crypto.X509_free(ffi.gc(cert, nil))
    return matched == 1
end

function TLS.request(request)
    if http.PROXY or request.proxy then
        return nil, "HTTPS proxy not supported"
    end
    local url = URL.parse(request.url)
    if not url or url.scheme ~= "https" or not url.host or url.userinfo then
        return nil, "Expected an HTTPS URL without credentials"
    end

    local create = https.tcp({
        verify = "peer",
        cafile = getCAFile(),
    })
    request.create = function()
        local connection = create()
        local connect = connection.connect
        function connection:connect(host, port)
            local ok, err = connect(self, host, port)
            if not ok then
                return nil, err
            end
            local certificate = self:getpeercertificate()
            local checked, matched = pcall(matchesHost, certificate, host)
            if not checked or not matched then
                self:close()
                return nil, checked and "TLS certificate does not match " .. host
                    or "TLS hostname verification failed: " .. tostring(matched)
            end
            return ok
        end
        return connection
    end
    return http.request(request)
end

return TLS
