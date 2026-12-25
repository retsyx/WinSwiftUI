// ApplicationTests.cpp: the run loop's will_wait, the order at launch, a
// single instance, and the functions any thread may call.
#include "TestSupport.h"

namespace bridge_tests {

Task scenario_application()
{
    // Launch order: `launched` first, then what was posted before the loop ran.
    co_await Delay{100};
    check(g_launch_order == "launched,early post", "at launch: %s", g_launch_order.c_str());

    // will_wait: once the loop has run what was pending, and not while idle.
    // Posted work runs first; will_wait follows once nothing is pending.
    const int before = g_will_wait_calls;
    static int at_post = -1;
    wsu_post([](void *) { at_post = g_will_wait_calls; }, nullptr);
    co_await Delay{100};
    check(at_post == before && g_will_wait_calls > before,
          "will_wait is called after posted work runs, not before it (%d times)", g_will_wait_calls - before);
    co_await Delay{100};
    const int idle_start = g_will_wait_calls;
    co_await Delay{600};
    const int idle = g_will_wait_calls - idle_start;
    check(idle < 20, "an idle loop does not spin on will_wait (%d calls in 600 ms)", idle);

    // A second launch with the same single-instance key hands its files and
    // URLs to this instance's open_urls and exits.
    wchar_t exe[MAX_PATH];
    GetModuleFileNameW(nullptr, exe, MAX_PATH);
    wchar_t temp[MAX_PATH];
    GetTempPathW(MAX_PATH, temp);
    std::wstring file = std::wstring(temp) + L"wsu-single-instance-test.txt";
    if (FILE *f = nullptr; _wfopen_s(&f, file.c_str(), L"wb") == 0) std::fclose(f);
    // A default of the argument domain and its value are not things to open,
    // though the value is a file that exists, or a URL.
    std::wstring command = L"\"" + std::wstring(exe) + L"\" --second-instance " +
                           std::wstring(g_instance_key.begin(), g_instance_key.end()) + L" -wsuTestDefault \"" + file +
                           L"\" -wsuOtherDefault https://example.com/not-opened \"" + file +
                           L"\" https://example.com/path?q=1";
    g_opened_urls.clear();
    static DWORD exit_code = 1234;
    struct RunChild
    {
        std::wstring command;
        bool await_ready() { return false; }
        void await_suspend(std::coroutine_handle<> handle)
        {
            std::thread([command = command, handle] {
                STARTUPINFOW startup{sizeof startup};
                PROCESS_INFORMATION process{};
                std::wstring line = command;
                if (CreateProcessW(nullptr, line.data(), nullptr, nullptr, FALSE, CREATE_NO_WINDOW, nullptr, nullptr,
                                   &startup, &process))
                {
                    if (WaitForSingleObject(process.hProcess, 30000) == WAIT_OBJECT_0)
                        GetExitCodeProcess(process.hProcess, &exit_code);
                    else
                        TerminateProcess(process.hProcess, 99);
                    CloseHandle(process.hProcess);
                    CloseHandle(process.hThread);
                }
                wsu_post(resume_from_post, handle.address());
            }).detach();
        }
        void await_resume() {}
    };
    co_await RunChild{command};
    co_await Delay{200};
    check(exit_code == 0, "the second instance exits at once (exit code %lu)", exit_code);
    wchar_t file_url[MAX_PATH * 2];
    DWORD length = MAX_PATH * 2;
    UrlCreateFromPathW(file.c_str(), file_url, &length, 0);
    char expected_file[MAX_PATH * 2];
    WideCharToMultiByte(CP_UTF8, 0, file_url, -1, expected_file, sizeof expected_file, nullptr, nullptr);
    check(g_opened_urls.size() == 2 && g_opened_urls[0] == expected_file &&
              g_opened_urls[1] == "https://example.com/path?q=1",
          "the first instance's open_urls gets its file and URL (%zu: %s %s)", g_opened_urls.size(),
          g_opened_urls.size() > 0 ? g_opened_urls[0].c_str() : "", g_opened_urls.size() > 1 ? g_opened_urls[1].c_str() : "");
    DeleteFileW(file.c_str());

    // A further launch with nothing to open asks the first instance to reopen.
    const int reopened = g_reopen_calls;
    const size_t opened = g_opened_urls.size();
    exit_code = 1234;
    co_await RunChild{L"\"" + std::wstring(exe) + L"\" --second-instance " +
                      std::wstring(g_instance_key.begin(), g_instance_key.end())};
    co_await Delay{200};
    check(exit_code == 0 && g_reopen_calls == reopened + 1 && g_opened_urls.size() == opened,
          "a further launch with nothing to open calls reopen, not open_urls (exit %lu, reopen %d)", exit_code,
          g_reopen_calls - reopened);

    // What an app is started to open comes before `launched`, all at once.
    exit_code = 1234;
    co_await RunChild{L"\"" + std::wstring(exe) + L"\" --opens-at-launch yes wsu-test://one wsu-test://two"};
    check(exit_code == 112, "at launch open_urls comes before launched, once with both URLs (exit %lu)", exit_code);
}

Task scenario_threads()
{
    // Paths, fonts and images may be made and read on any thread. In a Debug
    // bridge a function that is not "any thread" would end the process here.
    struct Results
    {
        bool path = false, font = false, image = false, encoded = false, symbol = false;
        double encoded_width = 0;
    };
    static Results results;
    struct OffThread
    {
        bool await_ready() { return false; }
        void await_suspend(std::coroutine_handle<> handle)
        {
            std::thread([handle] {
                WSUPath path = wsu_path_create();
                wsu_path_add_rounded_rect(path, {0, 0, 10, 10}, {2, 2}, true);
                wsu_path_add_arc(path, {5, 5}, 3, 0, 3, false);
                wsu_retain(path);
                wsu_release(path);
                wsu_release(path);
                results.path = true;
                WSUFontDescription description{};
                description.size = 12;
                description.weight = 400;
                WSUFont font = wsu_font_create(&description);
                WSUFontMetrics metrics{};
                wsu_font_metrics(font, &metrics);
                results.font = font && metrics.ascent > 5;
                wsu_release(font);
                std::vector<uint8_t> pixels(8 * 8 * 4, 255);
                WSUImage image = wsu_image_create_pixels(pixels.data(), 8, 8, 32, WSUPixelFormatBGRA8Premultiplied, 2);
                results.image = image && wsu_image_size(image).width == 4;
                wsu_image_set_template(image, true);
                std::vector<uint8_t> png;
                wsu_image_encode(
                    image, "public.png", 1,
                    [](void *c, const uint8_t *b, size_t n) { static_cast<std::vector<uint8_t> *>(c)->assign(b, b + n); },
                    &png);
                WSUImage decoded = wsu_image_create_encoded(png.data(), png.size(), 4);
                results.encoded = decoded != nullptr;
                if (decoded) results.encoded_width = wsu_image_size(decoded).width;
                WSUImage symbol = wsu_image_create_symbol("Add", 12, 400);
                results.symbol = symbol != nullptr;
                wsu_release(symbol);
                wsu_release(decoded);
                wsu_release(image);
                wsu_post(resume_from_post, handle.address());
            }).detach();
        }
        void await_resume() {}
    };
    co_await OffThread{};
    check(results.path, "paths are built and released on another thread");
    check(results.font, "fonts are made and measured on another thread");
    check(results.image, "images are made and sized on another thread");
    check(results.encoded && results.encoded_width == 2, "images are encoded and decoded on another thread (%.1f points wide)",
          results.encoded_width);
    check(results.symbol, "symbols are made on another thread");
}

} // namespace bridge_tests
