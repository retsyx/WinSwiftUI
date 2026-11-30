// Unimplemented.cpp: the parts of the interface later slices will implement.
// Each function exists so that the DLL exports the whole interface, and each
// fails cleanly: it returns a failing status, a null handle or a neutral
// value, sets the last-error message, and calls no callback.
#include "pch.h"
#include "Internal.h"

using namespace wsu;

#define WSU_NOT_IMPLEMENTED() set_not_implemented(__func__)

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

extern "C" WSU_API WSUStatus wsu_swap_chain_set(WSUElement, void *)
{
    WSU_NOT_IMPLEMENTED();
    return E_NOTIMPL;
}

// MARK: Menus

extern "C" WSU_API void wsu_button_set_menu(WSUElement, WSUMenu) { WSU_NOT_IMPLEMENTED(); }
