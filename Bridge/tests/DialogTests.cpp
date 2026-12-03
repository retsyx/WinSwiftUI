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

    // A file dialog's parts. Its items are list items named as shown; its
    // confirm button has the automation id 1, as an item of its list may.

    /// The first element under `hwnd` of the control type whose property is
    /// `value`, waiting up to `milliseconds`.
    IUIAutomationElement *find(HWND hwnd, PROPERTYID property, const wchar_t *value, CONTROLTYPEID type, int milliseconds)
    {
        if (!uia || !hwnd) return nullptr;
        for (int waited = 0; waited <= milliseconds; waited += 100)
        {
            IUIAutomationElement *root = nullptr, *found = nullptr;
            IUIAutomationCondition *by_property = nullptr, *by_type = nullptr, *both = nullptr;
            VARIANT v, t;
            VariantInit(&v);
            VariantInit(&t);
            v.vt = VT_BSTR;
            v.bstrVal = SysAllocString(value);
            t.vt = VT_I4;
            t.lVal = type;
            if ((root = own_automation_root(uia, hwnd)) != nullptr &&
                SUCCEEDED(uia->CreatePropertyCondition(property, v, &by_property)) &&
                SUCCEEDED(uia->CreatePropertyCondition(UIA_ControlTypePropertyId, t, &by_type)) &&
                SUCCEEDED(uia->CreateAndCondition(by_property, by_type, &both)))
                root->FindFirst(TreeScope_Descendants, both, &found);
            VariantClear(&v);
            for (auto c : {by_property, by_type, both})
                if (c) c->Release();
            if (root) root->Release();
            if (found) return found;
            Sleep(100);
        }
        return nullptr;
    }

    bool invoke(IUIAutomationElement *element)
    {
        if (!element) return false;
        IUIAutomationInvokePattern *pattern = nullptr;
        AssistiveCall acting;
        bool done = SUCCEEDED(element->GetCurrentPatternAs(UIA_InvokePatternId, IID_PPV_ARGS(&pattern))) && pattern &&
                    SUCCEEDED(pattern->Invoke());
        if (pattern) pattern->Release();
        element->Release();
        return done;
    }

    /// Opens an item, as a double click does.
    bool open_item(HWND dialog, const wchar_t *name)
    {
        return invoke(find(dialog, UIA_NamePropertyId, name, UIA_ListItemControlTypeId, 3000));
    }

    /// Selects an item, or adds it to the selection.
    bool select_item(HWND dialog, const wchar_t *name, bool add)
    {
        IUIAutomationElement *element = find(dialog, UIA_NamePropertyId, name, UIA_ListItemControlTypeId, 3000);
        if (!element) return false;
        IUIAutomationSelectionItemPattern *pattern = nullptr;
        AssistiveCall acting;
        bool done = SUCCEEDED(element->GetCurrentPatternAs(UIA_SelectionItemPatternId, IID_PPV_ARGS(&pattern))) &&
                    pattern && SUCCEEDED(add ? pattern->AddToSelection() : pattern->Select());
        if (pattern) pattern->Release();
        element->Release();
        return done;
    }

    /// Whether the dialog lists an item of the name.
    bool lists(HWND dialog, const wchar_t *name)
    {
        IUIAutomationElement *element = find(dialog, UIA_NamePropertyId, name, UIA_ListItemControlTypeId, 1500);
        if (element) element->Release();
        return element != nullptr;
    }

    /// Types `text` in the name field (an open dialog's is 1148, a save
    /// dialog's 1001).
    bool type_name(HWND dialog, const wchar_t *text)
    {
        IUIAutomationElement *field = find(dialog, UIA_AutomationIdPropertyId, L"1148", UIA_EditControlTypeId, 500);
        if (!field) field = find(dialog, UIA_AutomationIdPropertyId, L"1001", UIA_EditControlTypeId, 1000);
        if (!field) return false;
        IUIAutomationValuePattern *pattern = nullptr;
        BSTR value = SysAllocString(text);
        AssistiveCall acting;
        bool done = SUCCEEDED(field->GetCurrentPatternAs(UIA_ValuePatternId, IID_PPV_ARGS(&pattern))) && pattern &&
                    SUCCEEDED(pattern->SetValue(value));
        SysFreeString(value);
        if (pattern) pattern->Release();
        field->Release();
        return done;
    }

    /// Presses the confirm button (an open dialog's is a split button).
    bool confirm(HWND dialog)
    {
        IUIAutomationElement *button = find(dialog, UIA_AutomationIdPropertyId, L"1", UIA_SplitButtonControlTypeId, 300);
        if (!button) button = find(dialog, UIA_AutomationIdPropertyId, L"1", UIA_ButtonControlTypeId, 2000);
        return invoke(button);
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

// MARK: File packages (version 4, W1)

namespace {

/// What the test's thread saw of a file dialog it answered, read on the UI
/// thread once the dialog has returned.
struct PackageDialogSeen
{
    /// Each step's own check, in order: "1" passed, "0" failed.
    std::string steps;
    /// The replace question, when one was shown over the dialog.
    std::wstring question_title, question_text;
    bool question_owned = false;
    /// The dialog was still open when the steps were done (then closed).
    bool still_open = false;
};
PackageDialogSeen g_package_seen;

using PackageSteps = std::function<void(Automation &, HWND dialog)>;

/// A dialog of this process owned by `owner`, shown.
HWND own_dialog_owned_by(HWND owner)
{
    for (HWND hwnd : own_top_level_windows(true))
    {
        wchar_t name[16] = {};
        GetClassNameW(hwnd, name, 16);
        if (hwnd != owner && std::wcscmp(name, L"#32770") == 0 && GetWindow(hwnd, GW_OWNER) == owner) return hwnd;
    }
    return nullptr;
}

/// Answers the replace question shown over `dialog`: Yes or No, by its
/// buttons' ids (IDYES, IDNO). Records its words and owner first.
bool answer_question(Automation &a, HWND dialog, bool yes)
{
    HWND question = nullptr;
    for (int waited = 0; waited < 4000 && !question; waited += 100)
    {
        question = own_dialog_owned_by(dialog);
        if (!question) Sleep(100);
    }
    if (!owned(question)) return false;
    Sleep(300);
    wchar_t text[512] = {};
    GetWindowTextW(question, text, 512);
    g_package_seen.question_title = text;
    text[0] = 0;
    if (HWND message = GetDlgItem(question, 0xFFFF)) GetWindowTextW(message, text, 512);
    g_package_seen.question_text = text;
    g_package_seen.question_owned = GetWindow(question, GW_OWNER) == dialog;
    return a.invoke(question, UIA_AutomationIdPropertyId, yes ? L"6" : L"7");
}

/// Runs the file dialog, answered by `steps` on a thread of the test's own,
/// which records each step's result in `g_package_seen.steps`. A dialog still
/// open after them is closed (Cancel).
bool run_package_dialog(WSUFileDialog &dialog, std::vector<std::string> &paths, PackageSteps steps)
{
    g_package_seen = PackageDialogSeen{};
    paths.clear();
    later(0, [steps = std::move(steps)] {
        HWND found = nullptr;
        for (int waited = 0; waited < 5000 && !found; waited += 100)
        {
            found = own_window(L"#32770", nullptr, true);
            if (!found) Sleep(100);
        }
        if (!found) return;
        Sleep(700);
        {
            Automation a;
            steps(a, found);
        }
        for (int waited = 0; waited < 3000 && IsWindow(found); waited += 100) Sleep(100);
        if (!IsWindow(found)) return;
        g_package_seen.still_open = true;
        if (HWND question = own_dialog_owned_by(found)) post_to_own(question, WM_CLOSE, 0, 0);
        Sleep(300);
        post_to_own(found, WM_CLOSE, 0, 0);
    });
    return wsu_file_dialog_run(nullptr, &dialog, [](void *c, const char *path) { static_cast<std::vector<std::string> *>(c)->push_back(path); },
                               &paths);
}

void step(bool passed)
{
    g_package_seen.steps += passed ? "1" : "0";
}

std::wstring g_packages;

/// The test's own folder: P.lad, a package holding inside.lad and sub\deep.lad;
/// design.lad, a file; plain, a folder holding deep.lad.
std::wstring make_package_folder()
{
    wchar_t temp[MAX_PATH];
    GetTempPathW(MAX_PATH, temp);
    std::wstring root = std::wstring(temp) + L"WSUBridgePackages-" + std::to_wstring(GetCurrentProcessId());
    for (auto folder : {L"", L"\\P.lad", L"\\P.lad\\sub", L"\\plain"}) CreateDirectoryW((root + folder).c_str(), nullptr);
    for (auto name : {L"\\P.lad\\inside.lad", L"\\P.lad\\sub\\deep.lad", L"\\design.lad", L"\\plain\\deep.lad"})
    {
        HANDLE file = CreateFileW((root + name).c_str(), GENERIC_WRITE, 0, nullptr, CREATE_ALWAYS, 0, nullptr);
        if (file != INVALID_HANDLE_VALUE) CloseHandle(file);
    }
    return root;
}

void remove_package_folder(std::wstring const &root)
{
    for (auto name : {L"\\P.lad\\inside.lad", L"\\P.lad\\sub\\deep.lad", L"\\design.lad", L"\\plain\\deep.lad"})
        DeleteFileW((root + name).c_str());
    for (auto folder : {L"\\P.lad\\sub", L"\\P.lad", L"\\plain", L""}) RemoveDirectoryW((root + folder).c_str());
}

/// The system's words for a file that exists (comdlg32's), as the bridge
/// takes them.
std::wstring system_string(UINT id, const wchar_t *fallback)
{
    const wchar_t *text = nullptr;
    HMODULE module = GetModuleHandleW(L"comdlg32.dll");
    const int length = module ? LoadStringW(module, id, reinterpret_cast<LPWSTR>(&text), 0) : 0;
    return length > 0 && text ? std::wstring(text, static_cast<size_t>(length)) : std::wstring(fallback);
}

std::string seen_steps()
{
    return g_package_seen.steps;
}

} // namespace

Task scenario_file_packages()
{
    g_packages = make_package_folder();
    const std::string root = utf8(g_packages);
    const std::string package = root + "\\P.lad";
    static std::vector<std::string> paths;
    const char *extensions[] = {"lad"};
    WSUFileType types[] = {{"LAD designs", extensions, 1, true}};

    WSUFileDialog open{};
    open.directory = root.c_str();
    open.types = types;
    open.type_count = 1;
    open.can_choose_files = true;

    // Opened by a double click: chosen, not entered.
    bool confirmed = run_package_dialog(open, paths, [](Automation &a, HWND d) { step(a.open_item(d, L"P.lad")); });
    check(confirmed && paths.size() == 1 && paths[0] == package && seen_steps() == "1",
          "a package opened by a double click is chosen (%s; %s)", paths.empty() ? "nothing" : paths[0].c_str(),
          seen_steps().c_str());
    // Selected, and the confirm button.
    confirmed = run_package_dialog(open, paths, [](Automation &a, HWND d) {
        step(a.select_item(d, L"P.lad", false));
        Sleep(300);
        step(a.confirm(d));
    });
    check(confirmed && paths.size() == 1 && paths[0] == package && seen_steps() == "11",
          "a package selected and confirmed is chosen (%s; %s)", paths.empty() ? "nothing" : paths[0].c_str(),
          seen_steps().c_str());
    // Its name typed.
    confirmed = run_package_dialog(open, paths, [](Automation &a, HWND d) {
        step(a.type_name(d, L"P.lad"));
        step(a.confirm(d));
    });
    check(confirmed && paths.size() == 1 && paths[0] == package && seen_steps() == "11",
          "a package's name typed and confirmed chooses it (%s; %s)", paths.empty() ? "nothing" : paths[0].c_str(),
          seen_steps().c_str());
    // Its path typed.
    confirmed = run_package_dialog(open, paths, [](Automation &a, HWND d) {
        step(a.type_name(d, (g_packages + L"\\P.lad").c_str()));
        step(a.confirm(d));
    });
    check(confirmed && paths.size() == 1 && paths[0] == package && seen_steps() == "11",
          "a package's path typed and confirmed chooses it (%s; %s)", paths.empty() ? "nothing" : paths[0].c_str(),
          seen_steps().c_str());

    // A folder that is no package is entered as before.
    confirmed = run_package_dialog(open, paths, [](Automation &a, HWND d) {
        step(a.open_item(d, L"plain"));
        Sleep(800);
        step(a.lists(d, L"deep.lad"));
    });
    check(!confirmed && paths.empty() && seen_steps() == "11" && g_package_seen.still_open,
          "a plain folder is entered, the dialog staying open (%s)", seen_steps().c_str());

    // Several selected, with allows_multiple: the package alone, selected in
    // the list or typed.
    open.allows_multiple = true;
    confirmed = run_package_dialog(open, paths, [](Automation &a, HWND d) {
        step(a.select_item(d, L"design.lad", false));
        step(a.select_item(d, L"P.lad", true));
        Sleep(300);
        step(a.confirm(d));
    });
    check(confirmed && paths.size() == 1 && paths[0] == package && seen_steps() == "111",
          "a package selected with a file is the one path (%zu: %s; %s)", paths.size(),
          paths.empty() ? "nothing" : paths[0].c_str(), seen_steps().c_str());
    confirmed = run_package_dialog(open, paths, [](Automation &a, HWND d) {
        step(a.type_name(d, L"\"design.lad\" \"P.lad\""));
        step(a.confirm(d));
    });
    check(confirmed && paths.size() == 1 && paths[0] == package && seen_steps() == "11",
          "a package typed with a file is the one path (%zu: %s; %s)", paths.size(),
          paths.empty() ? "nothing" : paths[0].c_str(), seen_steps().c_str());
    // Files alone still come as files.
    confirmed = run_package_dialog(open, paths, [](Automation &a, HWND d) {
        step(a.type_name(d, L"\"design.lad\""));
        step(a.confirm(d));
    });
    check(confirmed && paths.size() == 1 && paths[0] == root + "\\design.lad" && seen_steps() == "11",
          "a file alone is still chosen (%s)", paths.empty() ? "nothing" : paths[0].c_str());
    open.allows_multiple = false;

    // Starting in a package, or inside one: shown as a folder; going up to
    // the package shows it as a folder too; going into it from outside
    // chooses it.
    const std::string inside = package + "\\sub";
    open.directory = package.c_str();
    confirmed = run_package_dialog(open, paths, [](Automation &a, HWND d) {
        step(a.lists(d, L"inside.lad"));
        step(a.type_name(d, L"inside.lad"));
        step(a.confirm(d));
    });
    check(confirmed && paths.size() == 1 && paths[0] == package + "\\inside.lad" && seen_steps() == "111",
          "a dialog starting in a package shows what is in it (%s; %s)", paths.empty() ? "nothing" : paths[0].c_str(),
          seen_steps().c_str());
    open.directory = inside.c_str();
    confirmed = run_package_dialog(open, paths, [](Automation &a, HWND d) {
        step(a.lists(d, L"deep.lad"));
        step(a.type_name(d, L".."));
        step(a.confirm(d));
        Sleep(1000);
        step(IsWindow(d) && a.lists(d, L"inside.lad"));
        step(a.type_name(d, L".."));
        step(a.confirm(d));
        Sleep(1000);
        step(IsWindow(d) && a.lists(d, L"plain"));
        step(a.open_item(d, L"P.lad"));
    });
    check(confirmed && paths.size() == 1 && paths[0] == package && seen_steps() == "11111111",
          "from inside a package, going up shows it as a folder; going back into it chooses it (%s; %s)",
          paths.empty() ? "nothing" : paths[0].c_str(), seen_steps().c_str());
    open.directory = root.c_str();

    // A dialog that chooses folders treats a package as any folder.
    WSUFileDialog folders{};
    folders.directory = root.c_str();
    folders.types = types;
    folders.type_count = 1;
    folders.can_choose_directories = true;
    confirmed = run_package_dialog(folders, paths, [](Automation &a, HWND d) {
        step(a.open_item(d, L"P.lad"));
        Sleep(800);
        step(a.lists(d, L"sub"));
        step(a.confirm(d));
    });
    check(confirmed && paths.size() == 1 && paths[0] == package && seen_steps() == "111",
          "a dialog choosing folders enters a package and chooses it as a folder (%s; %s)",
          paths.empty() ? "nothing" : paths[0].c_str(), seen_steps().c_str());

    // Save: the question over the dialog, in the system's words; yes chooses
    // the package, no stays.
    WSUFileDialog save{};
    save.is_save = true;
    save.directory = root.c_str();
    save.file_name = "out.lad";
    save.types = types;
    save.type_count = 1;
    std::wstring words = system_string(257, L"%1 already exists.\nDo you want to replace it?");
    if (auto at = words.find(L"%1"); at != std::wstring::npos) words.replace(at, 2, L"P.lad");
    const std::wstring title = system_string(435, L"Confirm Save As");
    const int activations_before = g_owned_dialog_activations;
    confirmed = run_package_dialog(save, paths, [](Automation &a, HWND d) {
        step(a.open_item(d, L"P.lad"));
        step(answer_question(a, d, true));
    });
    check(confirmed && paths.size() == 1 && paths[0] == package && seen_steps() == "11",
          "saving: a package opened, and replacing it agreed, is chosen (%s; %s)",
          paths.empty() ? "nothing" : paths[0].c_str(), seen_steps().c_str());
    check(g_package_seen.question_owned && g_package_seen.question_title == title && g_package_seen.question_text == words,
          "the question is over the dialog, in the system's words (\"%s\": \"%s\")", utf8(g_package_seen.question_title).c_str(),
          utf8(g_package_seen.question_text).c_str());
    check(g_owned_dialog_activations == activations_before, "the question took no activation (%d)",
          g_owned_dialog_activations - activations_before);
    confirmed = run_package_dialog(save, paths, [](Automation &a, HWND d) {
        step(a.open_item(d, L"P.lad"));
        step(answer_question(a, d, false));
        Sleep(800);
        step(IsWindow(d) && a.lists(d, L"plain") && !a.lists(d, L"sub"));
    });
    check(!confirmed && paths.empty() && seen_steps() == "111" && g_package_seen.still_open,
          "replacing refused, the dialog stays open where it was (%s)", seen_steps().c_str());
    confirmed = run_package_dialog(save, paths, [](Automation &a, HWND d) {
        step(a.type_name(d, L"P.lad"));
        step(a.confirm(d));
        step(answer_question(a, d, true));
    });
    check(confirmed && paths.size() == 1 && paths[0] == package && seen_steps() == "111",
          "saving: a package's name typed asks, and chooses it (%s; %s)", paths.empty() ? "nothing" : paths[0].c_str(),
          seen_steps().c_str());
    // A name that is a package's once its extension is added.
    confirmed = run_package_dialog(save, paths, [](Automation &a, HWND d) {
        step(a.type_name(d, L"P"));
        step(a.confirm(d));
        step(answer_question(a, d, true));
    });
    check(confirmed && paths.size() == 1 && paths[0] == package && seen_steps() == "111",
          "saving: a name that with its extension is a package's asks, and chooses it (%s; %s)",
          paths.empty() ? "nothing" : paths[0].c_str(), seen_steps().c_str());
    confirmed = run_package_dialog(save, paths, [](Automation &a, HWND d) {
        step(a.type_name(d, L"P"));
        step(a.confirm(d));
        step(answer_question(a, d, false));
        Sleep(800);
        step(IsWindow(d) && a.lists(d, L"plain"));
    });
    check(!confirmed && paths.empty() && seen_steps() == "1111" && g_package_seen.still_open,
          "refused, the dialog stays open (%s)", seen_steps().c_str());
    // A new name is saved as before.
    confirmed = run_package_dialog(save, paths, [](Automation &a, HWND d) {
        step(a.type_name(d, L"New"));
        step(a.confirm(d));
    });
    check(confirmed && paths.size() == 1 && paths[0] == root + "\\New.lad" && seen_steps() == "11",
          "saving a new name gets the extension as before (%s)", paths.empty() ? "nothing" : paths[0].c_str());

    // Nothing was made or changed in the folder.
    const DWORD attributes = GetFileAttributesW((g_packages + L"\\P.lad\\inside.lad").c_str());
    check(attributes != INVALID_FILE_ATTRIBUTES && GetFileAttributesW((g_packages + L"\\New.lad").c_str()) == INVALID_FILE_ATTRIBUTES,
          "the package itself is not touched");
    remove_package_folder(g_packages);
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

/// The window inside `parent` as deep as first children go, or nullptr.
HWND innermost_window(HWND parent)
{
    HWND found = nullptr;
    for (HWND child = parent ? GetWindow(parent, GW_CHILD) : nullptr; child; child = GetWindow(child, GW_CHILD)) found = child;
    return found;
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
    // Working in the panel moves activation to one of the windows WinUI keeps
    // inside it, which is what the deactivation names (measured).
    HWND inside = innermost_window(panel);
    deactivate_towards(s.window, inside);
    check(inside != nullptr && popover_shown() && s.dismissals == 0,
          "activation moving to a window inside the colour panel keeps the popover too");
    activate(s.window);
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
