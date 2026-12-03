--[[
Full-screen "Reading insights" style view of one person's summary:
sections with bold titles, rounded outlined cards, number tiles, a 7-day bar
chart and progress bars. Content flows into pages; swipe left/right to page,
swipe down (or Back) to close. Built only from stock KOReader widgets.
--]]
local Blitbuffer = require("ffi/blitbuffer")
local BottomContainer = require("ui/widget/container/bottomcontainer")
local CenterContainer = require("ui/widget/container/centercontainer")
local Device = require("device")
local Font = require("ui/font")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local InputContainer = require("ui/widget/container/inputcontainer")
local LeftContainer = require("ui/widget/container/leftcontainer")
local LineWidget = require("ui/widget/linewidget")
local ProgressWidget = require("ui/widget/progresswidget")
local RightContainer = require("ui/widget/container/rightcontainer")
local Size = require("ui/size")
local TextBoxWidget = require("ui/widget/textboxwidget")
local TextWidget = require("ui/widget/textwidget")
local TitleBar = require("ui/widget/titlebar")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local Layout = require("multistats/layout")
local Text = require("multistats/text")
local View = require("multistats/view")
local _ = require("gettext")
local T = require("ffi/util").template
local Screen = Device.screen

local GRAY_BORDER = Blitbuffer.COLOR_GRAY
local GRAY_TEXT = Blitbuffer.COLOR_GRAY_5
local BAR_TODAY = Blitbuffer.COLOR_BLACK
local BAR_OTHER = Blitbuffer.COLOR_GRAY_7
local BAR_EMPTY = Blitbuffer.COLOR_LIGHT_GRAY

local Insights = InputContainer:extend{
    summary = nil,      -- one received summary (schema 1)
    message = nil,      -- or a plain message for empty states
    title = nil,
    subtitle = nil,
    banner = nil,       -- optional warning line (e.g. "Reconnect Dropbox")
    on_menu = nil,      -- left title-bar icon callback (friends / sync)
    now = nil,
}

local function s(n) return Screen:scaleBySize(n) end

function Insights:init()
    self.width = Screen:getWidth()
    self.height = Screen:getHeight()
    self.pad = s(16)
    self.inner_w = self.width - 2 * self.pad
    self.f_section = Font:getFace("cfont", 20)
    self.f_label = Font:getFace("cfont", 14)
    self.f_value = Font:getFace("cfont", 26)
    self.f_body = Font:getFace("cfont", 17)
    self.f_small = Font:getFace("cfont", 13)
    self.f_tiny = Font:getFace("cfont", 11)
    self.gap = s(10)
    self.card_pad = s(12)
    self.radius = s(10)
    self.border = Size.border.thin
    self.page = 1

    self.title_bar = TitleBar:new{
        width = self.width,
        fullscreen = true,
        align = "left",
        title = self.title or _("Multi stats"),
        subtitle = self.subtitle,
        with_bottom_line = true,
        left_icon = self.on_menu and "appbar.menu" or nil,
        left_icon_tap_callback = function() if self.on_menu then self.on_menu(self) end end,
        close_callback = function() self:onClose() end,
        show_parent = self,
    }

    self.dimen = Geom:new{ x = 0, y = 0, w = self.width, h = self.height }
    self.covers_fullscreen = true
    if Device:hasKeys() then
        self.key_events.Close = { { Device.input.group.Back } }
        self.key_events.NextPage = { { Device.input.group.PgFwd } }
        self.key_events.PrevPage = { { Device.input.group.PgBack } }
    end
    if Device:isTouchDevice() then
        self.ges_events.Swipe = { GestureRange:new{ ges = "swipe", range = self.dimen } }
        self.ges_events.MultiSwipe = { GestureRange:new{ ges = "multiswipe", range = self.dimen } }
    end
    self:buildPages()
    self:renderPage()
end

-- Building blocks ---------------------------------------------------------

function Insights:text(str, face, max_w, opts)
    opts = opts or {}
    return TextWidget:new{
        text = str, face = face, bold = opts.bold, max_width = max_w,
        fgcolor = opts.color or Blitbuffer.COLOR_BLACK, padding = 0,
    }
end

function Insights:card(content, w, h)
    return FrameContainer:new{
        width = w, height = h,
        radius = self.radius, bordersize = self.border, color = GRAY_BORDER,
        background = Blitbuffer.COLOR_WHITE, padding = self.card_pad, margin = 0,
        content,
    }
end

function Insights:section(title, child)
    return VerticalGroup:new{ align = "left",
        VerticalSpan:new{ width = s(14) },
        self:text(title, self.f_section, self.inner_w, { bold = true }),
        VerticalSpan:new{ width = s(8) },
        child,
    }
end

--- A row of equal-width number tiles: { {label, value, sub}, ... }
function Insights:tiles(items)
    local n = #items
    local tile_w = math.floor((self.inner_w - (n - 1) * self.gap) / n)
    local text_w = tile_w - 2 * (self.card_pad + self.border)
    local contents, tallest = {}, 0
    for i, it in ipairs(items) do
        local g = VerticalGroup:new{ align = "left",
            self:text(it.label, self.f_label, text_w, { color = GRAY_TEXT }),
            VerticalSpan:new{ width = s(4) },
            self:text(it.value, self.f_value, text_w, { bold = true }),
        }
        if it.sub then
            g[#g + 1] = VerticalSpan:new{ width = s(2) }
            g[#g + 1] = self:text(it.sub, self.f_small, text_w, { color = GRAY_TEXT })
        end
        contents[i] = g
        tallest = math.max(tallest, g:getSize().h)
    end
    local row = HorizontalGroup:new{ align = "top" }
    for i, g in ipairs(contents) do
        if i > 1 then row[#row + 1] = HorizontalSpan:new{ width = self.gap } end
        -- top-align: pad shorter tiles at the bottom
        local padded = VerticalGroup:new{ align = "left", g,
            VerticalSpan:new{ width = tallest - g:getSize().h } }
        row[#row + 1] = self:card(LeftContainer:new{
            dimen = Geom:new{ w = text_w, h = tallest }, padded,
        }, tile_w)
    end
    return row
end

function Insights:barChart(days)
    local content_w = self.inner_w - 2 * (self.card_pad + self.border)
    local n = #days
    local col_w = math.floor(content_w / n)
    local bar_w = math.floor(col_w * 0.55)
    local max_h = s(90)
    local max_v = 0
    for _, d in ipairs(days) do max_v = math.max(max_v, d.sec) end
    local row = HorizontalGroup:new{ align = "bottom" }
    for _, d in ipairs(days) do
        local h = max_v > 0 and math.floor(max_h * d.sec / max_v) or 0
        local color = d.is_today and BAR_TODAY or BAR_OTHER
        if h < s(3) then h, color = s(3), BAR_EMPTY end
        local value = d.sec > 0 and Text.duration(d.sec) or ""
        local col = VerticalGroup:new{ align = "center",
            self:text(value, self.f_tiny, col_w, { color = GRAY_TEXT }),
            VerticalSpan:new{ width = s(3) },
            BottomContainer:new{
                dimen = Geom:new{ w = col_w, h = max_h },
                CenterContainer:new{
                    dimen = Geom:new{ w = col_w, h = h },
                    LineWidget:new{ background = color, dimen = Geom:new{ w = bar_w, h = h } },
                },
            },
            VerticalSpan:new{ width = s(4) },
            self:text(d.label, self.f_small, col_w, { bold = d.is_today }),
        }
        row[#row + 1] = CenterContainer:new{ dimen = Geom:new{ w = col_w, h = col:getSize().h }, col }
    end
    return row
end

function Insights:bookRow(b, w, show_bar)
    local right = self:text(b.progress and (b.progress .. "%") or "", self.f_body, s(80), { bold = true })
    local left_w = w - right:getSize().w - s(8)
    local left = VerticalGroup:new{ align = "left",
        self:text(b.title or "?", self.f_body, left_w, { bold = true }),
    }
    local sub = b.authors or ""
    if b.read_sec then
        sub = (sub ~= "" and (sub .. " · ") or "") .. Text.duration(b.read_sec)
    end
    if sub ~= "" then left[#left + 1] = self:text(sub, self.f_small, left_w, { color = GRAY_TEXT }) end
    local line_h = left:getSize().h
    local g = VerticalGroup:new{ align = "left",
        HorizontalGroup:new{ align = "center",
            LeftContainer:new{ dimen = Geom:new{ w = left_w + s(8), h = line_h }, left },
            RightContainer:new{ dimen = Geom:new{ w = right:getSize().w, h = line_h }, right },
        },
    }
    if show_bar and b.progress then
        g[#g + 1] = VerticalSpan:new{ width = s(6) }
        g[#g + 1] = ProgressWidget:new{
            width = w, height = s(8), percentage = b.progress / 100,
            margin_h = 0, margin_v = 0, radius = s(4), bordersize = 0,
            bgcolor = BAR_EMPTY, fillcolor = BAR_TODAY,
        }
    end
    return g
end

function Insights:separator(w)
    return CenterContainer:new{
        dimen = Geom:new{ w = w, h = s(17) },
        LineWidget:new{ background = BAR_EMPTY, dimen = Geom:new{ w = w, h = Size.line.thin } },
    }
end

-- Pages -------------------------------------------------------------------

--- The screen is two fixed pages. Page 1: At a glance, Last 7 days and up to
--- 3 books currently being read. Page 2: All time and as many of the other
--- books as fit. Book lists are { list = true, ... } and are filled to fit
--- by buildPages; everything else is a widget.
function Insights:pageSpecs()
    if self.message or not self.summary then
        return { { CenterContainer:new{
            dimen = Geom:new{ w = self.inner_w, h = s(300) },
            TextBoxWidget:new{
                text = self.message or _("Nothing to show yet."),
                face = self.f_body, width = self.inner_w, alignment = "center",
            },
        } } }
    end
    local v = View.derive(self.summary, self.now or os.time())
    local text_w = self.inner_w - 2 * (self.card_pad + self.border)

    local week_sub
    if v.prev_week_sec > 0 or v.week_sec > 0 then
        week_sub = T(_("Last week: %1"), Text.duration(v.prev_week_sec))
    end
    local glance = self:section(_("At a glance"), self:tiles{
        { label = _("Today"), value = Text.duration(v.today_sec) },
        { label = _("This week"), value = Text.duration(v.week_sec), sub = week_sub },
        { label = _("Streak"), value = T(v.streak_days == 1 and _("%1 day") or _("%1 days"), v.streak_days) },
    })

    local chart = self:section(_("Last 7 days"), self:card(VerticalGroup:new{ align = "left",
        self:barChart(v.last7),
        VerticalSpan:new{ width = s(8) },
        self:text(T(_("%1 a day on average · %2 of the last 30 days"), Text.duration(v.avg30_sec), v.active30),
            self.f_small, text_w, { color = GRAY_TEXT }),
    }))

    local reading
    if #v.reading > 0 then
        reading = { list = true, books = v.reading, show_bar = true, max = View.MAX_READING,
            title = _("Currently reading") }
    else
        reading = self:section(_("Currently reading"), self:card(
            self:text(_("No books read in the last two weeks."), self.f_body, text_w, { color = GRAY_TEXT }), self.inner_w))
    end

    local all_time = self:section(_("All time"), self:tiles{
        { label = _("Reading time"), value = Text.duration(v.all_time_sec) },
        { label = _("Books"), value = tostring(v.book_count) },
    })

    -- books already listed under Currently reading aren't repeated
    local shown, others = {}, {}
    for _, b in ipairs(v.reading) do shown[b] = true end
    for _, b in ipairs(v.books) do
        if not shown[b] then others[#others + 1] = b end
    end

    local page2 = { all_time }
    if #others > 0 then
        page2[2] = { list = true, books = others, show_bar = false, title = _("More books") }
    end
    return { { glance, chart, reading }, page2 }
end

function Insights:buildPages()
    local footer_h = s(36)
    local banner_h = 0
    if self.banner then
        self.banner_widget = FrameContainer:new{
            width = self.width, bordersize = 0, padding = s(6), background = BAR_EMPTY,
            CenterContainer:new{
                dimen = Geom:new{ w = self.width - s(12), h = self.f_small.size + s(8) },
                self:text(self.banner, self.f_small, self.width - s(12), { bold = true }),
            },
        }
        banner_h = self.banner_widget:getSize().h
    end
    local avail = self.height - self.title_bar:getHeight() - footer_h - banner_h
    local row_w = self.inner_w - 2 * (self.card_pad + self.border)
    local sep_h = self:separator(row_w):getSize().h

    self.pages = {}
    for _, spec in ipairs(self:pageSpecs()) do
        local page, used = VerticalGroup:new{ align = "left" }, 0
        for _, b in ipairs(spec) do
            if b.list then
                -- build rows only as far as they fit on this page
                local rows = {}
                local head = self:section(b.title, self:card(VerticalGroup:new{})):getSize().h
                local n = Layout.fit(avail - used, head, sep_h, function(k)
                    local book = b.books[k]
                    if not book then return nil end
                    rows[k] = rows[k] or self:bookRow(book, row_w, b.show_bar)
                    return rows[k]:getSize().h
                end, b.max)
                if n > 0 then
                    local g = VerticalGroup:new{ align = "left" }
                    for k = 1, n do
                        if k > 1 then g[#g + 1] = self:separator(row_w) end
                        g[#g + 1] = rows[k]
                    end
                    local w = self:section(b.title, self:card(g))
                    page[#page + 1] = w
                    used = used + w:getSize().h
                end
            else
                page[#page + 1] = b
                used = used + b:getSize().h
            end
        end
        if #page > 0 then self.pages[#self.pages + 1] = page end
    end
    self.content_h = avail
    self.footer_h = footer_h
end

function Insights:renderPage()
    local page = self.pages[self.page]
    local footer_text = ""
    if #self.pages > 1 then
        footer_text = self.page < #self.pages
            and T(_("%1 / %2  ·  swipe left for more"), self.page, #self.pages)
            or T(_("%1 / %2"), self.page, #self.pages)
    end
    local body = VerticalGroup:new{ align = "left", self.title_bar }
    if self.banner_widget then body[#body + 1] = self.banner_widget end
    body[#body + 1] = HorizontalGroup:new{ align = "top",
        HorizontalSpan:new{ width = self.pad },
        page,
    }
    -- keep the footer pinned to the bottom of the screen
    body[#body + 1] = VerticalSpan:new{ width = math.max(0, self.content_h - page:getSize().h) }
    body[#body + 1] = CenterContainer:new{
        dimen = Geom:new{ w = self.width, h = self.footer_h },
        self:text(footer_text, self.f_small, self.inner_w, { color = GRAY_TEXT }),
    }
    self[1] = FrameContainer:new{
        width = self.width, height = self.height, padding = 0, margin = 0, bordersize = 0,
        background = Blitbuffer.COLOR_WHITE,
        body,
    }
    UIManager:setDirty(self, function() return "ui", self.dimen end)
end

function Insights:goTo(page)
    page = math.max(1, math.min(#self.pages, page))
    if page ~= self.page then
        self.page = page
        self:renderPage()
    end
end

function Insights:onNextPage() self:goTo(self.page + 1) return true end
function Insights:onPrevPage() self:goTo(self.page - 1) return true end

function Insights:onSwipe(_, ges)
    local dir = ges.direction
    if dir == "west" then return self:onNextPage()
    elseif dir == "east" then return self:onPrevPage()
    elseif dir == "south" then return self:onClose()
    end
end

function Insights:onMultiSwipe() return self:onClose() end

function Insights:onClose()
    UIManager:close(self, "flashui")
    return true
end

return Insights
