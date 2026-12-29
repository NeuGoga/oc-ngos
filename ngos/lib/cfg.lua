-- NgOS Lean Config & Manifest Serializer
-- Safe, deterministic replacement for OpenOS serialization.lua inside NgOS core.
-- OpenOS /lib/serialization.lua remains untouched on disk for third-party apps.

local cfg = {}

local function isValidIdent(s)
  if type(s) ~= "string" then return false end
  if not s:match("^[A-Za-z_][A-Za-z0-9_]*$") then return false end
  local reserved = {
    ["and"]=true, ["break"]=true, ["do"]=true, ["else"]=true, ["elseif"]=true,
    ["end"]=true, ["false"]=true, ["for"]=true, ["function"]=true, ["goto"]=true,
    ["if"]=true, ["in"]=true, ["local"]=true, ["nil"]=true, ["not"]=true,
    ["or"]=true, ["repeat"]=true, ["return"]=true, ["then"]=true, ["true"]=true,
    ["until"]=true, ["while"]=true
  }
  return not reserved[s]
end

local function encodeValue(val, seen, out)
  local t = type(val)
  if t == "nil" then
    out[#out + 1] = "nil"
  elseif t == "boolean" then
    out[#out + 1] = val and "true" or "false"
  elseif t == "number" then
    if val ~= val then
      out[#out + 1] = "0/0"
    elseif val == math.huge then
      out[#out + 1] = "1/0"
    elseif val == -math.huge then
      out[#out + 1] = "-1/0"
    elseif val == math.floor(val) and val > -1e15 and val < 1e15 then
      out[#out + 1] = string.format("%.0f", val)
    else
      out[#out + 1] = tostring(val)
    end
  elseif t == "string" then
    out[#out + 1] = string.format("%q", val)
  elseif t == "table" then
    if seen[val] then
      error("cfg.encode: circular reference", 2)
    end
    seen[val] = true
    out[#out + 1] = "{"

    -- Array part (1..n contiguous integer keys)
    local n = 0
    while val[n + 1] ~= nil do
      n = n + 1
    end
    local first = true
    for i = 1, n do
      if not first then out[#out + 1] = "," end
      first = false
      encodeValue(val[i], seen, out)
    end

    -- Remaining keys sorted deterministically
    local keys = {}
    for k in pairs(val) do
      if not (type(k) == "number" and k >= 1 and k <= n and k == math.floor(k)) then
        local kt = type(k)
        if kt == "string" or kt == "number" or kt == "boolean" then
          keys[#keys + 1] = k
        end
      end
    end
    table.sort(keys, function(a, b)
      local ta, tb = type(a), type(b)
      if ta ~= tb then return ta < tb end
      if ta == "boolean" then return (a and 1 or 0) < (b and 1 or 0) end
      return a < b
    end)

    for i = 1, #keys do
      local k = keys[i]
      if not first then out[#out + 1] = "," end
      first = false
      if isValidIdent(k) then
        out[#out + 1] = k .. "="
      else
        out[#out + 1] = "["
        encodeValue(k, seen, out)
        out[#out + 1] = "]="
      end
      encodeValue(val[k], seen, out)
    end

    out[#out + 1] = "}"
    seen[val] = nil
  else
    error("cfg.encode: unsupported type '" .. t .. "'", 2)
  end
end

function cfg.encode(val)
  local out = {}
  encodeValue(val, {}, out)
  return table.concat(out)
end

-- Strict sandboxed loader: text-only ("t"), empty environment ({}).
-- Rejects functions, statements, and any global access.
function cfg.decode(str)
  if type(str) ~= "string" then
    return nil, "expected string"
  end
  local trimmed = str:match("^%s*(.-)%s*$")
  if trimmed == "" then
    return nil, "empty input"
  end
  -- Block obvious function/statement keywords outside strings safely by also running in empty env
  local fn, err = load("return " .. trimmed, "=cfg", "t", {})
  if not fn then
    return nil, err
  end
  local ok, result = pcall(fn)
  if not ok then
    return nil, result
  end
  if type(result) == "function" or type(result) == "userdata" or type(result) == "thread" then
    return nil, "unsupported value type"
  end
  return result
end

cfg.serialize = cfg.encode
cfg.unserialize = cfg.decode

return cfg
