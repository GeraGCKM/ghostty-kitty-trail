//! GTK composition on the main thread. The terminal texture and its renderer
//! are independent of this overlay.
const std = @import("std");
const gdk = @import("gdk");
const glib = @import("glib");
const graphene = @import("graphene");
const gtk = @import("gtk");
const c = @import("gtk_c");
const global = @import("../../global.zig");
const Animation = @import("../../renderer/CursorTrail.zig");
const scale_util = @import("scale.zig");

const Self = @This();

animation: Animation = .{},
sample: Animation.Sample = .{},
clip: graphene.Rect = undefined,
cursor: ?Animation.Rect = null,
scale: f32 = 1,
surface_id: u64 = 0,
tick_id: c_uint = 0,
deadline_id: c_uint = 0,
owner: *gtk.Widget = undefined,

pub fn observe(
    self: *Self,
    owner: *gtk.Widget,
    tab: *gtk.Widget,
    surface: *gtk.Widget,
    id: u64,
    sample: Animation.Sample,
) void {
    if (sample.hold_ms == 0) {
        self.reset(owner);
        return;
    }

    var clip: graphene.Rect = undefined;
    if (tab.computeBounds(owner, &clip) == 0 or
        clip.f_size.f_width <= 0 or clip.f_size.f_height <= 0) return;
    var origin: graphene.Point = undefined;
    if (surface.computePoint(owner, &.{ .f_x = 0, .f_y = 0 }, &origin) == 0) return;

    const layout = scale_util.widgetLayout(surface);
    const scale: f32 = @floatCast(layout.scale);
    if (self.surface_id != 0 and (scale != self.scale or !sameBounds(clip, self.clip)))
        self.reset(owner);
    if (self.surface_id == id and sample.width > 0 and self.sample.width > 0 and
        (sample.cell_width != self.sample.cell_width or sample.cell_height != self.sample.cell_height))
        self.reset(owner);

    self.owner = owner;
    self.clip = clip;
    self.scale = scale;

    const now: std.Io.Timestamp = .now(global.io(), .awake);
    if (sample.width > 0 and sample.height > 0) {
        const snap = layout.snapOrigin();
        const min: Animation.Point = .{
            origin.f_x + @as(f32, @floatCast(snap.x)) + sample.x / scale,
            origin.f_y + @as(f32, @floatCast(snap.y)) + sample.y / scale,
        };
        const rect: Animation.Rect = .{
            .min = min,
            .max = min + Animation.Point{ sample.width / scale, sample.height / scale },
        };
        self.animation.observeSurface(id, rect, now);
        self.cursor = rect;
        self.sample = sample;
        self.surface_id = id;
    } else if (id == self.surface_id) {
        // DECTCEM suppresses the cursor, but the tail should still fade with
        // the previous geometry and color.
        self.sample.cursor_visible = false;
    } else {
        return;
    }

    self.cancelDeadline();
    if (self.tick_id != 0) return;
    self.advance(now);
    self.schedule(now);
}

pub fn pause(self: *Self, owner: *gtk.Widget) void {
    self.cancelDeadline();
    if (self.tick_id != 0) {
        owner.removeTickCallback(self.tick_id);
        self.tick_id = 0;
    }
    if (self.animation.active) owner.queueDraw();
    // Keep the last displayed geometry for a transition within this window.
    self.animation.active = false;
    self.animation.dirty = false;
    self.animation.candidate = null;
    self.cursor = null;
}

pub fn reset(self: *Self, owner: *gtk.Widget) void {
    self.pause(owner);
    self.* = .{};
}

fn advance(self: *Self, now: std.Io.Timestamp) void {
    self.animation.advanceAtScale(
        now,
        self.sample.cursor_visible,
        self.sample.hold_ms,
        .{ self.sample.threshold_x, self.sample.threshold_y },
        .{ self.sample.fast_decay, self.sample.slow_decay },
        Animation.Point{ self.sample.cell_width, self.sample.cell_height } / @as(Animation.Point, @splat(self.scale)),
        .{ self.clip.f_size.f_width, self.clip.f_size.f_height },
        self.scale,
    );
}

fn schedule(self: *Self, now: std.Io.Timestamp) void {
    if (self.animation.active) {
        self.owner.queueDraw();
        self.startTick();
    } else if (self.animation.dirty) {
        const elapsed = self.animation.candidate_since.durationTo(now).nanoseconds;
        const remaining = @as(i96, self.sample.hold_ms) * std.time.ns_per_ms - elapsed;
        const ms: c_uint = @intCast(@max(1, @divFloor(remaining + std.time.ns_per_ms - 1, std.time.ns_per_ms)));
        self.deadline_id = glib.timeoutAddFull(glib.PRIORITY_DEFAULT, ms, deadline, self, null);
    }
}

fn cancelDeadline(self: *Self) void {
    if (self.deadline_id != 0) {
        _ = glib.Source.remove(self.deadline_id);
        self.deadline_id = 0;
    }
}

fn deadline(data: ?*anyopaque) callconv(.c) c_int {
    const self: *Self = @ptrCast(@alignCast(data.?));
    self.deadline_id = 0;
    if (self.owner.getMapped() != 0) self.startTick();
    return 0;
}

fn startTick(self: *Self) void {
    self.tick_id = self.owner.addTickCallback(tick, self, null);
}

fn tick(owner: *gtk.Widget, _: *gdk.FrameClock, data: ?*anyopaque) callconv(.c) c_int {
    const self: *Self = @ptrCast(@alignCast(data.?));
    const now: std.Io.Timestamp = .now(global.io(), .awake);
    const was_active = self.animation.active;
    self.advance(now);
    if (was_active or self.animation.active) owner.queueDraw();
    if (self.animation.active) return 1;
    self.tick_id = 0;
    self.schedule(now);
    return 0;
}

pub fn snapshot(self: *const Self, snap: *gtk.Snapshot, clip: graphene.Rect) void {
    if (!self.animation.active or !sameBounds(clip, self.clip)) return;

    // Limit the Cairo node to the bounds of the moving quad. GTK caches the
    // terminal child nodes independently. The trail needs no GPU texture
    // readback, new shader, or changes to the terminal render thread.
    const corners = self.animation.corners;
    var min = corners[0];
    var max = corners[0];
    for (corners[1..]) |p| {
        min = @min(min, p);
        max = @max(max, p);
    }
    min = @max(@floor(min), Animation.Point{ clip.f_origin.f_x, clip.f_origin.f_y });
    max = @min(@ceil(max), Animation.Point{
        clip.f_origin.f_x + clip.f_size.f_width,
        clip.f_origin.f_y + clip.f_size.f_height,
    });
    if (@reduce(.Or, max <= min)) return;

    const bounds: c.graphene_rect_t = .{
        .origin = .{ .x = min[0], .y = min[1] },
        .size = .{ .width = max[0] - min[0], .height = max[1] - min[1] },
    };
    const cr = c.gtk_snapshot_append_cairo(@ptrCast(snap), &bounds) orelse return;
    defer c.cairo_destroy(cr);

    if (self.cursor orelse self.animation.target) |rect| {
        const cut_min = @max(min, rect.min);
        const cut_max = @min(max, rect.max);
        if (@reduce(.And, cut_max > cut_min)) {
            c.cairo_set_fill_rule(cr, c.CAIRO_FILL_RULE_EVEN_ODD);
            c.cairo_rectangle(cr, min[0], min[1], max[0] - min[0], max[1] - min[1]);
            c.cairo_rectangle(cr, cut_min[0], cut_min[1], cut_max[0] - cut_min[0], cut_max[1] - cut_min[1]);
            c.cairo_clip(cr);
            c.cairo_set_fill_rule(cr, c.CAIRO_FILL_RULE_WINDING);
        }
    }
    // Match the two triangles of Kitty's fan, including folded quads.
    // Equal winding draws their union without applying opacity twice.
    triangle(cr, corners[1], corners[3], corners[2]);
    triangle(cr, corners[1], corners[2], corners[0]);
    c.cairo_set_source_rgba(
        cr,
        @as(f64, @floatFromInt(self.sample.red)) / 255,
        @as(f64, @floatFromInt(self.sample.green)) / 255,
        @as(f64, @floatFromInt(self.sample.blue)) / 255,
        self.animation.opacity * (@as(f64, @floatFromInt(self.sample.alpha)) / 255),
    );
    c.cairo_fill(cr);
}

fn triangle(cr: *c.cairo_t, a: Animation.Point, b: Animation.Point, d: Animation.Point) void {
    const ab = b - a;
    const ad = d - a;
    const first, const second = if (ab[0] * ad[1] >= ab[1] * ad[0]) .{ b, d } else .{ d, b };
    c.cairo_move_to(cr, a[0], a[1]);
    c.cairo_line_to(cr, first[0], first[1]);
    c.cairo_line_to(cr, second[0], second[1]);
    c.cairo_close_path(cr);
}

fn sameBounds(a: graphene.Rect, b: graphene.Rect) bool {
    return a.f_origin.f_x == b.f_origin.f_x and a.f_origin.f_y == b.f_origin.f_y and
        a.f_size.f_width == b.f_size.f_width and a.f_size.f_height == b.f_size.f_height;
}
