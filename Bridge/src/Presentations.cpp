// Presentations.cpp: popovers and sheets, as layers above a window's root.
#include "pch.h"
#include "Internal.h"

using namespace winrt;

namespace wsu {

struct WindowLayers
{
};

bool layer_at(Window *, WSUPoint, Element **, WSUPoint *, WSUSize *)
{
    return false;
}

bool popovers_dismiss_for_press(Window *, WSUPoint)
{
    return false;
}

bool popover_dismiss_front(Window *)
{
    return false;
}

Element *layer_key_target(Window *, Element *)
{
    return nullptr;
}

void layers_window_lost(Window *, bool)
{
}

void layers_window_resized(Window *)
{
}

} // namespace wsu
