-- Plain in Rex: "Open in Plain…" in the command palette, and shift+cmd+m.
-- Plain put this file here and replaces it when it changes: Plain --add-to-rex, Plain --remove-from-rex.
-- For another key, change Plain's line in init.lua: require("plugins.plain").setup{ key = "alt+cmd+m" }

local M = {}
local TERMINAL = "com.superlogical.terminal"

-- Finds Plain on the machine that has the tab, and asks it for the files that matter in a pane.
local ASK = [[
[ "$(uname)" = Darwin ] || { echo '{"say":"Plain runs only on a Mac","hint":"This tab is on another kind of machine."}'; exit; }
for app in "$1" /Applications/Plain.app/Contents/MacOS/Plain "$HOME/Applications/Plain.app/Contents/MacOS/Plain"; do
  [ -x "$app" ] && exec "$app" --rex-files "$2"
done
echo '{"say":"Plain is not on the Mac that has this tab","hint":"Put it in the Applications folder there, then try again."}'
]]

-- What Plain answers: one line of JSON, the last one printed. Nil, and what came instead, when there is none.
local function read(text)
  local line = (text or ""):match("([^\n]+)%s*$") or ""
  return rex.json.decode(line), line
end

local function ask(ctx)
  local command = { "/bin/sh", "-c", ASK, "plain", "@PLAIN@", ctx.block_id }
  if not ctx.server then
    local r = rex.exec(command, { timeout = 10 })
    return read(r and r.stdout)
  end
  -- rex.exec only runs on this Mac. There, the command runs in a terminal that no window shows.
  local b = rex.session.new_block{ flavor = TERMINAL .. ".shell", options = {
    shell = "none", login = false, command = command, exit = { on_completion = false }, size = { columns = 1000, rows = 50 } } }
  if not b then return nil, "" end
  local answer, line
  for _ = 1, 100 do
    rex.exec({ "/bin/sleep", "0.1" })
    local r = rex.block.call(TERMINAL, "format", { block_id = b.block_id, trim = true, unwrap = true })
    answer, line = read(r and r.content)
    if answer or line:find("unknown command", 1, true) then break end
  end
  rex.call("block.close", { session_id = ctx.session_id, block_id = b.block_id })
  return answer, line
end

-- Said where you look: in the palette, or as the result of `rex do`.
local function say(ctx, text, hint)
  if ctx.origin == "api" then return { message = text .. ". " .. hint } end
  rex.ui.pick{ title = "Plain", items = { { id = "close", title = text, subtitle = hint } } }
end

-- When its list closes, the app gives the focus back to the pane it came from, some 0.3 s after the pick.
-- Then the file's pane takes it again, once. A pane you go to meanwhile keeps it.
local function keep_in_front(ctx, block_id)
  for _ = 1, 20 do
    rex.exec({ "/bin/sleep", "0.1" })
    local view = rex.session.view{}
    for _, window in ipairs(view and view.windows or {}) do
      if window.window_id == view.active_window_id and window.focused_block_id == ctx.block_id then
        rex.session.focus_block{ block_id = block_id }
        return
      end
    end
  end
end

local function run(ctx)
  if not ctx.block_id then return say(ctx, "No pane is in front", "Click in your agent's pane, then try again.") end
  local answer, line = ask(ctx)
  if not answer then
    if line:find("unknown command", 1, true) then
      return say(ctx, "Plain is too old for this", "Update it on the Mac that has this tab, then try again.")
    end
    return say(ctx, "Plain did not answer", "Try again in a moment.")
  end
  if answer.say then return say(ctx, answer.say, answer.hint) end

  local file, why = rex.ui.pick{ title = "Open in Plain", placeholder = "Filter files", items = answer.items }
  if not file then
    if why ~= "cancelled" and why ~= "timeout" then error("Rex could not show the list. Update Rex, then try again.", 0) end
    return
  end
  -- Already open in this tab: go there. A pane closed meanwhile is opened again.
  local open = answer.open[file]
  if open and rex.session.focus_block{ block_id = open } then
    if open ~= ctx.block_id then keep_in_front(ctx, open) end
    return
  end
  local made, err = rex.session.new_split{
    anchor_id = ctx.block_id, side = "after", focus = true,
    -- Beside the agent. From a Plain pane, under it: the agent keeps its width.
    direction = answer.below and "vertical" or "horizontal",
    layout = rex.layout.block{ flavor = TERMINAL .. ".shell", options = {
      shell = "none", login = false, cwd = answer.folder, command = { answer.plain, "--pane", file } } },
  }
  if not made then error(err, 0) end
  keep_in_front(ctx, made.block_ids[1])
end

function M.setup(options)
  rex.action{
    name = "plain_open",
    title = "Open in Plain…",
    description = "A Markdown file, in a pane beside your agent",
    keywords = "markdown md file edit note review",
    run = run,
  }
  local key = options and options.key
  if key then
    rex.bind(key, "plain_open")
  elseif #rex.bindings{ key = "shift+cmd+m" } == 0 then   -- a key you already use stays yours
    rex.bind("shift+cmd+m", "plain_open")
  end
end

return M
