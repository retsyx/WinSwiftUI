// Dialogs.cpp: the modal loop, alerts, file dialogs and the colour panel.
#include "pch.h"
#include "Internal.h"

using namespace winrt;

namespace wsu {

// MARK: Modal loops

namespace {

using PreTranslate = BOOL(__stdcall *)(const MSG *);

/// WinUI's keyboard handling for content (focus navigation, accelerators),
/// which a message loop of one's own must call: ContentPreTranslateMessage,
/// from the Windows App Runtime's Microsoft.UI.Windowing.Core.dll.
PreTranslate content_pre_translate()
{
    static PreTranslate function = [] {
        HMODULE module = GetModuleHandleW(L"Microsoft.UI.Windowing.Core.dll");
        return module ? reinterpret_cast<PreTranslate>(GetProcAddress(module, "ContentPreTranslateMessage")) : nullptr;
    }();
    return function;
}

} // namespace

/// Runs a message loop of its own until `modal_loop_end`, as WinUI's loop
/// would: posted work, watched events, input and every window go on. A loop
/// ended while another runs inside it returns once that one has. (WinUI's
/// DispatcherQueue.RunEventLoop cannot nest this way: after one exit request
/// it returns at once every time it is entered.)
void modal_loop_run(ModalLoop &loop)
{
    const PreTranslate pre_translate = content_pre_translate();
    MSG message{};
    while (!loop.done)
    {
        const BOOL result = GetMessageW(&message, nullptr, 0, 0);
        if (result == -1) break;
        if (result == 0)
        {
            // The app is quitting: the loops outside this one must see it too.
            PostQuitMessage(static_cast<int>(message.wParam));
            break;
        }
        if (pre_translate && pre_translate(&message)) continue;
        TranslateMessage(&message);
        DispatchMessageW(&message);
    }
}

void modal_loop_end(ModalLoop &loop)
{
    if (loop.done) return;
    loop.done = true;
    // Wakes the loop if it is waiting; it sees `done` after its next message.
    PostThreadMessageW(GetCurrentThreadId(), WM_NULL, 0, 0);
}

} // namespace wsu

using namespace wsu;
