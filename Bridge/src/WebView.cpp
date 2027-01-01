// WebView.cpp: web views (WSUBridge.h, "Web views"), on Microsoft Edge
// WebView2.
//
// A view is a WebView2 environment of its own (its own browser processes
// and data folder) with one InPrivate WebView in it, whose parent is a
// message-only window: such a window is never on screen and cannot be
// activated, and WebView2 draws a view in one all the same. Everything of a
// view happens on a thread of the view's own, which runs a message loop for
// WebView2's callbacks; no other part of the bridge is involved, so a view
// works where WinUI was never started.
#include "pch.h"
#include "Internal.h"

#include <deque>
#include <unordered_set>

#include <tlhelp32.h>
#include <wrl.h>

#include <WebView2.h>
#include <WebView2EnvironmentOptions.h>

using Microsoft::WRL::Callback;
using Microsoft::WRL::ComPtr;
using Microsoft::WRL::Make;

namespace wsu {

namespace {

constexpr UINT run_message = WM_APP + 1;
const wchar_t *const window_class_name = L"WSUBridgeWebView";
/// What every view's data folder is called, in the temporary folder:
/// WSUWebView-<process>-<when the process began>-<number>.
const wchar_t *const folder_prefix = L"WSUWebView-";

// MARK: Data folders

std::wstring temporary_folder()
{
    wchar_t buffer[MAX_PATH + 2];
    const DWORD length = GetTempPathW(MAX_PATH + 2, buffer);
    return std::wstring(buffer, length);
}

uint64_t creation_time(HANDLE process)
{
    FILETIME created{}, exited{}, kernel{}, user{};
    if (!GetProcessTimes(process, &created, &exited, &kernel, &user)) return 0;
    return (static_cast<uint64_t>(created.dwHighDateTime) << 32) | created.dwLowDateTime;
}

/// Removes a folder and what is in it, following no link. False when
/// something is left, as while a process still has a file open.
bool remove_tree(std::wstring const &folder)
{
    WIN32_FIND_DATAW entry{};
    const HANDLE search = FindFirstFileW((L"\\\\?\\" + folder + L"\\*").c_str(), &entry);
    if (search != INVALID_HANDLE_VALUE)
    {
        do
        {
            const std::wstring name = entry.cFileName;
            if (name == L"." || name == L"..") continue;
            const std::wstring path = folder + L"\\" + name;
            const std::wstring long_path = L"\\\\?\\" + path;
            if (entry.dwFileAttributes & FILE_ATTRIBUTE_READONLY)
                SetFileAttributesW(long_path.c_str(), entry.dwFileAttributes & ~FILE_ATTRIBUTE_READONLY);
            if (entry.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT)
            {
                if (entry.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) RemoveDirectoryW(long_path.c_str());
                else DeleteFileW(long_path.c_str());
            }
            else if (entry.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) remove_tree(path);
            else DeleteFileW(long_path.c_str());
        } while (FindNextFileW(search, &entry));
        FindClose(search);
    }
    if (RemoveDirectoryW((L"\\\\?\\" + folder).c_str())) return true;
    const DWORD error = GetLastError();
    return error == ERROR_FILE_NOT_FOUND || error == ERROR_PATH_NOT_FOUND;
}

/// Removes the data folders that programs which have ended left in the
/// temporary folder: one that crashed, or ended with a view still open.
void remove_stale_folders()
{
    const std::wstring temporary = temporary_folder();
    WIN32_FIND_DATAW entry{};
    const HANDLE search = FindFirstFileW((temporary + folder_prefix + L"*").c_str(), &entry);
    if (search == INVALID_HANDLE_VALUE) return;
    do
    {
        if (!(entry.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY)) continue;
        unsigned long process_id = 0;
        unsigned long long created = 0;
        if (swscanf_s(entry.cFileName + wcslen(folder_prefix), L"%lx-%llx-", &process_id, &created) != 2) continue;
        bool running = false;
        if (const HANDLE process = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, process_id))
        {
            DWORD code = 0;
            running = creation_time(process) == created && GetExitCodeProcess(process, &code) && code == STILL_ACTIVE;
            CloseHandle(process);
        }
        else if (GetLastError() == ERROR_ACCESS_DENIED)
        {
            // A process of that number that cannot be looked at: the folder is in use if a browser holds its lock file.
            const HANDLE lock = CreateFileW((temporary + entry.cFileName + L"\\EBWebView\\lockfile").c_str(), GENERIC_READ, 0, nullptr,
                                            OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, nullptr);
            running = lock == INVALID_HANDLE_VALUE && GetLastError() == ERROR_SHARING_VIOLATION;
            if (lock != INVALID_HANDLE_VALUE) CloseHandle(lock);
        }
        if (!running) remove_tree(temporary + entry.cFileName);
    } while (FindNextFileW(search, &entry));
    FindClose(search);
}

std::wstring new_data_folder()
{
    static std::once_flag swept;
    std::call_once(swept, remove_stale_folders);
    static std::atomic<uint32_t> count{0};
    wchar_t name[96];
    swprintf_s(name, L"%s%lx-%llx-%u", folder_prefix, GetCurrentProcessId(),
               static_cast<unsigned long long>(creation_time(GetCurrentProcess())), count.fetch_add(1) + 1);
    return temporary_folder() + name;
}

/// Writes the preferences a view's browser starts with, in its new data
/// folder: no network prediction, which is Edge's "preload pages" setting
/// turned off. With it on the browser connects to a navigation's host
/// before anyone was asked whether the navigation may start.
void write_preferences(std::wstring const &data_folder)
{
    const std::wstring profile = data_folder + L"\\EBWebView\\Default";
    CreateDirectoryW(data_folder.c_str(), nullptr);
    CreateDirectoryW((data_folder + L"\\EBWebView").c_str(), nullptr);
    CreateDirectoryW(profile.c_str(), nullptr);
    const HANDLE file = CreateFileW((profile + L"\\Preferences").c_str(), GENERIC_WRITE, 0, nullptr, CREATE_NEW,
                                    FILE_ATTRIBUTE_NORMAL, nullptr);
    if (file == INVALID_HANDLE_VALUE) return;
    static const char preferences[] = "{\"net\":{\"network_prediction_options\":2}}";
    DWORD written = 0;
    WriteFile(file, preferences, sizeof preferences - 1, &written, nullptr);
    CloseHandle(file);
}

// MARK: Processes

/// Puts the browser process and the processes it has started so far in
/// `job`; those it starts later are in it from the start. A process the
/// browser already keeps in a job of its own (its sandboxed ones) refuses:
/// those are returned, open, to be ended one by one. They end with the
/// browser in any case, whose job they are in.
std::vector<HANDLE> assign_process_tree(HANDLE job, DWORD browser_id, uint64_t browser_created)
{
    std::vector<HANDLE> refused;
    const HANDLE snapshot = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
    if (snapshot == INVALID_HANDLE_VALUE) return refused;
    std::vector<PROCESSENTRY32W> processes;
    PROCESSENTRY32W entry{};
    entry.dwSize = sizeof entry;
    if (Process32FirstW(snapshot, &entry))
    {
        do processes.push_back(entry);
        while (Process32NextW(snapshot, &entry));
    }
    CloseHandle(snapshot);
    std::unordered_set<DWORD> family{browser_id};
    for (bool grew = true; grew;)
    {
        grew = false;
        for (auto const &process : processes)
        {
            if (!family.count(process.th32ParentProcessID) || family.count(process.th32ProcessID)) continue;
            HANDLE child = OpenProcess(PROCESS_SET_QUOTA | PROCESS_TERMINATE | PROCESS_QUERY_LIMITED_INFORMATION |
                                       PROCESS_SET_INFORMATION | SYNCHRONIZE, FALSE, process.th32ProcessID);
            // One that gives fewer rights can still be ended, once it is known to be the browser's.
            if (!child) child = OpenProcess(PROCESS_TERMINATE | PROCESS_QUERY_LIMITED_INFORMATION | SYNCHRONIZE, FALSE, process.th32ProcessID);
            if (!child) continue;
            // An identifier is used again once its process has ended: a child is younger than its parent.
            if (creation_time(child) >= browser_created)
            {
                family.insert(process.th32ProcessID);
                grew = true;
                if (!AssignProcessToJobObject(job, child))
                {
                    refused.push_back(child);
                    continue;
                }
            }
            CloseHandle(child);
        }
    }
    return refused;
}

/// Gives every thread of these processes, which the caller holds open and
/// is ending, `priority` for the processor and an ordinary priority for the
/// disk.
///
/// A process that was ended is gone once its last thread has closed its
/// handles and given back its memory, and that is whichever thread the
/// scheduler takes last: one of the lowest priority. The browser keeps
/// threads for background work, and its drawing process some dozens at the
/// idle priority, which no priority of the process raises; Windows gives a
/// background thread the lowest priority for the disk too, and on a disk
/// that is busy with other programs each of that thread's steps then waits
/// its turn. The browser process was measured to stay 37 and 75 seconds after
/// it was ended, its last thread waiting without using a processor, and a
/// fraction of a second with this (note 178).
///
/// Before the processes are ended the threads get an ordinary priority:
/// given only afterwards, the browser still took two to three seconds. Once
/// they are ended, those that are left get the highest, the ones the browser
/// started in between among them: none of their code runs again, a process
/// that was ended starts no more of them, and they do nothing with it but go.
///
/// Windows has no documented call for another thread's disk priority; the
/// native one is looked up in `ntdll.dll`, which every process has loaded.
void hasten_threads(const std::unordered_set<DWORD> &processes, int priority)
{
    using SetInformationThread = LONG(NTAPI *)(HANDLE, int, void *, ULONG);
    static const auto set_information = reinterpret_cast<SetInformationThread>(
        reinterpret_cast<void *>(GetProcAddress(GetModuleHandleW(L"ntdll.dll"), "NtSetInformationThread")));
    // THREADINFOCLASS's ThreadIoPriority, and IO_PRIORITY_HINT's IoPriorityNormal.
    constexpr int thread_io_priority = 22;
    ULONG normal = 2;
    const HANDLE snapshot = CreateToolhelp32Snapshot(TH32CS_SNAPTHREAD, 0);
    if (snapshot == INVALID_HANDLE_VALUE) return;
    THREADENTRY32 entry{};
    entry.dwSize = sizeof entry;
    if (Thread32First(snapshot, &entry))
    {
        do
        {
            if (!processes.count(entry.th32OwnerProcessID)) continue;
            const HANDLE thread = OpenThread(THREAD_SET_INFORMATION | THREAD_QUERY_LIMITED_INFORMATION, FALSE, entry.th32ThreadID);
            if (!thread) continue;
            // A thread's identifier is used again once the thread has ended: this one is asked whose it is.
            // The processes' identifiers are not, while the caller holds the processes open.
            if (processes.count(GetProcessIdOfThread(thread)))
            {
                SetThreadPriority(thread, priority);
                if (set_information) set_information(thread, thread_io_priority, &normal, sizeof normal);
            }
            CloseHandle(thread);
        } while (Thread32Next(snapshot, &entry));
    }
    CloseHandle(snapshot);
}

WSUWebError web_error(COREWEBVIEW2_WEB_ERROR_STATUS status)
{
    switch (status)
    {
    case COREWEBVIEW2_WEB_ERROR_STATUS_CERTIFICATE_COMMON_NAME_IS_INCORRECT:
    case COREWEBVIEW2_WEB_ERROR_STATUS_CERTIFICATE_EXPIRED:
    case COREWEBVIEW2_WEB_ERROR_STATUS_CLIENT_CERTIFICATE_CONTAINS_ERRORS:
    case COREWEBVIEW2_WEB_ERROR_STATUS_CERTIFICATE_REVOKED:
    case COREWEBVIEW2_WEB_ERROR_STATUS_CERTIFICATE_IS_INVALID: return WSUWebErrorCertificate;
    case COREWEBVIEW2_WEB_ERROR_STATUS_SERVER_UNREACHABLE: return WSUWebErrorUnreachable;
    case COREWEBVIEW2_WEB_ERROR_STATUS_TIMEOUT: return WSUWebErrorTimeout;
    case COREWEBVIEW2_WEB_ERROR_STATUS_ERROR_HTTP_INVALID_SERVER_RESPONSE: return WSUWebErrorInvalidResponse;
    case COREWEBVIEW2_WEB_ERROR_STATUS_CONNECTION_ABORTED:
    case COREWEBVIEW2_WEB_ERROR_STATUS_CONNECTION_RESET:
    case COREWEBVIEW2_WEB_ERROR_STATUS_DISCONNECTED: return WSUWebErrorConnectionLost;
    case COREWEBVIEW2_WEB_ERROR_STATUS_CANNOT_CONNECT: return WSUWebErrorCannotConnect;
    case COREWEBVIEW2_WEB_ERROR_STATUS_HOST_NAME_NOT_RESOLVED: return WSUWebErrorHostNotFound;
    case COREWEBVIEW2_WEB_ERROR_STATUS_OPERATION_CANCELED: return WSUWebErrorCanceled;
    case COREWEBVIEW2_WEB_ERROR_STATUS_REDIRECT_FAILED: return WSUWebErrorRedirectFailed;
    case COREWEBVIEW2_WEB_ERROR_STATUS_VALID_AUTHENTICATION_CREDENTIALS_REQUIRED:
    case COREWEBVIEW2_WEB_ERROR_STATUS_VALID_PROXY_AUTHENTICATION_REQUIRED: return WSUWebErrorAuthenticationRequired;
    default: return WSUWebErrorUnknown;
    }
}

/// A string WebView2 allocated, taken over and freed.
std::string taken(LPWSTR text)
{
    if (!text) return {};
    std::string result = narrow(text);
    CoTaskMemFree(text);
    return result;
}

// MARK: A view

/// A view: what its thread owns, and under `mutex` what any thread reaches.
struct WebCore : std::enable_shared_from_this<WebCore>
{
    ~WebCore()
    {
        if (decided) CloseHandle(decided);
        if (job) CloseHandle(job);
        if (browser) CloseHandle(browser);
        for (const HANDLE process : others) CloseHandle(process);
        for (const HANDLE process : ending) CloseHandle(process);
    }

    // Set before the thread starts.
    WSUWebViewCallbacks callbacks{};
    std::vector<std::wstring> schemes;
    bool page_scripts_enabled = true;
    /// Signalled when a decision is answered or the view is released.
    HANDLE decided = nullptr;

    // Any thread, under `mutex`.
    std::mutex mutex;
    std::vector<std::function<void()>> posted;
    HWND hwnd = nullptr;
    bool released = false;
    /// The decision the view's thread waits for; 0 for none. `answered` once
    /// it has its answer, `allowed`.
    uint64_t awaited = 0;
    bool answered = false;
    bool allowed = false;
    /// The job the browser's processes are in, and the browser process.
    HANDLE job = nullptr;
    HANDLE browser = nullptr;
    /// The browser's processes that are not in the job.
    std::vector<HANDLE> others;
    /// Once the processes are about to be ended: those of the job that were
    /// open to the bridge then, to be waited for.
    std::vector<HANDLE> ending;
    bool processes_hastened = false;
    bool processes_ended = false;
    std::wstring data_folder;

    std::atomic<uint32_t> browser_process_id{0};

    // The view's thread only.
    int32_t width = 1;
    int32_t height = 1;
    double scale = 1;
    enum class State { Starting, Ready, Failed };
    State state = State::Starting;
    bool finished = false;
    ComPtr<ICoreWebView2Environment> environment;
    ComPtr<ICoreWebView2Controller> controller;
    ComPtr<ICoreWebView2> view;
    /// Calls made before the engine had started.
    std::vector<std::function<void()>> waiting;
    uint64_t next_identifier = 1;
    /// The tokens of `wsu_web_view_navigate` calls whose navigation has not started.
    std::deque<uint64_t> tokens;
    std::unordered_map<uint64_t, uint64_t> navigation_tokens;
    std::unordered_set<uint64_t> refused;
    std::unordered_set<uint64_t> committed;
    /// The navigations of the page under way, and those of them that the
    /// shim stopped or that a newer one took the place of.
    std::unordered_set<uint64_t> active;
    std::unordered_set<uint64_t> stopped;
    struct Request
    {
        ComPtr<ICoreWebView2WebResourceRequestedEventArgs> arguments;
        ComPtr<ICoreWebView2Deferral> deferral;
        /// The request is for a document: a page's, or a frame's.
        bool document = false;
    };
    std::unordered_map<uint64_t, Request> requests;
    /// Navigations of the page that were not started because the document's
    /// scripts could not be stopped (see "Page scripts").
    std::unordered_set<uint64_t> unstoppable;
    /// What was decided for a navigation whose document has not been
    /// requested yet, by the URL without its fragment.
    struct Decision
    {
        uint64_t navigation;
        bool main_frame;
        bool allowed;
    };
    std::unordered_map<std::wstring, std::vector<Decision>> decisions;
    /// Requests for a document whose navigation has not been decided yet.
    std::unordered_map<std::wstring, std::vector<Request>> undecided;

    // MARK: Any thread

    /// Runs `function` on the view's thread, after those posted before it.
    void post(std::function<void()> function)
    {
        std::lock_guard lock(mutex);
        posted.push_back(std::move(function));
        if (hwnd) PostMessageW(hwnd, run_message, 0, 0);
    }

    /// The last reference is gone: the thread ends the view.
    void release_view()
    {
        std::lock_guard lock(mutex);
        released = true;
        SetEvent(decided);
        if (hwnd) PostMessageW(hwnd, run_message, 0, 0);
    }

    void decide(uint64_t decision, bool allow)
    {
        std::lock_guard lock(mutex);
        if (decision != awaited || answered) return;
        answered = true;
        allowed = allow;
        SetEvent(decided);
    }

    /// Opens the processes of the job that are not open yet, into `ending`.
    /// Under `mutex`.
    ///
    /// The job lists its processes by their identifiers, and an identifier
    /// is used again once its process has ended: each process that was
    /// opened is asked whether it is in the job, and one that is not is
    /// another program's, which is let be.
    void open_members()
    {
        if (!job) return;
        std::vector<BYTE> buffer(sizeof(JOBOBJECT_BASIC_PROCESS_ID_LIST) + 255 * sizeof(ULONG_PTR));
        auto list = reinterpret_cast<JOBOBJECT_BASIC_PROCESS_ID_LIST *>(buffer.data());
        if (!QueryInformationJobObject(job, JobObjectBasicProcessIdList, list, static_cast<DWORD>(buffer.size()), nullptr) &&
            GetLastError() != ERROR_MORE_DATA)
            return;
        // A process that is open keeps its identifier.
        std::unordered_set<DWORD> open;
        for (const HANDLE process : ending) open.insert(GetProcessId(process));
        for (DWORD index = 0; index < list->NumberOfProcessIdsInList; index++)
        {
            const auto identifier = static_cast<DWORD>(list->ProcessIdList[index]);
            if (open.count(identifier)) continue;
            HANDLE member = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION | PROCESS_SET_INFORMATION | PROCESS_TERMINATE | SYNCHRONIZE,
                                        FALSE, identifier);
            // One that gives fewer rights can still be ended and waited for.
            if (!member) member = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION | PROCESS_TERMINATE | SYNCHRONIZE, FALSE, identifier);
            if (!member) continue;
            BOOL inside = FALSE;
            if (IsProcessInJob(member, job, &inside) && inside) ending.push_back(member);
            else CloseHandle(member);
        }
    }

    /// Every process of the browser that the bridge holds open: those of
    /// the job, each known to be in it, and the browser and its processes
    /// outside the job, open since the view began. Under `mutex`.
    std::vector<HANDLE> held_processes() const
    {
        std::vector<HANDLE> all = ending;
        all.insert(all.end(), others.begin(), others.end());
        if (browser) all.push_back(browser);
        return all;
    }

    /// The identifiers of `held_processes`. Under `mutex`.
    std::unordered_set<DWORD> held_identifiers() const
    {
        std::unordered_set<DWORD> identifiers;
        for (const HANDLE process : held_processes())
            if (const DWORD identifier = GetProcessId(process)) identifiers.insert(identifier);
        return identifiers;
    }

    /// Readies the browser's processes to go or to be ended. Any thread;
    /// once.
    ///
    /// Windows ends a process at once in that none of its code runs again,
    /// but the process is there, and holds its files, until a last thread of
    /// its own has closed its handles and given back its memory. The
    /// browser runs its processes at a low priority when nothing of theirs
    /// is on screen, and some of its threads at the lowest there is, for the
    /// processor and for the disk: on a busy machine that last thread then
    /// waits, a minute and more was measured (note 178). So each process is
    /// given a high priority and each of its threads an ordinary one.
    ///
    /// `locking` is false only as the program ends, when no other thread is
    /// left to lock against and one that is gone may have held the lock.
    void hasten_processes(bool locking = true)
    {
        std::unique_lock lock(mutex, std::defer_lock);
        if (locking) lock.lock();
        if (processes_hastened) return;
        open_members();
        for (const HANDLE process : held_processes())
        {
            SetPriorityClass(process, HIGH_PRIORITY_CLASS);
            PROCESS_POWER_THROTTLING_STATE throttling{};
            throttling.Version = PROCESS_POWER_THROTTLING_CURRENT_VERSION;
            throttling.ControlMask = PROCESS_POWER_THROTTLING_EXECUTION_SPEED;
            SetProcessInformation(process, ProcessPowerThrottling, &throttling, sizeof throttling);
        }
        hasten_threads(held_identifiers(), THREAD_PRIORITY_NORMAL);
        // Only now: a program that ends while this runs does it again as it ends.
        processes_hastened = true;
    }

    /// Ends the browser's processes now. Any thread; once.
    void end_processes(bool locking = true)
    {
        hasten_processes(locking);
        std::unique_lock lock(mutex, std::defer_lock);
        if (locking) lock.lock();
        if (processes_ended) return;
        // Those the browser started since are waited for as well.
        open_members();
        if (job) TerminateJobObject(job, 0);
        for (const HANDLE process : held_processes()) TerminateProcess(process, 0);
        hasten_threads(held_identifiers(), THREAD_PRIORITY_TIME_CRITICAL);
        browser_process_id = 0;
        processes_ended = true;
    }

    /// Waits until the processes that were ended are gone, at most
    /// `milliseconds`: their files can be removed then. Any thread.
    bool wait_for_end(DWORD milliseconds, bool locking = true)
    {
        std::vector<HANDLE> all;
        {
            std::unique_lock lock(mutex, std::defer_lock);
            if (locking) lock.lock();
            all = ending;
            all.insert(all.end(), others.begin(), others.end());
            if (browser) all.push_back(browser);
        }
        // One after another: the same process may be open twice, which a wait for all of them at once refuses.
        const ULONGLONG deadline = GetTickCount64() + milliseconds;
        for (const HANDLE process : all)
        {
            const ULONGLONG now = GetTickCount64();
            if (WaitForSingleObject(process, now < deadline ? static_cast<DWORD>(deadline - now) : 0) != WAIT_OBJECT_0) return false;
        }
        return true;
    }

    /// Removes the view's data folder, trying for up to `seconds`: a
    /// process that has just ended may keep a file a moment longer.
    bool remove_data(int seconds, bool locking = true)
    {
        std::wstring folder;
        {
            std::unique_lock lock(mutex, std::defer_lock);
            if (locking) lock.lock();
            folder = data_folder;
        }
        if (folder.empty()) return true;
        for (int attempt = 0; attempt < seconds * 10; attempt++)
        {
            if (remove_tree(folder)) return true;
            Sleep(100);
        }
        return remove_tree(folder);
    }

    // MARK: The thread

    template <typename Function> void when_ready(Function &&function)
    {
        if (state == State::Ready) function();
        else if (state == State::Starting) waiting.emplace_back(std::forward<Function>(function));
    }

    void run_posted()
    {
        for (;;)
        {
            std::vector<std::function<void()>> functions;
            {
                std::lock_guard lock(mutex);
                if (released)
                {
                    posted.clear();
                    finished = true;
                    return;
                }
                functions.swap(posted);
            }
            if (functions.empty()) return;
            for (auto &function : functions) function();
        }
    }

    void fail(HRESULT status, const char *message)
    {
        if (state != State::Starting) return;
        state = State::Failed;
        waiting.clear();
        char text[512];
        std::snprintf(text, sizeof text, "%s (0x%08X)", message, static_cast<unsigned>(status));
        if (callbacks.ready) callbacks.ready(callbacks.context, FAILED(status) ? status : E_FAIL, text);
    }

    void start()
    {
        {
            std::lock_guard lock(mutex);
            data_folder = new_data_folder();
        }
        write_preferences(data_folder);
        auto options = Make<CoreWebView2EnvironmentOptions>();
        // Colours as the page gives them, whatever the screen's profile; and
        // no requests of the browser's own, for its configuration and its parts.
        options->put_AdditionalBrowserArguments(
            L"--force-color-profile=srgb --disable-background-networking --disable-component-update");
        std::vector<ComPtr<CoreWebView2CustomSchemeRegistration>> registrations;
        std::vector<ICoreWebView2CustomSchemeRegistration *> pointers;
        for (auto const &scheme : schemes)
        {
            auto registration = Make<CoreWebView2CustomSchemeRegistration>(scheme.c_str());
            registration->put_TreatAsSecure(TRUE);
            registration->put_HasAuthorityComponent(TRUE);
            // Any page may ask for the scheme's URLs; the engine's rules between origins still hold.
            const wchar_t *origins[] = {L"*"};
            registration->SetAllowedOrigins(1, origins);
            pointers.push_back(registration.Get());
            registrations.push_back(std::move(registration));
        }
        if (!pointers.empty())
        {
            ComPtr<ICoreWebView2EnvironmentOptions4> options4;
            if (SUCCEEDED(options.As(&options4)))
                options4->SetCustomSchemeRegistrations(static_cast<UINT32>(pointers.size()), pointers.data());
        }
        std::weak_ptr<WebCore> weak = weak_from_this();
        const HRESULT status = CreateCoreWebView2EnvironmentWithOptions(
            nullptr, data_folder.c_str(), options.Get(),
            Callback<ICoreWebView2CreateCoreWebView2EnvironmentCompletedHandler>(
                [weak](HRESULT status, ICoreWebView2Environment *created) -> HRESULT {
                    if (auto core = weak.lock()) core->environment_created(status, created);
                    return S_OK;
                }).Get());
        if (FAILED(status)) fail_to_start(status);
    }

    void fail_to_start(HRESULT status)
    {
        if (status == HRESULT_FROM_WIN32(ERROR_FILE_NOT_FOUND))
            fail(status, "the Microsoft Edge WebView2 Runtime is not installed; web pages cannot be shown without it");
        else fail(status, "Microsoft Edge WebView2 could not be started");
    }

    void environment_created(HRESULT status, ICoreWebView2Environment *created)
    {
        if (finished || state != State::Starting) return;
        if (FAILED(status) || !created) return fail_to_start(FAILED(status) ? status : E_FAIL);
        environment = created;
        ComPtr<ICoreWebView2Environment10> environment10;
        ComPtr<ICoreWebView2ControllerOptions> options;
        if (FAILED(environment.As(&environment10)) || FAILED(environment10->CreateCoreWebView2ControllerOptions(&options)))
            return fail(E_NOINTERFACE, "the installed Microsoft Edge WebView2 Runtime is too old to keep a view's data to itself");
        options->put_IsInPrivateModeEnabled(TRUE);
        std::weak_ptr<WebCore> weak = weak_from_this();
        status = environment10->CreateCoreWebView2ControllerWithOptions(
            hwnd, options.Get(),
            Callback<ICoreWebView2CreateCoreWebView2ControllerCompletedHandler>(
                [weak](HRESULT status, ICoreWebView2Controller *created) -> HRESULT {
                    if (auto core = weak.lock()) core->controller_created(status, created);
                    return S_OK;
                }).Get());
        if (FAILED(status)) fail_to_start(status);
    }

    void controller_created(HRESULT status, ICoreWebView2Controller *created)
    {
        if (finished || state != State::Starting)
        {
            if (created) created->Close();
            return;
        }
        if (FAILED(status) || !created) return fail_to_start(FAILED(status) ? status : E_FAIL);
        controller = created;
        if (FAILED(controller->get_CoreWebView2(&view)) || !view) return fail_to_start(E_FAIL);
        keep_processes();
        apply_size();
        controller->put_IsVisible(TRUE);
        apply_settings();
        observe();
        state = State::Ready;
        if (callbacks.ready) callbacks.ready(callbacks.context, 0, "");
        std::vector<std::function<void()>> functions;
        functions.swap(waiting);
        for (auto &function : functions)
        {
            if (finished) break;
            function();
        }
    }

    /// The browser's processes go into a job that ends them when it is
    /// closed, which Windows does when this program ends, however it ends.
    void keep_processes()
    {
        UINT32 identifier = 0;
        if (FAILED(view->get_BrowserProcessId(&identifier)) || !identifier) return;
        const HANDLE process = OpenProcess(PROCESS_SET_QUOTA | PROCESS_TERMINATE | PROCESS_QUERY_LIMITED_INFORMATION |
                                           PROCESS_SET_INFORMATION | SYNCHRONIZE, FALSE, identifier);
        if (!process) return;
        const HANDLE made = CreateJobObjectW(nullptr, nullptr);
        std::vector<HANDLE> outside;
        if (made)
        {
            JOBOBJECT_EXTENDED_LIMIT_INFORMATION limits{};
            limits.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE;
            SetInformationJobObject(made, JobObjectExtendedLimitInformation, &limits, sizeof limits);
            if (AssignProcessToJobObject(made, process)) outside = assign_process_tree(made, identifier, creation_time(process));
        }
        {
            std::lock_guard lock(mutex);
            browser = process;
            job = made;
            others = std::move(outside);
        }
        browser_process_id = identifier;
    }

    void apply_size()
    {
        if (!controller) return;
        ComPtr<ICoreWebView2Controller3> controller3;
        if (SUCCEEDED(controller.As(&controller3)))
        {
            controller3->put_ShouldDetectMonitorScaleChanges(FALSE);
            controller3->put_BoundsMode(COREWEBVIEW2_BOUNDS_MODE_USE_RAW_PIXELS);
            controller3->put_RasterizationScale(scale);
        }
        const RECT bounds{0, 0, width, height};
        controller->put_Bounds(bounds);
    }

    void apply_settings()
    {
        ComPtr<ICoreWebView2Settings> settings;
        if (FAILED(view->get_Settings(&settings)) || !settings) return;
        // What a user would reach with keys and the pointer, and the windows
        // the engine would put up by itself, have no place off screen.
        settings->put_AreDefaultScriptDialogsEnabled(FALSE);
        settings->put_AreDefaultContextMenusEnabled(FALSE);
        settings->put_AreDevToolsEnabled(FALSE);
        settings->put_IsStatusBarEnabled(FALSE);
        settings->put_IsZoomControlEnabled(FALSE);
        settings->put_IsBuiltInErrorPageEnabled(FALSE);
        ComPtr<ICoreWebView2Settings3> settings3;
        if (SUCCEEDED(settings.As(&settings3))) settings3->put_AreBrowserAcceleratorKeysEnabled(FALSE);
        ComPtr<ICoreWebView2Settings4> settings4;
        if (SUCCEEDED(settings.As(&settings4)))
        {
            settings4->put_IsPasswordAutosaveEnabled(FALSE);
            settings4->put_IsGeneralAutofillEnabled(FALSE);
        }
        // What the page loads is not told to a reputation service: off screen its warning could not be shown.
        ComPtr<ICoreWebView2Settings8> settings8;
        if (SUCCEEDED(settings.As(&settings8))) settings8->put_IsReputationCheckingRequired(FALSE);
    }

    void observe()
    {
        std::weak_ptr<WebCore> weak = weak_from_this();
        EventRegistrationToken token{};
        view->add_NavigationStarting(
            Callback<ICoreWebView2NavigationStartingEventHandler>(
                [weak](ICoreWebView2 *, ICoreWebView2NavigationStartingEventArgs *arguments) -> HRESULT {
                    if (auto core = weak.lock()) core->navigation_starting(arguments, true);
                    return S_OK;
                }).Get(), &token);
        view->add_FrameNavigationStarting(
            Callback<ICoreWebView2NavigationStartingEventHandler>(
                [weak](ICoreWebView2 *, ICoreWebView2NavigationStartingEventArgs *arguments) -> HRESULT {
                    if (auto core = weak.lock()) core->navigation_starting(arguments, false);
                    return S_OK;
                }).Get(), &token);
        view->add_ContentLoading(
            Callback<ICoreWebView2ContentLoadingEventHandler>(
                [weak](ICoreWebView2 *, ICoreWebView2ContentLoadingEventArgs *arguments) -> HRESULT {
                    auto core = weak.lock();
                    BOOL error_page = FALSE;
                    UINT64 identifier = 0;
                    if (core && SUCCEEDED(arguments->get_IsErrorPage(&error_page)) && !error_page &&
                        SUCCEEDED(arguments->get_NavigationId(&identifier)))
                        core->committed.insert(identifier);
                    return S_OK;
                }).Get(), &token);
        view->add_NavigationCompleted(
            Callback<ICoreWebView2NavigationCompletedEventHandler>(
                [weak](ICoreWebView2 *, ICoreWebView2NavigationCompletedEventArgs *arguments) -> HRESULT {
                    if (auto core = weak.lock()) core->navigation_completed(arguments);
                    return S_OK;
                }).Get(), &token);
        for (auto const &scheme : schemes)
            view->AddWebResourceRequestedFilter((scheme + L":*").c_str(), COREWEBVIEW2_WEB_RESOURCE_CONTEXT_ALL);
        // Every document's request, whatever its scheme (see "Documents").
        view->AddWebResourceRequestedFilter(L"*", COREWEBVIEW2_WEB_RESOURCE_CONTEXT_DOCUMENT);
        view->add_FrameNavigationCompleted(
            Callback<ICoreWebView2NavigationCompletedEventHandler>(
                [weak](ICoreWebView2 *, ICoreWebView2NavigationCompletedEventArgs *arguments) -> HRESULT {
                    auto core = weak.lock();
                    UINT64 identifier = 0;
                    if (core && SUCCEEDED(arguments->get_NavigationId(&identifier)))
                        core->forget_decisions([identifier](Decision const &decision) { return decision.navigation == identifier; });
                    return S_OK;
                }).Get(), &token);
        view->add_WebResourceRequested(
            Callback<ICoreWebView2WebResourceRequestedEventHandler>(
                [weak](ICoreWebView2 *, ICoreWebView2WebResourceRequestedEventArgs *arguments) -> HRESULT {
                    if (auto core = weak.lock()) core->resource_requested(arguments);
                    return S_OK;
                }).Get(), &token);
        view->add_ProcessFailed(
            Callback<ICoreWebView2ProcessFailedEventHandler>(
                [weak](ICoreWebView2 *, ICoreWebView2ProcessFailedEventArgs *arguments) -> HRESULT {
                    auto core = weak.lock();
                    COREWEBVIEW2_PROCESS_FAILED_KIND kind{};
                    if (!core || core->finished || FAILED(arguments->get_ProcessFailedKind(&kind)) || !core->callbacks.process_ended)
                        return S_OK;
                    if (kind == COREWEBVIEW2_PROCESS_FAILED_KIND_BROWSER_PROCESS_EXITED)
                        core->callbacks.process_ended(core->callbacks.context, WSUWebProcessBrowser);
                    else if (kind == COREWEBVIEW2_PROCESS_FAILED_KIND_RENDER_PROCESS_EXITED)
                        core->callbacks.process_ended(core->callbacks.context, WSUWebProcessContent);
                    return S_OK;
                }).Get(), &token);

        // What would put a window on the desktop is refused.
        view->add_NewWindowRequested(
            Callback<ICoreWebView2NewWindowRequestedEventHandler>(
                [](ICoreWebView2 *, ICoreWebView2NewWindowRequestedEventArgs *arguments) -> HRESULT {
                    arguments->put_Handled(TRUE);
                    return S_OK;
                }).Get(), &token);
        view->add_PermissionRequested(
            Callback<ICoreWebView2PermissionRequestedEventHandler>(
                [](ICoreWebView2 *, ICoreWebView2PermissionRequestedEventArgs *arguments) -> HRESULT {
                    arguments->put_State(COREWEBVIEW2_PERMISSION_STATE_DENY);
                    return S_OK;
                }).Get(), &token);
        ComPtr<ICoreWebView2_4> view4;
        if (SUCCEEDED(view.As(&view4)))
            view4->add_DownloadStarting(
                Callback<ICoreWebView2DownloadStartingEventHandler>(
                    [](ICoreWebView2 *, ICoreWebView2DownloadStartingEventArgs *arguments) -> HRESULT {
                        arguments->put_Cancel(TRUE);
                        arguments->put_Handled(TRUE);
                        return S_OK;
                    }).Get(), &token);
        ComPtr<ICoreWebView2_5> view5;
        if (SUCCEEDED(view.As(&view5)))
            view5->add_ClientCertificateRequested(
                Callback<ICoreWebView2ClientCertificateRequestedEventHandler>(
                    [](ICoreWebView2 *, ICoreWebView2ClientCertificateRequestedEventArgs *arguments) -> HRESULT {
                        arguments->put_Cancel(TRUE);
                        arguments->put_Handled(TRUE);
                        return S_OK;
                    }).Get(), &token);
        ComPtr<ICoreWebView2_10> view10;
        if (SUCCEEDED(view.As(&view10)))
            view10->add_BasicAuthenticationRequested(
                Callback<ICoreWebView2BasicAuthenticationRequestedEventHandler>(
                    [](ICoreWebView2 *, ICoreWebView2BasicAuthenticationRequestedEventArgs *arguments) -> HRESULT {
                        arguments->put_Cancel(TRUE);
                        return S_OK;
                    }).Get(), &token);
        ComPtr<ICoreWebView2_18> view18;
        if (SUCCEEDED(view.As(&view18)))
            view18->add_LaunchingExternalUriScheme(
                Callback<ICoreWebView2LaunchingExternalUriSchemeEventHandler>(
                    [](ICoreWebView2 *, ICoreWebView2LaunchingExternalUriSchemeEventArgs *arguments) -> HRESULT {
                        arguments->put_Cancel(TRUE);
                        return S_OK;
                    }).Get(), &token);
    }

    /// Asks whether the navigation may go on, and waits for the answer.
    void navigation_starting(ICoreWebView2NavigationStartingEventArgs *arguments, bool main_frame)
    {
        if (finished) return;
        LPWSTR address = nullptr;
        arguments->get_Uri(&address);
        const std::wstring document = document_of(address ? address : L"");
        const std::string url = taken(address);
        BOOL redirected = FALSE;
        arguments->get_IsRedirected(&redirected);
        UINT64 identifier = 0;
        arguments->get_NavigationId(&identifier);
        uint64_t token = 0;
        if (main_frame)
        {
            if (auto known = navigation_tokens.find(identifier); known != navigation_tokens.end()) token = known->second;
            else if (!redirected && !tokens.empty())
            {
                token = tokens.front();
                tokens.pop_front();
                navigation_tokens[identifier] = token;
            }
        }
        bool allow = true;
        if (callbacks.navigation_starting)
        {
            const uint64_t decision = next_identifier++;
            {
                std::lock_guard lock(mutex);
                awaited = decision;
                answered = false;
            }
            const WSUWebNavigation navigation{identifier, token, url.c_str(), main_frame, redirected != FALSE};
            callbacks.navigation_starting(callbacks.context, decision, &navigation);
            for (;;)
            {
                {
                    std::lock_guard lock(mutex);
                    if (released) { allow = false; break; }
                    if (answered) { allow = allowed; break; }
                }
                WaitForSingleObject(decided, INFINITE);
            }
            std::lock_guard lock(mutex);
            awaited = 0;
        }
        if (finished) return;
        if (allow && !page_scripts_enabled && !stops_scripts(document, main_frame))
        {
            allow = false;
            if (main_frame) unstoppable.insert(identifier);
        }
        if (!allow)
        {
            arguments->put_Cancel(TRUE);
            if (main_frame && !unstoppable.count(identifier)) refused.insert(identifier);
        }
        else if (main_frame && !active.count(identifier))
        {
            // The page has one navigation: this one ends those before it.
            stopped.insert(active.begin(), active.end());
            active.insert(identifier);
            forget_decisions([identifier](Decision const &decision) { return decision.main_frame && decision.navigation != identifier; });
        }
        decide_document(document, Decision{identifier, main_frame, allow});
    }

    // MARK: Page scripts
    //
    // The engine's own switch for scripts does more than stop a page's: with
    // it off no timer runs for the shim's functions either, and a canvas
    // shows its fallback content, as the standard has it where scripting is
    // disabled. So scripting stays on, and a page's scripts are stopped by a
    // content security policy of the view's, which the engine enforces on
    // script elements, event handler attributes and javascript: URLs, and
    // not on functions called through the DevTools protocol. The view can
    // add the policy only to the documents it answers for itself, those of
    // its own schemes; a document made by one of those (about:blank, and in
    // a frame data: and blob:) has its maker's policy. Any other document
    // is not loaded while page scripts are off.

    /// Whether a document at `url` gets the view's policy against scripts.
    bool stops_scripts(std::wstring const &url, bool main_frame) const
    {
        auto begins = [&url](const wchar_t *prefix) { return _wcsnicmp(url.c_str(), prefix, wcslen(prefix)) == 0; };
        if (is_own(url) || begins(L"about:")) return true;
        return !main_frame && (begins(L"data:") || begins(L"blob:"));
    }

    // MARK: Documents
    //
    // The engine asks about a navigation and requests its document at the
    // same time: cancelling the navigation alone stops the page from
    // changing, not the request from being sent. So every request for a
    // document passes through here, and goes on only once its navigation
    // was allowed; one whose navigation was refused is answered here, with
    // nothing, and never sent.

    /// A navigation's URL as its document is requested: without the fragment.
    static std::wstring document_of(std::wstring_view url)
    {
        return std::wstring(url.substr(0, url.find(L'#')));
    }

    template <typename Predicate> void forget_decisions(Predicate &&gone)
    {
        for (auto entry = decisions.begin(); entry != decisions.end();)
        {
            auto &list = entry->second;
            list.erase(std::remove_if(list.begin(), list.end(), gone), list.end());
            entry = list.empty() ? decisions.erase(entry) : std::next(entry);
        }
    }

    /// A navigation to `document` was decided: a request that waited for it
    /// goes on or is refused, or else the next one will.
    void decide_document(std::wstring const &document, Decision decision)
    {
        if (auto waiting = undecided.find(document); waiting != undecided.end())
        {
            Request request = std::move(waiting->second.front());
            waiting->second.erase(waiting->second.begin());
            if (waiting->second.empty()) undecided.erase(waiting);
            if (!decision.allowed) refuse(request.arguments.Get());
            else if (is_own(document)) answer_own(request.arguments.Get(), true);
            request.deferral->Complete();
            return;
        }
        decisions[document].push_back(decision);
    }

    /// Answers a request with no content, which leaves the page as it is.
    void refuse(ICoreWebView2WebResourceRequestedEventArgs *arguments)
    {
        ComPtr<ICoreWebView2WebResourceResponse> response;
        if (environment && SUCCEEDED(environment->CreateWebResourceResponse(nullptr, 204, L"No Content", L"", &response)))
            arguments->put_Response(response.Get());
    }

    /// Whether the URL is of one of the view's own schemes.
    bool is_own(std::wstring_view url) const
    {
        for (auto const &scheme : schemes)
            if (url.size() > scheme.size() && url[scheme.size()] == L':' &&
                _wcsnicmp(url.data(), scheme.c_str(), scheme.size()) == 0)
                return true;
        return false;
    }

    void resource_requested(ICoreWebView2WebResourceRequestedEventArgs *arguments)
    {
        if (finished) return;
        ComPtr<ICoreWebView2WebResourceRequest> request;
        if (FAILED(arguments->get_Request(&request)) || !request) return;
        LPWSTR address = nullptr;
        request->get_Uri(&address);
        const std::wstring url = address ? address : L"";
        CoTaskMemFree(address);
        COREWEBVIEW2_WEB_RESOURCE_CONTEXT context = COREWEBVIEW2_WEB_RESOURCE_CONTEXT_ALL;
        arguments->get_ResourceContext(&context);
        if (context == COREWEBVIEW2_WEB_RESOURCE_CONTEXT_DOCUMENT)
        {
            const std::wstring document = document_of(url);
            auto found = decisions.find(document);
            if (found == decisions.end())
            {
                // Its navigation has not been decided: the request waits for that.
                ComPtr<ICoreWebView2Deferral> deferral;
                if (SUCCEEDED(arguments->GetDeferral(&deferral)) && deferral) undecided[document].push_back(Request{arguments, deferral});
                else refuse(arguments);
                return;
            }
            // A refusal first: where two navigations to one URL were decided differently, no request is let through for the refused one.
            auto &list = found->second;
            auto decision = std::find_if(list.begin(), list.end(), [](Decision const &each) { return !each.allowed; });
            if (decision == list.end()) decision = list.begin();
            const bool allowed = decision->allowed;
            list.erase(decision);
            if (list.empty()) decisions.erase(found);
            if (!allowed) return refuse(arguments);
        }
        // A request for another scheme goes on to the network.
        if (is_own(url)) answer_own(arguments, context == COREWEBVIEW2_WEB_RESOURCE_CONTEXT_DOCUMENT);
    }

    void stop()
    {
        stopped.insert(active.begin(), active.end());
        view->Stop();
    }

    void navigation_completed(ICoreWebView2NavigationCompletedEventArgs *arguments)
    {
        if (finished) return;
        UINT64 identifier = 0;
        arguments->get_NavigationId(&identifier);
        WSUWebNavigationEnd end{};
        end.id = identifier;
        if (auto known = navigation_tokens.find(identifier); known != navigation_tokens.end())
        {
            end.token = known->second;
            navigation_tokens.erase(known);
        }
        end.committed = committed.erase(identifier) > 0;
        active.erase(identifier);
        forget_decisions([identifier](Decision const &decision) { return decision.navigation == identifier; });
        const bool was_stopped = stopped.erase(identifier) > 0;
        if (refused.erase(identifier) > 0) return;
        BOOL succeeded = FALSE;
        arguments->get_IsSuccess(&succeeded);
        COREWEBVIEW2_WEB_ERROR_STATUS status = COREWEBVIEW2_WEB_ERROR_STATUS_UNKNOWN;
        arguments->get_WebErrorStatus(&status);
        ComPtr<ICoreWebView2NavigationCompletedEventArgs2> arguments2;
        int http_status = 0;
        if (SUCCEEDED(ComPtr<ICoreWebView2NavigationCompletedEventArgs>(arguments).As(&arguments2)))
            arguments2->get_HttpStatusCode(&http_status);
        end.http_status = http_status;
        // The engine calls a page that came with an error status a failure,
        // for no reason it can name; the page is there all the same.
        end.succeeded = succeeded || (end.committed && status == COREWEBVIEW2_WEB_ERROR_STATUS_UNKNOWN);
        // The engine reports a navigation that was stopped as a connection that was aborted.
        end.error = end.succeeded ? WSUWebErrorNone : was_stopped ? WSUWebErrorCanceled : web_error(status);
        if (unstoppable.erase(identifier) > 0)
        {
            end.succeeded = false;
            end.error = WSUWebErrorScriptsNotStopped;
        }
        if (callbacks.navigation_finished) callbacks.navigation_finished(callbacks.context, &end);
    }

    /// Hands a request for a URL of the view's own schemes to the shim.
    void answer_own(ICoreWebView2WebResourceRequestedEventArgs *arguments, bool document)
    {
        if (!callbacks.resource_requested) return;
        ComPtr<ICoreWebView2WebResourceRequest> request;
        if (FAILED(arguments->get_Request(&request)) || !request) return;
        LPWSTR text = nullptr;
        request->get_Uri(&text);
        const std::string url = taken(text);
        text = nullptr;
        request->get_Method(&text);
        const std::string method = taken(text);
        std::vector<std::string> names, values;
        ComPtr<ICoreWebView2HttpRequestHeaders> headers;
        ComPtr<ICoreWebView2HttpHeadersCollectionIterator> iterator;
        if (SUCCEEDED(request->get_Headers(&headers)) && headers && SUCCEEDED(headers->GetIterator(&iterator)) && iterator)
        {
            BOOL has = FALSE;
            while (SUCCEEDED(iterator->get_HasCurrentHeader(&has)) && has)
            {
                LPWSTR name = nullptr, value = nullptr;
                if (FAILED(iterator->GetCurrentHeader(&name, &value))) break;
                names.push_back(taken(name));
                values.push_back(taken(value));
                BOOL more = FALSE;
                if (FAILED(iterator->MoveNext(&more)) || !more) break;
            }
        }
        std::vector<uint8_t> body;
        ComPtr<IStream> content;
        if (SUCCEEDED(request->get_Content(&content)) && content)
        {
            uint8_t buffer[16384];
            ULONG read = 0;
            while (SUCCEEDED(content->Read(buffer, sizeof buffer, &read)) && read > 0) body.insert(body.end(), buffer, buffer + read);
        }
        std::vector<const char *> name_pointers, value_pointers;
        for (size_t index = 0; index < names.size(); index++)
        {
            name_pointers.push_back(names[index].c_str());
            value_pointers.push_back(values[index].c_str());
        }
        ComPtr<ICoreWebView2Deferral> deferral;
        if (FAILED(arguments->GetDeferral(&deferral)) || !deferral) return;
        const uint64_t identifier = next_identifier++;
        requests[identifier] = Request{arguments, deferral, document};
        const WSUWebRequest details{url.c_str(), method.c_str(), name_pointers.data(), value_pointers.data(),
                                    static_cast<int32_t>(names.size()), body.data(), body.size()};
        callbacks.resource_requested(callbacks.context, identifier, &details);
    }

    void respond(uint64_t identifier, int32_t status, std::wstring const &reason, std::wstring const &headers,
                 std::vector<uint8_t> const &body)
    {
        auto found = requests.find(identifier);
        if (found == requests.end()) return;
        if (status != 0 && environment)
        {
            ComPtr<IStream> stream;
            stream.Attach(SHCreateMemStream(body.data(), static_cast<UINT>(body.size())));
            ComPtr<ICoreWebView2WebResourceResponse> response;
            std::wstring lines = headers;
            // The document's own scripts are stopped (see "Page scripts").
            if (found->second.document && !page_scripts_enabled)
                lines += (lines.empty() ? L"" : L"\n") + std::wstring(L"Content-Security-Policy: script-src 'none'");
            if (SUCCEEDED(environment->CreateWebResourceResponse(stream.Get(), status, reason.c_str(), lines.c_str(), &response)))
                found->second.arguments->put_Response(response.Get());
        }
        // Without a response the request goes on to a network that has no such scheme, and fails.
        found->second.deferral->Complete();
        requests.erase(found);
    }

    void navigate(std::wstring const &url, uint64_t token)
    {
        tokens.push_back(token);
        const HRESULT status = view->Navigate(url.c_str());
        if (SUCCEEDED(status)) return;
        tokens.pop_back();
        WSUWebNavigationEnd end{};
        end.token = token;
        end.error = WSUWebErrorUnknown;
        if (callbacks.navigation_finished) callbacks.navigation_finished(callbacks.context, &end);
    }

    void call_devtools(uint64_t call, std::wstring const &method, std::wstring const &parameters)
    {
        std::weak_ptr<WebCore> weak = weak_from_this();
        const HRESULT status = view->CallDevToolsProtocolMethod(
            method.c_str(), parameters.c_str(),
            Callback<ICoreWebView2CallDevToolsProtocolMethodCompletedHandler>(
                [weak, call](HRESULT status, LPCWSTR json) -> HRESULT {
                    auto core = weak.lock();
                    if (core && !core->finished && core->callbacks.devtools_finished)
                        core->callbacks.devtools_finished(core->callbacks.context, call, status, narrow(json ? json : L"").c_str());
                    return S_OK;
                }).Get());
        if (FAILED(status) && callbacks.devtools_finished) callbacks.devtools_finished(callbacks.context, call, status, "");
    }

    void capture(uint64_t identifier)
    {
        ComPtr<IStream> stream;
        std::weak_ptr<WebCore> weak = weak_from_this();
        HRESULT status = CreateStreamOnHGlobal(nullptr, TRUE, &stream);
        if (SUCCEEDED(status))
            status = view->CapturePreview(
                COREWEBVIEW2_CAPTURE_PREVIEW_IMAGE_FORMAT_PNG, stream.Get(),
                Callback<ICoreWebView2CapturePreviewCompletedHandler>(
                    [weak, identifier, stream](HRESULT status) -> HRESULT {
                        auto core = weak.lock();
                        if (!core || core->finished || !core->callbacks.captured) return S_OK;
                        HGLOBAL memory = nullptr;
                        STATSTG information{};
                        if (SUCCEEDED(status) && SUCCEEDED(GetHGlobalFromStream(stream.Get(), &memory)) &&
                            SUCCEEDED(stream->Stat(&information, STATFLAG_NONAME)))
                        {
                            if (auto bytes = static_cast<const uint8_t *>(GlobalLock(memory)))
                            {
                                core->callbacks.captured(core->callbacks.context, identifier, bytes,
                                                         static_cast<size_t>(information.cbSize.QuadPart));
                                GlobalUnlock(memory);
                                return S_OK;
                            }
                        }
                        core->callbacks.captured(core->callbacks.context, identifier, nullptr, 0);
                        return S_OK;
                    }).Get());
        if (FAILED(status) && callbacks.captured) callbacks.captured(callbacks.context, identifier, nullptr, 0);
    }

    /// The view was released: its processes end, its data goes, and
    /// `closed` is the last the shim hears.
    void end()
    {
        waiting.clear();
        requests.clear();
        undecided.clear();
        // Before the view is closed, which makes the browser begin to go by itself: the priorities are for that too.
        hasten_processes();
        if (controller) controller->Close();
        view.Reset();
        controller.Reset();
        environment.Reset();
        end_processes();
        HWND window = nullptr;
        {
            std::lock_guard lock(mutex);
            std::swap(window, hwnd);
        }
        if (window) DestroyWindow(window);
        // As long as the processes take, five minutes at most. Nothing waits for this thread, which is the view's
        // own: the shim has let the view go and hears only `closed`, on which it frees what the callbacks used, and
        // a program that ends meanwhile does not wait for it either (`ViewsAtExit`). What the wait holds is this
        // thread and the handles of processes that no longer run.
        wait_for_end(300000);
        remove_data(10);
        if (callbacks.closed) callbacks.closed(callbacks.context);
    }
};

std::mutex g_views_mutex;
std::vector<std::weak_ptr<WebCore>> g_views;

/// Ends every view that is left and removes its data, waiting five
/// seconds at most for the processes to be gone, which on a quiet machine
/// takes a fraction of one: a folder left after that goes with the next
/// program's first view.
void end_all_views(bool locking) noexcept
{
    std::vector<std::shared_ptr<WebCore>> views;
    {
        std::unique_lock lock(g_views_mutex, std::defer_lock);
        if (locking) lock.lock();
        for (auto const &weak : g_views)
            if (auto core = weak.lock()) views.push_back(std::move(core));
    }
    for (auto const &core : views) core->end_processes(locking);
    const ULONGLONG deadline = GetTickCount64() + 5000;
    for (auto const &core : views)
    {
        const ULONGLONG now = GetTickCount64();
        if (core->wait_for_end(now < deadline ? static_cast<DWORD>(deadline - now) : 0, locking)) core->remove_data(1, locking);
    }
}

/// A program that ends with a view open, or with one whose thread has not
/// finished ending it, leaves no data behind either: this is destroyed as
/// the bridge is unloaded with the program, when every other thread is
/// gone. A program that is ended from outside does not get here.
struct ViewsAtExit
{
    ~ViewsAtExit() { end_all_views(false); }
} g_views_at_exit;

LRESULT CALLBACK window_procedure(HWND hwnd, UINT message, WPARAM wparam, LPARAM lparam)
{
    if (message == run_message)
    {
        if (auto core = reinterpret_cast<WebCore *>(GetWindowLongPtrW(hwnd, GWLP_USERDATA)))
        {
            try { core->run_posted(); }
            catch (...) { report_exception("a web view's thread"); }
            if (core->finished) PostQuitMessage(0);
        }
        return 0;
    }
    return DefWindowProcW(hwnd, message, wparam, lparam);
}

DWORD WINAPI view_thread(void *parameter)
{
    std::shared_ptr<WebCore> core = std::move(*static_cast<std::shared_ptr<WebCore> *>(parameter));
    delete static_cast<std::shared_ptr<WebCore> *>(parameter);
    const HRESULT initialized = CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
    HMODULE module = nullptr;
    GetModuleHandleExW(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS, reinterpret_cast<LPCWSTR>(&window_procedure), &module);
    static std::once_flag registered;
    std::call_once(registered, [module] {
        WNDCLASSW window_class{};
        window_class.lpfnWndProc = window_procedure;
        window_class.hInstance = module;
        window_class.lpszClassName = window_class_name;
        RegisterClassW(&window_class);
    });
    // A message-only window: never on screen, never active, in no list of windows.
    const HWND window = CreateWindowExW(0, window_class_name, L"", 0, 0, 0, 0, 0, HWND_MESSAGE, nullptr, module, nullptr);
    if (window) SetWindowLongPtrW(window, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(core.get()));
    {
        std::lock_guard lock(core->mutex);
        core->hwnd = window;
    }
    try
    {
        if (FAILED(initialized) || !window) core->fail(FAILED(initialized) ? initialized : E_FAIL, "a web view's thread could not start");
        else core->start();
    }
    catch (...)
    {
        core->fail(E_FAIL, "Microsoft Edge WebView2 could not be started");
    }
    if (window)
    {
        // What was posted before the window was there.
        PostMessageW(window, run_message, 0, 0);
        MSG message{};
        while (GetMessageW(&message, nullptr, 0, 0) > 0)
        {
            TranslateMessage(&message);
            DispatchMessageW(&message);
        }
    }
    else
    {
        // No loop to wait in: the view ends when it is released.
        for (;;)
        {
            {
                std::lock_guard lock(core->mutex);
                if (core->released) break;
            }
            WaitForSingleObject(core->decided, INFINITE);
        }
    }
    core->finished = true;
    try { core->end(); }
    catch (...) { report_exception("a web view's end"); }
    if (SUCCEEDED(initialized)) CoUninitialize();
    return 0;
}

/// The handle the shim holds.
struct WebView : Object
{
    static constexpr ObjectType object_type = ObjectType::WebView;
    WebView() : Object(ObjectType::WebView) {}
    ~WebView() override { core->release_view(); }
    std::shared_ptr<WebCore> core;
};

} // namespace

void web_views_end_all() noexcept
{
    end_all_views(true);
}

} // namespace wsu

using namespace wsu;

extern "C" WSU_API WSUWebView wsu_web_view_create(const WSUWebViewOptions *options, const WSUWebViewCallbacks *callbacks)
{
    return guarded("wsu_web_view_create", static_cast<WSUWebView>(nullptr), [&]() -> WSUWebView {
        if (!options || !callbacks)
        {
            set_error(E_INVALIDARG, "wsu_web_view_create: options and callbacks are needed");
            return nullptr;
        }
        if (!(options->scale > 0) || options->scheme_count < 0 || (options->scheme_count > 0 && !options->schemes))
        {
            set_error(E_INVALIDARG, "wsu_web_view_create: the options make no sense");
            return nullptr;
        }
        auto core = std::make_shared<WebCore>();
        core->callbacks = *callbacks;
        core->width = std::max(options->width, 1);
        core->height = std::max(options->height, 1);
        core->scale = options->scale;
        core->page_scripts_enabled = options->page_scripts_enabled;
        for (int32_t index = 0; index < options->scheme_count; index++) core->schemes.push_back(widen(options->schemes[index]));
        core->decided = CreateEventW(nullptr, FALSE, FALSE, nullptr);
        if (!core->decided) throw std::bad_alloc();
        auto view = std::make_unique<WebView>();
        view->core = core;
        {
            std::lock_guard lock(g_views_mutex);
            g_views.erase(std::remove_if(g_views.begin(), g_views.end(), [](auto const &weak) { return weak.expired(); }),
                          g_views.end());
            g_views.push_back(core);
        }
        auto parameter = new std::shared_ptr<WebCore>(core);
        const HANDLE thread = CreateThread(nullptr, 0, view_thread, parameter, 0, nullptr);
        if (!thread)
        {
            delete parameter;
            set_error(HRESULT_FROM_WIN32(GetLastError()), "wsu_web_view_create: the view's thread could not be started");
            // Nothing will call `closed`.
            core->callbacks = WSUWebViewCallbacks{};
            return nullptr;
        }
        CloseHandle(thread);
        return to_handle<WSUWebView>(view.release());
    });
}

extern "C" WSU_API void wsu_web_view_set_size(WSUWebView handle, int32_t width, int32_t height, double scale)
{
    guarded_void("wsu_web_view_set_size", [&] {
        auto view = from_handle<WebView>(handle, "wsu_web_view_set_size");
        if (!view || !(scale > 0)) return;
        auto core = view->core;
        core->post([core, width, height, scale] {
            core->width = std::max(width, 1);
            core->height = std::max(height, 1);
            core->scale = scale;
            core->apply_size();
        });
    });
}

extern "C" WSU_API void wsu_web_view_navigate(WSUWebView handle, const char *url, uint64_t token)
{
    guarded_void("wsu_web_view_navigate", [&] {
        auto view = from_handle<WebView>(handle, "wsu_web_view_navigate");
        if (!view) return;
        auto core = view->core;
        core->post([core, address = widen(url), token] {
            core->when_ready([core, address, token] { core->navigate(address, token); });
        });
    });
}

extern "C" WSU_API void wsu_web_view_stop(WSUWebView handle)
{
    guarded_void("wsu_web_view_stop", [&] {
        auto view = from_handle<WebView>(handle, "wsu_web_view_stop");
        if (!view) return;
        auto core = view->core;
        core->post([core] {
            core->when_ready([core] { core->stop(); });
        });
    });
}

extern "C" WSU_API void wsu_web_view_decide(WSUWebView handle, uint64_t decision, bool allow)
{
    guarded_void("wsu_web_view_decide", [&] {
        if (auto view = from_handle<WebView>(handle, "wsu_web_view_decide")) view->core->decide(decision, allow);
    });
}

extern "C" WSU_API void wsu_web_view_respond(WSUWebView handle, uint64_t request, int32_t status, const char *reason,
                                             const char *headers, const uint8_t *body, size_t length)
{
    guarded_void("wsu_web_view_respond", [&] {
        auto view = from_handle<WebView>(handle, "wsu_web_view_respond");
        if (!view) return;
        auto core = view->core;
        std::vector<uint8_t> bytes;
        if (body && length) bytes.assign(body, body + length);
        core->post([core, request, status, reason = widen(reason), headers = widen(headers), bytes = std::move(bytes)] {
            core->respond(request, status, reason, headers, bytes);
        });
    });
}

extern "C" WSU_API void wsu_web_view_call_devtools(WSUWebView handle, uint64_t call, const char *method,
                                                   const char *parameters)
{
    guarded_void("wsu_web_view_call_devtools", [&] {
        auto view = from_handle<WebView>(handle, "wsu_web_view_call_devtools");
        if (!view) return;
        auto core = view->core;
        core->post([core, call, method = widen(method), parameters = widen(parameters && *parameters ? parameters : "{}")] {
            core->when_ready([core, call, method, parameters] { core->call_devtools(call, method, parameters); });
        });
    });
}

extern "C" WSU_API void wsu_web_view_capture(WSUWebView handle, uint64_t capture)
{
    guarded_void("wsu_web_view_capture", [&] {
        auto view = from_handle<WebView>(handle, "wsu_web_view_capture");
        if (!view) return;
        auto core = view->core;
        core->post([core, capture] {
            core->when_ready([core, capture] { core->capture(capture); });
        });
    });
}

extern "C" WSU_API uint32_t wsu_web_view_browser_process(WSUWebView handle)
{
    auto view = from_handle<WebView>(handle, "wsu_web_view_browser_process");
    return view ? view->core->browser_process_id.load() : 0;
}
