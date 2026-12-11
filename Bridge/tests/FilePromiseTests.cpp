// FilePromiseTests.cpp: file promises in a drag the app starts (version 9).
//
// The system's drag loop follows the real pointer, so the drag is begun by a
// press of `wsu_testing_pointer` as one of `wsu_testing_drag`'s, and released
// over another program's drop target by `wsu_testing_drop_outside`, which
// gives that target the data object a real drag gives the system. Two
// targets: one of the test's own, which reads the file drop list as Windows
// programs do (when the drag enters and when it is dropped), and the
// shell's own drop target of a folder in the test's temporary folder, which
// File Explorer's windows and the desktop use. The promises are written by
// threads of the test's.
#include "TestSupport.h"

#include <shlobj.h>

namespace bridge_tests {

namespace {

using TestingDrag = int32_t (*)(WSUWindow, int32_t, WSUPoint, const WSUDataItem *, int32_t, uint32_t);
using TestingPointer = WSUStatus (*)(WSUWindow, int32_t, WSUPoint, uint32_t);
using TestingDropOutside = int32_t (*)(const char *, IDropTarget *, uint32_t);

template <typename F> F testing(const char *name)
{
    return reinterpret_cast<F>(GetProcAddress(GetModuleHandleW(L"WSUBridge.dll"), name));
}

std::wstring wide(std::string const &text)
{
    std::wstring result(text.size(), L'\0');
    result.resize(static_cast<size_t>(MultiByteToWideChar(CP_UTF8, 0, text.data(), static_cast<int>(text.size()), result.data(),
                                                          static_cast<int>(result.size()))));
    return result;
}

std::string utf8(std::wstring const &text)
{
    std::string result(text.size() * 3, '\0');
    result.resize(static_cast<size_t>(WideCharToMultiByte(CP_UTF8, 0, text.data(), static_cast<int>(text.size()), result.data(),
                                                          static_cast<int>(result.size()), nullptr, nullptr)));
    return result;
}

bool exists(std::wstring const &path)
{
    return GetFileAttributesW(path.c_str()) != INVALID_FILE_ATTRIBUTES;
}

std::wstring parent(std::wstring const &path)
{
    return path.substr(0, path.find_last_of(L'\\'));
}

std::string read_file(std::wstring const &path)
{
    std::string contents;
    HANDLE file = CreateFileW(path.c_str(), GENERIC_READ, FILE_SHARE_READ, nullptr, OPEN_EXISTING, 0, nullptr);
    if (file == INVALID_HANDLE_VALUE) return "(missing)";
    char buffer[256];
    DWORD read = 0;
    while (ReadFile(file, buffer, sizeof buffer, &read, nullptr) && read) contents.append(buffer, read);
    CloseHandle(file);
    return contents;
}

bool write_file(std::wstring const &path, std::string const &contents)
{
    HANDLE file = CreateFileW(path.c_str(), GENERIC_WRITE, 0, nullptr, CREATE_NEW, 0, nullptr);
    if (file == INVALID_HANDLE_VALUE) return false;
    DWORD written = 0;
    const bool ok = WriteFile(file, contents.data(), static_cast<DWORD>(contents.size()), &written, nullptr) != 0;
    CloseHandle(file);
    return ok;
}

/// Removes a folder of the test's own, with what is in it.
void remove_tree(std::wstring const &folder)
{
    WIN32_FIND_DATAW found;
    HANDLE find = FindFirstFileW((folder + L"\\*").c_str(), &found);
    if (find != INVALID_HANDLE_VALUE)
    {
        do
        {
            const std::wstring name = found.cFileName;
            if (name == L"." || name == L"..") continue;
            if (found.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) remove_tree(folder + L"\\" + name);
            else DeleteFileW((folder + L"\\" + name).c_str());
        } while (FindNextFileW(find, &found));
        FindClose(find);
    }
    RemoveDirectoryW(folder.c_str());
}

/// The paths in a data object's file drop list.
std::vector<std::wstring> file_list(IDataObject *object)
{
    std::vector<std::wstring> files;
    FORMATETC format{CF_HDROP, nullptr, DVASPECT_CONTENT, -1, TYMED_HGLOBAL};
    STGMEDIUM medium{};
    if (FAILED(object->GetData(&format, &medium))) return files;
    if (auto drop = static_cast<const DROPFILES *>(GlobalLock(medium.hGlobal)))
    {
        if (drop->fWide)
        {
            auto p = reinterpret_cast<const wchar_t *>(reinterpret_cast<const uint8_t *>(drop) + drop->pFiles);
            while (*p)
            {
                files.emplace_back(p);
                p += files.back().size() + 1;
            }
        }
        GlobalUnlock(medium.hGlobal);
    }
    ReleaseStgMedium(&medium);
    return files;
}

DWORD preferred_effect(IDataObject *object)
{
    FORMATETC format{static_cast<CLIPFORMAT>(RegisterClipboardFormatW(CFSTR_PREFERREDDROPEFFECT)), nullptr, DVASPECT_CONTENT, -1,
                     TYMED_HGLOBAL};
    STGMEDIUM medium{};
    if (FAILED(object->GetData(&format, &medium))) return 0;
    DWORD effect = 0;
    if (auto value = static_cast<const DWORD *>(GlobalLock(medium.hGlobal)))
    {
        effect = *value;
        GlobalUnlock(medium.hGlobal);
    }
    ReleaseStgMedium(&medium);
    return effect;
}

bool all_exist(std::vector<std::wstring> const &paths)
{
    for (auto const &path : paths)
        if (!exists(path)) return false;
    return true;
}

bool none_exist(std::vector<std::wstring> const &paths)
{
    for (auto const &path : paths)
        if (exists(path)) return false;
    return true;
}

/// Another program's drop target: it reads the file drop list as the drag
/// enters and as it is dropped, takes copies and copies nothing itself.
struct RecordingTarget final : IDropTarget
{
    std::string log;
    std::vector<std::wstring> entered, dropped;
    bool entered_exist = true, dropped_exist = false;
    DWORD preferred = 0;

    HRESULT __stdcall QueryInterface(REFIID iid, void **out) override
    {
        if (iid == IID_IUnknown || iid == IID_IDropTarget)
        {
            *out = static_cast<IDropTarget *>(this);
            return S_OK;
        }
        *out = nullptr;
        return E_NOINTERFACE;
    }
    // Kept by the scenario for the whole run.
    ULONG __stdcall AddRef() override { return 2; }
    ULONG __stdcall Release() override { return 1; }
    HRESULT __stdcall DragEnter(IDataObject *object, DWORD, POINTL, DWORD *effect) override
    {
        log += "enter,";
        entered = file_list(object);
        entered_exist = !none_exist(entered);
        preferred = preferred_effect(object);
        *effect &= DROPEFFECT_COPY;
        return S_OK;
    }
    HRESULT __stdcall DragOver(DWORD, POINTL, DWORD *effect) override
    {
        log += "over,";
        *effect &= DROPEFFECT_COPY;
        return S_OK;
    }
    HRESULT __stdcall DragLeave() override
    {
        log += "leave,";
        return S_OK;
    }
    HRESULT __stdcall Drop(IDataObject *object, DWORD, POINTL, DWORD *effect) override
    {
        log += "drop,";
        dropped = file_list(object);
        dropped_exist = all_exist(dropped);
        *effect = DROPEFFECT_COPY;
        return S_OK;
    }
};

// MARK: The app's promises

struct Promise
{
    std::string name;
    std::string contents;
    bool folder = false;
    bool fails = false;
};

std::vector<Promise> g_promises;
struct Write
{
    int32_t index;
    std::wstring path;
    bool on_ui_thread;
};
std::vector<Write> g_writes;
DWORD g_ui_thread_id = 0;
/// Writers wait for this before they write, while it is set.
HANDLE g_hold = nullptr;
std::vector<uint32_t> g_completions;
WSUWindow g_window = nullptr;
WSUElement g_source = nullptr;
WSUStatus g_started = -1;
std::vector<const char *> g_names;

/// Writes promise `index` at `path` on a thread of its own, as an app's
/// writer on a background queue does.
void write_promise(void *, int32_t index, const char *path, void (*done)(void *, bool), void *done_context)
{
    g_writes.push_back({index, wide(path), GetCurrentThreadId() == g_ui_thread_id});
    Promise promise = g_promises[static_cast<size_t>(index)];
    std::thread([promise, path = wide(path), done, done_context, hold = g_hold] {
        if (hold) WaitForSingleObject(hold, 10000);
        bool ok = !promise.fails;
        if (ok && promise.folder)
            ok = CreateDirectoryW(path.c_str(), nullptr) && write_file(path + L"\\Inside.txt", promise.contents);
        else if (ok)
            ok = write_file(path, promise.contents);
        done(done_context, ok);
    }).detach();
}

/// Begins a drag of the given promises (and a text item) from the source,
/// as one `wsu_testing_drag` moves.
bool begin_promising(std::vector<Promise> promises)
{
    g_promises = std::move(promises);
    g_writes.clear();
    g_completions.clear();
    g_started = -1;
    testing<TestingDrag>("wsu_testing_drag")(nullptr, 4, {}, nullptr, 0, 0);
    testing<TestingPointer>("wsu_testing_pointer")(g_window, 0, {10, 10}, WSUPointerButtonPrimary);
    testing<TestingPointer>("wsu_testing_pointer")(g_window, 2, {10, 10}, WSUPointerButtonPrimary);
    return g_started == 0;
}

Task wait_until(std::function<bool()> done, int milliseconds)
{
    for (int waited = 0; waited < milliseconds && !done(); waited += 20) co_await Delay{20};
}

} // namespace

Task scenario_file_promises()
{
    auto drop_outside = testing<TestingDropOutside>("wsu_testing_drop_outside");
    if (!check(drop_outside != nullptr, "the bridge exports wsu_testing_drop_outside")) co_return;
    g_ui_thread_id = GetCurrentThreadId();
    g_window = wsu_window_create(WSUWindowStyleTitled | WSUWindowStyleClosable, nullptr);
    wsu_window_set_title(g_window, "WSU bridge file promise test");
    wsu_window_set_content_size(g_window, {400, 300});
    wsu_window_set_frame(g_window, {160, 160, wsu_window_frame(g_window).width, wsu_window_frame(g_window).height});
    wsu_window_show(g_window, false);
    co_await Delay{300};

    g_source = container({0, 0, 100, 100}, {0, 0, 0, 0});
    WSUInputCallbacks source_callbacks{};
    source_callbacks.pointer_down = [](void *, const WSUPointerEvent *) {
        static const char text[] = "hello";
        WSUDataItem item{"public.utf8-plain-text", reinterpret_cast<const uint8_t *>(text), 5};
        g_names.clear();
        for (auto const &promise : g_promises) g_names.push_back(promise.name.c_str());
        WSUFilePromises promises{g_names.data(), static_cast<int32_t>(g_names.size()), nullptr, write_promise};
        g_started = wsu_drag_begin(g_source, &item, 1, &promises, nullptr, WSUDragOperationCopy | WSUDragOperationMove,
                                   [](void *, uint32_t operation) { g_completions.push_back(operation); }, nullptr);
        return true;
    };
    wsu_element_set_input_callbacks(g_source, &source_callbacks);
    wsu_element_insert_child(wsu_window_root(g_window), g_source, -1);

    // Another program's target: the promised paths are listed before they
    // exist, written once each when the drag is released over it, and the
    // drop waits for them.
    static RecordingTarget recorder;
    const bool began =
        begin_promising({{"Notes.md", "notes"}, {"Data sheets", "inside", true}, {"bad:name?.txt", "bad"}, {"NUL.txt", "nul"}});
    check(began, "wsu_drag_begin takes promises (0x%08X)", static_cast<unsigned>(g_started));
    check(drop_outside(nullptr, &recorder, 200) == 0, "dropped outside");
    check(recorder.entered.size() == 4, "the file drop list names the four promised paths (%zu)", recorder.entered.size());
    if (recorder.entered.size() == 4)
    {
        wchar_t temporary[MAX_PATH + 1];
        GetTempPathW(MAX_PATH + 1, temporary);
        const std::wstring drag_folder = parent(parent(recorder.entered[0]));
        const std::wstring expected = std::wstring(temporary) + L"WSUPromisedFiles-" + std::to_wstring(GetCurrentProcessId()) + L"-";
        check(_wcsnicmp(drag_folder.c_str(), expected.c_str(), expected.size()) == 0,
              "in a folder of the drag's own in the temporary folder (%s)", utf8(drag_folder).c_str());
        check(!recorder.entered_exist && exists(drag_folder), "none written while the drag is over the target; the folder is there");
        auto name = [](std::wstring const &path) { return utf8(path.substr(path.find_last_of(L'\\') + 1)); };
        check(name(recorder.entered[0]) == "Notes.md" && name(recorder.entered[1]) == "Data sheets" &&
                  name(recorder.entered[2]) == "bad_name_.txt" && name(recorder.entered[3]) == "_NUL.txt",
              "named as promised, made valid for Windows (%s, %s, %s, %s)", name(recorder.entered[0]).c_str(),
              name(recorder.entered[1]).c_str(), name(recorder.entered[2]).c_str(), name(recorder.entered[3]).c_str());
        check(parent(recorder.entered[0]) != parent(recorder.entered[1]), "each promise in a folder of its own");
        check(recorder.preferred == DROPEFFECT_COPY, "the drag prefers a copy (%lu)", recorder.preferred);
        check(g_writes.size() == 4 && g_writes[0].on_ui_thread && g_writes[3].on_ui_thread,
              "each promise is asked for once, on the UI thread, as the drag is released (%zu)", g_writes.size());
        check(g_writes.size() == 4 && g_writes[1].path == recorder.entered[1], "at the path the list names");
        check(recorder.log == "enter,over,", "the drop waits for the writers (%s)", recorder.log.c_str());
        co_await wait_until([] { return !g_completions.empty(); }, 5000);
        check(recorder.log == "enter,over,drop,", "then it is dropped (%s)", recorder.log.c_str());
        check(recorder.dropped == recorder.entered && recorder.dropped_exist, "on a list of the files written, all there");
        check(read_file(recorder.entered[1] + L"\\Inside.txt") == "inside", "a promised folder with what is in it");
        check(g_completions.size() == 1 && g_completions[0] == WSUDragOperationCopy, "the drag ends with the target's copy");
        check(g_writes.size() == 4, "and nothing is written again");
        co_await wait_until([&] { return !exists(drag_folder); }, 3000);
        check(!exists(drag_folder), "the drag's folder is removed after it lingers");
    }

    // A promise that fails is left out of the drop; when all fail, the drag
    // is cancelled.
    recorder = RecordingTarget{};
    begin_promising({{"Good.txt", "good"}, {"Bad.txt", "", false, true}});
    drop_outside(nullptr, &recorder, 0);
    co_await wait_until([] { return !g_completions.empty(); }, 5000);
    check(recorder.log == "enter,over,drop," && recorder.dropped.size() == 1 && recorder.entered.size() == 2 &&
              recorder.dropped[0] == recorder.entered[0],
          "the drop lists only what was written (%s, %zu)", recorder.log.c_str(), recorder.dropped.size());
    recorder = RecordingTarget{};
    begin_promising({{"Bad.txt", "", false, true}});
    drop_outside(nullptr, &recorder, 0);
    co_await wait_until([] { return !g_completions.empty(); }, 5000);
    check(recorder.log == "enter,over,leave," && g_completions.size() == 1 && g_completions[0] == 0,
          "nothing written: the target is left and the drag ends with no operation (%s)", recorder.log.c_str());
    co_await wait_until([&] { return recorder.entered.empty() || !exists(parent(parent(recorder.entered[0]))); }, 3000);
    check(!recorder.entered.empty() && !exists(parent(parent(recorder.entered[0]))), "its folder is removed");

    // Cancelled while writing: the target is left, and the folder goes once
    // the writer is done.
    recorder = RecordingTarget{};
    g_hold = CreateEventW(nullptr, TRUE, FALSE, nullptr);
    begin_promising({{"Late.txt", "late"}});
    drop_outside(nullptr, &recorder, 0);
    testing<TestingDrag>("wsu_testing_drag")(g_window, 3, {}, nullptr, 0, 0);
    check(g_completions.size() == 1 && g_completions[0] == 0, "Escape while the files are written cancels the drag");
    SetEvent(g_hold);
    CloseHandle(g_hold);
    g_hold = nullptr;
    co_await wait_until([] { return recorder.log.find("leave") != std::string::npos; }, 3000);
    check(recorder.log == "enter,over,leave,", "the target is left once the writer is done (%s)", recorder.log.c_str());
    co_await wait_until([&] { return !recorder.entered.empty() && !exists(parent(parent(recorder.entered[0]))); }, 3000);
    check(!recorder.entered.empty() && !exists(parent(parent(recorder.entered[0]))), "and the folder is removed");

    // Inside the app nothing is written.
    begin_promising({{"Never.txt", "never"}});
    testing<TestingDrag>("wsu_testing_drag")(g_window, 1, {200, 200}, nullptr, 0, 0);
    testing<TestingDrag>("wsu_testing_drag")(g_window, 2, {210, 200}, nullptr, 0, 0);
    check(g_writes.empty() && g_completions.size() == 1, "a drop on the app's own window writes no promise");

    // The shell's own drop target of a folder: File Explorer's.
    wchar_t temporary[MAX_PATH + 1];
    GetTempPathW(MAX_PATH + 1, temporary);
    const std::wstring destination = std::wstring(temporary) + L"WSUBridgeTests-promises-" + std::to_wstring(GetCurrentProcessId());
    remove_tree(destination);
    CreateDirectoryW(destination.c_str(), nullptr);
    begin_promising({{"Report.txt", "report"}, {"Library", "in a folder", true}});
    check(drop_outside(utf8(destination).c_str(), nullptr, 200) == 0, "dropped on the shell's drop target of a folder");
    co_await wait_until([] { return !g_completions.empty(); }, 10000);
    // The completion follows the target's Drop at once.
    log("  (the shell's Drop had %s copied the files when it returned)\n",
        exists(destination + L"\\Library\\Inside.txt") ? "already" : "not yet");
    co_await wait_until([&] { return exists(destination + L"\\Library\\Inside.txt"); }, 10000);
    check(g_completions.size() == 1 && g_completions[0] == WSUDragOperationCopy,
          "the shell copies the promised files (%u)", g_completions.empty() ? 99u : g_completions[0]);
    check(read_file(destination + L"\\Report.txt") == "report", "the file is where it was dropped");
    check(read_file(destination + L"\\Library\\Inside.txt") == "in a folder", "so is the folder, with what is in it");
    if (!g_writes.empty())
    {
        const std::wstring drag_folder = parent(parent(g_writes[0].path));
        co_await wait_until([&] { return !exists(drag_folder); }, 5000);
        check(!exists(drag_folder), "the drag's folder is removed, the copies stay");
        check(exists(destination + L"\\Report.txt"), "the copy stays");
    }
    remove_tree(destination);

    wsu_element_remove_from_parent(g_source);
    wsu_release(g_source);
    g_source = nullptr;
    wsu_window_close(g_window);
    wsu_release(g_window);
    g_window = nullptr;
}

} // namespace bridge_tests
