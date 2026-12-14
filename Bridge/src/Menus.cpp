// Menus.cpp: menus, a window's menu bar and its shortcuts, context menus and
// pop-up menus.
//
// A menu is the bridge's own record of its items (Menu). WinUI shows it in
// one of two places: a MenuFlyout, made afresh for each pop-up or context
// menu; or a window's MenuBar, which sits above the root element in a grid
// that becomes the window's content once the window has a menu bar. Each
// place shows a menu through a MenuView, which keeps the XAML items in step
// with the record: wsu_menu_set_items brings every view of the menu up to
// date, and wsu_menu_update_item changes the one item in each. An open menu
// shows changes to its items at once. A view keeps each XAML item that can
// still show an item of the record, in order (`rebuild`), so that what the
// user sees, points at or has open stays; it takes the others out, and a
// submenu one of them has open closes with it (WinUI would leave it on
// screen, cut off: a click in it would reach nothing, and it would stay when
// its menu closed). WinUI makes every item of a menu again when its items
// change while it opens, which closes and opens it and its submenus.
//
// Opening and closing are reported as the headless platform reports them
// (Sources/WSUPlatform/Headless/HeadlessMenu.swift):
//   * A pop-up's menu opens when it is shown: wsu_menu_popup calls
//     `will_open` before showing it. It closes when its flyout closes.
//   * A submenu, and a menu of the menu bar, opens when WinUI loads its items
//     into a menu on screen. Its first XAML item is a collapsed separator,
//     the sentinel, whose Loaded and Unloaded say when.
//   * When a flyout closes, its open submenus close first, innermost first.
//   * A submenu open in an item that new items take away or replace closes,
//     innermost first, on a later turn than the call that set them.
//   * Choosing an item flips a toggle's state and calls `chosen`, before
//     the menus close.
// A separator with a title is a section header: WinUI has no such item, so
// it is a menu item that cannot be chosen, its title in the secondary text
// colour and semibold. A destructive item's title is in the critical colour,
// through the item's own theme resources (lightweight styling).
// Shortcuts are only shown (KeyboardAcceleratorTextOverride). The bridge
// matches them itself, in the root's key preview (Input.cpp), after the
// window's key preview and before the focused control.
#include "pch.h"
#include "Controls.h"

using namespace winrt;

namespace wsu {

namespace {

namespace wfc = winrt::Windows::Foundation::Collections;
namespace muxcp = winrt::Microsoft::UI::Xaml::Controls::Primitives;

struct MenuView;
struct MenuHost;

struct MenuItemSpec
{
    std::wstring title;
    bool separator = false;
    bool enabled = true;
    WSUMenuItemState state = WSUMenuItemStateOff;
    bool toggle = false;
    uint32_t key = 0;
    uint32_t modifiers = 0;
    Ref<Image> image;
    Ref<Object> submenu;
    uint64_t tag = 0;
    std::wstring tooltip;
    /// Drawn in the critical colour (wsu_menu_set_item_destructive), until
    /// the item is replaced.
    bool destructive = false;
};

} // namespace

struct Menu : Object
{
    static constexpr ObjectType object_type = ObjectType::Menu;
    Menu() : Object(ObjectType::Menu) {}

    std::wstring title;
    WSUMenuCallbacks callbacks{};
    std::vector<MenuItemSpec> items;
    /// Where the menu is shown now.
    std::vector<MenuView *> views;
};

namespace {

Menu *as_menu(Object *object) noexcept
{
    return object && object->type == ObjectType::Menu ? static_cast<Menu *>(object) : nullptr;
}

Menu *submenu_of(MenuItemSpec const &spec) noexcept
{
    return as_menu(spec.submenu.get());
}

// MARK: Shortcut text

std::wstring key_name(uint32_t key)
{
    if ((key >= '0' && key <= '9') || (key >= 'A' && key <= 'Z')) return std::wstring(1, static_cast<wchar_t>(key));
    if (key >= VK_F1 && key <= VK_F24) return L"F" + std::to_wstring(key - VK_F1 + 1);
    switch (key)
    {
    case VK_DELETE: return L"Del";
    case VK_BACK: return L"Backspace";
    case VK_RETURN: return L"Enter";
    case VK_ESCAPE: return L"Esc";
    case VK_TAB: return L"Tab";
    case VK_SPACE: return L"Space";
    case VK_LEFT: return L"Left";
    case VK_RIGHT: return L"Right";
    case VK_UP: return L"Up";
    case VK_DOWN: return L"Down";
    case VK_HOME: return L"Home";
    case VK_END: return L"End";
    case VK_PRIOR: return L"PgUp";
    case VK_NEXT: return L"PgDn";
    case VK_INSERT: return L"Ins";
    case VK_ADD:
    case VK_OEM_PLUS: return L"+";
    case VK_SUBTRACT:
    case VK_OEM_MINUS: return L"-";
    default: break;
    }
    // Punctuation: what the key types on this keyboard.
    const UINT character = MapVirtualKeyW(key, MAPVK_VK_TO_CHAR) & 0x7FFFFFFF;
    if (character) return std::wstring(1, static_cast<wchar_t>(towupper(static_cast<wint_t>(character))));
    wchar_t name[64] = {};
    const LONG scan = static_cast<LONG>(MapVirtualKeyW(key, MAPVK_VK_TO_VSC)) << 16;
    if (GetKeyNameTextW(scan, name, static_cast<int>(std::size(name))) > 0) return name;
    return {};
}

/// As Windows writes shortcuts: "Ctrl+Shift+S".
std::wstring shortcut_text(uint32_t key, uint32_t modifiers)
{
    if (!key) return {};
    std::wstring text;
    if (modifiers & WSUModifierControl) text += L"Ctrl+";
    if (modifiers & WSUModifierAlt) text += L"Alt+";
    if (modifiers & WSUModifierShift) text += L"Shift+";
    if (modifiers & WSUModifierWindows) text += L"Win+";
    return text + key_name(key);
}

// MARK: Views

enum class ItemKind { Separator, Header, Plain, Toggle, Submenu, BarMenu, Skipped };

ItemKind kind_of(MenuItemSpec const &spec, bool in_bar)
{
    if (in_bar) return spec.separator || !submenu_of(spec) ? ItemKind::Skipped : ItemKind::BarMenu;
    if (spec.separator) return spec.title.empty() ? ItemKind::Separator : ItemKind::Header;
    if (submenu_of(spec)) return ItemKind::Submenu;
    if (spec.toggle || spec.state != WSUMenuItemStateOff) return ItemKind::Toggle;
    return ItemKind::Plain;
}

/// One showing of a menu tree: a flyout, or a window's menu bar.
struct MenuHost : std::enable_shared_from_this<MenuHost>
{
    muxc::MenuFlyout flyout{nullptr};
    muxc::MenuBar bar{nullptr};
    std::shared_ptr<MenuView> root;
    /// Template images in the menu are drawn in the theme's text colour.
    bool dark = false;
    /// A pop-up: an item was chosen; the flyout has closed.
    bool chosen = false;
    bool finished = false;
    ModalLoop *modal = nullptr;
};

/// Pop-ups showing now. Each stays here until its flyout has closed.
std::vector<std::shared_ptr<MenuHost>> &g_popups = *new std::vector<std::shared_ptr<MenuHost>>();

/// A menu shown in one place: the items of a flyout, of a submenu, of one
/// of the menu bar's menus, or the menu bar's own menus.
struct MenuView : std::enable_shared_from_this<MenuView>
{
    MenuView(Menu *menu, MenuHost *host, MenuView *parent) : menu(menu), host(host), parent(parent)
    {
        menu->views.push_back(this);
    }
    ~MenuView()
    {
        auto &views = menu->views;
        views.erase(std::remove(views.begin(), views.end(), this), views.end());
    }

    Ref<Menu> menu;
    MenuHost *host;
    MenuView *parent;
    /// Where the items go; or, for the menu bar itself, `bar`.
    wfc::IVector<muxc::MenuFlyoutItemBase> target{nullptr};
    muxc::MenuBar bar{nullptr};
    /// The first item of a submenu or a menu bar menu, which tells when the
    /// menu opens and closes.
    muxc::MenuFlyoutSeparator sentinel{nullptr};

    struct Entry
    {
        ItemKind kind = ItemKind::Skipped;
        muxc::MenuFlyoutItemBase item{nullptr};
        muxc::MenuBarItem bar_item{nullptr};
        std::shared_ptr<MenuView> sub;
    };
    /// Parallel to the menu's items.
    std::vector<Entry> entries;
    bool open = false;
};

void view_open(MenuView *view)
{
    if (view->open) return;
    view->open = true;
    Ref<Menu> keep(view->menu.get());
    auto &callbacks = view->menu->callbacks;
    if (callbacks.will_open) callbacks.will_open(callbacks.context);
}

/// Closes the view's open submenus, innermost first, then the view.
void view_close(MenuView *view)
{
    if (!view->open) return;
    auto self = view->shared_from_this();
    for (auto const &entry : std::vector<MenuView::Entry>(view->entries))
        if (entry.sub && entry.sub->open) view_close(entry.sub.get());
    view->open = false;
    Ref<Menu> keep(view->menu.get());
    auto &callbacks = view->menu->callbacks;
    if (callbacks.closed) callbacks.closed(callbacks.context);
}

/// Marks the view and its open submenus closed, innermost first, gathering
/// their menus in that order.
void mark_closed(MenuView *view, std::vector<Ref<Menu>> &closing)
{
    if (!view->open) return;
    for (auto const &entry : view->entries)
        if (entry.sub) mark_closed(entry.sub.get(), closing);
    view->open = false;
    closing.emplace_back(view->menu.get());
}

/// As `view_close`, for a view dropped while its owner sets items: the
/// menus hear `closed` on a later turn, so that no `closed` runs inside
/// that call.
void view_close_later(MenuView *view)
{
    std::vector<Ref<Menu>> closing;
    mark_closed(view, closing);
    if (closing.empty()) return;
    post_to_ui([closing = std::move(closing)] {
        for (auto const &menu : closing)
        {
            // Read now: the owner may have replaced or cleared them since.
            auto &callbacks = menu->callbacks;
            if (callbacks.closed) guarded_void("menu closed", [&] { callbacks.closed(callbacks.context); });
        }
    });
}

/// Closes what an item shows open, a submenu or a menu of the menu bar, as
/// the user's Escape would: through the item's own automation peer, since
/// neither item has a call for it.
void collapse_item(mux::UIElement const &item)
{
    auto peer = muxap::FrameworkElementAutomationPeer::CreatePeerForElement(item);
    if (auto pattern = peer ? peer.GetPattern(muxap::PatternInterface::ExpandCollapse) : nullptr)
        pattern.as<muxapr::IExpandCollapseProvider>().Collapse();
}

/// Before an entry is dropped: closes the submenu or menu of the menu bar
/// it shows open, on screen and for its owner. WinUI leaves the submenu of
/// an item taken out of its menu on screen.
void close_dropped(MenuView::Entry const &entry)
{
    if (!entry.sub || !entry.sub->open) return;
    try
    {
        collapse_item(entry.bar_item ? mux::UIElement(entry.bar_item) : entry.item.as<mux::UIElement>());
    }
    catch (...)
    {
        // Its owner still hears it closed; the items go on being set.
    }
    view_close_later(entry.sub.get());
}

void item_chosen(std::shared_ptr<MenuView> const &view, mux::DependencyObject const &sender);

std::shared_ptr<MenuView> make_view(Menu *menu, MenuHost *host, MenuView *parent,
                                    wfc::IVector<muxc::MenuFlyoutItemBase> const &target, bool with_sentinel);
void rebuild(MenuView *view);

muxc::IconElement make_icon(Image *image, bool dark)
{
    if (!image) return nullptr;
    const WSUColor tint = dark ? WSUColor{1, 1, 1, 1} : WSUColor{0, 0, 0, 0.9f};
    muxc::ImageIcon icon;
    icon.Source(image_source(*image, tint, false, 0, 0));
    icon.Width(16);
    icon.Height(16);
    return icon;
}

wf::IInspectable app_resource(const wchar_t *key)
{
    try
    {
        return mux::Application::Current().Resources().Lookup(box_value(key));
    }
    catch (...)
    {
        return nullptr;
    }
}

/// The title in the critical colour, in every state of the item, or as
/// the item's style draws it.
void apply_destructive(muxc::Control const &item, bool destructive)
{
    auto resources = item.Resources();
    static const wchar_t *const keys[] = {
        L"MenuFlyoutItemForeground", L"MenuFlyoutItemForegroundPointerOver", L"MenuFlyoutItemForegroundPressed",
        L"ToggleMenuFlyoutItemForeground", L"ToggleMenuFlyoutItemForegroundPointerOver",
        L"ToggleMenuFlyoutItemForegroundPressed", L"MenuFlyoutSubItemForeground", L"MenuFlyoutSubItemForegroundPointerOver",
        L"MenuFlyoutSubItemForegroundPressed", L"MenuFlyoutSubItemForegroundSubMenuOpened"};
    const bool was = item.ReadLocalValue(muxc::Control::ForegroundProperty()) != mux::DependencyProperty::UnsetValue();
    if (destructive == was) return;
    if (destructive)
    {
        auto critical = app_resource(L"SystemFillColorCriticalBrush");
        if (!critical) return;
        for (auto key : keys) resources.Insert(box_value(key), critical);
        item.Foreground(critical.as<muxm::Brush>());
    }
    else
    {
        for (auto key : keys)
            if (resources.HasKey(box_value(key))) resources.Remove(box_value(key));
        item.ClearValue(muxc::Control::ForegroundProperty());
    }
    // An item on screen reads its resources again.
    if (item.IsLoaded()) reread_theme_resources(item);
}

/// Sets what an item shows from its record.
void apply_spec(MenuView::Entry &entry, MenuItemSpec const &spec, bool dark)
{
    if (entry.bar_item)
    {
        entry.bar_item.Title(spec.title);
        entry.bar_item.IsEnabled(spec.enabled);
        return;
    }
    if (!entry.item || entry.kind == ItemKind::Separator) return;
    if (entry.kind == ItemKind::Header)
    {
        auto header = entry.item.as<muxc::MenuFlyoutItem>();
        header.Text(spec.title);
        return;
    }
    entry.item.IsEnabled(spec.enabled);
    apply_destructive(entry.item, spec.destructive);
    if (spec.tooltip.empty()) muxc::ToolTipService::SetToolTip(entry.item, nullptr);
    else muxc::ToolTipService::SetToolTip(entry.item, box_value(hstring(spec.tooltip)));
    if (auto sub = entry.item.try_as<muxc::MenuFlyoutSubItem>())
    {
        sub.Text(spec.title);
        sub.Icon(make_icon(spec.image.get(), dark));
        return;
    }
    auto item = entry.item.as<muxc::MenuFlyoutItem>();
    item.Text(spec.title);
    item.Icon(make_icon(spec.image.get(), dark));
    item.KeyboardAcceleratorTextOverride(shortcut_text(spec.key, spec.modifiers));
    if (auto toggle = item.try_as<muxc::ToggleMenuFlyoutItem>()) toggle.IsChecked(spec.state == WSUMenuItemStateOn);
}

MenuView::Entry make_entry(MenuView *view, size_t index)
{
    auto const &spec = view->menu->items[index];
    MenuView::Entry entry;
    entry.kind = kind_of(spec, static_cast<bool>(view->bar));
    std::weak_ptr<MenuView> weak = view->shared_from_this();
    switch (entry.kind)
    {
    case ItemKind::Skipped:
        return entry;
    case ItemKind::Separator:
        entry.item = muxc::MenuFlyoutSeparator();
        return entry;
    case ItemKind::Header: {
        // A title over the items that follow, which cannot be chosen: not
        // dimmed as a disabled item is, but in the secondary text colour.
        muxc::MenuFlyoutItem header;
        header.IsEnabled(false);
        header.IsTabStop(false);
        header.FontWeight(winrt::Windows::UI::Text::FontWeight{600});
        if (auto secondary = app_resource(L"TextFillColorSecondaryBrush"))
            header.Resources().Insert(box_value(L"MenuFlyoutItemForegroundDisabled"), secondary);
        muxa::AutomationProperties::SetHeadingLevel(header, muxap::AutomationHeadingLevel::Level1);
        entry.item = header;
        break;
    }
    case ItemKind::BarMenu: {
        muxc::MenuBarItem bar_item;
        entry.bar_item = bar_item;
        entry.sub = make_view(submenu_of(spec), view->host, view, bar_item.Items(), true);
        break;
    }
    case ItemKind::Submenu: {
        muxc::MenuFlyoutSubItem sub;
        entry.item = sub;
        entry.sub = make_view(submenu_of(spec), view->host, view, sub.Items(), true);
        break;
    }
    case ItemKind::Plain:
    case ItemKind::Toggle: {
        muxc::MenuFlyoutItem item = entry.kind == ItemKind::Toggle ? muxc::ToggleMenuFlyoutItem() : muxc::MenuFlyoutItem();
        item.Click([weak](wf::IInspectable const &sender, mux::RoutedEventArgs const &) {
            if (auto v = weak.lock())
                guarded_void("menu item chosen", [&] { item_chosen(v, sender.as<mux::DependencyObject>()); });
        });
        entry.item = item;
        break;
    }
    }
    apply_spec(entry, spec, view->host->dark);
    return entry;
}

/// Whether an entry's XAML item can show an item's record: the same kind of
/// item, holding the same submenu.
bool entry_fits(MenuView::Entry const &entry, MenuItemSpec const &spec, bool in_bar)
{
    const ItemKind kind = kind_of(spec, in_bar);
    if (entry.kind != kind) return false;
    Menu *shown = entry.sub ? entry.sub->menu.get() : nullptr;
    return shown == (kind == ItemKind::Skipped ? nullptr : submenu_of(spec));
}

/// Shows the view's menu record. The entries that can still show an item
/// stay, in their order, given that item's record; the others are taken out,
/// closing what they have open (`close_dropped`), and new ones go in around
/// those that stay. Of the ways to keep entries in order, the one that
/// keeps an open menu, then a submenu, then the most entries, and of those
/// the one that keeps the first entries for the first items, which puts what
/// comes and goes towards the end.
void rebuild(MenuView *view)
{
    auto const &items = view->menu->items;
    const bool dark = view->host->dark;
    const bool in_bar = static_cast<bool>(view->bar);
    const size_t old_count = view->entries.size(), new_count = items.size();
    if (old_count == new_count)
    {
        size_t fit = 0;
        while (fit < old_count && entry_fits(view->entries[fit], items[fit], in_bar)) ++fit;
        if (fit == old_count)
        {
            for (size_t i = 0; i < old_count; ++i) apply_spec(view->entries[i], items[i], dark);
            return;
        }
    }
    auto weight = [&](size_t i, size_t j) -> int64_t {
        auto const &entry = view->entries[i];
        if (!entry_fits(entry, items[j], in_bar)) return 0;
        if (!entry.sub) return 1;
        return entry.sub->open ? int64_t(1) << 40 : int64_t(1) << 20;
    };
    // best[i][j]: the heaviest common subsequence of entries i on and items j on.
    std::vector<int64_t> best((old_count + 1) * (new_count + 1), 0);
    auto cell = [&](size_t i, size_t j) -> int64_t & { return best[i * (new_count + 1) + j]; };
    for (size_t i = old_count; i-- > 0;)
    {
        for (size_t j = new_count; j-- > 0;)
        {
            int64_t value = std::max(cell(i + 1, j), cell(i, j + 1));
            if (const int64_t w = weight(i, j)) value = std::max(value, w + cell(i + 1, j + 1));
            cell(i, j) = value;
        }
    }
    std::vector<size_t> source(new_count, SIZE_MAX);
    std::vector<bool> stays(old_count, false);
    for (size_t i = 0, j = 0; i < old_count && j < new_count;)
    {
        const int64_t w = weight(i, j);
        if (w && cell(i, j) == w + cell(i + 1, j + 1))
        {
            stays[i] = true;
            source[j++] = i++;
        }
        else if (cell(i + 1, j) >= cell(i, j + 1))
        {
            ++i;
        }
        else
        {
            ++j;
        }
    }

    auto old = std::move(view->entries);
    view->entries.clear();
    for (size_t i = old_count; i-- > 0;)
    {
        if (stays[i]) continue;
        auto &entry = old[i];
        close_dropped(entry);
        uint32_t at = 0;
        if (entry.bar_item && view->bar.Items().IndexOf(entry.bar_item, at)) view->bar.Items().RemoveAt(at);
        else if (entry.item && view->target && view->target.IndexOf(entry.item, at)) view->target.RemoveAt(at);
        if (entry.sub) entry.sub->entries.clear();
    }
    // What stays is in order after the sentinel, which always stays, so that
    // an open menu does not close.
    uint32_t position = !view->bar && view->sentinel ? 1u : 0u;
    for (size_t j = 0; j < new_count; ++j)
    {
        const bool kept = source[j] != SIZE_MAX;
        MenuView::Entry entry;
        if (kept)
        {
            entry = std::move(old[source[j]]);
            apply_spec(entry, items[j], dark);
        }
        else
        {
            entry = make_entry(view, j);
            if (entry.bar_item) view->bar.Items().InsertAt(position, entry.bar_item);
            else if (entry.item) view->target.InsertAt(position, entry.item);
        }
        if (entry.bar_item || entry.item) ++position;
        if (!kept && entry.sub) rebuild(entry.sub.get());
        view->entries.push_back(std::move(entry));
    }
}

std::shared_ptr<MenuView> make_view(Menu *menu, MenuHost *host, MenuView *parent,
                                    wfc::IVector<muxc::MenuFlyoutItemBase> const &target, bool with_sentinel)
{
    auto view = std::make_shared<MenuView>(menu, host, parent);
    view->target = target;
    if (with_sentinel)
    {
        muxc::MenuFlyoutSeparator sentinel;
        sentinel.Visibility(mux::Visibility::Collapsed);
        sentinel.IsTabStop(false);
        muxa::AutomationProperties::SetAccessibilityView(sentinel, muxap::AccessibilityView::Raw);
        std::weak_ptr<MenuView> weak = view;
        sentinel.Loaded([weak](auto &&, auto &&) {
            if (auto v = weak.lock()) guarded_void("menu will_open", [&] { view_open(v.get()); });
        });
        sentinel.Unloaded([weak](auto &&, auto &&) {
            auto v = weak.lock();
            // WinUI may report an Unloaded late, after the menu loaded again.
            if (v && v->sentinel && !v->sentinel.IsLoaded()) guarded_void("menu closed", [&] { view_close(v.get()); });
        });
        view->sentinel = sentinel;
        target.Append(sentinel);
    }
    return view;
}

/// Finds the item of `view` that `sender` is.
size_t entry_index(MenuView *view, mux::DependencyObject const &sender)
{
    for (size_t i = 0; i < view->entries.size(); ++i)
        if (view->entries[i].item && view->entries[i].item == sender) return i;
    return SIZE_MAX;
}

/// Shows the item's record again in every view of the menu.
void refresh_item(Menu *menu, size_t index)
{
    for (auto view : std::vector<MenuView *>(menu->views))
    {
        if (index >= view->entries.size() || index >= menu->items.size()) continue;
        apply_spec(view->entries[index], menu->items[index], view->host->dark);
    }
}

void item_chosen(std::shared_ptr<MenuView> const &view, mux::DependencyObject const &sender)
{
    const size_t index = entry_index(view.get(), sender);
    Menu *menu = view->menu.get();
    if (index >= menu->items.size()) return;
    auto &spec = menu->items[index];
    if (!spec.enabled || spec.separator)
    {
        refresh_item(menu, index);
        return;
    }
    // A toggle flips, mixed becoming on; WinUI flipped its check box by
    // itself, and every view now shows the record's state.
    if (spec.toggle) spec.state = spec.state == WSUMenuItemStateOn ? WSUMenuItemStateOff : WSUMenuItemStateOn;
    refresh_item(menu, index);
    view->host->chosen = true;
    const uint64_t tag = spec.tag;
    Ref<Menu> keep(menu);
    if (menu->callbacks.chosen) menu->callbacks.chosen(menu->callbacks.context, tag);
}

// MARK: Pop-ups

bool window_is_dark(Window const *window)
{
    const WSUTheme theme = window ? window->theme : app().theme;
    if (theme == WSUThemeDark) return true;
    if (theme == WSUThemeLight) return false;
    return system_is_dark();
}

void popup_finished(std::shared_ptr<MenuHost> const &host)
{
    if (host->finished) return;
    host->finished = true;
    if (host->root) view_close(host->root.get());
    g_popups.erase(std::remove(g_popups.begin(), g_popups.end(), host), g_popups.end());
    if (host->modal) modal_loop_end(*host->modal);
}

std::shared_ptr<MenuHost> popup(Menu *menu, Element *anchor, WSUPoint location)
{
    if (!anchor->host.XamlRoot() || !element_window(anchor))
        throw hresult_error(E_NOT_VALID_STATE, L"the anchor element is in no window");
    auto host = std::make_shared<MenuHost>();
    host->dark = window_is_dark(element_window(anchor));
    host->flyout = muxc::MenuFlyout();
    host->root = make_view(menu, host.get(), nullptr, host->flyout.Items(), false);
    rebuild(host->root.get());
    g_popups.push_back(host);
    std::weak_ptr<MenuHost> weak = host;
    host->flyout.Opening([weak](auto &&, auto &&) {
        if (auto h = weak.lock(); h && h->root) guarded_void("menu will_open", [&] { view_open(h->root.get()); });
    });
    host->flyout.Closed([weak](auto &&, auto &&) {
        // After the turn in which it closed: a Click raised in that turn is
        // reported before the menus close.
        post_to_ui([weak] {
            if (auto h = weak.lock()) guarded_void("menu closed", [&] { popup_finished(h); });
        });
    });
    // will_open first: it may still change the items.
    view_open(host->root.get());
    try
    {
        muxcp::FlyoutShowOptions options;
        options.Position(wf::Point{static_cast<float>(location.x), static_cast<float>(location.y)});
        options.ShowMode(muxcp::FlyoutShowMode::Standard);
        host->flyout.ShowAt(anchor->host, options);
    }
    catch (...)
    {
        popup_finished(host);
        throw;
    }
    return host;
}

// MARK: The menu bar

/// Shortcut lookup: the first item, depth first, with the shortcut, enabled
/// or not (its menus' `will_open` may change that), and the menus leading to
/// it (note 116).
bool find_shortcut(Menu *menu, uint32_t key, uint32_t modifiers, std::vector<Menu *> &path, uint64_t &tag, int depth)
{
    if (depth > 64) return false;
    path.push_back(menu);
    for (auto const &item : menu->items)
    {
        if (item.separator) continue;
        if (item.key && item.key == key && (item.modifiers & ~uint32_t(WSUModifierCapsLock)) == modifiers)
        {
            tag = item.tag;
            return true;
        }
        if (Menu *sub = submenu_of(item); sub && find_shortcut(sub, key, modifiers, path, tag, depth + 1)) return true;
    }
    path.pop_back();
    return false;
}

} // namespace

struct WindowMenuBar
{
    /// The window's content once it has had a menu bar: the bar above the root.
    muxc::Grid frame{nullptr};
    muxc::MenuBar bar{nullptr};
    std::shared_ptr<MenuHost> host;
    double height = 40;
    bool shown = false;
};

namespace {

void build_menu_bar(Window *window)
{
    auto &state = window->menu_bar_view;
    Menu *menu = as_menu(window->menu_bar.get());
    if (!state || !state->bar) return;
    // The menus the bar shown so far has open close with it.
    if (state->host && state->host->root)
        for (auto const &entry : state->host->root->entries) close_dropped(entry);
    state->bar.Items().Clear();
    if (!menu)
    {
        state->host.reset();
        return;
    }
    auto host = std::make_shared<MenuHost>();
    host->bar = state->bar;
    host->dark = window_is_dark(window);
    state->host = host;
    host->root = std::make_shared<MenuView>(menu, host.get(), nullptr);
    host->root->bar = state->bar;
    rebuild(host->root.get());
}

void ensure_menu_bar_frame(Window *window)
{
    if (window->menu_bar_view) return;
    auto state = std::make_shared<WindowMenuBar>();
    // The bar's height is WinUI's own, fixed here so that the content size
    // is known before WinUI lays anything out.
    try
    {
        auto value = mux::Application::Current().Resources().Lookup(box_value(L"MenuBarHeight"));
        state->height = unbox_value_or<double>(value, state->height);
    }
    catch (...)
    {
    }
    muxc::Grid frame;
    muxc::RowDefinition top, rest;
    top.Height(mux::GridLengthHelper::Auto());
    rest.Height(mux::GridLengthHelper::FromValueAndType(1, mux::GridUnitType::Star));
    frame.RowDefinitions().Append(top);
    frame.RowDefinitions().Append(rest);
    muxc::MenuBar bar;
    bar.Height(state->height);
    bar.Visibility(mux::Visibility::Collapsed);
    muxc::Grid::SetRow(bar, 0);
    frame.RequestedTheme(element_theme(window->theme));
    // WinUI's MenuBar is transparent, and what shows through is the window's
    // own background, white whatever the theme: dark text on it would vanish.
    bar.Background(muxm::SolidColorBrush(chrome_background_color(window->theme)));
    window->xaml.Content(nullptr);
    frame.Children().Append(bar);
    muxc::Grid::SetRow(window->root->host, 1);
    frame.Children().Append(window->root->host);
    window->xaml.Content(frame);
    state->frame = frame;
    state->bar = bar;
    window->menu_bar_view = state;
    // Moving the root lost WinUI's focus: once the root is loaded again,
    // WinUI's focus follows the interface's (the root, with nothing focused).
    auto root = window->root->host;
    auto token = std::make_shared<event_token>();
    *token = root.Loaded([window = Ref<Window>(window), token](wf::IInspectable const &sender, auto &&) {
        sender.as<muxc::Canvas>().Loaded(*token);
        if (!window->closed) input_window_shown(window.get());
    });
    input_window_shown(window);
}

/// Shows or hides the bar, keeping the content area's size: the window grows
/// or shrinks by the bar's height.
void set_menu_bar_shown(Window *window, bool shown)
{
    auto &state = window->menu_bar_view;
    if (!state || state->shown == shown) return;
    const double scale = window_scale(window);
    auto client = window->app_window.ClientSize();
    state->shown = shown;
    state->bar.Visibility(shown ? mux::Visibility::Visible : mux::Visibility::Collapsed);
    auto presenter = window->app_window.Presenter().try_as<muw::OverlappedPresenter>();
    // A window in full screen keeps its monitor's frame as a maximized one
    // keeps the work area's.
    const bool maximized =
        window->full_screen || (presenter && presenter.State() == muw::OverlappedPresenterState::Maximized);
    if (!maximized)
    {
        const int32_t bar = static_cast<int32_t>(std::lround(state->height * scale));
        // A size set by the bridge itself, not held to the user's limits
        // (note 145), and taking no activation.
        ActivationRefusal refusal(window);
        ++window->sizing_by_call;
        window->app_window.ResizeClient({client.Width, std::max(0, client.Height + (shown ? bar : -bar))});
        --window->sizing_by_call;
    }
    else
    {
        // Kept as the size last reported, so that the window's next change
        // of size (leaving full screen, restoring) compares with it.
        window->reported_size = {client.Width / scale, std::max(0.0, client.Height / scale - window_menu_bar_height(window))};
        if (window->callbacks.resized) window->callbacks.resized(window->callbacks.context, window->reported_size);
    }
}

/// Every view of a menu tree under `menu`, for checking for a cycle.
bool contains_menu(Menu *menu, Menu *target, int depth)
{
    if (menu == target) return true;
    if (depth > 64) return true;
    for (auto const &item : menu->items)
        if (Menu *sub = submenu_of(item); sub && contains_menu(sub, target, depth + 1)) return true;
    return false;
}

/// Checks and copies one item.
bool make_spec(const WSUMenuItem &item, Menu *owner, MenuItemSpec &spec, const char *function, int32_t index)
{
    if (!item.is_separator && (!item.title || !*item.title))
    {
        set_error(E_INVALIDARG, "%s: item %d has no title and is not a separator", function, index);
        return false;
    }
    spec = {};
    spec.separator = item.is_separator;
    spec.title = widen(item.title);
    if (spec.separator)
    {
        // A separator, or with a title a section header: its other fields
        // are ignored, and it has no tag to be found by and no shortcut.
        spec.enabled = false;
        return true;
    }
    spec.enabled = item.enabled;
    spec.state = item.state;
    if (spec.state < WSUMenuItemStateOff || spec.state > WSUMenuItemStateMixed) spec.state = WSUMenuItemStateOff;
    spec.toggle = item.is_toggle;
    spec.key = item.shortcut_key;
    spec.modifiers = item.shortcut_modifiers & ~uint32_t(WSUModifierCapsLock);
    spec.tag = item.tag;
    spec.tooltip = widen(item.tooltip);
    if (item.image)
    {
        auto image = from_handle<Image>(item.image, function);
        if (!image) return false;
        spec.image = Ref<Image>(image);
    }
    if (item.submenu)
    {
        auto sub = from_handle<Menu>(item.submenu, function);
        if (!sub) return false;
        if (contains_menu(sub, owner, 0))
        {
            set_error(E_INVALIDARG, "%s: item %d's submenu contains the menu itself", function, index);
            return false;
        }
        spec.submenu = Ref<Object>(sub);
    }
    return true;
}

Menu *checked_menu(WSUMenu handle, const char *function)
{
    return from_handle<Menu>(handle, function);
}

/// The XAML item showing (menu, tag) in an open view, for the testing exports.
mux::UIElement find_item(Menu *menu, uint64_t tag, bool for_submenu, Menu *submenu)
{
    for (auto view : menu->views)
    {
        for (size_t i = 0; i < view->entries.size() && i < menu->items.size(); ++i)
        {
            auto const &spec = menu->items[i];
            auto const &entry = view->entries[i];
            const bool match = for_submenu ? (entry.sub && entry.sub->menu.get() == submenu) : (!spec.separator && spec.tag == tag);
            if (!match) continue;
            mux::UIElement element = entry.bar_item ? mux::UIElement(entry.bar_item) : entry.item.as<mux::UIElement>();
            if (element && element.XamlRoot()) return element;
        }
    }
    return nullptr;
}

/// Whether `view`, or a submenu open inside it, shows `menu` open.
bool view_shows_open(MenuView *view, Menu *menu)
{
    if (!view || !view->open) return false;
    if (view->menu.get() == menu) return true;
    for (auto const &entry : view->entries)
        if (entry.sub && view_shows_open(entry.sub.get(), menu)) return true;
    return false;
}

/// Closes a menu of the menu bar, as the user's Escape would.
void collapse(muxc::MenuBarItem const &item)
{
    collapse_item(item);
}

} // namespace

double window_menu_bar_height(Window const *window) noexcept
{
    return window && window->menu_bar_view && window->menu_bar_view->shown ? window->menu_bar_view->height : 0;
}

bool window_has_menu_shortcuts(Window const *window) noexcept
{
    return window && window->menu_bar;
}

bool menu_bar_perform_shortcut(Window *window, WSUKeyEvent const *event)
{
    Menu *bar = as_menu(window->menu_bar.get());
    if (!bar || !event) return false;
    std::vector<Menu *> path;
    uint64_t tag = 0;
    const uint32_t modifiers = event->modifiers & ~uint32_t(WSUModifierCapsLock);
    if (!find_shortcut(bar, event->virtual_key, modifiers, path, tag, 0)) return false;
    std::vector<Ref<Menu>> opened;
    for (size_t i = 1; i < path.size(); ++i) opened.emplace_back(path[i]);
    Ref<Menu> keep(bar);
    // The menus on the way open, outermost first, so that will_open can
    // bring the item's enabled state up to date; the item is chosen only if
    // it is enabled then, and the key otherwise goes on as if no shortcut
    // matched.
    for (auto &menu : opened)
        if (menu->callbacks.will_open) menu->callbacks.will_open(menu->callbacks.context);
    Menu *holder = path.back();
    bool chosen = false;
    for (size_t i = 0; i < holder->items.size(); ++i)
    {
        auto &spec = holder->items[i];
        if (spec.separator || spec.tag != tag) continue;
        if (spec.enabled)
        {
            if (spec.toggle) spec.state = spec.state == WSUMenuItemStateOn ? WSUMenuItemStateOff : WSUMenuItemStateOn;
            refresh_item(holder, i);
            chosen = true;
            if (holder->callbacks.chosen) holder->callbacks.chosen(holder->callbacks.context, tag);
        }
        break;
    }
    for (auto it = opened.rbegin(); it != opened.rend(); ++it)
        if ((*it)->callbacks.closed) (*it)->callbacks.closed((*it)->callbacks.context);
    return chosen;
}

void context_menu_after_release(Window *window, Element *target, WSUPoint point)
{
    for (Element *element = target; element; element = element->parent)
    {
        Menu *menu = as_menu(element->context_menu.get());
        if (!menu) continue;
        if (element_window(element) != window) return;
        Ref<Element> keep(element);
        guarded_void("context menu", [&] { popup(menu, element, element_from_window(element, point)); });
        return;
    }
}

bool button_menu_pressed(Element *button)
{
    Menu *menu = button ? as_menu(button->button_menu.get()) : nullptr;
    if (!menu) return false;
    // Drops down from the button's bottom-left corner.
    guarded_void("button menu", [&] { popup(menu, button, {0, button->frame.height}); });
    return true;
}

void menus_theme_changed(Window *window)
{
    if (!window->menu_bar_view) return;
    window->menu_bar_view->frame.RequestedTheme(element_theme(window->theme));
    window->menu_bar_view->bar.Background(muxm::SolidColorBrush(chrome_background_color(window->theme)));
    // Template images follow the theme's text colour.
    if (window->menu_bar_view->host) build_menu_bar(window);
}

} // namespace wsu

using namespace wsu;

// MARK: Menus

extern "C" WSU_API WSUMenu wsu_menu_create(const char *title, const WSUMenuCallbacks *callbacks)
{
    WSU_UI_THREAD();
    return guarded(__func__, WSUMenu(nullptr), [&]() -> WSUMenu {
        auto menu = new Menu();
        menu->title = widen(title);
        if (callbacks) menu->callbacks = *callbacks;
        return to_handle<WSUMenu>(menu);
    });
}

extern "C" WSU_API void wsu_menu_set_items(WSUMenu handle, const WSUMenuItem *items, int32_t count)
{
    WSU_UI_THREAD();
    auto menu = checked_menu(handle, __func__);
    if (!menu) return;
    if (count < 0 || (count > 0 && !items))
    {
        set_error(E_INVALIDARG, "wsu_menu_set_items: invalid items");
        return;
    }
    guarded_void(__func__, [&] {
        std::vector<MenuItemSpec> specs(static_cast<size_t>(count));
        for (int32_t i = 0; i < count; ++i)
            if (!make_spec(items[i], menu, specs[static_cast<size_t>(i)], __func__, i)) return;
        Ref<Menu> keep(menu);
        menu->items = std::move(specs);
        for (auto view : std::vector<MenuView *>(menu->views)) rebuild(view);
    });
}

extern "C" WSU_API void wsu_menu_update_item(WSUMenu handle, uint64_t tag, const WSUMenuItem *item)
{
    WSU_UI_THREAD();
    auto menu = checked_menu(handle, __func__);
    if (!menu) return;
    if (!item)
    {
        set_error(E_INVALIDARG, "wsu_menu_update_item: the item is NULL");
        return;
    }
    guarded_void(__func__, [&] {
        size_t index = SIZE_MAX;
        for (size_t i = 0; i < menu->items.size(); ++i)
        {
            if (!menu->items[i].separator && menu->items[i].tag == tag)
            {
                index = i;
                break;
            }
        }
        if (index == SIZE_MAX)
        {
            set_error(E_BOUNDS, "wsu_menu_update_item: the menu has no item with tag %llu",
                      static_cast<unsigned long long>(tag));
            return;
        }
        MenuItemSpec spec;
        if (!make_spec(*item, menu, spec, __func__, static_cast<int32_t>(index))) return;
        Ref<Menu> keep(menu);
        auto &old = menu->items[index];
        const bool same_shape = kind_of(spec, false) == kind_of(old, false) && kind_of(spec, true) == kind_of(old, true) &&
                                submenu_of(spec) == submenu_of(old);
        menu->items[index] = std::move(spec);
        for (auto view : std::vector<MenuView *>(menu->views))
        {
            if (index >= view->entries.size()) continue;
            if (same_shape)
            {
                apply_spec(view->entries[index], menu->items[index], view->host->dark);
                continue;
            }
            // Another kind of item: replace it where it stands.
            auto &entry = view->entries[index];
            close_dropped(entry);
            auto fresh = make_entry(view, index);
            if (view->bar)
            {
                uint32_t at = 0;
                if (entry.bar_item && view->bar.Items().IndexOf(entry.bar_item, at)) view->bar.Items().RemoveAt(at);
                if (fresh.bar_item)
                {
                    // After the bar items of the entries before it.
                    uint32_t position = 0;
                    for (size_t i = 0; i < index; ++i)
                        if (view->entries[i].bar_item) ++position;
                    view->bar.Items().InsertAt(position, fresh.bar_item);
                }
            }
            else
            {
                uint32_t at = 0;
                const bool found = entry.item && view->target.IndexOf(entry.item, at);
                if (found) view->target.RemoveAt(at);
                if (fresh.item)
                {
                    uint32_t position = view->sentinel ? 1u : 0u;
                    for (size_t i = 0; i < index; ++i)
                        if (view->entries[i].item) ++position;
                    view->target.InsertAt(position, fresh.item);
                }
            }
            if (fresh.sub) rebuild(fresh.sub.get());
            entry = std::move(fresh);
        }
    });
}

extern "C" WSU_API void wsu_menu_set_callbacks(WSUMenu handle, const WSUMenuCallbacks *callbacks)
{
    WSU_UI_THREAD();
    auto menu = checked_menu(handle, __func__);
    if (!menu) return;
    // Every call reads the menu's callbacks when it is made, queued ones
    // too, so none of the old ones is called once this returns.
    menu->callbacks = callbacks ? *callbacks : WSUMenuCallbacks{};
}

extern "C" WSU_API void wsu_menu_set_title(WSUMenu handle, const char *title)
{
    WSU_UI_THREAD();
    auto menu = checked_menu(handle, __func__);
    if (!menu) return;
    // The bridge shows no menu's own title: a menu bar's menus and submenus
    // are shown by the titles of the items holding them.
    guarded_void(__func__, [&] { menu->title = widen(title); });
}

extern "C" WSU_API void wsu_menu_set_item_destructive(WSUMenu handle, uint64_t tag, bool destructive)
{
    WSU_UI_THREAD();
    auto menu = checked_menu(handle, __func__);
    if (!menu) return;
    guarded_void(__func__, [&] {
        for (size_t i = 0; i < menu->items.size(); ++i)
        {
            auto &spec = menu->items[i];
            if (spec.separator || spec.tag != tag) continue;
            if (spec.destructive == destructive) return;
            spec.destructive = destructive;
            refresh_item(menu, i);
            return;
        }
        set_error(E_BOUNDS, "wsu_menu_set_item_destructive: the menu has no item with tag %llu",
                  static_cast<unsigned long long>(tag));
    });
}

extern "C" WSU_API void wsu_menu_dismiss(WSUMenu handle)
{
    WSU_UI_THREAD();
    auto menu = checked_menu(handle, __func__);
    if (!menu) return;
    guarded_void(__func__, [&] {
        Ref<Menu> keep(menu);
        // A pop-up, context or button menu showing it, as itself or as an
        // open submenu: its flyout closes, and the menus in it hear `closed`
        // innermost first once it has (popup_finished). A modal pop-up then
        // returns false.
        for (auto const &host : std::vector<std::shared_ptr<MenuHost>>(g_popups))
            if (host->flyout && host->root && !host->finished && view_shows_open(host->root.get(), menu)) host->flyout.Hide();
        // A menu of a menu bar the user opened, or one inside it; or every
        // open menu of the bar, when it is the bar's own menu.
        for (auto window : app().windows)
        {
            auto const &bar = window->menu_bar_view;
            if (!bar || !bar->host || !bar->host->root) continue;
            const bool whole_bar = bar->host->root->menu.get() == menu;
            for (auto const &entry : std::vector<MenuView::Entry>(bar->host->root->entries))
            {
                if (!entry.bar_item || !entry.sub || !entry.sub->open) continue;
                if (!whole_bar && !view_shows_open(entry.sub.get(), menu)) continue;
                collapse(entry.bar_item);
            }
        }
    });
}

extern "C" WSU_API void wsu_menu_popup(WSUMenu handle, WSUElement anchor_handle, WSUPoint location)
{
    WSU_UI_THREAD();
    auto menu = checked_menu(handle, __func__);
    auto anchor = from_handle<Element>(anchor_handle, __func__);
    if (!menu || !anchor) return;
    guarded_void(__func__, [&] { popup(menu, anchor, location); });
}

extern "C" WSU_API bool wsu_menu_popup_modal(WSUMenu handle, WSUElement anchor_handle, WSUPoint location)
{
    WSU_UI_THREAD();
    auto menu = checked_menu(handle, __func__);
    auto anchor = from_handle<Element>(anchor_handle, __func__);
    if (!menu || !anchor) return false;
    return guarded(__func__, false, [&] {
        auto host = popup(menu, anchor, location);
        if (!host->finished)
        {
            ModalLoop loop;
            host->modal = &loop;
            modal_loop_run(loop);
            host->modal = nullptr;
        }
        return host->chosen;
    });
}

extern "C" WSU_API void wsu_element_set_context_menu(WSUElement handle, WSUMenu menu_handle)
{
    WSU_UI_THREAD();
    auto element = from_handle<Element>(handle, __func__);
    if (!element) return;
    Menu *menu = nullptr;
    if (menu_handle)
    {
        menu = checked_menu(menu_handle, __func__);
        if (!menu) return;
    }
    guarded_void(__func__, [&] {
        element->context_menu = Ref<Object>(menu);
        // An element with a context menu takes pointer input.
        element_update_hit_testing(element);
    });
}

extern "C" WSU_API void wsu_button_set_menu(WSUElement handle, WSUMenu menu_handle)
{
    WSU_UI_THREAD();
    auto element = from_handle<Element>(handle, __func__);
    if (!element) return;
    if (element->kind != WSUElementButton)
    {
        set_error(E_INVALIDARG, "wsu_button_set_menu: the element is not a button");
        return;
    }
    Menu *menu = nullptr;
    if (menu_handle)
    {
        menu = checked_menu(menu_handle, __func__);
        if (!menu) return;
    }
    element->button_menu = Ref<Object>(menu);
}

extern "C" WSU_API void wsu_window_set_menu_bar(WSUWindow handle, WSUMenu menu_handle)
{
    WSU_UI_THREAD();
    auto window = from_handle<Window>(handle, __func__);
    if (!window) return;
    if (window->closed)
    {
        set_error(E_ILLEGAL_STATE_CHANGE, "wsu_window_set_menu_bar: the window is closed");
        return;
    }
    Menu *menu = nullptr;
    if (menu_handle)
    {
        menu = checked_menu(menu_handle, __func__);
        if (!menu) return;
    }
    guarded_void(__func__, [&] {
        if (menu) ensure_menu_bar_frame(window);
        window->menu_bar = Ref<Object>(menu);
        build_menu_bar(window);
        set_menu_bar_shown(window, menu != nullptr);
    });
}

// MARK: Testing

namespace {

void invoke_as_user(mux::UIElement const &element, bool expand)
{
    auto peer = muxap::FrameworkElementAutomationPeer::CreatePeerForElement(element);
    if (!peer) throw hresult_error(E_FAIL, L"the item has no automation peer");
    if (expand)
    {
        auto pattern = peer.GetPattern(muxap::PatternInterface::ExpandCollapse);
        if (!pattern) throw hresult_error(E_FAIL, L"the item does not expand");
        pattern.as<muxapr::IExpandCollapseProvider>().Expand();
        return;
    }
    if (auto pattern = peer.GetPattern(muxap::PatternInterface::Invoke))
    {
        pattern.as<muxapr::IInvokeProvider>().Invoke();
        return;
    }
    if (auto pattern = peer.GetPattern(muxap::PatternInterface::Toggle))
    {
        pattern.as<muxapr::IToggleProvider>().Toggle();
        return;
    }
    throw hresult_error(E_FAIL, L"the item cannot be invoked");
}

} // namespace

namespace {

/// The XAML item `wsu_testing_menu` holds (action 3).
struct HeldItem
{
    mux::UIElement element{nullptr};
};
HeldItem &g_held = *new HeldItem();

} // namespace

/// Not part of the interface. Acts as assistive technology would on a menu
/// on screen, through WinUI's automation peers: `action` 0 chooses the item
/// with `tag` in an open view of `menu`; 1 opens `menu` where it is a
/// submenu or a menu of the menu bar (expanding the item that holds it); 2
/// closes every pop-up menu and the menu bars' open menus, as Escape would;
/// 3 holds the XAML item that shows the item with `tag` now, and 4 chooses
/// the item held, as a user's click on what the menu showed then would.
/// Two ask what is on screen, which the bridge's record cannot say: 5
/// returns 0 when the item with `tag` is in a menu on screen, and 6 returns
/// 0 when the item held is, keeping it held; each returns S_FALSE when not.
extern "C" __declspec(dllexport) WSUStatus wsu_testing_menu(WSUMenu handle, int32_t action, uint64_t tag)
{
    WSU_UI_THREAD();
    return guarded(__func__, WSUStatus(E_FAIL), [&]() -> WSUStatus {
        if (action == 6)
        {
            if (!g_held.element)
            {
                set_error(E_NOT_VALID_STATE, "wsu_testing_menu: no item is held");
                return E_NOT_VALID_STATE;
            }
            return g_held.element.as<mux::FrameworkElement>().IsLoaded() ? 0 : S_FALSE;
        }
        if (action == 4)
        {
            if (!g_held.element)
            {
                set_error(E_NOT_VALID_STATE, "wsu_testing_menu: no item is held");
                return E_NOT_VALID_STATE;
            }
            auto held = g_held.element;
            g_held.element = nullptr;
            invoke_as_user(held, false);
            return 0;
        }
        if (action == 2)
        {
            for (auto const &host : std::vector<std::shared_ptr<MenuHost>>(g_popups))
                if (host->flyout) host->flyout.Hide();
            for (auto window : app().windows)
            {
                if (!window->menu_bar_view || !window->menu_bar_view->host || !window->menu_bar_view->host->root) continue;
                for (auto const &entry : window->menu_bar_view->host->root->entries)
                {
                    if (!entry.bar_item || !entry.sub || !entry.sub->open) continue;
                    auto peer = muxap::FrameworkElementAutomationPeer::CreatePeerForElement(entry.bar_item);
                    if (auto pattern = peer ? peer.GetPattern(muxap::PatternInterface::ExpandCollapse) : nullptr)
                        pattern.as<muxapr::IExpandCollapseProvider>().Collapse();
                }
            }
            return 0;
        }
        auto menu = checked_menu(handle, __func__);
        if (!menu) return E_INVALIDARG;
        if (action == 5)
        {
            auto element = find_item(menu, tag, false, nullptr);
            return element && element.as<mux::FrameworkElement>().IsLoaded() ? 0 : S_FALSE;
        }
        if (action == 0 || action == 3)
        {
            auto element = find_item(menu, tag, false, nullptr);
            if (!element)
            {
                set_error(E_NOT_VALID_STATE, "wsu_testing_menu: no item with tag %llu is on screen",
                          static_cast<unsigned long long>(tag));
                return E_NOT_VALID_STATE;
            }
            if (action == 3) g_held.element = element;
            else invoke_as_user(element, false);
            return 0;
        }
        if (action == 1)
        {
            // The item holding the menu, in any menu on screen.
            std::vector<Menu *> holders;
            for (auto const &host : g_popups)
                if (host->root) holders.push_back(host->root->menu.get());
            for (auto window : app().windows)
                if (Menu *bar = as_menu(window->menu_bar.get())) holders.push_back(bar);
            for (size_t i = 0; i < holders.size(); ++i)
            {
                if (auto element = find_item(holders[i], 0, true, menu))
                {
                    invoke_as_user(element, true);
                    return 0;
                }
                for (auto const &item : holders[i]->items)
                    if (Menu *sub = submenu_of(item); sub && holders.size() < 256) holders.push_back(sub);
            }
            set_error(E_NOT_VALID_STATE, "wsu_testing_menu: no item holding the menu is on screen");
            return E_NOT_VALID_STATE;
        }
        return E_INVALIDARG;
    });
}

/// Not part of the interface. Describes the XAML item at `position` among
/// those an open view of `menu` shows (the first view when none is open),
/// as "kind|text|enabled|critical": kind is separator, header, item,
/// toggle, submenu or bar; enabled is 1 when the item can be chosen;
/// critical is 1 when its title is in the critical colour. Returns how many
/// items the view shows, or -1 when the menu is shown nowhere.
extern "C" __declspec(dllexport) int32_t wsu_testing_menu_item(WSUMenu handle, int32_t position, char *buffer,
                                                               int32_t capacity)
{
    WSU_UI_THREAD();
    auto menu = checked_menu(handle, __func__);
    if (!menu) return -1;
    return guarded(__func__, int32_t(-1), [&]() -> int32_t {
        MenuView *view = nullptr;
        for (auto v : menu->views)
            if (!view || (v->open && !view->open)) view = v;
        if (!view) return -1;
        std::vector<MenuView::Entry const *> shown;
        for (auto const &entry : view->entries)
            if (entry.item || entry.bar_item) shown.push_back(&entry);
        if (position >= 0 && position < static_cast<int32_t>(shown.size()) && buffer && capacity > 0)
        {
            auto const &entry = *shown[static_cast<size_t>(position)];
            std::string kind, text;
            bool enabled = false, critical = false;
            if (entry.bar_item)
            {
                kind = "bar";
                text = narrow(entry.bar_item.Title());
                enabled = entry.bar_item.IsEnabled();
            }
            else
            {
                switch (entry.kind)
                {
                case ItemKind::Separator: kind = "separator"; break;
                case ItemKind::Header: kind = "header"; break;
                case ItemKind::Toggle: kind = "toggle"; break;
                case ItemKind::Submenu: kind = "submenu"; break;
                default: kind = "item"; break;
                }
                if (auto item = entry.item.try_as<muxc::MenuFlyoutItem>()) text = narrow(item.Text());
                else if (auto sub = entry.item.try_as<muxc::MenuFlyoutSubItem>()) text = narrow(sub.Text());
                enabled = entry.item.IsEnabled() && entry.kind != ItemKind::Separator && entry.kind != ItemKind::Header;
                auto foreground = entry.item.Foreground().try_as<muxm::SolidColorBrush>();
                auto expected = app_resource(L"SystemFillColorCriticalBrush").try_as<muxm::SolidColorBrush>();
                critical = foreground && expected && foreground.Color() == expected.Color() &&
                           entry.item.ReadLocalValue(muxc::Control::ForegroundProperty()) != mux::DependencyProperty::UnsetValue();
            }
            const std::string line = kind + "|" + text + "|" + (enabled ? "1" : "0") + "|" + (critical ? "1" : "0");
            std::snprintf(buffer, static_cast<size_t>(capacity), "%s", line.c_str());
        }
        return static_cast<int32_t>(shown.size());
    });
}
