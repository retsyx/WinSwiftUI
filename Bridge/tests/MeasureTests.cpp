// MeasureTests.cpp: wsu_control_measure gives the size WinUI gives a control
// loaded in a window, whether or not the control is, or has been, in one,
// and whether or not any window exists (work package 3.14D).
//
// The truth is `wsu_testing_measure_in_place`: XAML's own measure of the
// control where it is, which is right only once it has loaded in a window.
// A child run of this program (--measure-alone) measures the same looks
// with no window at all and prints them.
#include "TestSupport.h"

#include <map>

namespace bridge_tests {

namespace {

using MeasureInPlace = WSUSize (*)(WSUElement, WSUSize);

MeasureInPlace measure_in_place()
{
    static auto function = reinterpret_cast<MeasureInPlace>(
        GetProcAddress(GetModuleHandleW(L"WSUBridge.dll"), "wsu_testing_measure_in_place"));
    return function;
}

constexpr double inf = INFINITY;

/// A control's look and the proposal it is measured for.
struct Look
{
    const char *name;
    WSUElementKind kind;
    WSUSize proposal;
    const char *title = nullptr;
    WSUControlSize size = WSUControlSizeRegular;
    WSUControlProminence prominence = WSUControlProminenceStandard;
    std::vector<const char *> items = {};
    bool circular = false, indeterminate = false;
    double font_size = 0;
    const char *text = nullptr;
};

const std::vector<Look> &looks()
{
    static const std::vector<Look> all = {
        {"button", WSUElementButton, {inf, inf}, "Greet"},
        {"button prominent", WSUElementButton, {inf, inf}, "Greet", WSUControlSizeRegular, WSUControlProminenceProminent},
        {"button borderless", WSUElementButton, {inf, inf}, "Greet", WSUControlSizeRegular, WSUControlProminenceBorderless},
        {"button destructive", WSUElementButton, {inf, inf}, "Delete", WSUControlSizeRegular, WSUControlProminenceDestructive},
        {"button small", WSUElementButton, {inf, inf}, "Greet", WSUControlSizeSmall},
        {"button mini", WSUElementButton, {inf, inf}, "Greet", WSUControlSizeMini},
        {"button large", WSUElementButton, {inf, inf}, "Greet", WSUControlSizeLarge},
        {"button proposed", WSUElementButton, {300, 60}, "Greet"},
        {"toggle", WSUElementToggle, {inf, inf}, "Wi-Fi"},
        {"toggle untitled", WSUElementToggle, {inf, inf}},
        {"toggle small", WSUElementToggle, {inf, inf}, "Wi-Fi", WSUControlSizeSmall},
        {"check box", WSUElementCheckBox, {inf, inf}, "Rounded corners"},
        {"check box untitled", WSUElementCheckBox, {inf, inf}},
        {"check box large", WSUElementCheckBox, {inf, inf}, "Rounded corners", WSUControlSizeLarge},
        {"slider", WSUElementSlider, {200, inf}},
        {"slider unproposed", WSUElementSlider, {inf, inf}},
        {"slider small", WSUElementSlider, {200, inf}, nullptr, WSUControlSizeSmall},
        {"slider mini", WSUElementSlider, {200, inf}, nullptr, WSUControlSizeMini},
        {"slider large", WSUElementSlider, {200, inf}, nullptr, WSUControlSizeLarge},
        {"picker", WSUElementPicker, {inf, inf}, nullptr, WSUControlSizeRegular, WSUControlProminenceStandard,
         {"Vanilla", "Chocolate", "Strawberry"}},
        {"picker small", WSUElementPicker, {inf, inf}, nullptr, WSUControlSizeSmall, WSUControlProminenceStandard,
         {"Vanilla", "Chocolate", "Strawberry"}},
        {"segmented", WSUElementSegmented, {inf, inf}, nullptr, WSUControlSizeRegular, WSUControlProminenceStandard,
         {"Day", "Week", "Month"}},
        {"progress bar", WSUElementProgress, {200, inf}},
        {"progress bar indeterminate", WSUElementProgress, {200, inf}, nullptr, WSUControlSizeRegular,
         WSUControlProminenceStandard, {}, false, true},
        {"progress ring", WSUElementProgress, {inf, inf}, nullptr, WSUControlSizeRegular, WSUControlProminenceStandard, {},
         true, false},
        {"progress ring indeterminate", WSUElementProgress, {inf, inf}, nullptr, WSUControlSizeRegular,
         WSUControlProminenceStandard, {}, true, true},
        {"colour well", WSUElementColorWell, {inf, inf}},
        {"stepper", WSUElementStepper, {inf, inf}},
        {"text field", WSUElementTextField, {200, inf}},
        {"text field unproposed", WSUElementTextField, {inf, inf}, nullptr, WSUControlSizeRegular,
         WSUControlProminenceStandard, {}, false, false, 0, "Some text"},
        {"text field font", WSUElementTextField, {200, inf}, nullptr, WSUControlSizeRegular, WSUControlProminenceStandard,
         {}, false, false, 24},
        {"secure field", WSUElementSecureField, {200, inf}},
        {"editor", WSUElementTextEditor, {200, 100}},
    };
    return all;
}

/// A new control with the look, in no window.
WSUElement make(Look const &look)
{
    WSUElement element = wsu_element_create(look.kind);
    if (look.title) wsu_control_set_title(element, look.title);
    if (look.size != WSUControlSizeRegular) wsu_control_set_size(element, look.size);
    if (look.prominence != WSUControlProminenceStandard) wsu_control_set_prominence(element, look.prominence);
    if (!look.items.empty()) wsu_control_set_items(element, look.items.data(), static_cast<int32_t>(look.items.size()));
    if (look.circular || look.indeterminate) wsu_progress_set_style(element, look.indeterminate, look.circular);
    if (look.font_size > 0)
    {
        WSUFontDescription description{};
        description.size = look.font_size;
        description.weight = 400;
        WSUFont font = wsu_font_create(&description);
        wsu_field_set_font(element, font, {0, 0, 0, 1});
        wsu_release(font);
    }
    if (look.text) wsu_field_set_text(element, look.text);
    return element;
}

std::string format(WSUSize size)
{
    char buffer[64];
    std::snprintf(buffer, sizeof buffer, "%.3f x %.3f", size.width, size.height);
    return buffer;
}

/// Equal to within a third of a point: half a pixel at 150%. A text box
/// holding text, measured with no width proposed, may come out one point
/// wider before WinUI has drawn it once (its text layout settles after the
/// first frame; see INTERFACE-NOTES 139), never narrower.
bool close(WSUSize a, WSUSize b, bool holds_text = false)
{
    const double over = a.width - b.width;
    const bool width = holds_text ? over >= -1.0 / 3 && over <= 1 + 1.0 / 3 : std::abs(over) <= 1.0 / 3;
    return width && std::abs(a.height - b.height) <= 1.0 / 3;
}

int g_control_events = 0;

WSUControlCallbacks counting()
{
    WSUControlCallbacks c{};
    c.activated = [](void *) { g_control_events++; };
    c.value_changed = [](void *, double) { g_control_events++; };
    c.text_changed = [](void *, const char *) { g_control_events++; };
    c.editing_changed = [](void *, bool) { g_control_events++; };
    c.color_changed = [](void *, WSUColor) { g_control_events++; };
    c.selection_changed = [](void *, int32_t, int32_t) { g_control_events++; };
    return c;
}

/// Runs a command and resumes with what it printed.
struct RunCapturing
{
    std::wstring command;
    std::string output;
    DWORD exit_code = 1234;
    std::coroutine_handle<> handle;
    bool await_ready() { return false; }
    void await_suspend(std::coroutine_handle<> h)
    {
        handle = h;
        std::thread([this] {
            SECURITY_ATTRIBUTES inherit{sizeof inherit, nullptr, TRUE};
            HANDLE read = nullptr, write = nullptr;
            CreatePipe(&read, &write, &inherit, 0);
            SetHandleInformation(read, HANDLE_FLAG_INHERIT, 0);
            STARTUPINFOW startup{sizeof startup};
            startup.dwFlags = STARTF_USESTDHANDLES;
            startup.hStdOutput = write;
            startup.hStdError = write;
            PROCESS_INFORMATION process{};
            std::wstring line = command;
            if (CreateProcessW(nullptr, line.data(), nullptr, nullptr, TRUE, CREATE_NO_WINDOW, nullptr, nullptr, &startup,
                               &process))
            {
                CloseHandle(write);
                char buffer[4096];
                DWORD count = 0;
                while (ReadFile(read, buffer, sizeof buffer, &count, nullptr) && count > 0) output.append(buffer, count);
                if (WaitForSingleObject(process.hProcess, 60000) == WAIT_OBJECT_0) GetExitCodeProcess(process.hProcess, &exit_code);
                else TerminateProcess(process.hProcess, 99);
                CloseHandle(process.hProcess);
                CloseHandle(process.hThread);
            }
            else
            {
                CloseHandle(write);
            }
            CloseHandle(read);
            wsu_post(resume_from_post, handle.address());
        }).detach();
    }
    RunCapturing &await_resume() { return *this; }
};

} // namespace

/// The child run: measures every look with no window open, prints the
/// sizes, and exits.
void measure_alone_and_exit()
{
    for (auto const &look : looks())
    {
        WSUElement element = make(look);
        const WSUSize size = wsu_control_measure(element, look.proposal);
        std::printf("MEASURE %s|%.4f|%.4f\n", look.name, size.width, size.height);
        wsu_release(element);
    }
    std::fflush(stdout);
    ExitProcess(0);
}

Task scenario_measure()
{
    check(measure_in_place() != nullptr, "the bridge exports its test-only in-place measure");
    if (!measure_in_place()) co_return;

    // Fresh controls, never inserted anywhere.
    std::vector<WSUSize> fresh;
    std::vector<WSUElement> detached;
    g_control_events = 0;
    for (auto const &look : looks())
    {
        WSUElement element = make(look);
        WSUControlCallbacks callbacks = counting();
        wsu_control_set_callbacks(element, &callbacks);
        fresh.push_back(wsu_control_measure(element, look.proposal));
        detached.push_back(element);
    }

    // The same looks loaded in a shown window: WinUI's own measure of them
    // where they are is the truth.
    WSUWindow window = wsu_window_create(WSUWindowStyleTitled, nullptr);
    wsu_window_set_title(window, "WSU bridge measure test");
    wsu_window_set_content_size(window, {700, 500});
    WSUElement root = wsu_window_root(window);
    std::vector<WSUElement> shown;
    double y = 0;
    for (size_t i = 0; i < looks().size(); ++i)
    {
        WSUElement element = make(looks()[i]);
        const WSUSize size = fresh[i];
        wsu_element_set_frame(element, {std::fmod(i * 230.0, 690.0), y, std::isfinite(size.width) ? size.width : 100,
                                        std::isfinite(size.height) ? size.height : 32});
        if (i % 3 == 2) y += 60;
        wsu_element_insert_child(root, element, -1);
        shown.push_back(element);
    }
    wsu_window_show(window, false);
    co_await Delay{800};
    int matched = 0;
    for (size_t i = 0; i < looks().size(); ++i)
    {
        auto const &look = looks()[i];
        const WSUSize truth = measure_in_place()(shown[i], look.proposal);
        const WSUSize measured = wsu_control_measure(shown[i], look.proposal);
        const bool same = close(fresh[i], truth, look.text != nullptr) && close(measured, truth, look.text != nullptr);
        if (same) ++matched;
        check(same, "%s: never in a window %s, in one %s, WinUI's loaded measure %s", look.name, format(fresh[i]).c_str(),
              format(measured).c_str(), format(truth).c_str());
    }

    // With no window open at all: a child run of this program.
    wchar_t exe[MAX_PATH];
    GetModuleFileNameW(nullptr, exe, MAX_PATH);
    auto child = co_await RunCapturing{L"\"" + std::wstring(exe) + L"\" --measure-alone"};
    std::map<std::string, WSUSize> alone;
    size_t at = 0;
    while ((at = child.output.find("MEASURE ", at)) != std::string::npos)
    {
        const size_t end = child.output.find('\n', at);
        std::string line = child.output.substr(at + 8, end == std::string::npos ? std::string::npos : end - at - 8);
        const size_t bar1 = line.find('|'), bar2 = line.find('|', bar1 + 1);
        if (bar1 != std::string::npos && bar2 != std::string::npos)
            alone[line.substr(0, bar1)] = {std::atof(line.substr(bar1 + 1).c_str()), std::atof(line.substr(bar2 + 1).c_str())};
        at = end == std::string::npos ? child.output.size() : end;
    }
    check(child.exit_code == 0 && alone.size() == looks().size(), "a run with no window measures every look (exit %lu, %zu)",
          child.exit_code, alone.size());
    int alone_matched = 0;
    for (size_t i = 0; i < looks().size(); ++i)
    {
        auto const &look = looks()[i];
        auto it = alone.find(look.name);
        const WSUSize truth = measure_in_place()(shown[i], look.proposal);
        if (it != alone.end() && close(it->second, truth, look.text != nullptr)) ++alone_matched;
        else log("  with no window, %s measures %s, loaded %s\n", look.name,
                 it == alone.end() ? "nothing" : format(it->second).c_str(), format(truth).c_str());
    }
    check(alone_matched == static_cast<int>(looks().size()), "with no window open, every look measures as it does loaded (%d of %zu)",
          alone_matched, looks().size());

    // What the shim needs of them.
    auto find = [&](const char *name) {
        for (size_t i = 0; i < looks().size(); ++i)
            if (std::strcmp(looks()[i].name, name) == 0) return fresh[i];
        return WSUSize{0, 0};
    };
    check(find("slider").width == 200 && find("slider").height > 16, "a slider proposed a width takes it, with height (%s)",
          format(find("slider")).c_str());
    check(find("slider").height == 32 && find("slider large").height == 32 && find("slider small").height == 20 &&
              find("slider mini").height == 16 && find("slider mini").width == 200,
          "a slider is 32 high at regular and large sizes (WinUI's), 20 small and 16 mini (%s, %s, %s, %s)",
          format(find("slider")).c_str(), format(find("slider large")).c_str(), format(find("slider small")).c_str(),
          format(find("slider mini")).c_str());
    check(find("progress bar").width == 200 && find("progress bar").height > 0, "a progress bar too (%s)",
          format(find("progress bar")).c_str());
    check(find("button").width > 50 && find("button").height >= 30, "a button is its template's size, not its title's (%s)",
          format(find("button")).c_str());
    check(find("check box").height >= 30 && find("check box").width > 100, "a check box holds its box and title (%s)",
          format(find("check box")).c_str());
    const WSUSize squeezed = wsu_control_measure(detached[0], {20, 10});
    check(squeezed.width == find("button").width && squeezed.height == find("button").height,
          "a button offered less than it needs still reports its own size (%s)", format(squeezed).c_str());
    const char *one[] = {"Strawberry ice cream with sprinkles"};
    const char *two[] = {"Vanilla", "Strawberry ice cream with sprinkles"};
    WSUElement widest = wsu_element_create(WSUElementPicker);
    wsu_control_set_items(widest, one, 1);
    const WSUSize long_only = wsu_control_measure(widest, {inf, inf});
    wsu_control_set_items(widest, two, 2);
    wsu_control_set_value(widest, 0);
    const WSUSize short_shown = wsu_control_measure(widest, {inf, inf});
    check(short_shown.width == long_only.width && long_only.width > find("picker").width + 60,
          "a picker is as wide as its widest item needs, whichever is shown (%.1f, %.1f, %.1f)", short_shown.width,
          long_only.width, find("picker").width);
    wsu_release(widest);

    // Editors: content height does not depend on where the editor is.
    WSUElement loose = make({"editor", WSUElementTextEditor, {200, 100}});
    wsu_field_set_text(loose, "one\ntwo\nthree");
    WSUElement placed = shown.back();
    wsu_field_set_text(placed, "one\ntwo\nthree");
    const double loose_height = wsu_field_content_height(loose, 200), placed_height = wsu_field_content_height(placed, 200);
    check(loose_height == placed_height && loose_height > 50, "an editor's content height is the same in and out of a window (%.2f, %.2f)",
          loose_height, placed_height);
    wsu_release(loose);

    // Measuring leaves the control alone: still in no window, no callbacks,
    // its value and text as they were.
    co_await Delay{200};
    bool all_detached = true;
    for (auto element : detached) all_detached = all_detached && wsu_element_window(element) == nullptr;
    check(all_detached, "measured controls stay in no window");
    check(g_control_events == 0, "measuring fires no callbacks (%d)", g_control_events);

    // Measuring costs little when nothing changed, and a measure when it did.
    WSUElement button = detached[0];
    LARGE_INTEGER frequency, start, middle, end;
    QueryPerformanceFrequency(&frequency);
    QueryPerformanceCounter(&start);
    for (int i = 0; i < 1000; ++i) wsu_control_measure(button, {inf, inf});
    QueryPerformanceCounter(&middle);
    for (int i = 0; i < 200; ++i)
    {
        wsu_control_set_title(button, i % 2 ? "Greet" : "Say hello to everyone");
        wsu_control_measure(button, {inf, inf});
    }
    QueryPerformanceCounter(&end);
    const double same_us = (middle.QuadPart - start.QuadPart) * 1e6 / frequency.QuadPart / 1000;
    const double changed_us = (end.QuadPart - middle.QuadPart) * 1e6 / frequency.QuadPart / 200;
    log("  a measurement costs %.2f us unchanged, %.1f us after a title change\n", same_us, changed_us);
    check(same_us < 20, "an unchanged control is measured from its last measurement (%.2f us)", same_us);

    // Nothing new is visible, to the user or to UI Automation, whose tree
    // holds visible windows: the only visible window is the one shown. The
    // measuring host's window is never shown, its twins are raw to UI
    // Automation besides, and they neither take focus nor are hit.
    std::string listed;
    auto visible = own_top_level_windows(true);
    for (HWND hwnd : visible)
    {
        wchar_t text[128] = {};
        GetWindowTextW(hwnd, text, 128);
        char utf8[256] = {};
        WideCharToMultiByte(CP_UTF8, 0, text, -1, utf8, sizeof utf8, nullptr, nullptr);
        listed += std::string("\"") + utf8 + "\" ";
    }
    check(visible.size() == 1 && visible[0] == find_own_window(nullptr, L"WSU bridge measure test"),
          "the only visible window is the one shown, not the measuring host (%s)", listed.c_str());

    for (auto element : shown) wsu_release(element);
    wsu_window_close(window);
    wsu_release(window);

    // In a window with a menu bar (which sits above the content) controls
    // load at the size they are measured at, as in one without.
    WSUMenu file = wsu_menu_create("File", nullptr);
    WSUMenuItem quit{};
    quit.title = "Quit";
    quit.enabled = true;
    quit.tag = 1;
    wsu_menu_set_items(file, &quit, 1);
    WSUMenu bar = wsu_menu_create("", nullptr);
    WSUMenuItem top{};
    top.title = "File";
    top.enabled = true;
    top.submenu = file;
    wsu_menu_set_items(bar, &top, 1);
    WSUWindow menued = wsu_window_create(WSUWindowStyleTitled, nullptr);
    wsu_window_set_title(menued, "WSU bridge measure menu test");
    wsu_window_set_menu_bar(menued, bar);
    wsu_window_set_content_size(menued, {500, 200});
    std::vector<std::pair<size_t, WSUElement>> in_menued;
    double x = 0;
    for (size_t i = 0; i < looks().size(); ++i)
    {
        const char *name = looks()[i].name;
        if (std::strcmp(name, "button") && std::strcmp(name, "check box") && std::strcmp(name, "slider") &&
            std::strcmp(name, "picker") && std::strcmp(name, "text field"))
            continue;
        WSUElement element = make(looks()[i]);
        wsu_element_set_frame(element, {x, 10, fresh[i].width, fresh[i].height});
        x += 100;
        wsu_element_insert_child(wsu_window_root(menued), element, -1);
        in_menued.push_back({i, element});
    }
    wsu_window_show(menued, false);
    co_await Delay{600};
    int same_with_menu = 0;
    for (auto [i, element] : in_menued)
    {
        if (close(fresh[i], measure_in_place()(element, looks()[i].proposal))) ++same_with_menu;
        wsu_release(element);
    }
    check(same_with_menu == static_cast<int>(in_menued.size()), "with a menu bar, controls load as measured (%d of %zu)",
          same_with_menu, in_menued.size());
    wsu_window_close(menued);
    wsu_release(menued);
    wsu_release(bar);
    wsu_release(file);
    for (auto element : detached) wsu_release(element);
    co_await Delay{100};
}

// MARK: A slider's height follows its control size

namespace {

/// The rows of `p` holding ink (alpha over a quarter) between columns
/// `from` and `to` (points), as the first and last such row's top and
/// bottom in points; {-1, -1} for none.
std::pair<double, double> ink_rows(Pixels const &p, double from, double to)
{
    int top = -1, bottom = -1;
    const int x0 = std::max(0, static_cast<int>(std::floor(from * p.scale)));
    const int x1 = std::min(p.width, static_cast<int>(std::ceil(to * p.scale)));
    for (int y = 0; y < p.height; ++y)
        for (int x = x0; x < x1; ++x)
            if (p.at_pixel(x, y).a > 64)
            {
                if (top < 0) top = y;
                bottom = y;
                break;
            }
    if (top < 0) return {-1, -1};
    return {top / p.scale, (bottom + 1) / p.scale};
}

/// The least height the thumb's disc shows at a control size: its box and
/// the 2 points WinUI's template draws beyond it, less a point.
double slider_disc_minimum(WSUControlSize size)
{
    return size == WSUControlSizeMini ? 13 : size == WSUControlSizeSmall ? 17 : 21;
}

} // namespace

Task scenario_slider_size()
{
    if (!check(measure_in_place() != nullptr, "the bridge exports its test-only in-place measure")) co_return;
    WSUWindow window = wsu_window_create(WSUWindowStyleTitled, nullptr);
    wsu_window_set_title(window, "WSU bridge slider size test");
    wsu_window_set_content_size(window, {220, 150});
    struct Case
    {
        const char *name;
        WSUControlSize size;
        double height;
    };
    const Case cases[] = {{"regular", WSUControlSizeRegular, 32}, {"small", WSUControlSizeSmall, 20},
                          {"mini", WSUControlSizeMini, 16}};
    std::vector<WSUElement> sliders;
    double y = 10;
    for (auto const &c : cases)
    {
        WSUElement slider = wsu_element_create(WSUElementSlider);
        wsu_control_set_range(slider, 0, 1, 0);
        wsu_control_set_value(slider, 0.5);
        wsu_control_set_size(slider, c.size);
        const WSUSize size = wsu_control_measure(slider, {160, inf});
        check(size.width == 160 && size.height == c.height, "a %s slider measures 160 x %.0f (%s)", c.name, c.height,
              format(size).c_str());
        wsu_element_set_frame(slider, {10, y, 160, size.height});
        y += size.height + 10;
        wsu_element_insert_child(wsu_window_root(window), slider, -1);
        sliders.push_back(slider);
    }
    wsu_window_show(window, false);
    co_await Delay{700};

    // Shown: loaded at the size measured, the track centred, and the thumb's
    // disc inside the frame with room above and below, centred too.
    for (size_t i = 0; i < sliders.size(); ++i)
    {
        auto const &c = cases[i];
        const WSUSize loaded = measure_in_place()(sliders[i], {160, inf});
        Pixels p = co_await Render{sliders[i], 160};
        const auto track = ink_rows(p, 4, 30);   // left of the thumb, at the value's half
        const auto disc = ink_rows(p, 60, 100);  // around the thumb, at the middle
        const double track_centre = (track.first + track.second) / 2, disc_centre = (disc.first + disc.second) / 2;
        check(std::abs(loaded.height - c.height) < 1.0 / 3, "%s: loaded in a window it is %.2f high", c.name, loaded.height);
        check(p.ok && track.first >= 0 && std::abs(track_centre - c.height / 2) <= 0.5 &&
                  track.second - track.first <= 5.5,
              "%s: the track is centred (rows %.2f to %.2f of %.0f)", c.name, track.first, track.second, c.height);
        check(p.ok && disc.first > 0.4 && disc.second < c.height - 0.4 && std::abs(disc_centre - c.height / 2) <= 0.5 &&
                  disc.second - disc.first >= slider_disc_minimum(c.size),
              "%s: the thumb's disc is whole inside the frame, centred (rows %.2f to %.2f of %.0f)", c.name, disc.first,
              disc.second, c.height);
    }

    // A loaded slider made mini, and back: the template follows at once.
    wsu_control_set_size(sliders[0], WSUControlSizeMini);
    wsu_element_set_frame(sliders[0], {10, 10, 160, 16});
    co_await Delay{300};
    const WSUSize made_mini = measure_in_place()(sliders[0], {160, inf});
    const WSUSize measured_mini = wsu_control_measure(sliders[0], {160, inf});
    Pixels mini = co_await Render{sliders[0], 160};
    const auto mini_disc = ink_rows(mini, 60, 100);
    check(std::abs(made_mini.height - 16) < 1.0 / 3 && measured_mini.height == 16 && mini_disc.first > 0.4 &&
              mini_disc.second < 15.6,
          "a loaded slider made mini is 16 high in place and measured, its thumb inside (%s, %s, rows %.2f to %.2f)",
          format(made_mini).c_str(), format(measured_mini).c_str(), mini_disc.first, mini_disc.second);
    wsu_control_set_size(sliders[0], WSUControlSizeRegular);
    wsu_element_set_frame(sliders[0], {10, 10, 160, 32});
    co_await Delay{300};
    const WSUSize back = measure_in_place()(sliders[0], {160, inf});
    check(std::abs(back.height - 32) < 1.0 / 3 && wsu_control_measure(sliders[0], {160, inf}).height == 32,
          "and made regular again it is WinUI's 32 again (%s)", format(back).c_str());

    // The synchronous render draws the thumb for the size, inside the frame.
    WSUImage image = wsu_element_render_image(sliders[2], 2);
    static std::pair<int, int> rows;
    rows = {-1, -1};
    if (image)
        wsu_image_read_pixels(image,
                              [](void *, const uint8_t *pixels, int32_t w, int32_t h, int32_t stride) {
                                  for (int32_t row = 0; row < h; ++row)
                                      for (int32_t x = 0; x < w; ++x)
                                          if (pixels[row * stride + x * 4 + 3] > 64)
                                          {
                                              if (rows.first < 0) rows.first = row;
                                              rows.second = row;
                                              break;
                                          }
                              },
                              nullptr);
    check(image && rows.first > 0 && rows.second < 31, "the synchronous render draws a mini slider's thumb inside its 16 points (rows %d to %d of 32 pixels)",
          rows.first, rows.second);
    wsu_release(image);

    for (auto slider : sliders) wsu_release(slider);
    wsu_window_close(window);
    wsu_release(window);
}

} // namespace bridge_tests
