-- JSON helpers on top of Neovim's native vim.json.
-- JSON null values become nil (missing keys in objects) so service data is
-- plain JSON-like Lua tables; arrays are one-indexed sequences.

local M = {}

function M.decode(text)
  if type(text) ~= "string" then
    return nil, "expected a string"
  end
  local trimmed = text:match("^%s*(.-)%s*$")
  if not trimmed or trimmed == "" then
    return nil, "empty input"
  end
  local ok, value = pcall(vim.json.decode, trimmed, { luanil = { object = true, array = true } })
  if not ok then
    return nil, tostring(value)
  end
  if value == nil then
    return nil, "null JSON value"
  end
  return value, nil
end

function M.encode(value)
  local ok, encoded = pcall(vim.json.encode, value)
  if not ok then
    return nil, tostring(encoded)
  end
  if type(encoded) ~= "string" then
    return nil, "encoder returned non-string"
  end
  return encoded, nil
end

return M
