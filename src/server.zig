const std = @import("std");
const builtin = @import("builtin");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const Request = std.http.Server.Request;
const paths = @import("paths.zig");
const protocol = @import("protocol.zig");
const upload = @import("upload.zig");
const view = @import("view.zig");
const retention = @import("retention.zig");
const comments = @import("comments.zig");
const edits = @import("edits.zig");

const log = std.log.scoped(.server);

/// Same-origin content path when no isolated content origin is configured.
const content_prefix = "/raw";

const State = struct {
    io: Io,
    data: Io.Dir,
    staging: Io.Dir,
    main_origin: protocol.Origin,
    content_origin: ?protocol.Origin,
    content_base: []const u8,
    connections: Io.Semaphore = .{ .permits = 16 },
    comment_locks: [32]Io.Mutex = @splat(.init),
};

const OpenShare = struct {
    id_dir: Io.Dir,
    root: Io.Dir,
    expires_at: ?i64,
    now_ms: i64,

    fn close(self: OpenShare, io: Io) void {
        self.root.close(io);
        self.id_dir.close(io);
    }
};

pub fn serve(io: Io, gpa: Allocator, env: *const std.process.Environ.Map) !void {
    const main_origin = try protocol.Origin.parse(gpa, env.get("ZSHARE_URL") orelse "http://localhost:8080");
    // Without an isolated content origin, shared HTML is served from {main}/raw
    // under a sandbox CSP, which still gives every document an opaque origin.
    const content_origin: ?protocol.Origin = if (env.get("ZSHARE_CONTENT_URL")) |text| blk: {
        if (text.len == 0) break :blk null;
        const origin = try protocol.Origin.parse(gpa, text);
        if (eq(main_origin.authority, origin.authority)) return error.ContentMustUseDifferentOrigin;
        // A direct private-IP deployment can isolate content on a second HTTPS port.
        if (eq(main_origin.host, origin.host)) {
            const ip = Io.net.IpAddress.parseIp4(main_origin.host, 0) catch return error.ContentMustUseDifferentHost;
            if (ip.ip4.bytes[0] != 10 or
                !std.mem.startsWith(u8, main_origin.url, "https://") or
                !std.mem.startsWith(u8, origin.url, "https://")) return error.ContentMustUseDifferentHost;
        }
        break :blk origin;
    } else null;

    const content_base = if (content_origin) |origin|
        origin.url
    else
        try std.fmt.allocPrint(gpa, "{s}" ++ content_prefix, .{main_origin.url});

    const data = try Io.Dir.cwd().createDirPathOpen(io, env.get("ZSHARE_DATA_DIR") orelse "./data", .{
        .permissions = .fromMode(0o700),
        .open_options = .{ .iterate = true, .follow_symlinks = false },
    });
    defer data.close(io);

    const staging = try data.createDirPathOpen(io, ".staging", .{
        .permissions = .fromMode(0o700),
        .open_options = .{ .iterate = true, .follow_symlinks = false },
    });
    defer staging.close(io);
    sweepStaging(io, staging);

    const retired = try data.createDirPathOpen(io, ".expired", .{
        .permissions = .fromMode(0o700),
        .open_options = .{ .iterate = true, .follow_symlinks = false },
    });
    defer retired.close(io);

    var state: State = .{
        .io = io,
        .data = data,
        .staging = staging,
        .main_origin = main_origin,
        .content_origin = content_origin,
        .content_base = content_base,
    };

    const listen = env.get("ZSHARE_LISTEN") orelse "127.0.0.1:8080";
    const address = try Io.net.IpAddress.parseLiteral(listen);
    const allow_non_loopback = env.get("ZSHARE_ALLOW_NON_LOOPBACK") orelse "0";
    if (eq(allow_non_loopback, "0")) {
        switch (address) {
            .ip4 => |ip| if (ip.bytes[0] != 127) return error.BackendMustListenOnLoopback,
            .ip6 => |ip| if (!ip.isLoopBack()) return error.BackendMustListenOnLoopback,
        }
    } else if (!eq(allow_non_loopback, "1")) return error.InvalidAllowNonLoopback;
    if (address.getPort() == 0) return error.InvalidPort;

    var listener = try address.listen(io, .{ .reuse_address = true });
    defer listener.deinit(io);
    log.info("listening on {s} ({s}, content {s})", .{ listen, main_origin.url, content_base });

    var group: Io.Group = .init;
    defer group.cancel(io);
    try group.concurrent(io, retention.run, .{ io, data, retired, &state.comment_locks });

    while (true) {
        try state.connections.wait(io);
        const stream = listener.accept(io) catch |err| {
            state.connections.post(io);
            switch (err) {
                error.ConnectionAborted, error.BlockedByFirewall, error.ProtocolFailure => continue,
                else => return err,
            }
        };
        group.concurrent(io, handleConnection, .{ &state, stream }) catch {
            stream.close(io);
            state.connections.post(io);
        };
    }
}

fn sweepStaging(io: Io, staging: Io.Dir) void {
    var it = staging.iterate();
    while (it.next(io) catch null) |entry| {
        staging.deleteTree(io, entry.name) catch |err| {
            log.warn("cleanup stale staging entry {s}: {s}", .{ entry.name, @errorName(err) });
        };
    }
}

fn applySocketTimeouts(stream: Io.net.Stream) void {
    if (comptime builtin.os.tag == .windows) return;
    const tv: std.posix.timeval = .{ .sec = 30, .usec = 0 };
    std.posix.setsockopt(stream.socket.handle, std.posix.SOL.SOCKET, std.posix.SO.RCVTIMEO, std.mem.asBytes(&tv)) catch {};
    std.posix.setsockopt(stream.socket.handle, std.posix.SOL.SOCKET, std.posix.SO.SNDTIMEO, std.mem.asBytes(&tv)) catch {};
}

fn handleConnection(state: *State, stream: Io.net.Stream) void {
    defer state.connections.post(state.io);
    defer stream.close(state.io);
    applySocketTimeouts(stream);

    var input_buffer: [16 * 1024]u8 = undefined;
    var output_buffer: [8 * 1024]u8 = undefined;
    var input = stream.reader(state.io, &input_buffer);
    var output = stream.writer(state.io, &output_buffer);
    var http = std.http.Server.init(&input.interface, &output.interface);
    var req = http.receiveHead() catch return;

    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    route(state, &req, arena.allocator()) catch |err| switch (err) {
        error.WriteFailed, error.ReadFailed, error.EndOfStream => {},
        else => log.warn("connection failed: {s}", .{@errorName(err)}),
    };
}

fn route(state: *State, req: *Request, gpa: Allocator) !void {
    // Validate request metadata before acknowledging the upload body.
    const expect = req.head.expect;
    req.head.expect = null;

    const host = oneHeader(req, "host") catch return problem(req, .bad_request, "duplicate Host header");
    const authority = host orelse return problem(req, .bad_request, "missing Host header");
    const from_main = std.ascii.eqlIgnoreCase(authority, state.main_origin.authority);
    const from_content = if (state.content_origin) |origin| std.ascii.eqlIgnoreCase(authority, origin.authority) else false;
    if (!from_main and !from_content) {
        return problem(req, .misdirected_request, "unknown host");
    }

    if (from_main and eq(req.head.target, protocol.endpoint)) {
        if (req.head.method != .POST) return methodNotAllowed(req, "POST");
        return publish(state, req, gpa, expect);
    }

    const route_path, const query = std.mem.cutScalar(u8, req.head.target, '?') orelse .{ req.head.target, "" };
    if (from_main and std.mem.startsWith(u8, route_path, protocol.endpoint ++ "/")) {
        return handleShareApi(state, req, gpa, route_path[protocol.endpoint.len..], query, expect);
    }
    if (req.head.method != .GET and req.head.method != .HEAD) return methodNotAllowed(req, "GET, HEAD");
    if (from_main and eq(route_path, "/")) return view.home(req, gpa, state.main_origin.url);
    if (from_main and try view.asset(req, gpa, req.head.target, state.main_origin.url)) return;

    // An external content host serves shares at the root; otherwise they live under {main}/raw.
    const content_path: ?[]const u8 = if (from_content)
        route_path
    else if (state.content_origin == null and std.mem.startsWith(u8, route_path, content_prefix))
        route_path[content_prefix.len..]
    else
        null;

    const share = parseShare(gpa, content_path orelse route_path) catch |err| switch (err) {
        error.OutOfMemory => return err,
        else => return problem(req, .not_found, "not found"),
    };

    const id_path = try std.fmt.allocPrint(gpa, "{s}/{s}", .{ share.date, share.uuid });
    const open = (try openLiveShare(state, req, id_path, share.name, true)) orelse return;
    defer open.close(state.io);

    const share_path = try std.fmt.allocPrint(gpa, "{s}/{s}", .{ id_path, share.name });
    const url_prefix = try paths.encode(gpa, try std.fmt.allocPrint(gpa, "/{s}/", .{share_path}));
    const site: view.Site = .{ .main_origin = state.main_origin.url, .content_base = state.content_base };

    if (content_path != null) {
        return view.content(req, gpa, state.io, open.root, site, url_prefix, share.relative) catch |err| switch (err) {
            error.FileNotFound, error.NotDir, error.IsDir => problem(req, .not_found, "not found"),
            else => err,
        };
    }

    const view_param = parseQueryParam(gpa, query, "view") catch null;
    const download_param = parseQueryParam(gpa, query, "download") catch null;
    const mode: view.Mode = if (download_param != null and eq(download_param.?, "1"))
        .download
    else if (view_param != null and eq(view_param.?, "source"))
        .source
    else if (view_param != null and eq(view_param.?, "diff"))
        .diff
    else
        .preview;
    const policy = edits.loadPolicy(gpa, state.io, open.id_dir) catch edits.PolicyRecord{};
    const meta: view.ShareMeta = .{
        .date = share.date,
        .expires_at = open.expires_at,
        .edit_policy = policy.policy.label(),
    };
    return view.show(req, gpa, state.io, open.root, site, url_prefix, share.name, share.relative, mode, meta) catch |err| switch (err) {
        error.FileNotFound, error.NotDir, error.IsDir => problem(req, .not_found, "not found"),
        else => err,
    };
}

/// Opens a live, non-expired share directory and verifies it has not been detached by the sweeper.
/// Sends the HTTP error response and returns `null` when unavailable.
fn openLiveShare(state: *State, req: *Request, id_path: []const u8, name: []const u8, iterate_root: bool) !?OpenShare {
    const io = state.io;
    const id_dir = state.data.openDir(io, id_path, .{ .follow_symlinks = false }) catch |err| {
        try switch (err) {
            error.FileNotFound, error.NotDir => problem(req, .not_found, "not found"),
            else => ioProblem(req, err),
        };
        return null;
    };
    errdefer id_dir.close(io);

    const root = id_dir.openDir(io, name, .{ .iterate = iterate_root, .follow_symlinks = false }) catch |err| {
        id_dir.close(io);
        try switch (err) {
            error.FileNotFound, error.NotDir => problem(req, .not_found, "not found"),
            else => ioProblem(req, err),
        };
        return null;
    };
    errdefer root.close(io);

    const now_ms = Io.Clock.real.now(io).toMilliseconds();
    const expires_at = retention.deadline(io, id_dir, retention.marker) catch |err| {
        root.close(io);
        id_dir.close(io);
        try ioProblem(req, err);
        return null;
    };
    if (expires_at) |deadline_ms| {
        if (now_ms >= deadline_ms) {
            root.close(io);
            id_dir.close(io);
            try problem(req, .not_found, "share has expired");
            return null;
        }
    }

    // The sweeper may have removed the marker after detaching this open UUID.
    state.data.access(io, id_path, .{}) catch |err| {
        root.close(io);
        id_dir.close(io);
        try switch (err) {
            error.FileNotFound => problem(req, .not_found, "not found"),
            else => ioProblem(req, err),
        };
        return null;
    };

    return .{ .id_dir = id_dir, .root = root, .expires_at = expires_at, .now_ms = now_ms };
}

fn publish(state: *State, req: *Request, gpa: Allocator, expect: ?[]const u8) !void {
    if (!try verifySameOriginWrite(state, req, false)) return;

    const length = req.head.content_length;
    if (req.head.transfer_encoding == .chunked and length != null) return problem(req, .bad_request, "ambiguous body framing");
    if (req.head.transfer_encoding == .none and length == null) return problem(req, .length_required, "body length required");
    if (length) |n| if (n > upload.max_wire) return problem(req, .payload_too_large, "upload exceeds wire limit");
    if (req.head.transfer_compression != .identity) return problem(req, .unsupported_media_type, "Content-Encoding not supported");

    const content_type = (oneHeader(req, "content-type") catch return problem(req, .bad_request, "duplicate Content-Type")) orelse "";
    const kind = protocol.kindFromMime(content_type) orelse return problem(req, .unsupported_media_type, "unsupported Content-Type");

    const name = (decodeHeader(req, gpa, protocol.name_header) catch |err| switch (err) {
        error.OutOfMemory => return ioProblem(req, err),
        else => return problem(req, .bad_request, "invalid share name"),
    }) orelse "";
    if (!paths.segmentValid(name)) return problem(req, .bad_request, "share name must be a single path segment");

    const entry = decodeHeader(req, gpa, protocol.entry_header) catch |err| switch (err) {
        error.OutOfMemory => return ioProblem(req, err),
        else => return problem(req, .bad_request, "invalid entry path"),
    };
    if (entry) |path| if (!paths.relativeValid(path)) return problem(req, .bad_request, "invalid entry path");

    const expires_header = oneHeader(req, protocol.expires_header) catch return problem(req, .bad_request, "duplicate expiration header");
    const expires_in = retention.parseSeconds(expires_header orelse "0") catch
        return problem(req, .bad_request, "expiration must be 0 to 31536000 seconds");

    const policy_header = oneHeader(req, protocol.edit_policy_header) catch return problem(req, .bad_request, "duplicate edit policy header");
    const edit_policy = edits.EditPolicy.parse(policy_header orelse "open") catch
        return problem(req, .bad_request, "edit policy must be open or owner");

    const raw_token = oneHeader(req, protocol.edit_token_header) catch return problem(req, .bad_request, "duplicate edit token header");
    const raw_secret = oneHeader(req, protocol.client_secret_header) catch return problem(req, .bad_request, "duplicate client secret header");
    const caller_secret: ?[]const u8 = if (raw_token) |t| try gpa.dupe(u8, t) else if (raw_secret) |s| try gpa.dupe(u8, s) else null;

    const filename = if (kind == .file) blk: {
        const file = (decodeHeader(req, gpa, protocol.filename_header) catch |err| switch (err) {
            error.OutOfMemory => return ioProblem(req, err),
            else => return problem(req, .bad_request, "invalid filename"),
        }) orelse "";
        if (!paths.segmentValid(file)) return problem(req, .bad_request, "invalid filename");
        break :blk file;
    } else null;

    if (expect) |value| if (!eq(value, "100-continue")) return problem(req, .expectation_failed, "unsupported expectation");

    const io = state.io;
    const uuid = makeUuid(io) catch |err| return ioProblem(req, err);
    state.staging.createDir(io, &uuid, .fromMode(0o700)) catch |err| return ioProblem(req, err);
    defer state.staging.deleteTree(io, &uuid) catch |err| log.warn("staging cleanup failed: {s}", .{@errorName(err)});

    const stage = state.staging.openDir(io, &uuid, .{ .follow_symlinks = false }) catch |err| return ioProblem(req, err);
    defer stage.close(io);
    stage.createDir(io, "files", .fromMode(0o700)) catch |err| return ioProblem(req, err);
    const dest = stage.openDir(io, "files", .{ .follow_symlinks = false }) catch |err| return ioProblem(req, err);
    defer dest.close(io);

    req.head.expect = expect;
    var body_buf: [8 * 1024]u8 = undefined;
    const body = try req.readerExpectContinue(&body_buf);
    const stats = upload.importBody(gpa, io, stage, dest, kind, filename, body, length) catch |err| switch (err) {
        error.LimitExceeded => return problem(req, .payload_too_large, "upload or extracted contents exceed limits"),
        error.InvalidArchive => return problem(req, .bad_request, "invalid or unsupported archive"),
        error.InvalidPath => return problem(req, .bad_request, "invalid archive path"),
        error.UnsupportedEntry => return problem(req, .bad_request, "unsupported archive entry type"),
        error.DuplicateEntry => return problem(req, .bad_request, "duplicate archive entry"),
        error.IncompleteBody, error.ReadFailed => return problem(req, .bad_request, "incomplete upload"),
        else => return ioProblem(req, err),
    };

    const entry_path = selectEntry(io, dest, entry, stats) catch |err| switch (err) {
        error.InvalidEntry => return problem(req, .unprocessable_entity, "entry does not name an uploaded file"),
        else => return ioProblem(req, err),
    };

    var generated_token_buf: [48]u8 = undefined;
    var returned_token: ?[]const u8 = null;
    var owner_hash_buf: [32]u8 = undefined;
    var owner_hash: ?[]const u8 = null;
    if (edit_policy == .owner) {
        if (edits.hashToken(caller_secret)) |h| {
            owner_hash_buf = h;
            owner_hash = &owner_hash_buf;
        } else {
            generated_token_buf = edits.generateToken(io) catch |err| return ioProblem(req, err);
            owner_hash_buf = edits.hashToken(&generated_token_buf).?;
            owner_hash = &owner_hash_buf;
            returned_token = &generated_token_buf;
        }
    }

    const now = Io.Clock.real.now(io);
    const date = utcDate(now.toSeconds());
    const root_url = try std.fmt.allocPrint(gpa, "{s}/{s}/{s}/{s}/", .{
        state.main_origin.url, &date, &uuid, try paths.encode(gpa, name),
    });
    const entry_url = if (entry_path) |path|
        try std.fmt.allocPrint(gpa, "{s}{s}", .{ root_url, try paths.encode(gpa, path) })
    else
        root_url;
    const json = try std.json.Stringify.valueAlloc(gpa, protocol.Share{
        .url = root_url,
        .entry_url = entry_url,
        .edit_policy = if (edit_policy == .owner) edit_policy.label() else null,
        .edit_token = returned_token,
    }, .{ .emit_null_optional_fields = false });

    const day = state.data.createDirPathOpen(io, &date, .{
        .permissions = .fromMode(0o700),
        .open_options = .{ .follow_symlinks = false },
    }) catch |err| return ioProblem(req, err);
    defer day.close(io);

    // Move upload data into a separate publication directory so a user's name cannot collide with staging names.
    stage.createDir(io, "publish", .fromMode(0o700)) catch |err| return ioProblem(req, err);
    const publish_dir = stage.openDir(io, "publish", .{ .follow_symlinks = false }) catch |err| return ioProblem(req, err);
    defer publish_dir.close(io);
    stage.rename("files", publish_dir, name, io) catch |err| return ioProblem(req, err);
    if (expires_in != 0) {
        retention.save(io, publish_dir, now.toMilliseconds() + @as(i64, expires_in) * std.time.ms_per_s) catch |err|
            return ioProblem(req, err);
    }
    if (edit_policy == .owner) {
        edits.savePolicy(gpa, io, publish_dir, edit_policy, owner_hash) catch |err|
            return ioProblem(req, err);
    }

    // Reserve the UUID; the single rename replaces only that empty reservation.
    day.createDir(io, &uuid, .fromMode(0o700)) catch |err| return ioProblem(req, err);
    stage.rename("publish", day, &uuid, io) catch |err| {
        day.deleteDir(io, &uuid) catch {};
        return ioProblem(req, err);
    };
    try req.respond(json, .{ .status = .created, .keep_alive = false, .extra_headers = &json_headers });
}

fn selectEntry(io: Io, root: Io.Dir, explicit: ?[]const u8, stats: upload.Stats) !?[]const u8 {
    if (explicit) |path| {
        if (!try isFile(io, root, path)) return error.InvalidEntry;
        return path;
    }
    for ([_][]const u8{ "index.html", "README.md" }) |candidate| {
        if (try isFile(io, root, candidate)) return candidate;
    }
    return if (stats.files == 1) stats.only_path else null;
}

fn isFile(io: Io, root: Io.Dir, path: []const u8) !bool {
    const stat = root.statFile(io, path, .{ .follow_symlinks = false }) catch |err| switch (err) {
        error.FileNotFound, error.NotDir => return false,
        else => return err,
    };
    return stat.kind == .file;
}

fn eq(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

fn oneHeader(req: *Request, name: []const u8) !?[]const u8 {
    var found: ?[]const u8 = null;
    var it = req.iterateHeaders();
    while (it.next()) |header| {
        if (!std.ascii.eqlIgnoreCase(header.name, name)) continue;
        if (found != null) return error.DuplicateHeader;
        found = header.value;
    }
    return found;
}

fn decodeHeader(req: *Request, gpa: Allocator, name: []const u8) !?[]const u8 {
    const raw = (try oneHeader(req, name)) orelse return null;
    const decoded = try paths.decode(gpa, raw);
    // The HTTP reader reuses the header buffer while streaming the body.
    return if (decoded.ptr == raw.ptr) try gpa.dupe(u8, decoded) else decoded;
}

const SharePath = struct { date: []const u8, uuid: []const u8, name: []const u8, relative: []const u8 };

fn parseShare(gpa: Allocator, url: []const u8) !SharePath {
    if (url.len == 0 or url[0] != '/') return error.InvalidPath;
    var parts = std.mem.splitScalar(u8, url[1..], '/');
    const date = parts.next() orelse return error.InvalidPath;
    if (!paths.dateValid(date)) return error.InvalidPath;
    const uuid = parts.next() orelse return error.InvalidPath;
    if (!paths.uuidValid(uuid)) return error.InvalidPath;
    const name = try paths.decode(gpa, parts.next() orelse return error.InvalidPath);
    if (!paths.segmentValid(name)) return error.InvalidPath;
    const relative = try paths.decode(gpa, parts.rest());
    if (relative.len != 0 and !paths.relativeValid(relative)) return error.InvalidPath;
    return .{ .date = date, .uuid = uuid, .name = name, .relative = relative };
}

fn utcDate(seconds: i64) [10]u8 {
    const clamped: u64 = @intCast(std.math.clamp(seconds, 0, 253402300799));
    const year_day = (std.time.epoch.EpochSeconds{ .secs = clamped }).getEpochDay().calculateYearDay();
    const month_day = year_day.calculateMonthDay();
    var out: [10]u8 = undefined;
    _ = std.fmt.bufPrint(&out, "{d:0>4}-{d:0>2}-{d:0>2}", .{
        year_day.year,
        month_day.month.numeric(),
        @as(u8, month_day.day_index) + 1,
    }) catch unreachable;
    return out;
}

fn makeUuid(io: Io) ![36]u8 {
    var bytes: [16]u8 = undefined;
    try io.randomSecure(&bytes);
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    const hex = std.fmt.bytesToHex(bytes, .lower);
    return (hex[0..8].* ++ "-" ++ hex[8..12].* ++ "-" ++ hex[12..16].* ++ "-" ++ hex[16..20].* ++ "-" ++ hex[20..32].*)[0..36].*;
}

const json_headers = [_]std.http.Header{
    .{ .name = "content-type", .value = "application/json; charset=utf-8" },
    .{ .name = "x-content-type-options", .value = "nosniff" },
    .{ .name = "cache-control", .value = "no-store" },
};

const no_content_headers = [_]std.http.Header{
    .{ .name = "cache-control", .value = "no-store" },
    .{ .name = "x-content-type-options", .value = "nosniff" },
};

fn problem(req: *Request, status: std.http.Status, message: []const u8) !void {
    var buffer: [512]u8 = undefined;
    var writer: Io.Writer = .fixed(&buffer);
    try std.json.Stringify.value(.{ .@"error" = message }, .{}, &writer);
    return req.respond(writer.buffered(), .{ .status = status, .keep_alive = false, .extra_headers = &json_headers });
}

fn methodNotAllowed(req: *Request, allow: []const u8) !void {
    return req.respond("{\"error\":\"method not allowed\"}\n", .{
        .status = .method_not_allowed,
        .keep_alive = false,
        .extra_headers = &(.{std.http.Header{ .name = "allow", .value = allow }} ++ json_headers),
    });
}

fn ioProblem(req: *Request, err: anyerror) !void {
    log.warn("share store: {s}", .{@errorName(err)});
    return problem(req, .internal_server_error, "share store error");
}

const ShareApiRoute = struct {
    date: []const u8,
    uuid: []const u8,
    name: []const u8,
    resource: []const u8,
    tail: []const u8,
};

fn parseShareApiRoute(gpa: Allocator, subpath: []const u8) !ShareApiRoute {
    // Dupe subpath into request arena because reading the HTTP body may rebase the header buffer.
    if (subpath.len == 0 or subpath[0] != '/') return error.InvalidPath;
    const owned = try gpa.dupe(u8, subpath);
    var parts = std.mem.splitScalar(u8, owned[1..], '/');
    const date = parts.next() orelse return error.InvalidPath;
    if (!paths.dateValid(date)) return error.InvalidPath;
    const uuid = parts.next() orelse return error.InvalidPath;
    if (!paths.uuidValid(uuid)) return error.InvalidPath;
    const name = try paths.decode(gpa, parts.next() orelse return error.InvalidPath);
    if (!paths.segmentValid(name)) return error.InvalidPath;
    const resource = parts.next() orelse "";
    return .{ .date = date, .uuid = uuid, .name = name, .resource = resource, .tail = parts.rest() };
}

fn readLimitedBody(req: *Request, gpa: Allocator, limit: usize, expect: ?[]const u8) ![]const u8 {
    if (req.head.transfer_compression != .identity) return error.UnsupportedMediaType;
    if (req.head.content_length) |n| {
        if (n > limit) return error.PayloadTooLarge;
    }
    if (expect) |value| {
        if (!std.ascii.eqlIgnoreCase(value, "100-continue")) return error.ExpectationFailed;
        req.head.expect = value;
    }
    var buf: [4096]u8 = undefined;
    const reader = req.readerExpectContinue(&buf) catch return error.ReadFailed;
    return reader.allocRemaining(gpa, .limited(limit)) catch |err| switch (err) {
        error.StreamTooLong => error.PayloadTooLarge,
        else => err,
    };
}

fn verifySameOriginWrite(state: *State, req: *Request, require_json: bool) !bool {
    const origin = oneHeader(req, "origin") catch {
        try problem(req, .bad_request, "duplicate Origin header");
        return false;
    };
    if (origin) |value| {
        if (!eq(value, state.main_origin.url)) {
            try problem(req, .forbidden, "cross-origin write is not allowed");
            return false;
        }
    }
    const fetch_site = oneHeader(req, "sec-fetch-site") catch {
        try problem(req, .bad_request, "duplicate Sec-Fetch-Site header");
        return false;
    };
    if (fetch_site) |site| {
        if (!eq(site, "same-origin") and !eq(site, "none")) {
            try problem(req, .forbidden, "cross-site write is not allowed");
            return false;
        }
    }
    if (require_json) {
        const ct = (oneHeader(req, "content-type") catch {
            try problem(req, .bad_request, "duplicate Content-Type");
            return false;
        }) orelse "";
        const base = std.mem.trim(u8, std.mem.sliceTo(ct, ';'), " \t");
        if (!std.ascii.eqlIgnoreCase(base, "application/json")) {
            try problem(req, .unsupported_media_type, "Content-Type must be application/json");
            return false;
        }
    }
    return true;
}

fn parseQueryParam(gpa: Allocator, query: []const u8, key: []const u8) !?[]const u8 {
    if (query.len == 0) return null;
    var pairs = std.mem.splitScalar(u8, query, '&');
    while (pairs.next()) |pair| {
        if (pair.len == 0) continue;
        const k, const v = std.mem.cutScalar(u8, pair, '=') orelse .{ pair, "" };
        if (eq(k, key)) return try paths.decodeQuery(gpa, v);
    }
    return null;
}

fn parseJsonPayload(comptime T: type, gpa: Allocator, req: *Request, body: []const u8) !?T {
    return std.json.parseFromSliceLeaky(T, gpa, body, .{ .ignore_unknown_fields = true }) catch {
        try problem(req, .bad_request, "invalid JSON payload");
        return null;
    };
}

fn commentProblem(req: *Request, err: anyerror) !void {
    return switch (err) {
        error.InvalidInput, error.InvalidAnchor => problem(req, .bad_request, "invalid comment input"),
        error.InvalidFile => problem(req, .bad_request, "invalid or missing file path"),
        error.NotFound => problem(req, .not_found, "comment or thread not found"),
        error.Forbidden => problem(req, .forbidden, "not authorized to delete this comment"),
        error.LimitExceeded => problem(req, .conflict, "comment limit reached for this share"),
        else => ioProblem(req, err),
    };
}

fn editProblem(req: *Request, err: anyerror) !void {
    return switch (err) {
        error.InvalidFile => problem(req, .bad_request, "invalid file path"),
        error.InvalidUtf8 => problem(req, .bad_request, "content must be valid UTF-8"),
        error.InvalidAnchor => problem(req, .bad_request, "invalid comment anchor"),
        error.FileNotFound, error.NotFound => problem(req, .not_found, "file or revision not found"),
        error.LimitExceeded => problem(req, .payload_too_large, "file exceeds 2 MiB inline edit limit"),
        error.Conflict => problem(req, .conflict, "document has changed since you loaded it; refresh and retry"),
        error.AnchorDrift => problem(req, .conflict, "target lines have changed since this comment was posted; open editor to apply manually"),
        error.AmbiguousAnchor => problem(req, .conflict, "could not uniquely locate this selection in raw source; open editor to apply manually"),
        else => ioProblem(req, err),
    };
}

fn extractAuthTokens(req: *Request, gpa: Allocator) !struct { edit_token: ?[]const u8, client_secret: ?[]const u8 } {
    const et = try oneHeader(req, protocol.edit_token_header);
    const cs = try oneHeader(req, protocol.client_secret_header);
    return .{
        .edit_token = if (et) |v| try gpa.dupe(u8, v) else null,
        .client_secret = if (cs) |v| try gpa.dupe(u8, v) else null,
    };
}

fn handleShareApi(state: *State, req: *Request, gpa: Allocator, subpath: []const u8, query: []const u8, expect: ?[]const u8) !void {
    const parsed = parseShareApiRoute(gpa, subpath) catch |err| switch (err) {
        error.OutOfMemory => return err,
        else => return problem(req, .not_found, "not found"),
    };

    if (parsed.resource.len == 0) {
        if (parsed.tail.len != 0) return problem(req, .not_found, "not found");
        if (req.head.method != .PUT) return methodNotAllowed(req, "PUT");
        return handleShareUpdate(state, req, gpa, parsed, expect);
    }
    if (eq(parsed.resource, "files")) {
        if (req.head.method != .PUT) return methodNotAllowed(req, "PUT");
        return handleFileUpdate(state, req, gpa, parsed, expect);
    }
    if (eq(parsed.resource, "revisions")) {
        return handleRevisions(state, req, gpa, parsed, query, expect);
    }
    if (eq(parsed.resource, "comments")) {
        return handleComments(state, req, gpa, parsed, query, expect);
    }
    return problem(req, .not_found, "not found");
}

fn handleShareUpdate(state: *State, req: *Request, gpa: Allocator, parsed: ShareApiRoute, expect: ?[]const u8) !void {
    if (!try verifySameOriginWrite(state, req, false)) return;

    const length = req.head.content_length;
    if (req.head.transfer_encoding == .chunked and length != null) return problem(req, .bad_request, "ambiguous body framing");
    if (req.head.transfer_encoding == .none and length == null) return problem(req, .length_required, "body length required");
    if (length) |n| if (n > upload.max_wire) return problem(req, .payload_too_large, "upload exceeds wire limit");
    if (req.head.transfer_compression != .identity) return problem(req, .unsupported_media_type, "Content-Encoding not supported");

    const content_type = (oneHeader(req, "content-type") catch return problem(req, .bad_request, "duplicate Content-Type")) orelse "";
    const kind = protocol.kindFromMime(content_type) orelse return problem(req, .unsupported_media_type, "unsupported Content-Type");

    const entry = decodeHeader(req, gpa, protocol.entry_header) catch |err| switch (err) {
        error.OutOfMemory => return ioProblem(req, err),
        else => return problem(req, .bad_request, "invalid entry path"),
    };
    if (entry) |path| if (!paths.relativeValid(path)) return problem(req, .bad_request, "invalid entry path");

    const filename = if (kind == .file) blk: {
        const file = (decodeHeader(req, gpa, protocol.filename_header) catch |err| switch (err) {
            error.OutOfMemory => return ioProblem(req, err),
            else => return problem(req, .bad_request, "invalid filename"),
        }) orelse "";
        if (!paths.segmentValid(file)) return problem(req, .bad_request, "invalid filename");
        break :blk file;
    } else null;

    if (expect) |value| if (!eq(value, "100-continue")) return problem(req, .expectation_failed, "unsupported expectation");

    const tokens = extractAuthTokens(req, gpa) catch return problem(req, .bad_request, "duplicate auth header");
    const id_path = try std.fmt.allocPrint(gpa, "{s}/{s}", .{ parsed.date, parsed.uuid });
    const lock = &state.comment_locks[comments.shardIndex(parsed.uuid, state.comment_locks.len)];

    // Verify share exists and caller is authorized BEFORE acknowledging body upload.
    {
        try lock.lock(state.io);
        defer lock.unlock(state.io);
        const open = (try openLiveShare(state, req, id_path, parsed.name, false)) orelse return;
        defer open.close(state.io);
        const policy = edits.loadPolicy(gpa, state.io, open.id_dir) catch |err| return ioProblem(req, err);
        if (!edits.canEdit(policy, tokens.edit_token, tokens.client_secret)) {
            return problem(req, .forbidden, "this share is owner-only; provide a valid edit token");
        }
    }

    const io = state.io;
    const stage_id = makeUuid(io) catch |err| return ioProblem(req, err);
    state.staging.createDir(io, &stage_id, .fromMode(0o700)) catch |err| return ioProblem(req, err);
    defer state.staging.deleteTree(io, &stage_id) catch |err| log.warn("staging cleanup failed: {s}", .{@errorName(err)});

    const stage = state.staging.openDir(io, &stage_id, .{ .follow_symlinks = false }) catch |err| return ioProblem(req, err);
    defer stage.close(io);
    stage.createDir(io, "files", .fromMode(0o700)) catch |err| return ioProblem(req, err);
    const dest = stage.openDir(io, "files", .{ .follow_symlinks = false }) catch |err| return ioProblem(req, err);
    defer dest.close(io);

    req.head.expect = expect;
    var body_buf: [8 * 1024]u8 = undefined;
    const body = try req.readerExpectContinue(&body_buf);
    const stats = upload.importBody(gpa, io, stage, dest, kind, filename, body, length) catch |err| switch (err) {
        error.LimitExceeded => return problem(req, .payload_too_large, "upload or extracted contents exceed limits"),
        error.InvalidArchive => return problem(req, .bad_request, "invalid or unsupported archive"),
        error.InvalidPath => return problem(req, .bad_request, "invalid archive path"),
        error.UnsupportedEntry => return problem(req, .bad_request, "unsupported archive entry type"),
        error.DuplicateEntry => return problem(req, .bad_request, "duplicate archive entry"),
        error.IncompleteBody, error.ReadFailed => return problem(req, .bad_request, "incomplete upload"),
        else => return ioProblem(req, err),
    };

    const entry_path = selectEntry(io, dest, entry, stats) catch |err| switch (err) {
        error.InvalidEntry => return problem(req, .unprocessable_entity, "entry does not name an uploaded file"),
        else => return ioProblem(req, err),
    };

    const json = blk: {
        try lock.lock(io);
        defer lock.unlock(io);

        const open = (try openLiveShare(state, req, id_path, parsed.name, false)) orelse return;
        defer open.close(io);
        const policy = edits.loadPolicy(gpa, io, open.id_dir) catch |err| return ioProblem(req, err);
        if (!edits.canEdit(policy, tokens.edit_token, tokens.client_secret)) {
            return problem(req, .forbidden, "this share is owner-only; provide a valid edit token");
        }

        // If updating a single UTF-8 file in place, snapshot the previous version for History / Undo.
        if (kind == .file) {
            if (filename) |fname| {
                if (edits.readTextFile(gpa, io, open.root, fname)) |old_bytes| {
                    defer gpa.free(old_bytes);
                    if (edits.readTextFile(gpa, io, dest, fname)) |new_bytes| {
                        defer gpa.free(new_bytes);
                        const old_rev = edits.computeRev(old_bytes);
                        const new_rev = edits.computeRev(new_bytes);
                        if (!std.mem.eql(u8, &old_rev, &new_rev)) {
                            _ = edits.saveRevisionSnapshot(gpa, io, open.id_dir, fname, old_bytes, &old_rev, &new_rev, "CLI", "CLI update", open.now_ms) catch {};
                        }
                    } else |_| {}
                } else |_| {}
            }
        }

        // Swap old share directory to staging backup, move new files into place.
        open.id_dir.rename(parsed.name, stage, "old", io) catch |err| return ioProblem(req, err);
        stage.rename("files", open.id_dir, parsed.name, io) catch |err| {
            stage.rename("old", open.id_dir, parsed.name, io) catch {};
            return ioProblem(req, err);
        };

        const root_url = try std.fmt.allocPrint(gpa, "{s}/{s}/{s}/{s}/", .{
            state.main_origin.url, parsed.date, parsed.uuid, try paths.encode(gpa, parsed.name),
        });
        const entry_url = if (entry_path) |path|
            try std.fmt.allocPrint(gpa, "{s}{s}", .{ root_url, try paths.encode(gpa, path) })
        else
            root_url;
        break :blk try std.json.Stringify.valueAlloc(gpa, protocol.Share{
            .url = root_url,
            .entry_url = entry_url,
            .edit_policy = if (policy.policy == .owner) policy.policy.label() else null,
        }, .{ .emit_null_optional_fields = false });
    };
    try req.respond(json, .{ .status = .ok, .keep_alive = false, .extra_headers = &json_headers });
}

const FileEditInput = struct {
    content: []const u8,
    base_rev: ?[]const u8 = null,
    author: ?[]const u8 = null,
    summary: ?[]const u8 = null,
};

fn handleFileUpdate(state: *State, req: *Request, gpa: Allocator, parsed: ShareApiRoute, expect: ?[]const u8) !void {
    if (!try verifySameOriginWrite(state, req, true)) return;
    if (parsed.tail.len == 0) return problem(req, .bad_request, "missing target file path");
    const relative = paths.decode(gpa, parsed.tail) catch return problem(req, .bad_request, "invalid file path");
    if (!paths.relativeValid(relative)) return problem(req, .bad_request, "invalid file path");

    const tokens = extractAuthTokens(req, gpa) catch return problem(req, .bad_request, "duplicate auth header");
    const id_path = try std.fmt.allocPrint(gpa, "{s}/{s}", .{ parsed.date, parsed.uuid });
    const lock = &state.comment_locks[comments.shardIndex(parsed.uuid, state.comment_locks.len)];

    // Pre-check share existence and owner-only authorization before buffering up to 2 MiB of body.
    {
        try lock.lock(state.io);
        defer lock.unlock(state.io);
        const pre = (try openLiveShare(state, req, id_path, parsed.name, false)) orelse return;
        defer pre.close(state.io);
        const pre_policy = edits.loadPolicy(gpa, state.io, pre.id_dir) catch |err| return ioProblem(req, err);
        if (!edits.canEdit(pre_policy, tokens.edit_token, tokens.client_secret)) {
            return problem(req, .forbidden, "this share is owner-only; unlock with the edit token to modify");
        }
    }

    const body = readLimitedBody(req, gpa, edits.max_edit_wire, expect) catch |err| return switch (err) {
        error.PayloadTooLarge => problem(req, .payload_too_large, "file exceeds 2 MiB inline edit limit"),
        error.UnsupportedMediaType => problem(req, .unsupported_media_type, "Content-Encoding not supported"),
        error.ExpectationFailed => problem(req, .expectation_failed, "Expect header not supported"),
        else => problem(req, .bad_request, "invalid request body"),
    };
    const input = (try parseJsonPayload(FileEditInput, gpa, req, body)) orelse return;

    const out = blk: {
        try lock.lock(state.io);
        defer lock.unlock(state.io);

        const open = (try openLiveShare(state, req, id_path, parsed.name, false)) orelse return;
        defer open.close(state.io);

        const policy = edits.loadPolicy(gpa, state.io, open.id_dir) catch |err| return ioProblem(req, err);
        if (!edits.canEdit(policy, tokens.edit_token, tokens.client_secret)) {
            return problem(req, .forbidden, "this share is owner-only; unlock with the edit token to modify");
        }

        const author = edits.cleanAuthor(input.author);
        const summary = edits.cleanSummary(input.summary, "Manual edit");
        const res = edits.replaceTextFile(gpa, state.io, open.id_dir, open.root, relative, input.content, input.base_rev, author, summary, open.now_ms) catch |err|
            return editProblem(req, err);

        break :blk try std.json.Stringify.valueAlloc(gpa, .{
            .rev = res.new_rev[0..],
            .size = res.size,
            .revision_id = res.revision_id,
            .ts = res.ts,
        }, .{ .emit_null_optional_fields = false });
    };
    return req.respond(out, .{ .status = .ok, .keep_alive = false, .extra_headers = &json_headers });
}

const RestoreInput = struct {
    base_rev: ?[]const u8 = null,
    author: ?[]const u8 = null,
};

fn handleRevisions(state: *State, req: *Request, gpa: Allocator, parsed: ShareApiRoute, query: []const u8, expect: ?[]const u8) !void {
    const method = req.head.method;
    switch (method) {
        .GET, .POST => {},
        else => return methodNotAllowed(req, "GET, POST"),
    }

    const tokens = extractAuthTokens(req, gpa) catch return problem(req, .bad_request, "duplicate auth header");
    const id_path = try std.fmt.allocPrint(gpa, "{s}/{s}", .{ parsed.date, parsed.uuid });
    const lock = &state.comment_locks[comments.shardIndex(parsed.uuid, state.comment_locks.len)];

    if (method == .GET) {
        const out = blk: {
            try lock.lock(state.io);
            defer lock.unlock(state.io);

            const open = (try openLiveShare(state, req, id_path, parsed.name, false)) orelse return;
            defer open.close(state.io);
            const policy = edits.loadPolicy(gpa, state.io, open.id_dir) catch |err| return ioProblem(req, err);
            const allowed = edits.canEdit(policy, tokens.edit_token, tokens.client_secret);

            if (parsed.tail.len == 0) {
                const file_filter = parseQueryParam(gpa, query, "file") catch return problem(req, .bad_request, "invalid file filter");
                var rev_buf: [16]u8 = undefined;
                var cur_rev: ?[]const u8 = null;
                if (file_filter) |rel| {
                    if (rel.len != 0) {
                        if (edits.readTextFile(gpa, state.io, open.root, rel)) |bytes| {
                            defer gpa.free(bytes);
                            rev_buf = edits.computeRev(bytes);
                            cur_rev = &rev_buf;
                        } else |_| {}
                    }
                }
                break :blk edits.listRevisionsJson(gpa, state.io, open.id_dir, file_filter, cur_rev, policy.policy, allowed) catch |err|
                    return editProblem(req, err);
            }

            if (std.mem.findScalar(u8, parsed.tail, '/') != null) return problem(req, .not_found, "not found");
            const loaded = edits.loadRevisionContent(gpa, state.io, open.id_dir, parsed.tail) catch |err|
                return editProblem(req, err);
            break :blk try std.json.Stringify.valueAlloc(gpa, .{
                .id = loaded.entry.id,
                .file = loaded.entry.file,
                .rev = loaded.entry.rev,
                .author = loaded.entry.author,
                .summary = loaded.entry.summary,
                .ts = loaded.entry.ts,
                .content = loaded.content,
            }, .{});
        };
        return req.respond(out, .{ .status = .ok, .keep_alive = false, .extra_headers = &json_headers });
    }

    // POST /revisions/{rev_id}/restore
    const rev_id, const action = std.mem.cutScalar(u8, parsed.tail, '/') orelse return problem(req, .not_found, "not found");
    if (!eq(action, "restore")) return problem(req, .not_found, "not found");
    if (!try verifySameOriginWrite(state, req, true)) return;
    const body = readLimitedBody(req, gpa, 8 * 1024, expect) catch |err| return switch (err) {
        error.PayloadTooLarge => problem(req, .payload_too_large, "payload too large"),
        error.UnsupportedMediaType => problem(req, .unsupported_media_type, "Content-Encoding not supported"),
        error.ExpectationFailed => problem(req, .expectation_failed, "Expect header not supported"),
        else => problem(req, .bad_request, "invalid request body"),
    };
    const input = (try parseJsonPayload(RestoreInput, gpa, req, body)) orelse return;

    const out = blk: {
        try lock.lock(state.io);
        defer lock.unlock(state.io);

        const open = (try openLiveShare(state, req, id_path, parsed.name, false)) orelse return;
        defer open.close(state.io);
        const policy = edits.loadPolicy(gpa, state.io, open.id_dir) catch |err| return ioProblem(req, err);
        if (!edits.canEdit(policy, tokens.edit_token, tokens.client_secret)) {
            return problem(req, .forbidden, "this share is owner-only; unlock with the edit token to restore");
        }

        const loaded = edits.loadRevisionContent(gpa, state.io, open.id_dir, rev_id) catch |err|
            return editProblem(req, err);
        const summary = try std.fmt.allocPrint(gpa, "Restored {s}", .{rev_id});
        const author = edits.cleanAuthor(input.author);
        const res = edits.replaceTextFile(gpa, state.io, open.id_dir, open.root, loaded.entry.file, loaded.content, input.base_rev, author, summary, open.now_ms) catch |err|
            return editProblem(req, err);

        break :blk try std.json.Stringify.valueAlloc(gpa, .{
            .rev = res.new_rev[0..],
            .size = res.size,
            .revision_id = res.revision_id,
            .ts = res.ts,
        }, .{ .emit_null_optional_fields = false });
    };
    return req.respond(out, .{ .status = .ok, .keep_alive = false, .extra_headers = &json_headers });
}

const ApplyCommentInput = struct {
    replacement: []const u8,
    base_rev: ?[]const u8 = null,
    author: ?[]const u8 = null,
    resolve: bool = true,
};

fn handleComments(state: *State, req: *Request, gpa: Allocator, parsed: ShareApiRoute, query: []const u8, expect: ?[]const u8) !void {
    const method = req.head.method;
    switch (method) {
        .GET, .POST, .PATCH, .DELETE => {},
        else => return methodNotAllowed(req, "GET, POST, PATCH, DELETE"),
    }

    const tokens = extractAuthTokens(req, gpa) catch return problem(req, .bad_request, "duplicate auth header");
    const secret_copy = tokens.client_secret;

    const id_path = try std.fmt.allocPrint(gpa, "{s}/{s}", .{ parsed.date, parsed.uuid });
    const lock = &state.comment_locks[comments.shardIndex(parsed.uuid, state.comment_locks.len)];

    if (method == .GET) {
        if (parsed.tail.len != 0) return problem(req, .not_found, "not found");
        const file_filter = parseQueryParam(gpa, query, "file") catch return problem(req, .bad_request, "invalid file filter");
        const since_raw = parseQueryParam(gpa, query, "since") catch return problem(req, .bad_request, "invalid since parameter");
        const since_seq: ?u64 = if (since_raw) |s| (if (s.len == 0)
            null
        else
            std.fmt.parseInt(u64, s, 10) catch return problem(req, .bad_request, "invalid since parameter")) else null;

        const payload = blk: {
            try lock.lock(state.io);
            defer lock.unlock(state.io);

            const open = (try openLiveShare(state, req, id_path, parsed.name, false)) orelse return;
            defer open.close(state.io);

            break :blk comments.listJson(gpa, state.io, open.id_dir, file_filter, since_seq, secret_copy) catch |err|
                return commentProblem(req, err);
        };
        if (payload == null) {
            return req.respond("", .{ .status = .no_content, .keep_alive = false, .extra_headers = &no_content_headers });
        }
        return req.respond(payload.?, .{ .status = .ok, .keep_alive = false, .extra_headers = &json_headers });
    }

    // Mutating operations: POST, PATCH, DELETE.
    if (!try verifySameOriginWrite(state, req, method != .DELETE)) return;
    const body = if (method == .DELETE) "" else readLimitedBody(req, gpa, comments.max_body_wire, expect) catch |err| return switch (err) {
        error.PayloadTooLarge => problem(req, .payload_too_large, "comment payload exceeds 16 KiB"),
        error.UnsupportedMediaType => problem(req, .unsupported_media_type, "Content-Encoding not supported"),
        error.ExpectationFailed => problem(req, .expectation_failed, "Expect header not supported"),
        else => problem(req, .bad_request, "invalid request body"),
    };

    const Resp = struct { status: std.http.Status, body: []const u8 };
    const resp: Resp = blk: {
        try lock.lock(state.io);
        defer lock.unlock(state.io);

        // Re-check expiration & public existence under the shard lock (coordinated with retention.sweep).
        const open = (try openLiveShare(state, req, id_path, parsed.name, false)) orelse return;
        defer open.close(state.io);

        switch (method) {
            .POST => if (parsed.tail.len == 0) {
                const input = (try parseJsonPayload(comments.CreateThreadInput, gpa, req, body)) orelse return;
                const out = comments.createThreadJson(gpa, state.io, open.id_dir, open.root, secret_copy, open.now_ms, input) catch |err|
                    return commentProblem(req, err);
                break :blk .{ .status = .created, .body = out };
            } else {
                const tid, const action = std.mem.cutScalar(u8, parsed.tail, '/') orelse return problem(req, .not_found, "not found");
                if (eq(action, "replies")) {
                    const input = (try parseJsonPayload(comments.CreateReplyInput, gpa, req, body)) orelse return;
                    const out = comments.addReplyJson(gpa, state.io, open.id_dir, secret_copy, open.now_ms, tid, input) catch |err|
                        return commentProblem(req, err);
                    break :blk .{ .status = .created, .body = out };
                }
                if (eq(action, "apply")) {
                    const policy = edits.loadPolicy(gpa, state.io, open.id_dir) catch |err| return ioProblem(req, err);
                    if (!edits.canEdit(policy, tokens.edit_token, tokens.client_secret)) {
                        return problem(req, .forbidden, "this share is owner-only; unlock with the edit token to apply changes");
                    }
                    const input = (try parseJsonPayload(ApplyCommentInput, gpa, req, body)) orelse return;
                    const thread = comments.getThread(gpa, state.io, open.id_dir, tid) catch |err|
                        return commentProblem(req, err);
                    if (thread.file.len == 0) return problem(req, .bad_request, "cannot apply replacement on directory-level comment");

                    const original = edits.readTextFile(gpa, state.io, open.root, thread.file) catch |err|
                        return editProblem(req, err);
                    const replaced = edits.applyAnchorReplacement(gpa, original, thread.anchor, input.replacement) catch |err|
                        return editProblem(req, err);
                    const author = edits.cleanAuthor(input.author);
                    const summary = try std.fmt.allocPrint(gpa, "Applied comment {s}", .{tid});
                    const res = edits.replaceTextFile(gpa, state.io, open.id_dir, open.root, thread.file, replaced.new_content, input.base_rev, author, summary, open.now_ms) catch |err|
                        return editProblem(req, err);
                    const next_seq = comments.recordApplied(gpa, state.io, open.id_dir, tid, thread.file, replaced.after_line, replaced.line_delta, author, input.resolve, open.now_ms) catch |err|
                        return commentProblem(req, err);

                    const out = try std.json.Stringify.valueAlloc(gpa, .{
                        .rev = res.new_rev[0..],
                        .size = res.size,
                        .revision_id = res.revision_id,
                        .seq = next_seq,
                        .line_delta = replaced.line_delta,
                    }, .{ .emit_null_optional_fields = false });
                    break :blk .{ .status = .ok, .body = out };
                }
                return problem(req, .not_found, "not found");
            },
            .PATCH => {
                if (parsed.tail.len == 0 or std.mem.findScalar(u8, parsed.tail, '/') != null) {
                    return problem(req, .not_found, "not found");
                }
                const input = (try parseJsonPayload(comments.ResolveInput, gpa, req, body)) orelse return;
                const out = comments.setResolvedJson(gpa, state.io, open.id_dir, open.now_ms, parsed.tail, input) catch |err|
                    return commentProblem(req, err);
                break :blk .{ .status = .ok, .body = out };
            },
            .DELETE => {
                const tid, const cid = std.mem.cutScalar(u8, parsed.tail, '/') orelse return problem(req, .not_found, "not found");
                if (std.mem.findScalar(u8, cid, '/') != null) return problem(req, .not_found, "not found");
                const out = comments.deleteCommentJson(gpa, state.io, open.id_dir, secret_copy, open.now_ms, tid, cid) catch |err|
                    return commentProblem(req, err);
                break :blk .{ .status = .ok, .body = out };
            },
            else => unreachable,
        }
    };
    return req.respond(resp.body, .{ .status = resp.status, .keep_alive = false, .extra_headers = &json_headers });
}

test "sweepStaging removes leftover crash directories" {
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    try tmp.dir.createDirPath(io, "leftover-1/files");
    try tmp.dir.writeFile(io, .{ .sub_path = "leftover-1/files/a.txt", .data = "stale" });
    sweepStaging(io, tmp.dir);
    var it = tmp.dir.iterate();
    try std.testing.expect((try it.next(io)) == null);
}
