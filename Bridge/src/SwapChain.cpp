// SwapChain.cpp: swap-chain elements, which show a Direct3D swap chain made
// by the shim (the Metal shim's CAMetalLayer, Docs/renderer-architecture.md).
//
// The element's content is a XAML SwapChainPanel. The bridge only shows the
// swap chain: the owner renders, presents and resizes it on its own thread.
// WinUI 3 offers no composition surface for a swap chain that stretches it
// the way a brush stretches an image, so the bridge does the stretching: a
// SwapChainPanel shows each buffer pixel as one point (after the matrix the
// owner may set with IDXGISwapChain2::SetMatrixTransform), and the bridge
// scales the panel by the element's frame over that size. Nothing tells the
// bridge when the owner resizes its buffers, so while swap chains are shown
// it looks at their sizes four times a second, as well as whenever a frame
// changes or a swap chain is set.
#include "pch.h"
#include "Internal.h"

#include <dxgi1_3.h>
#include <microsoft.ui.xaml.media.dxinterop.h>

using namespace winrt;

namespace wsu {

struct SwapChainState
{
    explicit SwapChainState(Element *element) : element(element) {}
    ~SwapChainState();

    Element *element;
    muxc::SwapChainPanel panel{nullptr};
    com_ptr<IDXGISwapChain1> swap_chain;
    /// The size the swap chain's content takes in the panel, in points, and
    /// the scale that stretches it over the frame, as last applied.
    WSUSize content{};
    WSUSize stretch{1, 1};
    bool fitted = false;

    void fit();
    void detach() noexcept;
};

namespace {

/// Swap-chain elements showing a swap chain. UI thread only.
std::vector<SwapChainState *> g_showing;
/// Never destroyed: the dispatcher queue may be gone by the time statics are.
struct Poll
{
    mud::DispatcherQueueTimer timer{nullptr};
};
Poll *g_poll = nullptr;

void poll()
{
    for (auto state : std::vector<SwapChainState *>(g_showing))
        guarded_void("swap chain layout", [&] { state->fit(); });
}

void update_polling()
{
    if (g_showing.empty())
    {
        if (g_poll) g_poll->timer.Stop();
        return;
    }
    if (!g_poll)
    {
        g_poll = new Poll{app().queue.CreateTimer()};
        g_poll->timer.Interval(std::chrono::milliseconds(250));
        g_poll->timer.IsRepeating(true);
        g_poll->timer.Tick([](mud::DispatcherQueueTimer const &, wf::IInspectable const &) { poll(); });
    }
    if (!g_poll->timer.IsRunning()) g_poll->timer.Start();
}

void set_showing(SwapChainState *state, bool showing)
{
    g_showing.erase(std::remove(g_showing.begin(), g_showing.end(), state), g_showing.end());
    if (showing) g_showing.push_back(state);
    update_polling();
}

} // namespace

SwapChainState::~SwapChainState()
{
    detach();
}

void SwapChainState::detach() noexcept
{
    // The element goes: the panel lets go of the swap chain, and so do we.
    try
    {
        if (panel && swap_chain) check_hresult(panel.as<ISwapChainPanelNative>()->SetSwapChain(nullptr));
    }
    catch (...)
    {
        report_exception("wsu_release(swap-chain element)");
    }
    swap_chain = nullptr;
    set_showing(this, false);
}

void SwapChainState::fit()
{
    const WSUSize frame{std::max(0.0, element->frame.width), std::max(0.0, element->frame.height)};
    WSUSize size = frame;
    if (swap_chain)
    {
        // The panel shows a buffer pixel as a point, times the matrix the
        // owner set, if any.
        DXGI_SWAP_CHAIN_DESC1 desc{};
        check_hresult(swap_chain->GetDesc1(&desc));
        DXGI_MATRIX_3X2_F matrix{1, 0, 0, 1, 0, 0};
        if (auto chain2 = swap_chain.try_as<IDXGISwapChain2>())
        {
            if (FAILED(chain2->GetMatrixTransform(&matrix))) matrix = {1, 0, 0, 1, 0, 0};
        }
        size = {desc.Width * static_cast<double>(matrix._11), desc.Height * static_cast<double>(matrix._22)};
    }
    const WSUSize scale{size.width > 0 ? frame.width / size.width : 1, size.height > 0 ? frame.height / size.height : 1};
    if (fitted && size.width == content.width && size.height == content.height && scale.width == stretch.width &&
        scale.height == stretch.height)
        return;
    content = size;
    stretch = scale;
    fitted = true;
    panel.Width(std::max(0.0, size.width));
    panel.Height(std::max(0.0, size.height));
    if (scale.width == 1 && scale.height == 1)
    {
        panel.RenderTransform(nullptr);
    }
    else
    {
        muxm::ScaleTransform transform;
        transform.ScaleX(scale.width);
        transform.ScaleY(scale.height);
        panel.RenderTransform(transform);
    }
}

void swap_chain_element_create(Element *element)
{
    auto state = std::make_shared<SwapChainState>(element);
    muxc::SwapChainPanel panel;
    panel.IsHitTestVisible(false);
    panel.UseLayoutRounding(false);
    state->panel = panel;
    element->content = panel;
    element->swap_chain = state;
    state->fit();
}

void swap_chain_element_update(Element *element)
{
    if (element->swap_chain) element->swap_chain->fit();
}

} // namespace wsu

using namespace wsu;

extern "C" WSU_API WSUStatus wsu_swap_chain_set(WSUElement handle, void *swap_chain)
{
    WSU_UI_THREAD();
    auto element = from_handle<Element>(handle, __func__);
    if (!element) return E_INVALIDARG;
    if (element->kind != WSUElementSwapChain || !element->swap_chain)
    {
        set_error(E_INVALIDARG, "wsu_swap_chain_set: the element is not a swap-chain element");
        return E_INVALIDARG;
    }
    auto &state = *element->swap_chain;
    return guarded(__func__, WSUStatus(E_FAIL), [&]() -> WSUStatus {
        com_ptr<IDXGISwapChain1> chain;
        if (swap_chain)
        {
            const HRESULT hr = static_cast<::IUnknown *>(swap_chain)->QueryInterface(IID_PPV_ARGS(chain.put()));
            if (FAILED(hr))
            {
                set_error(hr, "wsu_swap_chain_set: the object is not an IDXGISwapChain1");
                return hr;
            }
        }
        if (chain.get() == state.swap_chain.get()) return 0;
        auto native = state.panel.as<ISwapChainPanelNative>();
        const HRESULT hr = native->SetSwapChain(chain.get());
        if (FAILED(hr))
        {
            set_error(hr, "wsu_swap_chain_set: the panel refused the swap chain; it must be made for composition "
                          "(IDXGIFactory2::CreateSwapChainForComposition)");
            return hr;
        }
        // The panel holds a reference while it shows the swap chain, and the
        // element one of its own.
        state.swap_chain = chain;
        set_showing(&state, static_cast<bool>(chain));
        state.fit();
        return 0;
    });
}

/// Test-only: how the element lays out its swap chain. `content` is the size
/// the swap chain takes in points before stretching (its buffer pixels times
/// the owner's matrix), and `stretch` the scale that fits it to the frame,
/// both read back from the XAML panel. Returns whether a swap chain is shown.
extern "C" __declspec(dllexport) bool wsu_testing_swap_chain_fit(WSUElement handle, WSUSize *content, WSUSize *stretch)
{
    WSU_UI_THREAD();
    auto element = from_handle<Element>(handle, __func__);
    if (!element || !element->swap_chain || !content || !stretch) return false;
    auto &state = *element->swap_chain;
    *content = {state.panel.Width(), state.panel.Height()};
    *stretch = {1, 1};
    if (auto transform = state.panel.RenderTransform())
    {
        if (auto scale = transform.try_as<muxm::ScaleTransform>()) *stretch = {scale.ScaleX(), scale.ScaleY()};
    }
    return static_cast<bool>(state.swap_chain);
}
