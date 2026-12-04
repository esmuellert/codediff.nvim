-- Public Lua API for codediff.nvim
local session = require("codediff.api.session")
local navigation = require("codediff.api.navigation")

return {
  open = navigation.open,
  get_session = session.get_session,
  get_files = session.get_files,
  select_file = navigation.select_file,
  jump_to = navigation.jump_to,
  set_keymap = navigation.set_keymap,
  refresh = session.refresh,
  parse_url = session.parse_url,
}
