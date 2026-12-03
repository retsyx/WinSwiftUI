// Dialogs.cpp: the modal loop, alerts, file dialogs and the colour panel.
#include "pch.h"
#include "Controls.h"

using namespace winrt;

namespace wsu {

// MARK: Modal loops

namespace {

using PreTranslate = BOOL(__stdcall *)(const MSG *);

/// WinUI's keyboard handling for content (focus navigation, accelerators),
/// which a message loop of one's own must call: ContentPreTranslateMessage,
/// from the Windows App Runtime's Microsoft.UI.Windowing.Core.dll.
PreTranslate content_pre_translate()
{
    static PreTranslate function = [] {
        HMODULE module = GetModuleHandleW(L"Microsoft.UI.Windowing.Core.dll");
        return module ? reinterpret_cast<PreTranslate>(GetProcAddress(module, "ContentPreTranslateMessage")) : nullptr;
    }();
    return function;
}

} // namespace

/// Runs a message loop of its own until `modal_loop_end`, as WinUI's loop
/// would: posted work, watched events, input and every window go on. A loop
/// ended while another runs inside it returns once that one has. (WinUI's
/// DispatcherQueue.RunEventLoop cannot nest this way: after one exit request
/// it returns at once every time it is entered.)
void modal_loop_run(ModalLoop &loop)
{
    const PreTranslate pre_translate = content_pre_translate();
    MSG message{};
    while (!loop.done)
    {
        const BOOL result = GetMessageW(&message, nullptr, 0, 0);
        if (result == -1) break;
        if (result == 0)
        {
            // The app is quitting: the loops outside this one must see it too.
            PostQuitMessage(static_cast<int>(message.wParam));
            break;
        }
        if (pre_translate && pre_translate(&message)) continue;
        TranslateMessage(&message);
        DispatchMessageW(&message);
    }
}

void modal_loop_end(ModalLoop &loop)
{
    if (loop.done) return;
    loop.done = true;
    // Wakes the loop if it is waiting; it sees `done` after its next message.
    PostThreadMessageW(GetCurrentThreadId(), WM_NULL, 0, 0);
}

// MARK: Alerts

namespace {

/// An alert is a WinUI ContentDialog over its window. WinUI shows one
/// ContentDialog at a time, so alerts wait their turn in order.
///
/// Buttons follow Windows' order: the first two buttons that do not cancel
/// are the dialog's primary and secondary buttons, the first button with the
/// cancel role is its close button (Escape chooses it), and any more go in a
/// row of their own under the message. The first button with the default
/// role is the accent-coloured default (Enter chooses it). Without a cancel
/// button, Escape does nothing: an alert closes only by a button.
///
/// A disabled button is dimmed and refuses the dialog's closing for it. A
/// button's shortcut is matched in the dialog's PreviewKeyDown, before the
/// dialog's own Enter and Escape. The app closes an alert with
/// wsu_alert_dismiss: the dialog is hidden, reporting the index the app gave.
struct Alert : std::enable_shared_from_this<Alert>
{
    Ref<Window> window;
    std::wstring title, message, suppression_title, window_title;
    WSUAlertStyle style = WSUAlertStyleInformational;
    struct Button
    {
        std::wstring title;
        WSUAlertButtonRole role = WSUAlertButtonDefault;
        bool enabled = true;
        WSUKeyShortcut shortcut{};
    };
    std::vector<Button> buttons;
    bool suppression_checked = false;
    Ref<Element> accessory;
    WSUSize accessory_size{};
    void (*completed)(void *, int32_t, bool) = nullptr;
    void *context = nullptr;

    muxc::ContentDialog dialog{nullptr};
    muxc::CheckBox suppression{nullptr};
    /// The button index each of the dialog's results stands for.
    int32_t primary = -1, secondary = -1, close = -1;
    /// A button chosen other than by the dialog's own buttons: one of the
    /// extra row, or by its shortcut.
    int32_t extra_chosen = -1;
    int32_t chosen = -1;
    bool suppressed = false;
    bool finished = false;
    /// The app closed it (wsu_alert_dismiss) with `app_index`.
    bool dismissed_by_app = false;
    int32_t app_index = -1;
    int attempts = 0;
    ModalLoop *modal = nullptr;
    /// A window made to hold an alert that has none.
    mux::Window own_window{nullptr};
    /// The window it is shown over, once shown there.
    Ref<Window> shown_over;
    /// The buttons of the extra row, by index.
    std::vector<std::pair<int32_t, muxc::Button>> extra_buttons;

    bool button_enabled(int32_t index) const
    {
        return index >= 0 && index < static_cast<int32_t>(buttons.size()) && buttons[static_cast<size_t>(index)].enabled;
    }
};

/// The app's handle to an alert (wsu_alert_present): a counted reference,
/// valid after the alert has closed.
struct AlertSessionObject : Object
{
    static constexpr ObjectType object_type = ObjectType::AlertSession;
    AlertSessionObject() : Object(ObjectType::AlertSession) {}
    std::shared_ptr<Alert> alert;
};

enum class AlertKey { Left, Taken, Chose };

/// A key pressed while the alert is up: the first button whose shortcut it
/// is takes it, and is chosen if it is enabled; other keys are left to the
/// dialog (its Enter and Escape).
AlertKey alert_key(std::shared_ptr<Alert> const &alert, uint32_t key, uint32_t modifiers)
{
    modifiers &= ~uint32_t(WSUModifierCapsLock);
    auto choose = [&](int32_t i) {
        if (i < 0 || !alert->button_enabled(i) || !alert->dialog || alert->finished) return AlertKey::Taken;
        alert->extra_chosen = i;
        alert->dialog.Hide();
        return AlertKey::Chose;
    };
    for (int32_t i = 0; i < static_cast<int32_t>(alert->buttons.size()); ++i)
    {
        auto const &shortcut = alert->buttons[static_cast<size_t>(i)].shortcut;
        if (shortcut.key && shortcut.key == key && shortcut.modifiers == modifiers) return choose(i);
    }
    // Enter is the first default button's, and Escape the first cancel
    // button's, whatever has focus in the dialog (WinUI would give Enter to
    // the focused button); a disabled one, or none, takes the key and
    // chooses nothing.
    if (modifiers == 0 && (key == VK_RETURN || key == VK_ESCAPE))
    {
        const auto role = key == VK_RETURN ? WSUAlertButtonDefault : WSUAlertButtonCancel;
        for (int32_t i = 0; i < static_cast<int32_t>(alert->buttons.size()); ++i)
            if (alert->buttons[static_cast<size_t>(i)].role == role) return choose(i);
        return AlertKey::Taken;
    }
    return AlertKey::Left;
}

std::shared_ptr<Alert> &g_alert_showing = *new std::shared_ptr<Alert>();
std::vector<std::shared_ptr<Alert>> &g_alerts_waiting = *new std::vector<std::shared_ptr<Alert>>();

void show_next_alert();

/// The window an app-wide alert shows over: the active window, or else the
/// first visible one.
Window *window_for_alert(Window *requested)
{
    auto usable = [](Window *w) {
        return w && !w->closed && !w->minimized && IsWindowVisible(w->hwnd) && w->root->host.XamlRoot();
    };
    if (usable(requested)) return requested;
    for (auto w : app().windows)
        if (w->active && usable(w)) return w;
    for (auto w : app().windows)
        if (usable(w)) return w;
    return nullptr;
}

void alert_finished(std::shared_ptr<Alert> const &alert)
{
    if (alert->finished) return;
    alert->finished = true;
    // The check box as it is; an alert never shown has it as it started.
    alert->suppressed = alert->suppression_checked;
    if (alert->suppression) alert->suppressed = unbox_value_or<bool>(alert->suppression.IsChecked(), false);
    if (alert->accessory)
    {
        try
        {
            if (auto panel = alert->accessory->host.Parent().try_as<muxc::Panel>())
            {
                uint32_t index = 0;
                if (panel.Children().IndexOf(alert->accessory->host, index)) panel.Children().RemoveAt(index);
            }
        }
        catch (...)
        {
        }
        alert->accessory->layer_window = nullptr;
        alert->accessory->layer_origin = {};
        input_tree_changed();
    }
    if (alert->own_window) alert->own_window.Close();
    if (g_alert_showing == alert) g_alert_showing = nullptr;
    if (alert->modal) modal_loop_end(*alert->modal);
    if (alert->completed) alert->completed(alert->context, alert->chosen, alert->suppressed);
    // The next alert waits for this one's dialog to be gone.
    post_to_ui([] { show_next_alert(); });
}

mux::UIElement alert_title(Alert const &alert)
{
    muxc::TextBlock text;
    text.Text(alert.title);
    text.TextWrapping(mux::TextWrapping::Wrap);
    if (alert.style == WSUAlertStyleInformational) return text;
    // Warnings and critical alerts carry the system's caution and error marks.
    const bool critical = alert.style == WSUAlertStyleCritical;
    auto icon = mux::Markup::XamlReader::Load(
                    critical ? LR"(<FontIcon xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
                         Glyph="&#xEA39;" FontSize="24" Foreground="{ThemeResource SystemFillColorCriticalBrush}"/>)"
                             : LR"(<FontIcon xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
                         Glyph="&#xE7BA;" FontSize="24" Foreground="{ThemeResource SystemFillColorCautionBrush}"/>)")
                    .as<mux::FrameworkElement>();
    muxa::AutomationProperties::SetName(icon, critical ? L"Error" : L"Warning");
    muxc::StackPanel row;
    row.Orientation(muxc::Orientation::Horizontal);
    row.Spacing(12);
    icon.VerticalAlignment(mux::VerticalAlignment::Center);
    text.VerticalAlignment(mux::VerticalAlignment::Center);
    row.Children().Append(icon);
    row.Children().Append(text);
    return row;
}

void present(std::shared_ptr<Alert> const &alert, Window *window, mux::XamlRoot const &root)
{
    auto dialog = muxc::ContentDialog();
    alert->dialog = dialog;
    try
    {
        dialog.Style(mux::Application::Current().Resources().Lookup(box_value(L"DefaultContentDialogStyle")).as<mux::Style>());
    }
    catch (...)
    {
    }
    dialog.XamlRoot(root);
    dialog.RequestedTheme(element_theme(window ? window->theme : app().theme));
    dialog.Title(alert_title(*alert));

    muxc::StackPanel content;
    content.Spacing(12);
    if (!alert->message.empty())
    {
        muxc::TextBlock message;
        message.Text(alert->message);
        message.TextWrapping(mux::TextWrapping::Wrap);
        message.IsTextSelectionEnabled(true);
        content.Children().Append(message);
    }
    if (alert->accessory)
    {
        auto host = alert->accessory->host;
        // A dialog that could not be shown may still hold it.
        if (auto panel = host.Parent().try_as<muxc::Panel>())
        {
            uint32_t index = 0;
            if (panel.Children().IndexOf(host, index)) panel.Children().RemoveAt(index);
        }
        host.Width(alert->accessory_size.width);
        host.Height(alert->accessory_size.height);
        host.HorizontalAlignment(mux::HorizontalAlignment::Left);
        content.Children().Append(host);
        // The accessory belongs to the window: its elements can take focus.
        alert->accessory->layer_window = window;
    }
    if (!alert->suppression_title.empty())
    {
        alert->suppression = muxc::CheckBox();
        alert->suppression.Content(box_value(alert->suppression_title));
        alert->suppression.IsChecked(wf::IReference<bool>(alert->suppression_checked));
        content.Children().Append(alert->suppression);
    }
    // The name assistive technology reads for the dialog.
    muxa::AutomationProperties::SetName(dialog, alert->window_title);

    // Buttons, in the order Windows gives them.
    std::vector<int32_t> extras;
    for (int32_t i = 0; i < static_cast<int32_t>(alert->buttons.size()); ++i)
    {
        const auto role = alert->buttons[static_cast<size_t>(i)].role;
        if (role == WSUAlertButtonCancel && alert->close < 0) alert->close = i;
        else if (alert->primary < 0) alert->primary = i;
        else if (alert->secondary < 0) alert->secondary = i;
        else extras.push_back(i);
    }
    auto title_of = [&](int32_t i) { return hstring(alert->buttons[static_cast<size_t>(i)].title); };
    if (alert->primary >= 0)
    {
        dialog.PrimaryButtonText(title_of(alert->primary));
        dialog.IsPrimaryButtonEnabled(alert->button_enabled(alert->primary));
    }
    if (alert->secondary >= 0)
    {
        dialog.SecondaryButtonText(title_of(alert->secondary));
        dialog.IsSecondaryButtonEnabled(alert->button_enabled(alert->secondary));
    }
    if (alert->close >= 0)
    {
        dialog.CloseButtonText(title_of(alert->close));
        if (!alert->button_enabled(alert->close))
        {
            // A dialog's close button has no switch of its own: a style
            // based on the default one dims it.
            mux::Style style(xaml_typename<muxc::Button>());
            try
            {
                style.BasedOn(mux::Application::Current().Resources().Lookup(box_value(L"DefaultButtonStyle")).as<mux::Style>());
            }
            catch (...)
            {
            }
            style.Setters().Append(mux::Setter(muxc::Control::IsEnabledProperty(), box_value(false)));
            dialog.CloseButtonStyle(style);
        }
    }
    for (int32_t i = 0; i < static_cast<int32_t>(alert->buttons.size()); ++i)
    {
        if (alert->buttons[static_cast<size_t>(i)].role != WSUAlertButtonDefault) continue;
        if (i == alert->primary) dialog.DefaultButton(muxc::ContentDialogButton::Primary);
        else if (i == alert->secondary) dialog.DefaultButton(muxc::ContentDialogButton::Secondary);
        else continue;
        break;
    }
    if (!extras.empty())
    {
        muxc::StackPanel row;
        row.Orientation(muxc::Orientation::Horizontal);
        row.HorizontalAlignment(mux::HorizontalAlignment::Right);
        row.Spacing(8);
        std::weak_ptr<Alert> weak = alert;
        for (int32_t index : extras)
        {
            muxc::Button button;
            button.Content(box_value(title_of(index)));
            button.IsEnabled(alert->button_enabled(index));
            alert->extra_buttons.emplace_back(index, button);
            button.Click([weak, index](auto &&, auto &&) {
                if (auto a = weak.lock())
                {
                    a->extra_chosen = index;
                    a->dialog.Hide();
                }
            });
            row.Children().Append(button);
        }
        content.Children().Append(row);
    }
    dialog.Content(content);

    std::weak_ptr<Alert> weak = alert;
    dialog.Closing([weak](muxc::ContentDialog const &, muxc::ContentDialogClosingEventArgs const &args) {
        auto a = weak.lock();
        if (!a) return;
        if (a->dismissed_by_app)
        {
            a->chosen = a->app_index;
            return;
        }
        if (a->extra_chosen >= 0) a->chosen = a->extra_chosen;
        else
        {
            switch (args.Result())
            {
            case muxc::ContentDialogResult::Primary: a->chosen = a->primary; break;
            case muxc::ContentDialogResult::Secondary: a->chosen = a->secondary; break;
            default: a->chosen = a->close; break;
            }
        }
        // Escape with no cancel button: an alert closes only by a button,
        // and a disabled one cannot be chosen.
        if (a->chosen < 0 || !a->button_enabled(a->chosen))
        {
            a->chosen = -1;
            a->extra_chosen = -1;
            args.Cancel(true);
        }
    });
    // A button's shortcut, before the dialog's own Enter and Escape.
    auto taken = std::make_shared<uint32_t>(0);
    dialog.PreviewKeyDown([weak, taken](auto &&, muxi::KeyRoutedEventArgs const &args) {
        auto a = weak.lock();
        if (!a) return;
        const auto key = static_cast<uint32_t>(args.Key());
        if (alert_key(a, key, modifiers_now()) != AlertKey::Left)
        {
            *taken = key;
            args.Handled(true);
        }
    });
    dialog.PreviewKeyUp([taken](auto &&, muxi::KeyRoutedEventArgs const &args) {
        // The release of a key a shortcut took goes no further either.
        if (*taken && static_cast<uint32_t>(args.Key()) == *taken)
        {
            *taken = 0;
            args.Handled(true);
        }
    });
    dialog.Opened([weak, window = Ref<Window>(window)](auto &&, auto &&) {
        auto a = weak.lock();
        if (!a) return;
        // The app closed it while it was opening.
        if (a->dismissed_by_app)
        {
            a->dialog.Hide();
            return;
        }
        if (!a->accessory || !window) return;
        // Where the accessory is in the window, now that WinUI has laid it out.
        try
        {
            auto p = a->accessory->host.TransformToVisual(window->root->host).TransformPoint({0, 0});
            a->accessory->layer_origin = {p.X, p.Y};
        }
        catch (...)
        {
        }
    });
    auto operation = dialog.ShowAsync();
    operation.Completed([weak](auto &&, wf::AsyncStatus) {
        // The dialog has closed; report on a turn of its own.
        post_to_ui([weak] {
            if (auto a = weak.lock()) guarded_void("alert completed", [&] { alert_finished(a); });
        });
    });
}

void show_alert_now(std::shared_ptr<Alert> const &alert)
{
    g_alert_showing = alert;
    Window *window = window_for_alert(alert->window.get());
    if (window)
    {
        alert->shown_over = Ref<Window>(window);
        present(alert, window, window->root->host.XamlRoot());
        return;
    }
    // No window to show it over: a window of its own, as an app-modal
    // alert is on macOS.
    auto own = mux::Window();
    alert->own_window = own;
    own.Title(alert->window_title);
    muxc::Grid grid;
    grid.RequestedTheme(element_theme(app().theme));
    own.Content(grid);
    auto app_window = own.AppWindow();
    if (auto presenter = app_window.Presenter().try_as<muw::OverlappedPresenter>())
    {
        presenter.IsMaximizable(false);
        presenter.IsMinimizable(false);
        presenter.IsResizable(false);
    }
    const double scale = GetDpiForSystem() / 96.0;
    const int32_t width = static_cast<int32_t>(560 * scale), height = static_cast<int32_t>(400 * scale);
    RECT work{};
    SystemParametersInfoW(SPI_GETWORKAREA, 0, &work, 0);
    app_window.MoveAndResize({work.left + (work.right - work.left - width) / 2, work.top + (work.bottom - work.top - height) / 2,
                              width, height});
    std::weak_ptr<Alert> weak = alert;
    auto token = std::make_shared<event_token>();
    *token = grid.Loaded([weak, token](wf::IInspectable const &sender, auto &&) {
        auto grid = sender.as<muxc::Grid>();
        grid.Loaded(*token);
        // The app may have closed the alert meanwhile.
        if (auto a = weak.lock(); a && !a->finished)
            guarded_void("wsu_alert_show", [&] {
                try
                {
                    present(a, nullptr, grid.XamlRoot());
                }
                catch (...)
                {
                    a->chosen = -1;
                    alert_finished(a);
                    throw;
                }
            });
    });
    // Activated only when the app has the foreground already: an alert takes
    // it from no other app (only `wsu_window_show(window, true)` and the user
    // activate a window). Otherwise it is shown in front, inactive, and the
    // user's click activates it.
    // In the background mode, never (note 160).
    DWORD process = 0;
    HWND foreground = GetForegroundWindow();
    if (!background_mode() && foreground && GetWindowThreadProcessId(foreground, &process) &&
        process == GetCurrentProcessId())
        own.Activate();
    else
        app_window.Show(false);
}

/// Timers waiting to fire: a timer nothing holds never fires.
std::vector<mud::DispatcherQueueTimer> &g_timers = *new std::vector<mud::DispatcherQueueTimer>();

/// Runs `function` on the UI thread after `milliseconds`.
void run_later(int milliseconds, std::function<void()> function)
{
    auto timer = app().queue.CreateTimer();
    timer.Interval(std::chrono::milliseconds(milliseconds));
    timer.IsRepeating(false);
    timer.Tick([function = std::move(function)](mud::DispatcherQueueTimer const &t, auto &&) {
        t.Stop();
        g_timers.erase(std::remove(g_timers.begin(), g_timers.end(), t), g_timers.end());
        function();
        loop_activity();
    });
    g_timers.push_back(timer);
    timer.Start();
}

void show_next_alert()
{
    if (g_alert_showing || g_alerts_waiting.empty()) return;
    auto alert = g_alerts_waiting.front();
    g_alerts_waiting.erase(g_alerts_waiting.begin());
    try
    {
        show_alert_now(alert);
    }
    catch (...)
    {
        g_alert_showing = nullptr;
        alert->dialog = nullptr;
        // WinUI refuses a dialog while the last one is still closing: try
        // again shortly, for up to two seconds.
        if (++alert->attempts < 40 && !alert->own_window)
        {
            g_alerts_waiting.insert(g_alerts_waiting.begin(), alert);
            run_later(50, [] { show_next_alert(); });
            return;
        }
        report_exception("wsu_alert_show");
        alert->chosen = -1;
        alert_finished(alert);
    }
}

std::shared_ptr<Alert> make_alert(WSUWindow window_handle, const WSUAlert *info, const char *function)
{
    if (!info)
    {
        set_error(E_INVALIDARG, "%s: the alert is NULL", function);
        return nullptr;
    }
    if (info->button_count < 1 || !info->buttons)
    {
        set_error(E_INVALIDARG, "%s: an alert needs at least one button", function);
        return nullptr;
    }
    Window *window = nullptr;
    if (window_handle)
    {
        window = from_handle<Window>(window_handle, function);
        if (!window) return nullptr;
    }
    Element *accessory = nullptr;
    if (info->accessory)
    {
        accessory = from_handle<Element>(info->accessory, function);
        if (!accessory) return nullptr;
        if (accessory->parent || accessory->window || accessory->layer_window)
        {
            set_error(E_INVALIDARG, "%s: the accessory is already in a tree or shown", function);
            return nullptr;
        }
    }
    auto alert = std::make_shared<Alert>();
    alert->window = Ref<Window>(window);
    alert->style = info->style;
    alert->title = widen(info->title);
    alert->message = widen(info->message);
    alert->suppression_title = widen(info->suppression_title);
    for (int32_t i = 0; i < info->button_count; ++i)
    {
        auto const &button = info->buttons[i];
        if (!button.title || !*button.title)
        {
            set_error(E_INVALIDARG, "%s: button %d has no title", function, i);
            return nullptr;
        }
        Alert::Button entry;
        entry.title = widen(button.title);
        entry.role = button.role;
        // The arrays version 2 added, one entry per button when given.
        entry.enabled = info->button_enabled ? info->button_enabled[i] : true;
        if (info->button_shortcuts)
        {
            entry.shortcut = info->button_shortcuts[i];
            entry.shortcut.modifiers &= ~uint32_t(WSUModifierCapsLock);
        }
        alert->buttons.push_back(std::move(entry));
    }
    alert->suppression_checked = info->suppression_checked;
    alert->window_title = info->window_title ? widen(info->window_title) : app().display_name;
    alert->accessory = Ref<Element>(accessory);
    alert->accessory_size = info->accessory_size;
    return alert;
}

} // namespace

// MARK: File dialogs

namespace {

std::wstring file_dialog_path(IShellItem *item)
{
    PWSTR path = nullptr;
    check_hresult(item->GetDisplayName(SIGDN_FILESYSPATH, &path));
    std::wstring result = path;
    CoTaskMemFree(path);
    return result;
}

/// An item's file system path, or empty for one that has none.
std::wstring file_system_path(IShellItem *item)
{
    PWSTR path = nullptr;
    if (!item || FAILED(item->GetDisplayName(SIGDN_FILESYSPATH, &path)) || !path) return {};
    std::wstring result = path;
    CoTaskMemFree(path);
    while (result.size() > 3 && (result.back() == L'\\' || result.back() == L'/')) result.pop_back();
    return result;
}

bool same_path(std::wstring_view a, std::wstring_view b)
{
    return CompareStringOrdinal(a.data(), static_cast<int>(a.size()), b.data(), static_cast<int>(b.size()), TRUE) == CSTR_EQUAL;
}

/// Whether `inner` is `outer` or inside it.
bool path_within(std::wstring const &inner, std::wstring const &outer)
{
    if (inner.size() < outer.size() || !same_path(std::wstring_view(inner).substr(0, outer.size()), outer)) return false;
    return inner.size() == outer.size() || inner[outer.size()] == L'\\' || outer.back() == L'\\';
}

/// A string of the system's file dialogs (comdlg32), in the user's language,
/// or `fallback` when it is not there as expected.
std::wstring common_dialog_string(UINT id, const wchar_t *fallback, const wchar_t *must_contain = nullptr)
{
    HMODULE module = GetModuleHandleW(L"comdlg32.dll");
    if (!module) module = LoadLibraryExW(L"comdlg32.dll", nullptr, LOAD_LIBRARY_SEARCH_SYSTEM32);
    const wchar_t *text = nullptr;
    const int length = module ? LoadStringW(module, id, reinterpret_cast<LPWSTR>(&text), 0) : 0;
    if (length <= 0 || !text) return fallback;
    std::wstring result(text, static_cast<size_t>(length));
    if (must_contain && result.find(must_contain) == std::wstring::npos) return fallback;
    return result;
}

/// File packages in a file dialog (version 4, W1): folders named with a
/// package type's extension are chosen, never entered. The dialog's own
/// events see the user going into a folder (IFileDialogEvents::
/// OnFolderChanging, for a double click, the confirm button with the folder
/// selected, its name or path typed): going into a package from outside it
/// is refused, and the dialog ends with the package's path, a save dialog
/// first asking whether to replace it. Two cases reach no such event, and
/// are taken before the dialog handles them: several items confirmed in an
/// open dialog that allows it (the dialog drops folders from its results;
/// OnFileOk sees the package among what was selected), and a name typed in a
/// save dialog that, with its extension added, names a package (the dialog
/// itself would refuse to save there): the dialog's confirm command, IDOK,
/// is seen first, and the name given its extension, so that the dialog goes
/// into the package as for its name typed in full.
struct FileDialogPackages : implements<FileDialogPackages, IFileDialogEvents>
{
    /// Without dots, as given.
    std::vector<std::wstring> extensions;
    bool save = false;
    std::wstring default_extension;
    /// The package chosen; the dialog was closed for it.
    std::wstring chosen;
    /// The name the user typed, while the dialog has it with its extension.
    std::wstring typed_name;
    IFileDialog *dialog = nullptr;
    HWND hwnd = nullptr;

    bool is_package(std::wstring const &path) const
    {
        const DWORD attributes = GetFileAttributesW(path.c_str());
        if (attributes == INVALID_FILE_ATTRIBUTES || !(attributes & FILE_ATTRIBUTE_DIRECTORY)) return false;
        const size_t slash = path.find_last_of(L"\\/");
        const std::wstring_view name = slash == std::wstring::npos ? std::wstring_view(path) : std::wstring_view(path).substr(slash + 1);
        for (auto const &extension : extensions)
            if (name.size() > extension.size() + 1 && name[name.size() - extension.size() - 1] == L'.' &&
                same_path(name.substr(name.size() - extension.size()), extension))
                return true;
        return false;
    }

    /// The package that going from `current` (empty when the dialog starts)
    /// to `target` enters from outside: the outermost package at or above
    /// `target` that `current` is not in. Empty when there is none.
    std::wstring package_entered(std::wstring const &target, std::wstring const &current) const
    {
        if (target.empty() || current.empty()) return {};
        for (size_t at = target.find(L'\\'); ; at = target.find(L'\\', at + 1))
        {
            const std::wstring prefix = at == std::wstring::npos ? target : target.substr(0, at);
            if (prefix.size() > 3 && is_package(prefix) && !path_within(current, prefix)) return prefix;
            if (at == std::wstring::npos) return {};
        }
    }

    /// The save dialog's question, over the dialog, in the words the system
    /// uses for a file that exists. A dialog box of the bridge's own: it is
    /// activated only if the app is in front already, and never in the
    /// background mode (note 156, 160).
    bool may_replace(std::wstring const &path) const
    {
        const std::wstring name = path.substr(path.find_last_of(L'\\') + 1);
        std::wstring text = common_dialog_string(257, L"%1 already exists.\nDo you want to replace it?", L"%1");
        text.replace(text.find(L"%1"), 2, name);
        const std::wstring title = common_dialog_string(435, L"Confirm Save As");
        DWORD process = 0;
        HWND foreground = GetForegroundWindow();
        const bool in_front = foreground && GetWindowThreadProcessId(foreground, &process) && process == GetCurrentProcessId();
        std::optional<DialogActivationRefusal> refusal;
        if (background_mode() || !in_front) refusal.emplace();
        return MessageBoxW(hwnd, text.c_str(), title.c_str(), MB_YESNO | MB_ICONWARNING | MB_DEFBUTTON2) == IDYES;
    }

    /// The user chose `package`: true when the dialog ends with it.
    bool choose(std::wstring const &package)
    {
        if (save && !may_replace(package)) return false;
        chosen = package;
        return true;
    }

    HRESULT __stdcall OnFolderChanging(IFileDialog *d, IShellItem *folder) noexcept override
    {
        if (!chosen.empty()) return HRESULT_FROM_WIN32(ERROR_CANCELLED);
        try
        {
            com_ptr<IShellItem> current;
            d->GetFolder(current.put());
            const std::wstring package = package_entered(file_system_path(folder), file_system_path(current.get()));
            if (package.empty())
            {
                typed_name.clear();
                return S_OK;
            }
            if (choose(package))
            {
                d->Close(S_OK);
            }
            else if (!typed_name.empty())
            {
                // Refused: the name is as the user typed it.
                d->SetFileName(typed_name.c_str());
            }
            typed_name.clear();
            return HRESULT_FROM_WIN32(ERROR_CANCELLED);
        }
        catch (...)
        {
            report_exception("wsu_file_dialog_run (a folder changing)");
            return S_OK;
        }
    }

    HRESULT __stdcall OnFileOk(IFileDialog *d) noexcept override
    {
        if (save) return S_OK;
        try
        {
            // What the dialog confirms (typed names, and selected files; it
            // keeps typed folders here too) and what is selected in its view
            // (folders too), which counts when it is what was confirmed.
            std::vector<std::wstring> confirmed, viewed;
            com_ptr<IShellItemArray> items;
            com_ptr<IFileOpenDialog> open;
            if (SUCCEEDED(d->QueryInterface(IID_PPV_ARGS(open.put()))) && SUCCEEDED(open->GetSelectedItems(items.put())) && items)
                append(items.get(), confirmed);
            com_ptr<IServiceProvider> services;
            com_ptr<IFolderView2> view;
            items = nullptr;
            if (SUCCEEDED(d->QueryInterface(IID_PPV_ARGS(services.put()))) &&
                SUCCEEDED(services->QueryService(SID_SFolderView, IID_PPV_ARGS(view.put()))) &&
                SUCCEEDED(view->GetSelection(FALSE, items.put())) && items)
                append(items.get(), viewed);
            const bool view_confirmed = !confirmed.empty() && std::all_of(confirmed.begin(), confirmed.end(), [&](auto const &path) {
                return std::any_of(viewed.begin(), viewed.end(), [&](auto const &v) { return same_path(v, path); });
            });
            std::vector<std::wstring> candidates = confirmed;
            if (view_confirmed) candidates.insert(candidates.end(), viewed.begin(), viewed.end());
            com_ptr<IShellItem> current;
            d->GetFolder(current.put());
            const std::wstring folder = file_system_path(current.get());
            for (auto const &path : candidates)
                if (auto package = package_entered(path, folder); !package.empty())
                {
                    chosen = package;
                    return S_OK;
                }
        }
        catch (...)
        {
            report_exception("wsu_file_dialog_run (confirming)");
        }
        return S_OK;
    }

    static void append(IShellItemArray *items, std::vector<std::wstring> &paths)
    {
        DWORD count = 0;
        items->GetCount(&count);
        for (DWORD i = 0; i < count; ++i)
        {
            com_ptr<IShellItem> item;
            if (SUCCEEDED(items->GetItemAt(i, item.put())))
                if (auto path = file_system_path(item.get()); !path.empty()) paths.push_back(path);
        }
    }

    HRESULT __stdcall OnFolderChange(IFileDialog *d) noexcept override
    {
        // The dialog's window exists by its first folder.
        if (hwnd) return S_OK;
        com_ptr<IOleWindow> window;
        if (FAILED(d->QueryInterface(IID_PPV_ARGS(window.put()))) || FAILED(window->GetWindow(&hwnd)) || !hwnd) return S_OK;
        if (save && !default_extension.empty()) SetWindowSubclass(hwnd, confirming, 1, reinterpret_cast<DWORD_PTR>(this));
        return S_OK;
    }

    /// The save dialog's confirm command, before the dialog handles it: a
    /// name that is no item, but with the extension the dialog adds is a
    /// package, is given its extension.
    static LRESULT CALLBACK confirming(HWND hwnd, UINT message, WPARAM w, LPARAM l, UINT_PTR id, DWORD_PTR data)
    {
        auto self = reinterpret_cast<FileDialogPackages *>(data);
        if (message == WM_NCDESTROY) RemoveWindowSubclass(hwnd, confirming, id);
        else if (message == WM_COMMAND && LOWORD(w) == IDOK && self->dialog)
        {
            try
            {
                self->name_package(self->dialog);
            }
            catch (...)
            {
                report_exception("wsu_file_dialog_run (confirming a name)");
            }
        }
        return DefSubclassProc(hwnd, message, w, l);
    }

    void name_package(IFileDialog *d)
    {
        PWSTR typed = nullptr;
        if (FAILED(d->GetFileName(&typed)) || !typed) return;
        std::wstring name = typed;
        CoTaskMemFree(typed);
        if (name.empty() || name.find_first_of(L"\"*?<>|") != std::wstring::npos) return;
        std::wstring path = name;
        if (PathIsRelativeW(name.c_str()))
        {
            com_ptr<IShellItem> current;
            d->GetFolder(current.put());
            const std::wstring folder = file_system_path(current.get());
            if (folder.empty()) return;
            path = folder + (folder.back() == L'\\' ? L"" : L"\\") + name;
        }
        if (GetFileAttributesW(path.c_str()) != INVALID_FILE_ATTRIBUTES) return;
        if (!is_package(path + L"." + default_extension)) return;
        typed_name = name;
        check_hresult(d->SetFileName((name + L"." + default_extension).c_str()));
    }

    HRESULT __stdcall OnSelectionChange(IFileDialog *) noexcept override { return S_OK; }
    HRESULT __stdcall OnShareViolation(IFileDialog *, IShellItem *, FDE_SHAREVIOLATION_RESPONSE *) noexcept override
    {
        return E_NOTIMPL;
    }
    HRESULT __stdcall OnTypeChange(IFileDialog *) noexcept override { return S_OK; }
    HRESULT __stdcall OnOverwrite(IFileDialog *, IShellItem *, FDE_OVERWRITE_RESPONSE *) noexcept override
    {
        return E_NOTIMPL;
    }
};

/// The owners of the file dialogs shown now, innermost last.
std::vector<HWND> g_file_dialog_owners;

} // namespace

// MARK: The colour panel

namespace {

/// The shared colour panel: WinUI's ColorPicker in a small tool window of
/// its own, made when it is first shown and hidden, not closed, after.
struct ColorPanel
{
    mux::Window window{nullptr};
    muxc::ColorPicker picker{nullptr};
    void (*changed)(void *, WSUColor) = nullptr;
    void *context = nullptr;
    bool supports_alpha = false;
    /// A colour the bridge sets is not the user's.
    bool setting = false;
};

ColorPanel &color_panel()
{
    // Never destroyed: its WinUI objects must not outlive WinUI at exit.
    static ColorPanel *panel = new ColorPanel();
    return *panel;
}

WSUColor from_color(winrt::Windows::UI::Color c)
{
    return {c.R / 255.0f, c.G / 255.0f, c.B / 255.0f, c.A / 255.0f};
}

void make_color_panel()
{
    auto &panel = color_panel();
    if (panel.window) return;
    panel.window = mux::Window();
    panel.window.Title(L"Colors");
    panel.picker = muxc::ColorPicker();
    panel.picker.IsMoreButtonVisible(false);
    panel.picker.IsColorChannelTextInputVisible(true);
    panel.picker.IsHexInputVisible(true);
    panel.picker.Margin(mux::ThicknessHelper::FromUniformLength(16));
    panel.picker.ColorChanged([](muxc::ColorPicker const &, muxc::ColorChangedEventArgs const &args) {
        auto &p = color_panel();
        if (p.setting || !p.changed) return;
        WSUColor color = from_color(args.NewColor());
        if (!p.supports_alpha) color.alpha = 1;
        p.changed(p.context, color);
    });
    muxc::ScrollViewer scroll;
    scroll.Content(panel.picker);
    muxc::Grid grid;
    grid.RequestedTheme(element_theme(app().theme));
    grid.Children().Append(scroll);
    panel.window.Content(grid);
    auto app_window = panel.window.AppWindow();
    auto presenter = muw::OverlappedPresenter::CreateForToolWindow();
    app_window.SetPresenter(presenter);
    presenter.IsMaximizable(false);
    presenter.IsMinimizable(false);
    app_window.IsShownInSwitchers(false);
    // Closing it hides it: the panel is shared and lives as long as the app.
    app_window.Closing([](muw::AppWindow const &window, muw::AppWindowClosingEventArgs const &args) {
        if (app().terminating) return;
        args.Cancel(true);
        window.Hide();
    });
    const double scale = GetDpiForSystem() / 96.0;
    const int32_t width = static_cast<int32_t>(360 * scale), height = static_cast<int32_t>(600 * scale);
    RECT work{};
    SystemParametersInfoW(SPI_GETWORKAREA, 0, &work, 0);
    app_window.MoveAndResize({work.right - width - static_cast<int32_t>(24 * scale), work.top + static_cast<int32_t>(80 * scale),
                              width, height});
}

} // namespace

bool alert_shown_over(Window const *window)
{
    auto const &alert = g_alert_showing;
    return window && alert && !alert->finished && alert->shown_over.get() == window;
}

bool dialog_shown_for(Window const *window, HWND hwnd)
{
    if (!window || !hwnd) return false;
    // Activation can name a window inside the dialog rather than the dialog:
    // moving to the colour panel as the user works in it, it names one of
    // the input-site windows WinUI keeps inside the panel (measured). The
    // dialog is the window's root.
    HWND root = GetAncestor(hwnd, GA_ROOT);
    if (!root) root = hwnd;
    // The colour panel, shared by the app's windows.
    if (auto const &panel = color_panel().window)
    {
        HWND panel_hwnd = nullptr;
        if (SUCCEEDED(panel.as<IWindowNative>()->get_WindowHandle(&panel_hwnd)) && panel_hwnd == root) return true;
    }
    // A file dialog the window owns, while it is shown.
    return std::find(g_file_dialog_owners.begin(), g_file_dialog_owners.end(), window->hwnd) != g_file_dialog_owners.end() &&
           GetWindow(root, GW_OWNER) == window->hwnd;
}

} // namespace wsu

using namespace wsu;

// MARK: Alerts

namespace {

WSUAlertSession present_alert(WSUWindow window, const WSUAlert *info, void (*completed)(void *, int32_t, bool),
                              void *context, const char *function)
{
    auto alert = make_alert(window, info, function);
    if (!alert) return nullptr;
    return guarded(function, WSUAlertSession(nullptr), [&]() -> WSUAlertSession {
        auto session = std::make_unique<AlertSessionObject>();
        session->alert = alert;
        alert->completed = completed;
        alert->context = context;
        g_alerts_waiting.push_back(alert);
        // Shown on a later turn, so that `completed` never runs inside this call.
        post_to_ui([] { show_next_alert(); });
        return to_handle<WSUAlertSession>(session.release());
    });
}

} // namespace

extern "C" WSU_API WSUAlertSession wsu_alert_present(WSUWindow window, const WSUAlert *info,
                                                     void (*completed)(void *context, int32_t button_index, bool suppressed),
                                                     void *context)
{
    WSU_UI_THREAD();
    return present_alert(window, info, completed, context, __func__);
}

extern "C" WSU_API WSUStatus wsu_alert_show(WSUWindow window, const WSUAlert *info,
                                            void (*completed)(void *context, int32_t button_index, bool suppressed),
                                            void *context)
{
    WSU_UI_THREAD();
    // `wsu_alert_present` with the handle released at once.
    WSUAlertSession session = present_alert(window, info, completed, context, __func__);
    if (!session) return E_INVALIDARG;
    wsu_release(session);
    return 0;
}

extern "C" WSU_API void wsu_alert_dismiss(WSUAlertSession handle, int32_t button_index)
{
    WSU_UI_THREAD();
    auto session = from_handle<AlertSessionObject>(handle, __func__);
    if (!session) return;
    guarded_void(__func__, [&] {
        auto alert = session->alert;
        if (!alert || alert->finished || alert->dismissed_by_app) return;
        alert->dismissed_by_app = true;
        alert->app_index = button_index;
        alert->chosen = button_index;
        auto &waiting = g_alerts_waiting;
        if (auto at = std::find(waiting.begin(), waiting.end(), alert); at != waiting.end())
        {
            // Still waiting its turn: taken out of the queue, and reported now.
            waiting.erase(at);
            alert_finished(alert);
            return;
        }
        if (alert->dialog)
        {
            // Shown, or opening: the dialog closes, and reports on a later
            // turn as any closing does (or once it has opened).
            alert->dialog.Hide();
            return;
        }
        // Waiting for a window of its own to load.
        alert_finished(alert);
    });
}

extern "C" WSU_API int32_t wsu_alert_run_modal(WSUWindow window, const WSUAlert *info, bool *suppressed)
{
    WSU_UI_THREAD();
    if (suppressed) *suppressed = false;
    auto alert = make_alert(window, info, __func__);
    if (!alert) return -1;
    return guarded(__func__, int32_t(-1), [&]() -> int32_t {
        ModalLoop loop;
        alert->modal = &loop;
        g_alerts_waiting.push_back(alert);
        show_next_alert();
        modal_loop_run(loop);
        alert->modal = nullptr;
        if (suppressed) *suppressed = alert->suppressed;
        return alert->chosen;
    });
}

// MARK: File dialogs

extern "C" WSU_API bool wsu_file_dialog_run(WSUWindow parent_handle, WSUFileDialog *dialog,
                                            void (*receive)(void *context, const char *path), void *context)
{
    WSU_UI_THREAD();
    if (!dialog)
    {
        set_error(E_INVALIDARG, "wsu_file_dialog_run: the dialog is NULL");
        return false;
    }
    if (dialog->type_count < 0 || (dialog->type_count > 0 && !dialog->types) || dialog->option_count < 0 ||
        (dialog->option_count > 0 && (!dialog->option_titles || !dialog->option_values)))
    {
        set_error(E_INVALIDARG, "wsu_file_dialog_run: invalid file types or options");
        return false;
    }
    Window *parent = nullptr;
    if (parent_handle)
    {
        parent = from_handle<Window>(parent_handle, __func__);
        if (!parent) return false;
    }
    return guarded(__func__, false, [&]() -> bool {
        const bool save = dialog->is_save;
        com_ptr<IFileDialog> files;
        if (save) files = create_instance<IFileDialog>(CLSID_FileSaveDialog);
        else files = create_instance<IFileDialog>(CLSID_FileOpenDialog);
        FILEOPENDIALOGOPTIONS options = 0;
        check_hresult(files->GetOptions(&options));
        options |= FOS_FORCEFILESYSTEM;
        if (!save)
        {
            if (dialog->can_choose_directories && !dialog->can_choose_files) options |= FOS_PICKFOLDERS;
            if (dialog->allows_multiple) options |= FOS_ALLOWMULTISELECT;
        }
        else if (dialog->type_count > 0 && !dialog->allows_other_types)
        {
            options |= FOS_STRICTFILETYPES;
        }
        check_hresult(files->SetOptions(options));
        if (dialog->title && *dialog->title) check_hresult(files->SetTitle(widen(dialog->title).c_str()));
        if (dialog->prompt && *dialog->prompt) check_hresult(files->SetOkButtonLabel(widen(dialog->prompt).c_str()));
        if (dialog->file_name && *dialog->file_name) check_hresult(files->SetFileName(widen(dialog->file_name).c_str()));
        if (dialog->directory && *dialog->directory)
        {
            std::wstring directory = widen(dialog->directory);
            if (directory.rfind(L"file:", 0) == 0)
            {
                wchar_t path[MAX_PATH * 4];
                DWORD length = static_cast<DWORD>(std::size(path));
                if (SUCCEEDED(PathCreateFromUrlW(directory.c_str(), path, &length, 0))) directory = path;
            }
            std::replace(directory.begin(), directory.end(), L'/', L'\\');
            com_ptr<IShellItem> folder;
            if (SUCCEEDED(SHCreateItemFromParsingName(directory.c_str(), nullptr, IID_PPV_ARGS(folder.put()))))
                files->SetFolder(folder.get());
        }

        // File types: one entry per type, then everything when other types
        // are allowed.
        std::vector<std::wstring> names, patterns;
        for (int32_t i = 0; i < dialog->type_count && !(dialog->can_choose_directories && !dialog->can_choose_files); ++i)
        {
            auto const &type = dialog->types[i];
            std::wstring pattern;
            for (int32_t e = 0; e < type.extension_count && type.extensions; ++e)
            {
                if (!type.extensions[e] || !*type.extensions[e]) continue;
                if (!pattern.empty()) pattern += L";";
                pattern += L"*." + widen(type.extensions[e]);
            }
            if (pattern.empty()) continue;
            names.push_back(type.name && *type.name ? widen(type.name) : pattern);
            patterns.push_back(pattern);
        }
        if (!patterns.empty())
        {
            if (dialog->allows_other_types)
            {
                names.push_back(L"All files");
                patterns.push_back(L"*.*");
            }
            std::vector<COMDLG_FILTERSPEC> specs;
            for (size_t i = 0; i < patterns.size(); ++i) specs.push_back({names[i].c_str(), patterns[i].c_str()});
            check_hresult(files->SetFileTypes(static_cast<UINT>(specs.size()), specs.data()));
            check_hresult(files->SetFileTypeIndex(1));
            if (save)
            {
                // The first type's first extension is added to a name typed without one.
                std::wstring first = patterns[0].substr(2, patterns[0].find(L';') == std::wstring::npos
                                                               ? std::wstring::npos
                                                               : patterns[0].find(L';') - 2);
                files->SetDefaultExtension(first.c_str());
            }
        }

        // The message and the added check boxes.
        com_ptr<IFileDialogCustomize> customize = files.try_as<IFileDialogCustomize>();
        constexpr DWORD message_id = 1000, first_option_id = 1001;
        if (customize)
        {
            if (dialog->message && *dialog->message) customize->AddText(message_id, widen(dialog->message).c_str());
            for (int32_t i = 0; i < dialog->option_count; ++i)
            {
                const char *title = dialog->option_titles[i];
                customize->AddCheckButton(first_option_id + static_cast<DWORD>(i), widen(title ? title : "").c_str(),
                                          dialog->option_values[i] ? TRUE : FALSE);
            }
        }

        // File packages (version 4): only in a dialog that chooses files or
        // saves; one that chooses folders treats a package as any folder.
        com_ptr<FileDialogPackages> packages;
        DWORD packages_cookie = 0;
        if (!(options & FOS_PICKFOLDERS))
        {
            for (int32_t i = 0; i < dialog->type_count; ++i)
            {
                auto const &type = dialog->types[i];
                if (!type.is_package) continue;
                for (int32_t e = 0; e < type.extension_count && type.extensions; ++e)
                    if (type.extensions[e] && *type.extensions[e])
                    {
                        if (!packages) packages = make_self<FileDialogPackages>();
                        packages->extensions.push_back(widen(type.extensions[e]));
                    }
            }
            if (packages)
            {
                packages->save = save;
                packages->dialog = files.get();
                if (save && !patterns.empty())
                    packages->default_extension = patterns[0].substr(2, patterns[0].find(L';') == std::wstring::npos
                                                                            ? std::wstring::npos
                                                                            : patterns[0].find(L';') - 2);
                check_hresult(files->Advise(packages.get(), &packages_cookie));
            }
        }

        HWND owner = parent && !parent->closed ? parent->hwnd : nullptr;
        if (!owner)
            for (auto w : app().windows)
                if (w->active && !w->closed) owner = w->hwnd;
        // Show runs the dialog's own message loop, which also runs posted
        // functions, watched events and the app's other windows. Meanwhile
        // activation moving to the dialog keeps the owner's popovers (V8).
        g_file_dialog_owners.push_back(owner);
        const HRESULT shown = files->Show(owner);
        g_file_dialog_owners.erase(std::find(g_file_dialog_owners.begin(), g_file_dialog_owners.end(), owner));
        if (packages)
        {
            files->Unadvise(packages_cookie);
            packages->dialog = nullptr;
        }
        if (customize)
        {
            for (int32_t i = 0; i < dialog->option_count; ++i)
            {
                BOOL checked = dialog->option_values[i] ? TRUE : FALSE;
                customize->GetCheckButtonState(first_option_id + static_cast<DWORD>(i), &checked);
                dialog->option_values[i] = checked != FALSE;
            }
        }
        std::vector<std::wstring> paths;
        if (packages && !packages->chosen.empty())
        {
            // A package, the one path whatever else was selected with it.
            if (receive) receive(context, narrow(packages->chosen).c_str());
            return true;
        }
        if (shown == HRESULT_FROM_WIN32(ERROR_CANCELLED)) return false;
        check_hresult(shown);
        if (!save && (options & FOS_ALLOWMULTISELECT))
        {
            com_ptr<IShellItemArray> items;
            check_hresult(files.as<IFileOpenDialog>()->GetResults(items.put()));
            DWORD count = 0;
            check_hresult(items->GetCount(&count));
            for (DWORD i = 0; i < count; ++i)
            {
                com_ptr<IShellItem> item;
                check_hresult(items->GetItemAt(i, item.put()));
                paths.push_back(file_dialog_path(item.get()));
            }
        }
        else
        {
            com_ptr<IShellItem> item;
            check_hresult(files->GetResult(item.put()));
            paths.push_back(file_dialog_path(item.get()));
        }
        if (receive)
            for (auto const &path : paths) receive(context, narrow(path).c_str());
        return true;
    });
}

// MARK: The colour panel

extern "C" WSU_API void wsu_color_panel_show(WSUColor initial, bool supports_alpha,
                                             void (*changed)(void *context, WSUColor color), void *context)
{
    WSU_UI_THREAD();
    guarded_void(__func__, [&] {
        make_color_panel();
        auto &panel = color_panel();
        panel.changed = changed;
        panel.context = context;
        panel.supports_alpha = supports_alpha;
        panel.setting = true;
        panel.picker.IsAlphaEnabled(supports_alpha);
        WSUColor shown = initial;
        if (!supports_alpha) shown.alpha = 1;
        panel.picker.Color(to_color(shown));
        panel.setting = false;
        // Shown without taking activation from the app's window, as macOS
        // orders its colour panel to the front.
        panel.window.AppWindow().Show(false);
    });
}

extern "C" WSU_API void wsu_color_panel_hide(void)
{
    WSU_UI_THREAD();
    guarded_void(__func__, [&] {
        auto &panel = color_panel();
        if (panel.window) panel.window.AppWindow().Hide();
    });
}

// MARK: Testing

/// Not part of the interface. The user picks `color` in the colour panel,
/// as dragging its colour spectrum or typing its value would. Fails when the
/// panel is not shown.
extern "C" __declspec(dllexport) WSUStatus wsu_testing_color_panel(WSUColor color)
{
    WSU_UI_THREAD();
    return guarded(__func__, WSUStatus(E_FAIL), [&]() -> WSUStatus {
        auto &panel = color_panel();
        if (!panel.window || !panel.window.AppWindow().IsVisible())
        {
            set_error(E_NOT_VALID_STATE, "wsu_testing_color_panel: the colour panel is not shown");
            return E_NOT_VALID_STATE;
        }
        panel.picker.Color(to_color(color));
        return 0;
    });
}

/// Not part of the interface. Acts on an alert shown with wsu_alert_present
/// as the user would, or reads what it shows. `action` 0 presses the key
/// `value` with `modifiers` through the dialog's own key handling (posted
/// keys carry no modifiers): 1 when it chose a button, 0 when a shortcut took
/// it without choosing, -1 when it was left to the dialog. 1 tells whether
/// the button at index `value` is shown enabled (1 or 0). 2 copies the name
/// assistive technology reads for the dialog into `buffer`. 3 tells whether
/// the suppression check box is shown checked. -2 when the alert is not on
/// screen.
extern "C" __declspec(dllexport) int32_t wsu_testing_alert(WSUAlertSession handle, int32_t action, uint32_t value,
                                                           uint32_t modifiers, char *buffer, int32_t capacity)
{
    WSU_UI_THREAD();
    auto session = from_handle<AlertSessionObject>(handle, __func__);
    if (!session) return -3;
    return guarded(__func__, int32_t(-3), [&]() -> int32_t {
        auto alert = session->alert;
        if (!alert || !alert->dialog || alert->finished) return -2;
        auto const &dialog = alert->dialog;
        switch (action)
        {
        case 0:
            switch (alert_key(alert, value, modifiers))
            {
            case AlertKey::Chose: return 1;
            case AlertKey::Taken: return 0;
            default: return -1;
            }
        case 1: {
            const int32_t index = static_cast<int32_t>(value);
            const wchar_t *part = index == alert->primary     ? L"PrimaryButton"
                                  : index == alert->secondary ? L"SecondaryButton"
                                  : index == alert->close     ? L"CloseButton"
                                                              : nullptr;
            if (part)
            {
                if (auto button = find_named_descendant(dialog, part).try_as<muxc::Control>()) return button.IsEnabled() ? 1 : 0;
                return -2;
            }
            for (auto const &[at, button] : alert->extra_buttons)
                if (at == index) return button.IsEnabled() ? 1 : 0;
            return -2;
        }
        case 2:
            if (buffer && capacity > 0)
                std::snprintf(buffer, static_cast<size_t>(capacity), "%s",
                              narrow(muxa::AutomationProperties::GetName(dialog)).c_str());
            return 0;
        case 3:
            return alert->suppression && unbox_value_or<bool>(alert->suppression.IsChecked(), false) ? 1 : 0;
        default:
            return -3;
        }
    });
}
