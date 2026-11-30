// Unimplemented.cpp: the parts of the interface later slices will implement.
// Each function exists so that the DLL exports the whole interface, and each
// fails cleanly: it returns a failing status, a null handle or a neutral
// value, sets the last-error message, and calls no callback.
#include "pch.h"
#include "Internal.h"

using namespace wsu;

#define WSU_NOT_IMPLEMENTED() set_not_implemented(__func__)

// MARK: Clipboard

extern "C" WSU_API WSUStatus wsu_clipboard_set(const WSUDataItem *, int32_t)
{
    WSU_NOT_IMPLEMENTED();
    return E_NOTIMPL;
}

extern "C" WSU_API uint64_t wsu_clipboard_change_count(void)
{
    WSU_NOT_IMPLEMENTED();
    return 0;
}

extern "C" WSU_API bool wsu_clipboard_has_type(const char *)
{
    WSU_NOT_IMPLEMENTED();
    return false;
}

extern "C" WSU_API WSUStatus wsu_clipboard_read(const char *, void (*)(void *, const uint8_t *, size_t), void *)
{
    WSU_NOT_IMPLEMENTED();
    return E_NOTIMPL;
}

// MARK: Images

extern "C" WSU_API WSUImage wsu_image_create_file_icon(const char *, double)
{
    WSU_NOT_IMPLEMENTED();
    return nullptr;
}

// MARK: Canvas

extern "C" WSU_API void wsu_canvas_begin(WSUElement, WSUSize) { WSU_NOT_IMPLEMENTED(); }
extern "C" WSU_API void wsu_canvas_end(WSUElement) { WSU_NOT_IMPLEMENTED(); }
extern "C" WSU_API void wsu_canvas_save(WSUElement) { WSU_NOT_IMPLEMENTED(); }
extern "C" WSU_API void wsu_canvas_restore(WSUElement) { WSU_NOT_IMPLEMENTED(); }
extern "C" WSU_API void wsu_canvas_concat_transform(WSUElement, WSUTransform) { WSU_NOT_IMPLEMENTED(); }
extern "C" WSU_API void wsu_canvas_clip(WSUElement, WSUPath, bool) { WSU_NOT_IMPLEMENTED(); }
extern "C" WSU_API void wsu_canvas_set_opacity(WSUElement, double) { WSU_NOT_IMPLEMENTED(); }
extern "C" WSU_API void wsu_canvas_fill(WSUElement, WSUPath, const WSUPaint *, bool) { WSU_NOT_IMPLEMENTED(); }
extern "C" WSU_API void wsu_canvas_stroke(WSUElement, WSUPath, const WSUPaint *, const WSUStrokeStyle *)
{
    WSU_NOT_IMPLEMENTED();
}
extern "C" WSU_API void wsu_canvas_draw_image(WSUElement, WSUImage, WSURect, WSUImageInterpolation, WSUColor)
{
    WSU_NOT_IMPLEMENTED();
}
extern "C" WSU_API void wsu_canvas_draw_text(WSUElement, const char *, const WSUTextRun *, int32_t,
                                             const WSUTextLayoutOptions *, WSURect)
{
    WSU_NOT_IMPLEMENTED();
}
extern "C" WSU_API WSUImage wsu_canvas_snapshot(WSUElement, double)
{
    WSU_NOT_IMPLEMENTED();
    return nullptr;
}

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

// MARK: Scrolling

extern "C" WSU_API void wsu_scroll_set_callbacks(WSUElement, const WSUScrollCallbacks *) { WSU_NOT_IMPLEMENTED(); }
extern "C" WSU_API void wsu_scroll_set_axes(WSUElement, bool, bool) { WSU_NOT_IMPLEMENTED(); }
extern "C" WSU_API void wsu_scroll_set_indicators_visible(WSUElement, bool) { WSU_NOT_IMPLEMENTED(); }
extern "C" WSU_API WSUPoint wsu_scroll_offset(WSUElement)
{
    WSU_NOT_IMPLEMENTED();
    return {0, 0};
}
extern "C" WSU_API void wsu_scroll_set_offset(WSUElement, WSUPoint, bool) { WSU_NOT_IMPLEMENTED(); }

// MARK: Stock controls

extern "C" WSU_API void wsu_control_set_callbacks(WSUElement, const WSUControlCallbacks *) { WSU_NOT_IMPLEMENTED(); }
extern "C" WSU_API void wsu_control_set_title(WSUElement, const char *) { WSU_NOT_IMPLEMENTED(); }
extern "C" WSU_API void wsu_control_set_image(WSUElement, WSUImage) { WSU_NOT_IMPLEMENTED(); }
extern "C" WSU_API void wsu_control_set_size(WSUElement, WSUControlSize) { WSU_NOT_IMPLEMENTED(); }
extern "C" WSU_API void wsu_control_set_prominence(WSUElement, WSUControlProminence) { WSU_NOT_IMPLEMENTED(); }
extern "C" WSU_API void wsu_control_set_value(WSUElement, double) { WSU_NOT_IMPLEMENTED(); }
extern "C" WSU_API double wsu_control_value(WSUElement)
{
    WSU_NOT_IMPLEMENTED();
    return 0;
}
extern "C" WSU_API void wsu_control_set_range(WSUElement, double, double, double) { WSU_NOT_IMPLEMENTED(); }
extern "C" WSU_API void wsu_control_set_items(WSUElement, const char *const *, int32_t) { WSU_NOT_IMPLEMENTED(); }
extern "C" WSU_API void wsu_progress_set_style(WSUElement, bool, bool) { WSU_NOT_IMPLEMENTED(); }
extern "C" WSU_API void wsu_color_well_set(WSUElement, WSUColor, bool) { WSU_NOT_IMPLEMENTED(); }
extern "C" WSU_API WSUSize wsu_control_measure(WSUElement, WSUSize)
{
    WSU_NOT_IMPLEMENTED();
    return {0, 0};
}

extern "C" WSU_API void wsu_field_set_text(WSUElement, const char *) { WSU_NOT_IMPLEMENTED(); }
extern "C" WSU_API void wsu_field_read_text(WSUElement, void (*)(void *, const char *), void *) { WSU_NOT_IMPLEMENTED(); }
extern "C" WSU_API void wsu_field_set_placeholder(WSUElement, const char *) { WSU_NOT_IMPLEMENTED(); }
extern "C" WSU_API void wsu_field_set_font(WSUElement, WSUFont, WSUColor) { WSU_NOT_IMPLEMENTED(); }
extern "C" WSU_API void wsu_field_set_editable(WSUElement, bool) { WSU_NOT_IMPLEMENTED(); }
extern "C" WSU_API void wsu_field_set_plain(WSUElement, bool) { WSU_NOT_IMPLEMENTED(); }
extern "C" WSU_API void wsu_field_set_alignment(WSUElement, WSUTextAlignment) { WSU_NOT_IMPLEMENTED(); }
extern "C" WSU_API void wsu_field_set_selection(WSUElement, int32_t, int32_t) { WSU_NOT_IMPLEMENTED(); }
extern "C" WSU_API void wsu_field_selection(WSUElement, int32_t *location, int32_t *length)
{
    if (location) *location = 0;
    if (length) *length = 0;
    WSU_NOT_IMPLEMENTED();
}
extern "C" WSU_API void wsu_field_insert(WSUElement, const char *) { WSU_NOT_IMPLEMENTED(); }
extern "C" WSU_API double wsu_field_content_height(WSUElement, double)
{
    WSU_NOT_IMPLEMENTED();
    return 0;
}
extern "C" WSU_API void wsu_field_scroll_selection_to_visible(WSUElement) { WSU_NOT_IMPLEMENTED(); }

// MARK: Menus

extern "C" WSU_API WSUMenu wsu_menu_create(const char *, const WSUMenuCallbacks *)
{
    WSU_NOT_IMPLEMENTED();
    return nullptr;
}
extern "C" WSU_API void wsu_menu_set_items(WSUMenu, const WSUMenuItem *, int32_t) { WSU_NOT_IMPLEMENTED(); }
extern "C" WSU_API void wsu_menu_update_item(WSUMenu, uint64_t, const WSUMenuItem *) { WSU_NOT_IMPLEMENTED(); }
extern "C" WSU_API void wsu_menu_popup(WSUMenu, WSUElement, WSUPoint) { WSU_NOT_IMPLEMENTED(); }
extern "C" WSU_API void wsu_element_set_context_menu(WSUElement, WSUMenu) { WSU_NOT_IMPLEMENTED(); }
extern "C" WSU_API void wsu_button_set_menu(WSUElement, WSUMenu) { WSU_NOT_IMPLEMENTED(); }

// MARK: Popovers, sheets and alerts

extern "C" WSU_API WSUStatus wsu_popover_show(WSUElement, WSUSize, WSUElement, WSURect, WSUEdge, void (*)(void *), void *)
{
    WSU_NOT_IMPLEMENTED();
    return E_NOTIMPL;
}
extern "C" WSU_API void wsu_popover_dismiss(WSUElement) { WSU_NOT_IMPLEMENTED(); }
extern "C" WSU_API void wsu_popover_set_content_size(WSUElement, WSUSize) { WSU_NOT_IMPLEMENTED(); }

extern "C" WSU_API WSUStatus wsu_sheet_show(WSUWindow, WSUElement, WSUSize)
{
    WSU_NOT_IMPLEMENTED();
    return E_NOTIMPL;
}
extern "C" WSU_API void wsu_sheet_dismiss(WSUElement) { WSU_NOT_IMPLEMENTED(); }

extern "C" WSU_API WSUStatus wsu_alert_show(WSUWindow, const WSUAlert *, void (*)(void *, int32_t, bool), void *)
{
    WSU_NOT_IMPLEMENTED();
    return E_NOTIMPL;
}
extern "C" WSU_API int32_t wsu_alert_run_modal(WSUWindow, const WSUAlert *, bool *suppressed)
{
    if (suppressed) *suppressed = false;
    WSU_NOT_IMPLEMENTED();
    return -1;
}

// MARK: File dialogs

extern "C" WSU_API bool wsu_file_dialog_run(WSUWindow, WSUFileDialog *, void (*)(void *, const char *), void *)
{
    WSU_NOT_IMPLEMENTED();
    return false;
}

extern "C" WSU_API void wsu_color_panel_show(WSUColor, bool, void (*)(void *, WSUColor), void *) { WSU_NOT_IMPLEMENTED(); }
extern "C" WSU_API void wsu_color_panel_hide(void) { WSU_NOT_IMPLEMENTED(); }

// MARK: Drag and drop

extern "C" WSU_API int32_t wsu_drag_type_count(WSUDragSession)
{
    WSU_NOT_IMPLEMENTED();
    return 0;
}
extern "C" WSU_API const char *wsu_drag_type(WSUDragSession, int32_t)
{
    WSU_NOT_IMPLEMENTED();
    return nullptr;
}
extern "C" WSU_API WSUStatus wsu_drag_read(WSUDragSession, const char *, void (*)(void *, const uint8_t *, size_t), void *)
{
    WSU_NOT_IMPLEMENTED();
    return E_NOTIMPL;
}
extern "C" WSU_API void wsu_element_set_drop_callbacks(WSUElement, const WSUDropCallbacks *) { WSU_NOT_IMPLEMENTED(); }
extern "C" WSU_API WSUStatus wsu_drag_begin(WSUElement, const WSUDataItem *, int32_t, WSUImage, uint32_t,
                                            void (*)(void *, uint32_t), void *)
{
    WSU_NOT_IMPLEMENTED();
    return E_NOTIMPL;
}
