--- Make schema-companion's remote schema existence check non-blocking.
---
--- Upstream `utils.ensure_and_return()` calls `plenary.curl.head()` synchronously
--- (job:sync -> vim.wait), which freezes the UI for ~250ms per resource during
--- schema discovery. Discovery already runs inside a coroutine
--- (schema-companion/context.lua), so we run curl via vim.system and yield.
local ok, utils = pcall(require, 'schema-companion.utils')
if not ok then
  return
end

local sync_ensure = utils.ensure_and_return
local cache = {}   -- uri -> boolean (schema exists on remote)
local pending = {} -- uri -> coroutines waiting on an in-flight request

local function head_status(uri, cb)
  vim.system(
    { 'curl', '-s', '-o', '/dev/null', '-w', '%{http_code}', '-I', '--max-time', '10', uri },
    { text = true },
    function(res) cb(tonumber(res.stdout) or 0) end
  )
end

utils.ensure_and_return = function(uri, schema)
  local co, is_main = coroutine.running()
  if not co or is_main then
    -- Not in a coroutine: cannot yield, keep upstream behaviour.
    return sync_ensure(uri, schema)
  end

  if cache[uri] == nil then
    if pending[uri] then
      table.insert(pending[uri], co)
    else
      pending[uri] = { co }
      head_status(uri, function(status)
        vim.schedule(function()
          if status ~= 0 then
            cache[uri] = status == 200 -- don't cache network failures
          end
          local waiters = pending[uri]
          pending[uri] = nil
          for _, w in ipairs(waiters) do
            coroutine.resume(w, status == 200)
          end
        end)
      end)
    end
    if not coroutine.yield() then
      return nil
    end
  elseif not cache[uri] then
    return nil
  end

  return vim.tbl_extend('force', { uri = uri }, schema)
end
