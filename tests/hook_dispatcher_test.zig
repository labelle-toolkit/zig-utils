const std = @import("std");
const expect = @import("zspec").expect;
const zig_utils = @import("zig_utils");

const Hook = enum { init, frame, quit };
const Payload = union(Hook) { init: void, frame: u32, quit: void };

var calls: u32 = 0;

const GameHooks = struct {
    pub fn init(_: Payload) void {
        calls += 1;
    }

    pub fn frame(payload: Payload) void {
        calls += payload.frame;
    }
};

const PluginHooks = struct {
    pub fn init(_: Payload) void {
        calls += 100;
    }
};

pub const HookDispatcherSpec = struct {
    pub const emit = struct {
        test "calls the handler registered for the hook" {
            const Dispatcher = zig_utils.HookDispatcher(Hook, Payload, GameHooks);
            calls = 0;
            Dispatcher.emit(.{ .init = {} });
            Dispatcher.emit(.{ .frame = 5 });

            try expect.equal(calls, 6);
        }

        test "is a no-op for a hook without handler" {
            const Dispatcher = zig_utils.HookDispatcher(Hook, Payload, GameHooks);
            calls = 0;
            Dispatcher.emit(.{ .quit = {} });

            try expect.equal(calls, 0);
        }
    };

    pub const hasHandler = struct {
        test "reports which hooks have handlers" {
            const Dispatcher = zig_utils.HookDispatcher(Hook, Payload, GameHooks);

            try expect.toBeTrue(Dispatcher.hasHandler(.init));
            try expect.toBeTrue(Dispatcher.hasHandler(.frame));
            try expect.toBeFalse(Dispatcher.hasHandler(.quit));
            try expect.equal(Dispatcher.handlerCount(), 2);
        }
    };

    pub const EmptyDispatcher = struct {
        test "has no handlers" {
            const Dispatcher = zig_utils.EmptyDispatcher(Hook, Payload);
            Dispatcher.emit(.{ .init = {} });

            try expect.equal(Dispatcher.handlerCount(), 0);
        }
    };

    pub const MergeHooks = struct {
        test "calls every matching handler" {
            const Merged = zig_utils.MergeHooks(Hook, Payload, .{ GameHooks, PluginHooks });
            calls = 0;
            Merged.emit(.{ .init = {} });

            try expect.equal(calls, 101);
        }

        test "counts unique and total handlers" {
            const Merged = zig_utils.MergeHooks(Hook, Payload, .{ GameHooks, PluginHooks });

            try expect.toBeFalse(Merged.hasHandler(.quit));
            try expect.equal(Merged.handlerCount(), 2);
            try expect.equal(Merged.totalHandlerCount(), 3);
        }
    };
};
