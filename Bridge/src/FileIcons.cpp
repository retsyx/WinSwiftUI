// FileIcons.cpp: the icon the system shows for a file or folder.
//
// The shell draws it (IShellItemImageFactory, icon only, never a thumbnail
// of the content, as NSWorkspace.icon(forFile:) gives the icon), at the
// point size times the system's scale.
#include "pch.h"
#include "Internal.h"

using namespace winrt;
using namespace wsu;

extern "C" WSU_API WSUImage wsu_image_create_file_icon(const char *path_utf8, double point_size)
{
    WSU_UI_THREAD();
    if (!path_utf8 || !*path_utf8 || !(point_size > 0) || !std::isfinite(point_size))
    {
        set_error(E_INVALIDARG, "wsu_image_create_file_icon: a path and a positive size are needed");
        return nullptr;
    }
    return guarded(__func__, WSUImage(nullptr), [&]() -> WSUImage {
        std::wstring path = widen(path_utf8);
        if (path.rfind(L"file:", 0) == 0)
        {
            wchar_t buffer[MAX_PATH * 4];
            DWORD length = static_cast<DWORD>(std::size(buffer));
            if (SUCCEEDED(PathCreateFromUrlW(path.c_str(), buffer, &length, 0))) path = buffer;
        }
        std::replace(path.begin(), path.end(), L'/', L'\\');
        com_ptr<IShellItemImageFactory> factory;
        const HRESULT found = SHCreateItemFromParsingName(path.c_str(), nullptr, IID_PPV_ARGS(factory.put()));
        if (FAILED(found))
        {
            set_error(found, "wsu_image_create_file_icon: %s was not found", path_utf8);
            return nullptr;
        }
        const double scale = GetDpiForSystem() / 96.0;
        const int32_t side = std::max(1, static_cast<int32_t>(std::lround(point_size * scale)));
        HBITMAP bitmap = nullptr;
        check_hresult(factory->GetImage({side, side}, SIIGBF_ICONONLY, &bitmap));
        BITMAP info{};
        GetObjectW(bitmap, sizeof info, &info);
        const int32_t width = info.bmWidth, height = std::abs(info.bmHeight);
        std::vector<uint8_t> pixels(static_cast<size_t>(width) * height * 4);
        BITMAPINFO request{};
        request.bmiHeader.biSize = sizeof request.bmiHeader;
        request.bmiHeader.biWidth = width;
        request.bmiHeader.biHeight = -height;
        request.bmiHeader.biPlanes = 1;
        request.bmiHeader.biBitCount = 32;
        request.bmiHeader.biCompression = BI_RGB;
        HDC dc = GetDC(nullptr);
        const int rows = GetDIBits(dc, bitmap, 0, static_cast<UINT>(height), pixels.data(), &request, DIB_RGB_COLORS);
        ReleaseDC(nullptr, dc);
        DeleteObject(bitmap);
        if (rows != height) throw hresult_error(E_FAIL, L"the icon's pixels could not be read");
        // The shell's bitmap has an alpha channel, premultiplied or not, or
        // none at all.
        bool any_alpha = false, straight = false;
        for (size_t i = 0; i < pixels.size(); i += 4)
        {
            const uint8_t a = pixels[i + 3];
            any_alpha = any_alpha || a != 0;
            straight = straight || pixels[i] > a || pixels[i + 1] > a || pixels[i + 2] > a;
        }
        for (size_t i = 0; i < pixels.size(); i += 4)
        {
            if (!any_alpha)
            {
                pixels[i + 3] = 255;
            }
            else if (straight)
            {
                const unsigned a = pixels[i + 3];
                for (int c = 0; c < 3; ++c) pixels[i + c] = static_cast<uint8_t>(pixels[i + c] * a / 255);
            }
        }
        return wsu_image_create_pixels(pixels.data(), width, height, width * 4, WSUPixelFormatBGRA8Premultiplied,
                                       width / point_size);
    });
}
