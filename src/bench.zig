const std = @import("std");
const hyper_value = @import("hyper_value");

const BenchTag = enum(u3) {
    int32 = 0,
    boolean = 1,
    nil = 2,
    handle = 3,
};

const BenchWord = hyper_value.Word(BenchTag, .{});

fn nowNs() u64 {
    const bench_io = std.Io.Threaded.global_single_threaded.io();
    const ts = std.Io.Clock.Timestamp.now(bench_io, .awake);
    return @intCast(ts.raw.nanoseconds);
}

fn printRow(name: []const u8, iters: u64, elapsed_ns: u64) void {
    const ns_per_op = @as(f64, @floatFromInt(elapsed_ns)) / @as(f64, @floatFromInt(iters));
    const ops_per_sec = if (elapsed_ns > 0)
        @as(f64, @floatFromInt(iters)) / (@as(f64, @floatFromInt(elapsed_ns)) / 1_000_000_000.0)
    else
        0.0;
    std.debug.print("{s:<36} {d:>12} {d:>12.3} ns {d:>14.0} ops/s\n", .{ name, iters, ns_per_op, ops_per_sec });
}

pub fn main() void {
    const iters: u64 = 50_000_000;
    std.debug.print("\nhyper_value microbenchmark\n", .{});
    std.debug.print("{s:<36} {s:>12} {s:>15} {s:>20}\n", .{ "Workload", "Iterations", "Latency", "Throughput" });

    {
        var acc: i64 = 0;
        const start = nowNs();
        var i: u64 = 0;
        while (i < iters) : (i += 1) {
            var v = i;
            std.mem.doNotOptimizeAway(&v);
            const raw: i32 = @truncate(@as(i64, @intCast(v)));
            const w = BenchWord.boxI32(.int32, raw);
            if (w.is(.int32)) acc +%= w.asI32();
        }
        const elapsed = nowNs() - start;
        std.mem.doNotOptimizeAway(acc);
        printRow("boxI32 + is + asI32", iters, elapsed);
    }

    {
        var acc: f64 = 0;
        const start = nowNs();
        var i: u64 = 0;
        while (i < iters) : (i += 1) {
            var v = i;
            std.mem.doNotOptimizeAway(&v);
            const f: f64 = @as(f64, @floatFromInt(v & 0xFFFF)) * 0.25;
            const w = BenchWord.fromDouble(f);
            if (w.isDouble()) acc += w.asDouble();
        }
        const elapsed = nowNs() - start;
        std.mem.doNotOptimizeAway(acc);
        printRow("fromDouble + isDouble + asDouble", iters, elapsed);
    }

    {
        var acc: u64 = 0;
        const start = nowNs();
        var i: u64 = 0;
        while (i < iters) : (i += 1) {
            var v = i;
            std.mem.doNotOptimizeAway(&v);
            const p: u48 = @truncate(v);
            const w = BenchWord.box(.handle, p);
            if (w.tag()) |t| acc +%= @backingInt(t) + w.payload();
        }
        const elapsed = nowNs() - start;
        std.mem.doNotOptimizeAway(acc);
        printRow("box + tag + payload", iters, elapsed);
    }
}
