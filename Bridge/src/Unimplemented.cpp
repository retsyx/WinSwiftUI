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

// MARK: Version 2, for work package 3.16B
// Version 2's functions for controls, fields, menus, alerts and rendering,
// until 3.16B implements them. Each goes when its implementation lands.

extern "C" WSU_API WSUImage wsu_element_render_image(WSUElement, double)
{
    WSU_NOT_IMPLEMENTED();
    return nullptr;
}

extern "C" WSU_API WSUStatus wsu_text_line_rect(const char *, const WSUTextRun *, int32_t, const WSUTextLayoutOptions *,
                                                WSUSize, int32_t, WSURect *)
{
    WSU_NOT_IMPLEMENTED();
    return E_NOTIMPL;
}

extern "C" WSU_API void wsu_scroll_set_indicators(WSUElement, bool, bool)
{
    WSU_NOT_IMPLEMENTED();
}

extern "C" WSU_API void wsu_control_set_items_enabled(WSUElement, const bool *, int32_t)
{
    WSU_NOT_IMPLEMENTED();
}

extern "C" WSU_API WSUInsets wsu_control_content_insets(WSUElement)
{
    WSU_NOT_IMPLEMENTED();
    return {};
}

extern "C" WSU_API void wsu_field_set_wraps(WSUElement, bool)
{
    WSU_NOT_IMPLEMENTED();
}

extern "C" WSU_API void wsu_field_set_text_insets(WSUElement, const WSUInsets *)
{
    WSU_NOT_IMPLEMENTED();
}

extern "C" WSU_API void wsu_field_set_scrollers(WSUElement, bool, bool)
{
    WSU_NOT_IMPLEMENTED();
}

extern "C" WSU_API void wsu_field_scroll_range_to_visible(WSUElement, int32_t, int32_t)
{
    WSU_NOT_IMPLEMENTED();
}

extern "C" WSU_API WSURect wsu_field_line_rect(WSUElement, int32_t)
{
    WSU_NOT_IMPLEMENTED();
    return {};
}

extern "C" WSU_API void wsu_menu_set_callbacks(WSUMenu, const WSUMenuCallbacks *)
{
    WSU_NOT_IMPLEMENTED();
}

extern "C" WSU_API void wsu_menu_set_title(WSUMenu, const char *)
{
    WSU_NOT_IMPLEMENTED();
}

extern "C" WSU_API void wsu_menu_set_item_destructive(WSUMenu, uint64_t, bool)
{
    WSU_NOT_IMPLEMENTED();
}

extern "C" WSU_API void wsu_menu_dismiss(WSUMenu)
{
    WSU_NOT_IMPLEMENTED();
}

extern "C" WSU_API void wsu_sheet_set_content_size(WSUElement, WSUSize)
{
    WSU_NOT_IMPLEMENTED();
}

extern "C" WSU_API WSUAlertSession wsu_alert_present(WSUWindow, const WSUAlert *, void (*)(void *, int32_t, bool), void *)
{
    WSU_NOT_IMPLEMENTED();
    return nullptr;
}

extern "C" WSU_API void wsu_alert_dismiss(WSUAlertSession, int32_t)
{
    WSU_NOT_IMPLEMENTED();
}
