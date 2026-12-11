// FilePromises.cpp: the files a drag promises other apps (WSUFilePromises).
//
// Windows has no file promises: a target takes dropped files as a list of
// paths (CF_HDROP), which it reads before the drop to choose its operation
// and again at the drop, and copies once dropped. So each drag with promises
// has a folder of its own in the user's temporary folder, named for the
// process and the drag, with a folder per promise in it; the list names the
// promised paths from the start, and the files are written there when the
// drag is released over another app's target, before the drop is made
// (DragDrop.cpp). The app writes on any thread and says when it is done;
// the drag goes on meanwhile, so nothing waits on the UI thread.
//
// The folder is removed a minute after the drag is over and every write is
// done: a target may read the files after the drop returns (a window that
// takes WM_DROPFILES reads them from a posted message). Whatever is left
// goes when the application terminates.
#include "pch.h"
#include "Internal.h"

namespace wsu {

struct FilePromises
{
    WSUFilePromises callbacks{};
    /// The drag's own folder, and where each promise is written in it.
    std::wstring folder;
    std::vector<std::wstring> paths;
    DWORD linger = 60000;

    std::mutex mutex;
    /// Per promise: -1 until it is done, then whether it was written.
    std::vector<int8_t> results;
    int32_t pending = 0;

    // On the UI thread.
    bool started = false;
    bool drag_over = false;
    bool removal_scheduled = false;
    std::function<void()> on_written;
};

namespace {

std::mutex g_folders_mutex;
/// Every drag's folder not yet removed.
std::vector<std::wstring> &g_folders = *new std::vector<std::wstring>();
std::atomic<uint32_t> g_serial{0};

/// A path the file functions take whatever its length.
std::wstring long_path(std::wstring const &path)
{
    if (path.size() > 2 && path[1] == L':' && path[2] == L'\\') return L"\\\\?\\" + path;
    return path;
}

/// Removes what is in a folder: links are removed, not followed, and
/// read-only files and folders are removed too.
void remove_contents(std::wstring const &folder) noexcept
{
    WIN32_FIND_DATAW found;
    HANDLE find = FindFirstFileExW((folder + L"\\*").c_str(), FindExInfoBasic, &found, FindExSearchNameMatch, nullptr, 0);
    if (find == INVALID_HANDLE_VALUE) return;
    do
    {
        const std::wstring name = found.cFileName;
        if (name == L"." || name == L"..") continue;
        const std::wstring child = folder + L"\\" + name;
        const DWORD attributes = found.dwFileAttributes;
        const bool link = (attributes & FILE_ATTRIBUTE_REPARSE_POINT) != 0;
        if (!link && (attributes & FILE_ATTRIBUTE_READONLY))
            SetFileAttributesW(child.c_str(), attributes & ~FILE_ATTRIBUTE_READONLY);
        if (attributes & FILE_ATTRIBUTE_DIRECTORY)
        {
            if (!link) remove_contents(child);
            RemoveDirectoryW(child.c_str());
        }
        else
        {
            DeleteFileW(child.c_str());
        }
    } while (FindNextFileW(find, &found));
    FindClose(find);
}

void remove_folder(std::wstring const &folder) noexcept
{
    const std::wstring path = long_path(folder);
    remove_contents(path);
    RemoveDirectoryW(path.c_str());
    std::lock_guard lock(g_folders_mutex);
    g_folders.erase(std::remove(g_folders.begin(), g_folders.end(), folder), g_folders.end());
}

void CALLBACK folder_expired(PTP_CALLBACK_INSTANCE, PVOID context, PTP_TIMER timer)
{
    std::unique_ptr<std::wstring> folder(static_cast<std::wstring *>(context));
    remove_folder(*folder);
    // Freed once this callback returns.
    CloseThreadpoolTimer(timer);
}

/// Removes the folder after `milliseconds`, on a pool thread.
void remove_folder_later(std::wstring const &folder, DWORD milliseconds)
{
    if (milliseconds == 0) return remove_folder(folder);
    auto context = new std::wstring(folder);
    PTP_TIMER timer = CreateThreadpoolTimer(folder_expired, context, nullptr);
    if (!timer)
    {
        delete context;
        return remove_folder(folder);
    }
    ULARGE_INTEGER due;
    due.QuadPart = static_cast<ULONGLONG>(-static_cast<LONGLONG>(milliseconds) * 10000);
    FILETIME time{due.LowPart, due.HighPart};
    SetThreadpoolTimer(timer, &time, 0, 0);
}

/// Removes the folder once the drag is over and every write asked for is
/// done. On the UI thread.
void settle(std::shared_ptr<FilePromises> const &promises)
{
    if (!promises->drag_over || promises->removal_scheduled) return;
    {
        std::lock_guard lock(promises->mutex);
        if (promises->pending > 0) return;
    }
    promises->removal_scheduled = true;
    remove_folder_later(promises->folder, promises->started ? promises->linger : 0);
}

struct WriteTicket
{
    std::shared_ptr<FilePromises> promises;
    int32_t index;
};

/// A promise is done: `done` of WSUFilePromises. Any thread, once.
void promise_done(void *context, bool written)
{
    std::unique_ptr<WriteTicket> ticket(static_cast<WriteTicket *>(context));
    if (!ticket) return;
    auto promises = std::move(ticket->promises);
    bool last = false;
    {
        std::lock_guard lock(promises->mutex);
        const size_t index = static_cast<size_t>(ticket->index);
        if (index >= promises->results.size() || promises->results[index] >= 0) return;
        promises->results[index] = written ? 1 : 0;
        last = --promises->pending == 0;
    }
    if (!last) return;
    // Also wakes the system's drag loop, which then finds the drop ready.
    guarded_void("a file promise's done", [&] {
        post_to_ui([promises] {
            if (promises->on_written)
            {
                auto function = std::move(promises->on_written);
                promises->on_written = nullptr;
                function();
            }
            settle(promises);
        });
    });
}

} // namespace

std::wstring safe_file_name(std::wstring name)
{
    for (auto &c : name)
        if (c < 32 || wcschr(L"<>:\"/\\|?*", c)) c = L'_';
    while (!name.empty() && (name.back() == L' ' || name.back() == L'.')) name.pop_back();
    if (name.empty()) return L"_";
    // Device names, alone or before an extension.
    std::wstring stem = name.substr(0, name.find(L'.'));
    while (!stem.empty() && stem.back() == L' ') stem.pop_back();
    static const wchar_t *const reserved[] = {L"CON",  L"PRN",  L"AUX",  L"NUL",  L"COM1", L"COM2", L"COM3", L"COM4",
                                              L"COM5", L"COM6", L"COM7", L"COM8", L"COM9", L"LPT1", L"LPT2", L"LPT3",
                                              L"LPT4", L"LPT5", L"LPT6", L"LPT7", L"LPT8", L"LPT9"};
    for (auto device : reserved)
        if (_wcsicmp(stem.c_str(), device) == 0) return L"_" + name;
    return name;
}

std::shared_ptr<FilePromises> promises_make(WSUFilePromises const &callbacks)
{
    auto promises = std::make_shared<FilePromises>();
    promises->callbacks = callbacks;
    promises->callbacks.names = nullptr;
    wchar_t temporary[MAX_PATH + 1];
    const DWORD length = GetTempPathW(static_cast<DWORD>(std::size(temporary)), temporary);
    if (length == 0 || length > MAX_PATH) throw winrt::hresult_error(HRESULT_FROM_WIN32(GetLastError()), L"no temporary folder");
    std::wstring base = temporary;
    while (!base.empty() && base.back() == L'\\') base.pop_back();
    promises->folder = base + L"\\WSUPromisedFiles-" + std::to_wstring(GetCurrentProcessId()) + L"-" +
                       std::to_wstring(++g_serial);
    if (!CreateDirectoryW(long_path(promises->folder).c_str(), nullptr))
        throw winrt::hresult_error(HRESULT_FROM_WIN32(GetLastError()), L"cannot make the drag's folder");
    {
        std::lock_guard lock(g_folders_mutex);
        g_folders.push_back(promises->folder);
    }
    for (int32_t i = 0; i < callbacks.count; ++i)
    {
        const std::wstring own = promises->folder + L"\\" + std::to_wstring(i);
        if (!CreateDirectoryW(long_path(own).c_str(), nullptr))
        {
            const HRESULT error = HRESULT_FROM_WIN32(GetLastError());
            remove_folder(promises->folder);
            throw winrt::hresult_error(error, L"cannot make a promise's folder");
        }
        promises->paths.push_back(own + L"\\" + safe_file_name(widen(callbacks.names[i])));
    }
    promises->results.assign(promises->paths.size(), -1);
    return promises;
}

std::vector<std::wstring> const &promises_paths(FilePromises const &promises)
{
    return promises.paths;
}

bool promises_started(FilePromises const &promises)
{
    return promises.started;
}

PromisesState promises_release(std::shared_ptr<FilePromises> const &promises, std::vector<std::wstring> &written)
{
    if (!promises->started)
    {
        promises->started = true;
        const int32_t count = static_cast<int32_t>(promises->paths.size());
        {
            std::lock_guard lock(promises->mutex);
            promises->pending = count;
        }
        for (int32_t i = 0; i < count; ++i)
        {
            auto ticket = new WriteTicket{promises, i};
            promises->callbacks.write(promises->callbacks.context, i, narrow(promises->paths[static_cast<size_t>(i)]).c_str(),
                                      promise_done, ticket);
        }
    }
    std::lock_guard lock(promises->mutex);
    if (promises->pending > 0) return PromisesState::Waiting;
    written.clear();
    for (size_t i = 0; i < promises->paths.size(); ++i)
        if (promises->results[i] == 1) written.push_back(promises->paths[i]);
    return written.empty() ? PromisesState::NothingWritten : PromisesState::Written;
}

void promises_on_written(FilePromises &promises, std::function<void()> function)
{
    promises.on_written = std::move(function);
}

void promises_drag_ended(std::shared_ptr<FilePromises> const &promises)
{
    promises->drag_over = true;
    settle(promises);
}

void promises_set_linger(FilePromises &promises, DWORD milliseconds)
{
    promises.linger = milliseconds;
}

void promise_folders_remove_all() noexcept
{
    std::vector<std::wstring> folders;
    {
        std::lock_guard lock(g_folders_mutex);
        folders = g_folders;
    }
    for (auto const &folder : folders) remove_folder(folder);
}

} // namespace wsu
