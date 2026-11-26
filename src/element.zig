const std = @import("std");
const types = @import("types.zig");
const scene_mod = @import("scene.zig");
const layout_mod = @import("layout.zig");
const text_mod = @import("text.zig");
const frame_mod = @import("frame.zig");

const Self = @This();

pub const Bounds = types.Bounds;
pub const BoxShadow = types.BoxShadow;
pub const ChromeHit = types.ChromeHit;
pub const Corners = types.Corners;
pub const CursorStyle = types.CursorStyle;
pub const Edges = types.Edges;
pub const FlexDirection = types.FlexDirection;
pub const FocusId = types.FocusId;
pub const FontId = types.FontId;
pub const HitboxId = types.HitboxId;
pub const JustifyContent = types.JustifyContent;
pub const AlignItems = types.AlignItems;
pub const AlignSelf = layout_mod.AlignSelf;
pub const Length = types.Length;
pub const Overflow = types.Overflow;
pub const Point = types.Point;
pub const Position = types.Position;
pub const Rgba = types.Rgba;
pub const Size = types.Size;
pub const AtlasTile = types.AtlasTile;

pub const ContentMask = scene_mod.ContentMask;
pub const Style = layout_mod.Style;
pub const TextRun = text_mod.TextRun;

pub const FrameContext = frame_mod.FrameContext;
pub const ClickEvent = frame_mod.ClickEvent;
pub const HoverEvent = frame_mod.HoverEvent;
pub const ScrollEvent = frame_mod.ScrollEvent;
pub const ClickHandler = frame_mod.ClickHandler;
pub const MouseDownHandler = frame_mod.MouseDownHandler;
pub const HoverHandler = frame_mod.HoverHandler;
pub const ScrollHandler = frame_mod.ScrollHandler;
pub const VirtualListStats = frame_mod.VirtualListStats;

/// Row builder callback for `VirtualList`: invoked ONLY for visible rows + overscan.
pub const RenderItemFn = *const fn (ctx: ?*anyopaque, row_index: usize, frame: *FrameContext) anyerror!*Element;

/// Custom element callbacks for embedding specialized canvases (e.g. code editor, vector paths).
pub const CustomPrepaintFn = *const fn (ctx: ?*anyopaque, bounds: Bounds, mask: ContentMask, frame: *FrameContext) anyerror!void;
pub const CustomPaintFn = *const fn (ctx: ?*anyopaque, bounds: Bounds, mask: ContentMask, frame: *FrameContext) anyerror!void;

pub const OverlayAnchor = union(enum) {
    center,
    top_center: f32,
    point: Point,
    fullscreen,
};

pub const DivData = struct {
    style: Style = .{},
    element_id: u64 = 0,
    background: Rgba = Rgba.transparent,
    background_end: Rgba = Rgba.transparent,
    has_gradient: bool = false,
    hover_background: ?Rgba = null,
    border_color: Rgba = Rgba.transparent,
    corner_radii: Corners = Corners.zero,
    shadow_spec: ?BoxShadow = null,
    focus_id: FocusId = .none,
    focus_border_color: ?Rgba = null,
    cursor: CursorStyle = .arrow,
    opaque_hit: bool = false,
    chrome_hit: ChromeHit = .client,
    scroll_id: ?u64 = null,

    on_click_ctx: ?*anyopaque = null,
    on_click: ?ClickHandler = null,
    on_mouse_down_ctx: ?*anyopaque = null,
    on_mouse_down: ?MouseDownHandler = null,
    on_hover_ctx: ?*anyopaque = null,
    on_hover: ?HoverHandler = null,
    on_scroll_ctx: ?*anyopaque = null,
    on_scroll: ?ScrollHandler = null,

    first_child: ?*Element = null,
    last_child: ?*Element = null,
    child_count: u32 = 0,
};

pub const TextData = struct {
    style: Style = .{},
    text: []const u8 = "",
    runs: []const TextRun = &.{},
    font_id: FontId = .sans,
    font_size: f32 = 14.0,
    color: Rgba = Rgba.white,
    underline: bool = false,
    wavy_underline: bool = false,
    underline_color: ?Rgba = null,
    underline_thickness: f32 = 1.5,
    measured_size: Size = Size.zero,
};

pub const VirtualListData = struct {
    style: Style = .{ .flex_grow = 1.0, .overflow = .scroll },
    scroll_id: u64 = 0,
    item_count: usize = 0,
    item_height: f32 = 24.0,
    overscan: usize = 1,
    explicit_scroll_y: ?f32 = null,
    background: Rgba = Rgba.transparent,
    border_color: Rgba = Rgba.transparent,
    corner_radii: Corners = Corners.zero,
    focus_id: FocusId = .none,

    render_ctx: ?*anyopaque = null,
    render_item: RenderItemFn,
    on_scroll_ctx: ?*anyopaque = null,
    on_scroll: ?ScrollHandler = null,

    // Populated during `prepaint` strictly for visible rows (intrusive list: 0 extra allocations).
    first_visible_el: ?*Element = null,
    last_visible_el: ?*Element = null,
    stats: VirtualListStats = .{},
};

/// High bit reserving auto-generated scroll container IDs away from user `element_id`s.
pub const AUTO_SCROLL_ID_BIT: u64 = 0x8000_0000_0000_0000;

pub const OverlayData = struct {
    z_index: i32 = 100,
    z_index_set: bool = false,
    deferred_seq: u32 = 0,
    prepaint_order: u32 = 0,
    backdrop_color: Rgba = Rgba.fromHexAlpha(0x000000, 0.45),
    anchor: OverlayAnchor = .center,
    on_backdrop_click_ctx: ?*anyopaque = null,
    on_backdrop_click: ?ClickHandler = null,
    content: ?*Element = null,
    resolved_content_bounds: Bounds = Bounds.zero,
};

pub const IconData = struct {
    style: Style = .{},
    tile: AtlasTile = .{},
    corner_radii: Corners = Corners.zero,
    opacity: f32 = 1.0,
};

pub const CustomData = struct {
    style: Style = .{},
    measure: layout_mod.Measure = .none,
    ctx: ?*anyopaque = null,
    prepaint_fn: ?CustomPrepaintFn = null,
    paint_fn: CustomPaintFn,
};

/// Arena-allocated UI element participating in the 3-phase `layout -> prepaint -> paint` pipeline.
pub const Element = struct {
    next_sibling: ?*Element = null,
    linked: bool = false,
    layout_id: layout_mod.NodeId = .none,
    bounds: Bounds = Bounds.zero,
    content_bounds: Bounds = Bounds.zero,
    hitbox_id: HitboxId = .none,
    kind: Kind,

    pub const Kind = union(enum) {
        div: DivData,
        text: TextData,
        virtual_list: VirtualListData,
        overlay: OverlayData,
        icon: IconData,
        custom: CustomData,
    };

    pub fn intoElement(self: *Element) *Element {
        return self;
    }
};

/// Normalize any builder handle (`Div`, `TextElement`, `VirtualList`, `AnchoredOverlay`,
/// `IconElement`, `CustomElement`, or `*Element`) to `*Element`.
pub fn asElementPtr(item: anytype) *Element {
    const T = @TypeOf(item);
    if (T == *Element) return item;
    if (@hasField(T, "el")) return item.el;
    @compileError("Expected *Element or an element builder handle, got " ++ @typeName(T));
}

/// Fluent container builder backed by an arena-allocated `Element`.
pub const Div = struct {
    el: *Element,

    fn data(self: Div) *DivData {
        return &self.el.kind.div;
    }

    pub fn intoElement(self: Div) *Element {
        return self.el;
    }

    pub fn id(self: Div, element_id: u64) Div {
        self.data().element_id = element_id;
        return self;
    }

    pub fn flex(self: Div) Div {
        self.data().style.display = .flex;
        return self;
    }

    pub fn hidden(self: Div) Div {
        self.data().style.display = .none;
        return self;
    }

    pub fn flexRow(self: Div) Div {
        self.data().style.display = .flex;
        self.data().style.flex_direction = .row;
        return self;
    }

    pub fn flexCol(self: Div) Div {
        self.data().style.display = .flex;
        self.data().style.flex_direction = .column;
        return self;
    }

    pub fn justify(self: Div, j: JustifyContent) Div {
        self.data().style.justify_content = j;
        return self;
    }

    pub fn justifyStart(self: Div) Div {
        return self.justify(.flex_start);
    }

    pub fn justifyCenter(self: Div) Div {
        return self.justify(.center);
    }

    pub fn justifyEnd(self: Div) Div {
        return self.justify(.flex_end);
    }

    pub fn justifyBetween(self: Div) Div {
        return self.justify(.space_between);
    }

    pub fn justifyAround(self: Div) Div {
        return self.justify(.space_around);
    }

    pub fn items(self: Div, a: AlignItems) Div {
        self.data().style.align_items = a;
        return self;
    }

    pub fn itemsStart(self: Div) Div {
        return self.items(.flex_start);
    }

    pub fn itemsCenter(self: Div) Div {
        return self.items(.center);
    }

    pub fn itemsEnd(self: Div) Div {
        return self.items(.flex_end);
    }

    pub fn itemsStretch(self: Div) Div {
        return self.items(.stretch);
    }

    pub fn alignSelf(self: Div, a: AlignSelf) Div {
        self.data().style.align_self = a;
        return self;
    }

    pub fn grow(self: Div) Div {
        self.data().style.flex_grow = 1.0;
        return self;
    }

    pub fn flexGrow(self: Div, v: f32) Div {
        self.data().style.flex_grow = v;
        return self;
    }

    pub fn shrink(self: Div) Div {
        self.data().style.flex_shrink = 1.0;
        return self;
    }

    pub fn shrink0(self: Div) Div {
        self.data().style.flex_shrink = 0.0;
        return self;
    }

    pub fn flexShrink(self: Div, v: f32) Div {
        self.data().style.flex_shrink = v;
        return self;
    }

    pub fn flexBasis(self: Div, len: Length) Div {
        self.data().style.flex_basis = len;
        return self;
    }

    pub fn w(self: Div, val: f32) Div {
        self.data().style.width = .{ .px = val };
        return self;
    }

    pub fn h(self: Div, val: f32) Div {
        self.data().style.height = .{ .px = val };
        return self;
    }

    pub fn size(self: Div, width_px: f32, height_px: f32) Div {
        self.data().style.width = .{ .px = width_px };
        self.data().style.height = .{ .px = height_px };
        return self;
    }

    pub fn wFull(self: Div) Div {
        self.data().style.width = .{ .percent = 100.0 };
        return self;
    }

    pub fn hFull(self: Div) Div {
        self.data().style.height = .{ .percent = 100.0 };
        return self;
    }

    pub fn sizeFull(self: Div) Div {
        return self.wFull().hFull();
    }

    pub fn wPercent(self: Div, pct: f32) Div {
        self.data().style.width = .{ .percent = pct };
        return self;
    }

    pub fn hPercent(self: Div, pct: f32) Div {
        self.data().style.height = .{ .percent = pct };
        return self;
    }

    pub fn minW(self: Div, val: f32) Div {
        self.data().style.min_width = .{ .px = val };
        return self;
    }

    pub fn maxW(self: Div, val: f32) Div {
        self.data().style.max_width = .{ .px = val };
        return self;
    }

    pub fn minH(self: Div, val: f32) Div {
        self.data().style.min_height = .{ .px = val };
        return self;
    }

    pub fn maxH(self: Div, val: f32) Div {
        self.data().style.max_height = .{ .px = val };
        return self;
    }

    pub fn gap(self: Div, val: f32) Div {
        self.data().style.gap = val;
        return self;
    }

    pub fn p(self: Div, px_val: f32) Div {
        self.data().style.padding = Edges.all(px_val);
        return self;
    }

    pub fn px(self: Div, val: f32) Div {
        self.data().style.padding.left = val;
        self.data().style.padding.right = val;
        return self;
    }

    pub fn py(self: Div, val: f32) Div {
        self.data().style.padding.top = val;
        self.data().style.padding.bottom = val;
        return self;
    }

    pub fn pt(self: Div, val: f32) Div {
        self.data().style.padding.top = val;
        return self;
    }

    pub fn pr(self: Div, val: f32) Div {
        self.data().style.padding.right = val;
        return self;
    }

    pub fn pb(self: Div, val: f32) Div {
        self.data().style.padding.bottom = val;
        return self;
    }

    pub fn pl(self: Div, val: f32) Div {
        self.data().style.padding.left = val;
        return self;
    }

    pub fn padding(self: Div, edges: Edges) Div {
        self.data().style.padding = edges;
        return self;
    }

    pub fn m(self: Div, px_val: f32) Div {
        self.data().style.margin = Edges.all(px_val);
        return self;
    }

    pub fn mx(self: Div, val: f32) Div {
        self.data().style.margin.left = val;
        self.data().style.margin.right = val;
        return self;
    }

    pub fn my(self: Div, val: f32) Div {
        self.data().style.margin.top = val;
        self.data().style.margin.bottom = val;
        return self;
    }

    pub fn mt(self: Div, val: f32) Div {
        self.data().style.margin.top = val;
        return self;
    }

    pub fn mr(self: Div, val: f32) Div {
        self.data().style.margin.right = val;
        return self;
    }

    pub fn mb(self: Div, val: f32) Div {
        self.data().style.margin.bottom = val;
        return self;
    }

    pub fn ml(self: Div, val: f32) Div {
        self.data().style.margin.left = val;
        return self;
    }

    pub fn margin(self: Div, edges: Edges) Div {
        self.data().style.margin = edges;
        return self;
    }

    pub fn bg(self: Div, color: Rgba) Div {
        const d = self.data();
        d.background = color;
        d.has_gradient = false;
        return self;
    }

    pub fn bgGradient(self: Div, top_color: Rgba, bottom_color: Rgba) Div {
        const d = self.data();
        d.background = top_color;
        d.background_end = bottom_color;
        d.has_gradient = true;
        return self;
    }

    pub fn hoverBg(self: Div, color: Rgba) Div {
        self.data().hover_background = color;
        return self;
    }

    pub fn border(self: Div, width: f32, color: Rgba) Div {
        const d = self.data();
        d.style.border_widths = Edges.all(width);
        d.border_color = color;
        return self;
    }

    pub fn borderEdges(self: Div, widths: Edges, color: Rgba) Div {
        const d = self.data();
        d.style.border_widths = widths;
        d.border_color = color;
        return self;
    }

    pub fn borderTop(self: Div, width: f32, color: Rgba) Div {
        const d = self.data();
        d.style.border_widths.top = width;
        d.border_color = color;
        return self;
    }

    pub fn borderBottom(self: Div, width: f32, color: Rgba) Div {
        const d = self.data();
        d.style.border_widths.bottom = width;
        d.border_color = color;
        return self;
    }

    pub fn borderLeft(self: Div, width: f32, color: Rgba) Div {
        const d = self.data();
        d.style.border_widths.left = width;
        d.border_color = color;
        return self;
    }

    pub fn borderRight(self: Div, width: f32, color: Rgba) Div {
        const d = self.data();
        d.style.border_widths.right = width;
        d.border_color = color;
        return self;
    }

    pub fn rounded(self: Div, radius: f32) Div {
        self.data().corner_radii = Corners.all(radius);
        return self;
    }

    pub fn roundedCorners(self: Div, radii: Corners) Div {
        self.data().corner_radii = radii;
        return self;
    }

    pub fn shadow(self: Div, spec: BoxShadow) Div {
        self.data().shadow_spec = spec;
        return self;
    }

    pub fn overflowHidden(self: Div) Div {
        self.data().style.overflow = .hidden;
        return self;
    }

    pub fn overflowScroll(self: Div) Div {
        self.data().style.overflow = .scroll;
        return self;
    }

    pub fn scrollId(self: Div, sid: u64) Div {
        self.data().scroll_id = sid;
        return self;
    }

    pub fn absolute(self: Div) Div {
        self.data().style.position = .absolute;
        return self;
    }

    pub fn relative(self: Div) Div {
        self.data().style.position = .relative;
        return self;
    }

    pub fn top(self: Div, val: f32) Div {
        self.data().style.inset_top = val;
        return self;
    }

    pub fn right(self: Div, val: f32) Div {
        self.data().style.inset_right = val;
        return self;
    }

    pub fn bottom(self: Div, val: f32) Div {
        self.data().style.inset_bottom = val;
        return self;
    }

    pub fn left(self: Div, val: f32) Div {
        self.data().style.inset_left = val;
        return self;
    }

    pub fn inset(self: Div, val: f32) Div {
        const s = &self.data().style;
        s.inset_top = val;
        s.inset_right = val;
        s.inset_bottom = val;
        s.inset_left = val;
        return self;
    }

    pub fn focusable(self: Div, focus_id: FocusId) Div {
        self.data().focus_id = focus_id;
        return self;
    }

    pub fn focusBorder(self: Div, color: Rgba) Div {
        self.data().focus_border_color = color;
        return self;
    }

    pub fn cursor(self: Div, style: CursorStyle) Div {
        self.data().cursor = style;
        return self;
    }

    pub fn opaqueHit(self: Div) Div {
        self.data().opaque_hit = true;
        return self;
    }

    /// Mark this container as a native OS window drag region (`ChromeHit.caption`).
    /// Any empty or non-interactive area inside this `Div` drags the OS window natively,
    /// while interactive children (tabs, buttons, controls) automatically return `.client`.
    pub fn windowDragRegion(self: Div) Div {
        self.data().chrome_hit = .caption;
        return self;
    }

    /// Assign an explicit OS window chrome hit-test classification to this container.
    pub fn chromeHit(self: Div, hit: ChromeHit) Div {
        self.data().chrome_hit = hit;
        return self;
    }

    pub fn onClick(self: Div, ctx: ?*anyopaque, handler: ClickHandler) Div {
        const d = self.data();
        d.on_click_ctx = ctx;
        d.on_click = handler;
        if (d.cursor == .arrow) d.cursor = .pointer;
        return self;
    }

    pub fn onMouseDown(self: Div, ctx: ?*anyopaque, handler: MouseDownHandler) Div {
        const d = self.data();
        d.on_mouse_down_ctx = ctx;
        d.on_mouse_down = handler;
        return self;
    }

    pub fn onHover(self: Div, ctx: ?*anyopaque, handler: HoverHandler) Div {
        const d = self.data();
        d.on_hover_ctx = ctx;
        d.on_hover = handler;
        return self;
    }

    pub fn onScroll(self: Div, ctx: ?*anyopaque, handler: ScrollHandler) Div {
        const d = self.data();
        d.on_scroll_ctx = ctx;
        d.on_scroll = handler;
        return self;
    }

    /// Append a single child element (intrusive O(1) link, 0 extra allocations).
    /// Guards against self-linking or duplicate insertion to prevent intrusive list cycles.
    pub fn child(self: Div, item: anytype) Div {
        const child_ptr = asElementPtr(item);
        if (child_ptr == self.el or child_ptr.linked) return self;
        child_ptr.linked = true;
        const d = self.data();
        child_ptr.next_sibling = null;
        if (d.last_child) |last| {
            last.next_sibling = child_ptr;
            d.last_child = child_ptr;
        } else {
            d.first_child = child_ptr;
            d.last_child = child_ptr;
        }
        d.child_count += 1;
        return self;
    }

    /// Append a slice of `*Element` children.
    pub fn children(self: Div, items_slice: []const *Element) Div {
        for (items_slice) |c| {
            _ = self.child(c);
        }
        return self;
    }
};

/// Styled text element supporting single-color text or multi-color runs + straight/wavy underlines.
pub const TextElement = struct {
    el: *Element,

    fn data(self: TextElement) *TextData {
        return &self.el.kind.text;
    }

    pub fn intoElement(self: TextElement) *Element {
        return self.el;
    }

    pub fn font(self: TextElement, font_id: FontId) TextElement {
        self.data().font_id = font_id;
        return self;
    }

    pub fn size(self: TextElement, px_val: f32) TextElement {
        self.data().font_size = px_val;
        return self;
    }

    pub fn color(self: TextElement, rgba: Rgba) TextElement {
        self.data().color = rgba;
        return self;
    }

    pub fn underline(self: TextElement, ul_color: ?Rgba) TextElement {
        const d = self.data();
        d.underline = true;
        d.wavy_underline = false;
        d.underline_color = ul_color;
        return self;
    }

    pub fn wavyUnderline(self: TextElement, ul_color: ?Rgba) TextElement {
        const d = self.data();
        d.underline = true;
        d.wavy_underline = true;
        d.underline_color = ul_color;
        return self;
    }

    pub fn underlineThickness(self: TextElement, px_val: f32) TextElement {
        self.data().underline_thickness = px_val;
        return self;
    }

    pub fn grow(self: TextElement) TextElement {
        self.data().style.flex_grow = 1.0;
        return self;
    }

    pub fn shrink0(self: TextElement) TextElement {
        self.data().style.flex_shrink = 0.0;
        return self;
    }

    pub fn w(self: TextElement, px_val: f32) TextElement {
        self.data().style.width = .{ .px = px_val };
        return self;
    }
};

/// O(visible rows) virtualized scrollable list capable of 100,000+ rows in < 0.5 ms.
pub const VirtualList = struct {
    el: *Element,

    fn data(self: VirtualList) *VirtualListData {
        return &self.el.kind.virtual_list;
    }

    pub fn intoElement(self: VirtualList) *Element {
        return self.el;
    }

    pub fn overscan(self: VirtualList, count: usize) VirtualList {
        self.data().overscan = count;
        return self;
    }

    pub fn scrollOffsetY(self: VirtualList, y: f32) VirtualList {
        self.data().explicit_scroll_y = y;
        return self;
    }

    pub fn grow(self: VirtualList) VirtualList {
        self.data().style.flex_grow = 1.0;
        return self;
    }

    pub fn w(self: VirtualList, px_val: f32) VirtualList {
        self.data().style.width = .{ .px = px_val };
        return self;
    }

    pub fn h(self: VirtualList, px_val: f32) VirtualList {
        self.data().style.height = .{ .px = px_val };
        return self;
    }

    pub fn wFull(self: VirtualList) VirtualList {
        self.data().style.width = .{ .percent = 100.0 };
        return self;
    }

    pub fn hFull(self: VirtualList) VirtualList {
        self.data().style.height = .{ .percent = 100.0 };
        return self;
    }

    pub fn bg(self: VirtualList, color: Rgba) VirtualList {
        self.data().background = color;
        return self;
    }

    pub fn border(self: VirtualList, width: f32, color: Rgba) VirtualList {
        const d = self.data();
        d.style.border_widths = Edges.all(width);
        d.border_color = color;
        return self;
    }

    pub fn rounded(self: VirtualList, r: f32) VirtualList {
        self.data().corner_radii = Corners.all(r);
        return self;
    }

    pub fn focusable(self: VirtualList, focus_id: FocusId) VirtualList {
        self.data().focus_id = focus_id;
        return self;
    }

    pub fn onScroll(self: VirtualList, ctx: ?*anyopaque, handler: ScrollHandler) VirtualList {
        const d = self.data();
        d.on_scroll_ctx = ctx;
        d.on_scroll = handler;
        return self;
    }
};

/// Floating z-ordered modal / command palette / backdrop overlay painted above normal flow.
pub const AnchoredOverlay = struct {
    el: *Element,

    fn data(self: AnchoredOverlay) *OverlayData {
        return &self.el.kind.overlay;
    }

    pub fn intoElement(self: AnchoredOverlay) *Element {
        return self.el;
    }

    pub fn zIndex(self: AnchoredOverlay, z: i32) AnchoredOverlay {
        const d = self.data();
        d.z_index = z;
        d.z_index_set = true;
        return self;
    }

    pub fn backdrop(self: AnchoredOverlay, color: Rgba) AnchoredOverlay {
        self.data().backdrop_color = color;
        return self;
    }

    pub fn anchor(self: AnchoredOverlay, a: OverlayAnchor) AnchoredOverlay {
        self.data().anchor = a;
        return self;
    }

    pub fn centered(self: AnchoredOverlay) AnchoredOverlay {
        self.data().anchor = .center;
        return self;
    }

    pub fn topCenter(self: AnchoredOverlay, top_offset_y: f32) AnchoredOverlay {
        self.data().anchor = .{ .top_center = top_offset_y };
        return self;
    }

    pub fn atPoint(self: AnchoredOverlay, pt: Point) AnchoredOverlay {
        self.data().anchor = .{ .point = pt };
        return self;
    }

    pub fn onBackdropClick(self: AnchoredOverlay, ctx: ?*anyopaque, handler: ClickHandler) AnchoredOverlay {
        const d = self.data();
        d.on_backdrop_click_ctx = ctx;
        d.on_backdrop_click = handler;
        return self;
    }

    pub fn child(self: AnchoredOverlay, item: anytype) AnchoredOverlay {
        const c = asElementPtr(item);
        if (c == self.el) return self;
        self.data().content = c;
        return self;
    }
};

/// Polychrome RGBA8 atlas sprite / icon element.
pub const IconElement = struct {
    el: *Element,

    fn data(self: IconElement) *IconData {
        return &self.el.kind.icon;
    }

    pub fn intoElement(self: IconElement) *Element {
        return self.el;
    }

    pub fn rounded(self: IconElement, r: f32) IconElement {
        self.data().corner_radii = Corners.all(r);
        return self;
    }

    pub fn opacity(self: IconElement, a: f32) IconElement {
        self.data().opacity = a;
        return self;
    }

    pub fn shrink0(self: IconElement) IconElement {
        self.data().style.flex_shrink = 0.0;
        return self;
    }
};

/// Custom leaf element participating in Flexbox layout with caller-supplied paint/prepaint hooks.
pub const CustomElement = struct {
    el: *Element,

    fn data(self: CustomElement) *CustomData {
        return &self.el.kind.custom;
    }

    pub fn intoElement(self: CustomElement) *Element {
        return self.el;
    }

    pub fn measure(self: CustomElement, m: layout_mod.Measure) CustomElement {
        self.data().measure = m;
        return self;
    }

    pub fn onPrepaint(self: CustomElement, prepaint_fn: CustomPrepaintFn) CustomElement {
        self.data().prepaint_fn = prepaint_fn;
        return self;
    }
};

// ---- Arena Constructors ----

pub fn div(allocator: std.mem.Allocator) !Div {
    const el = try allocator.create(Element);
    el.* = .{ .kind = .{ .div = .{} } };
    return .{ .el = el };
}

pub fn text(
    allocator: std.mem.Allocator,
    str: []const u8,
    font_id: FontId,
    font_size: f32,
    color: Rgba,
) !TextElement {
    const owned_str = if (str.len > 0) try allocator.dupe(u8, str) else "";
    const el = try allocator.create(Element);
    el.* = .{
        .kind = .{
            .text = .{
                .text = owned_str,
                .font_id = font_id,
                .font_size = font_size,
                .color = color,
            },
        },
    };
    return .{ .el = el };
}

pub fn textRuns(
    allocator: std.mem.Allocator,
    runs: []const TextRun,
    font_id: FontId,
    font_size: f32,
) !TextElement {
    const owned_runs = if (runs.len > 0) blk: {
        const copy = try allocator.alloc(TextRun, runs.len);
        for (runs, 0..) |r, i| {
            copy[i] = r;
            copy[i].text = if (r.text.len > 0) try allocator.dupe(u8, r.text) else "";
        }
        break :blk copy;
    } else &[_]TextRun{};

    const el = try allocator.create(Element);
    el.* = .{
        .kind = .{
            .text = .{
                .runs = owned_runs,
                .font_id = font_id,
                .font_size = font_size,
            },
        },
    };
    return .{ .el = el };
}

pub fn virtualList(
    allocator: std.mem.Allocator,
    scroll_id: u64,
    item_count: usize,
    item_height: f32,
    ctx: ?*anyopaque,
    render_item: RenderItemFn,
) !VirtualList {
    const el = try allocator.create(Element);
    el.* = .{
        .kind = .{
            .virtual_list = .{
                .scroll_id = scroll_id,
                .item_count = item_count,
                .item_height = item_height,
                .render_ctx = ctx,
                .render_item = render_item,
            },
        },
    };
    return .{ .el = el };
}

pub fn overlay(allocator: std.mem.Allocator) !AnchoredOverlay {
    const el = try allocator.create(Element);
    el.* = .{ .kind = .{ .overlay = .{} } };
    return .{ .el = el };
}

pub fn icon(allocator: std.mem.Allocator, tile: AtlasTile, width: f32, height: f32) !IconElement {
    const el = try allocator.create(Element);
    el.* = .{
        .kind = .{
            .icon = .{
                .style = .{
                    .width = .{ .px = width },
                    .height = .{ .px = height },
                    .flex_shrink = 0.0,
                },
                .tile = tile,
            },
        },
    };
    return .{ .el = el };
}

pub fn custom(
    allocator: std.mem.Allocator,
    style: Style,
    ctx: ?*anyopaque,
    paint_fn: CustomPaintFn,
) !CustomElement {
    const el = try allocator.create(Element);
    el.* = .{
        .kind = .{
            .custom = .{
                .style = style,
                .ctx = ctx,
                .paint_fn = paint_fn,
            },
        },
    };
    return .{ .el = el };
}

/// Lightweight zero-overhead builder helper bound to a `*FrameContext`'s per-frame arena.
/// Ideal inside `*FrameContext` callbacks (e.g. `VirtualList`'s `RenderItemFn`).
pub const Ui = struct {
    frame: *FrameContext,

    pub fn frameAllocator(self: Ui) std.mem.Allocator {
        return self.frame.frameAllocator();
    }

    pub fn frameAllocPrint(self: Ui, comptime fmt: []const u8, args: anytype) ![]const u8 {
        return self.frame.frameAllocPrint(fmt, args);
    }

    pub fn div(self: Ui) !Div {
        return Self.div(self.frame.frameAllocator());
    }

    pub fn text(self: Ui, str: []const u8, font_id: FontId, font_size: f32, color: Rgba) !TextElement {
        return Self.text(self.frame.frameAllocator(), str, font_id, font_size, color);
    }

    pub fn textRuns(self: Ui, runs: []const TextRun, font_id: FontId, font_size: f32) !TextElement {
        return Self.textRuns(self.frame.frameAllocator(), runs, font_id, font_size);
    }

    pub fn virtualList(
        self: Ui,
        scroll_id: u64,
        item_count: usize,
        item_height: f32,
        ctx: ?*anyopaque,
        render_item: RenderItemFn,
    ) !VirtualList {
        return Self.virtualList(self.frame.frameAllocator(), scroll_id, item_count, item_height, ctx, render_item);
    }

    pub fn overlay(self: Ui) !AnchoredOverlay {
        return Self.overlay(self.frame.frameAllocator());
    }

    pub fn icon(self: Ui, tile: AtlasTile, width: f32, height: f32) !IconElement {
        return Self.icon(self.frame.frameAllocator(), tile, width, height);
    }

    pub fn custom(self: Ui, style: Style, ctx: ?*anyopaque, paint_fn: CustomPaintFn) !CustomElement {
        return Self.custom(self.frame.frameAllocator(), style, ctx, paint_fn);
    }
};

pub fn ui(frame: *FrameContext) Ui {
    return .{ .frame = frame };
}

// ============================================================================
// 3-Phase GPUI Element Pipeline: layout -> prepaint -> paint
// ============================================================================

/// Phase 1: Register element subtree in `frame.layout_tree` (VirtualList adds only 1 container node).
/// Pure-metric `measureText` performs 0 atlas mutations and 0 heap allocations.
pub fn layoutElement(el: *Element, frame: *FrameContext) anyerror!layout_mod.NodeId {
    switch (el.kind) {
        .div => |*d| {
            const node_id = try frame.layout_tree.addContainer(d.style);
            el.layout_id = node_id;
            var child_opt = d.first_child;
            while (child_opt) |c| : (child_opt = c.next_sibling) {
                const child_node = try layoutElement(c, frame);
                try frame.layout_tree.appendChild(node_id, child_node);
            }
            return node_id;
        },
        .text => |*t| {
            const measured: Size = if (t.runs.len > 0) blk: {
                var total_w: f32 = 0.0;
                const metrics = frame.text_system.lineMetrics(t.font_id, t.font_size);
                var max_h: f32 = metrics.line_height;
                for (t.runs) |run| {
                    const fid = run.font_id orelse t.font_id;
                    const s = frame.text_system.measureText(run.text, fid, t.font_size);
                    total_w += s.width;
                    max_h = @max(max_h, s.height);
                }
                break :blk .{ .width = total_w, .height = max_h };
            } else frame.text_system.measureText(t.text, t.font_id, t.font_size);

            t.measured_size = measured;
            const node_id = try frame.layout_tree.addLeaf(t.style, measured);
            el.layout_id = node_id;
            return node_id;
        },
        .virtual_list => |*vl| {
            // Only 1 layout node regardless of whether item_count is 10 or 1,000,000!
            const node_id = try frame.layout_tree.addContainer(vl.style);
            el.layout_id = node_id;
            return node_id;
        },
        .overlay => {
            // Zero-impact absolute placeholder; real modal layout occurs in deferred overlay prepaint.
            const node_id = try frame.layout_tree.addContainer(.{
                .position = .absolute,
                .width = .{ .px = 0 },
                .height = .{ .px = 0 },
            });
            el.layout_id = node_id;
            return node_id;
        },
        .icon => |*ic| {
            const node_id = try frame.layout_tree.addContainer(ic.style);
            el.layout_id = node_id;
            return node_id;
        },
        .custom => |*cu| {
            const node_id = try frame.layout_tree.addNode(cu.style, cu.measure);
            el.layout_id = node_id;
            return node_id;
        },
    }
}

fn translateBounds(b: Bounds, delta: Point) Bounds {
    return .{
        .origin = b.origin.add(delta),
        .size = b.size,
    };
}

fn prepaintOverlayErased(ptr: *anyopaque, frame: *FrameContext) anyerror!void {
    const el: *Element = @ptrCast(@alignCast(ptr));
    try prepaintOverlayDeferred(el, frame, frame.viewportMask());
}

fn paintOverlayErased(ptr: *anyopaque, frame: *FrameContext) anyerror!void {
    const el: *Element = @ptrCast(@alignCast(ptr));
    try paintOverlayDeferred(el, frame, frame.viewportMask());
}

/// Phase 2: Resolve final scrolled bounds, materialize visible VirtualList rows, and register hitboxes.
pub fn prepaintElement(
    el: *Element,
    frame: *FrameContext,
    mask: ContentMask,
    scroll_translate: Point,
    z_index: i32,
) anyerror!void {
    const computed = frame.layout_tree.layout(el.layout_id);
    el.bounds = translateBounds(computed.bounds, scroll_translate);
    el.content_bounds = translateBounds(computed.content_bounds, scroll_translate);

    switch (el.kind) {
        .div => |*d| {
            if (d.style.display == .none) return;

            const is_scrollable = (d.style.overflow == .scroll);
            const eff_scroll_id: u64 = d.scroll_id orelse
                (if (d.element_id != 0) d.element_id else (AUTO_SCROLL_ID_BIT | @as(u64, @intFromEnum(el.layout_id))));

            const interactive = (d.on_click != null) or
                (d.on_mouse_down != null) or
                (d.on_hover != null) or
                (d.on_scroll != null) or
                (d.focus_id != .none) or
                d.opaque_hit or
                (d.chrome_hit != .client) or
                is_scrollable or
                (d.hover_background != null) or
                (d.element_id != 0);

            if (interactive) {
                el.hitbox_id = try frame.registerHitbox(.{
                    .element_id = d.element_id,
                    .bounds = el.bounds,
                    .clip_bounds = mask.bounds,
                    .z_index = z_index,
                    .opaque_hit = d.opaque_hit,
                    .chrome_hit = d.chrome_hit,
                    .cursor = d.cursor,
                    .focus_id = d.focus_id,
                    .on_click_ctx = d.on_click_ctx,
                    .on_click = d.on_click,
                    .on_mouse_down_ctx = d.on_mouse_down_ctx,
                    .on_mouse_down = d.on_mouse_down,
                    .on_hover_ctx = d.on_hover_ctx,
                    .on_hover = d.on_hover,
                    .scrollable = is_scrollable,
                    .scroll_id = if (is_scrollable) eff_scroll_id else 0,
                    .scroll_content_size = computed.content_size,
                    .scroll_viewport_size = el.content_bounds.size,
                    .on_scroll_ctx = d.on_scroll_ctx,
                    .on_scroll = d.on_scroll,
                });
            }

            const child_mask = if (d.style.overflow == .hidden or d.style.overflow == .scroll)
                mask.intersect(el.content_bounds)
            else
                mask;

            var child_translate = scroll_translate;
            if (is_scrollable) {
                const max_x = @max(0.0, computed.content_size.width - el.content_bounds.size.width);
                const max_y = @max(0.0, computed.content_size.height - el.content_bounds.size.height);
                const raw_off = frame.scrollOffset(eff_scroll_id);
                const clamped_x = std.math.clamp(types.sanitizeNonNeg(raw_off.x), 0.0, max_x);
                const clamped_y = std.math.clamp(types.sanitizeNonNeg(raw_off.y), 0.0, max_y);
                child_translate = child_translate.sub(.{ .x = clamped_x, .y = clamped_y });
            }

            var child_opt = d.first_child;
            while (child_opt) |c| : (child_opt = c.next_sibling) {
                try prepaintElement(c, frame, child_mask, child_translate, z_index);
            }
        },

        .text => {},

        .virtual_list => |*vl| {
            vl.first_visible_el = null;
            vl.last_visible_el = null;

            const safe_row_h = std.math.clamp(types.sanitizeNonNeg(vl.item_height), 1.0, layout_mod.MAX_DIMENSION);
            const raw_total_h = @as(f32, @floatFromInt(vl.item_count)) * safe_row_h;
            const total_h: f32 = if (std.math.isFinite(raw_total_h)) @min(raw_total_h, 1.0e15) else 1.0e15;
            const view_h = el.content_bounds.size.height;
            const max_scroll_y = @max(0.0, total_h - view_h);

            const raw_scroll_y = vl.explicit_scroll_y orelse frame.scrollOffset(vl.scroll_id).y;
            const scroll_y = std.math.clamp(types.sanitizeNonNeg(raw_scroll_y), 0.0, max_scroll_y);

            el.hitbox_id = try frame.registerHitbox(.{
                .element_id = 0,
                .bounds = el.bounds,
                .clip_bounds = mask.bounds,
                .z_index = z_index,
                .focus_id = vl.focus_id,
                .scrollable = true,
                .scroll_id = vl.scroll_id,
                .scroll_content_size = .{ .width = el.content_bounds.size.width, .height = total_h },
                .scroll_viewport_size = el.content_bounds.size,
                .on_scroll_ctx = vl.on_scroll_ctx,
                .on_scroll = vl.on_scroll,
            });

            const child_mask = mask.intersect(el.content_bounds);
            if (vl.item_count == 0 or child_mask.bounds.isEmpty() or view_h <= 0.0) {
                vl.stats = .{
                    .total_items = vl.item_count,
                    .scroll_offset_y = scroll_y,
                    .total_content_height = total_h,
                };
                frame.last_virtual_list_stats = vl.stats;
                return;
            }

            const first_raw_f = @floor(scroll_y / safe_row_h);
            const count_f: f32 = @floatFromInt(vl.item_count);
            const first_raw: usize = if (!std.math.isFinite(first_raw_f) or first_raw_f <= 0.0)
                0
            else if (first_raw_f >= count_f)
                vl.item_count
            else
                @intFromFloat(first_raw_f);

            const vis_f = @ceil((scroll_y + view_h) / safe_row_h) - first_raw_f;
            const visible_rows: usize = if (!std.math.isFinite(vis_f) or vis_f <= 0.0)
                0
            else if (vis_f >= 4096.0)
                4096
            else
                @intFromFloat(vis_f);

            const start_idx = first_raw;
            const end_idx = @min(vl.item_count, first_raw +| visible_rows +| vl.overscan);

            var row_idx = start_idx;
            while (row_idx < end_idx) : (row_idx += 1) {
                const row_el = try vl.render_item(vl.render_ctx, row_idx, frame);
                row_el.next_sibling = null;

                const row_node = try layoutElement(row_el, frame);
                const row_y = el.content_bounds.origin.y + (@as(f32, @floatFromInt(row_idx)) * safe_row_h - scroll_y);
                frame.layout_tree.computeAt(
                    row_node,
                    .{ .x = el.content_bounds.origin.x, .y = row_y },
                    .{ .width = el.content_bounds.size.width, .height = safe_row_h },
                );

                try prepaintElement(row_el, frame, child_mask, Point.zero, z_index);

                if (vl.last_visible_el) |last| {
                    last.next_sibling = row_el;
                    vl.last_visible_el = row_el;
                } else {
                    vl.first_visible_el = row_el;
                    vl.last_visible_el = row_el;
                }
            }

            vl.stats = .{
                .total_items = vl.item_count,
                .first_visible = start_idx,
                .end_visible = end_idx,
                .rendered_items = end_idx - start_idx,
                .scroll_offset_y = scroll_y,
                .total_content_height = total_h,
            };
            frame.last_virtual_list_stats = vl.stats;
        },

        .overlay => |*ov| {
            // Defer prepaint & paint so overlays always float above all normal panes & clips.
            if (frame.deferred_overlays.items.len >= frame_mod.MAX_DEFERRED_OVERLAYS) return;
            if (!ov.z_index_set and z_index > ov.z_index) {
                ov.z_index = z_index;
            }
            if (try frame.pushDeferredOverlay(.{
                .ptr = el,
                .z_index = ov.z_index,
                .prepaint_fn = prepaintOverlayErased,
                .paint_fn = paintOverlayErased,
            })) |seq| {
                ov.deferred_seq = seq;
            }
        },

        .icon => {},

        .custom => |*cu| {
            if (cu.prepaint_fn) |pf| {
                try pf(cu.ctx, el.bounds, mask, frame);
            }
        },
    }
}

/// Prepaint a deferred floating `AnchoredOverlay` against the full viewport.
pub fn prepaintOverlayDeferred(el: *Element, frame: *FrameContext, vp_mask: ContentMask) anyerror!void {
    const ov = &el.kind.overlay;
    ov.prepaint_order = frame.next_hitbox_order;
    el.bounds = vp_mask.bounds;
    el.content_bounds = vp_mask.bounds;

    // Backdrop, card shield, and modal content all share `ov.z_index` and stack strictly
    // by monotonic painter `order`, eliminating z-band collisions between stacked overlays
    // (e.g. z=100 vs z=101) and preventing integer overflow on `zIndex(maxInt(i32))`.
    el.hitbox_id = try frame.registerHitbox(.{
        .bounds = vp_mask.bounds,
        .clip_bounds = vp_mask.bounds,
        .z_index = ov.z_index,
        .opaque_hit = true,
        .on_click_ctx = ov.on_backdrop_click_ctx,
        .on_click = ov.on_backdrop_click,
    });

    if (ov.content) |content| {
        const content_node = try layoutElement(content, frame);
        const vp = vp_mask.bounds.size;
        const measured = frame.layout_tree.measureSubtree(content_node, vp.width, vp.height);
        const w = @min(vp.width, @max(measured.width, 0.0));
        const h = @min(vp.height, @max(measured.height, 0.0));

        const origin: Point = switch (ov.anchor) {
            .center => .{
                .x = @max(0.0, (vp.width - w) * 0.5),
                .y = @max(0.0, (vp.height - h) * 0.5),
            },
            .top_center => |top_y| .{
                .x = @max(0.0, (vp.width - w) * 0.5),
                .y = std.math.clamp(types.sanitizeNonNeg(top_y), 0.0, @max(0.0, vp.height - h)),
            },
            .point => |pt| .{
                .x = std.math.clamp(types.sanitizeNonNeg(pt.x), 0.0, @max(0.0, vp.width - w)),
                .y = std.math.clamp(types.sanitizeNonNeg(pt.y), 0.0, @max(0.0, vp.height - h)),
            },
            .fullscreen => Point.zero,
        };

        const final_size: Size = switch (ov.anchor) {
            .fullscreen => vp,
            else => .{ .width = w, .height = h },
        };

        frame.layout_tree.computeAt(content_node, origin, final_size);
        ov.resolved_content_bounds = Bounds.init(origin.x, origin.y, final_size.width, final_size.height);

        // Register an opaque hit shield beneath the modal card so clicks on card padding don't trigger backdrop dismiss.
        _ = try frame.registerHitbox(.{
            .bounds = ov.resolved_content_bounds,
            .clip_bounds = vp_mask.bounds,
            .z_index = ov.z_index,
            .opaque_hit = true,
        });

        try prepaintElement(content, frame, vp_mask, Point.zero, ov.z_index);
    }
}

/// Phase 3: Emit flat 6-primitive GPU scene commands in strict painter order.
pub fn paintElement(el: *Element, frame: *FrameContext, mask: ContentMask) anyerror!void {
    if (mask.bounds.isEmpty()) return;

    switch (el.kind) {
        .div => |*d| {
            if (d.style.display == .none) return;

            if (d.shadow_spec) |s| {
                const spread = types.sanitizeFloat(s.spread_radius, 0.0);
                const off_x = types.sanitizeFloat(s.offset.x, 0.0);
                const off_y = types.sanitizeFloat(s.offset.y, 0.0);
                const blur = types.sanitizeNonNeg(s.blur_radius);
                const dilated = el.bounds.dilate(spread);
                const sh_bounds = Bounds.init(
                    dilated.origin.x + off_x,
                    dilated.origin.y + off_y,
                    dilated.size.width,
                    dilated.size.height,
                );
                try frame.scene.insertShadow(.{
                    .bounds = sh_bounds,
                    .content_mask = mask,
                    .corner_radii = d.corner_radii,
                    .blur_radius = blur,
                    .color = s.color,
                });
            }

            const hovered = (d.hover_background != null) and
                (el.hitbox_id != .none and frame.isHitboxHovered(el.hitbox_id));
            const bg_color = if (hovered and d.hover_background != null)
                d.hover_background.?
            else
                d.background;

            const border_col = if (d.focus_id != .none and d.focus_border_color != null and frame.isFocused(d.focus_id))
                d.focus_border_color.?
            else
                d.border_color;

            if (bg_color.isVisible() or border_col.isVisible()) {
                try frame.scene.insertQuad(.{
                    .bounds = el.bounds,
                    .content_mask = mask,
                    .corner_radii = d.corner_radii,
                    .background = bg_color,
                    .background_end = d.background_end,
                    .has_gradient = d.has_gradient and !(hovered and d.hover_background != null),
                    .border_widths = d.style.border_widths,
                    .border_color = border_col,
                });
            }

            const child_mask = if (d.style.overflow == .hidden or d.style.overflow == .scroll)
                mask.intersect(el.content_bounds)
            else
                mask;

            if (!child_mask.bounds.isEmpty()) {
                var child_opt = d.first_child;
                while (child_opt) |c| : (child_opt = c.next_sibling) {
                    try paintElement(c, frame, child_mask);
                }
            }
        },

        .text => |*t| {
            if (el.bounds.isEmpty()) return;
            if (t.runs.len > 0) {
                _ = try frame.text_system.paintRunsScaled(
                    &frame.scene,
                    el.bounds.origin,
                    mask,
                    t.runs,
                    t.font_id,
                    t.font_size,
                    frame.scale_factor,
                );
            } else if (t.text.len > 0) {
                const painted = try frame.text_system.paintLineScaled(
                    &frame.scene,
                    el.bounds.origin,
                    mask,
                    t.text,
                    t.font_id,
                    t.font_size,
                    t.color,
                    frame.scale_factor,
                );
                if (t.underline or t.wavy_underline) {
                    const ul_h: f32 = if (t.wavy_underline) @max(3.0, t.underline_thickness * 2.0) else @max(1.0, t.underline_thickness);
                    const ul_y = el.bounds.origin.y + @max(0.0, painted.height - ul_h);
                    try frame.scene.insertUnderline(.{
                        .bounds = Bounds.init(el.bounds.origin.x, ul_y, painted.width, ul_h),
                        .content_mask = mask,
                        .thickness = t.underline_thickness,
                        .color = t.underline_color orelse t.color,
                        .wavy = t.wavy_underline,
                    });
                }
            }
        },

        .virtual_list => |*vl| {
            if (vl.background.isVisible() or vl.border_color.isVisible()) {
                try frame.scene.insertQuad(.{
                    .bounds = el.bounds,
                    .content_mask = mask,
                    .corner_radii = vl.corner_radii,
                    .background = vl.background,
                    .border_widths = vl.style.border_widths,
                    .border_color = vl.border_color,
                });
            }

            const child_mask = mask.intersect(el.content_bounds);
            if (!child_mask.bounds.isEmpty()) {
                var row_opt = vl.first_visible_el;
                while (row_opt) |row_el| : (row_opt = row_el.next_sibling) {
                    try paintElement(row_el, frame, child_mask);
                }
            }
        },

        .overlay => {
            // Painted in deferred overlay pass after all normal flow elements.
        },

        .icon => |*ic| {
            if (el.bounds.isEmpty()) return;
            try frame.scene.insertPolychromeSprite(.{
                .bounds = el.bounds,
                .content_mask = mask,
                .tile = ic.tile,
                .corner_radii = ic.corner_radii,
                .opacity = ic.opacity,
            });
        },

        .custom => |*cu| {
            if (el.bounds.isEmpty()) return;
            try cu.paint_fn(cu.ctx, el.bounds, mask, frame);
        },
    }
}

/// Paint a deferred floating `AnchoredOverlay` on top of the entire window scene.
pub fn paintOverlayDeferred(el: *Element, frame: *FrameContext, vp_mask: ContentMask) anyerror!void {
    const ov = &el.kind.overlay;
    if (ov.backdrop_color.isVisible()) {
        try frame.scene.insertQuad(.{
            .bounds = vp_mask.bounds,
            .content_mask = vp_mask,
            .background = ov.backdrop_color,
        });
    }
    if (ov.content) |content| {
        try paintElement(content, frame, vp_mask);
    }
}

test "element builders emit all 6 primitives and chrome drag regions purely via FrameContext" {
    var entities = frame_mod.EntityStore.init(std.testing.allocator);
    defer entities.deinit();
    var focus = frame_mod.FocusTree.init(std.testing.allocator);
    defer focus.deinit();
    var ts = try text_mod.TextSystem.init(std.testing.allocator);
    defer ts.deinit();

    var frame = try FrameContext.init(
        std.testing.allocator,
        .{ .width = 640, .height = 480 },
        1.0,
        &entities,
        &focus,
        &ts,
    );
    defer frame.deinit();

    const CustomCtx = struct {
        painted: bool = false,
        fn onBtnClick(_: ?*anyopaque, _: ClickEvent, _: *FrameContext) void {}
        fn paint(raw: ?*anyopaque, b: Bounds, mask: ContentMask, f: *FrameContext) !void {
            const self: *@This() = @ptrCast(@alignCast(raw.?));
            self.painted = true;
            const verts = [_]scene_mod.PathVertex{
                .{ .x = b.origin.x, .y = b.origin.y },
                .{ .x = b.right(), .y = b.origin.y },
                .{ .x = b.origin.x, .y = b.bottom() },
            };
            try f.scene.insertPath(b, mask, Rgba.fromHex(0x98C379), &verts);
        }
    };

    var cctx = CustomCtx{};
    const dummy_tile = AtlasTile{ .atlas = .polychrome, .width = 16, .height = 16 };

    // Pass 1: Layout-only verification that measureText performs ZERO atlas mutations!
    frame.beginFrame();
    const u = ui(&frame);
    const runs = [_]TextRun{
        .{ .text = "fn ", .color = Rgba.fromHex(0xC678DD) },
        .{ .text = "main", .color = Rgba.fromHex(0x61AFEF), .wavy_underline = true, .underline_color = Rgba.fromHex(0xE06C75) },
    };

    const top_bar = (try u.div())
        .flexRow()
        .h(40)
        .wFull()
        .itemsCenter()
        .justifyBetween()
        .bg(Rgba.fromHex(0x1B2028))
        .windowDragRegion()
        .child(try u.text("Brand", .sans_bold, 13, Rgba.white))
        .child((try u.div())
        .id(10)
        .w(80)
        .h(28)
        .bg(Rgba.fromHex(0x232A35))
        .onClick(&cctx, CustomCtx.onBtnClick));

    const card = (try u.div())
        .w(280)
        .h(120)
        .p(12)
        .bg(Rgba.fromHex(0x1B2028))
        .rounded(8)
        .shadow(.{})
        .child(try u.text("Palette", .sans_bold, 14, Rgba.white));

    const root = (try u.div())
        .flexCol()
        .wFull()
        .hFull()
        .gap(8)
        .bgGradient(Rgba.fromHex(0x14171D), Rgba.fromHex(0x1B2028))
        .child(top_bar)
        .child((try u.div())
        .flexRow()
        .gap(8)
        .itemsCenter()
        .child((try u.icon(dummy_tile, 16, 16)).rounded(4))
        .child((try u.text("Diagnostic", .mono, 13, Rgba.white)).wavyUnderline(Rgba.fromHex(0xE5C07B))))
        .child(try u.textRuns(&runs, .mono, 13))
        .child(try u.custom(.{ .width = .{ .px = 40 }, .height = .{ .px = 40 } }, &cctx, CustomCtx.paint))
        .child((try u.overlay()).topCenter(48).child(card))
        .intoElement();

    const vp_mask = frame.viewportMask();
    const root_node = try layoutElement(root, &frame);
    frame.layout_tree.compute(root_node, frame.viewport_size);
    // Pure layout measurement must not touch monochrome atlas at all!
    try std.testing.expectEqual(@as(usize, 0), ts.atlas.stats().mono_glyph_count);

    try prepaintElement(root, &frame, vp_mask, Point.zero, 0);
    // Before deferred modal overlay is prepainted, top_bar drag region works cleanly:
    frame.sortHitboxes();
    try std.testing.expectEqual(ChromeHit.caption, frame.hitTestChrome(.{ .x = 200, .y = 20 }));
    try std.testing.expectEqual(ChromeHit.client, frame.hitTestChrome(.{ .x = 600, .y = 20 }));

    // After deferred modal overlay prepaint, modal blocks dragging through the backdrop:
    try frame.prepaintDeferredOverlays();
    frame.sortHitboxes();
    try std.testing.expectEqual(ChromeHit.client, frame.hitTestChrome(.{ .x = 200, .y = 20 }));

    try paintElement(root, &frame, vp_mask);
    try frame.paintDeferredOverlays();
    try frame.scene.finish();
    frame.endFrame();

    try std.testing.expect(cctx.painted);
    const st = frame.scene.stats();
    try std.testing.expect(st.quads >= 4);
    try std.testing.expect(st.shadows >= 1);
    try std.testing.expect(st.monochrome_sprites > 0);
    try std.testing.expect(st.polychrome_sprites == 1);
    try std.testing.expect(st.underlines >= 1);
    try std.testing.expect(st.paths == 1);
}
