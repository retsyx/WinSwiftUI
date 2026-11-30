// Spike 3.1: the smallest flat C interface between Swift and a C++/WinRT DLL
// that hosts WinUI 3. It exists to answer four questions before the real
// bridge is designed (PLAN.md phase 3):
//
//   1. Can a DLL built outside Visual Studio's project system start WinUI 3
//      in an unpackaged process and show stock controls?
//   2. Do control events reach Swift through C function pointers?
//   3. Can a Direct3D 11 swap chain present into a SwapChainPanel?
//   4. Does Swift's main queue, and with it the main actor, run while WinUI
//      owns the message loop?
#pragma once
#include <stdint.h>

#ifdef WSU_SPIKE_BUILD
#define WSU_SPIKE_API __declspec(dllexport)
#else
#define WSU_SPIKE_API __declspec(dllimport)
#endif

#ifdef __cplusplus
extern "C" {
#endif

typedef struct WSUSpikeCallbacks {
    void *context;
    void (*launched)(void *context);
    void (*button_clicked)(void *context);
    void (*menu_chosen)(void *context, const char *item_utf8);
    void (*text_changed)(void *context, const char *text_utf8);
    void (*closed)(void *context);
} WSUSpikeCallbacks;

/// Shows the spike window and runs the UI message loop on the calling thread
/// until the window closes. With `autotest` nonzero the window drives itself:
/// it types into the text box, invokes the button and the menu item, then
/// closes. Returns 0 or a failing HRESULT.
WSU_SPIKE_API int32_t wsu_spike_run(const WSUSpikeCallbacks *callbacks, int32_t autotest);

/// Runs `function(context)` on the UI thread. Callable from any thread once
/// `launched` has been called.
WSU_SPIKE_API void wsu_spike_post(void (*function)(void *), void *context);

/// Runs `drain(context)` on the UI thread each time the Win32 event `event`
/// is signalled. Swift passes its main dispatch queue's wake-up event here.
WSU_SPIKE_API void wsu_spike_watch_event(void *event, void (*drain)(void *), void *context);

/// The number of frames presented to the swap chain panel so far.
WSU_SPIKE_API int32_t wsu_spike_frames_presented(void);

#ifdef __cplusplus
}
#endif
