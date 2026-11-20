//! The facts about an SDK's C and Objective-C API, as extracted from its
//! headers, and their JSON form.

pub const Facts = @import("Facts.zig");
pub const json = @import("json.zig");
pub const kinds = @import("kinds.zig");

test {
    _ = Facts;
    _ = json;
}
