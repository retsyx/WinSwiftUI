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
