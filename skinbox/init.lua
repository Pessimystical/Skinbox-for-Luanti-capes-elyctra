local store = core.get_mod_storage()
local F = core.formspec_escape
local skins = core.deserialize(store:get_string("skins")) or {}
local drafts = {}
local picker = core.settings:get("skinbox.picker_url") or
  "https://vulfepackv.github.io/Skinbox-for-Luanti/"
local worn = core.deserialize(store:get_string("worn")) or {}
local mcl = core.global_exists("mcl_player")

-- Returns clean base64 if it is a 64x32 PNG
local function check(code)
  code = (code or ""):gsub("%s", "")
  if #code > 20000 then return nil, "That skin code is too large." end
  local raw = core.decode_base64(code)
  if not raw or raw:sub(1, 8) ~= "\137PNG\r\n\26\n" then
    return nil, "Paste the code from the skin picker."
  end
  local function u32(i)
    local a, b, c, d = raw:byte(i, i + 3)
    if not d then return 0 end
    return a * 16777216 + b * 65536 + c * 256 + d
  end
  if u32(17) ~= 64 or u32(21) ~= 32 then return nil, "The skin must be 64x32." end
  return code
end

local function esc(s) return (s:gsub("[\\^:]", "\\%0")) end

-- Crop the front of the right arm and place it in a 16x16 hand image
local function arm_image(code)
  local arm = "[combine:4x12:-44,-20=" .. esc("[png:" .. code)
    .. "^[transformFY" -- hand at the top, shoulder at the bottom
  return "[combine:16x16:8,4=" .. esc(arm)
end

local function set_model(player, texture)
  if core.global_exists("player_api") then
    player_api.set_texture(player, 1, texture)
  else
    player:set_properties({textures = {texture}})
  end
end

local hand3d = {} -- skin code -> hand node name prefix
local function mode(player)
  return core.is_creative_enabled(player:get_player_name()) and "crea" or "surv"
end

local wear, unwear

if mcl then
  -- Mineclonia and VoxeLibre: copy the game's hand node for each known skin.
  -- Nodes can only be registered while the server is starting.
  local templates = {}
  for id, def in pairs(core.registered_nodes) do
    if id:find("^mcl_meshhand:") and def.mesh == "mcl_meshhand.b3d" then
      local m = id:match("_male_(%a+)$") or id:match(":hand_(%a+)$")
      if m then templates[m] = def end
    end
  end

  local function register(code)
    if hand3d[code] or not (templates.surv and templates.crea) then return end
    local prefix = "skinbox:h_" .. core.sha1(code) .. "_"
    for m, template in pairs(templates) do
      local def = table.copy(template)
      def.tiles = {"[png:" .. code}
      core.register_node(prefix .. m, def)
    end
    hand3d[code] = prefix
  end
  for _, s in pairs(skins) do register(s.code) end
  for _, code in pairs(worn) do register(code) end

  local function set_hand(player)
    local code = player:get_meta():get_string("skinbox:code")
    if code == "" then return end
    local inv = player:get_inventory()
    local hand = inv:get_stack("hand", 1)
    if hand:is_empty() then return end
    local meta = hand:get_meta():to_table()
    meta.fields.wield_image = nil
    if hand3d[code] then
      hand = ItemStack(hand3d[code] .. mode(player))
      hand:get_meta():from_table(meta)
    else
      -- Flat arm until the next server restart
      hand:get_meta():set_string("wield_image", arm_image(code))
    end
    inv:set_stack("hand", 1, hand)
  end

  -- Stop the game from painting its own skin over ours
  local game_set_skin = mcl_player.player_set_skin
  function mcl_player.player_set_skin(player, texture)
    local code = player:get_meta():get_string("skinbox:code")
    if code ~= "" then texture = "[png:" .. code end
    return game_set_skin(player, texture)
  end

  -- These run after the game's own hand updates
  if mcl_player.register_on_visual_change then
    mcl_player.register_on_visual_change(set_hand)
  end
  if core.global_exists("mcl_gamemode") then
    mcl_gamemode.register_on_gamemode_change(set_hand)
  end

  wear = function(player, code)
    mcl_player.player_set_skin(player, "[png:" .. code)
    set_hand(player)
  end

  unwear = function(player)
    if core.global_exists("mcl_skins") and mcl_skins.update_player_skin then
      mcl_skins.update_player_skin(player)
    else
      mcl_player.player_set_skin(player, "character.png")
    end
    if core.global_exists("mcl_meshhand") then
      mcl_meshhand.update_player(player)
    end
  end
else
  local base = core.registered_items[""] or {}
  core.register_craftitem("skinbox:hand", {
    description = "Skin hand",
    inventory_image = "blank.png",
    wield_scale = {x = 1, y = 1, z = 2.5},
    tool_capabilities = base.tool_capabilities,
    range = base.range,
    groups = {not_in_creative_inventory = 1},
  })

  -- 3d_armor repaints players from its own copy of the skin, so feed it ours
  local uses_armor = core.global_exists("armor") and armor.update_player_visuals
  if uses_armor then
    local game_visuals = armor.update_player_visuals
    armor.update_player_visuals = function(self, player)
      local entry = player and self.textures[player:get_player_name()]
      local code = player and player:get_meta():get_string("skinbox:code")
      if entry and code ~= "" then entry.skin = "[png:" .. code end
      return game_visuals(self, player)
    end
  end

  wear = function(player, code)
    set_model(player, "[png:" .. code)
    if uses_armor then armor:update_player_visuals(player) end
    local inv = player:get_inventory()
    inv:set_size("hand", 1)
    local hand = ItemStack("skinbox:hand")
    hand:get_meta():set_string("wield_image", arm_image(code))
    inv:set_stack("hand", 1, hand)
  end

  unwear = function(player)
    set_model(player, "character.png")
    local name = player:get_player_name()
    if uses_armor and armor.textures[name] then
      armor.textures[name].skin = armor:get_player_skin(name)
      armor:update_player_visuals(player)
    end
    player:get_inventory():set_size("hand", 0)
  end
end

local function show(name, msg)
  local d = drafts[name] or {}
  drafts[name] = d
  local ids, rows = {}, {}
  for id in pairs(skins) do ids[#ids + 1] = id end
  table.sort(ids)
  for i, id in ipairs(ids) do
    rows[i] = F(id .. " by " .. skins[id].author)
  end
  d.ids = ids
  core.show_formspec(name, "skinbox:menu", table.concat({
    "formspec_version[6]size[14,10]",
    "label[0.5,0.5;Saved skins]",
    "textlist[0.5,0.8;5,6.4;list;", table.concat(rows, ","), "]",
    "button_url[0.5,7.4;5,0.8;picker;Open skin picker;", F(picker), "]",
    "field[6,0.8;7.5,0.8;name;Skin name;", F(d.name or ""), "]",
    "field[6,2.1;7.5,0.8;author;Author;", F(d.author or name), "]",
    "field[6,3.4;7.5,0.8;desc;Description;", F(d.desc or ""), "]",
    "textarea[6,4.7;7.5,3.5;code;Skin code (paste from the skin picker);",
    F(d.code or ""), "]",
    "button[6,8.5;2.3,0.9;submit;Submit]",
    "button[8.6,8.5;2.3,0.9;apply;Apply]",
    "button[11.2,8.5;2.3,0.9;reset;Reset]",
    "label[0.5,9;", F(msg or "Pick a saved skin or paste a new one."), "]",
  }))
end

-- Mineclonia and VoxeLibre already use /skin for their own editor
core.register_chatcommand(mcl and "skinbox" or "skin", {
  description = "Open the skin menu",
  func = function(name)
    if not core.get_player_by_name(name) then return false, "Join the game first." end
    show(name)
    return true
  end,
})

core.register_on_player_receive_fields(function(player, form, f)
  if form ~= "skinbox:menu" then return end
  local name = player:get_player_name()
  local d = drafts[name]
  if not d then return true end
  for _, k in ipairs({"name", "author", "desc", "code"}) do
    if f[k] then d[k] = f[k]:sub(1, k == "code" and 20001 or 200) end
  end

  local event = f.list and core.explode_textlist_event(f.list)
  if event and (event.type == "CHG" or event.type == "DCL") then
    local id = d.ids[event.index]
    local s = skins[id]
    if s then
      d.name, d.author, d.desc, d.code = id, s.author, s.desc, s.code
      show(name, "Loaded " .. id .. ". Press Apply to wear it.")
    end
  elseif f.apply then
    local code, err = check(d.code)
    if code then
      player:get_meta():set_string("skinbox:code", code)
      wear(player, code)
      worn[name] = code
      store:set_string("worn", core.serialize(worn))
    end
    show(name, err or ((mcl and not hand3d[d.code:gsub("%s", "")])
      and "Applied. Restart the server for the 3D arm." or "Skin applied."))
  elseif f.submit then
    local code, err = check(d.code)
    local id = (d.name or ""):trim()
    local old = skins[id]
    if not code then
      show(name, err)
    elseif id == "" then
      show(name, "Give the skin a name.")
    elseif old and old.owner ~= name and
        not core.check_player_privs(name, {server = true}) then
      show(name, "Someone else already uses that name.")
    else
      skins[id] = {author = d.author, desc = d.desc, code = code, owner = name}
      store:set_string("skins", core.serialize(skins))
      show(name, "Saved to the server.")
    end
  elseif f.reset then
    player:get_meta():set_string("skinbox:code", "")
    unwear(player)
    worn[name] = nil
    store:set_string("worn", core.serialize(worn))
    show(name, "Back to the default skin.")
  end
  return true
end)

core.register_on_joinplayer(function(player)
  local code = player:get_meta():get_string("skinbox:code")
  if code == "" then return end
  wear(player, code)
  -- The games finish setting up their own visuals shortly after joining
  local name = player:get_player_name()
  core.after(1, function()
    local p = core.get_player_by_name(name)
    if p and p:get_meta():get_string("skinbox:code") == code then wear(p, code) end
  end)
end)

core.register_on_leaveplayer(function(player)
  drafts[player:get_player_name()] = nil
end)
