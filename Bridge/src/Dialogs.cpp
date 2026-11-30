// Dialogs.cpp: the modal loop, alerts, file dialogs and the colour panel.
#include "pch.h"
#include "Internal.h"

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
struct Alert : std::enable_shared_from_this<Alert>
{
    Ref<Window> window;
    std::wstring title, message, suppression_title;
    WSUAlertStyle style = WSUAlertStyleInformational;
    std::vector<std::pair<std::wstring, WSUAlertButtonRole>> buttons;
    Ref<Element> accessory;
    WSUSize accessory_size{};
    void (*completed)(void *, int32_t, bool) = nullptr;
    void *context = nullptr;

    muxc::ContentDialog dialog{nullptr};
    muxc::CheckBox suppression{nullptr};
    /// The button index each of the dialog's results stands for.
    int32_t primary = -1, secondary = -1, close = -1;
    /// A button of the extra row, once chosen.
    int32_t extra_chosen = -1;
    int32_t chosen = -1;
    bool suppressed = false;
    bool finished = false;
    int attempts = 0;
    ModalLoop *modal = nullptr;
    /// A window made to hold an alert that has none.
    mux::Window own_window{nullptr};
};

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
        content.Children().Append(alert->suppression);
    }

    // Buttons, in Windows' order.
    std::vector<int32_t> extras;
    for (int32_t i = 0; i < static_cast<int32_t>(alert->buttons.size()); ++i)
    {
        const auto role = alert->buttons[static_cast<size_t>(i)].second;
        if (role == WSUAlertButtonCancel && alert->close < 0) alert->close = i;
        else if (alert->primary < 0) alert->primary = i;
        else if (alert->secondary < 0) alert->secondary = i;
        else extras.push_back(i);
    }
    auto title_of = [&](int32_t i) { return hstring(alert->buttons[static_cast<size_t>(i)].first); };
    if (alert->primary >= 0) dialog.PrimaryButtonText(title_of(alert->primary));
    if (alert->secondary >= 0) dialog.SecondaryButtonText(title_of(alert->secondary));
    if (alert->close >= 0) dialog.CloseButtonText(title_of(alert->close));
    for (int32_t i = 0; i < static_cast<int32_t>(alert->buttons.size()); ++i)
    {
        if (alert->buttons[static_cast<size_t>(i)].second != WSUAlertButtonDefault) continue;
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
        switch (args.Result())
        {
        case muxc::ContentDialogResult::Primary: a->chosen = a->primary; break;
        case muxc::ContentDialogResult::Secondary: a->chosen = a->secondary; break;
        default: a->chosen = a->extra_chosen >= 0 ? a->extra_chosen : a->close; break;
        }
        // Escape with no cancel button: an alert closes only by a button.
        if (a->chosen < 0) args.Cancel(true);
    });
    dialog.Opened([weak, window = Ref<Window>(window)](auto &&, auto &&) {
        auto a = weak.lock();
        if (!a || !a->accessory || !window) return;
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
        present(alert, window, window->root->host.XamlRoot());
        return;
    }
    // No window to show it over: a window of its own, as an app-modal
    // alert is on macOS.
    auto own = mux::Window();
    alert->own_window = own;
    own.Title(app().display_name);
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
        if (auto a = weak.lock())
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
    own.Activate();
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
        alert->buttons.emplace_back(widen(button.title), button.role);
    }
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

} // namespace wsu

using namespace wsu;

// MARK: Alerts

extern "C" WSU_API WSUStatus wsu_alert_show(WSUWindow window, const WSUAlert *info,
                                            void (*completed)(void *context, int32_t button_index, bool suppressed),
                                            void *context)
{
    WSU_UI_THREAD();
    auto alert = make_alert(window, info, __func__);
    if (!alert) return E_INVALIDARG;
    return guarded(__func__, WSUStatus(E_FAIL), [&]() -> WSUStatus {
        alert->completed = completed;
        alert->context = context;
        g_alerts_waiting.push_back(alert);
        // Shown on a later turn, so that `completed` never runs inside this call.
        post_to_ui([] { show_next_alert(); });
        return 0;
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

        HWND owner = parent && !parent->closed ? parent->hwnd : nullptr;
        if (!owner)
            for (auto w : app().windows)
                if (w->active && !w->closed) owner = w->hwnd;
        // Show runs the dialog's own message loop, which also runs posted
        // functions, watched events and the app's other windows.
        const HRESULT shown = files->Show(owner);
        if (customize)
        {
            for (int32_t i = 0; i < dialog->option_count; ++i)
            {
                BOOL checked = dialog->option_values[i] ? TRUE : FALSE;
                customize->GetCheckButtonState(first_option_id + static_cast<DWORD>(i), &checked);
                dialog->option_values[i] = checked != FALSE;
            }
        }
        if (shown == HRESULT_FROM_WIN32(ERROR_CANCELLED)) return false;
        check_hresult(shown);
        std::vector<std::wstring> paths;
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
