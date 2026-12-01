// Clipboard.cpp: the clipboard, over the Win32 clipboard.
//
// Types are uniform type identifiers. Three map to the formats other Windows
// apps use:
//   public.utf8-plain-text   CF_UNICODETEXT
//   public.file-url          CF_HDROP (newline-separated file URLs)
//   public.png               "PNG", plus CF_DIBV5 for apps that only read
//                            bitmaps; read back from a bitmap when there is
//                            no PNG (a screenshot, say)
// and two more are recognised when reading: "HTML Format" as public.html and
// "Rich Text Format" as public.rtf. Any other type is a registered format
// named "WSUBridge:<type>" holding the exact bytes.
//
// The nspasteboard.org types org.nspasteboard.TransientType and
// org.nspasteboard.ConcealedType, which macOS apps put on the pasteboard to
// keep secrets and scratch data out of clipboard managers, also set the
// formats that keep Windows' clipboard history and cloud clipboard away.
#include "pch.h"
#include "Internal.h"

using namespace winrt;

namespace wsu {

namespace {

constexpr const char *text_type = "public.utf8-plain-text";
constexpr const char *file_url_type = "public.file-url";
constexpr const char *png_type = "public.png";
constexpr const char *html_type = "public.html";
constexpr const char *rtf_type = "public.rtf";

UINT registered(const wchar_t *name)
{
    return RegisterClipboardFormatW(name);
}

UINT png_format() { static const UINT format = registered(L"PNG"); return format; }
UINT html_format() { static const UINT format = registered(L"HTML Format"); return format; }
UINT rtf_format() { static const UINT format = registered(L"Rich Text Format"); return format; }

UINT custom_format(std::string const &type)
{
    return registered((L"WSUBridge:" + widen(type.c_str())).c_str());
}

bool is_private_type(std::string const &type)
{
    return type == "org.nspasteboard.TransientType" || type == "org.nspasteboard.ConcealedType";
}

/// A message-only window to own what the bridge puts on the clipboard.
HWND clipboard_owner()
{
    static HWND owner = CreateWindowExW(0, L"STATIC", L"WSUBridge clipboard", 0, 0, 0, 0, 0, HWND_MESSAGE, nullptr,
                                        GetModuleHandleW(nullptr), nullptr);
    return owner;
}

/// Opens the clipboard, waiting a little if another app has it open.
struct OpenClipboardScope
{
    bool open = false;
    explicit OpenClipboardScope(HWND owner)
    {
        for (int attempt = 0; attempt < 20 && !open; ++attempt)
        {
            open = OpenClipboard(owner) != 0;
            if (!open) Sleep(10);
        }
    }
    ~OpenClipboardScope()
    {
        if (open) CloseClipboard();
    }
};

HGLOBAL global_copy(const void *bytes, size_t length)
{
    HGLOBAL memory = GlobalAlloc(GMEM_MOVEABLE, std::max<size_t>(length, 1));
    if (!memory) throw std::bad_alloc();
    if (length)
    {
        void *target = GlobalLock(memory);
        std::memcpy(target, bytes, length);
        GlobalUnlock(memory);
    }
    return memory;
}

void put(UINT format, HGLOBAL memory)
{
    if (!SetClipboardData(format, memory))
    {
        GlobalFree(memory);
        throw hresult_error(HRESULT_FROM_WIN32(GetLastError()), L"SetClipboardData failed");
    }
}

std::vector<uint8_t> global_bytes(HANDLE handle)
{
    std::vector<uint8_t> bytes;
    if (!handle) return bytes;
    const void *data = GlobalLock(handle);
    if (!data) return bytes;
    bytes.assign(static_cast<const uint8_t *>(data), static_cast<const uint8_t *>(data) + GlobalSize(handle));
    GlobalUnlock(handle);
    return bytes;
}

/// The 32-bit bitmap Windows apps read, from PNG data.
HGLOBAL dib_from_png(const uint8_t *bytes, size_t length)
{
    ensure_com_for_any_thread();
    auto factory = wic_factory();
    com_ptr<IWICStream> stream;
    check_hresult(factory->CreateStream(stream.put()));
    check_hresult(stream->InitializeFromMemory(const_cast<uint8_t *>(bytes), static_cast<DWORD>(length)));
    com_ptr<IWICBitmapDecoder> decoder;
    check_hresult(factory->CreateDecoderFromStream(stream.get(), nullptr, WICDecodeMetadataCacheOnDemand, decoder.put()));
    com_ptr<IWICBitmapFrameDecode> frame;
    check_hresult(decoder->GetFrame(0, frame.put()));
    com_ptr<IWICFormatConverter> converter;
    check_hresult(factory->CreateFormatConverter(converter.put()));
    check_hresult(converter->Initialize(frame.get(), GUID_WICPixelFormat32bppBGRA, WICBitmapDitherTypeNone, nullptr, 0,
                                        WICBitmapPaletteTypeCustom));
    UINT width = 0, height = 0;
    check_hresult(converter->GetSize(&width, &height));
    BITMAPV5HEADER header{};
    header.bV5Size = sizeof header;
    header.bV5Width = static_cast<LONG>(width);
    header.bV5Height = -static_cast<LONG>(height);
    header.bV5Planes = 1;
    header.bV5BitCount = 32;
    header.bV5Compression = BI_BITFIELDS;
    header.bV5RedMask = 0x00FF0000;
    header.bV5GreenMask = 0x0000FF00;
    header.bV5BlueMask = 0x000000FF;
    header.bV5AlphaMask = 0xFF000000;
    header.bV5CSType = LCS_sRGB;
    header.bV5SizeImage = width * height * 4;
    std::vector<uint8_t> dib(sizeof header + header.bV5SizeImage);
    std::memcpy(dib.data(), &header, sizeof header);
    check_hresult(converter->CopyPixels(nullptr, width * 4, header.bV5SizeImage, dib.data() + sizeof header));
    return global_copy(dib.data(), dib.size());
}

/// PNG data from the clipboard's bitmap, for images put there by apps that
/// do not offer PNG.
std::vector<uint8_t> png_from_bitmap(HBITMAP bitmap)
{
    ensure_com_for_any_thread();
    auto factory = wic_factory();
    com_ptr<IWICBitmap> source;
    check_hresult(factory->CreateBitmapFromHBITMAP(bitmap, nullptr, WICBitmapIgnoreAlpha, source.put()));
    com_ptr<IStream> stream;
    check_hresult(CreateStreamOnHGlobal(nullptr, TRUE, stream.put()));
    com_ptr<IWICBitmapEncoder> encoder;
    check_hresult(factory->CreateEncoder(GUID_ContainerFormatPng, nullptr, encoder.put()));
    check_hresult(encoder->Initialize(stream.get(), WICBitmapEncoderNoCache));
    com_ptr<IWICBitmapFrameEncode> frame;
    check_hresult(encoder->CreateNewFrame(frame.put(), nullptr));
    check_hresult(frame->Initialize(nullptr));
    check_hresult(frame->WriteSource(source.get(), nullptr));
    check_hresult(frame->Commit());
    check_hresult(encoder->Commit());
    HGLOBAL memory = nullptr;
    check_hresult(GetHGlobalFromStream(stream.get(), &memory));
    STATSTG stat{};
    check_hresult(stream->Stat(&stat, STATFLAG_NONAME));
    auto data = static_cast<const uint8_t *>(GlobalLock(memory));
    std::vector<uint8_t> png(data, data + stat.cbSize.QuadPart);
    GlobalUnlock(memory);
    return png;
}

/// PNG data stops after its IEND chunk; a clipboard block may be longer.
void trim_png(std::vector<uint8_t> &png)
{
    static const uint8_t iend[] = {'I', 'E', 'N', 'D'};
    auto end = std::search(png.begin(), png.end(), std::begin(iend), std::end(iend));
    if (end != png.end() && static_cast<size_t>(png.end() - end) >= 8) png.resize(static_cast<size_t>(end - png.begin()) + 8);
}

/// The type a clipboard format stands for, or "" for formats the bridge
/// does not offer.
std::string type_of(UINT format)
{
    switch (format)
    {
    case CF_UNICODETEXT:
    case CF_TEXT:
    case CF_OEMTEXT:
        return text_type;
    case CF_HDROP:
        return file_url_type;
    case CF_DIB:
    case CF_DIBV5:
    case CF_BITMAP:
        return png_type;
    default:
        break;
    }
    if (format == png_format()) return png_type;
    if (format == html_format()) return html_type;
    if (format == rtf_format()) return rtf_type;
    if (format < 0xC000) return {};
    wchar_t name[256];
    const int length = GetClipboardFormatNameW(format, name, static_cast<int>(std::size(name)));
    if (length <= 0) return {};
    std::wstring text(name, static_cast<size_t>(length));
    // Windows' own markers for clipboard history are not types.
    if (text == L"ExcludeClipboardContentFromMonitorProcessing" || text == L"CanIncludeInClipboardHistory" ||
        text == L"CanUploadToCloudClipboard")
        return {};
    if (text.rfind(L"WSUBridge:", 0) == 0)
    {
        // The transient and concealed markers carry no data and are not types.
        std::string type = narrow(text.substr(10));
        return is_private_type(type) ? std::string() : type;
    }
    return narrow(text);
}

std::vector<std::string> clipboard_types()
{
    std::vector<std::string> types;
    OpenClipboardScope scope(nullptr);
    if (!scope.open) throw hresult_error(E_ACCESSDENIED, L"the clipboard is in use by another app");
    for (UINT format = EnumClipboardFormats(0); format; format = EnumClipboardFormats(format))
    {
        auto type = type_of(format);
        if (!type.empty() && std::find(types.begin(), types.end(), type) == types.end()) types.push_back(type);
    }
    return types;
}

thread_local std::string t_type;

} // namespace

} // namespace wsu

using namespace wsu;

// MARK: Clipboard

extern "C" WSU_API WSUStatus wsu_clipboard_set(const WSUDataItem *items, int32_t count)
{
    WSU_UI_THREAD();
    if (count < 0 || (count > 0 && !items))
    {
        set_error(E_INVALIDARG, "wsu_clipboard_set: invalid items");
        return E_INVALIDARG;
    }
    for (int32_t i = 0; i < count; ++i)
    {
        if (!items[i].type || !*items[i].type || (items[i].length && !items[i].bytes))
        {
            set_error(E_INVALIDARG, "wsu_clipboard_set: item %d has no type or no bytes", i);
            return E_INVALIDARG;
        }
    }
    return guarded(__func__, WSUStatus(E_FAIL), [&]() -> WSUStatus {
        OpenClipboardScope scope(clipboard_owner());
        if (!scope.open)
        {
            set_error(E_ACCESSDENIED, "wsu_clipboard_set: the clipboard is in use by another app");
            return E_ACCESSDENIED;
        }
        if (!EmptyClipboard()) throw hresult_error(HRESULT_FROM_WIN32(GetLastError()), L"EmptyClipboard failed");
        std::vector<std::string> done;
        bool keep_private = false;
        for (int32_t i = 0; i < count; ++i)
        {
            const std::string type = items[i].type;
            if (std::find(done.begin(), done.end(), type) != done.end()) continue;
            done.push_back(type);
            const auto bytes = items[i].bytes;
            const size_t length = items[i].length;
            if (type == text_type)
            {
                std::wstring text = widen(reinterpret_cast<const char *>(bytes), length);
                put(CF_UNICODETEXT, global_copy(text.c_str(), (text.size() + 1) * sizeof(wchar_t)));
            }
            else if (type == file_url_type)
            {
                // Newline-separated file URLs become a file drop list.
                std::wstring list;
                std::string urls(reinterpret_cast<const char *>(bytes), length);
                size_t start = 0;
                while (start <= urls.size())
                {
                    size_t end = urls.find('\n', start);
                    if (end == std::string::npos) end = urls.size();
                    std::string url = urls.substr(start, end - start);
                    while (!url.empty() && (url.back() == '\r' || url.back() == ' ')) url.pop_back();
                    if (!url.empty())
                    {
                        wchar_t path[MAX_PATH * 4];
                        DWORD path_length = static_cast<DWORD>(std::size(path));
                        if (FAILED(PathCreateFromUrlW(widen(url.c_str()).c_str(), path, &path_length, 0)))
                        {
                            set_error(E_INVALIDARG, "wsu_clipboard_set: \"%s\" is not a file URL", url.c_str());
                            return E_INVALIDARG;
                        }
                        list.append(path).push_back(L'\0');
                    }
                    start = end + 1;
                }
                list.push_back(L'\0');
                std::vector<uint8_t> drop(sizeof(DROPFILES) + list.size() * sizeof(wchar_t));
                auto header = reinterpret_cast<DROPFILES *>(drop.data());
                header->pFiles = sizeof(DROPFILES);
                header->fWide = TRUE;
                std::memcpy(drop.data() + sizeof(DROPFILES), list.data(), list.size() * sizeof(wchar_t));
                put(CF_HDROP, global_copy(drop.data(), drop.size()));
            }
            else if (type == png_type)
            {
                put(png_format(), global_copy(bytes, length));
                // Apps that read only bitmaps get one too.
                try
                {
                    put(CF_DIBV5, dib_from_png(bytes, length));
                }
                catch (...)
                {
                }
            }
            else
            {
                // The exact bytes, after their length.
                std::vector<uint8_t> block(sizeof(uint64_t) + length);
                const uint64_t size = length;
                std::memcpy(block.data(), &size, sizeof size);
                if (length) std::memcpy(block.data() + sizeof size, bytes, length);
                put(custom_format(type), global_copy(block.data(), block.size()));
                if (is_private_type(type)) keep_private = true;
            }
        }
        if (keep_private)
        {
            const DWORD no = 0;
            put(registered(L"ExcludeClipboardContentFromMonitorProcessing"), global_copy(&no, sizeof no));
            put(registered(L"CanIncludeInClipboardHistory"), global_copy(&no, sizeof no));
            put(registered(L"CanUploadToCloudClipboard"), global_copy(&no, sizeof no));
        }
        return 0;
    });
}

extern "C" WSU_API uint64_t wsu_clipboard_change_count(void)
{
    WSU_UI_THREAD();
    return GetClipboardSequenceNumber();
}

extern "C" WSU_API int32_t wsu_clipboard_type_count(void)
{
    WSU_UI_THREAD();
    return guarded(__func__, 0, [] { return static_cast<int32_t>(clipboard_types().size()); });
}

extern "C" WSU_API const char *wsu_clipboard_type(int32_t index)
{
    WSU_UI_THREAD();
    return guarded(__func__, static_cast<const char *>(nullptr), [&]() -> const char * {
        auto types = clipboard_types();
        if (index < 0 || index >= static_cast<int32_t>(types.size())) return nullptr;
        t_type = types[static_cast<size_t>(index)];
        return t_type.c_str();
    });
}

extern "C" WSU_API bool wsu_clipboard_has_type(const char *type_name)
{
    WSU_UI_THREAD();
    if (!type_name || !*type_name) return false;
    return guarded(__func__, false, [&] {
        const std::string type = type_name;
        // The transient and concealed markers are not types.
        if (is_private_type(type)) return false;
        if (type == text_type) return IsClipboardFormatAvailable(CF_UNICODETEXT) != 0;
        if (type == file_url_type) return IsClipboardFormatAvailable(CF_HDROP) != 0;
        if (type == png_type)
            return IsClipboardFormatAvailable(png_format()) || IsClipboardFormatAvailable(CF_DIBV5) ||
                   IsClipboardFormatAvailable(CF_DIB) || IsClipboardFormatAvailable(CF_BITMAP);
        if (type == html_type) return IsClipboardFormatAvailable(html_format()) != 0;
        if (type == rtf_type) return IsClipboardFormatAvailable(rtf_format()) != 0;
        return IsClipboardFormatAvailable(custom_format(type)) ||
               IsClipboardFormatAvailable(registered(widen(type_name).c_str()));
    });
}

extern "C" WSU_API WSUStatus wsu_clipboard_read(const char *type_name,
                                                void (*receive)(void *context, const uint8_t *bytes, size_t length),
                                                void *context)
{
    WSU_UI_THREAD();
    if (!type_name || !*type_name || !receive)
    {
        set_error(E_INVALIDARG, "wsu_clipboard_read: the type and receive must not be NULL");
        return E_INVALIDARG;
    }
    return guarded(__func__, WSUStatus(E_FAIL), [&]() -> WSUStatus {
        const std::string type = type_name;
        std::vector<uint8_t> bytes;
        bool found = false;
        {
            OpenClipboardScope scope(nullptr);
            if (!scope.open)
            {
                set_error(E_ACCESSDENIED, "wsu_clipboard_read: the clipboard is in use by another app");
                return E_ACCESSDENIED;
            }
            if (type == text_type)
            {
                if (HANDLE handle = GetClipboardData(CF_UNICODETEXT))
                {
                    auto raw = global_bytes(handle);
                    const auto text = reinterpret_cast<const wchar_t *>(raw.data());
                    const std::string utf8 = narrow(std::wstring_view(text, wcsnlen(text, raw.size() / sizeof(wchar_t))));
                    bytes.assign(utf8.begin(), utf8.end());
                    found = true;
                }
            }
            else if (type == file_url_type)
            {
                if (HANDLE handle = GetClipboardData(CF_HDROP))
                {
                    auto drop = static_cast<HDROP>(handle);
                    const UINT files = DragQueryFileW(drop, 0xFFFFFFFF, nullptr, 0);
                    std::string list;
                    for (UINT i = 0; i < files; ++i)
                    {
                        wchar_t path[MAX_PATH * 4];
                        if (!DragQueryFileW(drop, i, path, static_cast<UINT>(std::size(path)))) continue;
                        wchar_t url[MAX_PATH * 6];
                        DWORD length = static_cast<DWORD>(std::size(url));
                        if (FAILED(UrlCreateFromPathW(path, url, &length, 0))) continue;
                        if (!list.empty()) list.push_back('\n');
                        list += narrow(url);
                    }
                    bytes.assign(list.begin(), list.end());
                    found = true;
                }
            }
            else if (type == png_type)
            {
                if (HANDLE handle = GetClipboardData(png_format()))
                {
                    bytes = global_bytes(handle);
                    trim_png(bytes);
                    found = true;
                }
                else if (HANDLE bitmap = GetClipboardData(CF_BITMAP))
                {
                    bytes = png_from_bitmap(static_cast<HBITMAP>(bitmap));
                    found = true;
                }
            }
            else if (is_private_type(type))
            {
                // A marker carries no data, and is not a type to read.
            }
            else
            {
                UINT format = 0;
                if (type == html_type) format = html_format();
                else if (type == rtf_type) format = rtf_format();
                if (format)
                {
                    if (HANDLE handle = GetClipboardData(format))
                    {
                        bytes = global_bytes(handle);
                        // Text formats end at their terminating NUL.
                        auto end = std::find(bytes.begin(), bytes.end(), 0);
                        bytes.erase(end, bytes.end());
                        found = true;
                    }
                }
                else if (HANDLE handle = GetClipboardData(custom_format(type)))
                {
                    auto raw = global_bytes(handle);
                    uint64_t size = 0;
                    if (raw.size() >= sizeof size)
                    {
                        std::memcpy(&size, raw.data(), sizeof size);
                        size = std::min<uint64_t>(size, raw.size() - sizeof size);
                        bytes.assign(raw.begin() + sizeof size, raw.begin() + sizeof size + static_cast<size_t>(size));
                    }
                    found = true;
                }
                else if (HANDLE other = GetClipboardData(registered(widen(type_name).c_str())))
                {
                    // Another app's format of that name, as it is.
                    bytes = global_bytes(other);
                    found = true;
                }
            }
        }
        // The clipboard is closed before the shim sees the bytes.
        static const uint8_t nothing = 0;
        if (found) receive(context, bytes.empty() ? &nothing : bytes.data(), bytes.size());
        else receive(context, nullptr, 0);
        return 0;
    });
}
