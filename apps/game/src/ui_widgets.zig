//! Retain Orx objects across frames and screens. Widget coordinates and text cell heights are in camera units.
const std = @import("std");
const orx = @import("orx");

//----------------------------------------------------------------------------------------------------------------------
const c = orx.c;
const Color = orx.Color;

//======================================================================================================================
// Observatory palette
//======================================================================================================================
pub const cyan = rgb(0x6ce5f5);
pub const amber = rgb(0xf59e6c);
pub const gold = rgb(0xf6d28b);
pub const coral = rgb(0xf2746b);
pub const primary = rgb(0xf1f7fc);
pub const secondary = rgb(0x9bb0c9);
pub const muted = rgb(0x5c708a);
pub const border = rgb(0x334862);
const elevated = rgb(0x1e293b);
const hover = rgb(0x273549);
const pressed = rgb(0x162032);
const disabled = rgb(0x131a26).withAlpha(0.55);

//----------------------------------------------------------------------------------------------------------------------
fn rgb(hex: u24) Color {
    return .rgba8(@truncate(hex >> 16), @truncate(hex >> 8), @truncate(hex), 255);
}

//======================================================================================================================
// Address entry and keyboard input
//======================================================================================================================
pub const Address = struct {
    const initial = "127.0.0.1:27015";
    const capacity = "255.255.255.255:65535".len;

    bytes: [capacity]u8 = initial.* ++ @as([capacity - initial.len]u8, @splat(0)),
    len: usize = initial.len,
    selected: bool = false,

    pub fn value(self: *const Address) []const u8 {
        return self.bytes[0..self.len];
    }

    pub fn set(self: *Address, text: []const u8) void {
        self.len = 0;
        self.edit(text, false);
    }

    fn edit(self: *Address, text: []const u8, erase: bool) void {
        if (erase) {
            self.len = if (self.selected) 0 else self.len -| 1;
            self.selected = false;
        }
        for (text) |byte| {
            if (!std.ascii.isDigit(byte) and byte != '.' and byte != ':') continue;
            if (self.selected) self.len = 0;
            self.selected = false;
            if (self.len == capacity) break;
            self.bytes[self.len] = byte;
            self.len += 1;
        }
    }
};

//----------------------------------------------------------------------------------------------------------------------
fn keyDown(key: c.orxKEYBOARD_KEY) bool {
    return orx.runtime.toBool(c.orxKeyboard_IsKeyPressed(key));
}

//======================================================================================================================
// Retained objects
//======================================================================================================================
pub const Panel = enum { main, modal, card, banner, badge };

//----------------------------------------------------------------------------------------------------------------------
pub const Button = enum { primary, secondary, small, tier };

//----------------------------------------------------------------------------------------------------------------------
const Slot = struct {
    object: orx.Object,
    position: ?orx.Vec3 = null,
    scale: ?orx.Vec3 = null,
    color: ?Color = null,

    fn show(self: *Slot, position: orx.Vec3, scale: orx.Vec3, color: Color) !void {
        if (self.position == null or !std.meta.eql(self.position.?, position)) {
            try self.object.setPosition(position);
            self.position = position;
        }
        if (self.scale == null or !std.meta.eql(self.scale.?, scale)) {
            try self.object.setScale(scale);
            self.scale = scale;
        }
        if (self.color == null or !std.meta.eql(self.color.?, color)) {
            try self.object.setColor(color);
            self.color = color;
        }
        if (!self.object.isEnabled()) try self.object.enable(true);
    }
};

//----------------------------------------------------------------------------------------------------------------------
pub const Widgets = struct {
    slots: [128]Slot = undefined,
    count: usize = 0,
    used: usize = 0,

    mouse: ?orx.Vec2 = null,
    clicked: bool = false,
    escape: bool = false,
    high: bool = false,
    low: bool = false,
    toggle: bool = false,
    skip: bool = false,

    typed: []const u8 = "",
    erase: bool = false,
    repeat_at: f64 = 0,
    enter: bool = false,
    enter_down: bool = false,

    pub fn deinit(self: *Widgets) void {
        for (self.slots[0..self.count]) |slot| slot.object.delete() catch {};
        self.* = .{};
    }

    pub fn begin(self: *Widgets, mouse: ?orx.Vec2) void {
        self.used = 0;
        self.mouse = mouse;
        self.clicked = orx.input.hasBeenActivated("Click");
        self.escape = orx.input.hasBeenActivated("Back");
        self.high = orx.input.hasBeenActivated("TierHigh");
        self.low = orx.input.hasBeenActivated("TierLow");
        self.toggle = orx.input.hasBeenActivated("Observe");
        self.skip = orx.input.hasBeenActivated("Skip");

        // Drain even outside the lobby so shortcut keys cannot leak into a later edit.
        self.typed = orx.runtime.string(c.orxKeyboard_ReadString());
        const enter = keyDown(c.orxKEYBOARD_KEY_ENTER) or keyDown(c.orxKEYBOARD_KEY_NUMPAD_ENTER);
        self.enter = enter and !self.enter_down;
        self.enter_down = enter;
        const now = c.orxSystem_GetTime();
        const backspace = keyDown(c.orxKEYBOARD_KEY_BACKSPACE);
        self.erase = backspace and now >= self.repeat_at;
        if (self.erase) self.repeat_at = now + @as(f64, if (self.repeat_at == 0) 0.4 else 0.05);
        if (!backspace) self.repeat_at = 0;
    }

    pub fn end(self: *Widgets) !void {
        for (self.slots[self.used..self.count]) |slot| {
            if (slot.object.isEnabled()) try slot.object.enable(false);
        }
    }

    // Keep the visible prefix in painter's order. A stable screen finds every template at its existing index.
    fn acquire(self: *Widgets, section: [:0]const u8) !*Slot {
        if (self.used == self.slots.len) return error.WidgetCapacity;
        const slot = &self.slots[self.used];
        defer self.used += 1;
        for (self.slots[self.used..self.count]) |*candidate| {
            if (std.mem.eql(u8, candidate.object.getName(), section)) {
                if (candidate != slot) std.mem.swap(Slot, slot, candidate);
                return slot;
            }
        }
        if (self.count == self.slots.len) return error.WidgetCapacity;
        const next = &self.slots[self.count];
        next.* = .{ .object = try orx.Object.createFromConfig(section) };
        self.count += 1;
        if (next != slot) std.mem.swap(Slot, slot, next);
        return slot;
    }

    fn position(self: *const Widgets, x: f32, y: f32) orx.Vec3 {
        return .{ .x = x, .y = y, .z = 9 - @as(f32, @floatFromInt(self.used)) / 16 };
    }

    pub fn label(self: *Widgets, text: []const u8, x: f32, y: f32, height: f32, color: Color) !void {
        if (text.len == 0) return;
        const slot = try self.acquire("UiLabel");
        if (!std.mem.eql(u8, slot.object.getTextString(), text)) {
            var buf: [128]u8 = undefined;
            try slot.object.setTextString(try std.fmt.bufPrintSentinel(&buf, "{s}", .{text}, 0));
        }
        const scale = height / 40;
        try slot.show(self.position(x, y), .{ .x = scale, .y = scale, .z = 1 }, color);
    }

    pub fn sprite(
        self: *Widgets,
        section: [:0]const u8,
        x: f32,
        y: f32,
        width: f32,
        height: f32,
        color: Color,
    ) !void {
        const slot = try self.acquire(section);
        const size = slot.object.getSize() orelse return error.MissingGraphic;
        if (size.x <= 0 or size.y <= 0) return error.EmptyGraphic;
        const scale: orx.Vec3 = .{ .x = width / size.x, .y = height / size.y, .z = 1 };
        try slot.show(self.position(x, y), scale, color);
    }

    pub fn rect(self: *Widgets, x: f32, y: f32, width: f32, height: f32, color: Color) !void {
        try self.sprite("UiRect", x, y, width, height, color);
    }

    // Tint two copies of the same white bevel independently, keeping the border in logical pixels.
    fn framed(
        self: *Widgets,
        section: [:0]const u8,
        x: f32,
        y: f32,
        width: f32,
        height: f32,
        fill: Color,
        accent: ?Color,
    ) !void {
        const inset: f32 = if (accent != null) 4 else 3;
        const edge = accent orelse border.withAlpha(fill.a);
        try self.sprite(section, x, y, width, height, edge);
        try self.sprite(section, x, y, width - inset, height - inset, fill);
    }

    pub fn panel(self: *Widgets, style: Panel, x: f32, y: f32, accent: ?Color) !void {
        switch (style) {
            .main => try self.sprite("ui_panel_main", x, y, 520, 940, .{}),
            .modal => try self.sprite("ui_panel_modal", x, y, 640, 520, .{}),
            .banner => try self.sprite("ui_panel_banner", x, y, 860, 64, .{}),
            .card => try self.framed("ui_panel_card", x, y, 460, 124, elevated, accent),
            .badge => try self.pill(x, y, 148, accent),
        }
    }

    pub fn pill(self: *Widgets, x: f32, y: f32, width: f32, accent: ?Color) !void {
        try self.framed("ui_badge_pill", x, y, width, 30, pressed, accent);
    }

    pub fn button(
        self: *Widgets,
        style: Button,
        x: f32,
        y: f32,
        text: []const u8,
        enabled: bool,
        accent: ?Color,
    ) !bool {
        const Shape = struct { [:0]const u8, f32, f32, f32 };
        const section, const width, const height, const font = switch (style) {
            .primary => Shape{ "ui_btn_primary", 360, 64, 32 },
            .secondary => Shape{ "ui_btn_secondary", 220, 52, 28 },
            .small => Shape{ "ui_btn_small", 136, 44, 25 },
            .tier => Shape{ "ui_tier_card", 216, 136, 0 },
        };
        const over = enabled and if (self.mouse) |p|
            @abs(p.x - x) <= width / 2 and @abs(p.y - y) <= height / 2
        else
            false;
        const down = over and orx.input.isActive("Click");
        const fill = if (!enabled) disabled else if (down) pressed else if (over) hover else elevated;
        const edge = if (!enabled) null else accent orelse if (over) cyan else null;
        try self.framed(section, x, y, width, height, fill, edge);
        if (font != 0 and text.len > 0) {
            const max_height = (width - 24) / (0.6 * @as(f32, @floatFromInt(text.len)));
            const ink = if (enabled) accent orelse primary else muted;
            try self.label(text, x, y, @min(font, max_height), ink);
        }
        return over and self.clicked;
    }

    pub fn input(self: *Widgets, address: *Address, x: f32, y: f32, enabled: bool) !bool {
        if (enabled) {
            const ctrl = keyDown(c.orxKEYBOARD_KEY_LCTRL) or keyDown(c.orxKEYBOARD_KEY_RCTRL);
            if (ctrl and keyDown(c.orxKEYBOARD_KEY_A)) address.selected = true;
            if (self.clicked) address.selected = false;
            address.edit(self.typed, self.erase);
        }
        try self.framed("ui_input_box", x, y, 440, 56, pressed, if (enabled) cyan else null);
        const span = @as(f32, @floatFromInt(address.len)) * 18;
        if (enabled and address.selected and address.len > 0) {
            try self.rect(x, y, span, 36, cyan.withAlpha(0.2));
        } else if (enabled and @mod(c.orxSystem_GetTime(), 1) < 0.6) {
            try self.rect(x + span * 0.5 + 2, y, 2, 30, cyan);
        }
        try self.label(address.value(), x, y, 30, if (enabled) primary else secondary);
        return enabled and self.enter;
    }
};

//======================================================================================================================
// Tests
//======================================================================================================================
test "address editor accepts only IPv4 and port characters and respects cell capacity" {
    var field: Address = .{};
    try std.testing.expectEqualStrings("127.0.0.1:27015", field.value());
    field.edit("9", true);
    try std.testing.expectEqualStrings("127.0.0.1:27019", field.value());
    field.selected = true;
    field.edit("abc 255.255.255.255:655359", false);
    try std.testing.expectEqualStrings("255.255.255.255:65535", field.value());
    field.selected = true;
    field.edit("", true);
    field.edit("", true);
    try std.testing.expectEqualStrings("", field.value());
}
