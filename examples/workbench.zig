const std = @import("std");
const builtin = @import("builtin");
const zgpui = @import("zgpui");

const types = zgpui.types;
const scene_mod = zgpui.scene;
const gpu_mod = zgpui.gpu;
const focus_mod = zgpui.focus;
const layout_mod = zgpui.layout;
const app_mod = zgpui.app;
const frame_mod = zgpui.frame;
const element_mod = zgpui.element;
const window_mod = zgpui.window;
const atlas_mod = zgpui.atlas;
const text_mod = zgpui.text;
const editor_mod = zgpui.editor;
const soft_gpu_mod = zgpui.soft_gpu;
const wayland_mod = zgpui.wayland;
const d3d11_mod = zgpui.d3d11_win32;
const test_platform = zgpui.test_platform;

const Bounds = types.Bounds;
const BoxShadow = types.BoxShadow;
const ChromeHit = types.ChromeHit;
const Corners = types.Corners;
const Edges = types.Edges;
const FocusId = types.FocusId;
const FontId = types.FontId;
const InputEvent = types.InputEvent;
const Key = types.Key;
const KeyModifiers = types.KeyModifiers;
const Keystroke = types.Keystroke;
const Point = types.Point;
const Rgba = types.Rgba;
const Size = types.Size;
const AtlasTile = types.AtlasTile;
const WindowHandle = types.WindowHandle;
const ContentMask = scene_mod.ContentMask;
const PathVertex = scene_mod.PathVertex;
const ActionId = focus_mod.ActionId;
const App = app_mod.App;
const FrameContext = frame_mod.FrameContext;
const ClickEvent = frame_mod.ClickEvent;
const Element = element_mod.Element;
const Window = window_mod.Window;
const TextRun = text_mod.TextRun;
const TextSystem = text_mod.TextSystem;
const TextEditor = editor_mod.TextEditor;
const BuiltinIcon = atlas_mod.BuiltinIcon;
const SoftGpu = soft_gpu_mod.SoftGpu;
const CountingAllocator = test_platform.CountingAllocator;

const EVENT_ROW_COUNT: usize = 100_000;
const EVENT_ROW_HEIGHT: f32 = 24.0;
const EVENT_SCROLL_ID: u64 = 0x5255_5454_0001;

// Stable element IDs for interactive click/hover dispatch.
const ID_THEME_TOGGLE: u64 = 1001;
const ID_PALETTE_BTN: u64 = 1002;
const ID_WIN_MIN: u64 = 1003;
const ID_WIN_MAX: u64 = 1004;
const ID_WIN_CLOSE: u64 = 1005;
const ID_TAB_BASE: u64 = 2000;
const ID_TREE_BASE: u64 = 3000;
const ID_PALETTE_ITEM_BASE: u64 = 4000;

// Contextual keymap actions.
const ACT_TOGGLE_PALETTE = ActionId.fromName("workbench:toggle_palette");
const ACT_CLOSE_PALETTE = ActionId.fromName("workbench:close_palette");
const ACT_EXEC_PALETTE = ActionId.fromName("workbench:exec_palette");
const ACT_PALETTE_NEXT = ActionId.fromName("workbench:palette_next");
const ACT_PALETTE_PREV = ActionId.fromName("workbench:palette_prev");
const ACT_TOGGLE_THEME = ActionId.fromName("workbench:toggle_theme");
const ACT_JUMP_50K = ActionId.fromName("workbench:jump_50k");
const ACT_UNDO = ActionId.fromName("editor:undo");
const ACT_REDO = ActionId.fromName("editor:redo");

pub const ThemeKind = enum { dark, light };

pub const Theme = struct {
    kind: ThemeKind,
    bg_app: Rgba,
    bg_surface: Rgba,
    bg_elevated: Rgba,
    bg_hover: Rgba,
    bg_active_line: Rgba,
    bg_selection: Rgba,
    bg_row_alt: Rgba,
    border: Rgba,
    border_strong: Rgba,
    text_primary: Rgba,
    text_secondary: Rgba,
    text_muted: Rgba,
    accent: Rgba,
    accent_soft: Rgba,
    emerald: Rgba,
    emerald_soft: Rgba,
    coral: Rgba,
    coral_soft: Rgba,
    amber: Rgba,
    amber_soft: Rgba,
    purple: Rgba,
    cyan: Rgba,
    backdrop: Rgba,
    shadow: Rgba,

    pub fn forKind(kind: ThemeKind) Theme {
        return switch (kind) {
            .dark => .{
                .kind = .dark,
                .bg_app = Rgba.fromHex(0x14171D),
                .bg_surface = Rgba.fromHex(0x1B2028),
                .bg_elevated = Rgba.fromHex(0x232A35),
                .bg_hover = Rgba.fromHex(0x2B3341),
                .bg_active_line = Rgba.fromHex(0x1F2632),
                .bg_selection = Rgba.fromHexAlpha(0x2B5B8A, 0.58),
                .bg_row_alt = Rgba.fromHex(0x181D25),
                .border = Rgba.fromHex(0x2C3442),
                .border_strong = Rgba.fromHex(0x3D495C),
                .text_primary = Rgba.fromHex(0xE6ECF5),
                .text_secondary = Rgba.fromHex(0xA4B1C4),
                .text_muted = Rgba.fromHex(0x6D7B8F),
                .accent = Rgba.fromHex(0x61AFEF),
                .accent_soft = Rgba.fromHexAlpha(0x61AFEF, 0.16),
                .emerald = Rgba.fromHex(0x98C379),
                .emerald_soft = Rgba.fromHexAlpha(0x98C379, 0.16),
                .coral = Rgba.fromHex(0xE06C75),
                .coral_soft = Rgba.fromHexAlpha(0xE06C75, 0.17),
                .amber = Rgba.fromHex(0xE5C07B),
                .amber_soft = Rgba.fromHexAlpha(0xE5C07B, 0.17),
                .purple = Rgba.fromHex(0xC678DD),
                .cyan = Rgba.fromHex(0x56B6C2),
                .backdrop = Rgba.fromHexAlpha(0x090C11, 0.56),
                .shadow = Rgba.fromHexAlpha(0x000000, 0.55),
            },
            .light => .{
                .kind = .light,
                .bg_app = Rgba.fromHex(0xF8F9FB),
                .bg_surface = Rgba.fromHex(0xFFFFFF),
                .bg_elevated = Rgba.fromHex(0xEFF2F6),
                .bg_hover = Rgba.fromHex(0xE4EAF2),
                .bg_active_line = Rgba.fromHex(0xEBF3FC),
                .bg_selection = Rgba.fromHexAlpha(0x9CC8F8, 0.55),
                .bg_row_alt = Rgba.fromHex(0xF5F7FA),
                .border = Rgba.fromHex(0xDCE2EB),
                .border_strong = Rgba.fromHex(0xC0CBDC),
                .text_primary = Rgba.fromHex(0x1F242C),
                .text_secondary = Rgba.fromHex(0x4C586A),
                .text_muted = Rgba.fromHex(0x768396),
                .accent = Rgba.fromHex(0x1A73E8),
                .accent_soft = Rgba.fromHexAlpha(0x1A73E8, 0.12),
                .emerald = Rgba.fromHex(0x237A3A),
                .emerald_soft = Rgba.fromHexAlpha(0x237A3A, 0.12),
                .coral = Rgba.fromHex(0xCF222E),
                .coral_soft = Rgba.fromHexAlpha(0xCF222E, 0.12),
                .amber = Rgba.fromHex(0x9A5B00),
                .amber_soft = Rgba.fromHexAlpha(0x9A5B00, 0.13),
                .purple = Rgba.fromHex(0x8250DF),
                .cyan = Rgba.fromHex(0x0A717E),
                .backdrop = Rgba.fromHexAlpha(0x111827, 0.28),
                .shadow = Rgba.fromHexAlpha(0x0F172A, 0.28),
            },
        };
    }
};

const TabDocument = struct {
    title: []const u8,
    path: []const u8,
    source: []const u8,
    err_token: []const u8,
    err_msg: []const u8,
    warn_token: []const u8,
    warn_msg: []const u8,
    sel_token: []const u8,
};

const TAB_DOCS = [_]TabDocument{
    .{
        .title = "layout.zig",
        .path = "src/layout.zig",
        .source =
        \\const std = @import("std");
        \\const types = @import("types.zig");
        \\
        \\/// Arena-backed CSS Flexbox solver (0 persistent DOM heap objects).
        \\pub fn resolveFlexLine(tree: *LayoutTree, parent: NodeId, avail_main: f32) void {
        \\    const container = tree.node(parent);
        \\    var used_main: f32 = container.style.padding.horizontalTotal();
        \\    var total_grow: f32 = 0.0;
        \\    var total_shrink: f32 = 0.0;
        \\    const unused_margin = container.style.margin.top;
        \\
        \\    for (container.children) |child_id| {
        \\        const child = tree.node(child_id);
        \\        used_main += sanitizeNonNeg(child.hypothetical_main);
        \\        total_grow += sanitizeNonNeg(child.style.flex_grow);
        \\        total_shrink += sanitizeNonNeg(child.style.flex_shrink);
        \\    }
        \\    const free_space = avail_main - used_main;
        \\    const shrink_ratio = free_space / total_shrink;
        \\    return distributeMainSpace(tree, parent, shrink_ratio, total_grow);
        \\}
        ,
        .err_token = "free_space / total_shrink",
        .err_msg = "error: possible division by zero when total_shrink == 0.0",
        .warn_token = "unused_margin",
        .warn_msg = "warning: local constant 'unused_margin' is unused",
        .sel_token = "resolveFlexLine",
    },
    .{
        .title = "soft_gpu.zig",
        .path = "src/soft_gpu.zig",
        .source =
        \\const std = @import("std");
        \\const scene = @import("scene.zig");
        \\
        \\/// Exact rounded-box signed distance function matching HLSL Quad shader.
        \\pub fn sdRoundedBox(p_x: f32, p_y: f32, half_w: f32, half_h: f32, radius: f32) f32 {
        \\    const r = std.math.clamp(radius, 0.0, @min(half_w, half_h));
        \\    const qx = @abs(p_x) - half_w + r;
        \\    const qy = @abs(p_y) - half_h + r;
        \\    const outside = @sqrt(@max(qx, 0.0) * @max(qx, 0.0) + @max(qy, 0.0) * @max(qy, 0.0));
        \\    const inside = @min(@max(qx, qy), 0.0);
        \\    const stale_sigma = r * 0.5;
        \\    return outside + inside - r;
        \\}
        \\
        \\/// Single-pass Evan Wallace / GPUI analytic Gaussian erf shadow.
        \\pub fn analyticShadowAlpha(dist: f32, blur_radius: f32) f32 {
        \\    const inv_sigma = 1.0 / blur_radius;
        \\    return 0.5 * (1.0 - erfApprox(dist * inv_sigma));
        \\}
        ,
        .err_token = "1.0 / blur_radius",
        .err_msg = "error: guard blur_radius >= 0.5 to prevent division by zero",
        .warn_token = "stale_sigma",
        .warn_msg = "warning: local constant 'stale_sigma' is unused",
        .sel_token = "sdRoundedBox",
    },
    .{
        .title = "ttf.zig",
        .path = "src/ttf.zig",
        .source =
        \\const std = @import("std");
        \\const types = @import("types.zig");
        \\
        \\/// Analytic signed-area scanline coverage rasterizer for TrueType contours.
        \\pub fn rasterizeEdgeAnalytic(
        \\    accum: []f32,
        \\    width: usize,
        \\    x0: f32,
        \\    y0: f32,
        \\    x1: f32,
        \\    y1: f32,
        \\) void {
        \\    const dir: f32 = if (y1 > y0) 1.0 else -1.0;
        \\    const dy = @abs(y1 - y0);
        \\    const unused_hint = width;
        \\    const inv_dy = 1.0 / dy;
        \\    const slope = (x1 - x0) * inv_dy;
        \\    return accumulateScanlines(accum, width, x0, y0, y1, dir, slope);
        \\}
        ,
        .err_token = "1.0 / dy",
        .err_msg = "error: guard dy > 1e-6 before reciprocal",
        .warn_token = "unused_hint",
        .warn_msg = "warning: local constant 'unused_hint' is unused",
        .sel_token = "rasterizeEdgeAnalytic",
    },
};

const TreeEntry = struct {
    name: []const u8,
    indent: f32,
    is_folder: bool,
    is_open: bool,
    tab_index: ?usize,
};

const EXPLORER_TREE = [_]TreeEntry{
    .{ .name = "src", .indent = 0, .is_folder = true, .is_open = true, .tab_index = null },
    .{ .name = "layout.zig", .indent = 14, .is_folder = false, .is_open = false, .tab_index = 0 },
    .{ .name = "soft_gpu.zig", .indent = 14, .is_folder = false, .is_open = false, .tab_index = 1 },
    .{ .name = "ttf.zig", .indent = 14, .is_folder = false, .is_open = false, .tab_index = 2 },
    .{ .name = "wayland.zig", .indent = 14, .is_folder = false, .is_open = false, .tab_index = null },
    .{ .name = "d3d11_win32.zig", .indent = 14, .is_folder = false, .is_open = false, .tab_index = null },
    .{ .name = "window.zig", .indent = 14, .is_folder = false, .is_open = false, .tab_index = null },
    .{ .name = "examples", .indent = 0, .is_folder = true, .is_open = true, .tab_index = null },
    .{ .name = "workbench.zig", .indent = 14, .is_folder = false, .is_open = false, .tab_index = null },
    .{ .name = "bench.zig", .indent = 14, .is_folder = false, .is_open = false, .tab_index = null },
};

const PaletteCmdKind = enum {
    toggle_theme,
    open_layout,
    open_soft_gpu,
    open_ttf,
    jump_50k,
    scroll_top,
    close_palette,
};

const PaletteCommand = struct {
    kind: PaletteCmdKind,
    title: []const u8,
    category: []const u8,
    shortcut: []const u8,
    icon: BuiltinIcon,
};

const PALETTE_COMMANDS = [_]PaletteCommand{
    .{ .kind = .toggle_theme, .title = "Toggle Dark / Light Theme", .category = "Appearance", .shortcut = "Ctrl+T", .icon = .sun },
    .{ .kind = .open_layout, .title = "Open src/layout.zig", .category = "File", .shortcut = "Alt+1", .icon = .file },
    .{ .kind = .open_soft_gpu, .title = "Open src/soft_gpu.zig", .category = "File", .shortcut = "Alt+2", .icon = .file },
    .{ .kind = .open_ttf, .title = "Open src/ttf.zig", .category = "File", .shortcut = "Alt+3", .icon = .file },
    .{ .kind = .jump_50k, .title = "Event Stream: Jump to Row #50,000", .category = "Navigation", .shortcut = "Ctrl+G", .icon = .terminal },
    .{ .kind = .scroll_top, .title = "Event Stream: Scroll to Row #1", .category = "Navigation", .shortcut = "Home", .icon = .terminal },
    .{ .kind = .close_palette, .title = "Dismiss Command Palette", .category = "Overlay", .shortcut = "Esc", .icon = .close },
};

const WorkspaceEntity = struct {
    active_tab: usize = 0,
    theme_kind: ThemeKind = .dark,
    palette_open: bool = false,
    palette_selected: usize = 0,
};

const TelemetryEntity = struct {
    last_primitives: usize = 0,
    last_batches: usize = 0,
    last_frame_ms: f64 = 0.0,
};

const Icons = struct {
    brand: AtlasTile = .{},
    file: AtlasTile = .{},
    folder: AtlasTile = .{},
    folder_open: AtlasTile = .{},
    search: AtlasTile = .{},
    bug: AtlasTile = .{},
    terminal: AtlasTile = .{},
    check: AtlasTile = .{},
    close: AtlasTile = .{},
    chevron_down: AtlasTile = .{},
    chevron_right: AtlasTile = .{},
    sun: AtlasTile = .{},
    moon: AtlasTile = .{},
};

pub const WorkbenchApp = struct {
    allocator: std.mem.Allocator,
    editor: TextEditor,
    palette_input: TextEditor,
    icons: Icons = .{},

    // Retained generational entity handles stored inside Window.entities.
    workspace_entity: zgpui.EntityId(WorkspaceEntity) = zgpui.EntityId(WorkspaceEntity).invalid,
    telemetry_entity: zgpui.EntityId(TelemetryEntity) = zgpui.EntityId(TelemetryEntity).invalid,

    // Focus hierarchy handles.
    workspace_focus: FocusId = .none,
    editor_focus: FocusId = .none,
    table_focus: FocusId = .none,
    palette_focus: FocusId = .none,

    // Cached state mirrored from entity for quick zero-alloc render reads.
    theme_kind: ThemeKind = .dark,
    active_tab: usize = 0,
    palette_open: bool = false,
    palette_selected: usize = 0,
    last_primitives: usize = 0,
    last_batches: usize = 0,
    last_frame_us: u64 = 0,
    cached_glyph_count: usize = 0,
    cached_atlas_used_y: u32 = 0,
    cached_line_entries: usize = 0,

    // Cached editor layout geometry for mouse click-to-caret placement.
    editor_content_origin: Point = Point.zero,
    editor_line_height: f32 = 20.0,
    editor_gutter_w: f32 = 50.0,

    pub fn snapshotTelemetry(self: *WorkbenchApp, win: *const Window, frame_us: u64) void {
        const st = win.sceneConst().stats();
        const ast = win.textSystemConst().atlas.stats();
        const cs = win.textSystemConst().cacheStats();
        self.last_primitives = st.totalPrimitives();
        self.last_batches = st.batches;
        if (frame_us > 0) self.last_frame_us = frame_us;
        self.cached_glyph_count = ast.mono_glyph_count;
        self.cached_atlas_used_y = ast.mono_used_y;
        self.cached_line_entries = cs.entries;
    }

    pub fn init(allocator: std.mem.Allocator, initial_theme: ThemeKind, open_palette: bool) !WorkbenchApp {
        var app = WorkbenchApp{
            .allocator = allocator,
            .editor = TextEditor.init(allocator),
            .palette_input = TextEditor.init(allocator),
            .theme_kind = initial_theme,
            .palette_open = open_palette,
        };
        errdefer app.deinit();
        try app.loadTabDocument(0);
        return app;
    }

    pub fn deinit(self: *WorkbenchApp) void {
        self.editor.deinit();
        self.palette_input.deinit();
    }

    /// Attach entities, focus tree, contextual keymaps, and pre-bake polychrome atlas icons once.
    pub fn attachToWindow(self: *WorkbenchApp, win: *Window) !void {
        self.workspace_entity = try win.entities().create(WorkspaceEntity, .{
            .active_tab = self.active_tab,
            .theme_kind = self.theme_kind,
            .palette_open = self.palette_open,
            .palette_selected = self.palette_selected,
        });
        self.telemetry_entity = try win.entities().create(TelemetryEntity, .{});

        // Build FocusTree ancestry.
        self.workspace_focus = try win.focus.createHandleWithOptions(.{
            .context = "Workspace",
            .tab_stop = false,
        });
        self.editor_focus = try win.focus.createHandleWithOptions(.{
            .parent = self.workspace_focus,
            .context = "Editor",
            .tab_stop = true,
            .tab_index = 1,
        });
        self.table_focus = try win.focus.createHandleWithOptions(.{
            .parent = self.workspace_focus,
            .context = "EventTable",
            .tab_stop = true,
            .tab_index = 2,
        });
        self.palette_focus = try win.focus.createHandleWithOptions(.{
            .parent = self.workspace_focus,
            .context = "CommandPalette",
            .tab_stop = false,
        });

        _ = win.focus.focus(if (self.palette_open) self.palette_focus else self.editor_focus);

        // Bind contextual shortcuts.
        try win.keymap.bind("Workspace", .{ .key = .char, .codepoint = 'k', .modifiers = .{ .ctrl = true } }, ACT_TOGGLE_PALETTE);
        try win.keymap.bind("Workspace", .{ .key = .char, .codepoint = 't', .modifiers = .{ .ctrl = true } }, ACT_TOGGLE_THEME);
        try win.keymap.bind("Workspace", .{ .key = .char, .codepoint = 'g', .modifiers = .{ .ctrl = true } }, ACT_JUMP_50K);
        try win.keymap.bind("CommandPalette", .{ .key = .escape }, ACT_CLOSE_PALETTE);
        try win.keymap.bind("CommandPalette", .{ .key = .enter }, ACT_EXEC_PALETTE);
        try win.keymap.bind("CommandPalette", .{ .key = .down }, ACT_PALETTE_NEXT);
        try win.keymap.bind("CommandPalette", .{ .key = .up }, ACT_PALETTE_PREV);
        try win.keymap.bind("Editor", .{ .key = .char, .codepoint = 'z', .modifiers = .{ .ctrl = true } }, ACT_UNDO);
        try win.keymap.bind("Editor", .{ .key = .char, .codepoint = 'y', .modifiers = .{ .ctrl = true } }, ACT_REDO);

        win.setActionHandler(self, onAction);
        win.setKeyHandler(self, onKeyDown);
        win.setTextInputHandler(self, onTextInput);

        // Pre-bake all polychrome icons into the RGBA8 atlas ONCE (0 steady-state allocs).
        const atl = &win.textSystem().atlas;
        self.icons = .{
            .brand = try atl.insertPolychromeIcon(.brand, 20),
            .file = try atl.insertPolychromeIcon(.file, 14),
            .folder = try atl.insertPolychromeIcon(.folder, 14),
            .folder_open = try atl.insertPolychromeIcon(.folder_open, 14),
            .search = try atl.insertPolychromeIcon(.search, 16),
            .bug = try atl.insertPolychromeIcon(.bug, 14),
            .terminal = try atl.insertPolychromeIcon(.terminal, 14),
            .check = try atl.insertPolychromeIcon(.check, 14),
            .close = try atl.insertPolychromeIcon(.close, 12),
            .chevron_down = try atl.insertPolychromeIcon(.chevron_down, 12),
            .chevron_right = try atl.insertPolychromeIcon(.chevron_right, 12),
            .sun = try atl.insertPolychromeIcon(.sun, 14),
            .moon = try atl.insertPolychromeIcon(.moon, 14),
        };
    }

    pub fn loadTabDocument(self: *WorkbenchApp, idx: usize) !void {
        const clamped = idx % TAB_DOCS.len;
        self.active_tab = clamped;
        const doc = TAB_DOCS[clamped];
        try self.editor.setText(doc.source);
        self.editor.clearDiagnostics();

        const theme = Theme.forKind(self.theme_kind);
        if (std.mem.indexOf(u8, doc.source, doc.err_token)) |pos| {
            try self.editor.addDiagnostic(.{
                .start_byte = pos,
                .end_byte = pos + doc.err_token.len,
                .color = theme.coral,
                .wavy = true,
                .message = doc.err_msg,
            });
        }
        if (std.mem.indexOf(u8, doc.source, doc.warn_token)) |pos| {
            try self.editor.addDiagnostic(.{
                .start_byte = pos,
                .end_byte = pos + doc.warn_token.len,
                .color = theme.amber,
                .wavy = true,
                .message = doc.warn_msg,
            });
        }
        // Highlight a realistic symbol selection & place caret cleanly at its end.
        if (std.mem.indexOf(u8, doc.source, doc.sel_token)) |pos| {
            self.editor.setCursor(pos, false);
            self.editor.setCursor(pos + doc.sel_token.len, true);
        }
    }

    pub fn toggleTheme(self: *WorkbenchApp, frame: *FrameContext) void {
        self.theme_kind = if (self.theme_kind == .dark) .light else .dark;
        // Refresh diagnostic colors for the active theme.
        const theme = Theme.forKind(self.theme_kind);
        for (self.editor.diagnostics.items, 0..) |*diag, i| {
            diag.color = if (i == 0) theme.coral else theme.amber;
        }
        if (frame.entities.getMut(self.workspace_entity)) |ws| {
            ws.theme_kind = self.theme_kind;
            frame.entities.notifyEntity(self.workspace_entity);
        }
        frame.markDirty();
    }

    pub fn setPaletteOpen(self: *WorkbenchApp, open: bool, frame: *FrameContext) void {
        self.palette_open = open;
        self.palette_selected = 0;
        if (open) {
            self.palette_input.setText("") catch {};
            _ = frame.focus.focus(self.palette_focus);
        } else {
            _ = frame.focus.focus(self.editor_focus);
        }
        if (frame.entities.getMut(self.workspace_entity)) |ws| {
            ws.palette_open = open;
            frame.entities.notifyEntity(self.workspace_entity);
        }
        frame.markDirty();
    }

    fn matchesPaletteFilter(self: *const WorkbenchApp, cmd: PaletteCommand) bool {
        const q = self.palette_input.text();
        if (q.len == 0) return true;
        return containsIgnoreCase(cmd.title, q) or containsIgnoreCase(cmd.category, q);
    }

    fn countFilteredCommands(self: *const WorkbenchApp) usize {
        var n: usize = 0;
        for (PALETTE_COMMANDS) |cmd| {
            if (self.matchesPaletteFilter(cmd)) n += 1;
        }
        return n;
    }

    fn nthFilteredCommand(self: *const WorkbenchApp, target: usize) ?PaletteCommand {
        var idx: usize = 0;
        for (PALETTE_COMMANDS) |cmd| {
            if (!self.matchesPaletteFilter(cmd)) continue;
            if (idx == target) return cmd;
            idx += 1;
        }
        return null;
    }

    fn executePaletteCommand(self: *WorkbenchApp, kind: PaletteCmdKind, frame: *FrameContext) void {
        switch (kind) {
            .toggle_theme => self.toggleTheme(frame),
            .open_layout => {
                self.loadTabDocument(0) catch {};
            },
            .open_soft_gpu => {
                self.loadTabDocument(1) catch {};
            },
            .open_ttf => {
                self.loadTabDocument(2) catch {};
            },
            .jump_50k => {
                frame.setScrollOffset(EVENT_SCROLL_ID, .{ .x = 0, .y = 49_999.0 * EVENT_ROW_HEIGHT }) catch {};
            },
            .scroll_top => {
                frame.setScrollOffset(EVENT_SCROLL_ID, Point.zero) catch {};
            },
            .close_palette => {},
        }
        self.setPaletteOpen(false, frame);
    }

    // ---- Window Event Callbacks ----

    fn onAction(ctx: ?*anyopaque, action: ActionId, win: *Window) bool {
        const self: *WorkbenchApp = @ptrCast(@alignCast(ctx orelse return false));
        if (action == ACT_TOGGLE_PALETTE) {
            self.setPaletteOpen(!self.palette_open, win.frameContext());
            return true;
        }
        if (action == ACT_CLOSE_PALETTE) {
            if (self.palette_open) {
                self.setPaletteOpen(false, win.frameContext());
                return true;
            }
            return false;
        }
        if (action == ACT_TOGGLE_THEME) {
            self.toggleTheme(win.frameContext());
            return true;
        }
        if (action == ACT_JUMP_50K) {
            win.setScrollOffset(EVENT_SCROLL_ID, .{ .x = 0, .y = 49_999.0 * EVENT_ROW_HEIGHT }) catch {};
            return true;
        }
        if (action == ACT_PALETTE_NEXT and self.palette_open) {
            const count = self.countFilteredCommands();
            if (count > 0) self.palette_selected = (self.palette_selected + 1) % count;
            return true;
        }
        if (action == ACT_PALETTE_PREV and self.palette_open) {
            const count = self.countFilteredCommands();
            if (count > 0) self.palette_selected = if (self.palette_selected == 0) count - 1 else self.palette_selected - 1;
            return true;
        }
        if (action == ACT_EXEC_PALETTE and self.palette_open) {
            if (self.nthFilteredCommand(self.palette_selected)) |cmd| {
                self.executePaletteCommand(cmd.kind, win.frameContext());
            }
            return true;
        }
        if (action == ACT_UNDO) {
            _ = self.editor.undo() catch false;
            return true;
        }
        if (action == ACT_REDO) {
            _ = self.editor.redo() catch false;
            return true;
        }
        return false;
    }

    fn onKeyDown(ctx: ?*anyopaque, ks: Keystroke, win: *Window) bool {
        const self: *WorkbenchApp = @ptrCast(@alignCast(ctx orelse return false));
        // Printable characters and Space are delivered accurately (shifted, localized, IME)
        // via `InputEvent.text_input` on both Win32 (`WM_CHAR`) and Wayland (`wl_keyboard`).
        const is_plain_text = (ks.key == .char or ks.key == .space) and
            !ks.modifiers.ctrl and !ks.modifiers.alt and !ks.modifiers.meta;
        if (is_plain_text) return false;
        if (self.palette_open) {
            const handled = self.palette_input.handleKeystroke(ks);
            if (handled) {
                self.palette_selected = 0;
                win.markDirty();
            }
            return handled;
        }
        if (win.focus.isFocused(self.editor_focus)) {
            const handled = self.editor.handleKeystroke(ks);
            if (handled) win.markDirty();
            return handled;
        }
        return false;
    }

    fn onTextInput(ctx: ?*anyopaque, txt: []const u8, win: *Window) bool {
        const self: *WorkbenchApp = @ptrCast(@alignCast(ctx orelse return false));
        if (self.palette_open) {
            self.palette_input.insertText(txt) catch return false;
            self.palette_selected = 0;
            win.markDirty();
            return true;
        }
        if (win.focus.isFocused(self.editor_focus)) {
            self.editor.insertText(txt) catch return false;
            win.markDirty();
            return true;
        }
        return false;
    }

    fn onThemeClick(ctx: ?*anyopaque, _: ClickEvent, frame: *FrameContext) void {
        const self: *WorkbenchApp = @ptrCast(@alignCast(ctx orelse return));
        self.toggleTheme(frame);
    }

    fn onPaletteBtnClick(ctx: ?*anyopaque, _: ClickEvent, frame: *FrameContext) void {
        const self: *WorkbenchApp = @ptrCast(@alignCast(ctx orelse return));
        self.setPaletteOpen(!self.palette_open, frame);
    }

    fn onBackdropClick(ctx: ?*anyopaque, _: ClickEvent, frame: *FrameContext) void {
        const self: *WorkbenchApp = @ptrCast(@alignCast(ctx orelse return));
        self.setPaletteOpen(false, frame);
    }

    fn onWinControlClick(_: ?*anyopaque, ev: ClickEvent, frame: *FrameContext) void {
        if (ev.element_id == ID_WIN_MIN) {
            frame.window_handle.minimize();
        } else if (ev.element_id == ID_WIN_MAX) {
            frame.window_handle.toggleMaximize();
        } else if (ev.element_id == ID_WIN_CLOSE) {
            frame.window_handle.close();
        }
    }

    fn onTabOrTreeClick(ctx: ?*anyopaque, ev: ClickEvent, frame: *FrameContext) void {
        const self: *WorkbenchApp = @ptrCast(@alignCast(ctx orelse return));
        if (ev.element_id >= ID_TAB_BASE and ev.element_id < ID_TAB_BASE + TAB_DOCS.len) {
            const tab_idx: usize = @intCast(ev.element_id - ID_TAB_BASE);
            self.loadTabDocument(tab_idx) catch {};
            _ = frame.focus.focus(self.editor_focus);
            frame.markDirty();
        } else if (ev.element_id >= ID_TREE_BASE and ev.element_id < ID_TREE_BASE + EXPLORER_TREE.len) {
            const entry_idx: usize = @intCast(ev.element_id - ID_TREE_BASE);
            if (EXPLORER_TREE[entry_idx].tab_index) |tab_idx| {
                self.loadTabDocument(tab_idx) catch {};
                _ = frame.focus.focus(self.editor_focus);
                frame.markDirty();
            }
        }
    }

    fn onPaletteItemClick(ctx: ?*anyopaque, ev: ClickEvent, frame: *FrameContext) void {
        const self: *WorkbenchApp = @ptrCast(@alignCast(ctx orelse return));
        if (ev.element_id >= ID_PALETTE_ITEM_BASE and ev.element_id < ID_PALETTE_ITEM_BASE + PALETTE_COMMANDS.len) {
            const idx: usize = @intCast(ev.element_id - ID_PALETTE_ITEM_BASE);
            self.executePaletteCommand(PALETTE_COMMANDS[idx].kind, frame);
        }
    }

    fn onEditorClick(ctx: ?*anyopaque, ev: ClickEvent, frame: *FrameContext) void {
        const self: *WorkbenchApp = @ptrCast(@alignCast(ctx orelse return));
        _ = frame.focus.focus(self.editor_focus);

        const rel_y = @max(0.0, ev.position.y - self.editor_content_origin.y);
        const rel_x = @max(0.0, ev.position.x - (self.editor_content_origin.x + self.editor_gutter_w + 10.0));
        const target_line: usize = @intFromFloat(@floor(rel_y / @max(1.0, self.editor_line_height)));

        const src = self.editor.text();
        var line_idx: usize = 0;
        var pos: usize = 0;
        while (pos <= src.len) {
            var line_end = pos;
            while (line_end < src.len and src[line_end] != '\n') : (line_end += 1) {}
            if (line_idx == target_line or line_end == src.len) {
                const line_slice = src[pos..line_end];
                if (frame.text_system.shapeLineScaled(line_slice, .mono, 13.0, frame.scale_factor)) |shaped| {
                    const col_byte = shaped.byteIndexForX(rel_x);
                    self.editor.setCursor(pos + col_byte, ev.modifiers.shift);
                } else |_| {
                    self.editor.setCursor(pos, ev.modifiers.shift);
                }
                break;
            }
            line_idx += 1;
            pos = line_end + 1;
        }
        frame.markDirty();
    }

    // ---- View Construction (100% Frame-Arena Allocated!) ----

    pub fn buildRoot(self: *WorkbenchApp, win: *Window) !*Element {
        const theme = Theme.forKind(self.theme_kind);
        win.scene().clear_color = theme.bg_app;

        var root = (try win.div())
            .flexCol()
            .sizeFull()
            .bg(theme.bg_app)
            .overflowHidden();

        // 1. Top Title & Tab Bar
        _ = root.child(try self.buildTopBar(win, theme));

        // 2. Main Split Workspace (Left Sidebar + Right Editor/VirtualTable Column)
        var body = (try win.div())
            .flexRow()
            .grow()
            .overflowHidden();
        _ = body.child(try self.buildSidebar(win, theme));
        _ = body.child(try self.buildMainColumn(win, theme));
        _ = root.child(body);

        // 3. Bottom Status Bar
        _ = root.child(try self.buildStatusBar(win, theme));

        // 4. Optional Floating Command Palette Modal (AnchoredOverlay + Gaussian Shadow)
        if (self.palette_open) {
            _ = root.child(try self.buildCommandPalette(win, theme));
        }

        return root.intoElement();
    }

    fn buildTopBar(self: *WorkbenchApp, win: *Window, theme: Theme) !*Element {
        var bar = (try win.div())
            .flexRow()
            .h(42)
            .shrink0()
            .itemsCenter()
            .justifyBetween()
            .px(12)
            .bg(theme.bg_surface)
            .borderBottom(1, theme.border)
            .windowDragRegion();

        // Left group: Brand badge + Open File Tabs
        var left = (try win.div())
            .flexRow()
            .itemsCenter()
            .gap(10)
            .hFull();

        var brand = (try win.div())
            .flexRow()
            .itemsCenter()
            .gap(8)
            .pr(12)
            .borderRight(1, theme.border);
        _ = brand.child((try win.icon(self.icons.brand, 20, 20)).rounded(4));
        _ = brand.child((try win.text("zgpui Workbench", .sans_bold, 13.5, theme.text_primary)).shrink0());
        _ = left.child(brand);

        // File tabs
        var tabs = (try win.div())
            .flexRow()
            .itemsCenter()
            .gap(4)
            .hFull();

        for (TAB_DOCS, 0..) |doc, i| {
            const active = (i == self.active_tab);
            var tab = (try win.div())
                .id(ID_TAB_BASE + i)
                .flexRow()
                .itemsCenter()
                .gap(7)
                .h(30)
                .px(10)
                .rounded(6)
                .bg(if (active) theme.bg_elevated else Rgba.transparent)
                .hoverBg(theme.bg_hover)
                .onClick(self, onTabOrTreeClick);
            if (active) {
                tab = tab.borderEdges(.{ .top = 2, .right = 1, .bottom = 1, .left = 1 }, theme.accent);
            }
            _ = tab.child(try win.icon(self.icons.file, 13, 13));
            _ = tab.child((try win.text(
                doc.path,
                if (active) .sans_bold else .sans,
                12.5,
                if (active) theme.text_primary else theme.text_secondary,
            )).shrink0());
            _ = tab.child((try win.icon(self.icons.close, 10, 10)).opacity(if (active) 0.85 else 0.45));
            _ = tabs.child(tab);
        }
        _ = left.child(tabs);
        _ = bar.child(left);

        // Right group: Palette shortcut button + Theme toggle + Live status pill
        var right = (try win.div())
            .flexRow()
            .itemsCenter()
            .gap(8);

        var pal_btn = (try win.div())
            .id(ID_PALETTE_BTN)
            .flexRow()
            .itemsCenter()
            .gap(6)
            .h(26)
            .px(9)
            .rounded(6)
            .bg(theme.bg_elevated)
            .hoverBg(theme.bg_hover)
            .border(1, theme.border)
            .onClick(self, onPaletteBtnClick);
        _ = pal_btn.child(try win.icon(self.icons.search, 12, 12));
        _ = pal_btn.child((try win.text("Ctrl+K", .mono, 11.5, theme.text_secondary)).shrink0());
        _ = right.child(pal_btn);

        var theme_btn = (try win.div())
            .id(ID_THEME_TOGGLE)
            .flexRow()
            .itemsCenter()
            .gap(5)
            .h(26)
            .px(9)
            .rounded(6)
            .bg(theme.bg_elevated)
            .hoverBg(theme.bg_hover)
            .border(1, theme.border)
            .onClick(self, onThemeClick);
        _ = theme_btn.child(try win.icon(if (self.theme_kind == .dark) self.icons.moon else self.icons.sun, 13, 13));
        _ = theme_btn.child((try win.text(
            if (self.theme_kind == .dark) "Dark" else "Light",
            .sans,
            12.0,
            theme.text_secondary,
        )).shrink0());
        _ = right.child(theme_btn);

        var pill = (try win.div())
            .flexRow()
            .itemsCenter()
            .gap(6)
            .h(26)
            .px(10)
            .rounded(13)
            .bg(theme.emerald_soft)
            .border(1, theme.emerald.withAlpha(0.4));
        _ = pill.child(try win.icon(self.icons.check, 12, 12));
        const pill_str = if (self.last_primitives > 0)
            try win.frameAllocPrint("{d} prims · {d} bat · 100,000 rows", .{ self.last_primitives, self.last_batches })
        else
            "100,000 rows · VirtualList";
        _ = pill.child((try win.text(pill_str, .mono_bold, 11.5, theme.emerald)).shrink0());
        _ = right.child(pill);

        // Native-styled window controls on Windows when using unified custom titlebar (no extra OS caption bar).
        if (comptime builtin.os.tag == .windows) {
            var win_ctrls = (try win.div())
                .flexRow()
                .itemsCenter()
                .gap(2)
                .pl(8)
                .borderLeft(1, theme.border);

            var min_btn = (try win.div())
                .id(ID_WIN_MIN)
                .flexRow()
                .itemsCenter()
                .justifyCenter()
                .w(30)
                .h(26)
                .rounded(5)
                .hoverBg(theme.bg_hover)
                .onClick(self, onWinControlClick);
            _ = min_btn.child((try win.div()).w(10).h(1.5).bg(theme.text_secondary));
            _ = win_ctrls.child(min_btn);

            var max_btn = (try win.div())
                .id(ID_WIN_MAX)
                .flexRow()
                .itemsCenter()
                .justifyCenter()
                .w(30)
                .h(26)
                .rounded(5)
                .hoverBg(theme.bg_hover)
                .onClick(self, onWinControlClick);
            _ = max_btn.child((try win.div()).w(9).h(9).rounded(1.5).border(1.2, theme.text_secondary));
            _ = win_ctrls.child(max_btn);

            var close_btn = (try win.div())
                .id(ID_WIN_CLOSE)
                .flexRow()
                .itemsCenter()
                .justifyCenter()
                .w(30)
                .h(26)
                .rounded(5)
                .hoverBg(theme.coral.withAlpha(0.85))
                .onClick(self, onWinControlClick);
            _ = close_btn.child(try win.icon(self.icons.close, 10, 10));
            _ = win_ctrls.child(close_btn);

            _ = right.child(win_ctrls);
        }

        _ = bar.child(right);
        return bar.intoElement();
    }

    fn buildSidebar(self: *WorkbenchApp, win: *Window, theme: Theme) !*Element {
        var side = (try win.div())
            .flexCol()
            .w(240)
            .shrink0()
            .justifyBetween()
            .bg(theme.bg_surface)
            .borderRight(1, theme.border)
            .overflowHidden();

        // Top Explorer Tree
        var top = (try win.div())
            .flexCol()
            .p(10)
            .gap(2);

        var hdr = (try win.div())
            .flexRow()
            .itemsCenter()
            .justifyBetween()
            .px(6)
            .pb(6);
        _ = hdr.child(try win.text("EXPLORER", .sans_bold, 11.0, theme.text_muted));
        _ = hdr.child(try win.text("zgpui", .mono, 11.0, theme.accent));
        _ = top.child(hdr);

        for (EXPLORER_TREE, 0..) |entry, i| {
            const is_active = if (entry.tab_index) |ti| ti == self.active_tab else false;
            var row = (try win.div())
                .id(ID_TREE_BASE + i)
                .flexRow()
                .itemsCenter()
                .gap(6)
                .h(26)
                .pl(8 + entry.indent)
                .pr(8)
                .rounded(5)
                .bg(if (is_active) theme.accent_soft else Rgba.transparent)
                .hoverBg(theme.bg_hover)
                .onClick(self, onTabOrTreeClick);
            if (is_active) {
                row = row.borderLeft(2, theme.accent);
            }

            if (entry.is_folder) {
                _ = row.child(try win.icon(if (entry.is_open) self.icons.chevron_down else self.icons.chevron_right, 10, 10));
                _ = row.child(try win.icon(if (entry.is_open) self.icons.folder_open else self.icons.folder, 14, 14));
            } else {
                _ = row.child(try win.icon(self.icons.file, 13, 13));
            }
            _ = row.child((try win.text(
                entry.name,
                if (is_active or entry.is_folder) .sans_bold else .sans,
                12.5,
                if (is_active) theme.text_primary else theme.text_secondary,
            )).shrink0());
            _ = top.child(row);
        }
        _ = side.child(top);

        // Bottom System Metrics Card + Vector PathDraw Sparkline (reads snapshotted telemetry so steady frames do 0 allocs!)
        const ent_count = win.entitiesConst().count();

        var card = (try win.div())
            .flexCol()
            .m(10)
            .p(11)
            .gap(6)
            .rounded(8)
            .bg(theme.bg_elevated)
            .border(1, theme.border)
            .overflowHidden();

        var card_hdr = (try win.div())
            .flexRow()
            .itemsCenter()
            .gap(6)
            .pb(4)
            .borderBottom(1, theme.border);
        _ = card_hdr.child(try win.icon(self.icons.terminal, 13, 13));
        _ = card_hdr.child(try win.text("SYSTEM METRICS", .sans_bold, 11.0, theme.text_primary));
        _ = card.child(card_hdr);

        const glyph_cnt = if (self.cached_glyph_count > 0) self.cached_glyph_count else win.textSystemConst().atlas.stats().mono_glyph_count;
        const used_y = if (self.cached_atlas_used_y > 0) self.cached_atlas_used_y else win.textSystemConst().atlas.stats().mono_used_y;
        const line_cnt = if (self.cached_line_entries > 0) self.cached_line_entries else win.textSystemConst().cacheStats().entries;

        const atlas_str = try win.frameAllocPrint("{d} gl · {d}px", .{ glyph_cnt, used_y });
        const cache_str = try win.frameAllocPrint("{d} lines", .{line_cnt});
        const frame_str = if (self.last_frame_us >= 1000)
            try win.frameAllocPrint("{d}.{d:0>2} ms", .{ self.last_frame_us / 1000, (self.last_frame_us % 1000) / 10 })
        else if (self.last_frame_us > 0)
            try win.frameAllocPrint("{d} us", .{self.last_frame_us})
        else
            "--";
        const ent_str = try win.frameAllocPrint("{d} live", .{ent_count});

        _ = card.child(try buildMetricRow(win, theme, "Atlas R8", atlas_str, theme.accent));
        _ = card.child(try buildMetricRow(win, theme, "Cache", cache_str, theme.emerald));
        _ = card.child(try buildMetricRow(win, theme, "Last Frame", frame_str, theme.amber));
        _ = card.child(try buildMetricRow(win, theme, "Entities", ent_str, theme.purple));

        // Vector PathDraw sparkline (proving Primitive #6 PathDraw live in the workbench!)
        const spark = try win.custom(
            .{
                .width = .{ .percent = 100.0 },
                .height = .{ .px = 34.0 },
                .margin = .{ .top = 4 },
            },
            self,
            paintSparklinePath,
        );
        _ = card.child(spark);

        _ = side.child(card);
        return side.intoElement();
    }

    fn buildMetricRow(win: *Window, theme: Theme, label: []const u8, val: []const u8, accent: Rgba) !*Element {
        var r = (try win.div())
            .flexRow()
            .itemsCenter()
            .justifyBetween()
            .h(18);
        _ = r.child((try win.text(label, .sans, 11.0, theme.text_muted)).shrink0());
        _ = r.child((try win.text(val, .mono, 11.0, accent)).shrink0());
        return r.intoElement();
    }

    fn buildMainColumn(self: *WorkbenchApp, win: *Window, theme: Theme) !*Element {
        var col = (try win.div())
            .flexCol()
            .grow()
            .overflowHidden();

        // Top Pane: Code Editor
        _ = col.child(try self.buildEditorPane(win, theme));

        // Bottom Pane: 100,000-Row Virtual Event Table
        _ = col.child(try self.buildVirtualTablePane(win, theme));

        return col.intoElement();
    }

    fn buildEditorPane(self: *WorkbenchApp, win: *Window, theme: Theme) !*Element {
        const doc = TAB_DOCS[self.active_tab];
        const lc = self.editor.cursorLineCol();
        const diag_count = self.editor.diagnosticsSlice().len;

        var pane = (try win.div())
            .flexCol()
            .grow()
            .bg(theme.bg_app)
            .overflowHidden();

        // Breadcrumb & Diagnostics Header
        var crumb = (try win.div())
            .flexRow()
            .h(28)
            .shrink0()
            .itemsCenter()
            .justifyBetween()
            .px(14)
            .bg(theme.bg_surface)
            .borderBottom(1, theme.border);

        const path_lbl = try win.frameAllocPrint("zgpui  >  {s}", .{doc.path});
        _ = crumb.child(try win.text(path_lbl, .mono, 11.5, theme.text_secondary));

        var diag_group = (try win.div())
            .flexRow()
            .itemsCenter()
            .gap(10);

        var err_badge = (try win.div())
            .flexRow()
            .itemsCenter()
            .gap(4)
            .px(7)
            .h(19)
            .rounded(4)
            .bg(theme.coral_soft);
        _ = err_badge.child(try win.icon(self.icons.bug, 11, 11));
        _ = err_badge.child(try win.text("1 error", .mono_bold, 10.5, theme.coral));
        _ = diag_group.child(err_badge);

        var warn_badge = (try win.div())
            .flexRow()
            .itemsCenter()
            .gap(4)
            .px(7)
            .h(19)
            .rounded(4)
            .bg(theme.amber_soft);
        const warn_cnt: usize = if (diag_count > 1) diag_count - 1 else 0;
        const warn_str = try win.frameAllocPrint("{d} warn", .{warn_cnt});
        _ = warn_badge.child(try win.text(warn_str, .mono_bold, 10.5, theme.amber));
        _ = diag_group.child(warn_badge);

        const pos_str = try win.frameAllocPrint("Ln {d}, Col {d} · UTF-8", .{ lc.line + 1, lc.col + 1 });
        _ = diag_group.child(try win.text(pos_str, .mono, 11.0, theme.text_muted));
        _ = crumb.child(diag_group);
        _ = pane.child(crumb);

        // Editor Interactive Canvas Container
        var editor_wrap = (try win.div())
            .flexCol()
            .grow()
            .bg(theme.bg_app)
            .focusable(self.editor_focus)
            .cursor(.ibeam)
            .overflowHidden()
            .onClick(self, onEditorClick);

        const canvas = try win.custom(
            .{
                .flex_grow = 1.0,
                .width = .{ .percent = 100.0 },
                .height = .{ .percent = 100.0 },
            },
            self,
            paintCodeEditor,
        );
        _ = editor_wrap.child(canvas);
        _ = pane.child(editor_wrap);

        return pane.intoElement();
    }

    fn buildVirtualTablePane(self: *WorkbenchApp, win: *Window, theme: Theme) !*Element {
        const scroll_y = win.scrollOffset(EVENT_SCROLL_ID).y;
        const first_row: usize = @min(EVENT_ROW_COUNT - 1, @as(usize, @intFromFloat(@floor(@max(0.0, scroll_y) / EVENT_ROW_HEIGHT))));
        const end_row: usize = @min(EVENT_ROW_COUNT, first_row + 8);

        var pane = (try win.div())
            .flexCol()
            .h(247)
            .shrink0()
            .bg(theme.bg_surface)
            .borderTop(1, theme.border_strong)
            .overflowHidden();

        // Pane title strip
        var hdr = (try win.div())
            .flexRow()
            .h(30)
            .shrink0()
            .itemsCenter()
            .justifyBetween()
            .px(12)
            .bg(theme.bg_surface)
            .borderBottom(1, theme.border);

        var left = (try win.div())
            .flexRow()
            .itemsCenter()
            .gap(8);
        _ = left.child(try win.icon(self.icons.terminal, 13, 13));
        _ = left.child(try win.text("EVENT STREAM", .sans_bold, 11.5, theme.text_primary));
        var badge = (try win.div())
            .px(7)
            .h(18)
            .itemsCenter()
            .justifyCenter()
            .rounded(9)
            .bg(theme.accent_soft);
        _ = badge.child(try win.text("100,000 rows · O(visible) VirtualList", .mono_bold, 10.5, theme.accent));
        _ = left.child(badge);
        _ = hdr.child(left);

        const range_lbl = try win.frameAllocPrint("Rows #{d}–#{d} of 100,000", .{ first_row + 1, end_row });
        _ = hdr.child(try win.text(range_lbl, .mono, 11.0, theme.text_muted));
        _ = pane.child(hdr);

        // Table column headers
        var cols = (try win.div())
            .flexRow()
            .h(24)
            .shrink0()
            .itemsCenter()
            .px(12)
            .gap(10)
            .bg(theme.bg_elevated)
            .borderBottom(1, theme.border);
        _ = cols.child((try win.text("ROW", .mono_bold, 10.5, theme.text_muted)).w(68).shrink0());
        _ = cols.child((try win.text("TIMESTAMP", .mono_bold, 10.5, theme.text_muted)).w(98).shrink0());
        _ = cols.child((try win.text("LEVEL", .mono_bold, 10.5, theme.text_muted)).w(62).shrink0());
        _ = cols.child((try win.text("SUBSYSTEM", .mono_bold, 10.5, theme.text_muted)).w(118).shrink0());
        _ = cols.child((try win.text("MESSAGE", .mono_bold, 10.5, theme.text_muted)).grow());
        _ = pane.child(cols);

        // 100,000-row VirtualList (lays out & paints ONLY ~9 visible rows + 1 overscan!)
        const vlist = (try win.virtualList(
            EVENT_SCROLL_ID,
            EVENT_ROW_COUNT,
            EVENT_ROW_HEIGHT,
            self,
            renderEventTableRow,
        ))
            .grow()
            .wFull()
            .bg(theme.bg_app)
            .focusable(self.table_focus);
        _ = pane.child(vlist);

        return pane.intoElement();
    }

    fn buildStatusBar(self: *WorkbenchApp, win: *Window, theme: Theme) !*Element {
        var bar = (try win.div())
            .flexRow()
            .h(24)
            .shrink0()
            .itemsCenter()
            .justifyBetween()
            .px(12)
            .bg(theme.bg_surface)
            .borderTop(1, theme.border);

        const theme_name = if (self.theme_kind == .dark) "Slate Dark" else "Porcelain Light";
        const left_txt = try win.frameAllocPrint("zgpui v0.2.0  ·  Theme: {s}  ·  6-Primitive SDF Pipeline", .{theme_name});
        _ = bar.child(try win.text(left_txt, .mono, 11.0, theme.text_muted));
        _ = bar.child(try win.text("Ctrl+K Palette   ·   Ctrl+T Theme   ·   Ctrl+G Row #50k   ·   Scroll Table", .mono, 11.0, theme.text_muted));
        return bar.intoElement();
    }

    fn buildCommandPalette(self: *WorkbenchApp, win: *Window, theme: Theme) !*Element {
        var card = (try win.div())
            .flexCol()
            .w(560)
            .rounded(12)
            .bg(theme.bg_elevated)
            .border(1, theme.border_strong)
            .shadow(.{
                .offset = .{ .x = 0, .y = 18 },
                .blur_radius = 36,
                .spread_radius = 2,
                .color = theme.shadow,
            })
            .overflowHidden();

        // Filter Input Bar
        var input_row = (try win.div())
            .flexRow()
            .h(46)
            .itemsCenter()
            .justifyBetween()
            .px(14)
            .bg(theme.bg_surface)
            .borderBottom(1, theme.border);

        var input_left = (try win.div())
            .flexRow()
            .itemsCenter()
            .gap(10)
            .grow();
        _ = input_left.child(try win.icon(self.icons.search, 16, 16));

        const filter_txt = self.palette_input.text();
        if (filter_txt.len > 0) {
            _ = input_left.child(try win.text(filter_txt, .sans, 14.0, theme.text_primary));
        } else {
            _ = input_left.child(try win.text("Type a command or file name...", .sans, 14.0, theme.text_muted));
        }
        // Crisp caret indicator
        _ = input_left.child((try win.div()).w(2).h(17).bg(theme.accent).rounded(1));
        _ = input_row.child(input_left);

        var esc_chip = (try win.div())
            .px(7)
            .h(21)
            .itemsCenter()
            .justifyCenter()
            .rounded(4)
            .bg(theme.bg_elevated)
            .border(1, theme.border);
        _ = esc_chip.child(try win.text("ESC", .mono_bold, 10.0, theme.text_muted));
        _ = input_row.child(esc_chip);
        _ = card.child(input_row);

        // Command Rows
        var list = (try win.div())
            .flexCol()
            .p(8)
            .gap(3);

        var match_idx: usize = 0;
        for (PALETTE_COMMANDS, 0..) |cmd, cmd_idx| {
            if (!self.matchesPaletteFilter(cmd)) continue;
            const selected = (match_idx == self.palette_selected);
            match_idx += 1;

            var item = (try win.div())
                .id(ID_PALETTE_ITEM_BASE + cmd_idx)
                .flexRow()
                .h(36)
                .itemsCenter()
                .justifyBetween()
                .px(10)
                .rounded(7)
                .bg(if (selected) theme.accent_soft else Rgba.transparent)
                .hoverBg(theme.bg_hover)
                .onClick(self, onPaletteItemClick);
            if (selected) {
                item = item.border(1, theme.accent.withAlpha(0.55));
            }

            var item_left = (try win.div())
                .flexRow()
                .itemsCenter()
                .gap(9);
            const tile = self.tileForIcon(cmd.icon);
            _ = item_left.child(try win.icon(tile, 14, 14));
            _ = item_left.child(try win.text(
                cmd.title,
                if (selected) .sans_bold else .sans,
                13.0,
                if (selected) theme.text_primary else theme.text_secondary,
            ));
            _ = item.child(item_left);

            var item_right = (try win.div())
                .flexRow()
                .itemsCenter()
                .gap(8);
            _ = item_right.child(try win.text(cmd.category, .sans, 11.0, theme.text_muted));

            var key_chip = (try win.div())
                .px(7)
                .h(20)
                .itemsCenter()
                .justifyCenter()
                .rounded(4)
                .bg(theme.bg_surface)
                .border(1, theme.border);
            _ = key_chip.child(try win.text(cmd.shortcut, .mono_bold, 10.5, if (selected) theme.accent else theme.text_secondary));
            _ = item_right.child(key_chip);

            _ = item.child(item_right);
            _ = list.child(item);
        }

        if (match_idx == 0) {
            var empty = (try win.div()).p(16).itemsCenter().justifyCenter();
            _ = empty.child(try win.text("No matching commands", .sans, 13.0, theme.text_muted));
            _ = list.child(empty);
        }

        _ = card.child(list);

        // Footer hint strip
        var foot = (try win.div())
            .flexRow()
            .h(28)
            .itemsCenter()
            .justifyBetween()
            .px(14)
            .bg(theme.bg_surface)
            .borderTop(1, theme.border);
        _ = foot.child(try win.text("Up/Down Navigate   ·   Enter Execute", .mono, 10.5, theme.text_muted));
        _ = foot.child(try win.text("AnchoredOverlay · Analytic Gaussian Shadow", .mono, 10.5, theme.accent));
        _ = card.child(foot);

        var ov = (try win.overlay())
            .zIndex(200)
            .backdrop(theme.backdrop)
            .topCenter(82)
            .onBackdropClick(self, onBackdropClick)
            .child(card);
        return ov.intoElement();
    }

    fn tileForIcon(self: *const WorkbenchApp, kind: BuiltinIcon) AtlasTile {
        return switch (kind) {
            .brand => self.icons.brand,
            .file => self.icons.file,
            .folder => self.icons.folder,
            .folder_open => self.icons.folder_open,
            .search => self.icons.search,
            .bug => self.icons.bug,
            .terminal => self.icons.terminal,
            .check => self.icons.check,
            .close => self.icons.close,
            .chevron_down => self.icons.chevron_down,
            .chevron_right => self.icons.chevron_right,
            .sun => self.icons.sun,
            .moon => self.icons.moon,
        };
    }

    // ---- Custom Painters ----

    fn paintSparklinePath(ctx: ?*anyopaque, bounds: Bounds, mask: ContentMask, frame: *FrameContext) anyerror!void {
        const self: *WorkbenchApp = @ptrCast(@alignCast(ctx orelse return));
        const theme = Theme.forKind(self.theme_kind);
        if (bounds.isEmpty() or mask.bounds.isEmpty()) return;

        // Subtle chart frame
        try frame.scene.insertQuad(.{
            .bounds = bounds,
            .content_mask = mask,
            .corner_radii = Corners.all(5),
            .background = theme.bg_app,
            .border_widths = Edges.all(1),
            .border_color = theme.border,
        });

        // Triangulated area wave rendered via Primitive #6 (PathDraw).
        const samples = [_]f32{ 0.34, 0.42, 0.38, 0.56, 0.49, 0.64, 0.58, 0.72, 0.68, 0.81, 0.76, 0.88 };
        const n = samples.len;
        const inner = bounds.inset(Edges.xy(4, 4));
        if (inner.isEmpty()) return;

        var verts: [(samples.len - 1) * 6]PathVertex = undefined;
        const step_x = inner.size.width / @as(f32, @floatFromInt(n - 1));
        const base_y = inner.bottom();

        var i: usize = 0;
        while (i + 1 < n) : (i += 1) {
            const x0 = inner.left() + step_x * @as(f32, @floatFromInt(i));
            const x1 = inner.left() + step_x * @as(f32, @floatFromInt(i + 1));
            const y0 = base_y - inner.size.height * samples[i];
            const y1 = base_y - inner.size.height * samples[i + 1];

            const base_idx = i * 6;
            verts[base_idx + 0] = .{ .x = x0, .y = y0 };
            verts[base_idx + 1] = .{ .x = x1, .y = y1 };
            verts[base_idx + 2] = .{ .x = x1, .y = base_y };
            verts[base_idx + 3] = .{ .x = x0, .y = y0 };
            verts[base_idx + 4] = .{ .x = x1, .y = base_y };
            verts[base_idx + 5] = .{ .x = x0, .y = base_y };
        }
        try frame.scene.insertPath(inner, mask.intersect(bounds), theme.accent.withAlpha(0.32), &verts);

        // Top highlight ribbon along sparkline crest
        var crest: [(samples.len - 1) * 6]PathVertex = undefined;
        i = 0;
        while (i + 1 < n) : (i += 1) {
            const x0 = inner.left() + step_x * @as(f32, @floatFromInt(i));
            const x1 = inner.left() + step_x * @as(f32, @floatFromInt(i + 1));
            const y0 = base_y - inner.size.height * samples[i];
            const y1 = base_y - inner.size.height * samples[i + 1];
            const base_idx = i * 6;
            crest[base_idx + 0] = .{ .x = x0, .y = y0 };
            crest[base_idx + 1] = .{ .x = x1, .y = y1 };
            crest[base_idx + 2] = .{ .x = x1, .y = y1 + 2.0 };
            crest[base_idx + 3] = .{ .x = x0, .y = y0 };
            crest[base_idx + 4] = .{ .x = x1, .y = y1 + 2.0 };
            crest[base_idx + 5] = .{ .x = x0, .y = y0 + 2.0 };
        }
        try frame.scene.insertPath(inner, mask.intersect(bounds), theme.accent, &crest);
    }

    fn paintCodeEditor(ctx: ?*anyopaque, bounds: Bounds, mask: ContentMask, frame: *FrameContext) anyerror!void {
        const self: *WorkbenchApp = @ptrCast(@alignCast(ctx orelse return));
        const theme = Theme.forKind(self.theme_kind);
        const clip = mask.intersect(bounds);
        if (clip.bounds.isEmpty()) return;

        const font_size: f32 = 13.0;
        const metrics = frame.text_system.lineMetrics(.mono, font_size);
        const line_h: f32 = @max(20.0, @ceil(metrics.line_height + 4.0));
        const gutter_w: f32 = 50.0;
        const pad_top: f32 = 10.0;
        const code_x: f32 = bounds.origin.x + gutter_w + 12.0;

        self.editor_content_origin = .{ .x = bounds.origin.x, .y = bounds.origin.y + pad_top };
        self.editor_line_height = line_h;
        self.editor_gutter_w = gutter_w;

        // Gutter background strip
        try frame.scene.insertQuad(.{
            .bounds = Bounds.init(bounds.origin.x, bounds.origin.y, gutter_w, bounds.size.height),
            .content_mask = clip,
            .background = theme.bg_surface,
            .border_widths = .{ .right = 1 },
            .border_color = theme.border,
        });

        const src = self.editor.text();
        const sel = self.editor.selectionRange();
        const cursor_lc = self.editor.cursorLineCol();
        const diags = self.editor.diagnosticsSlice();
        const code_mask = clip.intersect(Bounds.init(bounds.origin.x + gutter_w + 1.0, bounds.origin.y, @max(0.0, bounds.size.width - gutter_w - 1.0), bounds.size.height));

        var line_idx: usize = 0;
        var line_start: usize = 0;
        var runs_buf: [64]TextRun = undefined;

        while (line_start <= src.len) {
            var line_end = line_start;
            while (line_end < src.len and src[line_end] != '\n') : (line_end += 1) {}
            const line_y = bounds.origin.y + pad_top + @as(f32, @floatFromInt(line_idx)) * line_h;

            if (line_y > bounds.bottom()) break;

            const line_slice = src[line_start..line_end];
            const is_active_line = (line_idx == cursor_lc.line);

            // Active line highlight band
            if (is_active_line) {
                try frame.scene.insertQuad(.{
                    .bounds = Bounds.init(bounds.origin.x + gutter_w + 1.0, line_y, @max(0.0, bounds.size.width - gutter_w - 1.0), line_h),
                    .content_mask = code_mask,
                    .background = theme.bg_active_line,
                });
            }

            // Line number in gutter
            const ln_str = try frame.frameAllocPrint("{d:>3}", .{line_idx + 1});
            const text_y = line_y + (line_h - metrics.line_height) * 0.5;
            _ = try frame.text_system.paintLineScaled(
                &frame.scene,
                .{ .x = bounds.origin.x + 12.0, .y = text_y },
                clip,
                ln_str,
                .mono,
                12.0,
                if (is_active_line) theme.accent else theme.text_muted,
                frame.scale_factor,
            );

            // Shape full line once and extract all x-offsets before subsequent text calls can touch cache slots.
            const shaped = try frame.text_system.shapeLineScaled(line_slice, .mono, font_size, frame.scale_factor);
            const shaped_width = shaped.width;
            const caret_x: ?f32 = if (is_active_line) blk: {
                const caret_local = if (self.editor.head >= line_start) @min(self.editor.head - line_start, line_slice.len) else 0;
                break :blk code_x + shaped.xForByteIndex(caret_local);
            } else null;

            const DiagSpan = struct { dx0: f32, dx1: f32, color: Rgba, wavy: bool, message: []const u8 };
            var diag_spans: [8]DiagSpan = undefined;
            var diag_span_count: usize = 0;
            for (diags) |diag| {
                if (diag.end_byte > line_start and diag.start_byte < line_end and diag_span_count < diag_spans.len) {
                    const d0 = if (diag.start_byte > line_start) diag.start_byte - line_start else 0;
                    const d1 = if (diag.end_byte < line_end) diag.end_byte - line_start else line_slice.len;
                    diag_spans[diag_span_count] = .{
                        .dx0 = code_x + shaped.xForByteIndex(d0),
                        .dx1 = code_x + shaped.xForByteIndex(d1),
                        .color = diag.color,
                        .wavy = diag.wavy,
                        .message = diag.message,
                    };
                    diag_span_count += 1;
                }
            }

            // Selection highlight rect if selection intersects this line
            if (self.editor.hasSelection() and sel.end > line_start and sel.start < line_end) {
                const s0 = if (sel.start > line_start) sel.start - line_start else 0;
                const s1 = if (sel.end < line_end) sel.end - line_start else line_slice.len;
                const x0 = code_x + shaped.xForByteIndex(s0);
                const x1 = code_x + shaped.xForByteIndex(s1);
                if (x1 > x0) {
                    try frame.scene.insertQuad(.{
                        .bounds = Bounds.init(x0, line_y + 1.0, x1 - x0, line_h - 2.0),
                        .content_mask = code_mask,
                        .corner_radii = Corners.all(3),
                        .background = theme.bg_selection,
                    });
                }
            }

            // Syntax-highlighted Zig runs painted cleanly onto the line
            const runs = tokenizeZigLine(line_slice, theme, &runs_buf);
            if (runs.len > 0) {
                _ = try frame.text_system.paintRunsScaled(
                    &frame.scene,
                    .{ .x = code_x, .y = text_y },
                    code_mask,
                    runs,
                    .mono,
                    font_size,
                    frame.scale_factor,
                );
            }

            // Wavy diagnostic underlines & inline diagnostic pill for any diagnostic on this line
            for (diag_spans[0..diag_span_count]) |dspan| {
                if (dspan.dx1 > dspan.dx0) {
                    try frame.scene.insertUnderline(.{
                        .bounds = Bounds.init(dspan.dx0, text_y + metrics.ascent + 2.0, dspan.dx1 - dspan.dx0, 4.0),
                        .content_mask = code_mask,
                        .thickness = 1.6,
                        .color = dspan.color,
                        .wavy = dspan.wavy,
                    });
                }
                // Subtle inline diagnostic annotation at end of line
                if (dspan.message.len > 0) {
                    const msg_x = code_x + shaped_width + 18.0;
                    const msg_sz = frame.text_system.measureText(dspan.message, .mono, 11.5);
                    if (msg_x + 40.0 < bounds.right()) {
                        try frame.scene.insertQuad(.{
                            .bounds = Bounds.init(msg_x - 6.0, line_y + 2.0, msg_sz.width + 12.0, line_h - 4.0),
                            .content_mask = code_mask,
                            .corner_radii = Corners.all(4),
                            .background = dspan.color.withAlpha(0.14),
                            .border_widths = Edges.all(1),
                            .border_color = dspan.color.withAlpha(0.35),
                        });
                        _ = try frame.text_system.paintLineScaled(
                            &frame.scene,
                            .{ .x = msg_x, .y = line_y + (line_h - msg_sz.height) * 0.5 },
                            code_mask,
                            dspan.message,
                            .mono,
                            11.5,
                            dspan.color,
                            frame.scale_factor,
                        );
                    }
                }
            }

            // Crisp cursor caret on active line
            if (caret_x) |cx| {
                try frame.scene.insertQuad(.{
                    .bounds = Bounds.init(cx, line_y + 2.0, 2.0, line_h - 4.0),
                    .content_mask = code_mask,
                    .corner_radii = Corners.all(1),
                    .background = theme.accent,
                });
            }

            if (line_end >= src.len) break;
            line_start = line_end + 1;
            line_idx += 1;
        }
    }

    // ---- VirtualList Row Builder (O(visible rows) out of 100,000!) ----

    fn renderEventTableRow(ctx: ?*anyopaque, row_index: usize, frame: *FrameContext) anyerror!*Element {
        const self: *WorkbenchApp = @ptrCast(@alignCast(ctx orelse return error.InvalidContext));
        const u = element_mod.ui(frame);
        const theme = Theme.forKind(self.theme_kind);

        const subsystems = [_][]const u8{
            "layout.flex",
            "soft_gpu.sdf",
            "ttf.raster",
            "wayland.shm",
            "scene.batch",
            "entity.store",
            "atlas.pack",
            "d3d11.hlsl",
        };
        const messages = [_][]const u8{
            "Frame arena reset (.retain_capacity): 0 backing-heap allocations",
            "Coalesced 6-primitive SDF scene into instanced draw batches",
            "Analytic scanline glyph tile cached in R8 shelf atlas",
            "VirtualList materialized visible viewport window (O(visible))",
            "Committed XRGB8888 memfd frame via wl_surface.damage + commit",
            "Observed entity change notified all registered App windows cleanly",
            "Computed rounded-box Gaussian erf shadow inside ContentMask clip",
            "Keymap resolved contextual focus ancestry chain in 0 allocs",
        };

        const sev_mod = row_index % 17;
        const sev_label: []const u8 = if (sev_mod == 0) "ERR" else if (sev_mod == 3 or sev_mod == 11) "WARN" else if (sev_mod % 3 == 1) "PERF" else "INFO";
        const sev_fg: Rgba = if (sev_mod == 0) theme.coral else if (sev_mod == 3 or sev_mod == 11) theme.amber else if (sev_mod % 3 == 1) theme.accent else theme.emerald;
        const sev_bg: Rgba = if (sev_mod == 0) theme.coral_soft else if (sev_mod == 3 or sev_mod == 11) theme.amber_soft else if (sev_mod % 3 == 1) theme.accent_soft else theme.emerald_soft;

        const subsys = subsystems[row_index % subsystems.len];
        const msg = messages[(row_index * 3 + 1) % messages.len];

        const total_ms = row_index * 10 + 1;
        const mins = (total_ms / 60_000) % 60;
        const secs = (total_ms / 1_000) % 60;
        const ms = total_ms % 1_000;

        const row_num_str = try u.frameAllocPrint("#{d:0>6}", .{row_index + 1});
        const ts_str = try u.frameAllocPrint("00:{d:0>2}:{d:0>2}.{d:0>3}", .{ mins, secs, ms });

        const row_bg = if ((row_index & 1) == 0) theme.bg_app else theme.bg_row_alt;

        var row = (try u.div())
            .flexRow()
            .wFull()
            .h(EVENT_ROW_HEIGHT)
            .itemsCenter()
            .px(12)
            .gap(10)
            .bg(row_bg)
            .hoverBg(theme.bg_hover);

        _ = row.child((try u.text(row_num_str, .mono, 11.5, theme.text_muted)).w(68).shrink0());
        _ = row.child((try u.text(ts_str, .mono, 11.5, theme.text_secondary)).w(98).shrink0());

        var pill_wrap = (try u.div()).w(62).shrink0().flexRow().itemsCenter();
        var pill = (try u.div())
            .px(6)
            .h(17)
            .itemsCenter()
            .justifyCenter()
            .rounded(4)
            .bg(sev_bg);
        _ = pill.child(try u.text(sev_label, .mono_bold, 10.0, sev_fg));
        _ = pill_wrap.child(pill);
        _ = row.child(pill_wrap);

        _ = row.child((try u.text(subsys, .mono, 11.5, theme.cyan)).w(118).shrink0());
        _ = row.child((try u.text(msg, .sans, 12.0, theme.text_primary)).grow());

        return row.intoElement();
    }
};

fn containsIgnoreCase(haystack: []const u8, needle: []const u8) bool {
    if (needle.len == 0) return true;
    if (needle.len > haystack.len) return false;
    var i: usize = 0;
    while (i + needle.len <= haystack.len) : (i += 1) {
        var ok = true;
        for (needle, 0..) |nb, j| {
            if (std.ascii.toLower(haystack[i + j]) != std.ascii.toLower(nb)) {
                ok = false;
                break;
            }
        }
        if (ok) return true;
    }
    return false;
}

/// Fast zero-allocation Zig syntax tokenizer emitting styled `TextRun`s into caller buffer.
fn tokenizeZigLine(line: []const u8, theme: Theme, out: []TextRun) []const TextRun {
    var count: usize = 0;
    var i: usize = 0;

    while (i < line.len and count < out.len) {
        // Line comment `// ...`
        if (i + 1 < line.len and line[i] == '/' and line[i + 1] == '/') {
            out[count] = .{ .text = line[i..], .color = theme.text_muted };
            count += 1;
            break;
        }
        // String literal `"..."`
        if (line[i] == '"') {
            const start = i;
            i += 1;
            while (i < line.len) : (i += 1) {
                if (line[i] == '\\' and i + 1 < line.len) {
                    i += 1;
                } else if (line[i] == '"') {
                    i += 1;
                    break;
                }
            }
            out[count] = .{ .text = line[start..i], .color = theme.emerald };
            count += 1;
            continue;
        }
        // Builtin `@name`
        if (line[i] == '@') {
            const start = i;
            i += 1;
            while (i < line.len and isIdentChar(line[i])) : (i += 1) {}
            out[count] = .{ .text = line[start..i], .color = theme.cyan };
            count += 1;
            continue;
        }
        // Numeric literal
        if (std.ascii.isDigit(line[i])) {
            const start = i;
            i += 1;
            while (i < line.len and (std.ascii.isAlphanumeric(line[i]) or line[i] == '.' or line[i] == '_')) : (i += 1) {}
            out[count] = .{ .text = line[start..i], .color = theme.cyan };
            count += 1;
            continue;
        }
        // Identifier / keyword / type
        if (isIdentStart(line[i])) {
            const start = i;
            i += 1;
            while (i < line.len and isIdentChar(line[i])) : (i += 1) {}
            const tok = line[start..i];
            const color = if (isZigKeyword(tok))
                theme.purple
            else if (isZigType(tok))
                theme.amber
            else if (i < line.len and line[i] == '(')
                theme.accent
            else
                theme.text_primary;
            out[count] = .{ .text = tok, .color = color };
            count += 1;
            continue;
        }
        // Whitespace / punctuation run
        const start = i;
        i += 1;
        while (i < line.len and
            !isIdentStart(line[i]) and
            !std.ascii.isDigit(line[i]) and
            line[i] != '"' and
            line[i] != '@' and
            !(line[i] == '/' and i + 1 < line.len and line[i + 1] == '/'))
        {
            i += 1;
        }
        out[count] = .{ .text = line[start..i], .color = theme.text_secondary };
        count += 1;
    }

    return out[0..count];
}

fn isIdentStart(b: u8) bool {
    return std.ascii.isAlphabetic(b) or b == '_';
}

fn isIdentChar(b: u8) bool {
    return std.ascii.isAlphanumeric(b) or b == '_';
}

fn isZigKeyword(s: []const u8) bool {
    const kws = [_][]const u8{
        "pub", "fn", "const", "var", "return", "if", "else", "for", "while", "try", "catch", "struct", "enum", "union", "void",
    };
    for (kws) |k| {
        if (std.mem.eql(u8, s, k)) return true;
    }
    return false;
}

fn isZigType(s: []const u8) bool {
    if (s.len > 0 and std.ascii.isUpper(s[0])) return true;
    const prims = [_][]const u8{ "f32", "f64", "u8", "u16", "u32", "u64", "usize", "i32", "i64", "bool" };
    for (prims) |p| {
        if (std.mem.eql(u8, s, p)) return true;
    }
    return false;
}

const CliOptions = struct {
    screenshot_path: ?[]const u8 = null,
    record_demo: bool = false,
    theme: ThemeKind = .dark,
    palette: bool = false,
    wayland: bool = false,
    width: u32 = 1280,
    height: u32 = 800,
};

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const io = init.io;

    var opts: CliOptions = .{};
    var args_it = try init.minimal.args.iterateAllocator(gpa);
    defer args_it.deinit();
    _ = args_it.skip(); // exe name

    var screenshot_owned: ?[]u8 = null;
    defer if (screenshot_owned) |p| gpa.free(p);

    while (args_it.next()) |arg| {
        if (std.mem.eql(u8, arg, "--screenshot")) {
            if (args_it.next()) |path| {
                if (screenshot_owned) |old| gpa.free(old);
                screenshot_owned = try gpa.dupe(u8, path);
                opts.screenshot_path = screenshot_owned;
            }
        } else if (std.mem.eql(u8, arg, "--record-demo")) {
            opts.record_demo = true;
        } else if (std.mem.eql(u8, arg, "--theme")) {
            if (args_it.next()) |t| {
                if (std.mem.eql(u8, t, "light")) opts.theme = .light else opts.theme = .dark;
            }
        } else if (std.mem.eql(u8, arg, "--palette")) {
            opts.palette = true;
        } else if (std.mem.eql(u8, arg, "--wayland")) {
            opts.wayland = true;
        } else if (std.mem.eql(u8, arg, "--width")) {
            if (args_it.next()) |w_str| {
                opts.width = std.math.clamp(std.fmt.parseInt(u32, w_str, 10) catch 1280, 320, 4096);
            }
        } else if (std.mem.eql(u8, arg, "--height")) {
            if (args_it.next()) |h_str| {
                opts.height = std.math.clamp(std.fmt.parseInt(u32, h_str, 10) catch 800, 240, 4096);
            }
        }
    }

    var stdout_buf: [65536]u8 = undefined;
    var stdout_w = std.Io.File.stdout().writerStreaming(io, &stdout_buf);

    // Mode 0: Stream 60fps raw RGBA showcase frames to stdout (pipe into ffmpeg)
    if (opts.record_demo) {
        try runRecordDemo(gpa, io, opts, &stdout_w.interface);
        try stdout_w.interface.flush();
        return;
    }

    // Mode 1: Headless PNG screenshot via SoftGpu + real TTF fonts
    if (opts.screenshot_path) |png_path| {
        try runScreenshot(gpa, io, opts, png_path, &stdout_w.interface);
        try stdout_w.interface.flush();
        return;
    }

    // Mode 2: Live native Linux Wayland interactive window
    if (opts.wayland) {
        if (builtin.os.tag != .linux) {
            try stdout_w.interface.print("--wayland is only supported on Linux.\n", .{});
            try stdout_w.interface.flush();
            return;
        }
        try runWaylandLive(gpa, io, opts);
        return;
    }

    // Mode 3: Default on Windows -> native Win32 + Direct3D 11 GPU window!
    if (builtin.os.tag == .windows) {
        try runWindowsLive(gpa, io, opts);
        return;
    }

    // Mode 4: Default on Linux without flags -> quick headless verification frame + usage
    try runHeadlessSummary(gpa, io, opts, &stdout_w.interface);
    try stdout_w.interface.flush();
}

fn runScreenshot(
    gpa: std.mem.Allocator,
    io: std.Io,
    opts: CliOptions,
    png_path: []const u8,
    out: *std.Io.Writer,
) !void {
    var counting = CountingAllocator.init(gpa);
    const alloc = counting.allocator();

    var zgpui_app = try App.init(alloc);
    defer zgpui_app.deinit();
    zgpui_app.loadDefaultSystemFonts(io);

    var soft = try SoftGpu.init(alloc, opts.width, opts.height);
    defer soft.deinit();

    var win = try Window.init(
        alloc,
        &zgpui_app,
        .{ .width = @floatFromInt(opts.width), .height = @floatFromInt(opts.height) },
        1.0,
        soft.gpu(),
    );
    defer win.deinit();

    var app = try WorkbenchApp.init(alloc, opts.theme, opts.palette);
    defer app.deinit();
    try app.attachToWindow(&win);

    // Frame 1 (cold): warms glyph atlas, shaped-line cache, and arena slabs.
    try win.renderFrame(&app, WorkbenchApp.buildRoot);
    app.snapshotTelemetry(&win, 0);

    // Frame 2 (warm timing pass): measures warm SoftGpu render latency and captures primitive/batch stats.
    const warm_t0 = std.Io.Clock.awake.now(io);
    try win.renderFrame(&app, WorkbenchApp.buildRoot);
    const warm_t1 = std.Io.Clock.awake.now(io);
    const warm_us: u64 = @intCast(@divTrunc(@max(1, warm_t0.durationTo(warm_t1).nanoseconds), 1_000));
    app.snapshotTelemetry(&win, warm_us);

    // Frames 3-4 (telemetry stabilization): warm the exact final telemetry strings so counts converge.
    try win.renderFrame(&app, WorkbenchApp.buildRoot);
    app.snapshotTelemetry(&win, warm_us);
    try win.renderFrame(&app, WorkbenchApp.buildRoot);

    // Frame 5 (measured steady-state): time and prove 0 backing-heap allocations!
    counting.resetCounts();
    const t0 = std.Io.Clock.awake.now(io);
    try win.renderFrame(&app, WorkbenchApp.buildRoot);
    const t1 = std.Io.Clock.awake.now(io);

    const steady_allocs = counting.alloc_count;
    const elapsed_ms = @as(f64, @floatFromInt(t0.durationTo(t1).nanoseconds)) / 1_000_000.0;
    const st = win.sceneConst().stats();
    const vl = win.lastVirtualListStats();

    try soft.writePng(io, png_path);

    try out.print(
        "zgpui workbench screenshot saved: {s}\n  viewport={d}x{d} theme={s} palette={any}\n  primitives={d} (quads={d} shadows={d} mono={d} poly={d} underlines={d} paths={d}) batches={d}\n  virtual_list={d}/{d} rows rendered  steady_frame_ms={d:.3}  steady_allocs={d}\n",
        .{
            png_path,
            opts.width,
            opts.height,
            @tagName(opts.theme),
            opts.palette,
            st.totalPrimitives(),
            st.quads,
            st.shadows,
            st.monochrome_sprites,
            st.polychrome_sprites,
            st.underlines,
            st.paths,
            st.batches,
            vl.rendered_items,
            vl.total_items,
            elapsed_ms,
            steady_allocs,
        },
    );
}

fn runRecordDemo(
    gpa: std.mem.Allocator,
    io: std.Io,
    opts: CliOptions,
    out: *std.Io.Writer,
) !void {
    var zgpui_app = try App.init(gpa);
    defer zgpui_app.deinit();
    zgpui_app.loadDefaultSystemFonts(io);

    var soft = try SoftGpu.init(gpa, opts.width, opts.height);
    defer soft.deinit();

    var win = try Window.init(
        gpa,
        &zgpui_app,
        .{ .width = @floatFromInt(opts.width), .height = @floatFromInt(opts.height) },
        1.0,
        soft.gpu(),
    );
    defer win.deinit();

    var app = try WorkbenchApp.init(gpa, .dark, false);
    defer app.deinit();
    try app.attachToWindow(&win);

    // Warm up telemetry snapshot before frame 0.
    try win.renderFrame(&app, WorkbenchApp.buildRoot);
    app.snapshotTelemetry(&win, 0);

    // 720 frames @ 60fps = 12.0s choreographed live interaction loop.
    const total_frames: usize = 720;
    const filter_word = "theme";
    const typed_comment = " // pure Zig SDF";

    for (0..total_frames) |f| {
        // 0..45 (0.00-0.75s): Crisp dark hero frame
        // 45..135 (0.75-2.25s): Live typing in editor + tab preview
        if (f == 45) {
            app.editor.setCursor(app.editor.head, false);
            app.editor.moveEnd(false);
        }
        if (f >= 50 and f < 50 + typed_comment.len * 3 and ((f - 50) % 3 == 0)) {
            const idx = (f - 50) / 3;
            _ = try win.dispatchInput(.{ .text_input = typed_comment[idx .. idx + 1] });
        }
        if (f == 125) {
            try app.loadTabDocument(1); // src/soft_gpu.zig
        }
        if (f == 175) {
            try app.loadTabDocument(2); // src/ttf.zig
        }
        if (f == 220) {
            try app.loadTabDocument(0); // back to src/layout.zig with wavy diagnostics
        }

        // 230..390 (3.83-6.50s): Butter-smooth 60fps VirtualList scroll across 100,000 rows!
        if (f >= 230 and f < 310) {
            const t = @as(f32, @floatFromInt(f - 230)) / 80.0;
            const ease = t * t * (3.0 - 2.0 * t);
            const target_row = ease * 480.0;
            try win.setScrollOffset(EVENT_SCROLL_ID, .{ .x = 0, .y = target_row * EVENT_ROW_HEIGHT });
        } else if (f == 310) {
            // Instant jump to row #50,000 via Ctrl+G action!
            _ = try win.dispatchInput(.{ .key_down = .{ .key = .char, .codepoint = 'g', .modifiers = .{ .ctrl = true } } });
        } else if (f >= 315 and f < 395) {
            const t = @as(f32, @floatFromInt(f - 315)) / 80.0;
            const ease = t * t * (3.0 - 2.0 * t);
            const target_row = 49_999.0 + ease * 360.0;
            try win.setScrollOffset(EVENT_SCROLL_ID, .{ .x = 0, .y = target_row * EVENT_ROW_HEIGHT });
        }

        // 405..510 (6.75-8.50s): Open Command Palette (Ctrl+K) with Gaussian shadow + live filter + execute Theme Toggle
        if (f == 405) {
            _ = try win.dispatchInput(.{ .key_down = .{ .key = .char, .codepoint = 'k', .modifiers = .{ .ctrl = true } } });
        }
        if (f == 425 or f == 438) {
            _ = try win.dispatchInput(.{ .key_down = .{ .key = .down } });
        }
        if (f == 450) {
            _ = try win.dispatchInput(.{ .key_down = .{ .key = .up } });
        }
        if (f >= 460 and f < 460 + filter_word.len * 4 and ((f - 460) % 4 == 0)) {
            const idx = (f - 460) / 4;
            _ = try win.dispatchInput(.{ .text_input = filter_word[idx .. idx + 1] });
        }
        if (f == 495) {
            // Execute highlighted "Toggle Dark / Light Theme"
            _ = try win.dispatchInput(.{ .key_down = .{ .key = .enter } });
        }

        // 510..665 (8.50-11.08s): Porcelain Light showcase + smooth scroll + Light Command Palette
        if (f >= 515 and f < 575) {
            const t = @as(f32, @floatFromInt(f - 515)) / 60.0;
            const ease = t * t * (3.0 - 2.0 * t);
            const target_row = 50_359.0 - ease * 180.0;
            try win.setScrollOffset(EVENT_SCROLL_ID, .{ .x = 0, .y = target_row * EVENT_ROW_HEIGHT });
        }
        if (f == 585) {
            _ = try win.dispatchInput(.{ .key_down = .{ .key = .char, .codepoint = 'k', .modifiers = .{ .ctrl = true } } });
        }
        if (f == 615) {
            _ = try win.dispatchInput(.{ .key_down = .{ .key = .down } });
        }
        if (f == 635) {
            _ = try win.dispatchInput(.{ .key_down = .{ .key = .up } });
        }

        // 655..720 (10.92-12.0s): Toggle cleanly back to Slate Dark + row #1 for seamless demo loop.
        if (f == 655) {
            _ = try win.dispatchInput(.{ .key_down = .{ .key = .enter } });
            try win.setScrollOffset(EVENT_SCROLL_ID, Point.zero);
        }

        const ft0 = std.Io.Clock.awake.now(io);
        try win.renderFrame(&app, WorkbenchApp.buildRoot);
        const ft1 = std.Io.Clock.awake.now(io);
        const frame_us: u64 = @intCast(@divTrunc(@max(1, ft0.durationTo(ft1).nanoseconds), 1_000));
        app.snapshotTelemetry(&win, frame_us);
        try out.writeAll(soft.pixelsRgba());
    }
}

fn runHeadlessSummary(
    gpa: std.mem.Allocator,
    io: std.Io,
    opts: CliOptions,
    out: *std.Io.Writer,
) !void {
    var zgpui_app = try App.init(gpa);
    defer zgpui_app.deinit();
    zgpui_app.loadDefaultSystemFonts(io);

    var soft = try SoftGpu.init(gpa, opts.width, opts.height);
    defer soft.deinit();

    var win = try Window.init(
        gpa,
        &zgpui_app,
        .{ .width = @floatFromInt(opts.width), .height = @floatFromInt(opts.height) },
        1.0,
        soft.gpu(),
    );
    defer win.deinit();

    var app = try WorkbenchApp.init(gpa, opts.theme, opts.palette);
    defer app.deinit();
    try app.attachToWindow(&win);

    try win.renderFrame(&app, WorkbenchApp.buildRoot);
    const st = win.sceneConst().stats();

    try out.print(
        "zgpui Workbench — rendered headless test frame ({d} primitives, {d} batches).\n" ++
            "Usage:\n" ++
            "  zgpui-workbench --screenshot <out.png> [--theme dark|light] [--palette] [--width W] [--height H]\n" ++
            "  zgpui-workbench --record-demo | ffmpeg -f rawvideo -pix_fmt rgba -s 1280x800 -r 60 -i - -c:v libx264 -pix_fmt yuv420p demo.mp4\n" ++
            "  zgpui-workbench --wayland [--theme dark|light] [--palette]\n",
        .{ st.totalPrimitives(), st.batches },
    );
}

fn runWaylandLive(gpa: std.mem.Allocator, io: std.Io, opts: CliOptions) !void {
    var zgpui_app = try App.init(gpa);
    defer zgpui_app.deinit();
    zgpui_app.loadDefaultSystemFonts(io);

    var soft = try SoftGpu.init(gpa, opts.width, opts.height);
    defer soft.deinit();

    var win = try Window.init(
        gpa,
        &zgpui_app,
        .{ .width = @floatFromInt(opts.width), .height = @floatFromInt(opts.height) },
        1.0,
        soft.gpu(),
    );
    defer win.deinit();

    var app = try WorkbenchApp.init(gpa, opts.theme, opts.palette);
    defer app.deinit();
    try app.attachToWindow(&win);

    var wl = try wayland_mod.WaylandWindow.connect(gpa, opts.width, opts.height, "zgpui Workbench", null);
    defer wl.deinit();

    const LiveCtx = struct {
        app: *WorkbenchApp,
        win: *Window,
        soft: *SoftGpu,
        io: std.Io,

        fn onEvent(raw_ctx: *anyopaque, ev: InputEvent) anyerror!bool {
            const c: *@This() = @ptrCast(@alignCast(raw_ctx));
            _ = try c.win.dispatchInput(ev);
            return c.win.isDirty();
        }

        fn onRender(raw_ctx: *anyopaque, wl_win: *wayland_mod.WaylandWindow) anyerror!void {
            const c: *@This() = @ptrCast(@alignCast(raw_ctx));
            const t0 = std.Io.Clock.awake.now(c.io);
            try c.win.renderFrame(c.app, WorkbenchApp.buildRoot);
            const t1 = std.Io.Clock.awake.now(c.io);
            const frame_us: u64 = @intCast(@divTrunc(@max(1, t0.durationTo(t1).nanoseconds), 1_000));
            c.app.snapshotTelemetry(c.win, frame_us);
            const dst = try wl_win.shmPixelsMut();
            c.soft.copyToBgra(dst);
            try wl_win.commitShm();
        }
    };

    var live_ctx = LiveCtx{ .app = &app, .win = &win, .soft = &soft, .io = io };
    try wl.runEventLoopIfDirty(&live_ctx, LiveCtx.onEvent, LiveCtx.onRender);
}

fn runWindowsLive(gpa: std.mem.Allocator, io: std.Io, opts: CliOptions) !void {
    if (comptime builtin.os.tag != .windows) return;

    var zgpui_app = try App.init(gpa);
    defer zgpui_app.deinit();
    zgpui_app.loadDefaultSystemFonts(io);

    var app = try WorkbenchApp.init(gpa, opts.theme, opts.palette);
    defer app.deinit();

    var null_gpu = zgpui.NullGpu.init(opts.width, opts.height);
    var win = try Window.init(
        gpa,
        &zgpui_app,
        .{ .width = @floatFromInt(opts.width), .height = @floatFromInt(opts.height) },
        1.0,
        null_gpu.gpu(),
    );
    defer win.deinit();
    try app.attachToWindow(&win);

    const WinCtx = struct {
        app: *WorkbenchApp,
        win: *Window,
        io: std.Io,

        fn chromeHitTest(raw_ctx: *anyopaque, logical_pos: Point) ChromeHit {
            const c: *@This() = @ptrCast(@alignCast(raw_ctx));
            return c.win.hitTestChrome(logical_pos);
        }

        fn callback(
            raw_ctx: *anyopaque,
            backend_gpu: gpu_mod.Gpu,
            win_handle: WindowHandle,
            event_opt: ?InputEvent,
        ) anyerror!bool {
            const c: *@This() = @ptrCast(@alignCast(raw_ctx));
            c.win.setGpu(backend_gpu);
            c.win.setWindowHandle(win_handle);
            if (event_opt) |ev| {
                _ = try c.win.dispatchInput(ev);
                return c.win.isDirty();
            }
            const t0 = std.Io.Clock.awake.now(c.io);
            try c.win.renderFrame(c.app, WorkbenchApp.buildRoot);
            const t1 = std.Io.Clock.awake.now(c.io);
            const frame_us: u64 = @intCast(@divTrunc(@max(1, t0.durationTo(t1).nanoseconds), 1_000));
            c.app.snapshotTelemetry(c.win, frame_us);
            return false;
        }
    };

    var ctx = WinCtx{ .app = &app, .win = &win, .io = io };
    try d3d11_mod.run(
        gpa,
        .{
            .title = "zgpui Workbench (Direct3D 11)",
            .width = opts.width,
            .height = opts.height,
            .dark_titlebar = (opts.theme == .dark),
            .chrome_hit_test = WinCtx.chromeHitTest,
        },
        &ctx,
        WinCtx.callback,
    );
}
