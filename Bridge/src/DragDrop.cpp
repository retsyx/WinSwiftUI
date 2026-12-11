// DragDrop.cpp: drop targets, drags into and out of the app.
//
// A drop target is an element with drop callbacks. WinUI raises its drag
// events on the window's root, which accepts drops everywhere; the bridge
// finds the target with the headless platform's hit testing among elements
// with drop callbacks, and calls them in the headless platform's order
// (Sources/WSUPlatform/Headless/HeadlessPresentations.swift, HeadlessDragSession):
// a new target is entered, the old one exited, the same one updated; the
// operation is what the target returned, limited to the allowed ones; a drop
// with an operation calls `dropped`, otherwise the target is exited; then
// every element entered during the drag hears `ended`, in the order first
// entered, and a drag the app started hears its completion.
//
// A drag from another app offers its data through WinUI's DataPackageView,
// which reads asynchronously: types are known at once, and the data is read
// in full when the drag comes in, under a deferral of WinUI's drag event,
// before any target hears `entered`, so that targets decide by the data as
// AppKit's do (version 10). A drag the app
// starts (wsu_drag_begin) is an OLE drag of a shell data object holding the
// items in the formats the clipboard uses (Clipboard.cpp); over the app's
// own windows its items are read straight from memory. Its file promises
// are written when it is released over another app's target, before the
// drop is made (FilePromises.cpp).
#include "pch.h"
#include "Internal.h"

#include <winrt/Windows.ApplicationModel.DataTransfer.h>
#include <winrt/Windows.Storage.h>
#include <shcore.h>

using namespace winrt;

namespace wsu {

namespace {

namespace wadt = winrt::Windows::ApplicationModel::DataTransfer;
namespace wss = winrt::Windows::Storage::Streams;

constexpr const char *text_type = "public.utf8-plain-text";
constexpr const char *file_url_type = "public.file-url";
constexpr const char *png_type = "public.png";
constexpr const char *html_type = "public.html";
constexpr const char *rtf_type = "public.rtf";
constexpr const char *url_type = "public.url";

} // namespace

struct DragSession : Object
{
    static constexpr ObjectType object_type = ObjectType::DragSession;
    DragSession() : Object(ObjectType::DragSession) {}

    /// The types offered, in order, without repeats.
    std::vector<std::string> types;
    /// The data read so far, by type. A drag the app started has all of it.
    std::map<std::string, std::vector<uint8_t>> data;
    uint32_t allowed = 0;
    /// Another app's data, read when the drag comes in.
    wadt::DataPackageView view{nullptr};
    /// That data is being read, or has been read in full.
    bool loading = false;
    bool loaded = false;
    /// Where the drag is while its data is read: its first target hears
    /// `entered` there once the data is in.
    Ref<Window> pending_window;
    WSUPoint pending_point{};
    /// The drag left the window it was over and has come into none since.
    bool outside = false;

    // Where it is.
    Ref<Window> window;
    Ref<Element> target;
    uint32_t operation = 0;
    std::vector<Ref<Element>> visited;
    bool finished = false;

    // A drag the app started.
    Ref<Element> source;
    void (*completed)(void *, uint32_t) = nullptr;
    void *context = nullptr;
    /// Moved and dropped by `wsu_testing_drag` instead of the system.
    bool virtual_drag = false;
    /// The paths of the items' file URLs, and the file promises.
    std::vector<std::wstring> item_files;
    std::shared_ptr<FilePromises> promises;
};

namespace {

// MARK: Finding the target

/// The drop target under `point`: the hit test of Input.cpp (the headless
/// platform's, with the press hit test's rules), among elements with drop
/// callbacks (note 131).
Element *drop_target_at(Window *window, WSUPoint point)
{
    return window_hit_test(window, point, HitTest::Drop);
}

// MARK: Routing

WSUDragSession handle_of(DragSession *session)
{
    return to_handle<WSUDragSession>(session);
}

void exit_target(DragSession *session)
{
    Ref<Element> target = session->target;
    session->target = Ref<Element>();
    session->operation = 0;
    if (target && target->has_drop && target->drop.exited) target->drop.exited(target->drop.context, handle_of(session));
}

/// The drag is at `point` in `window`: the target under it is entered,
/// updated, or exited for another. Returns the operation.
uint32_t drag_move(DragSession *session, Window *window, WSUPoint point)
{
    Ref<DragSession> keep(session);
    if (session->window.get() != window)
    {
        if (session->target) exit_target(session);
        session->window = Ref<Window>(window);
    }
    Element *next = drop_target_at(window, point);
    if (next != session->target.get())
    {
        if (session->target) exit_target(session);
        if (!next) return 0;
        session->target = Ref<Element>(next);
        bool seen = false;
        for (auto const &element : session->visited) seen = seen || element.get() == next;
        if (!seen) session->visited.emplace_back(next);
        uint32_t operation = 0;
        if (next->drop.entered)
            operation = next->drop.entered(next->drop.context, handle_of(session), element_from_window(next, point),
                                           session->allowed);
        // A target that went away in its own callback is not kept.
        if (session->target.get() == next) session->operation = operation & session->allowed;
        return session->operation;
    }
    if (next && next->drop.updated)
    {
        const uint32_t operation = next->drop.updated(next->drop.context, handle_of(session),
                                                      element_from_window(next, point), session->allowed);
        session->operation = operation & session->allowed;
    }
    return session->operation;
}

/// Every element entered hears `ended`; a drag the app started reports what
/// was performed.
void drag_finish(DragSession *session, uint32_t performed)
{
    if (session->finished) return;
    Ref<DragSession> keep(session);
    session->finished = true;
    session->target = Ref<Element>();
    auto visited = std::move(session->visited);
    for (auto const &element : visited)
        if (element->has_drop && element->drop.ended) element->drop.ended(element->drop.context);
    if (session->promises) promises_drag_ended(session->promises);
    if (session->completed) session->completed(session->context, performed);
}

/// Drops on the current target. Returns the operation performed.
uint32_t drag_drop(DragSession *session, WSUPoint point)
{
    Ref<DragSession> keep(session);
    uint32_t performed = 0;
    if (Element *target = session->target.get())
    {
        Ref<Element> hold(target);
        if (session->operation && target->drop.dropped)
        {
            const bool accepted = target->drop.dropped(target->drop.context, handle_of(session),
                                                       element_from_window(target, point), session->operation);
            performed = accepted ? session->operation : 0;
        }
        else
        {
            exit_target(session);
        }
    }
    return performed;
}

// MARK: Data from WinUI

uint32_t from_package_operation(wadt::DataPackageOperation operation)
{
    using O = wadt::DataPackageOperation;
    uint32_t result = 0;
    if ((operation & O::Copy) == O::Copy) result |= WSUDragOperationCopy;
    if ((operation & O::Move) == O::Move) result |= WSUDragOperationMove;
    if ((operation & O::Link) == O::Link) result |= WSUDragOperationLink;
    return result;
}

wadt::DataPackageOperation to_package_operation(uint32_t operation)
{
    using O = wadt::DataPackageOperation;
    O result = O::None;
    if (operation & WSUDragOperationCopy) result |= O::Copy;
    if (operation & WSUDragOperationMove) result |= O::Move;
    if (operation & WSUDragOperationLink) result |= O::Link;
    return result;
}

/// The type a format of a DataPackageView stands for, or "".
std::string type_of_format(hstring const &format)
{
    if (format == wadt::StandardDataFormats::Text()) return text_type;
    if (format == wadt::StandardDataFormats::StorageItems()) return file_url_type;
    if (format == wadt::StandardDataFormats::Bitmap()) return png_type;
    if (format == wadt::StandardDataFormats::Html()) return html_type;
    if (format == wadt::StandardDataFormats::Rtf()) return rtf_type;
    if (format == wadt::StandardDataFormats::WebLink() || format == wadt::StandardDataFormats::Uri()) return url_type;
    std::wstring name(format);
    if (name == L"PNG") return png_type;
    return narrow(name);
}

std::vector<std::string> types_of(wadt::DataPackageView const &view)
{
    std::vector<std::string> types;
    for (auto const &format : view.AvailableFormats())
    {
        auto type = type_of_format(format);
        if (!type.empty() && std::find(types.begin(), types.end(), type) == types.end()) types.push_back(type);
    }
    return types;
}

std::vector<uint8_t> bytes_of(std::string const &text)
{
    return std::vector<uint8_t>(text.begin(), text.end());
}

wf::IAsyncOperation<wss::IBuffer> read_stream(wss::IRandomAccessStream stream)
{
    wss::Buffer buffer(static_cast<uint32_t>(stream.Size()));
    co_return co_await stream.ReadAsync(buffer, buffer.Capacity(), wss::InputStreamOptions::None);
}

std::vector<uint8_t> buffer_bytes(wss::IBuffer const &buffer)
{
    return std::vector<uint8_t>(buffer.data(), buffer.data() + buffer.Length());
}

/// PNG data from any image data WIC decodes.
std::vector<uint8_t> as_png(std::vector<uint8_t> const &bytes)
{
    static const uint8_t signature[] = {0x89, 'P', 'N', 'G'};
    if (bytes.size() >= 4 && std::equal(std::begin(signature), std::end(signature), bytes.begin())) return bytes;
    std::vector<uint8_t> png;
    WSUImage image = wsu_image_create_encoded(bytes.data(), bytes.size(), 1);
    if (!image) return png;
    wsu_image_encode(image, png_type, 1,
                     [](void *c, const uint8_t *b, size_t n) { static_cast<std::vector<uint8_t> *>(c)->assign(b, b + n); },
                     &png);
    wsu_release(image);
    return png;
}

/// Reads everything another app's drag offers, before it is dropped.
wf::IAsyncAction load_view(Ref<DragSession> session)
{
    auto view = session->view;
    if (!view) co_return;
    for (auto const &format : view.AvailableFormats())
    {
        const std::string type = type_of_format(format);
        if (type.empty() || session->data.count(type)) continue;
        try
        {
            if (format == wadt::StandardDataFormats::Text())
            {
                auto text = co_await view.GetTextAsync();
                session->data[type] = bytes_of(narrow(text));
            }
            else if (format == wadt::StandardDataFormats::StorageItems())
            {
                auto items = co_await view.GetStorageItemsAsync();
                std::string list;
                for (auto const &item : items)
                {
                    wchar_t url[MAX_PATH * 6];
                    DWORD length = static_cast<DWORD>(std::size(url));
                    if (FAILED(UrlCreateFromPathW(item.Path().c_str(), url, &length, 0))) continue;
                    if (!list.empty()) list.push_back('\n');
                    list += narrow(url);
                }
                session->data[type] = bytes_of(list);
            }
            else if (format == wadt::StandardDataFormats::Bitmap())
            {
                auto reference = co_await view.GetBitmapAsync();
                auto stream = co_await reference.OpenReadAsync();
                auto buffer = co_await read_stream(stream);
                auto png = as_png(buffer_bytes(buffer));
                if (!png.empty()) session->data[type] = std::move(png);
            }
            else if (format == wadt::StandardDataFormats::Html())
            {
                session->data[type] = bytes_of(html_from_cf_html(narrow(co_await view.GetHtmlFormatAsync())));
            }
            else if (format == wadt::StandardDataFormats::Rtf())
            {
                session->data[type] = bytes_of(narrow(co_await view.GetRtfAsync()));
            }
            else if (format == wadt::StandardDataFormats::WebLink())
            {
                session->data[type] = bytes_of(narrow((co_await view.GetWebLinkAsync()).AbsoluteUri()));
            }
            else if (format == wadt::StandardDataFormats::Uri())
            {
                session->data[type] = bytes_of(narrow((co_await view.GetUriAsync()).AbsoluteUri()));
            }
            else
            {
                auto value = co_await view.GetDataAsync(format);
                std::vector<uint8_t> bytes;
                if (auto stream = value.try_as<wss::IRandomAccessStream>()) bytes = buffer_bytes(co_await read_stream(stream));
                else if (auto buffer = value.try_as<wss::IBuffer>()) bytes = buffer_bytes(buffer);
                else if (auto text = value.try_as<hstring>()) bytes = bytes_of(narrow(*text));
                if (type == png_type) bytes = as_png(bytes);
                session->data[type] = std::move(bytes);
            }
        }
        catch (...)
        {
            report_exception("reading dragged data");
        }
    }
}

/// Another app's drag has come in: its data is read in full, then the drag
/// moves to where it is by then, and `done` hears the operation. A drag that
/// has left or ended meanwhile moves nowhere.
fire_and_forget load_then_move(Ref<DragSession> session, std::function<void(uint32_t)> done)
{
    session->loading = true;
    try
    {
        co_await load_view(session);
    }
    catch (...)
    {
        report_exception("reading dragged data");
    }
    session->loading = false;
    session->loaded = true;
    uint32_t operation = 0;
    Ref<Window> window = session->pending_window;
    if (!session->finished && !session->outside && window && !window->closed)
        operation = drag_move(session.get(), window.get(), session->pending_point);
    try
    {
        if (done) done(operation);
    }
    catch (...)
    {
        report_exception("drag over");
    }
}

/// Whether another app's drag must have its data read before it moves: then
/// it is noted to be at `point` and false is returned, and while the data is
/// read, its targets hear nothing.
bool moves_now(DragSession *session, Window *window, WSUPoint point)
{
    if (!session->view || session->loaded) return true;
    session->pending_window = Ref<Window>(window);
    session->pending_point = point;
    return false;
}

// MARK: Sessions

/// The drag the app started, while it lasts.
Ref<DragSession> &g_outgoing = *new Ref<DragSession>();
/// A drag from another app over the app's windows.
Ref<DragSession> &g_incoming = *new Ref<DragSession>();
/// The next wsu_drag_begin makes a drag the tests move (wsu_testing_drag).
bool g_virtual_next = false;

DragSession *session_for(wadt::DataPackageView const &view)
{
    if (g_outgoing && !g_outgoing->virtual_drag) return g_outgoing.get();
    if (!g_incoming || g_incoming->finished)
    {
        auto session = new DragSession();
        session->view = view;
        session->types = types_of(view);
        g_incoming = Ref<DragSession>(session);
        session->release();
    }
    return g_incoming.get();
}

Window *window_of_root(HostPanel *root)
{
    Element *element = root->element;
    return element && element->window && !element->window->closed ? element->window : nullptr;
}

WSUPoint position(Window *window, mux::DragEventArgs const &args)
{
    auto p = args.GetPosition(window->root->host);
    return {p.X, p.Y};
}

fire_and_forget dropped_from_winui(Ref<DragSession> session, Ref<Window> window, mux::DragEventArgs args)
{
    auto deferral = args.GetDeferral();
    const WSUPoint point = position(window.get(), args);
    uint32_t performed = 0;
    try
    {
        // Another app's data is read in full first.
        if (session->view && !session->finished) co_await load_view(session);
        if (!session->finished && !window->closed)
        {
            drag_move(session.get(), window.get(), point);
            performed = drag_drop(session.get(), point);
        }
    }
    catch (...)
    {
        report_exception("dropping");
    }
    args.AcceptedOperation(to_package_operation(performed));
    deferral.Complete();
    // A drag from another app ends here; the app's own ends when its system
    // drag returns.
    if (session.get() != g_outgoing.get()) drag_finish(session.get(), performed);
}

} // namespace

void drop_install(Window *window)
{
    auto root = window->root->host;
    HostPanel *self = window->root->impl.get();
    root.AllowDrop(true);
    auto over = [self](wf::IInspectable const &, mux::DragEventArgs const &args) {
        Window *w = window_of_root(self);
        if (!w) return;
        guarded_void("drag over", [&] {
            DragSession *session = session_for(args.DataView());
            session->allowed = from_package_operation(args.AllowedOperations());
            session->outside = false;
            args.Handled(true);
            const WSUPoint point = position(w, args);
            if (!moves_now(session, w, point))
            {
                if (session->loading)
                {
                    args.AcceptedOperation(to_package_operation(session->operation));
                    return;
                }
                // WinUI waits for the answer while the data is read.
                load_then_move(Ref<DragSession>(session), [args, deferral = args.GetDeferral()](uint32_t operation) {
                    args.AcceptedOperation(to_package_operation(operation));
                    deferral.Complete();
                });
                return;
            }
            args.AcceptedOperation(to_package_operation(drag_move(session, w, point)));
        });
    };
    root.DragEnter(over);
    root.DragOver(over);
    root.DragLeave([self](wf::IInspectable const &, mux::DragEventArgs const &) {
        Window *w = window_of_root(self);
        guarded_void("drag leave", [&] {
            DragSession *session = g_outgoing && !g_outgoing->virtual_drag ? g_outgoing.get() : g_incoming.get();
            if (!session) return;
            // A drag whose data is still being read is over no window yet.
            Window *current = session->window ? session->window.get() : session->pending_window.get();
            if (current != w) return;
            session->outside = true;
            exit_target(session);
            if (session != g_incoming.get()) return;
            // Another app's drag left: unless it comes into another of the
            // app's windows at once, it is over as far as the app knows.
            post_to_ui([leaving = Ref<DragSession>(session)] {
                if (!leaving->finished && leaving->outside && !leaving->target) drag_finish(leaving.get(), 0);
            });
        });
    });
    root.Drop([self](wf::IInspectable const &, mux::DragEventArgs const &args) {
        Window *w = window_of_root(self);
        if (!w) return;
        guarded_void("drop", [&] {
            DragSession *session = session_for(args.DataView());
            args.Handled(true);
            dropped_from_winui(Ref<DragSession>(session), Ref<Window>(w), args);
        });
    });
}

namespace {

// MARK: Dragging out

/// The paths of newline-separated file URLs.
std::vector<std::wstring> paths_of_file_urls(std::vector<uint8_t> const &bytes)
{
    std::vector<std::wstring> paths;
    std::string urls(bytes.begin(), bytes.end());
    size_t start = 0;
    while (start <= urls.size())
    {
        size_t end = urls.find('\n', start);
        if (end == std::string::npos) end = urls.size();
        std::string url = urls.substr(start, end - start);
        while (!url.empty() && (url.back() == '\r' || url.back() == ' ')) url.pop_back();
        wchar_t path[MAX_PATH * 4];
        DWORD length = static_cast<DWORD>(std::size(path));
        if (!url.empty() && SUCCEEDED(PathCreateFromUrlW(widen(url.c_str()).c_str(), path, &length, 0))) paths.push_back(path);
        start = end + 1;
    }
    return paths;
}

/// Puts a copy of the bytes in the data object as `format`, replacing what
/// it held in that format.
void put_data(IDataObject *object, CLIPFORMAT format, const void *bytes, size_t length)
{
    HGLOBAL memory = GlobalAlloc(GMEM_MOVEABLE, std::max<size_t>(length, 1));
    if (!memory) throw std::bad_alloc();
    if (length) std::memcpy(GlobalLock(memory), bytes, length), GlobalUnlock(memory);
    FORMATETC format_etc{format, nullptr, DVASPECT_CONTENT, -1, TYMED_HGLOBAL};
    STGMEDIUM medium{};
    medium.tymed = TYMED_HGLOBAL;
    medium.hGlobal = memory;
    if (FAILED(object->SetData(&format_etc, &medium, TRUE))) GlobalFree(memory);
}

/// The files as a file drop list (CF_HDROP).
void put_files(IDataObject *object, std::vector<std::wstring> const &paths)
{
    std::wstring list;
    for (auto const &path : paths) list.append(path).push_back(L'\0');
    list.push_back(L'\0');
    std::vector<uint8_t> drop(sizeof(DROPFILES) + list.size() * sizeof(wchar_t));
    auto header = reinterpret_cast<DROPFILES *>(drop.data());
    header->pFiles = sizeof(DROPFILES);
    header->fWide = TRUE;
    std::memcpy(drop.data() + sizeof(DROPFILES), list.data(), list.size() * sizeof(wchar_t));
    put_data(object, CF_HDROP, drop.data(), drop.size());
}

/// The data object of a drag the app starts: a shell data object, so that
/// the system's drag image helper can store its image in it too. Its file
/// drop list holds the items' files and the promised ones, which are not
/// written yet.
com_ptr<IDataObject> make_data_object(DragSession const &session)
{
    com_ptr<IDataObject> object;
    check_hresult(SHCreateDataObject(nullptr, 0, nullptr, nullptr, IID_PPV_ARGS(object.put())));
    auto put = [&](CLIPFORMAT format, const void *bytes, size_t length) { put_data(object.get(), format, bytes, length); };
    for (auto const &[type, bytes] : session.data)
    {
        if (type == text_type)
        {
            std::wstring text = widen(reinterpret_cast<const char *>(bytes.data()), bytes.size());
            put(CF_UNICODETEXT, text.c_str(), (text.size() + 1) * sizeof(wchar_t));
        }
        else if (type == file_url_type)
        {
            // Below, with the promised files.
        }
        else if (type == png_type)
        {
            put(static_cast<CLIPFORMAT>(RegisterClipboardFormatW(L"PNG")), bytes.data(), bytes.size());
        }
        else if (type == html_type || type == rtf_type)
        {
            // Text formats, with the NUL that ends them.
            std::string text(bytes.begin(), bytes.end());
            if (type == html_type) text = cf_html_from_html(text);
            const wchar_t *name = type == html_type ? L"HTML Format" : L"Rich Text Format";
            put(static_cast<CLIPFORMAT>(RegisterClipboardFormatW(name)), text.c_str(), text.size() + 1);
        }
        else
        {
            // The exact bytes, under the type's own name.
            put(static_cast<CLIPFORMAT>(RegisterClipboardFormatW(widen(type.c_str()).c_str())), bytes.data(), bytes.size());
        }
    }
    auto files = session.item_files;
    if (session.promises)
    {
        auto const &promised = promises_paths(*session.promises);
        files.insert(files.end(), promised.begin(), promised.end());
        // File Explorer copies unless the user asks for a move.
        const DWORD copy = DROPEFFECT_COPY;
        put(static_cast<CLIPFORMAT>(RegisterClipboardFormatW(CFSTR_PREFERREDDROPEFFECT)), &copy, sizeof copy);
    }
    if (!files.empty() || session.data.count(file_url_type)) put_files(object.get(), files);
    return object;
}

/// The button was released, over another app's target that takes the drag
/// (`foreign`) or not. Over such a target the promised files are written
/// first: until every promise is done the drag goes on (S_OK); then the
/// drop is made, with the files written in the file drop list, or the drag
/// is cancelled when none was. Otherwise the drop is made at once.
HRESULT release_drag(DragSession *session, IDataObject *object, bool foreign)
{
    auto const &promises = session->promises;
    if (!promises || (!foreign && !promises_started(*promises))) return DRAGDROP_S_DROP;
    std::vector<std::wstring> written;
    switch (promises_release(promises, written))
    {
    case PromisesState::Waiting:
        return S_OK;
    case PromisesState::NothingWritten:
        return DRAGDROP_S_CANCEL;
    case PromisesState::Written:
        break;
    }
    auto files = session->item_files;
    files.insert(files.end(), written.begin(), written.end());
    put_files(object, files);
    return DRAGDROP_S_DROP;
}

/// Whether the pointer is over one of the app's own windows.
bool pointer_over_app()
{
    POINT point;
    if (!GetCursorPos(&point)) return false;
    HWND window = WindowFromPoint(point);
    DWORD process = 0;
    if (window) GetWindowThreadProcessId(window, &process);
    return process == GetCurrentProcessId();
}

struct DropSource : implements<DropSource, ::IDropSource>
{
    DropSource(Ref<DragSession> session, com_ptr<IDataObject> object) : session(std::move(session)), object(std::move(object)) {}

    HRESULT __stdcall QueryContinueDrag(BOOL escape, DWORD keys) override
    {
        if (escape) return DRAGDROP_S_CANCEL;
        // Once released, the drag waits for the promised files, whatever
        // the buttons do meanwhile.
        if (!released && (keys & (MK_LBUTTON | MK_RBUTTON | MK_MBUTTON))) return S_OK;
        released = true;
        return guarded("releasing a drag", HRESULT(DRAGDROP_S_CANCEL), [&] {
            const bool foreign = (effect & (DROPEFFECT_COPY | DROPEFFECT_MOVE | DROPEFFECT_LINK)) && !pointer_over_app();
            return release_drag(session.get(), object.get(), foreign);
        });
    }
    HRESULT __stdcall GiveFeedback(DWORD feedback) override
    {
        effect = feedback;
        return DRAGDROP_S_USEDEFAULTCURSORS;
    }

    Ref<DragSession> session;
    com_ptr<IDataObject> object;
    /// What the target under the pointer would do.
    DWORD effect = DROPEFFECT_NONE;
    bool released = false;
};

DWORD effects_of(uint32_t operations)
{
    DWORD effects = DROPEFFECT_NONE;
    if (operations & WSUDragOperationCopy) effects |= DROPEFFECT_COPY;
    if (operations & WSUDragOperationMove) effects |= DROPEFFECT_MOVE;
    if (operations & WSUDragOperationLink) effects |= DROPEFFECT_LINK;
    return effects;
}

/// The operation a target performed, by the effect it reported.
uint32_t operation_of(DWORD effect)
{
    if (effect & DROPEFFECT_MOVE) return WSUDragOperationMove;
    if (effect & DROPEFFECT_COPY) return WSUDragOperationCopy;
    if (effect & DROPEFFECT_LINK) return WSUDragOperationLink;
    return 0;
}

/// The drag image, from the preview: premultiplied BGRA at the system's scale.
void set_drag_image(IDataObject *object, Image *preview)
{
    if (!preview) return;
    com_ptr<IDragSourceHelper> helper;
    if (FAILED(CoCreateInstance(CLSID_DragDropHelper, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(helper.put())))) return;
    const double scale = GetDpiForSystem() / 96.0;
    const int32_t width = std::max(1, static_cast<int32_t>(std::lround(preview->width / preview->scale * scale)));
    const int32_t height = std::max(1, static_cast<int32_t>(std::lround(preview->height / preview->scale * scale)));
    auto pixels = image_pixels_at(*preview, width, height);
    BITMAPINFO info{};
    info.bmiHeader.biSize = sizeof info.bmiHeader;
    info.bmiHeader.biWidth = width;
    info.bmiHeader.biHeight = -height;
    info.bmiHeader.biPlanes = 1;
    info.bmiHeader.biBitCount = 32;
    void *bits = nullptr;
    HBITMAP bitmap = CreateDIBSection(nullptr, &info, DIB_RGB_COLORS, &bits, nullptr, 0);
    if (!bitmap) return;
    std::memcpy(bits, pixels.data(), pixels.size());
    SHDRAGIMAGE image{};
    image.sizeDragImage = {width, height};
    image.ptOffset = {width / 2, height / 2};
    image.hbmpDragImage = bitmap;
    image.crColorKey = CLR_NONE;
    // The helper owns the bitmap once it accepts it.
    if (FAILED(helper->InitializeFromBitmap(&image, object))) DeleteObject(bitmap);
}

bool button_held()
{
    return GetAsyncKeyState(VK_LBUTTON) < 0 || GetAsyncKeyState(VK_RBUTTON) < 0 || GetAsyncKeyState(VK_MBUTTON) < 0;
}

void run_system_drag(Ref<DragSession> session, Ref<Image> preview)
{
    uint32_t performed = 0;
    try
    {
        // The press may have ended before the drag could start.
        if (button_held())
        {
            OleInitialize(nullptr);
            auto object = make_data_object(*session.get());
            set_drag_image(object.get(), preview.get());
            DWORD effect = DROPEFFECT_NONE;
            // The system's drag loop; it runs the app's messages meanwhile.
            const HRESULT result = DoDragDrop(object.get(), make<DropSource>(session, object).as<::IDropSource>().get(),
                                              effects_of(session->allowed), &effect);
            if (result == DRAGDROP_S_DROP) performed = operation_of(effect);
        }
    }
    catch (...)
    {
        report_exception("wsu_drag_begin");
    }
    if (session->target) exit_target(session.get());
    if (g_outgoing.get() == session.get()) g_outgoing = Ref<DragSession>();
    drag_finish(session.get(), performed & session->allowed);
}

/// A stream over a copy of the bytes, made at once: the UI thread must not
/// wait on an asynchronous write.
wss::IRandomAccessStream memory_stream(const uint8_t *bytes, size_t length)
{
    com_ptr<IStream> stream;
    stream.attach(SHCreateMemStream(bytes, static_cast<UINT>(length)));
    if (!stream) throw std::bad_alloc();
    wss::IRandomAccessStream result{nullptr};
    check_hresult(CreateRandomAccessStreamOverStream(stream.get(), BSOS_DEFAULT, guid_of<wss::IRandomAccessStream>(),
                                                     put_abi(result)));
    return result;
}

DragSession *checked_session(WSUDragSession handle, const char *function)
{
    return from_handle<DragSession>(handle, function);
}

/// What a released drag over another app's target does next, as the
/// system's drag loop would: wait for the promised files, then drop or leave.
void drop_outside_released(Ref<DragSession> session, com_ptr<IDataObject> object, com_ptr<IDropTarget> target,
                           DWORD effect)
{
    if (session->finished)
    {
        // Cancelled while the files were written.
        target->DragLeave();
        return;
    }
    const HRESULT released = release_drag(session.get(), object.get(), effect != DROPEFFECT_NONE);
    if (released == S_OK)
    {
        promises_on_written(*session->promises, [session, object, target, effect] {
            guarded_void("wsu_testing_drop_outside", [&] { drop_outside_released(session, object, target, effect); });
        });
        return;
    }
    DWORD performed = DROPEFFECT_NONE;
    if (released == DRAGDROP_S_DROP && effect != DROPEFFECT_NONE)
    {
        performed = effects_of(session->allowed);
        if (FAILED(target->Drop(object.get(), 0, POINTL{}, &performed))) performed = DROPEFFECT_NONE;
    }
    else
    {
        target->DragLeave();
    }
    if (g_outgoing.get() == session.get()) g_outgoing = Ref<DragSession>();
    drag_finish(session.get(), operation_of(performed) & session->allowed);
}

} // namespace

} // namespace wsu

using namespace wsu;

// MARK: Drag sessions

extern "C" WSU_API int32_t wsu_drag_type_count(WSUDragSession handle)
{
    WSU_UI_THREAD();
    auto session = checked_session(handle, __func__);
    return session ? static_cast<int32_t>(session->types.size()) : 0;
}

extern "C" WSU_API const char *wsu_drag_type(WSUDragSession handle, int32_t index)
{
    WSU_UI_THREAD();
    auto session = checked_session(handle, __func__);
    if (!session || index < 0 || index >= static_cast<int32_t>(session->types.size())) return nullptr;
    return session->types[static_cast<size_t>(index)].c_str();
}

extern "C" WSU_API WSUStatus wsu_drag_read(WSUDragSession handle, const char *type,
                                           void (*receive)(void *context, const uint8_t *bytes, size_t length), void *context)
{
    WSU_UI_THREAD();
    auto session = checked_session(handle, __func__);
    if (!session) return E_INVALIDARG;
    if (!type || !*type || !receive)
    {
        set_error(E_INVALIDARG, "wsu_drag_read: the type and receive must not be NULL");
        return E_INVALIDARG;
    }
    return guarded(__func__, WSUStatus(E_FAIL), [&]() -> WSUStatus {
        auto found = session->data.find(type);
        if (found != session->data.end())
        {
            static const uint8_t nothing = 0;
            receive(context, found->second.empty() ? &nothing : found->second.data(), found->second.size());
            return 0;
        }
        if (std::find(session->types.begin(), session->types.end(), type) != session->types.end())
        {
            set_error(E_NOT_VALID_STATE, "wsu_drag_read: another app's %s data could not be read", type);
            return E_NOT_VALID_STATE;
        }
        receive(context, nullptr, 0);
        return 0;
    });
}

extern "C" WSU_API void wsu_element_set_drop_callbacks(WSUElement handle, const WSUDropCallbacks *callbacks)
{
    WSU_UI_THREAD();
    auto element = from_handle<Element>(handle, __func__);
    if (!element) return;
    element->has_drop = callbacks != nullptr;
    element->drop = callbacks ? *callbacks : WSUDropCallbacks{};
}

extern "C" WSU_API WSUStatus wsu_drag_begin(WSUElement source_handle, const WSUDataItem *items, int32_t count,
                                            const WSUFilePromises *promises, WSUImage preview_handle, uint32_t allowed,
                                            void (*completed)(void *context, uint32_t operation), void *context)
{
    WSU_UI_THREAD();
    auto source = from_handle<Element>(source_handle, __func__);
    if (!source) return E_INVALIDARG;
    Image *preview = nullptr;
    if (preview_handle)
    {
        preview = from_handle<Image>(preview_handle, __func__);
        if (!preview) return E_INVALIDARG;
    }
    const bool promising = promises && promises->count > 0;
    if ((count > 0 && !items) || (count <= 0 && !promising) ||
        !(allowed & (WSUDragOperationCopy | WSUDragOperationMove | WSUDragOperationLink)))
    {
        set_error(E_INVALIDARG, "wsu_drag_begin: a drag needs items or promises, and an allowed operation");
        return E_INVALIDARG;
    }
    for (int32_t i = 0; i < count; ++i)
    {
        if (!items[i].type || !*items[i].type || (items[i].length && !items[i].bytes))
        {
            set_error(E_INVALIDARG, "wsu_drag_begin: item %d has no type or no bytes", i);
            return E_INVALIDARG;
        }
    }
    if (promising)
    {
        if (!promises->names || !promises->write)
        {
            set_error(E_INVALIDARG, "wsu_drag_begin: the promises have no names or no write");
            return E_INVALIDARG;
        }
        for (int32_t i = 0; i < promises->count; ++i)
        {
            if (!promises->names[i])
            {
                set_error(E_INVALIDARG, "wsu_drag_begin: promise %d has no name", i);
                return E_INVALIDARG;
            }
        }
    }
    Window *window = element_window(source);
    if (!window || window->closed || window->minimized || !IsWindowVisible(window->hwnd))
    {
        set_error(E_NOT_VALID_STATE, "wsu_drag_begin: the element is in no visible window");
        return E_NOT_VALID_STATE;
    }
    if (g_outgoing)
    {
        set_error(E_NOT_VALID_STATE, "wsu_drag_begin: another drag is in progress");
        return E_NOT_VALID_STATE;
    }
    const bool virtual_drag = g_virtual_next;
    if (!virtual_drag && !button_held())
    {
        // Without a button held the system would drop at once, wherever the
        // pointer is.
        set_error(E_NOT_VALID_STATE, "wsu_drag_begin: no pointer button is held");
        return E_NOT_VALID_STATE;
    }
    return guarded(__func__, WSUStatus(E_FAIL), [&]() -> WSUStatus {
        g_virtual_next = false;
        auto session = new DragSession();
        Ref<DragSession> keep(session);
        session->release();
        for (int32_t i = 0; i < count; ++i)
        {
            std::string type = items[i].type;
            if (std::find(session->types.begin(), session->types.end(), type) != session->types.end()) continue;
            session->types.push_back(type);
            session->data[type] = std::vector<uint8_t>(items[i].bytes, items[i].bytes + items[i].length);
        }
        if (auto files = session->data.find(file_url_type); files != session->data.end())
            session->item_files = paths_of_file_urls(files->second);
        if (promising) session->promises = promises_make(*promises);
        session->allowed = allowed & (WSUDragOperationCopy | WSUDragOperationMove | WSUDragOperationLink);
        session->source = Ref<Element>(source);
        session->completed = completed;
        session->context = context;
        session->window = Ref<Window>(window);
        session->virtual_drag = virtual_drag;
        g_outgoing = keep;
        // The drag owns the pointer: the press is cancelled, after the
        // callback that started the drag returns.
        input_drag_started(source);
        if (!virtual_drag) post_to_ui([keep, preview = Ref<Image>(preview)] { run_system_drag(keep, preview); });
        return 0;
    });
}

// MARK: Testing

/// Not part of the interface. Drags as a user would, over the app's own
/// windows, without the system's drag loop (which follows the real pointer):
///   0  another app's drag of `items` comes into `window` at `point`; its
///      data is offered through a WinRT DataPackage, as WinUI offers it, and
///      read in full first, so its target hears `entered` on a later turn
///   1  the drag moves to `point` in `window`; returns the operation
///   2  it moves to `point` and is dropped there (another app's data is read
///      first, so the drop completes on a later turn); as the system's drag
///      does, it drops only where its target's last answer was an operation,
///      and elsewhere the target is exited and nothing is dropped
///   3  it is cancelled (Escape)
///   4  the next wsu_drag_begin starts a drag this function moves
/// Returns a negative HRESULT on failure, otherwise the operation.
extern "C" __declspec(dllexport) int32_t wsu_testing_drag(WSUWindow window_handle, int32_t action, WSUPoint point,
                                                          const WSUDataItem *items, int32_t count, uint32_t allowed)
{
    WSU_UI_THREAD();
    if (action == 4)
    {
        g_virtual_next = true;
        return 0;
    }
    auto window = from_handle<Window>(window_handle, __func__);
    if (!window) return E_INVALIDARG;
    return guarded(__func__, int32_t(E_FAIL), [&]() -> int32_t {
        DragSession *session = g_outgoing ? g_outgoing.get() : g_incoming.get();
        if (action == 0)
        {
            wadt::DataPackage package;
            for (int32_t i = 0; i < count; ++i)
            {
                const std::string type = items[i].type;
                const auto bytes = items[i].bytes;
                const size_t length = items[i].length;
                if (type == text_type)
                {
                    package.SetText(widen(reinterpret_cast<const char *>(bytes), length));
                }
                else if (type == png_type)
                {
                    package.SetBitmap(wss::RandomAccessStreamReference::CreateFromStream(memory_stream(bytes, length)));
                }
                else
                {
                    // Another app's format of the type's name.
                    package.SetData(widen(type.c_str()), memory_stream(bytes, length));
                }
            }
            package.RequestedOperation(to_package_operation(allowed));
            if (g_incoming && !g_incoming->finished) drag_finish(g_incoming.get(), 0);
            g_incoming = Ref<DragSession>();
            session = session_for(package.GetView());
            session->allowed = allowed;
            moves_now(session, window, point);
            load_then_move(Ref<DragSession>(session), nullptr);
            return 0;
        }
        if (!session || session->finished)
        {
            set_error(E_NOT_VALID_STATE, "wsu_testing_drag: no drag is in progress");
            return E_NOT_VALID_STATE;
        }
        Ref<DragSession> keep(session);
        switch (action)
        {
        case 1:
            if (!moves_now(session, window, point)) return static_cast<int32_t>(session->operation);
            return static_cast<int32_t>(drag_move(session, window, point));
        case 2: {
            if (moves_now(session, window, point)) drag_move(session, window, point);
            if (!session->operation)
            {
                if (session->target) exit_target(session);
                if (g_outgoing.get() == session) g_outgoing = Ref<DragSession>();
                drag_finish(session, 0);
                return 0;
            }
            if (session->view)
            {
                // Read first, as a drop from WinUI does, then drop.
                [](Ref<DragSession> s, Ref<Window> w, WSUPoint p) -> fire_and_forget {
                    co_await load_view(s);
                    drag_move(s.get(), w.get(), p);
                    const uint32_t performed = drag_drop(s.get(), p);
                    drag_finish(s.get(), performed);
                }(keep, Ref<Window>(window), point);
                return 0;
            }
            drag_move(session, window, point);
            const uint32_t performed = drag_drop(session, point);
            if (g_outgoing.get() == session) g_outgoing = Ref<DragSession>();
            drag_finish(session, performed);
            return static_cast<int32_t>(performed);
        }
        case 3:
            if (session->target) exit_target(session);
            if (g_outgoing.get() == session) g_outgoing = Ref<DragSession>();
            drag_finish(session, 0);
            return 0;
        default:
            return E_INVALIDARG;
        }
    });
}

/// Not part of the interface. The drag in progress, one that
/// wsu_testing_drag's action 4 made, leaves the app's windows and is
/// released over another app's drop target, as a user would drop it there:
/// `target`, or when it is NULL the shell's own drop target of the folder
/// at the UTF-8 path `folder`, which File Explorer's folder windows and the
/// desktop use. The target is given the data object a real drag gives the
/// system; it is entered and moved over with the left button held, then the
/// release writes the promised files as over any app's target, and the drop
/// follows once they are, on a later turn. The drag's `completed` reports
/// what the target did. The drag's folder is removed `linger_milliseconds`
/// after it ends, in place of a minute. Returns 0 or a failure HRESULT.
extern "C" __declspec(dllexport) int32_t wsu_testing_drop_outside(const char *folder, IDropTarget *target_object,
                                                                  uint32_t linger_milliseconds)
{
    WSU_UI_THREAD();
    return guarded(__func__, int32_t(E_FAIL), [&]() -> int32_t {
        Ref<DragSession> session = g_outgoing;
        if (!session || !session->virtual_drag || session->finished)
        {
            set_error(E_NOT_VALID_STATE, "wsu_testing_drop_outside: no drag of wsu_testing_drag's is in progress");
            return E_NOT_VALID_STATE;
        }
        com_ptr<IDropTarget> target;
        if (target_object)
        {
            target.copy_from(target_object);
        }
        else
        {
            if (!folder || !*folder)
            {
                set_error(E_INVALIDARG, "wsu_testing_drop_outside: no target and no folder");
                return E_INVALIDARG;
            }
            com_ptr<IShellItem> item;
            check_hresult(SHCreateItemFromParsingName(widen(folder).c_str(), nullptr, IID_PPV_ARGS(item.put())));
            check_hresult(item->BindToHandler(nullptr, BHID_SFUIObject, IID_PPV_ARGS(target.put())));
        }
        if (session->promises) promises_set_linger(*session->promises, linger_milliseconds);
        auto object = make_data_object(*session.get());
        // It leaves the app's windows.
        if (session->target) exit_target(session.get());
        DWORD effect = effects_of(session->allowed);
        check_hresult(target->DragEnter(object.get(), MK_LBUTTON, POINTL{}, &effect));
        effect = effects_of(session->allowed);
        check_hresult(target->DragOver(MK_LBUTTON, POINTL{}, &effect));
        drop_outside_released(session, object, target, effect & (DROPEFFECT_COPY | DROPEFFECT_MOVE | DROPEFFECT_LINK));
        return 0;
    });
}
