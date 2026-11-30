// Dialogs.cpp: the modal loop, alerts, file dialogs and the colour panel.
#include "pch.h"
#include "Internal.h"

using namespace winrt;

namespace wsu {

// MARK: Modal loops

namespace {

/// The nested loops running now, innermost last.
std::vector<ModalLoop *> g_modal_loops;

} // namespace

/// Runs WinUI's own event loop, nested, until `modal_loop_end`. Each nested
/// loop ends with DispatcherQueue.EnqueueEventLoopExit, which ends the
/// innermost one: a loop that ends while another runs inside it is ended
/// once that one has returned.
void modal_loop_run(ModalLoop &loop)
{
    if (loop.done) return;
    g_modal_loops.push_back(&loop);
    while (!loop.done && !app().terminating)
    {
        app().queue.RunEventLoop();
    }
    g_modal_loops.pop_back();
    if (app().terminating && g_modal_loops.empty())
    {
        // The quit message ended this loop; the application's own loop must
        // see one too.
        PostQuitMessage(0);
    }
    if (!g_modal_loops.empty() && g_modal_loops.back()->done) app().queue.EnqueueEventLoopExit();
}

void modal_loop_end(ModalLoop &loop)
{
    if (loop.done) return;
    loop.done = true;
    if (!g_modal_loops.empty() && g_modal_loops.back() == &loop) app().queue.EnqueueEventLoopExit();
}

} // namespace wsu

using namespace wsu;
