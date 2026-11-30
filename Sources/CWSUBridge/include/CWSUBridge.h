// CWSUBridge: the native bridge's C interface, for its types.
//
// WSUBridgePlatform does not link WSUBridge.lib. It loads WSUBridge.dll at
// first use and reaches every function through the table in WSUBridgeTable.h,
// which is generated from the header. Swift code must not call the header's
// functions by name: they would need the import library at link time.
#pragma once

#include "../../../Bridge/include/WSUBridge.h"
#include "WSUBridgeTable.h"

/// Called with a function's name when the program calls a function of the
/// table that the loaded DLL does not export. It is expected not to return;
/// if it does, or none is set, the name is printed and the process aborts.
void WSUBridgeSetMissingFunctionHandler(void (*_Nullable handler)(const char *_Nonnull name));
/// Reports a missing function, as the table's stand-ins do. Does not return.
void WSUBridgeReportMissingFunction(const char *_Nonnull name);
