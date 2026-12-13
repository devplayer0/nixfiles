//! Drive Ubiquiti USW-Pro-XG / Pro Max Etherlighting RGBW LEDs over I2C based
//! on per-port Linux network traffic counters relative to link speed.
//!
//! Protocol (Nuvoton M031LE3AE MCU at I2C slave 0x66):
//!   - Read reg 0x70 (3 B): firmware version (major, minor, patch)
//!   - Read reg 0x7a (1 B): LED board ID (13 on USW-Pro-XG-8-PoE)
//!   - Write [0x02, 0x01]: exit default startup breathing into running mode
//!   - Write [0x00, 0x00]: normal LED mode
//!   - Write [0x01, 0x01]: LED output start
//!   - Write cmd 0x20 (13 B): set single-port RGBW PWM:
//!       [0x20, port(0..N-1), behavior, R_hi, R_lo, G_hi, G_lo,
//!        B_hi, B_lo, W_hi, W_lo, immediate(0|1), crc8_smbus(bytes[1..11])]
//!   - Write [0x1f, 0x00]: commit batched (immediate=0) port updates atomically

const std = @import("std");
const linux = std.os.linux;
const Crc8Smbus = std.hash.crc.@"CRC-8/SMBUS";

const max_ports = 16;
const default_mcu_addr: u16 = 0x66;
const expected_board_id_uspxg8p: u8 = 13;

// Linux <linux/i2c.h> and <linux/i2c-dev.h> ABI, declared directly so the
// daemon cross-compiles statically without libc headers. The RTL93xx I2C
// controller only implements SMBus transfers (no `I2C_RDWR`), so every MCU
// access is an SMBus byte or I2C-block transfer on the same wire format.
const i2c_slave_ioctl: u32 = 0x0703;
const i2c_smbus_ioctl: u32 = 0x0720;
const i2c_smbus_write: u8 = 0;
const i2c_smbus_read: u8 = 1;
const i2c_smbus_byte_data: u32 = 2;
const i2c_smbus_i2c_block_data: u32 = 8;
const i2c_smbus_block_max = 32;

// Nuvoton M031LE3AE Etherlighting MCU I2C register map.
const reg_mode: u8 = 0x00;
const reg_led_run: u8 = 0x01;
const reg_boot_done: u8 = 0x02;
const reg_reset_status: u8 = 0x03;
const reg_commit: u8 = 0x1f;
const reg_set_port_pwm: u8 = 0x20;
const reg_fw_ver: u8 = 0x70;
const reg_board_id: u8 = 0x7a;

const I2cSmbusData = extern union {
    byte: u8,
    word: u16,
    /// `block[0]` is the length; data follows.
    block: [i2c_smbus_block_max + 2]u8,
};

const I2cSmbusIoctlData = extern struct {
    read_write: u8,
    command: u8,
    size: u32,
    data: *I2cSmbusData,
};

/// Per-port animation mode encoded in byte 2 of cmd 0x20. `steady` holds the
/// programmed RGBW PWM without MCU-side breathing.
const Behavior = enum(u8) {
    normal = 0x00,
    breath1 = 0x01,
    breath2 = 0x02,
    breath3 = 0x03,
    steady = 0x08,
};

const CurveMode = enum { log, sqrt, linear };
const RateMode = enum { max, combined };

const Rgb = struct { r: f64, g: f64, b: f64 };
const Pwm = [4]u16; // R, G, B, W

const ColorStop = struct { pos: f64, rgb: Rgb };

// Perceptual RGB color stops over normalized curve position [0, 1], applied
// before brightness scaling and gamma correction.
const gradient = [_]ColorStop{
    .{ .pos = 0.00, .rgb = .{ .r = 0.00, .g = 0.12, .b = 1.00 } }, // idle: deep blue
    .{ .pos = 0.25, .rgb = .{ .r = 0.00, .g = 0.85, .b = 1.00 } }, // low: cyan
    .{ .pos = 0.50, .rgb = .{ .r = 0.00, .g = 1.00, .b = 0.25 } }, // moderate: green
    .{ .pos = 0.72, .rgb = .{ .r = 1.00, .g = 0.88, .b = 0.00 } }, // busy: yellow
    .{ .pos = 0.88, .rgb = .{ .r = 1.00, .g = 0.35, .b = 0.00 } }, // heavy: orange
    .{ .pos = 1.00, .rgb = .{ .r = 1.00, .g = 0.00, .b = 0.00 } }, // saturated: red
};

const PortState = struct {
    /// Borrows from argv or the default port list; valid for the process lifetime.
    ifname: []const u8 = "",
    mcu_port: u8 = 0,
    prev_counters: ?struct { rx: u64, tx: u64 } = null,
    smooth_util: f64 = 0.0,
    /// Last PWM written to the MCU, used to suppress redundant I2C updates.
    last_pwm: ?Pwm = null,
};

const Config = struct {
    i2c_dev: ?[]const u8 = null,
    sysfs_net: []const u8 = "/sys/class/net",
    i2c_addr: u16 = default_mcu_addr,
    behavior: Behavior = .steady,
    brightness: u8 = 50,
    interval_ms: u32 = 250,
    ema_alpha: f64 = 0.35,
    log_floor: f64 = 1e-4,
    gamma: f64 = 2.2,
    curve: CurveMode = .log,
    rate_mode: RateMode = .max,
    ports: [max_ports]PortState = @splat(.{}),
    num_ports: usize = 0,
    dry_run: bool = false,
    oneshot: bool = false,
    skip_init: bool = false,
    verbose: bool = false,

    fn setPorts(self: *Config, list: []const u8) !void {
        self.num_ports = 0;

        var it = std.mem.splitScalar(u8, list, ',');
        while (it.next()) |tok| {
            if (tok.len == 0) continue;
            if (self.num_ports >= max_ports) return error.InvalidPortList;

            self.ports[self.num_ports] = .{
                .ifname = tok,
                .mcu_port = @intCast(self.num_ports),
            };
            self.num_ports += 1;
        }

        if (self.num_ports == 0) return error.InvalidPortList;
    }
};

const Flag = enum {
    bus,
    addr,
    ports,
    interval,
    brightness,
    behavior,
    curve,
    log_floor,
    alpha,
    rate_mode,
    sysfs_net,
    dry_run,
    oneshot,
    skip_init,
    verbose,
    help,
};

const flag_map = std.StaticStringMap(Flag).initComptime(.{
    .{ "-b", .bus },
    .{ "-a", .addr },
    .{ "-p", .ports },
    .{ "-i", .interval },
    .{ "-B", .brightness },
    .{ "-m", .behavior },
    .{ "-c", .curve },
    .{ "-f", .log_floor },
    .{ "-s", .alpha },
    .{ "-r", .rate_mode },
    .{ "-S", .sysfs_net },
    .{ "-n", .dry_run },
    .{ "-1", .oneshot },
    .{ "-K", .skip_init },
    .{ "-v", .verbose },
    .{ "-h", .help },
    .{ "--help", .help },
});

const usage_text =
    \\Usage: {s} [options]
    \\  -b <dev>       I2C device path (default: auto-detect i2c@7 or /dev/i2c-104)
    \\  -a <hex>       MCU I2C address (default: 0x66)
    \\  -p <list>      Comma-separated interfaces for ports 1..N (default: lan1..lan10)
    \\  -i <ms>        Poll interval in ms (default: 250)
    \\  -B <0..100>    Brightness percent (default: 50)
    \\  -m <behavior>  steady|normal|breath1|breath2|breath3 (default: steady)
    \\  -c <curve>     log|sqrt|linear (default: log)
    \\  -f <float>     Log floor utilization fraction (default: 0.0001 = 0.01%)
    \\  -s <float>     EMA smoothing alpha 0..1 (default: 0.35)
    \\  -r <mode>      max|combined utilization rate mode (default: max)
    \\  -S <path>      Sysfs net root override (default: /sys/class/net)
    \\  -n             Dry run (do not open I2C, print computed colors & frames)
    \\  -1             Run two samples (one delta) and exit
    \\  -K             Skip MCU boot-done init writes
    \\  -v             Verbose logging
    \\  -h             Show this help
    \\
;

var g_stop: std.atomic.Value(bool) = .init(false);

fn handleSignal(_: linux.SIG) callconv(.c) void {
    g_stop.store(true, .release);
}

fn installSignalHandlers() void {
    const act: linux.Sigaction = .{
        .handler = .{ .handler = handleSignal },
        .mask = linux.sigemptyset(),
        .flags = 0,
    };
    _ = linux.sigaction(.INT, &act, null);
    _ = linux.sigaction(.TERM, &act, null);
}

/// Encode a 13-byte cmd 0x20 frame with big-endian 16-bit RGBW channels.
/// The MCU checks CRC-8-SMBUS over payload bytes [1..12) (excluding 0x20).
pub fn encodePortPwm(port_idx: u8, behavior: Behavior, pwm: Pwm, immediate: bool) [13]u8 {
    var pkt: [13]u8 = undefined;
    pkt[0] = reg_set_port_pwm;
    pkt[1] = port_idx;
    pkt[2] = @backingInt(behavior);

    inline for (pwm, 0..) |ch, i| {
        std.mem.writeInt(u16, pkt[3 + i * 2 ..][0..2], ch, .big);
    }

    pkt[11] = @intFromBool(immediate);
    pkt[12] = Crc8Smbus.hash(pkt[1..12]);
    return pkt;
}

/// Map linear link utilization [0, 1] into gradient position [0, 1].
/// `log` spreads low-to-moderate traffic on multi-gig links across the palette
/// while clamping noise at or below `log_floor` to idle (0.0).
pub fn mapUtilization(util: f64, curve: CurveMode, log_floor: f64) f64 {
    const u = std.math.clamp(util, 0.0, 1.0);
    if (u == 0.0 or u == 1.0) return u;

    return switch (curve) {
        .linear => u,
        .sqrt => @sqrt(u),
        .log => blk: {
            const floor_val = if (log_floor > 1e-7 and log_floor < 0.5) log_floor else 1e-4;
            if (u <= floor_val) break :blk 0.0;
            const log_floor_val = std.math.log10(floor_val);
            break :blk (std.math.log10(u) - log_floor_val) / (0.0 - log_floor_val);
        },
    };
}

pub fn sampleGradient(t: f64) Rgb {
    const clamped = std.math.clamp(t, 0.0, 1.0);

    for (gradient[0 .. gradient.len - 1], gradient[1..]) |a, b| {
        if (clamped >= a.pos and clamped <= b.pos) {
            const span = b.pos - a.pos;
            const f = if (span > 0.0) (clamped - a.pos) / span else 0.0;
            return .{
                .r = std.math.lerp(a.rgb.r, b.rgb.r, f),
                .g = std.math.lerp(a.rgb.g, b.rgb.g, f),
                .b = std.math.lerp(a.rgb.b, b.rgb.b, f),
            };
        }
    }

    return gradient[gradient.len - 1].rgb;
}

/// Apply brightness scaling and gamma correction to convert a perceptual
/// channel intensity [0, 1] into a linear 16-bit LED PWM duty cycle.
pub fn channelToPwm(v: f64, brightness_pct: u8, gamma: f64) u16 {
    if (v <= 0.0 or brightness_pct == 0) return 0;

    const scale = @as(f64, @floatFromInt(brightness_pct)) / 100.0;
    const linear = std.math.pow(f64, @min(v, 1.0) * scale, gamma);
    return @intFromFloat(std.math.clamp(@round(linear * 65535.0), 0.0, 65535.0));
}

fn i2cSetAddr(fd: linux.fd_t, addr: u16) !void {
    if (linux.errno(linux.ioctl(fd, i2c_slave_ioctl, addr)) != .SUCCESS) {
        return error.I2cAddrError;
    }
}

fn smbusXfer(fd: linux.fd_t, read_write: u8, command: u8, size: u32, data: *I2cSmbusData) !void {
    var args: I2cSmbusIoctlData = .{
        .read_write = read_write,
        .command = command,
        .size = size,
        .data = data,
    };
    if (linux.errno(linux.ioctl(fd, i2c_smbus_ioctl, @intFromPtr(&args))) != .SUCCESS) {
        return error.I2cError;
    }
}

/// Write one byte to `reg` (wire: S addr+W reg val P).
fn i2cWriteReg(fd: linux.fd_t, reg: u8, val: u8) !void {
    var data: I2cSmbusData = .{ .byte = val };
    try smbusXfer(fd, i2c_smbus_write, reg, i2c_smbus_byte_data, &data);
}

/// Write `bytes` after `reg` with no length prefix (wire: S addr+W reg bytes... P).
fn i2cWriteBlock(fd: linux.fd_t, reg: u8, bytes: []const u8) !void {
    if (bytes.len == 0 or bytes.len > i2c_smbus_block_max) return error.BufferTooLarge;

    var data: I2cSmbusData = .{ .block = undefined };
    data.block[0] = @intCast(bytes.len);
    @memcpy(data.block[1..][0..bytes.len], bytes);
    try smbusXfer(fd, i2c_smbus_write, reg, i2c_smbus_i2c_block_data, &data);
}

/// Read `out.len` bytes from `reg` in one combined repeated-start transaction.
fn i2cReadReg(fd: linux.fd_t, reg: u8, out: []u8) !void {
    if (out.len == 0 or out.len > i2c_smbus_block_max) return error.BufferTooLarge;

    var data: I2cSmbusData = .{ .block = undefined };
    data.block[0] = @intCast(out.len);
    try smbusXfer(fd, i2c_smbus_read, reg, i2c_smbus_i2c_block_data, &data);
    @memcpy(out, data.block[1..][0..out.len]);
}

/// Send an encoded cmd 0x20 frame: its first byte is the SMBus command.
fn i2cWriteFrame(fd: linux.fd_t, pkt: []const u8) !void {
    try i2cWriteBlock(fd, pkt[0], pkt[1..]);
}

/// Prefer OpenWrt's DTS node `i2c@7` (rtl9313_ubnt_usw-pro-xg-8-poe.dts),
/// falling back to `/dev/i2c-104` (stock UniFi bus).
fn autodetectI2cBus(io: std.Io, out_buf: []u8) ?[]const u8 {
    if (std.Io.Dir.cwd().openDir(io, "/sys/bus/i2c/devices", .{ .iterate = true })) |dir_val| {
        var dir = dir_val;
        defer dir.close(io);

        var path_buf: [256]u8 = undefined;
        var link_buf: [512]u8 = undefined;
        var it = dir.iterate();

        while (it.next(io) catch null) |ent| {
            if (!std.mem.startsWith(u8, ent.name, "i2c-")) continue;

            const of_path = std.fmt.bufPrint(&path_buf, "/sys/bus/i2c/devices/{s}/of_node", .{ent.name}) catch continue;
            const len = std.Io.Dir.cwd().readLink(io, of_path, &link_buf) catch continue;
            if (std.mem.eql(u8, std.fs.path.basename(link_buf[0..len]), "i2c@7")) {
                return std.fmt.bufPrint(out_buf, "/dev/{s}", .{ent.name}) catch null;
            }
        }
    } else |_| {}

    if (std.Io.Dir.cwd().access(io, "/dev/i2c-104", .{})) |_| {
        return std.fmt.bufPrint(out_buf, "/dev/i2c-104", .{}) catch null;
    } else |_| {}

    return null;
}

/// Probe the MCU, exit its power-on breathing animation, and enable normal
/// host-driven LED output.
fn mcuInit(io: std.Io, fd: linux.fd_t, verbose: bool, stderr: *std.Io.Writer) !void {
    var fw: [3]u8 = @splat(0);
    var board_id: [1]u8 = .{0};
    var status: [1]u8 = .{0};

    try i2cReadReg(fd, reg_fw_ver, &fw);
    try i2cReadReg(fd, reg_board_id, &board_id);

    if (verbose or board_id[0] != expected_board_id_uspxg8p) {
        try stderr.print("etherlight-traffic: MCU fw {d}.{d}.{d}, board_id={d}\n", .{
            fw[0], fw[1], fw[2], board_id[0],
        });
        try stderr.flush();
    }

    // Wait for the MCU to finish leaving startup mode before enabling output.
    try i2cWriteReg(fd, reg_boot_done, 0x01);
    io.sleep(.fromMilliseconds(100), .awake) catch {};
    i2cReadReg(fd, reg_reset_status, &status) catch {};
    try i2cWriteReg(fd, reg_mode, 0x00);
    try i2cWriteReg(fd, reg_led_run, 0x01);
}

fn readSysfs(io: std.Io, sysfs_net: []const u8, ifname: []const u8, leaf: []const u8, buf: []u8) ?[]const u8 {
    var path_buf: [256]u8 = undefined;
    const path = std.fmt.bufPrint(&path_buf, "{s}/{s}/{s}", .{ sysfs_net, ifname, leaf }) catch return null;

    var file = std.Io.Dir.cwd().openFile(io, path, .{}) catch return null;
    defer file.close(io);

    const n = file.readPositionalAll(io, buf, 0) catch return null;
    return std.mem.trim(u8, buf[0..n], " \t\r\n");
}

fn readSysfsInt(comptime T: type, io: std.Io, sysfs_net: []const u8, ifname: []const u8, leaf: []const u8) ?T {
    var buf: [64]u8 = undefined;
    const text = readSysfs(io, sysfs_net, ifname, leaf, &buf) orelse return null;
    return std.fmt.parseInt(T, text, 10) catch null;
}

fn isPortUp(io: std.Io, sysfs_net: []const u8, ifname: []const u8) bool {
    var buf: [32]u8 = undefined;
    const text = readSysfs(io, sysfs_net, ifname, "operstate", &buf) orelse return false;
    return std.mem.eql(u8, text, "up");
}

fn parseArgs(args: *std.process.Args.Iterator, cfg: *Config, stderr: *std.Io.Writer) !bool {
    const prog = args.next() orelse "etherlight-traffic";

    while (args.next()) |arg| {
        const flag = flag_map.get(arg) orelse {
            try stderr.print("Unknown option: {s}\n" ++ usage_text, .{ arg, prog });
            try stderr.flush();
            return error.InvalidArg;
        };

        switch (flag) {
            .bus => cfg.i2c_dev = args.next() orelse return error.MissingArg,
            .addr => cfg.i2c_addr = try std.fmt.parseInt(u16, args.next() orelse return error.MissingArg, 0),
            .ports => try cfg.setPorts(args.next() orelse return error.MissingArg),
            .interval => cfg.interval_ms = @max(50, try std.fmt.parseInt(u32, args.next() orelse return error.MissingArg, 10)),
            .brightness => cfg.brightness = @min(100, try std.fmt.parseInt(u8, args.next() orelse return error.MissingArg, 10)),
            .behavior => cfg.behavior = std.meta.stringToEnum(Behavior, args.next() orelse return error.MissingArg) orelse return error.InvalidBehavior,
            .curve => cfg.curve = std.meta.stringToEnum(CurveMode, args.next() orelse return error.MissingArg) orelse return error.InvalidCurve,
            .log_floor => cfg.log_floor = try std.fmt.parseFloat(f64, args.next() orelse return error.MissingArg),
            .alpha => {
                const alpha = try std.fmt.parseFloat(f64, args.next() orelse return error.MissingArg);
                if (alpha > 0.0 and alpha <= 1.0) cfg.ema_alpha = alpha;
            },
            .rate_mode => cfg.rate_mode = std.meta.stringToEnum(RateMode, args.next() orelse return error.MissingArg) orelse return error.InvalidRateMode,
            .sysfs_net => cfg.sysfs_net = args.next() orelse return error.MissingArg,
            .dry_run => cfg.dry_run = true,
            .oneshot => cfg.oneshot = true,
            .skip_init => cfg.skip_init = true,
            .verbose => cfg.verbose = true,
            .help => {
                try stderr.print(usage_text, .{prog});
                try stderr.flush();
                return false;
            },
        }
    }

    return true;
}

pub fn main(init: std.process.Init) !void {
    const io = init.io;

    var stdout_buf: [1024]u8 = undefined;
    var stderr_buf: [1024]u8 = undefined;
    var stdout_w = std.Io.File.stdout().writer(io, &stdout_buf);
    var stderr_w = std.Io.File.stderr().writer(io, &stderr_buf);
    const stdout = &stdout_w.interface;
    const stderr = &stderr_w.interface;

    var cfg: Config = .{};
    try cfg.setPorts("lan1,lan2,lan3,lan4,lan5,lan6,lan7,lan8,lan9,lan10");

    var args = init.minimal.args.iterate();
    if (!try parseArgs(&args, &cfg, stderr)) return;

    installSignalHandlers();

    var i2c_file: ?std.Io.File = null;
    defer if (i2c_file) |f| f.close(io);

    if (!cfg.dry_run) {
        var auto_bus_buf: [256]u8 = undefined;
        const dev_path = cfg.i2c_dev orelse autodetectI2cBus(io, &auto_bus_buf) orelse {
            try stderr.writeAll("etherlight-traffic: could not auto-detect Etherlighting I2C bus (use -b)\n");
            try stderr.flush();
            return error.I2cBusNotFound;
        };

        const file = try std.Io.Dir.cwd().openFile(io, dev_path, .{ .mode = .read_write });
        i2c_file = file;
        try i2cSetAddr(file.handle, cfg.i2c_addr);

        if (cfg.verbose) {
            try stderr.print("etherlight-traffic: opened {s} (addr 0x{x:0>2})\n", .{ dev_path, cfg.i2c_addr });
            try stderr.flush();
        }

        if (!cfg.skip_init) {
            try mcuInit(io, file.handle, cfg.verbose, stderr);
        }
    }

    var prev_time = std.Io.Clock.awake.now(io);
    var ticks: u32 = 0;

    while (!g_stop.load(.acquire)) {
        const now = std.Io.Clock.awake.now(io);
        const raw_dt = @as(f64, @floatFromInt(prev_time.durationTo(now).nanoseconds)) * 1e-9;
        const dt = if (raw_dt > 0.0) raw_dt else @as(f64, @floatFromInt(cfg.interval_ms)) / 1000.0;
        prev_time = now;

        var staged: [max_ports]bool = @splat(false);
        var any_staged = false;

        for (cfg.ports[0..cfg.num_ports], 0..) |*ps, i| {
            const up = isPortUp(io, cfg.sysfs_net, ps.ifname);
            var speed_mbps: i64 = 0;
            var pwm: Pwm = @splat(0);

            if (up) {
                // Sysfs reports -1 when link speed is unknown; default to 1 Gbps.
                speed_mbps = readSysfsInt(i64, io, cfg.sysfs_net, ps.ifname, "speed") orelse 1000;
                if (speed_mbps <= 0) speed_mbps = 1000;

                const rx_opt = readSysfsInt(u64, io, cfg.sysfs_net, ps.ifname, "statistics/rx_bytes");
                const tx_opt = readSysfsInt(u64, io, cfg.sysfs_net, ps.ifname, "statistics/tx_bytes");

                var util: f64 = 0.0;
                if (rx_opt != null and tx_opt != null) {
                    const rx = rx_opt.?;
                    const tx = tx_opt.?;

                    // Compute link utilization from wrapping kernel byte deltas
                    // against full-duplex capacity (`2 * link_bps` in combined mode).
                    if (ps.prev_counters) |prev| {
                        const rx_bps = @as(f64, @floatFromInt(rx -% prev.rx)) * 8.0 / dt;
                        const tx_bps = @as(f64, @floatFromInt(tx -% prev.tx)) * 8.0 / dt;
                        const link_bps = @as(f64, @floatFromInt(speed_mbps)) * 1e6;

                        util = @min(switch (cfg.rate_mode) {
                            .max => @max(rx_bps, tx_bps) / link_bps,
                            .combined => (rx_bps + tx_bps) / (2.0 * link_bps),
                        }, 1.0);
                    }

                    ps.prev_counters = .{ .rx = rx, .tx = tx };
                }

                ps.smooth_util = if (ticks == 0) util else std.math.lerp(ps.smooth_util, util, cfg.ema_alpha);

                const rgb = sampleGradient(mapUtilization(ps.smooth_util, cfg.curve, cfg.log_floor));
                pwm = .{
                    channelToPwm(rgb.r, cfg.brightness, cfg.gamma),
                    channelToPwm(rgb.g, cfg.brightness, cfg.gamma),
                    channelToPwm(rgb.b, cfg.brightness, cfg.gamma),
                    0,
                };
            } else {
                ps.prev_counters = null;
                ps.smooth_util = 0.0;
            }

            // Stage changed ports with `immediate = false`, then commit all
            // staged updates atomically at the end of the tick.
            const changed = ps.last_pwm == null or !std.meta.eql(ps.last_pwm.?, pwm);
            if (changed or cfg.dry_run) {
                const pkt = encodePortPwm(ps.mcu_port, cfg.behavior, pwm, false);

                if (cfg.dry_run) {
                    try stdout.print("port {d:>2} ({s:<5}) {s:<4} {d:>5}M util={d:>6.2}% pwm=({d:>5},{d:>5},{d:>5}) pkt={x}\n", .{
                        ps.mcu_port + 1,
                        ps.ifname,
                        if (up) "up" else "down",
                        @as(u64, @intCast(speed_mbps)),
                        ps.smooth_util * 100.0,
                        pwm[0],
                        pwm[1],
                        pwm[2],
                        &pkt,
                    });
                } else if (i2c_file) |file| {
                    // Forget the cached PWM on failure so the port is retried
                    // next tick even if its color does not change.
                    if (i2cWriteFrame(file.handle, &pkt)) |_| {
                        ps.last_pwm = pwm;
                        staged[i] = true;
                        any_staged = true;
                    } else |_| {
                        ps.last_pwm = null;
                        if (cfg.verbose) {
                            try stderr.print("etherlight-traffic: write port {d} failed\n", .{ps.mcu_port + 1});
                            try stderr.flush();
                        }
                    }
                }
            }
        }

        if (cfg.dry_run) {
            try stdout.flush();
        } else if (any_staged) {
            if (i2c_file) |file| {
                i2cWriteReg(file.handle, reg_commit, 0x00) catch {
                    // Staged updates may not have been applied; resend them all.
                    for (cfg.ports[0..cfg.num_ports], staged[0..cfg.num_ports]) |*ps, was_staged| {
                        if (was_staged) ps.last_pwm = null;
                    }

                    if (cfg.verbose) {
                        try stderr.writeAll("etherlight-traffic: commit failed\n");
                        try stderr.flush();
                    }
                };
            }
        }

        ticks += 1;
        if (cfg.oneshot and ticks >= 2) break;

        io.sleep(.fromMilliseconds(cfg.interval_ms), .awake) catch {};
    }
}

test "CRC-8/SMBUS matches standard check vector" {
    try std.testing.expectEqual(@as(u8, 0xf4), Crc8Smbus.hash("123456789"));
}

test "encodePortPwm produces valid 13-byte cmd 0x20 frame" {
    const pkt = encodePortPwm(0, .steady, .{ 0x1234, 0x5678, 0x9abc, 0x0000 }, false);
    const payload = [_]u8{ 0x00, 0x08, 0x12, 0x34, 0x56, 0x78, 0x9a, 0xbc, 0x00, 0x00, 0x00 };
    const expected = [_]u8{0x20} ++ payload ++ [_]u8{Crc8Smbus.hash(&payload)};
    try std.testing.expectEqualSlices(u8, &expected, &pkt);
}

test "mapUtilization log curve spans floor to saturation" {
    try std.testing.expectEqual(@as(f64, 0.0), mapUtilization(0.0, .log, 1e-4));
    try std.testing.expectApproxEqAbs(@as(f64, 0.25), mapUtilization(0.001, .log, 1e-4), 1e-6);
    try std.testing.expectApproxEqAbs(@as(f64, 0.50), mapUtilization(0.01, .log, 1e-4), 1e-6);
    try std.testing.expectApproxEqAbs(@as(f64, 0.75), mapUtilization(0.10, .log, 1e-4), 1e-6);
    try std.testing.expectEqual(@as(f64, 1.0), mapUtilization(1.0, .log, 1e-4));
}

test "sampleGradient maps idle blue to saturated red" {
    const idle = sampleGradient(0.0);
    const sat = sampleGradient(1.0);
    try std.testing.expect(idle.b > 0.9 and idle.r < 0.05);
    try std.testing.expect(sat.r > 0.95 and sat.b < 0.05);
}

test "SMBus ioctl structs match the kernel ABI" {
    try std.testing.expectEqual(@as(usize, 34), @sizeOf(I2cSmbusData));
    try std.testing.expectEqual(@as(usize, 4), @offsetOf(I2cSmbusIoctlData, "size"));
    try std.testing.expectEqual(@as(usize, 8), @offsetOf(I2cSmbusIoctlData, "data"));
}
