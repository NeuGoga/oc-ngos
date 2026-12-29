local internet = require("internet")

local http = {}

function http.get(url)
    if type(url) ~= "string" or url == "" then return nil end
    local success, response = pcall(internet.request, url)
    if not success or not response then return nil end

    local chunks = {}
    while true do
        local chunk_success, chunk = pcall(response)
        if not chunk_success then return nil end
        if not chunk then break end
        table.insert(chunks, chunk)
    end
    return table.concat(chunks)
end

return http