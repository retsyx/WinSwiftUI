// DialogTests.cpp: popovers and sheets, alerts, file dialogs and the colour
// panel.
//
// Alerts and file dialogs are answered through UI Automation from a thread
// of the test's own, as assistive technology would answer them; a file
// dialog only ever sees a temporary folder the test made. Pointer input goes
// through `wsu_testing_pointer`, and the colour panel's choice through
// `wsu_testing_color_panel`. Every dialog is closed by the test itself.
#include "TestSupport.h"

namespace bridge_tests {

namespace {

using TestingPointer = WSUStatus (*)(WSUWindow, int32_t, WSUPoint, uint32_t);
using TestingColorPanel = WSUStatus (*)(WSUColor);

TestingPointer testing_pointer()
{
    static auto function =
        reinterpret_cast<TestingPointer>(GetProcAddress(GetModuleHandleW(L"WSUBridge.dll"), "wsu_testing_pointer"));
    return function;
}

TestingColorPanel testing_color_panel()
{
    static auto function = reinterpret_cast<TestingColorPanel>(
        GetProcAddress(GetModuleHandleW(L"WSUBridge.dll"), "wsu_testing_color_panel"));
    return function;
}

std::vector<std::string> g_log;

std::string take_log()
{
    std::string text;
    for (auto const &entry : g_log)
    {
        if (!text.empty()) text += ",";
        text += entry;
    }
    g_log.clear();
    return text;
}

Task wait_until(std::function<bool()> done, int milliseconds)
{
    for (int waited = 0; waited < milliseconds && !done(); waited += 50) co_await Delay{50};
}

/// Logs "name.down(x, y)" and "name.up(x, y)" and handles them.
WSUElement logging(WSURect frame, WSUColor color, const char *name)
{
    WSUElement element = container(frame, color);
    WSUInputCallbacks callbacks{};
    callbacks.context = const_cast<char *>(name);
    callbacks.pointer_down = [](void *c, const WSUPointerEvent *e) {
        char text[96];
        std::snprintf(text, sizeof text, "%s.down(%.0f, %.0f)", static_cast<const char *>(c), e->location.x, e->location.y);
        g_log.push_back(text);
        return true;
    };
    callbacks.pointer_up = [](void *c, const WSUPointerEvent *e) {
        char text[96];
        std::snprintf(text, sizeof text, "%s.up(%.0f, %.0f)", static_cast<const char *>(c), e->location.x, e->location.y);
        g_log.push_back(text);
        return true;
    };
    callbacks.key_down = [](void *c, const WSUKeyEvent *) {
        g_log.push_back(std::string(static_cast<const char *>(c)) + ".key");
        return true;
    };
    wsu_element_set_input_callbacks(element, &callbacks);
    return element;
}

void click(WSUWindow window, double x, double y)
{
    testing_pointer()(window, 0, {x, y}, WSUPointerButtonPrimary);
    testing_pointer()(window, 2, {x, y}, WSUPointerButtonPrimary);
}

HWND input_site_of(HWND top)
{
    return own_input_site(top);
}

/// A top-level window of this process with the class and title given
/// (either may be NULL), visible or not (TestSupport.h).
HWND own_window(const wchar_t *class_name, const wchar_t *title, bool visible_only)
{
    return find_own_window(class_name, title, visible_only);
}
// MARK: UI Automation, from a thread of its own

struct Automation
{
    IUIAutomation *uia = nullptr;
    Automation()
    {
        CoInitializeEx(nullptr, COINIT_MULTITHREADED);
        CoCreateInstance(__uuidof(CUIAutomation), nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&uia));
    }
    ~Automation()
    {
        if (uia) uia->Release();
        CoUninitialize();
    }

    /// The first element under `hwnd` whose property is `value`, waiting up
    /// to `milliseconds` for it to appear.
    IUIAutomationElement *find(HWND hwnd, PROPERTYID property, const wchar_t *value, int milliseconds = 3000)
    {
        if (!uia || !hwnd) return nullptr;
        for (int waited = 0; waited <= milliseconds; waited += 100)
        {
            IUIAutomationElement *root = nullptr, *found = nullptr;
            IUIAutomationCondition *condition = nullptr;
            VARIANT v;
            VariantInit(&v);
            v.vt = VT_BSTR;
            v.bstrVal = SysAllocString(value);
            if ((root = own_automation_root(uia, hwnd)) != nullptr &&
                SUCCEEDED(uia->CreatePropertyCondition(property, v, &condition)))
                root->FindFirst(TreeScope_Descendants, condition, &found);
            VariantClear(&v);
            if (condition) condition->Release();
            if (root) root->Release();
            if (found) return found;
            Sleep(100);
        }
        return nullptr;
    }

    bool invoke(HWND hwnd, PROPERTYID property, const wchar_t *value)
    {
        IUIAutomationElement *element = find(hwnd, property, value);
        if (!element) return false;
        IUIAutomationInvokePattern *pattern = nullptr;
        AssistiveCall acting;
        bool done = SUCCEEDED(element->GetCurrentPatternAs(UIA_InvokePatternId, IID_PPV_ARGS(&pattern))) && pattern &&
                    SUCCEEDED(pattern->Invoke());
        if (pattern) pattern->Release();
        element->Release();
        return done;
    }

    bool toggle(HWND hwnd, const wchar_t *name)
    {
        IUIAutomationElement *element = find(hwnd, UIA_NamePropertyId, name);
        if (!element) return false;
        IUIAutomationTogglePattern *pattern = nullptr;
        AssistiveCall acting;
        bool done = SUCCEEDED(element->GetCurrentPatternAs(UIA_TogglePatternId, IID_PPV_ARGS(&pattern))) && pattern &&
                    SUCCEEDED(pattern->Toggle());
        if (pattern) pattern->Release();
        element->Release();
        return done;
    }
};

/// Runs `body` on a thread of its own after `delay` milliseconds.
void later(int delay, std::function<void()> body)
{
    std::thread([delay, body = std::move(body)] {
        Sleep(static_cast<DWORD>(delay));
        body();
    }).detach();
}

struct AlertResult
{
    int calls = 0;
    int32_t index = -2;
    bool suppressed = false;
};

/// Alerts answered so far, counted across threads, and whether a thread is
/// still answering one.
std::atomic<int> g_answers{0};
std::atomic<bool> g_answering{false};

void alert_completed(void *c, int32_t index, bool suppressed)
{
    auto r = static_cast<AlertResult *>(c);
    r->calls++;
    r->index = index;
    r->suppressed = suppressed;
    ++g_answers;
}

/// From a thread of its own: presses the alert button named `name` in the
/// window until an alert has been answered. WinUI keeps a closing dialog's
/// elements a little while, so a press may land on the last alert and do
/// nothing; it is repeated. Ticks `check_box` first, once.
void answer_alert(HWND hwnd, const wchar_t *name, const wchar_t *check_box = nullptr)
{
    const int start = g_answers;
    g_answering = true;
    later(500, [hwnd, name, check_box, start] {
        struct Done
        {
            ~Done() { g_answering = false; }
        } done;
        Automation a;
        if (check_box) a.toggle(hwnd, check_box);
        for (int waited = 0; waited < 8000 && g_answers == start; waited += 400)
        {
            a.invoke(hwnd, UIA_NamePropertyId, name);
            Sleep(400);
        }
    });
}

} // namespace

// MARK: Popovers and sheets

Task scenario_presentations()
{
    if (!check(testing_pointer() != nullptr, "the bridge exports its test-only pointer entry")) co_return;
    const wchar_t *title = L"WSU bridge presentation test";
    WSUWindow window = wsu_window_create(WSUWindowStyleTitled | WSUWindowStyleClosable, nullptr);
    wsu_window_set_title(window, "WSU bridge presentation test");
    wsu_window_set_content_size(window, {400, 300});
    wsu_window_set_frame(window, {100, 100, wsu_window_frame(window).width, wsu_window_frame(window).height});
    WSUElement root = wsu_window_root(window);
    wsu_element_set_background(root, white);
    WSUElement behind = logging({0, 0, 400, 300}, white, "behind");
    wsu_element_insert_child(root, behind, -1);
    WSUElement anchor = container({100, 100, 50, 20}, {0.8f, 0.8f, 0.8f, 1});
    wsu_element_insert_child(root, anchor, -1);
    WSUElement content = logging({0, 0, 80, 40}, red, "content");

    static int dismissals = 0;
    auto dismissed = [](void *) { ++dismissals; };
    check(wsu_popover_show(content, {80, 40}, anchor, {0, 0, 50, 20}, WSUEdgeBottom, dismissed, nullptr) != 0,
          "a popover needs its anchor in a visible window: %s", wsu_last_error_message());
    wsu_window_show(window, false);
    co_await Delay{400};
    check(wsu_popover_show(anchor, {10, 10}, anchor, {}, WSUEdgeTop, dismissed, nullptr) != 0,
          "content already in a tree is refused: %s", wsu_last_error_message());

    // Beside its anchor, centred along the preferred edge.
    const WSUStatus shown = wsu_popover_show(content, {80, 40}, anchor, {0, 0, 50, 20}, WSUEdgeBottom, dismissed, nullptr);
    check(shown == 0, "the popover is shown %s", shown ? wsu_last_error_message() : "");
    check(wsu_element_window(content) == window, "its content is in the anchor's window");
    WSUPoint p = wsu_element_convert_to_window(content, {1, 2});
    check(p.x == 86 && p.y == 122, "under the anchor, centred: (1, 2) is at (%.0f, %.0f) in the window", p.x, p.y);
    co_await Delay{200};
    {
        Render render{root, 400};
        Pixels pixels = co_await render;
        check(close_to(pixels.at(100, 140), 255, 0, 0), "the root's render shows the popover's content: %s",
              describe(pixels.at(100, 140)).c_str());
    }
    click(window, 90, 130);
    check(take_log() == "content.down(5, 10),content.up(5, 10)", "a click inside goes to the content");
    click(window, 10, 10);
    check(dismissals == 1 && take_log().empty(), "a press outside dismisses it at once and goes nowhere (%d)", dismissals);
    check(wsu_element_window(content) == nullptr, "the dismissed content is in no window");
    click(window, 10, 10);
    check(take_log() == "behind.down(10, 10),behind.up(10, 10)", "the next click reaches what is behind");

    // Size changes keep it centred; the other edges.
    wsu_popover_show(content, {80, 40}, anchor, {0, 0, 50, 20}, WSUEdgeBottom, dismissed, nullptr);
    wsu_popover_set_content_size(content, {100, 50});
    p = wsu_element_convert_to_window(content, {0, 0});
    check(p.x == 75 && p.y == 120, "a new size stays centred: (%.0f, %.0f)", p.x, p.y);
    wsu_popover_dismiss(content);
    check(dismissals == 1, "dismissed is not called inside wsu_popover_dismiss");
    co_await NextTurn{};
    check(dismissals == 2, "dismissed comes on a later turn (%d)", dismissals);
    const struct
    {
        WSUEdge edge;
        double x, y;
    } edges[] = {{WSUEdgeTop, 85, 60}, {WSUEdgeLeading, 20, 90}, {WSUEdgeTrailing, 150, 90}};
    for (auto const &e : edges)
    {
        wsu_popover_show(content, {80, 40}, anchor, {0, 0, 50, 20}, e.edge, dismissed, nullptr);
        p = wsu_element_convert_to_window(content, {0, 0});
        check(p.x == e.x && p.y == e.y, "edge %d: at (%.0f, %.0f)", static_cast<int>(e.edge), p.x, p.y);
        wsu_popover_dismiss(content);
    }
    co_await NextTurn{};

    // An unhandled Escape dismisses the front popover.
    dismissals = 0;
    wsu_popover_show(content, {80, 40}, anchor, {0, 0, 50, 20}, WSUEdgeBottom, dismissed, nullptr);
    HWND input = input_site_of(own_window(nullptr, title, false));
    post_to_own(input, WM_KEYDOWN, VK_ESCAPE, 0x00010001);
    post_to_own(input, WM_KEYUP, VK_ESCAPE, 0xC0010001);
    co_await wait_until([] { return dismissals > 0; }, 1000);
    check(dismissals == 1, "an unhandled Escape dismisses the popover (%d)", dismissals);
    g_log.clear();

    // A sheet: at the top, centred; it takes the window's input.
    WSUElement sheet = logging({0, 0, 200, 100}, blue, "sheet");
    check(wsu_sheet_show(window, sheet, {200, 100}) == 0, "the sheet is shown");
    WSUElement other = container({0, 0, 10, 10}, red);
    check(wsu_sheet_show(window, other, {10, 10}) != 0, "one sheet at a time: %s", wsu_last_error_message());
    wsu_release(other);
    check(wsu_element_window(sheet) == window, "the sheet is in its window");
    p = wsu_element_convert_to_window(sheet, {0, 0});
    check(p.x == 100 && p.y == 0, "the sheet sits at the top, centred: (%.0f, %.0f)", p.x, p.y);
    click(window, 50, 50);
    check(take_log().empty(), "input outside the sheet is blocked");
    click(window, 150, 50);
    check(take_log() == "sheet.down(50, 50),sheet.up(50, 50)", "input inside goes to the sheet");
    co_await Delay{200};
    {
        Render render{root, 400};
        Pixels pixels = co_await render;
        check(close_to(pixels.at(150, 50), 0, 0, 255), "the root's render shows the sheet: %s", describe(pixels.at(150, 50)).c_str());
        auto smoke = pixels.at(50, 250);
        check(smoke.r < 250 && smoke.g < 250, "the rest of the window is under the smoke: %s", describe(smoke).c_str());
    }
    // Keys go to the sheet while focus is outside it.
    wsu_element_set_focusable(behind, true);
    wsu_element_focus(behind);
    post_to_own(input, WM_KEYDOWN, 'K', 0x00250001);
    post_to_own(input, WM_KEYUP, 'K', 0xC0250001);
    co_await Delay{300};
    check(take_log() == "sheet.key", "keys go to the sheet while it is shown");
    wsu_sheet_dismiss(sheet);
    check(wsu_element_window(sheet) == nullptr, "the dismissed sheet is in no window");
    post_to_own(input, WM_KEYDOWN, 'K', 0x00250001);
    post_to_own(input, WM_KEYUP, 'K', 0xC0250001);
    co_await Delay{300};
    check(take_log() == "behind.key", "after it, keys go to the focused element again");
    click(window, 50, 50);
    check(take_log() == "behind.down(50, 50),behind.up(50, 50)", "and the window takes input again");
    wsu_element_set_focusable(behind, false);

    // Closing the window dismisses its popovers.
    dismissals = 0;
    wsu_popover_show(content, {80, 40}, anchor, {0, 0, 50, 20}, WSUEdgeBottom, dismissed, nullptr);
    wsu_window_close(window);
    co_await NextTurn{};
    check(dismissals == 1, "closing the window dismisses its popover (%d)", dismissals);
    wsu_release(window);
    wsu_release(content);
    wsu_release(sheet);
    wsu_release(behind);
    wsu_release(anchor);
    g_log.clear();
}

// MARK: Alerts

Task scenario_alerts()
{
    const wchar_t *title = L"WSU bridge alert test";
    WSUWindow window = wsu_window_create(WSUWindowStyleTitled | WSUWindowStyleClosable, nullptr);
    wsu_window_set_title(window, "WSU bridge alert test");
    wsu_window_set_content_size(window, {500, 360});
    wsu_window_set_frame(window, {120, 120, wsu_window_frame(window).width, wsu_window_frame(window).height});
    wsu_window_show(window, false);
    co_await Delay{400};
    HWND hwnd = own_window(nullptr, title, false);

    WSUAlert empty{};
    empty.title = "Nothing";
    check(wsu_alert_show(window, &empty, alert_completed, nullptr) != 0, "an alert needs a button: %s", wsu_last_error_message());

    // Asynchronous: the user ticks the check box and chooses Discard.
    static AlertResult result;
    WSUAlertButton buttons[] = {{"Save", WSUAlertButtonDefault}, {"Cancel", WSUAlertButtonCancel},
                                {"Discard", WSUAlertButtonDestructive}};
    WSUElement accessory = container({0, 0, 120, 30}, green);
    WSUAlert alert{};
    alert.style = WSUAlertStyleWarning;
    alert.title = "Save changes?";
    alert.message = "Your changes will be lost if you don't save them.";
    alert.buttons = buttons;
    alert.button_count = 3;
    alert.suppression_title = "Don't ask again";
    alert.accessory = accessory;
    alert.accessory_size = {120, 30};
    check(wsu_alert_show(window, &alert, alert_completed, &result) == 0, "wsu_alert_show returns at once");
    check(result.calls == 0, "completed is not called inside the call");
    co_await Delay{800};
    check(wsu_element_window(accessory) == window, "the accessory is in the alert's window while it is shown");
    answer_alert(hwnd, L"Discard", L"Don't ask again");
    co_await wait_until([] { return result.calls > 0; }, 9000);
    check(result.calls == 1 && result.index == 2 && result.suppressed,
          "completed reports the button and the check box (%d calls, button %d, suppressed %d)", result.calls, result.index,
          result.suppressed);
    check(wsu_element_window(accessory) == nullptr, "the accessory leaves the window with the alert");

    // More buttons than a dialog has: the rest go in a row of their own.
    WSUAlertButton four[] = {{"One", WSUAlertButtonDefault}, {"Two", WSUAlertButtonDefault},
                             {"Cancel", WSUAlertButtonCancel}, {"Four", WSUAlertButtonDefault}};
    WSUAlert many{};
    many.title = "Choose";
    many.buttons = four;
    many.button_count = 4;
    result = {};
    wsu_alert_show(window, &many, alert_completed, &result);
    answer_alert(hwnd, L"Four");
    co_await wait_until([] { return result.calls > 0; }, 9000);
    check(result.index == 3 && !result.suppressed, "the fourth button reports index 3 (%d)", result.index);

    // Two alerts at once are shown one after the other.
    static AlertResult first, second;
    first = {};
    second = {};
    WSUAlertButton ok[] = {{"OK", WSUAlertButtonDefault}};
    WSUAlert one{};
    one.title = "First";
    one.buttons = ok;
    one.button_count = 1;
    WSUAlert two = one;
    two.title = "Second";
    two.style = WSUAlertStyleCritical;
    wsu_alert_show(window, &one, alert_completed, &first);
    wsu_alert_show(nullptr, &two, alert_completed, &second);
    answer_alert(hwnd, L"OK");
    co_await wait_until([] { return first.calls > 0; }, 9000);
    check(first.calls == 1 && second.calls == 0, "the second alert waits for the first");
    answer_alert(hwnd, L"OK");
    co_await wait_until([] { return second.calls > 0; }, 9000);
    check(second.calls == 1 && second.index == 0, "then the second is shown, app-wide over the window, and answered");

    // Modal: the loop runs (posted functions too) until a button is chosen.
    static bool posted_ran = false;
    later(300, [] { wsu_post([](void *) { posted_ran = true; }, nullptr); });
    answer_alert(hwnd, L"Save");
    bool suppressed = true;
    const int32_t index = wsu_alert_run_modal(window, &alert, &suppressed);
    ++g_answers;
    co_await wait_until([] { return !g_answering; }, 2000);
    check(index == 0 && !suppressed && posted_ran, "wsu_alert_run_modal returns the button (%d, suppressed %d, posted %d)",
          index, suppressed, posted_ran);
    answer_alert(hwnd, L"Cancel");
    const int32_t cancelled = wsu_alert_run_modal(window, &alert, nullptr);
    ++g_answers;
    check(cancelled == 1, "the cancel button reports its index (%d)", cancelled);

    wsu_window_close(window);
    wsu_release(window);
    wsu_release(accessory);
}

// MARK: File dialogs and the colour panel

namespace {

std::wstring g_folder;

std::wstring make_folder()
{
    wchar_t temp[MAX_PATH];
    GetTempPathW(MAX_PATH, temp);
    std::wstring folder = std::wstring(temp) + L"WSUBridgeTests-" + std::to_wstring(GetCurrentProcessId());
    CreateDirectoryW(folder.c_str(), nullptr);
    for (auto name : {L"\\design.lad", L"\\notes.txt"})
    {
        HANDLE file = CreateFileW((folder + name).c_str(), GENERIC_WRITE, 0, nullptr, CREATE_ALWAYS, 0, nullptr);
        if (file != INVALID_HANDLE_VALUE) CloseHandle(file);
    }
    return folder;
}

void remove_folder(std::wstring const &folder)
{
    for (auto name : {L"\\design.lad", L"\\notes.txt", L"\\out.lad"}) DeleteFileW((folder + name).c_str());
    RemoveDirectoryW(folder.c_str());
}

std::string utf8(std::wstring const &text)
{
    char buffer[MAX_PATH * 4] = {};
    WideCharToMultiByte(CP_UTF8, 0, text.c_str(), -1, buffer, sizeof buffer, nullptr, nullptr);
    return buffer;
}

/// Waits for this process's file dialog, then answers it: ticks `option` and
/// presses the button with the automation id (1 is OK, 2 is Cancel). Only
/// elements inside the dialog are touched; the name to choose is the one
/// the dialog was given. A dialog still open after that is closed (Cancel).
void answer_file_dialog(const wchar_t *button, const wchar_t *option)
{
    HWND dialog = nullptr;
    for (int waited = 0; waited < 5000 && !dialog; waited += 100)
    {
        dialog = own_window(L"#32770", nullptr, true);
        if (!dialog) Sleep(100);
    }
    if (!dialog) return;
    Sleep(500);
    {
        Automation a;
        if (option) a.toggle(dialog, option);
        a.invoke(dialog, UIA_AutomationIdPropertyId, button);
    }
    for (int waited = 0; waited < 3000 && IsWindow(dialog); waited += 100) Sleep(100);
    if (IsWindow(dialog)) post_to_own(dialog, WM_CLOSE, 0, 0);
}

} // namespace

Task scenario_file_dialogs()
{
    g_folder = make_folder();
    const std::string folder = utf8(g_folder);
    static std::vector<std::string> paths;

    // Open, in the test's folder: the user picks design.lad and ticks the option.
    const char *extensions[] = {"lad"};
    WSUFileType types[] = {{"LAD designs", extensions, 1}};
    const char *option_titles[] = {"Include hidden layers"};
    bool option_values[] = {false};
    WSUFileDialog open{};
    open.title = "Open a design";
    open.prompt = "Open";
    open.message = "Choose a design to open.";
    open.directory = folder.c_str();
    open.file_name = "design.lad";
    open.types = types;
    open.type_count = 1;
    open.can_choose_files = true;
    open.option_titles = option_titles;
    open.option_values = option_values;
    open.option_count = 1;
    paths.clear();
    later(0, [] { answer_file_dialog(L"1", L"Include hidden layers"); });
    bool confirmed = wsu_file_dialog_run(nullptr, &open, [](void *, const char *path) { paths.push_back(path); }, nullptr);
    check(confirmed && paths.size() == 1 && paths[0] == folder + "\\design.lad", "the chosen file is reported: %s",
          paths.empty() ? "(none)" : paths[0].c_str());
    check(option_values[0], "the ticked option is reported");

    // Cancelled: nothing is reported.
    paths.clear();
    later(0, [] { answer_file_dialog(L"2", nullptr); });
    confirmed = wsu_file_dialog_run(nullptr, &open, [](void *, const char *path) { paths.push_back(path); }, nullptr);
    check(!confirmed && paths.empty(), "a cancelled dialog returns false and reports nothing");

    // Save, with a suggested name; the dialog only names the file.
    WSUFileDialog save{};
    save.is_save = true;
    save.directory = folder.c_str();
    save.file_name = "out.lad";
    save.types = types;
    save.type_count = 1;
    paths.clear();
    later(0, [] { answer_file_dialog(L"1", nullptr); });
    confirmed = wsu_file_dialog_run(nullptr, &save, [](void *, const char *path) { paths.push_back(path); }, nullptr);
    check(confirmed && paths.size() == 1 && paths[0] == folder + "\\out.lad", "the suggested name is confirmed: %s",
          paths.empty() ? "(none)" : paths[0].c_str());
    remove_folder(g_folder);
    co_return;
}

Task scenario_file_icons()
{
    // The icon of a folder, of this program and of a file URL.
    WSUImage folder = wsu_image_create_file_icon("C:\\Windows", 32);
    check(folder != nullptr, "a folder has an icon");
    const WSUSize size = folder ? wsu_image_size(folder) : WSUSize{};
    check(std::abs(size.width - 32) < 0.01 && std::abs(size.height - 32) < 0.01, "it is the size asked for (%.1f x %.1f)",
          size.width, size.height);
    static int opaque = 0;
    opaque = 0;
    if (folder)
        wsu_image_read_pixels(folder,
                              [](void *, const uint8_t *p, int32_t w, int32_t h, int32_t stride) {
                                  for (int32_t y = 0; y < h; ++y)
                                      for (int32_t x = 0; x < w; ++x)
                                          if (p[y * stride + x * 4 + 3] > 200) ++opaque;
                              },
                              nullptr);
    check(opaque > 50, "it has opaque pixels (%d)", opaque);
    char exe[MAX_PATH];
    GetModuleFileNameA(nullptr, exe, MAX_PATH);
    WSUImage program = wsu_image_create_file_icon(exe, 16);
    check(program != nullptr, "a program has an icon");
    WSUImage url = wsu_image_create_file_icon("file:///C:/Windows", 16);
    check(url != nullptr, "a file URL is accepted");
    WSUImage missing = wsu_image_create_file_icon("C:\\no such folder\\no such file.xyz", 16);
    check(missing == nullptr && std::strstr(wsu_last_error_message(), "not found") != nullptr,
          "a missing file has no icon: %s", wsu_last_error_message());
    wsu_release(folder);
    wsu_release(program);
    wsu_release(url);
    co_return;
}

Task scenario_color_panel()
{
    if (!check(testing_color_panel() != nullptr, "the bridge exports its test-only colour panel entry")) co_return;
    static std::vector<WSUColor> colors;
    auto changed = [](void *, WSUColor color) { colors.push_back(color); };
    wsu_color_panel_show(red, false, changed, nullptr);
    co_await Delay{500};
    HWND panel = own_window(nullptr, L"Colors", true);
    check(panel != nullptr, "the colour panel is shown");
    check(colors.empty(), "showing it reports no change");
    testing_color_panel()({0, 1, 0, 0.5f});
    check(colors.size() == 1 && colors[0].green == 1 && colors[0].red == 0 && colors[0].alpha == 1,
          "the user's colour is reported, opaque without alpha (%zu)", colors.size());
    wsu_color_panel_show(blue, true, changed, nullptr);
    co_await Delay{200};
    check(own_window(nullptr, L"Colors", false) == panel, "the panel is shared");
    colors.clear();
    testing_color_panel()({1, 0, 0, 0.5f});
    check(colors.size() == 1 && std::abs(colors[0].alpha - 0.5f) < 0.01f, "with alpha, the alpha is reported (%.2f)",
          colors.empty() ? -1.0f : colors[0].alpha);
    wsu_color_panel_hide();
    co_await Delay{200};
    check(!IsWindowVisible(panel), "hidden");
    check(testing_color_panel()(red) != 0, "a hidden panel takes no choice");
}

// MARK: Popovers and the bridge's own dialogs (version 3, V8)

namespace {

using TestingMessage = intptr_t (*)(WSUWindow, uint32_t, uintptr_t, intptr_t);

/// The bridge's own handling of a window message, without Windows: so the
/// test plays activation moving between its own windows and dialogs, and
/// nothing is activated.
TestingMessage testing_message()
{
    static auto function = reinterpret_cast<TestingMessage>(
        GetProcAddress(GetModuleHandleW(L"WSUBridge.dll"), "wsu_testing_window_message"));
    return function;
}

struct DialogPopover
{
    WSUWindow window = nullptr;
    WSUElement content = nullptr;
    int dismissals = 0;
    /// Set on the UI thread while the file dialog is up.
    HWND dialog = nullptr;
    std::atomic<bool> checked{false};
    bool kept = false;
};
DialogPopover g_dialog_popover;

void activate(WSUWindow window)
{
    testing_message()(window, WM_ACTIVATE, WA_ACTIVE, 0);
}

void deactivate_towards(WSUWindow window, HWND next)
{
    testing_message()(window, WM_ACTIVATE, WA_INACTIVE, reinterpret_cast<intptr_t>(next));
}

bool popover_shown()
{
    return wsu_element_window(g_dialog_popover.content) == g_dialog_popover.window;
}

} // namespace

Task scenario_dialog_popovers()
{
    if (!check(testing_message() != nullptr, "the bridge exports its test-only window message entry")) co_return;
    auto &s = g_dialog_popover;
    s.dismissals = 0;
    const wchar_t *title = L"WSU dialog popover test";
    s.window = wsu_window_create(WSUWindowStyleTitled | WSUWindowStyleClosable, nullptr);
    wsu_window_set_title(s.window, "WSU dialog popover test");
    wsu_window_set_content_size(s.window, {300, 200});
    wsu_window_set_frame(s.window, {120, 120, wsu_window_frame(s.window).width, wsu_window_frame(s.window).height});
    // Another of the app's windows, never shown: only where activation goes.
    WSUWindow other = wsu_window_create(WSUWindowStyleTitled, nullptr);
    wsu_window_set_title(other, "WSU dialog popover other");
    WSUElement anchor = container({20, 20, 60, 20}, {0.8f, 0.8f, 0.8f, 1});
    wsu_element_insert_child(wsu_window_root(s.window), anchor, -1);
    s.content = container({0, 0, 80, 40}, red);
    auto show_popover = [&] {
        return wsu_popover_show(s.content, {80, 40}, anchor, {0, 0, 60, 20}, WSUEdgeBottom,
                                [](void *) { ++g_dialog_popover.dismissals; }, nullptr) == 0;
    };
    wsu_window_show(s.window, false);
    co_await Delay{300};
    HWND other_hwnd = own_window(nullptr, L"WSU dialog popover other", false);
    // A window of another process, named only as where activation went.
    HWND elsewhere = GetDesktopWindow();

    // The colour panel.
    wsu_color_panel_show(red, false, nullptr, nullptr);
    co_await Delay{400};
    HWND panel = own_window(nullptr, L"Colors", true);
    check(panel != nullptr && show_popover(), "the colour panel and a popover are shown");
    activate(s.window);
    deactivate_towards(s.window, panel);
    check(popover_shown() && s.dismissals == 0, "activation moving to the colour panel keeps the window's popover");
    activate(s.window);
    check(popover_shown() && s.dismissals == 0, "and so does activation coming back");
    deactivate_towards(s.window, panel);
    activate(other);
    check(!popover_shown() && s.dismissals == 1, "from the panel to another of the app's windows, it closes (%d)",
          s.dismissals);
    deactivate_towards(other, elsewhere);
    show_popover();
    activate(s.window);
    deactivate_towards(s.window, panel);
    testing_message()(s.window, WM_ACTIVATEAPP, FALSE, 0);
    check(!popover_shown() && s.dismissals == 2, "from the panel to another app, it closes (%d)", s.dismissals);
    show_popover();
    activate(s.window);
    deactivate_towards(s.window, other_hwnd);
    check(other_hwnd != nullptr && !popover_shown() && s.dismissals == 3,
          "activation moving to another of the app's windows still closes it (%d)", s.dismissals);
    testing_message()(s.window, WM_ACTIVATEAPP, FALSE, 0);
    wsu_color_panel_hide();
    co_await Delay{200};

    // A file dialog the window owns: while it is up, activation moving to it
    // (played on the UI thread, inside the dialog's own loop) keeps the
    // popover. The dialog only sees the test's own folder, and is closed by
    // the test.
    const std::wstring folder = make_folder();
    const std::string folder_utf8 = utf8(folder);
    show_popover();
    activate(s.window);
    s.dialog = nullptr;
    s.checked = false;
    s.kept = false;
    later(0, [] {
        HWND dialog = nullptr;
        for (int waited = 0; waited < 5000 && !dialog; waited += 100)
        {
            dialog = own_window(L"#32770", nullptr, true);
            if (!dialog) Sleep(100);
        }
        if (!dialog) return;
        Sleep(300);
        g_dialog_popover.dialog = dialog;
        wsu_post(
            [](void *) {
                auto &p = g_dialog_popover;
                deactivate_towards(p.window, p.dialog);
                p.kept = popover_shown() && p.dismissals == 3;
                p.checked = true;
            },
            nullptr);
        for (int waited = 0; waited < 3000 && !g_dialog_popover.checked; waited += 50) Sleep(50);
        if (IsWindow(dialog)) post_to_own(dialog, WM_CLOSE, 0, 0);
    });
    WSUFileDialog open{};
    open.title = "Open (the test closes this)";
    open.directory = folder_utf8.c_str();
    open.can_choose_files = true;
    const bool confirmed = wsu_file_dialog_run(s.window, &open, nullptr, nullptr);
    check(!confirmed && s.checked, "the file dialog was shown and closed by the test");
    check(s.kept, "activation moving to the window's file dialog keeps its popover");
    activate(s.window);
    check(popover_shown() && s.dismissals == 3, "and it is there when activation comes back (%d)", s.dismissals);
    deactivate_towards(s.window, elsewhere);
    check(!popover_shown() && s.dismissals == 4, "deactivated towards another app, it closes (%d)", s.dismissals);
    testing_message()(s.window, WM_ACTIVATEAPP, FALSE, 0);
    remove_folder(folder);

    // An alert over the window takes every press itself: while it is shown
    // nothing in the window answers `wsu_window_element_at` (V6).
    using TestingAlert = int32_t (*)(WSUAlertSession, int32_t, uint32_t, uint32_t, char *, int32_t);
    static auto testing_alert =
        reinterpret_cast<TestingAlert>(GetProcAddress(GetModuleHandleW(L"WSUBridge.dll"), "wsu_testing_alert"));
    WSUElement target = logging({150, 100, 40, 40}, blue, "target");
    wsu_element_insert_child(wsu_window_root(s.window), target, -1);
    const bool there_before = wsu_window_element_at(s.window, {160, 110}) == target;
    WSUAlertButton ok[] = {{"OK", WSUAlertButtonDefault}};
    WSUAlert alert{};
    alert.title = "The test closes this";
    alert.buttons = ok;
    alert.button_count = 1;
    static int answered = 0;
    answered = 0;
    WSUAlertSession session = wsu_alert_present(s.window, &alert, [](void *, int32_t, bool) { ++answered; }, nullptr);
    char name[64] = {};
    for (int waited = 0; waited < 3000 && testing_alert && testing_alert(session, 2, 0, 0, name, sizeof name) == -2;
         waited += 50)
        co_await Delay{50};
    const bool shown_alert = testing_alert && testing_alert(session, 2, 0, 0, name, sizeof name) != -2;
    const bool none_under_alert = wsu_window_element_at(s.window, {160, 110}) == nullptr;
    wsu_alert_dismiss(session, 0);
    co_await wait_until([] { return answered > 0; }, 3000);
    co_await Delay{200};
    check(there_before && shown_alert && none_under_alert,
          "while an alert is shown over the window, no element there answers (before %d, shown %d)", there_before,
          shown_alert);
    check(answered == 1 && wsu_window_element_at(s.window, {160, 110}) == target, "the alert gone, the element answers again");
    wsu_release(session);
    wsu_release(target);
    take_log();

    wsu_release(s.content);
    wsu_release(anchor);
    wsu_window_close(s.window);
    wsu_window_close(other);
    wsu_release(s.window);
    wsu_release(other);
    s.window = nullptr;
    s.content = nullptr;
}

} // namespace bridge_tests
