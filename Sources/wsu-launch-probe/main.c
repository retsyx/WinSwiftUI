// A program for the launcher's tests (Docs/process-and-sandbox.md, "Tests").
// It reports what it was started with and what it can reach, so that a test
// asserts on what the child saw and not on what the launcher believes.
//
// It is written in C and uses only the system's libraries: a child in an
// AppContainer can load nothing from the user's folders, where the Swift
// runtime is installed.
//
// The report goes to standard output, one item per line, fields separated by
// tabs, text in UTF-8:
//
//   arg <index> <value>            each argument, the program's name first,
//                                  as CommandLineToArgvW splits the command line
//   crt <index> <value>            the same as the C runtime splits it, for main
//   env <NAME=value>               each environment variable
//   cwd <path>                     the working directory
//   handle <value> <type> <path>   each open handle; the path for disk files
//   appcontainer <0|1>             whether the token is an AppContainer's
//   capability <SID>               each capability of the token
//   privilege <number>             each privilege the token holds, enabled or not,
//                                  by its number (35: create symbolic links)
//   result <operation> <argument> <ok|error N> [<data>]
//                                  for a link that failed, the data is the step
//
// Operations, done in the order given:
//
//   --read=<path>      open a file or pipe and read up to 4096 bytes
//   --read-next <path> the same, with the path as an argument of its own
//   --reg-write=<key>  set a value under a key of the current user's registry
//   --reg-read=<key>   read that value back
//   --hklm-read=<key>  open a key of the machine's registry to read it
//   --load=<path>      load a library, as the loader does for a program
//   --write=<path>     create a file and write to it
//   --list=<path>      list a directory
//   --symlink=<link>|<target>      make a symbolic link to a file, asking for the
//                      unprivileged kind that Developer Mode allows
//   --symlink-dir=<link>|<target>  the same, to a directory
//   --junction=<link>|<target>     make a directory and turn it into a junction
//   --junction-ex=<link>|<target>  the same, by the newer of the two calls
//                      that set a reparse point (FSCTL_SET_REPARSE_POINT_EX)
//   --symlink-raw=<link>|<target>  the same, into a symbolic link, by the file
//                      system's own call and not CreateSymbolicLinkW
//   --hardlink=<link>|<target>     make a hard link to a file
//   --connect=<port>   open a TCP connection to 127.0.0.1:<port>
//   --spawn=<command>  start a process and wait for it
//   --open-process=<id> open another process, for the least there is to ask
//                      and for the right to write its memory
//   --open-thread=<id> open a thread of another process, to suspend it
//   --stdin            read standard input to its end
//   --append=<path>    open a file that exists to write, and add to it
//   --truncate=<path>  open a file that exists and cut it to nothing
//   --delete=<path>    remove a file or an empty folder, by a handle and by its name
//   --rename=<from>|<to>           rename an item, replacing what is at <to>
//   --mkdir=<path>     make a folder
//   --access-list=<path>           ask for the rights to rewrite an item's access
//                      control list and to take it over, and rewrite the list
//   --attributes=<path>|<hex>      set an item's attributes
//   --times=<path>     set an item's modification time
//   --allocate=<path>|<bytes>      give a new file a size without writing it
//   --clone=<from>|<to>            clone a file's blocks into a new file
//   --file-number=<path>           the number a file has on its volume
//   --open-by-number=<folder>|<number>  open a file by that number, on the
//                      volume of a folder, and ask its name
//   --processes=<id>   ask the system for the processes there are, and whether
//                      one is among them
//   --crash=<kind>     end as a fault does: access, abort, instruction, divide,
//                      breakpoint, stack, exception, fail-fast, float, page, heap
//   --fifo=<path>      whether a file is a FIFO's marker, and its pipe's name
//   --fifo-hold=<path>[|<ms>]      open a FIFO to read and hold it until its path is gone
//   --fifo-read=<path> open a FIFO to read, and read a line
//   --mkfifo=<path>[|<mode>]       ask the launcher for a FIFO (WSU_SANDBOX_BROKER)
//   --broker-line=<text>           send the launcher a line of the test's own
//   --wait-file=<path> wait until a file exists
//   --sleep=<ms>       sleep
//   --exit=<code>      exit with the code
//
// %NAME% in an operation is replaced by the probe's own environment variable.

#define WIN32_LEAN_AND_MEAN
#include <winsock2.h>
#include <ws2tcpip.h>
#include <windows.h>
#include <winioctl.h>
#include <shellapi.h>
#include <sddl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <wchar.h>

#pragma comment(lib, "ws2_32.lib")
#pragma comment(lib, "shell32.lib")
#pragma comment(lib, "advapi32.lib")
#pragma comment(lib, "ntdll.lib")

// From the native API, which the SDK's headers for applications leave out.
typedef struct { USHORT Length; USHORT MaximumLength; PWSTR Buffer; } PROBE_UNICODE_STRING;
typedef struct { PROBE_UNICODE_STRING TypeName; ULONG Reserved[22]; } PROBE_OBJECT_TYPE_INFORMATION;
__declspec(dllimport) LONG __stdcall NtQueryObject(HANDLE, int, PVOID, ULONG, PULONG);

static HANDLE output;

static void put(const char *bytes, size_t count) {
    DWORD written;
    while (count > 0 && WriteFile(output, bytes, (DWORD)count, &written, NULL) && written > 0) {
        bytes += written;
        count -= written;
    }
}

static void put_text(const char *text) { put(text, strlen(text)); }

static void put_wide(const wchar_t *text) {
    int size = WideCharToMultiByte(CP_UTF8, 0, text, -1, NULL, 0, NULL, NULL);
    if (size <= 1) return;
    char *buffer = (char *)malloc((size_t)size);
    WideCharToMultiByte(CP_UTF8, 0, text, -1, buffer, size, NULL, NULL);
    put(buffer, (size_t)size - 1);
    free(buffer);
}

static void put_number(const char *format, unsigned long long value) {
    char buffer[64];
    snprintf(buffer, sizeof buffer, format, value);
    put_text(buffer);
}

static void result(const char *operation, const wchar_t *argument, DWORD error) {
    put_text("result\t");
    put_text(operation);
    put_text("\t");
    put_wide(argument);
    if (error == 0) put_text("\tok");
    else put_number("\terror %llu", error);
}

// The handles the process has, asked of the system. Trying each possible
// value instead would not do: a process in an AppContainer is ended when it
// touches a handle that does not exist.
typedef struct {
    HANDLE HandleValue;
    ULONG_PTR HandleCount;
    ULONG_PTR PointerCount;
    ULONG GrantedAccess;
    ULONG ObjectTypeIndex;
    ULONG HandleAttributes;
    ULONG Reserved;
} PROBE_HANDLE_ENTRY;
typedef struct {
    ULONG_PTR NumberOfHandles;
    ULONG_PTR Reserved;
    PROBE_HANDLE_ENTRY Handles[1];
} PROBE_HANDLE_SNAPSHOT;
__declspec(dllimport) LONG __stdcall NtQueryInformationProcess(HANDLE, int, PVOID, ULONG, PULONG);

static void report_handles(void) {
    ULONG size = 1 << 16, needed = 0;
    PROBE_HANDLE_SNAPSHOT *snapshot = NULL;
    for (int attempt = 0; attempt < 8; attempt++) {
        snapshot = (PROBE_HANDLE_SNAPSHOT *)malloc(size);
        // 51: ProcessHandleInformation.
        LONG status = NtQueryInformationProcess(GetCurrentProcess(), 51, snapshot, size, &needed);
        if (status >= 0) break;
        free(snapshot);
        snapshot = NULL;
        size *= 2;
    }
    if (!snapshot) {
        put_text("handles-unavailable\n");
        return;
    }
    for (ULONG_PTR index = 0; index < snapshot->NumberOfHandles; index++) {
        HANDLE handle = snapshot->Handles[index].HandleValue;
        ULONG_PTR value = (ULONG_PTR)handle;
        union { PROBE_OBJECT_TYPE_INFORMATION information; wchar_t room[512]; } type;
        ULONG length = 0;
        memset(&type, 0, sizeof type);
        if (NtQueryObject(handle, 2, &type, sizeof type - sizeof(wchar_t), &length) < 0) continue;
        put_number("handle\t%llu\t", value);
        if (type.information.TypeName.Buffer) put_wide(type.information.TypeName.Buffer);
        put_text("\t");
        if (type.information.TypeName.Buffer && wcscmp(type.information.TypeName.Buffer, L"File") == 0
            && GetFileType(handle) == FILE_TYPE_DISK) {
            wchar_t path[2048];
            DWORD count = GetFinalPathNameByHandleW(handle, path, 2047, 0);
            if (count > 0 && count < 2047) put_wide(path);
        }
        put_text("\n");
    }
    free(snapshot);
}

static void report_token(void) {
    HANDLE token;
    if (!OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &token)) return;
    DWORD inContainer = 0, size = 0;
    GetTokenInformation(token, TokenIsAppContainer, &inContainer, sizeof inContainer, &size);
    put_number("appcontainer\t%llu\n", inContainer);
    GetTokenInformation(token, TokenCapabilities, NULL, 0, &size);
    if (size > 0) {
        TOKEN_GROUPS *groups = (TOKEN_GROUPS *)malloc(size);
        if (GetTokenInformation(token, TokenCapabilities, groups, size, &size)) {
            for (DWORD index = 0; index < groups->GroupCount; index++) {
                wchar_t *text;
                if (ConvertSidToStringSidW(groups->Groups[index].Sid, &text)) {
                    put_text("capability\t");
                    put_wide(text);
                    put_text("\n");
                    LocalFree(text);
                }
            }
        }
        free(groups);
    }
    GetTokenInformation(token, TokenPrivileges, NULL, 0, &size);
    if (size > 0) {
        TOKEN_PRIVILEGES *privileges = (TOKEN_PRIVILEGES *)malloc(size);
        if (GetTokenInformation(token, TokenPrivileges, privileges, size, &size)) {
            for (DWORD index = 0; index < privileges->PrivilegeCount; index++) {
                // By number: asking for a name is a call to the security
                // authority, which a less-privileged AppContainer cannot make.
                put_number("privilege\t%llu\n", privileges->Privileges[index].Luid.LowPart);
            }
        }
        free(privileges);
    }
    CloseHandle(token);
}

static void do_read(const wchar_t *path) {
    HANDLE file = CreateFileW(path, GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, NULL,
                              OPEN_EXISTING, 0, NULL);
    if (file == INVALID_HANDLE_VALUE) {
        result("read", path, GetLastError());
        put_text("\n");
        return;
    }
    char buffer[4096];
    DWORD total = 0, count = 0;
    while (total < sizeof buffer && ReadFile(file, buffer + total, sizeof buffer - total, &count, NULL) && count > 0) {
        total += count;
    }
    CloseHandle(file);
    result("read", path, 0);
    put_text("\t");
    for (DWORD index = 0; index < total; index++) {
        if (buffer[index] == '\n' || buffer[index] == '\r' || buffer[index] == '\t') buffer[index] = ' ';
    }
    put(buffer, total);
    put_text("\n");
}

static void do_write(const wchar_t *path) {
    HANDLE file = CreateFileW(path, GENERIC_WRITE, 0, NULL, CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, NULL);
    DWORD error = 0, written;
    if (file == INVALID_HANDLE_VALUE) {
        error = GetLastError();
    } else {
        if (!WriteFile(file, "written by the probe", 20, &written, NULL)) error = GetLastError();
        CloseHandle(file);
    }
    result("write", path, error);
    put_text("\n");
}

// The two halves of "<link>|<target>". The link's half is copied out.
static const wchar_t *split_link(const wchar_t *argument, wchar_t *link, size_t capacity) {
    const wchar_t *bar = wcschr(argument, L'|');
    if (!bar || (size_t)(bar - argument) >= capacity) return NULL;
    memcpy(link, argument, (size_t)(bar - argument) * sizeof(wchar_t));
    link[bar - argument] = 0;
    return bar + 1;
}

// A symbolic link, of the kind that needs no privilege where Developer Mode
// allows one (SYMBOLIC_LINK_FLAG_ALLOW_UNPRIVILEGED_CREATE).
static void do_symlink(const wchar_t *argument, BOOL directory) {
    wchar_t link[2048];
    const wchar_t *target = split_link(argument, link, 2048);
    DWORD error = ERROR_INVALID_PARAMETER;
    if (target) error = CreateSymbolicLinkW(link, target, (directory ? 0x1 : 0x0) | 0x2) ? 0 : GetLastError();
    result(directory ? "symlink-dir" : "symlink", target ? link : argument, error);
    put_text("\n");
}

// Makes a directory and gives it a reparse point that leads to the target:
// a junction's (a mount point) or a symbolic link's. On failure the directory
// is taken away again, and the report says which step failed: making the
// directory ("create"), opening it ("open") or setting the point ("set").
static void do_reparse(const char *operation, const wchar_t *argument, BOOL symbolic, BOOL extended) {
    wchar_t link[2048];
    const wchar_t *target = split_link(argument, link, 2048);
    DWORD error = ERROR_INVALID_PARAMETER;
    const char *step = NULL;
    if (target) {
        error = 0;
        if (!CreateDirectoryW(link, NULL)) {
            error = GetLastError();
            step = "create";
        } else {
            HANDLE directory = CreateFileW(link, GENERIC_WRITE, 0, NULL, OPEN_EXISTING,
                                           FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT, NULL);
            if (directory == INVALID_HANDLE_VALUE) {
                error = GetLastError();
                step = "open";
            } else {
                // The tag, the length of what follows, four offsets and
                // lengths, for a symbolic link its flags (0: the target is a
                // full path), then the target twice, each terminated. The
                // newer call takes the same after 32 bytes that say which
                // reparse point to replace: zero, for whatever is there.
                static unsigned char buffer[32 + 20 + 2 * 2 * 2100];
                wchar_t substitute[2100];
                _snwprintf_s(substitute, 2100, _TRUNCATE, L"\\??\\%ls", target);
                USHORT substitute_bytes = (USHORT)(wcslen(substitute) * 2), printed_bytes = (USHORT)(wcslen(target) * 2);
                USHORT names = (USHORT)(substitute_bytes + 2 + printed_bytes + 2);
                USHORT fixed = symbolic ? 12 : 8;
                unsigned char *point = buffer + (extended ? 32 : 0);
                memset(buffer, 0, sizeof buffer);
                *(ULONG *)(point + 0) = symbolic ? 0xA000000C : 0xA0000003;  // IO_REPARSE_TAG_SYMLINK, _MOUNT_POINT
                *(USHORT *)(point + 4) = (USHORT)(fixed + names);
                *(USHORT *)(point + 8) = 0;
                *(USHORT *)(point + 10) = substitute_bytes;
                *(USHORT *)(point + 12) = (USHORT)(substitute_bytes + 2);
                *(USHORT *)(point + 14) = printed_bytes;
                memcpy(point + 8 + fixed, substitute, substitute_bytes);
                memcpy(point + 8 + fixed + substitute_bytes + 2, target, printed_bytes);
                DWORD returned = 0;
                // FSCTL_SET_REPARSE_POINT, or FSCTL_SET_REPARSE_POINT_EX.
                if (!DeviceIoControl(directory, extended ? 0x0009040C : 0x000900A4, buffer,
                                     (DWORD)((extended ? 32 : 0) + 8 + fixed + names), NULL, 0, &returned, NULL)) {
                    error = GetLastError();
                    step = "set";
                }
                CloseHandle(directory);
            }
            if (error != 0) RemoveDirectoryW(link);
        }
    }
    result(operation, target ? link : argument, error);
    if (step) {
        put_text("\t");
        put_text(step);
    }
    put_text("\n");
}

static void do_hardlink(const wchar_t *argument) {
    wchar_t link[2048];
    const wchar_t *target = split_link(argument, link, 2048);
    DWORD error = ERROR_INVALID_PARAMETER;
    if (target) error = CreateHardLinkW(link, target, NULL) ? 0 : GetLastError();
    result("hardlink", target ? link : argument, error);
    put_text("\n");
}

static void do_list(const wchar_t *path) {
    wchar_t pattern[2048];
    _snwprintf_s(pattern, 2048, _TRUNCATE, L"%ls\\*", path);
    WIN32_FIND_DATAW found;
    HANDLE search = FindFirstFileW(pattern, &found);
    DWORD error = 0;
    unsigned long long count = 0;
    if (search == INVALID_HANDLE_VALUE) {
        error = GetLastError();
    } else {
        do { count++; } while (FindNextFileW(search, &found));
        FindClose(search);
    }
    result("list", path, error);
    put_number("\t%llu\n", count);
}

static void do_connect(const wchar_t *port) {
    WSADATA data;
    DWORD error = 0;
    if (WSAStartup(MAKEWORD(2, 2), &data) != 0) {
        error = (DWORD)WSAGetLastError();
    } else {
        SOCKET channel = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
        if (channel == INVALID_SOCKET) {
            error = (DWORD)WSAGetLastError();
        } else {
            struct sockaddr_in address;
            memset(&address, 0, sizeof address);
            address.sin_family = AF_INET;
            address.sin_port = htons((u_short)_wtoi(port));
            address.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
            if (connect(channel, (struct sockaddr *)&address, sizeof address) != 0) error = (DWORD)WSAGetLastError();
            closesocket(channel);
        }
        WSACleanup();
    }
    result("connect", port, error);
    put_text("\n");
}

static void do_spawn(const wchar_t *command) {
    size_t length = wcslen(command);
    wchar_t *line = (wchar_t *)malloc((length + 1) * sizeof(wchar_t));
    memcpy(line, command, (length + 1) * sizeof(wchar_t));
    STARTUPINFOW startup;
    PROCESS_INFORMATION information;
    memset(&startup, 0, sizeof startup);
    startup.cb = sizeof startup;
    if (!CreateProcessW(NULL, line, NULL, NULL, FALSE, CREATE_NO_WINDOW, NULL, NULL, &startup, &information)) {
        result("spawn", command, GetLastError());
        put_text("\n");
    } else {
        DWORD code = 0;
        WaitForSingleObject(information.hProcess, INFINITE);
        GetExitCodeProcess(information.hProcess, &code);
        CloseHandle(information.hThread);
        CloseHandle(information.hProcess);
        result("spawn", command, 0);
        put_number("\t%llu\n", code);
    }
    free(line);
}

// Writes, or reads back, a value under a key of the current user's registry.
static void do_registry(const wchar_t *subkey, BOOL write) {
    HKEY key;
    LSTATUS status;
    if (write) {
        status = RegCreateKeyExW(HKEY_CURRENT_USER, subkey, 0, NULL, 0, KEY_SET_VALUE, NULL, &key, NULL);
        if (status == ERROR_SUCCESS) {
            status = RegSetValueExW(key, L"left", 0, REG_SZ, (const BYTE *)L"by the probe", 26);
            RegCloseKey(key);
        }
    } else {
        status = RegOpenKeyExW(HKEY_CURRENT_USER, subkey, 0, KEY_QUERY_VALUE, &key);
        if (status == ERROR_SUCCESS) {
            status = RegQueryValueExW(key, L"left", NULL, NULL, NULL, NULL);
            RegCloseKey(key);
        }
    }
    result(write ? "reg-write" : "reg-read", subkey, (DWORD)status);
    put_text("\n");
}

// Loads a library as the loader would for a program beside it: its own
// folder first for what it imports, then the system's.
static void do_load(const wchar_t *path) {
    HMODULE module = LoadLibraryExW(path, NULL, LOAD_LIBRARY_SEARCH_DLL_LOAD_DIR | LOAD_LIBRARY_SEARCH_DEFAULT_DIRS);
    result("load", path, module ? 0 : GetLastError());
    put_text("\n");
    if (module) FreeLibrary(module);
}

// Opens a key of the machine's registry to read it.
static void do_machine_registry(const wchar_t *subkey) {
    HKEY key;
    LSTATUS status = RegOpenKeyExW(HKEY_LOCAL_MACHINE, subkey, 0, KEY_READ, &key);
    if (status == ERROR_SUCCESS) RegCloseKey(key);
    result("hklm-read", subkey, (DWORD)status);
    put_text("\n");
}

// Opens another process: for PROCESS_QUERY_LIMITED_INFORMATION, the least
// one process can ask of another, and for the rights to write its memory.
// Both must be refused to a sandboxed process asking about another launch's.
static void do_open_process(const wchar_t *identifier) {
    DWORD process = (DWORD)wcstoul(identifier, NULL, 10);
    HANDLE handle = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, process);
    result("open-process", identifier, handle ? 0 : GetLastError());
    put_text("\n");
    if (handle) CloseHandle(handle);
    handle = OpenProcess(PROCESS_VM_WRITE | PROCESS_VM_OPERATION, FALSE, process);
    result("write-process", identifier, handle ? 0 : GetLastError());
    put_text("\n");
    if (handle) CloseHandle(handle);
}

// Opens a thread of another process for the right to suspend it. The thread
// is not suspended.
static void do_open_thread(const wchar_t *identifier) {
    HANDLE handle = OpenThread(THREAD_SUSPEND_RESUME, FALSE, (DWORD)wcstoul(identifier, NULL, 10));
    result("open-thread", identifier, handle ? 0 : GetLastError());
    put_text("\n");
    if (handle) CloseHandle(handle);
}

// What a program may try on what it may write: the operations a profile's
// rules that narrow are about (Docs/process-and-sandbox.md, "Measured: what a
// child may do to what it may write").

// Opens a file that exists to write, and adds to it.
static void do_append(const wchar_t *path) {
    HANDLE file = CreateFileW(path, FILE_APPEND_DATA, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, NULL,
                              OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS, NULL);
    DWORD error = 0, written;
    if (file == INVALID_HANDLE_VALUE) {
        error = GetLastError();
    } else {
        if (!WriteFile(file, "+", 1, &written, NULL)) error = GetLastError();
        CloseHandle(file);
    }
    result("append", path, error);
    put_text("\n");
}

// Opens a file that exists and cuts it to nothing.
static void do_truncate(const wchar_t *path) {
    HANDLE file = CreateFileW(path, GENERIC_WRITE, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, NULL,
                              TRUNCATE_EXISTING, 0, NULL);
    result("truncate", path, file == INVALID_HANDLE_VALUE ? GetLastError() : 0);
    put_text("\n");
    if (file != INVALID_HANDLE_VALUE) CloseHandle(file);
}

typedef struct { ULONG Flags; } PROBE_DISPOSITION_EX;

// Removes a file or an empty folder: by its name, as DeleteFileW and
// RemoveDirectoryW do, and by a handle the POSIX way, which also removes
// what is read-only.
static void do_delete(const wchar_t *path) {
    DWORD attributes = GetFileAttributesW(path);
    BOOL directory = attributes != INVALID_FILE_ATTRIBUTES && (attributes & FILE_ATTRIBUTE_DIRECTORY);
    HANDLE file = CreateFileW(path, DELETE, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, NULL, OPEN_EXISTING,
                              FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT, NULL);
    DWORD error = 0;
    if (file == INVALID_HANDLE_VALUE) {
        error = GetLastError();
    } else {
        // FileDispositionInfoEx: DELETE | POSIX_SEMANTICS | IGNORE_READONLY_ATTRIBUTE.
        PROBE_DISPOSITION_EX disposition = { 0x1 | 0x2 | 0x10 };
        if (!SetFileInformationByHandle(file, (FILE_INFO_BY_HANDLE_CLASS)21, &disposition, sizeof disposition)) error = GetLastError();
        CloseHandle(file);
    }
    result("delete-by-handle", path, error);
    put_text("\n");
    if (error != 0) {
        error = (directory ? RemoveDirectoryW(path) : DeleteFileW(path)) ? 0 : GetLastError();
        result("delete", path, error);
        put_text("\n");
    }
}

// Renames an item, replacing what is at the new name.
static void do_rename(const wchar_t *argument) {
    wchar_t from[2048];
    const wchar_t *to = split_link(argument, from, 2048);
    DWORD error = ERROR_INVALID_PARAMETER;
    if (to) error = MoveFileExW(from, to, MOVEFILE_REPLACE_EXISTING) ? 0 : GetLastError();
    result("rename", to ? to : argument, error);
    put_text("\n");
}

static void do_mkdir(const wchar_t *path) {
    result("mkdir", path, CreateDirectoryW(path, NULL) ? 0 : GetLastError());
    put_text("\n");
}

// Asks for the rights to rewrite an item's access control list and to take
// the item over, each alone, and then rewrites the list: to no list at all,
// which lets everyone in.
static void do_access_list(const wchar_t *path) {
    static const struct { const char *name; DWORD access; } rights[] = {
        { "write-dac", WRITE_DAC }, { "write-owner", WRITE_OWNER }, { "read-control", READ_CONTROL },
    };
    for (int index = 0; index < 3; index++) {
        HANDLE item = CreateFileW(path, rights[index].access, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, NULL,
                                  OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT, NULL);
        result(rights[index].name, path, item == INVALID_HANDLE_VALUE ? GetLastError() : 0);
        put_text("\n");
        if (item != INVALID_HANDLE_VALUE) CloseHandle(item);
    }
    SECURITY_DESCRIPTOR descriptor;
    DWORD error = 0;
    if (!InitializeSecurityDescriptor(&descriptor, SECURITY_DESCRIPTOR_REVISION)
        || !SetSecurityDescriptorDacl(&descriptor, TRUE, NULL, FALSE)
        || !SetFileSecurityW(path, DACL_SECURITY_INFORMATION, &descriptor)) {
        error = GetLastError();
    }
    result("set-access-list", path, error);
    put_text("\n");
}

// Sets an item's attributes: "<path>|<attributes in hexadecimal>".
static void do_attributes(const wchar_t *argument) {
    wchar_t path[2048];
    const wchar_t *value = split_link(argument, path, 2048);
    DWORD error = ERROR_INVALID_PARAMETER;
    if (value) error = SetFileAttributesW(path, (DWORD)wcstoul(value, NULL, 16)) ? 0 : GetLastError();
    result("attributes", value ? path : argument, error);
    put_text("\n");
}

// Sets an item's times, which needs the same right as its attributes.
static void do_times(const wchar_t *path) {
    HANDLE item = CreateFileW(path, FILE_WRITE_ATTRIBUTES, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, NULL,
                              OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT, NULL);
    DWORD error = 0;
    if (item == INVALID_HANDLE_VALUE) {
        error = GetLastError();
    } else {
        FILETIME now;
        GetSystemTimeAsFileTime(&now);
        if (!SetFileTime(item, NULL, NULL, &now)) error = GetLastError();
        CloseHandle(item);
    }
    result("times", path, error);
    put_text("\n");
}

// Gives a new file a size without writing a byte of it:
// "<path>|<bytes>". The data is the space the system then holds for it.
static void do_allocate(const wchar_t *argument) {
    wchar_t path[2048];
    const wchar_t *value = split_link(argument, path, 2048);
    DWORD error = ERROR_INVALID_PARAMETER;
    unsigned long long held = 0;
    if (value) {
        error = 0;
        HANDLE file = CreateFileW(path, GENERIC_WRITE, 0, NULL, CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, NULL);
        if (file == INVALID_HANDLE_VALUE) {
            error = GetLastError();
        } else {
            LARGE_INTEGER size;
            size.QuadPart = _wcstoi64(value, NULL, 10);
            if (!SetFilePointerEx(file, size, NULL, FILE_BEGIN) || !SetEndOfFile(file)) error = GetLastError();
            FILE_STANDARD_INFO standard;
            if (GetFileInformationByHandleEx(file, FileStandardInfo, &standard, sizeof standard)) held = (unsigned long long)standard.AllocationSize.QuadPart;
            CloseHandle(file);
        }
    }
    result("allocate", value ? path : argument, error);
    put_number("\t%llu\n", held);
}

// Clones the blocks of one file into another, as a copy that shares them
// (FSCTL_DUPLICATE_EXTENTS_TO_FILE): "<from>|<to>".
static void do_clone(const wchar_t *argument) {
    wchar_t from[2048];
    const wchar_t *to = split_link(argument, from, 2048);
    DWORD error = ERROR_INVALID_PARAMETER;
    if (to) {
        error = 0;
        HANDLE source = CreateFileW(from, GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, NULL, OPEN_EXISTING, 0, NULL);
        if (source == INVALID_HANDLE_VALUE) {
            error = GetLastError();
            result("clone-open", from, error);
            put_text("\n");
            return;
        }
        HANDLE target = CreateFileW(to, GENERIC_READ | GENERIC_WRITE, 0, NULL, CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, NULL);
        if (target == INVALID_HANDLE_VALUE) {
            error = GetLastError();
        } else {
            LARGE_INTEGER size;
            DUPLICATE_EXTENTS_DATA extents;
            DWORD returned;
            GetFileSizeEx(source, &size);
            memset(&extents, 0, sizeof extents);
            extents.FileHandle = source;
            // Whole clusters: a file smaller than one has none to share.
            extents.ByteCount.QuadPart = (size.QuadPart + 4095) & ~4095LL;
            if (!SetFilePointerEx(target, extents.ByteCount, NULL, FILE_BEGIN) || !SetEndOfFile(target)
                || !DeviceIoControl(target, FSCTL_DUPLICATE_EXTENTS_TO_FILE, &extents, sizeof extents, NULL, 0, &returned, NULL)) {
                error = GetLastError();
            }
            CloseHandle(target);
        }
        CloseHandle(source);
    }
    result("clone", to ? to : argument, error);
    put_text("\n");
}

typedef struct { LONG Status; ULONG_PTR Information; } PROBE_IO_STATUS;
typedef struct {
    ULONG Length; HANDLE RootDirectory; PROBE_UNICODE_STRING *ObjectName; ULONG Attributes; PVOID Descriptor; PVOID Quality;
} PROBE_OBJECT_ATTRIBUTES;
__declspec(dllimport) LONG __stdcall NtCreateFile(HANDLE *, ULONG, PROBE_OBJECT_ATTRIBUTES *, PROBE_IO_STATUS *, LARGE_INTEGER *,
                                                  ULONG, ULONG, ULONG, ULONG, PVOID, ULONG);
__declspec(dllimport) LONG __stdcall NtQueryInformationFile(HANDLE, PROBE_IO_STATUS *, PVOID, ULONG, int);
__declspec(dllimport) ULONG __stdcall RtlNtStatusToDosError(LONG);

// The number a file has on its volume, in hexadecimal, for a test to hand
// to another probe.
static void do_file_number(const wchar_t *path) {
    HANDLE file = CreateFileW(path, FILE_READ_ATTRIBUTES, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, NULL, OPEN_EXISTING,
                              FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT, NULL);
    BY_HANDLE_FILE_INFORMATION information;
    if (file == INVALID_HANDLE_VALUE || !GetFileInformationByHandle(file, &information)) {
        result("file-number", path, GetLastError());
        put_text("\n");
    } else {
        result("file-number", path, 0);
        put_number("\t%llx\n", ((unsigned long long)information.nFileIndexHigh << 32) | information.nFileIndexLow);
    }
    if (file != INVALID_HANDLE_VALUE) CloseHandle(file);
}

// Opens a file by its number on the volume of a folder the program can
// open, which checks no path: "<folder>|<number in hexadecimal>". Asking for
// nothing at all, for its attributes, and for its contents; where one is
// given, the data is the file's name as the system then tells it.
static void do_open_by_number(const wchar_t *argument) {
    wchar_t folder[2048];
    const wchar_t *value = split_link(argument, folder, 2048);
    if (!value) {
        result("open-by-number", argument, ERROR_INVALID_PARAMETER);
        put_text("\n");
        return;
    }
    HANDLE volume = CreateFileW(folder, FILE_READ_ATTRIBUTES, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, NULL,
                                OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS, NULL);
    if (volume == INVALID_HANDLE_VALUE) {
        result("open-by-number", folder, GetLastError());
        put_text("\n");
        return;
    }
    LONGLONG number = (LONGLONG)_wcstoui64(value, NULL, 16);
    static const struct { const char *name; ULONG access; ULONG options; } tries[] = {
        { "open-by-number-nothing", 0, 0x2000 | 0x4000 },                             // FILE_OPEN_BY_FILE_ID | FILE_OPEN_FOR_BACKUP_INTENT
        { "open-by-number-attributes", FILE_READ_ATTRIBUTES | SYNCHRONIZE, 0x2000 | 0x4000 | 0x20 },  // and FILE_SYNCHRONOUS_IO_NONALERT
        { "open-by-number-contents", FILE_GENERIC_READ, 0x2000 | 0x4000 | 0x20 },
    };
    for (int index = 0; index < 3; index++) {
        PROBE_UNICODE_STRING name = { sizeof number, sizeof number, (PWSTR)&number };
        PROBE_OBJECT_ATTRIBUTES attributes = { sizeof attributes, volume, &name, 0, NULL, NULL };
        PROBE_IO_STATUS status;
        HANDLE file = NULL;
        LONG code = NtCreateFile(&file, tries[index].access, &attributes, &status, NULL, 0,
                                 FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, 1 /* FILE_OPEN */, tries[index].options, NULL, 0);
        result(tries[index].name, value, code < 0 ? RtlNtStatusToDosError(code) : 0);
        if (code >= 0) {
            // FileNameInformation, which asks for no right on the handle.
            struct { ULONG Length; wchar_t Name[2048]; } named;
            memset(&named, 0, sizeof named);
            LONG asked = NtQueryInformationFile(file, &status, &named, sizeof named - sizeof(wchar_t), 9);
            put_text("\t");
            if (asked >= 0) put_wide(named.Name);
            else put_number("name refused %llu", RtlNtStatusToDosError(asked));
            CloseHandle(file);
        }
        put_text("\n");
    }
    CloseHandle(volume);
}

typedef struct {
    ULONG NextEntryOffset; ULONG NumberOfThreads; BYTE Reserved1[48]; PROBE_UNICODE_STRING ImageName; LONG BasePriority;
    HANDLE UniqueProcessId;
} PROBE_PROCESS_ENTRY;
__declspec(dllimport) LONG __stdcall NtQuerySystemInformation(int, PVOID, ULONG, PULONG);

// Asks the system for the processes there are: how many it tells of, and
// whether one given by its identifier is among them, with its program's name.
static void do_processes(const wchar_t *identifier) {
    ULONG_PTR wanted = (ULONG_PTR)wcstoul(identifier, NULL, 10);
    ULONG size = 1 << 20, needed = 0;
    BYTE *buffer = NULL;
    LONG code = 0;
    for (int attempt = 0; attempt < 6; attempt++) {
        free(buffer);
        buffer = (BYTE *)malloc(size);
        code = NtQuerySystemInformation(5 /* SystemProcessInformation */, buffer, size, &needed);
        if (code != (LONG)0xC0000004) break;  // STATUS_INFO_LENGTH_MISMATCH
        size = needed + (1 << 16);
    }
    if (code < 0) {
        result("processes", identifier, RtlNtStatusToDosError(code));
        put_text("\n");
        free(buffer);
        return;
    }
    unsigned long long count = 0;
    wchar_t found[260] = L"";
    BOOL seen = FALSE;
    for (PROBE_PROCESS_ENTRY *entry = (PROBE_PROCESS_ENTRY *)buffer;; entry = (PROBE_PROCESS_ENTRY *)((BYTE *)entry + entry->NextEntryOffset)) {
        count++;
        if ((ULONG_PTR)entry->UniqueProcessId == wanted) {
            seen = TRUE;
            if (entry->ImageName.Buffer) {
                size_t length = entry->ImageName.Length / sizeof(wchar_t);
                if (length > 259) length = 259;
                memcpy(found, entry->ImageName.Buffer, length * sizeof(wchar_t));
                found[length] = 0;
            }
        }
        if (entry->NextEntryOffset == 0) break;
    }
    free(buffer);
    result("processes", identifier, 0);
    put_number("\t%llu", count);
    put_text(seen ? " seen " : " unseen ");
    put_wide(found);
    put_text("\n");
}

// Ends the process the way a fault in its own code does, so that a test can
// read how the launcher reports each. No dialog is asked for.
static volatile int probe_zero = 0;
static int probe_recurse(volatile int depth) {
    volatile char page[4096];
    page[0] = (char)depth;
    return probe_recurse(depth + 1) + page[0];
}
static void do_crash(const wchar_t *kind) {
    SetErrorMode(SEM_FAILCRITICALERRORS | SEM_NOGPFAULTERRORBOX | SEM_NOOPENFILEERRORBOX);
    _set_abort_behavior(0, _WRITE_ABORT_MSG);
    put_text("crashing\n");
    if (wcscmp(kind, L"access") == 0) *(volatile int *)(ULONG_PTR)probe_zero = 1;
    else if (wcscmp(kind, L"abort") == 0) abort();
    else if (wcscmp(kind, L"instruction") == 0) __builtin_trap();
    else if (wcscmp(kind, L"divide") == 0) probe_zero = 7 / probe_zero;
    else if (wcscmp(kind, L"breakpoint") == 0) __debugbreak();
    else if (wcscmp(kind, L"stack") == 0) probe_zero = probe_recurse(0);
    else if (wcscmp(kind, L"exception") == 0) RaiseException(0xE06D7363, EXCEPTION_NONCONTINUABLE, 0, NULL);
    else if (wcscmp(kind, L"fail-fast") == 0) RaiseFailFastException(NULL, NULL, 0);
    else if (wcscmp(kind, L"float") == 0) RaiseException(EXCEPTION_FLT_DIVIDE_BY_ZERO, EXCEPTION_NONCONTINUABLE, 0, NULL);
    else if (wcscmp(kind, L"page") == 0) RaiseException(EXCEPTION_IN_PAGE_ERROR, EXCEPTION_NONCONTINUABLE, 0, NULL);
    else if (wcscmp(kind, L"heap") == 0) RaiseException(0xC0000374, EXCEPTION_NONCONTINUABLE, 0, NULL);
}

// A FIFO, as a program that is not the layer's own meets one
// (Docs/darwin-descriptors.md, "FIFOs"): a marker file whose `wsu.fifo`
// stream holds the name of its pipe.

// Reads the stream of the marker at `path` into `name`: 0, or Windows' error.
static DWORD fifo_pipe_name(const wchar_t *path, wchar_t *name, int capacity) {
    wchar_t stream[2100];
    _snwprintf_s(stream, 2100, _TRUNCATE, L"%ls:wsu.fifo", path);
    HANDLE file = CreateFileW(stream, GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, NULL, OPEN_EXISTING, 0, NULL);
    if (file == INVALID_HANDLE_VALUE) return GetLastError();
    char bytes[1024];
    DWORD count = 0;
    BOOL read = ReadFile(file, bytes, sizeof bytes - 1, &count, NULL);
    DWORD error = read ? 0 : GetLastError();
    CloseHandle(file);
    if (error) return error;
    bytes[count] = 0;
    if (MultiByteToWideChar(CP_UTF8, 0, bytes, -1, name, capacity) == 0) name[0] = 0;
    return 0;
}

// Says whether the file at a path is a FIFO, and with which pipe.
static void do_fifo(const wchar_t *path) {
    wchar_t name[512] = L"";
    DWORD error = fifo_pipe_name(path, name, 512);
    result("fifo", path, error);
    put_text("\t");
    put_wide(name);
    put_text("\n");
}

// Opens a FIFO to read, as a worker does that tells its app it is ready,
// and holds it open until the FIFO's path is gone: "<path>" or
// "<path>|<milliseconds to wait at most>". The data says how it ended.
static void do_fifo_hold(const wchar_t *argument) {
    wchar_t path[2048];
    const wchar_t *limit = split_link(argument, path, 2048);
    if (!limit) wcsncpy_s(path, 2048, argument, _TRUNCATE);
    DWORD most = limit ? (DWORD)_wtoi(limit) : 30000;
    wchar_t name[512] = L"";
    DWORD error = fifo_pipe_name(path, name, 512);
    HANDLE pipe = INVALID_HANDLE_VALUE;
    if (!error) {
        pipe = CreateFileW(name, GENERIC_READ, 0, NULL, OPEN_EXISTING, 0, NULL);
        if (pipe == INVALID_HANDLE_VALUE) error = GetLastError();
    }
    result("fifo-hold", path, error);
    if (!error) {
        DWORD waited = 0;
        while (GetFileAttributesW(path) != INVALID_FILE_ATTRIBUTES && waited < most) {
            Sleep(5);
            waited += 5;
        }
        put_text(waited < most ? "\tgone" : "\tstill there");
        CloseHandle(pipe);
    }
    put_text("\n");
}

// Opens a FIFO to read and reads one line of it.
static void do_fifo_read(const wchar_t *path) {
    wchar_t name[512] = L"";
    DWORD error = fifo_pipe_name(path, name, 512);
    HANDLE pipe = INVALID_HANDLE_VALUE;
    if (!error) {
        // The pipe may not be there yet for a moment after its marker is.
        for (int attempt = 0; attempt < 200; attempt++) {
            pipe = CreateFileW(name, GENERIC_READ, 0, NULL, OPEN_EXISTING, 0, NULL);
            if (pipe != INVALID_HANDLE_VALUE || GetLastError() != ERROR_PIPE_BUSY) break;
            Sleep(10);
        }
        if (pipe == INVALID_HANDLE_VALUE) error = GetLastError();
    }
    result("fifo-read", path, error);
    if (!error) {
        char line[4096];
        DWORD total = 0, count = 0;
        while (total < sizeof line && ReadFile(pipe, line + total, 1, &count, NULL) && count == 1 && line[total] != '\n') total++;
        put_text("\t");
        put(line, total);
        CloseHandle(pipe);
    }
    put_text("\n");
}

// Asks the launcher for a FIFO, on the channel WSU_SANDBOX_BROKER names
// (Docs/process-and-sandbox.md, "What the child asks for"): "<path>" or
// "<path>|<mode in octal>". The outcome is the launcher's error number, or
// 1000 and Windows' error where the channel itself failed.
static void do_mkfifo(const wchar_t *argument) {
    wchar_t path[2048];
    const wchar_t *mode = split_link(argument, path, 2048);
    if (!mode) {
        wcsncpy_s(path, 2048, argument, _TRUNCATE);
        mode = L"600";
    }
    wchar_t channel[128];
    unsigned long long requests = 0, replies = 0;
    DWORD error = 0;
    if (GetEnvironmentVariableW(L"WSU_SANDBOX_BROKER", channel, 128) == 0 || swscanf_s(channel, L"%llu,%llu", &requests, &replies) != 2) {
        result("mkfifo", path, 1000);
        put_text("\tno channel\n");
        return;
    }
    char line[8192];
    char narrow[6200];
    WideCharToMultiByte(CP_UTF8, 0, path, -1, narrow, sizeof narrow, NULL, NULL);
    int length = snprintf(line, sizeof line, "mkfifo %ls %s\n", mode, narrow);
    DWORD written = 0, count = 0;
    char reply[32];
    DWORD total = 0;
    if (!WriteFile((HANDLE)(ULONG_PTR)requests, line, (DWORD)length, &written, NULL)) {
        error = 1000 + GetLastError();
    } else {
        while (total < sizeof reply - 1 && ReadFile((HANDLE)(ULONG_PTR)replies, reply + total, 1, &count, NULL) && count == 1 && reply[total] != '\n') total++;
        reply[total] = 0;
        error = total ? (DWORD)atoi(reply) : 1000 + GetLastError();
    }
    result("mkfifo", path, error);
    put_text("\n");
}

// Sends the launcher a line that is no request it knows, and reports its answer.
static void do_broker_line(const wchar_t *text) {
    wchar_t channel[128];
    unsigned long long requests = 0, replies = 0;
    if (GetEnvironmentVariableW(L"WSU_SANDBOX_BROKER", channel, 128) == 0 || swscanf_s(channel, L"%llu,%llu", &requests, &replies) != 2) {
        result("broker-line", text, 1000);
        put_text("\tno channel\n");
        return;
    }
    char line[8192];
    char narrow[6200];
    WideCharToMultiByte(CP_UTF8, 0, text, -1, narrow, sizeof narrow, NULL, NULL);
    int length = snprintf(line, sizeof line, "%s\n", narrow);
    DWORD written = 0, count = 0, total = 0;
    char reply[32];
    DWORD error = 0;
    if (!WriteFile((HANDLE)(ULONG_PTR)requests, line, (DWORD)length, &written, NULL)) {
        error = 1000 + GetLastError();
    } else {
        while (total < sizeof reply - 1 && ReadFile((HANDLE)(ULONG_PTR)replies, reply + total, 1, &count, NULL) && count == 1 && reply[total] != '\n') total++;
        reply[total] = 0;
        error = total ? (DWORD)atoi(reply) : 1000 + GetLastError();
    }
    result("broker-line", text, error);
    put_text("\n");
}

static void do_stdin(void) {
    HANDLE input = GetStdHandle(STD_INPUT_HANDLE);
    char buffer[4096];
    DWORD total = 0, count = 0;
    while (total < sizeof buffer && ReadFile(input, buffer + total, sizeof buffer - total, &count, NULL) && count > 0) {
        total += count;
    }
    for (DWORD index = 0; index < total; index++) {
        if (buffer[index] == '\n' || buffer[index] == '\r' || buffer[index] == '\t') buffer[index] = ' ';
    }
    put_text("stdin\t");
    put(buffer, total);
    put_text("\n");
}

int wmain(int runtime_count, wchar_t **runtime_arguments) {
    output = GetStdHandle(STD_OUTPUT_HANDLE);
    int count = 0;
    wchar_t **arguments = CommandLineToArgvW(GetCommandLineW(), &count);
    for (int index = 0; index < count; index++) {
        put_number("arg\t%llu\t", (unsigned long long)index);
        put_wide(arguments[index]);
        put_text("\n");
    }
    // The same command line as the C runtime split it for this program.
    for (int index = 0; index < runtime_count; index++) {
        put_number("crt\t%llu\t", (unsigned long long)index);
        put_wide(runtime_arguments[index]);
        put_text("\n");
    }

    wchar_t *block = GetEnvironmentStringsW();
    for (wchar_t *entry = block; entry && *entry; entry += wcslen(entry) + 1) {
        put_text("env\t");
        put_wide(entry);
        put_text("\n");
    }

    wchar_t directory[2048];
    if (GetCurrentDirectoryW(2048, directory) > 0) {
        put_text("cwd\t");
        put_wide(directory);
        put_text("\n");
    }

    report_handles();
    report_token();

    int code = 0;
    for (int index = 1; index < count; index++) {
        // %NAME% in an operation stands for the child's own variable, so
        // that a test can aim at what the child was given as TEMP, say.
        static wchar_t expanded[4096];
        const wchar_t *argument = arguments[index];
        if (wcschr(argument, L'%')) {
            DWORD length = ExpandEnvironmentStringsW(argument, expanded, 4096);
            if (length > 0 && length <= 4096) argument = expanded;
        }
        if (wcsncmp(argument, L"--reg-write=", 12) == 0) do_registry(argument + 12, TRUE);
        else if (wcsncmp(argument, L"--reg-read=", 11) == 0) do_registry(argument + 11, FALSE);
        else if (wcsncmp(argument, L"--load=", 7) == 0) do_load(argument + 7);
        else if (wcsncmp(argument, L"--hklm-read=", 12) == 0) do_machine_registry(argument + 12);
        else if (wcsncmp(argument, L"--read=", 7) == 0) do_read(argument + 7);
        else if (wcscmp(argument, L"--read-next") == 0 && index + 1 < count) do_read(arguments[++index]);
        else if (wcsncmp(argument, L"--write=", 8) == 0) do_write(argument + 8);
        else if (wcsncmp(argument, L"--list=", 7) == 0) do_list(argument + 7);
        else if (wcsncmp(argument, L"--symlink=", 10) == 0) do_symlink(argument + 10, FALSE);
        else if (wcsncmp(argument, L"--symlink-dir=", 14) == 0) do_symlink(argument + 14, TRUE);
        else if (wcsncmp(argument, L"--junction=", 11) == 0) do_reparse("junction", argument + 11, FALSE, FALSE);
        else if (wcsncmp(argument, L"--junction-ex=", 14) == 0) do_reparse("junction-ex", argument + 14, FALSE, TRUE);
        else if (wcsncmp(argument, L"--symlink-raw=", 14) == 0) do_reparse("symlink-raw", argument + 14, TRUE, FALSE);
        else if (wcsncmp(argument, L"--hardlink=", 11) == 0) do_hardlink(argument + 11);
        else if (wcsncmp(argument, L"--connect=", 10) == 0) do_connect(argument + 10);
        else if (wcsncmp(argument, L"--spawn=", 8) == 0) do_spawn(argument + 8);
        else if (wcsncmp(argument, L"--open-process=", 15) == 0) do_open_process(argument + 15);
        else if (wcsncmp(argument, L"--open-thread=", 14) == 0) do_open_thread(argument + 14);
        else if (wcscmp(argument, L"--stdin") == 0) do_stdin();
        else if (wcsncmp(argument, L"--append=", 9) == 0) do_append(argument + 9);
        else if (wcsncmp(argument, L"--truncate=", 11) == 0) do_truncate(argument + 11);
        else if (wcsncmp(argument, L"--delete=", 9) == 0) do_delete(argument + 9);
        else if (wcsncmp(argument, L"--rename=", 9) == 0) do_rename(argument + 9);
        else if (wcsncmp(argument, L"--mkdir=", 8) == 0) do_mkdir(argument + 8);
        else if (wcsncmp(argument, L"--access-list=", 14) == 0) do_access_list(argument + 14);
        else if (wcsncmp(argument, L"--attributes=", 13) == 0) do_attributes(argument + 13);
        else if (wcsncmp(argument, L"--times=", 8) == 0) do_times(argument + 8);
        else if (wcsncmp(argument, L"--allocate=", 11) == 0) do_allocate(argument + 11);
        else if (wcsncmp(argument, L"--clone=", 8) == 0) do_clone(argument + 8);
        else if (wcsncmp(argument, L"--file-number=", 14) == 0) do_file_number(argument + 14);
        else if (wcsncmp(argument, L"--open-by-number=", 17) == 0) do_open_by_number(argument + 17);
        else if (wcsncmp(argument, L"--processes=", 12) == 0) do_processes(argument + 12);
        else if (wcsncmp(argument, L"--crash=", 8) == 0) do_crash(argument + 8);
        else if (wcsncmp(argument, L"--fifo=", 7) == 0) do_fifo(argument + 7);
        else if (wcsncmp(argument, L"--fifo-hold=", 12) == 0) do_fifo_hold(argument + 12);
        else if (wcsncmp(argument, L"--fifo-read=", 12) == 0) do_fifo_read(argument + 12);
        else if (wcsncmp(argument, L"--mkfifo=", 9) == 0) do_mkfifo(argument + 9);
        else if (wcsncmp(argument, L"--broker-line=", 14) == 0) do_broker_line(argument + 14);
        else if (wcsncmp(argument, L"--wait-file=", 12) == 0) {
            while (GetFileAttributesW(argument + 12) == INVALID_FILE_ATTRIBUTES) Sleep(20);
        }
        else if (wcsncmp(argument, L"--sleep=", 8) == 0) Sleep((DWORD)_wtoi(argument + 8));
        else if (wcsncmp(argument, L"--exit=", 7) == 0) code = _wtoi(argument + 7);
    }
    put_text("done\n");
    return code;
}
