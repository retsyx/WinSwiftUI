// ClipboardTests.cpp: the clipboard.
//
// The clipboard is the user's. The scenario saves what is on it first and
// puts it back at the end, and every item it sets carries
// org.nspasteboard.TransientType, which keeps it out of Windows' clipboard
// history.
#include "TestSupport.h"

namespace bridge_tests {

namespace {

struct SavedFormat
{
    UINT format;
    std::vector<uint8_t> bytes;
};

bool open_clipboard(HWND owner)
{
    for (int attempt = 0; attempt < 50; ++attempt)
    {
        if (OpenClipboard(owner)) return true;
        Sleep(20);
    }
    return false;
}

bool is_handle_format(UINT format)
{
    switch (format)
    {
    case CF_BITMAP: case CF_ENHMETAFILE: case CF_METAFILEPICT: case CF_PALETTE:
    case CF_DSPBITMAP: case CF_DSPENHMETAFILE: case CF_DSPMETAFILEPICT: case CF_OWNERDISPLAY:
        return true;
    default:
        return false;
    }
}

std::vector<SavedFormat> save_clipboard()
{
    std::vector<SavedFormat> saved;
    if (!open_clipboard(nullptr)) return saved;
    for (UINT format = EnumClipboardFormats(0); format; format = EnumClipboardFormats(format))
    {
        if (is_handle_format(format)) continue;
        HANDLE handle = GetClipboardData(format);
        if (!handle) continue;
        auto data = static_cast<const uint8_t *>(GlobalLock(handle));
        if (!data) continue;
        saved.push_back({format, std::vector<uint8_t>(data, data + GlobalSize(handle))});
        GlobalUnlock(handle);
    }
    CloseClipboard();
    return saved;
}

void put(UINT format, const void *bytes, size_t length)
{
    HGLOBAL memory = GlobalAlloc(GMEM_MOVEABLE, std::max<size_t>(length, 1));
    if (!memory) return;
    if (length) std::memcpy(GlobalLock(memory), bytes, length), GlobalUnlock(memory);
    if (!SetClipboardData(format, memory)) GlobalFree(memory);
}

void restore_clipboard(std::vector<SavedFormat> const &saved)
{
    static HWND owner = CreateWindowExW(0, L"STATIC", L"", 0, 0, 0, 0, 0, HWND_MESSAGE, nullptr, nullptr, nullptr);
    if (!open_clipboard(owner)) return;
    EmptyClipboard();
    for (auto const &format : saved) put(format.format, format.bytes.data(), format.bytes.size());
    // Putting it back is not a new copy: keep it out of the history.
    const DWORD no = 0;
    put(RegisterClipboardFormatW(L"ExcludeClipboardContentFromMonitorProcessing"), &no, sizeof no);
    put(RegisterClipboardFormatW(L"CanIncludeInClipboardHistory"), &no, sizeof no);
    put(RegisterClipboardFormatW(L"CanUploadToCloudClipboard"), &no, sizeof no);
    CloseClipboard();
}

std::vector<uint8_t> read_type(const char *type, bool *present = nullptr)
{
    struct Reading
    {
        std::vector<uint8_t> bytes;
        bool present = false;
    } reading;
    wsu_clipboard_read(
        type,
        [](void *c, const uint8_t *bytes, size_t length) {
            auto r = static_cast<Reading *>(c);
            r->present = bytes != nullptr;
            if (bytes) r->bytes.assign(bytes, bytes + length);
        },
        &reading);
    if (present) *present = reading.present;
    return reading.bytes;
}

WSUDataItem item(const char *type, std::string const &bytes)
{
    return {type, reinterpret_cast<const uint8_t *>(bytes.data()), bytes.size()};
}

const std::string transient_marker = "1";

std::string as_string(std::vector<uint8_t> const &bytes)
{
    return std::string(bytes.begin(), bytes.end());
}

} // namespace

Task scenario_clipboard()
{
    const auto saved = save_clipboard();
    log("  saved %zu clipboard formats to put back\n", saved.size());

    // Text, with characters beyond ASCII.
    const std::string text = "Clipboard \xC3\xA9t\xC3\xA9 \xE2\x9C\x93 test";
    const uint64_t count_before = wsu_clipboard_change_count();
    WSUDataItem text_items[] = {item("public.utf8-plain-text", text),
                                item("org.nspasteboard.TransientType", transient_marker)};
    WSUStatus status = wsu_clipboard_set(text_items, 2);
    check(status == 0, "text is put on the clipboard: %s", status ? wsu_last_error_message() : "");
    check(wsu_clipboard_change_count() > count_before, "the change count goes up (%llu -> %llu)",
          static_cast<unsigned long long>(count_before), static_cast<unsigned long long>(wsu_clipboard_change_count()));
    check(wsu_clipboard_has_type("public.utf8-plain-text"), "has_type finds the text");
    check(!wsu_clipboard_has_type("public.png"), "has_type does not find an image");
    check(as_string(read_type("public.utf8-plain-text")) == text, "the text reads back the same");
    const int32_t types = wsu_clipboard_type_count();
    std::string first = types > 0 && wsu_clipboard_type(0) ? wsu_clipboard_type(0) : "";
    std::string second = types > 1 && wsu_clipboard_type(1) ? wsu_clipboard_type(1) : "";
    check(types == 1 && first == "public.utf8-plain-text",
          "the types, without repeats and without the transient marker: %d (%s)", types, first.c_str());
    check(wsu_clipboard_type(types) == nullptr && wsu_clipboard_type(-1) == nullptr, "a type past the end is NULL");
    bool present = true;
    auto absent = read_type("com.example.absent", &present);
    check(!present && absent.empty(), "an absent type is read as NULL");
    open_clipboard(nullptr);
    const bool private_marked = IsClipboardFormatAvailable(RegisterClipboardFormatW(L"CanIncludeInClipboardHistory"));
    CloseClipboard();
    check(private_marked, "a transient item keeps the content out of clipboard history");

    // The markers are not types: not listed, not found, not read (version 2).
    WSUDataItem concealed_items[] = {item("public.utf8-plain-text", "concealed"),
                                     item("org.nspasteboard.ConcealedType", "")};
    status = wsu_clipboard_set(concealed_items, 2);
    const char *only = wsu_clipboard_type_count() == 1 ? wsu_clipboard_type(0) : nullptr;
    check(status == 0 && only && std::strcmp(only, "public.utf8-plain-text") == 0,
          "with the concealed marker, only the text is listed (%d types)", wsu_clipboard_type_count());
    check(!wsu_clipboard_has_type("org.nspasteboard.ConcealedType") && !wsu_clipboard_has_type("org.nspasteboard.TransientType"),
          "has_type finds neither marker");
    bool marker_present = true;
    read_type("org.nspasteboard.ConcealedType", &marker_present);
    check(!marker_present, "a marker reads as absent");

    // File URLs.
    wchar_t temp[MAX_PATH];
    GetTempPathW(MAX_PATH, temp);
    std::string urls;
    for (const wchar_t *name : {L"wsu clipboard one.txt", L"wsu-clipboard-two.txt"})
    {
        std::wstring path = std::wstring(temp) + name;
        if (FILE *f = nullptr; _wfopen_s(&f, path.c_str(), L"wb") == 0) std::fclose(f);
        wchar_t url[MAX_PATH * 2];
        DWORD length = MAX_PATH * 2;
        UrlCreateFromPathW(path.c_str(), url, &length, 0);
        char utf8[MAX_PATH * 2];
        WideCharToMultiByte(CP_UTF8, 0, url, -1, utf8, sizeof utf8, nullptr, nullptr);
        if (!urls.empty()) urls += "\n";
        urls += utf8;
    }
    WSUDataItem file_items[] = {item("public.file-url", urls), item("org.nspasteboard.TransientType", transient_marker)};
    status = wsu_clipboard_set(file_items, 2);
    check(status == 0 && wsu_clipboard_has_type("public.file-url") && !wsu_clipboard_has_type("public.utf8-plain-text"),
          "file URLs replace the text: %s", status ? wsu_last_error_message() : "");
    open_clipboard(nullptr);
    const bool drop_list = IsClipboardFormatAvailable(CF_HDROP);
    CloseClipboard();
    check(drop_list, "they are a file drop list, as Explorer puts files on the clipboard");
    const std::string read_urls = as_string(read_type("public.file-url"));
    check(read_urls == urls, "the file URLs read back the same:\n    %s", read_urls.c_str());
    WSUDataItem bad_url[] = {item("public.file-url", "https://example.com/not-a-file")};
    check(wsu_clipboard_set(bad_url, 1) != 0, "a URL that is not a file is refused: %s", wsu_last_error_message());

    // PNG, which bitmap-only apps also get as a bitmap.
    std::vector<uint8_t> source(4 * 4 * 4);
    for (size_t i = 0; i < source.size(); i += 4)
    {
        source[i] = 255;
        source[i + 3] = 255;
    }
    WSUImage image = wsu_image_create_pixels(source.data(), 4, 4, 16, WSUPixelFormatBGRA8Premultiplied, 1);
    std::vector<uint8_t> png;
    wsu_image_encode(
        image, "public.png", 1,
        [](void *c, const uint8_t *b, size_t n) { static_cast<std::vector<uint8_t> *>(c)->assign(b, b + n); }, &png);
    wsu_release(image);
    WSUDataItem png_items[] = {{"public.png", png.data(), png.size()}, item("org.nspasteboard.TransientType", transient_marker)};
    status = wsu_clipboard_set(png_items, 2);
    check(status == 0 && wsu_clipboard_has_type("public.png"), "a PNG is put on the clipboard");
    open_clipboard(nullptr);
    const bool bitmap = IsClipboardFormatAvailable(CF_DIBV5) || IsClipboardFormatAvailable(CF_DIB);
    CloseClipboard();
    check(bitmap, "with a bitmap for apps that read only bitmaps");
    check(read_type("public.png") == png, "the PNG reads back byte for byte");

    // Any other type: exactly its bytes, zeros included.
    const std::string custom("a\0b\0c-13bytes", 13);
    WSUDataItem custom_items[] = {item("com.example.custom", custom), item("org.nspasteboard.TransientType", transient_marker)};
    status = wsu_clipboard_set(custom_items, 2);
    check(status == 0 && wsu_clipboard_has_type("com.example.custom"), "a custom type is put on the clipboard");
    check(as_string(read_type("com.example.custom")) == custom, "and reads back exactly (%zu bytes)", custom.size());
    WSUDataItem invalid[] = {{nullptr, nullptr, 0}};
    check(wsu_clipboard_set(invalid, 1) != 0, "an item with no type is refused: %s", wsu_last_error_message());

    restore_clipboard(saved);
    for (const wchar_t *name : {L"wsu clipboard one.txt", L"wsu-clipboard-two.txt"}) DeleteFileW((std::wstring(temp) + name).c_str());
    log("  put the user's clipboard back\n");
    co_return;
}

} // namespace bridge_tests
