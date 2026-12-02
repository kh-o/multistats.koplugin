std = "luajit"
max_line_length = 180
unused_args = false
ignore = { "211/_.*" }
globals = { "G_reader_settings" }
read_globals = { "describe", "it", "before_each", "after_each", "assert", "spy", "stub", "pending" }
exclude_files = { ".luarocks", "lua_modules" }
