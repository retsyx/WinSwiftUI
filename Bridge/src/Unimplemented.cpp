// Unimplemented.cpp: the parts of the interface later slices will implement.
// Each function exists so that the DLL exports the whole interface, and each
// fails cleanly: it returns a failing status, a null handle or a neutral
// value, sets the last-error message, and calls no callback.
#include "pch.h"
#include "Internal.h"

using namespace wsu;

#define WSU_NOT_IMPLEMENTED() set_not_implemented(__func__)

// MARK: Swap chain

extern "C" WSU_API void *wsu_graphics_device(void)
{
    WSU_NOT_IMPLEMENTED();
    return nullptr;
}

extern "C" WSU_API WSUStatus wsu_swap_chain_configure(WSUElement, int32_t, int32_t, uint32_t)
{
    WSU_NOT_IMPLEMENTED();
    return E_NOTIMPL;
}

extern "C" WSU_API void *wsu_swap_chain_native(WSUElement)
{
    WSU_NOT_IMPLEMENTED();
    return nullptr;
}

// MARK: Version 2, the half of work package 3.16A
//
// Stubs, so that a DLL built from 3.16B's half alone exports the whole
// header (the export check). 3.16A implements these in Core.cpp, Window.cpp
// and Input.cpp; this block goes when the two halves are merged.

extern "C" WSU_API int32_t wsu_bridge_version(void)
{
    // The header the DLL is built from: its event structs have version 2's
    // fields, zero until 3.16A fills them.
    return WSU_BRIDGE_VERSION;
}

extern "C" WSU_API void wsu_application_set_icon(WSUImage)
{
    WSU_NOT_IMPLEMENTED();
}

extern "C" WSU_API void wsu_application_set_badge(const char *)
{
    WSU_NOT_IMPLEMENTED();
}

extern "C" WSU_API void wsu_window_set_callbacks(WSUWindow, const WSUWindowCallbacks *)
{
    WSU_NOT_IMPLEMENTED();
}

extern "C" WSU_API void wsu_window_set_theme(WSUWindow, WSUTheme)
{
    WSU_NOT_IMPLEMENTED();
}

extern "C" WSU_API void wsu_window_set_max_content_size(WSUWindow, WSUSize)
{
    WSU_NOT_IMPLEMENTED();
}

extern "C" WSU_API WSUInsets wsu_window_content_insets(WSUWindow)
{
    WSU_NOT_IMPLEMENTED();
    return {};
}

extern "C" WSU_API WSUInsets wsu_window_style_content_insets(uint32_t, bool)
{
    WSU_NOT_IMPLEMENTED();
    return {};
}

extern "C" WSU_API void wsu_window_clear_focus(WSUWindow)
{
    WSU_NOT_IMPLEMENTED();
}
