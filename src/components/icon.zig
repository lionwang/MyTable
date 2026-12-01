//! Curated vector icon set for the TSX component library: `<Icon name="…"
//! size={16} />`. Paths are authored in a 24×24 space and stroked/filled by
//! the zui shape element, so they stay crisp at any size. The set is a
//! lucide-flavoured subset (no external icon dependency).

const std = @import("std");
const zui = @import("zui");
const element_mod = zui.element;
const skia = zui.skia;
const u = @import("ui.zig");
const Op = element_mod.PathOp;
const P = element_mod.Point;

fn box(l: f32, t: f32, r: f32, b: f32) element_mod.Box {
    return .{ .left = l, .top = t, .right = r, .bottom = b };
}

const check = [_]Op{
    .{ .move_to = .{ .x = 5, .y = 13 } },
    .{ .line_to = .{ .x = 10, .y = 18 } },
    .{ .line_to = .{ .x = 19, .y = 6 } },
};
const x_mark = [_]Op{
    .{ .move_to = .{ .x = 6, .y = 6 } },
    .{ .line_to = .{ .x = 18, .y = 18 } },
    .{ .move_to = .{ .x = 18, .y = 6 } },
    .{ .line_to = .{ .x = 6, .y = 18 } },
};
const chevron_down = [_]Op{
    .{ .move_to = .{ .x = 6, .y = 9 } },
    .{ .line_to = .{ .x = 12, .y = 15 } },
    .{ .line_to = .{ .x = 18, .y = 9 } },
};
const chevron_up = [_]Op{
    .{ .move_to = .{ .x = 6, .y = 15 } },
    .{ .line_to = .{ .x = 12, .y = 9 } },
    .{ .line_to = .{ .x = 18, .y = 15 } },
};
const chevron_left = [_]Op{
    .{ .move_to = .{ .x = 15, .y = 6 } },
    .{ .line_to = .{ .x = 9, .y = 12 } },
    .{ .line_to = .{ .x = 15, .y = 18 } },
};
const chevron_right = [_]Op{
    .{ .move_to = .{ .x = 9, .y = 6 } },
    .{ .line_to = .{ .x = 15, .y = 12 } },
    .{ .line_to = .{ .x = 9, .y = 18 } },
};
const chevrons_up_down = [_]Op{
    .{ .move_to = .{ .x = 7, .y = 15 } },
    .{ .line_to = .{ .x = 12, .y = 20 } },
    .{ .line_to = .{ .x = 17, .y = 15 } },
    .{ .move_to = .{ .x = 7, .y = 9 } },
    .{ .line_to = .{ .x = 12, .y = 4 } },
    .{ .line_to = .{ .x = 17, .y = 9 } },
};
const plus = [_]Op{
    .{ .move_to = .{ .x = 12, .y = 5 } },
    .{ .line_to = .{ .x = 12, .y = 19 } },
    .{ .move_to = .{ .x = 5, .y = 12 } },
    .{ .line_to = .{ .x = 19, .y = 12 } },
};
const minus = [_]Op{
    .{ .move_to = .{ .x = 5, .y = 12 } },
    .{ .line_to = .{ .x = 19, .y = 12 } },
};
const search = [_]Op{
    .{ .rrect = .{ .box = box(3, 3, 17, 17), .radius = 7 } },
    .{ .move_to = .{ .x = 15.5, .y = 15.5 } },
    .{ .line_to = .{ .x = 21, .y = 21 } },
};
const more_horizontal = [_]Op{
    .{ .rrect = .{ .box = box(3.4, 10.4, 6.6, 13.6), .radius = 1.6 } },
    .{ .rrect = .{ .box = box(10.4, 10.4, 13.6, 13.6), .radius = 1.6 } },
    .{ .rrect = .{ .box = box(17.4, 10.4, 20.6, 13.6), .radius = 1.6 } },
};
const calendar = [_]Op{
    .{ .rrect = .{ .box = box(3, 4, 21, 22), .radius = 2 } },
    .{ .move_to = .{ .x = 8, .y = 2 } },
    .{ .line_to = .{ .x = 8, .y = 6 } },
    .{ .move_to = .{ .x = 16, .y = 2 } },
    .{ .line_to = .{ .x = 16, .y = 6 } },
    .{ .move_to = .{ .x = 3, .y = 10 } },
    .{ .line_to = .{ .x = 21, .y = 10 } },
};
const clock = [_]Op{
    .{ .rrect = .{ .box = box(3, 3, 21, 21), .radius = 9 } },
    .{ .move_to = .{ .x = 12, .y = 7 } },
    .{ .line_to = .{ .x = 12, .y = 12 } },
    .{ .line_to = .{ .x = 16, .y = 14 } },
};
const user = [_]Op{
    .{ .rrect = .{ .box = box(7, 2.5, 17, 12.5), .radius = 5 } },
    .{ .move_to = .{ .x = 3.5, .y = 21.5 } },
    .{ .line_to = .{ .x = 3.5, .y = 18.5 } },
    .{ .quad_to = .{ .c = .{ .x = 3.5, .y = 15.5 }, .p = .{ .x = 6.5, .y = 15.5 } } },
    .{ .line_to = .{ .x = 17.5, .y = 15.5 } },
    .{ .quad_to = .{ .c = .{ .x = 20.5, .y = 15.5 }, .p = .{ .x = 20.5, .y = 18.5 } } },
    .{ .line_to = .{ .x = 20.5, .y = 21.5 } },
};
const lock = [_]Op{
    .{ .rrect = .{ .box = box(4.5, 10.5, 19.5, 21.5), .radius = 2 } },
    .{ .move_to = .{ .x = 8, .y = 10.5 } },
    .{ .line_to = .{ .x = 8, .y = 7.5 } },
    .{ .quad_to = .{ .c = .{ .x = 8, .y = 3 }, .p = .{ .x = 12, .y = 3 } } },
    .{ .quad_to = .{ .c = .{ .x = 16, .y = 3 }, .p = .{ .x = 16, .y = 7.5 } } },
    .{ .line_to = .{ .x = 16, .y = 10.5 } },
};
const eye = [_]Op{
    .{ .move_to = .{ .x = 2, .y = 12 } },
    .{ .quad_to = .{ .c = .{ .x = 7, .y = 5 }, .p = .{ .x = 12, .y = 5 } } },
    .{ .quad_to = .{ .c = .{ .x = 17, .y = 5 }, .p = .{ .x = 22, .y = 12 } } },
    .{ .quad_to = .{ .c = .{ .x = 17, .y = 19 }, .p = .{ .x = 12, .y = 19 } } },
    .{ .quad_to = .{ .c = .{ .x = 7, .y = 19 }, .p = .{ .x = 2, .y = 12 } } },
    .{ .close = {} },
    .{ .rrect = .{ .box = box(9, 9, 15, 15), .radius = 3 } },
};
const eye_off = [_]Op{
    .{ .move_to = .{ .x = 3, .y = 3 } },
    .{ .line_to = .{ .x = 21, .y = 21 } },
    .{ .move_to = .{ .x = 2, .y = 12 } },
    .{ .quad_to = .{ .c = .{ .x = 7, .y = 5 }, .p = .{ .x = 12, .y = 5 } } },
    .{ .quad_to = .{ .c = .{ .x = 17, .y = 5 }, .p = .{ .x = 22, .y = 12 } } },
    .{ .quad_to = .{ .c = .{ .x = 17, .y = 19 }, .p = .{ .x = 12, .y = 19 } } },
    .{ .quad_to = .{ .c = .{ .x = 7, .y = 19 }, .p = .{ .x = 2, .y = 12 } } },
    .{ .rrect = .{ .box = box(9, 9, 15, 15), .radius = 3 } },
};
const settings = [_]Op{
    .{ .rrect = .{ .box = box(3, 3, 21, 21), .radius = 9 } },
    .{ .rrect = .{ .box = box(8, 8, 16, 16), .radius = 4 } },
    .{ .move_to = .{ .x = 12, .y = 3 } },
    .{ .line_to = .{ .x = 12, .y = 6 } },
    .{ .move_to = .{ .x = 12, .y = 18 } },
    .{ .line_to = .{ .x = 12, .y = 21 } },
    .{ .move_to = .{ .x = 3, .y = 12 } },
    .{ .line_to = .{ .x = 6, .y = 12 } },
    .{ .move_to = .{ .x = 18, .y = 12 } },
    .{ .line_to = .{ .x = 21, .y = 12 } },
};
const inbox = [_]Op{
    .{ .move_to = .{ .x = 4, .y = 14 } },
    .{ .line_to = .{ .x = 4, .y = 19 } },
    .{ .line_to = .{ .x = 20, .y = 19 } },
    .{ .line_to = .{ .x = 20, .y = 14 } },
    .{ .move_to = .{ .x = 12, .y = 15 } },
    .{ .line_to = .{ .x = 12, .y = 4 } },
    .{ .move_to = .{ .x = 8, .y = 8 } },
    .{ .line_to = .{ .x = 12, .y = 4 } },
    .{ .line_to = .{ .x = 16, .y = 8 } },
};
const database = [_]Op{
    .{ .rrect = .{ .box = box(4, 3, 20, 21), .radius = 3 } },
    .{ .move_to = .{ .x = 4, .y = 9 } },
    .{ .line_to = .{ .x = 20, .y = 9 } },
    .{ .move_to = .{ .x = 4, .y = 15 } },
    .{ .line_to = .{ .x = 20, .y = 15 } },
};
const table = [_]Op{
    .{ .rrect = .{ .box = box(3, 4, 21, 20), .radius = 2 } },
    .{ .move_to = .{ .x = 3, .y = 10 } },
    .{ .line_to = .{ .x = 21, .y = 10 } },
    .{ .move_to = .{ .x = 9, .y = 10 } },
    .{ .line_to = .{ .x = 9, .y = 20 } },
};
const columns = [_]Op{
    .{ .rrect = .{ .box = box(3, 4, 21, 20), .radius = 2 } },
    .{ .move_to = .{ .x = 9, .y = 4 } },
    .{ .line_to = .{ .x = 9, .y = 20 } },
    .{ .move_to = .{ .x = 15, .y = 4 } },
    .{ .line_to = .{ .x = 15, .y = 20 } },
};
const refresh = [_]Op{
    .{ .move_to = .{ .x = 20, .y = 12 } },
    .{ .quad_to = .{ .c = .{ .x = 20, .y = 16.5 }, .p = .{ .x = 16.5, .y = 20 } } },
    .{ .quad_to = .{ .c = .{ .x = 12, .y = 21.5 }, .p = .{ .x = 8, .y = 20 } } },
    .{ .move_to = .{ .x = 4, .y = 12 } },
    .{ .quad_to = .{ .c = .{ .x = 4, .y = 7.5 }, .p = .{ .x = 7.5, .y = 4 } } },
    .{ .quad_to = .{ .c = .{ .x = 12, .y = 2.5 }, .p = .{ .x = 16, .y = 4 } } },
    .{ .move_to = .{ .x = 20, .y = 5 } },
    .{ .line_to = .{ .x = 20, .y = 9.5 } },
    .{ .line_to = .{ .x = 15.5, .y = 9.5 } },
    .{ .move_to = .{ .x = 4, .y = 19 } },
    .{ .line_to = .{ .x = 4, .y = 14.5 } },
    .{ .line_to = .{ .x = 8.5, .y = 14.5 } },
};
const play = [_]Op{
    .{ .move_to = .{ .x = 7, .y = 4 } },
    .{ .line_to = .{ .x = 20, .y = 12 } },
    .{ .line_to = .{ .x = 7, .y = 20 } },
    .{ .close = {} },
};
const download = [_]Op{
    .{ .move_to = .{ .x = 12, .y = 3 } },
    .{ .line_to = .{ .x = 12, .y = 15 } },
    .{ .move_to = .{ .x = 7, .y = 10 } },
    .{ .line_to = .{ .x = 12, .y = 15 } },
    .{ .line_to = .{ .x = 17, .y = 10 } },
    .{ .move_to = .{ .x = 5, .y = 21 } },
    .{ .line_to = .{ .x = 19, .y = 21 } },
};
const upload = [_]Op{
    .{ .move_to = .{ .x = 12, .y = 17 } },
    .{ .line_to = .{ .x = 12, .y = 5 } },
    .{ .move_to = .{ .x = 7, .y = 10 } },
    .{ .line_to = .{ .x = 12, .y = 5 } },
    .{ .line_to = .{ .x = 17, .y = 10 } },
    .{ .move_to = .{ .x = 5, .y = 21 } },
    .{ .line_to = .{ .x = 19, .y = 21 } },
};
const info = [_]Op{
    .{ .rrect = .{ .box = box(3, 3, 21, 21), .radius = 9 } },
    .{ .move_to = .{ .x = 12, .y = 11 } },
    .{ .line_to = .{ .x = 12, .y = 16 } },
    .{ .move_to = .{ .x = 12, .y = 7.5 } },
    .{ .line_to = .{ .x = 12, .y = 8 } },
};
const alert_triangle = [_]Op{
    .{ .move_to = .{ .x = 12, .y = 3 } },
    .{ .line_to = .{ .x = 22, .y = 20 } },
    .{ .line_to = .{ .x = 2, .y = 20 } },
    .{ .close = {} },
    .{ .move_to = .{ .x = 12, .y = 9 } },
    .{ .line_to = .{ .x = 12, .y = 14 } },
    .{ .move_to = .{ .x = 12, .y = 17 } },
    .{ .line_to = .{ .x = 12, .y = 17.5 } },
};
const alert_circle = [_]Op{
    .{ .rrect = .{ .box = box(3, 3, 21, 21), .radius = 9 } },
    .{ .move_to = .{ .x = 12, .y = 7 } },
    .{ .line_to = .{ .x = 12, .y = 13 } },
    .{ .move_to = .{ .x = 12, .y = 17 } },
    .{ .line_to = .{ .x = 12, .y = 17.5 } },
};
const check_circle = [_]Op{
    .{ .rrect = .{ .box = box(3, 3, 21, 21), .radius = 9 } },
    .{ .move_to = .{ .x = 8, .y = 12 } },
    .{ .line_to = .{ .x = 11, .y = 15 } },
    .{ .line_to = .{ .x = 16.5, .y = 9 } },
};
const x_circle = [_]Op{
    .{ .rrect = .{ .box = box(3, 3, 21, 21), .radius = 9 } },
    .{ .move_to = .{ .x = 9, .y = 9 } },
    .{ .line_to = .{ .x = 15, .y = 15 } },
    .{ .move_to = .{ .x = 15, .y = 9 } },
    .{ .line_to = .{ .x = 9, .y = 15 } },
};
const sun = [_]Op{
    .{ .rrect = .{ .box = box(8, 8, 16, 16), .radius = 4 } },
    .{ .move_to = .{ .x = 12, .y = 2 } },
    .{ .line_to = .{ .x = 12, .y = 4 } },
    .{ .move_to = .{ .x = 12, .y = 20 } },
    .{ .line_to = .{ .x = 12, .y = 22 } },
    .{ .move_to = .{ .x = 2, .y = 12 } },
    .{ .line_to = .{ .x = 4, .y = 12 } },
    .{ .move_to = .{ .x = 20, .y = 12 } },
    .{ .line_to = .{ .x = 22, .y = 12 } },
    .{ .move_to = .{ .x = 4.9, .y = 4.9 } },
    .{ .line_to = .{ .x = 6.3, .y = 6.3 } },
    .{ .move_to = .{ .x = 17.7, .y = 17.7 } },
    .{ .line_to = .{ .x = 19.1, .y = 19.1 } },
    .{ .move_to = .{ .x = 4.9, .y = 19.1 } },
    .{ .line_to = .{ .x = 6.3, .y = 17.7 } },
    .{ .move_to = .{ .x = 17.7, .y = 6.3 } },
    .{ .line_to = .{ .x = 19.1, .y = 4.9 } },
};
const moon = [_]Op{
    .{ .move_to = .{ .x = 20.5, .y = 14.5 } },
    .{ .quad_to = .{ .c = .{ .x = 18, .y = 20.5 }, .p = .{ .x = 11.5, .y = 20.5 } } },
    .{ .quad_to = .{ .c = .{ .x = 4, .y = 20.5 }, .p = .{ .x = 3.5, .y = 12 } } },
    .{ .quad_to = .{ .c = .{ .x = 3.2, .y = 6.5 }, .p = .{ .x = 8, .y = 3.5 } } },
    .{ .quad_to = .{ .c = .{ .x = 5.5, .y = 9.5 }, .p = .{ .x = 9.5, .y = 13 } } },
    .{ .quad_to = .{ .c = .{ .x = 13.5, .y = 18 }, .p = .{ .x = 20.5, .y = 14.5 } } },
    .{ .close = {} },
};
const panel_left = [_]Op{
    .{ .rrect = .{ .box = box(3, 4, 21, 20), .radius = 2 } },
    .{ .move_to = .{ .x = 9, .y = 4 } },
    .{ .line_to = .{ .x = 9, .y = 20 } },
};
const panel_right = [_]Op{
    .{ .rrect = .{ .box = box(3, 4, 21, 20), .radius = 2 } },
    .{ .move_to = .{ .x = 15, .y = 4 } },
    .{ .line_to = .{ .x = 15, .y = 20 } },
};
const menu = [_]Op{
    .{ .move_to = .{ .x = 3, .y = 6 } },
    .{ .line_to = .{ .x = 21, .y = 6 } },
    .{ .move_to = .{ .x = 3, .y = 12 } },
    .{ .line_to = .{ .x = 21, .y = 12 } },
    .{ .move_to = .{ .x = 3, .y = 18 } },
    .{ .line_to = .{ .x = 21, .y = 18 } },
};
const arrow_left = [_]Op{
    .{ .move_to = .{ .x = 20, .y = 12 } },
    .{ .line_to = .{ .x = 4, .y = 12 } },
    .{ .move_to = .{ .x = 10, .y = 6 } },
    .{ .line_to = .{ .x = 4, .y = 12 } },
    .{ .line_to = .{ .x = 10, .y = 18 } },
};
const arrow_right = [_]Op{
    .{ .move_to = .{ .x = 4, .y = 12 } },
    .{ .line_to = .{ .x = 20, .y = 12 } },
    .{ .move_to = .{ .x = 14, .y = 6 } },
    .{ .line_to = .{ .x = 20, .y = 12 } },
    .{ .line_to = .{ .x = 14, .y = 18 } },
};
const external_link = [_]Op{
    .{ .move_to = .{ .x = 14, .y = 4 } },
    .{ .line_to = .{ .x = 20, .y = 4 } },
    .{ .line_to = .{ .x = 20, .y = 10 } },
    .{ .move_to = .{ .x = 10, .y = 14 } },
    .{ .line_to = .{ .x = 20, .y = 4 } },
    .{ .move_to = .{ .x = 19, .y = 14 } },
    .{ .line_to = .{ .x = 19, .y = 19 } },
    .{ .line_to = .{ .x = 5, .y = 19 } },
    .{ .line_to = .{ .x = 5, .y = 5 } },
    .{ .line_to = .{ .x = 10, .y = 5 } },
};
const copy = [_]Op{
    .{ .rrect = .{ .box = box(8, 8, 20, 20), .radius = 2 } },
    .{ .move_to = .{ .x = 5, .y = 16 } },
    .{ .line_to = .{ .x = 4, .y = 16 } },
    .{ .line_to = .{ .x = 4, .y = 4 } },
    .{ .line_to = .{ .x = 16, .y = 4 } },
    .{ .line_to = .{ .x = 16, .y = 5 } },
};
const trash = [_]Op{
    .{ .move_to = .{ .x = 4, .y = 7 } },
    .{ .line_to = .{ .x = 20, .y = 7 } },
    .{ .move_to = .{ .x = 9, .y = 4 } },
    .{ .line_to = .{ .x = 9, .y = 7 } },
    .{ .move_to = .{ .x = 15, .y = 4 } },
    .{ .line_to = .{ .x = 15, .y = 7 } },
    .{ .move_to = .{ .x = 6, .y = 7 } },
    .{ .line_to = .{ .x = 7, .y = 21 } },
    .{ .line_to = .{ .x = 17, .y = 21 } },
    .{ .line_to = .{ .x = 18, .y = 7 } },
    .{ .move_to = .{ .x = 10, .y = 11 } },
    .{ .line_to = .{ .x = 10, .y = 17 } },
    .{ .move_to = .{ .x = 14, .y = 11 } },
    .{ .line_to = .{ .x = 14, .y = 17 } },
};
const pencil = [_]Op{
    .{ .move_to = .{ .x = 4, .y = 20 } },
    .{ .line_to = .{ .x = 4, .y = 16 } },
    .{ .line_to = .{ .x = 16, .y = 4 } },
    .{ .line_to = .{ .x = 20, .y = 8 } },
    .{ .line_to = .{ .x = 8, .y = 20 } },
    .{ .close = {} },
    .{ .move_to = .{ .x = 12, .y = 20 } },
    .{ .line_to = .{ .x = 21, .y = 20 } },
};
const folder = [_]Op{
    .{ .move_to = .{ .x = 3, .y = 6 } },
    .{ .line_to = .{ .x = 3, .y = 19 } },
    .{ .line_to = .{ .x = 21, .y = 19 } },
    .{ .line_to = .{ .x = 21, .y = 8 } },
    .{ .line_to = .{ .x = 12, .y = 8 } },
    .{ .line_to = .{ .x = 10, .y = 5 } },
    .{ .line_to = .{ .x = 3, .y = 5 } },
    .{ .close = {} },
};
const file = [_]Op{
    .{ .move_to = .{ .x = 6, .y = 2 } },
    .{ .line_to = .{ .x = 14, .y = 2 } },
    .{ .line_to = .{ .x = 20, .y = 8 } },
    .{ .line_to = .{ .x = 20, .y = 22 } },
    .{ .line_to = .{ .x = 6, .y = 22 } },
    .{ .close = {} },
    .{ .move_to = .{ .x = 14, .y = 2 } },
    .{ .line_to = .{ .x = 14, .y = 8 } },
    .{ .line_to = .{ .x = 20, .y = 8 } },
};
const server = [_]Op{
    .{ .rrect = .{ .box = box(3, 4, 21, 10), .radius = 2 } },
    .{ .rrect = .{ .box = box(3, 14, 21, 20), .radius = 2 } },
    .{ .move_to = .{ .x = 7, .y = 7 } },
    .{ .line_to = .{ .x = 7, .y = 7.4 } },
    .{ .move_to = .{ .x = 7, .y = 17 } },
    .{ .line_to = .{ .x = 7, .y = 17.4 } },
};
const filter = [_]Op{
    .{ .move_to = .{ .x = 3, .y = 4 } },
    .{ .line_to = .{ .x = 21, .y = 4 } },
    .{ .line_to = .{ .x = 14, .y = 12 } },
    .{ .line_to = .{ .x = 14, .y = 20 } },
    .{ .line_to = .{ .x = 10, .y = 18 } },
    .{ .line_to = .{ .x = 10, .y = 12 } },
    .{ .close = {} },
};
const sort = [_]Op{
    .{ .move_to = .{ .x = 12, .y = 4 } },
    .{ .line_to = .{ .x = 12, .y = 20 } },
    .{ .move_to = .{ .x = 8, .y = 8 } },
    .{ .line_to = .{ .x = 12, .y = 4 } },
    .{ .line_to = .{ .x = 16, .y = 8 } },
    .{ .move_to = .{ .x = 8, .y = 16 } },
    .{ .line_to = .{ .x = 12, .y = 20 } },
    .{ .line_to = .{ .x = 16, .y = 16 } },
};
const grip_vertical = [_]Op{
    .{ .rrect = .{ .box = box(9.4, 4.4, 11.6, 6.6), .radius = 1 } },
    .{ .rrect = .{ .box = box(12.4, 4.4, 14.6, 6.6), .radius = 1 } },
    .{ .rrect = .{ .box = box(9.4, 10.9, 11.6, 13.1), .radius = 1 } },
    .{ .rrect = .{ .box = box(12.4, 10.9, 14.6, 13.1), .radius = 1 } },
    .{ .rrect = .{ .box = box(9.4, 17.4, 11.6, 19.6), .radius = 1 } },
    .{ .rrect = .{ .box = box(12.4, 17.4, 14.6, 19.6), .radius = 1 } },
};
const circle = [_]Op{
    .{ .rrect = .{ .box = box(3, 3, 21, 21), .radius = 9 } },
};
const dot = [_]Op{
    .{ .rrect = .{ .box = box(8, 8, 16, 16), .radius = 4 } },
};
/// The eight-spoke spinner (lucide `loader`): the spokes sit at 45-degree
/// steps, so the icon reads as a ring whatever phase it is spun to.
const loader = [_]Op{
    .{ .move_to = .{ .x = 12, .y = 6 } },
    .{ .line_to = .{ .x = 12, .y = 2 } },
    .{ .move_to = .{ .x = 16.2, .y = 7.8 } },
    .{ .line_to = .{ .x = 19.1, .y = 4.9 } },
    .{ .move_to = .{ .x = 18, .y = 12 } },
    .{ .line_to = .{ .x = 22, .y = 12 } },
    .{ .move_to = .{ .x = 16.2, .y = 16.2 } },
    .{ .line_to = .{ .x = 19.1, .y = 19.1 } },
    .{ .move_to = .{ .x = 12, .y = 18 } },
    .{ .line_to = .{ .x = 12, .y = 22 } },
    .{ .move_to = .{ .x = 7.8, .y = 16.2 } },
    .{ .line_to = .{ .x = 4.9, .y = 19.1 } },
    .{ .move_to = .{ .x = 6, .y = 12 } },
    .{ .line_to = .{ .x = 2, .y = 12 } },
    .{ .move_to = .{ .x = 7.8, .y = 7.8 } },
    .{ .line_to = .{ .x = 4.9, .y = 4.9 } },
};
const sparkles = [_]Op{
    .{ .move_to = .{ .x = 12, .y = 2 } },
    .{ .line_to = .{ .x = 13.5, .y = 8.5 } },
    .{ .line_to = .{ .x = 20, .y = 10 } },
    .{ .line_to = .{ .x = 13.5, .y = 11.5 } },
    .{ .line_to = .{ .x = 12, .y = 18 } },
    .{ .line_to = .{ .x = 10.5, .y = 11.5 } },
    .{ .line_to = .{ .x = 4, .y = 10 } },
    .{ .line_to = .{ .x = 10.5, .y = 8.5 } },
    .{ .close = {} },
    .{ .move_to = .{ .x = 19, .y = 16 } },
    .{ .line_to = .{ .x = 19.7, .y = 18.3 } },
    .{ .line_to = .{ .x = 22, .y = 19 } },
    .{ .line_to = .{ .x = 19.7, .y = 19.7 } },
    .{ .line_to = .{ .x = 19, .y = 22 } },
    .{ .line_to = .{ .x = 18.3, .y = 19.7 } },
    .{ .line_to = .{ .x = 16, .y = 19 } },
    .{ .line_to = .{ .x = 18.3, .y = 18.3 } },
    .{ .close = {} },
};
const file_code = [_]Op{
    // A clean document outline with a code mark; the old folded corner read
    // as a stray horizontal dash at tab-icon sizes.
    .{ .rrect = .{ .box = box(4, 2, 20, 22), .radius = 2.5 } },
    .{ .move_to = .{ .x = 10, .y = 12 } },
    .{ .line_to = .{ .x = 7.5, .y = 15 } },
    .{ .line_to = .{ .x = 10, .y = 18 } },
    .{ .move_to = .{ .x = 14, .y = 12 } },
    .{ .line_to = .{ .x = 16.5, .y = 15 } },
    .{ .line_to = .{ .x = 14, .y = 18 } },
};
const braces = [_]Op{
    .{ .move_to = .{ .x = 9, .y = 3 } },
    .{ .line_to = .{ .x = 8, .y = 3 } },
    .{ .quad_to = .{ .c = .{ .x = 6, .y = 3 }, .p = .{ .x = 6, .y = 5 } } },
    .{ .line_to = .{ .x = 6, .y = 9 } },
    .{ .quad_to = .{ .c = .{ .x = 6, .y = 11 }, .p = .{ .x = 4, .y = 11 } } },
    .{ .quad_to = .{ .c = .{ .x = 6, .y = 11 }, .p = .{ .x = 6, .y = 13 } } },
    .{ .line_to = .{ .x = 6, .y = 19 } },
    .{ .quad_to = .{ .c = .{ .x = 6, .y = 21 }, .p = .{ .x = 8, .y = 21 } } },
    .{ .line_to = .{ .x = 9, .y = 21 } },
    .{ .move_to = .{ .x = 15, .y = 3 } },
    .{ .line_to = .{ .x = 16, .y = 3 } },
    .{ .quad_to = .{ .c = .{ .x = 18, .y = 3 }, .p = .{ .x = 18, .y = 5 } } },
    .{ .line_to = .{ .x = 18, .y = 9 } },
    .{ .quad_to = .{ .c = .{ .x = 18, .y = 11 }, .p = .{ .x = 20, .y = 11 } } },
    .{ .quad_to = .{ .c = .{ .x = 18, .y = 11 }, .p = .{ .x = 18, .y = 13 } } },
    .{ .line_to = .{ .x = 18, .y = 19 } },
    .{ .quad_to = .{ .c = .{ .x = 18, .y = 21 }, .p = .{ .x = 16, .y = 21 } } },
    .{ .line_to = .{ .x = 15, .y = 21 } },
};
const panel_bottom = [_]Op{
    .{ .rrect = .{ .box = box(3, 3, 21, 21), .radius = 2 } },
    .{ .move_to = .{ .x = 3, .y = 15 } },
    .{ .line_to = .{ .x = 21, .y = 15 } },
};
const bookmark = [_]Op{
    .{ .move_to = .{ .x = 6, .y = 3 } },
    .{ .line_to = .{ .x = 18, .y = 3 } },
    .{ .line_to = .{ .x = 18, .y = 21 } },
    .{ .line_to = .{ .x = 12, .y = 17 } },
    .{ .line_to = .{ .x = 6, .y = 21 } },
    .{ .close = {} },
};
const key_round = [_]Op{
    .{ .rrect = .{ .box = box(3, 3, 13, 13), .radius = 5 } },
    .{ .move_to = .{ .x = 11, .y = 11 } },
    .{ .line_to = .{ .x = 21, .y = 21 } },
    .{ .move_to = .{ .x = 18, .y = 18 } },
    .{ .line_to = .{ .x = 21, .y = 15 } },
};
const list_tree = [_]Op{
    .{ .move_to = .{ .x = 9, .y = 6 } },
    .{ .line_to = .{ .x = 21, .y = 6 } },
    .{ .move_to = .{ .x = 9, .y = 12 } },
    .{ .line_to = .{ .x = 21, .y = 12 } },
    .{ .move_to = .{ .x = 9, .y = 18 } },
    .{ .line_to = .{ .x = 21, .y = 18 } },
    .{ .rrect = .{ .box = box(3, 5, 5.5, 7.5), .radius = 1 } },
    .{ .rrect = .{ .box = box(3, 11, 5.5, 13.5), .radius = 1 } },
    .{ .rrect = .{ .box = box(3, 17, 5.5, 19.5), .radius = 1 } },
};
const terminal = [_]Op{
    .{ .rrect = .{ .box = box(3, 3, 21, 21), .radius = 3 } },
    .{ .move_to = .{ .x = 7, .y = 9 } },
    .{ .line_to = .{ .x = 11, .y = 12 } },
    .{ .line_to = .{ .x = 7, .y = 15 } },
    .{ .move_to = .{ .x = 13, .y = 15 } },
    .{ .line_to = .{ .x = 17, .y = 15 } },
};
const save = [_]Op{
    .{ .rrect = .{ .box = box(3, 3, 21, 21), .radius = 2 } },
    .{ .rrect = .{ .box = box(7, 3, 17, 9), .radius = 1 } },
    .{ .rrect = .{ .box = box(7, 14, 17, 21), .radius = 1 } },
};
const history = [_]Op{
    .{ .move_to = .{ .x = 3, .y = 12 } },
    .{ .quad_to = .{ .c = .{ .x = 3, .y = 6 }, .p = .{ .x = 8, .y = 4.5 } } },
    .{ .quad_to = .{ .c = .{ .x = 14, .y = 3 }, .p = .{ .x = 18, .y = 7 } } },
    .{ .quad_to = .{ .c = .{ .x = 22, .y = 11 }, .p = .{ .x = 20, .y = 16 } } },
    .{ .quad_to = .{ .c = .{ .x = 18, .y = 21 }, .p = .{ .x = 13, .y = 21 } } },
    .{ .quad_to = .{ .c = .{ .x = 8, .y = 21 }, .p = .{ .x = 5.5, .y = 17.5 } } },
    .{ .move_to = .{ .x = 3, .y = 7 } },
    .{ .line_to = .{ .x = 3, .y = 12 } },
    .{ .line_to = .{ .x = 8, .y = 12 } },
    .{ .move_to = .{ .x = 12, .y = 8 } },
    .{ .line_to = .{ .x = 12, .y = 12 } },
    .{ .line_to = .{ .x = 15, .y = 14 } },
};
const chevrons_right = [_]Op{
    .{ .move_to = .{ .x = 7, .y = 6 } },
    .{ .line_to = .{ .x = 13, .y = 12 } },
    .{ .line_to = .{ .x = 7, .y = 18 } },
    .{ .move_to = .{ .x = 13, .y = 6 } },
    .{ .line_to = .{ .x = 19, .y = 12 } },
    .{ .line_to = .{ .x = 13, .y = 18 } },
};
const zap = [_]Op{
    .{ .move_to = .{ .x = 13, .y = 2 } },
    .{ .line_to = .{ .x = 4, .y = 14 } },
    .{ .line_to = .{ .x = 11, .y = 14 } },
    .{ .line_to = .{ .x = 10, .y = 22 } },
    .{ .line_to = .{ .x = 20, .y = 9 } },
    .{ .line_to = .{ .x = 13, .y = 9 } },
    .{ .close = {} },
};

const Entry = struct { name: []const u8, ops: []const Op, fill: bool = false };

const entries = [_]Entry{
    .{ .name = "check", .ops = &check },
    .{ .name = "x", .ops = &x_mark },
    .{ .name = "chevron-down", .ops = &chevron_down },
    .{ .name = "chevron-up", .ops = &chevron_up },
    .{ .name = "chevron-left", .ops = &chevron_left },
    .{ .name = "chevron-right", .ops = &chevron_right },
    .{ .name = "chevrons-up-down", .ops = &chevrons_up_down },
    .{ .name = "plus", .ops = &plus },
    .{ .name = "minus", .ops = &minus },
    .{ .name = "search", .ops = &search },
    .{ .name = "more-horizontal", .ops = &more_horizontal, .fill = true },
    .{ .name = "calendar", .ops = &calendar },
    .{ .name = "clock", .ops = &clock },
    .{ .name = "user", .ops = &user },
    .{ .name = "lock", .ops = &lock },
    .{ .name = "eye", .ops = &eye },
    .{ .name = "eye-off", .ops = &eye_off },
    .{ .name = "settings", .ops = &settings },
    .{ .name = "database", .ops = &database },
    .{ .name = "inbox", .ops = &inbox },
    .{ .name = "table", .ops = &table },
    .{ .name = "columns", .ops = &columns },
    .{ .name = "refresh", .ops = &refresh },
    .{ .name = "play", .ops = &play, .fill = true },
    .{ .name = "download", .ops = &download },
    .{ .name = "upload", .ops = &upload },
    .{ .name = "info", .ops = &info },
    .{ .name = "alert-triangle", .ops = &alert_triangle },
    .{ .name = "alert-circle", .ops = &alert_circle },
    .{ .name = "check-circle", .ops = &check_circle },
    .{ .name = "x-circle", .ops = &x_circle },
    .{ .name = "sun", .ops = &sun },
    .{ .name = "moon", .ops = &moon },
    .{ .name = "panel-left", .ops = &panel_left },
    .{ .name = "panel-right", .ops = &panel_right },
    .{ .name = "menu", .ops = &menu },
    .{ .name = "arrow-left", .ops = &arrow_left },
    .{ .name = "arrow-right", .ops = &arrow_right },
    .{ .name = "external-link", .ops = &external_link },
    .{ .name = "copy", .ops = &copy },
    .{ .name = "trash", .ops = &trash },
    .{ .name = "pencil", .ops = &pencil },
    .{ .name = "folder", .ops = &folder },
    .{ .name = "file", .ops = &file },
    .{ .name = "server", .ops = &server },
    .{ .name = "filter", .ops = &filter },
    .{ .name = "sort", .ops = &sort },
    .{ .name = "grip-vertical", .ops = &grip_vertical, .fill = true },
    .{ .name = "circle", .ops = &circle },
    .{ .name = "dot", .ops = &dot, .fill = true },
    .{ .name = "loader", .ops = &loader },
    .{ .name = "sparkles", .ops = &sparkles },
    .{ .name = "file-code", .ops = &file_code },
    .{ .name = "braces", .ops = &braces },
    .{ .name = "panel-bottom", .ops = &panel_bottom },
    .{ .name = "bookmark", .ops = &bookmark },
    .{ .name = "key-round", .ops = &key_round },
    .{ .name = "list-tree", .ops = &list_tree },
    .{ .name = "terminal", .ops = &terminal },
    .{ .name = "save", .ops = &save },
    .{ .name = "history", .ops = &history },
    .{ .name = "chevrons-right", .ops = &chevrons_right },
    .{ .name = "zap", .ops = &zap, .fill = true },
};

const IconProps = struct { obj: std.json.ObjectMap };

/// A bare vector icon for native widgets (the DataGrid header's sort /
/// filter affordances). The TSX path below returns a component thunk so it
/// can animate; native headers are rebuilt with their grid, so a plain shape
/// is enough and avoids a component node per icon.
pub fn shapeNamed(name: []const u8, size: f32, color: u32, stroke_width: f32) ?element_mod.Element {
    var found: ?Entry = null;
    for (entries) |entry| {
        if (std.mem.eql(u8, entry.name, name)) {
            found = entry;
            break;
        }
    }
    const entry = found orelse return null;
    return .{ .shape = .{
        .style = .{
            .width = size,
            .height = size,
            .background = color,
            .flex_shrink = 0,
        },
        .ops = entry.ops,
        .fill = entry.fill,
        .stroke_width = stroke_width,
        .view = 24,
    } };
}

/// `{ type: "Icon", name, size=16, color, strokeWidth=2, fill?, spin? }`.
/// The element is a component, not a bare shape, so its thunk runs every
/// frame: `spin` reads the clock there (one turn per ~2.4s) and the icon
/// animates without the app re-committing.
pub fn renderTsx(ctx: *zui.Context, obj: std.json.ObjectMap, sink: u.Sink) element_mod.Element {
    _ = sink;
    const props = ctx.arena.create(IconProps) catch return .{ .none = {} };
    props.* = .{ .obj = obj };
    return .{ .component = .{
        .name = "Icon",
        .key = u.str(obj, "key"),
        .render = iconThunk,
        .props = props,
    } };
}

fn iconThunk(ctx_ptr: *anyopaque, raw: *anyopaque) element_mod.Element {
    _ = ctx_ptr;
    const props: *IconProps = @ptrCast(@alignCast(raw));
    const obj = props.obj;
    const name = u.str(obj, "name") orelse return .{ .none = {} };
    var found: ?Entry = null;
    for (entries) |entry| {
        if (std.mem.eql(u8, entry.name, name)) {
            found = entry;
            break;
        }
    }
    const entry = found orelse return .{ .none = {} };
    const size = u.num(obj, "size") orelse 16;
    const color = u.color(obj, "color", 0xFF111111);
    const stroke = u.num(obj, "strokeWidth") orelse 2;
    const filled = if (obj.contains("fill")) u.boolean(obj, "fill") else entry.fill;
    const spin = u.boolean(obj, "spin");
    const angle: f32 = if (spin)
        @mod(@as(f32, @floatFromInt(skia.millis())) * 0.15, 360)
    else
        0;
    // The caller's placement style (position / left / top / pointerEvents)
    // applies to the icon itself; size and tint come from the icon props.
    var st = u.style(obj);
    st.width = size;
    st.height = size;
    st.background = color;
    st.flex_shrink = 0;
    return .{ .shape = .{
        .style = st,
        .ops = entry.ops,
        .fill = filled,
        .stroke_width = stroke,
        .view = 24,
        .angle = angle,
    } };
}
