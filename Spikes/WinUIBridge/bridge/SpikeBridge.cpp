// Spike 3.1: WinUI 3 hosted from a plain DLL, driven through a C interface.
// See SpikeBridge.h for what this is meant to prove. Throwaway code.
#define WSU_SPIKE_BUILD
#include "SpikeBridge.h"

#include <windows.h>
#undef GetCurrentTime

#include <MddBootstrap.h>
#include <d3d11.h>
#include <dxgi1_2.h>

#include <atomic>
#include <cstdio>
#include <cstdlib>
#include <chrono>
#include <string>
#include <thread>

#include <winrt/Windows.Foundation.h>
#include <winrt/Windows.Foundation.Collections.h>
#include <winrt/Windows.UI.Xaml.Interop.h>
#include <winrt/Windows.Graphics.h>
#include <winrt/Windows.UI.h>
#include <winrt/Microsoft.UI.Dispatching.h>
#include <winrt/Microsoft.UI.Windowing.h>
#include <winrt/Microsoft.UI.Xaml.h>
#include <winrt/Microsoft.UI.Xaml.Automation.Peers.h>
#include <winrt/Microsoft.UI.Xaml.Automation.Provider.h>
#include <winrt/Microsoft.UI.Xaml.Controls.h>
#include <winrt/Microsoft.UI.Xaml.Controls.Primitives.h>
#include <winrt/Microsoft.UI.Xaml.Markup.h>
#include <winrt/Microsoft.UI.Xaml.Media.h>
#include <winrt/Microsoft.UI.Xaml.Media.Imaging.h>
#include <winrt/Windows.Storage.Streams.h>
#include <winrt/Microsoft.UI.Xaml.XamlTypeInfo.h>

#include <microsoft.ui.xaml.media.dxinterop.h>

using namespace winrt;
namespace mux = winrt::Microsoft::UI::Xaml;
namespace muxc = winrt::Microsoft::UI::Xaml::Controls;
namespace mud = winrt::Microsoft::UI::Dispatching;

namespace {

WSUSpikeCallbacks g_callbacks{};
bool g_autotest = false;
mux::Window g_window{nullptr};
mud::DispatcherQueue g_queue{nullptr};
std::atomic<bool> g_rendering{false};
mud::DispatcherQueueTimer g_testTimer{nullptr};
int g_testStep = 0;

com_ptr<ID3D11Device> g_device;
com_ptr<ID3D11DeviceContext> g_context;
com_ptr<IDXGISwapChain1> g_swapChain;
std::atomic<int32_t> g_frames{0};

bool flag(const char *name) { const char *v = std::getenv(name); return v && v[0] == '1'; }

void render_frame()
{
    if (!g_swapChain) return;
    com_ptr<ID3D11Texture2D> backBuffer;
    if (FAILED(g_swapChain->GetBuffer(0, __uuidof(ID3D11Texture2D), backBuffer.put_void()))) return;
    com_ptr<ID3D11RenderTargetView> target;
    if (FAILED(g_device->CreateRenderTargetView(backBuffer.get(), nullptr, target.put()))) return;
    const float phase = static_cast<float>(g_frames.load() % 120) / 120.0f;
    const float colour[4] = {0.96f, 0.30f + 0.40f * phase, 0.36f, 1.0f};
    g_context->ClearRenderTargetView(target.get(), colour);
    if (SUCCEEDED(g_swapChain->Present(1, 0))) g_frames++;
}

void attach_swap_chain(muxc::SwapChainPanel const& panel)
{
    check_hresult(D3D11CreateDevice(nullptr, D3D_DRIVER_TYPE_HARDWARE, nullptr,
                                    D3D11_CREATE_DEVICE_BGRA_SUPPORT, nullptr, 0, D3D11_SDK_VERSION,
                                    g_device.put(), nullptr, g_context.put()));
    auto dxgiDevice = g_device.as<IDXGIDevice>();
    com_ptr<IDXGIAdapter> adapter;
    check_hresult(dxgiDevice->GetAdapter(adapter.put()));
    com_ptr<IDXGIFactory2> factory;
    check_hresult(adapter->GetParent(__uuidof(IDXGIFactory2), factory.put_void()));

    DXGI_SWAP_CHAIN_DESC1 description{};
    description.Width = 640;
    description.Height = 360;
    description.Format = DXGI_FORMAT_B8G8R8A8_UNORM;
    description.SampleDesc.Count = 1;
    description.BufferUsage = DXGI_USAGE_RENDER_TARGET_OUTPUT;
    description.BufferCount = 2;
    description.Scaling = DXGI_SCALING_STRETCH;
    description.SwapEffect = DXGI_SWAP_EFFECT_FLIP_SEQUENTIAL;
    description.AlphaMode = DXGI_ALPHA_MODE_PREMULTIPLIED;
    check_hresult(factory->CreateSwapChainForComposition(g_device.get(), &description, nullptr, g_swapChain.put()));
    check_hresult(panel.as<ISwapChainPanelNative>()->SetSwapChain(g_swapChain.get()));
}

// Asks XAML to render the tree under `element` into a bitmap and reports a few
// pixels. This shows whether XAML is drawing, independently of any screen capture.
fire_and_forget report_rendered_pixels(mux::UIElement element)
{
    try
    {
        mux::Media::Imaging::RenderTargetBitmap bitmap;
        co_await bitmap.RenderAsync(element);
        auto buffer = co_await bitmap.GetPixelsAsync();
        const int width = bitmap.PixelWidth(), height = bitmap.PixelHeight();
        const uint8_t *bytes = buffer.data();
        auto pixel = [&](int x, int y) {
            const uint8_t *p = bytes + (static_cast<size_t>(y) * width + x) * 4; // BGRA
            char text[32];
            std::snprintf(text, sizeof text, "(%d,%d,%d)", p[2], p[1], p[0]);
            return std::string(text);
        };
        size_t white = 0, total = static_cast<size_t>(width) * height;
        for (size_t i = 0; i < total; ++i)
            if (bytes[i * 4] > 250 && bytes[i * 4 + 1] > 250 && bytes[i * 4 + 2] > 250) ++white;
        std::fprintf(stderr, "rendered %dx%d: corner %s, text box %s, button %s, panel centre %s, white pixels %.1f%%\n",
                     width, height, pixel(4, height - 4).c_str(), pixel(width / 2, 80).c_str(),
                     pixel(30, 140).c_str(), pixel(width / 2, height - height / 4).c_str(),
                     100.0 * static_cast<double>(white) / static_cast<double>(total));
        // WSU_SPIKE_DUMP names a file to receive the raw BGRA pixels.
        if (const char *path = std::getenv("WSU_SPIKE_DUMP"))
        {
            if (FILE *file = std::fopen(path, "wb"))
            {
                const int32_t header[2] = {width, height};
                std::fwrite(header, sizeof header, 1, file);
                std::fwrite(bytes, 4, total, file);
                std::fclose(file);
            }
        }
    }
    catch (hresult_error const& error)
    {
        std::fprintf(stderr, "render check failed: 0x%08x %s\n", static_cast<unsigned>(error.code()),
                     to_string(error.message()).c_str());
    }
    std::fflush(stderr);
}

struct SpikeApp : mux::ApplicationT<SpikeApp, mux::Markup::IXamlMetadataProvider>
{
    SpikeApp() { mux::XamlTypeInfo::XamlControlsXamlMetaDataProvider::Initialize(); }

    void OnLaunched(mux::LaunchActivatedEventArgs const&)
    {
        UnhandledException([](auto&&, mux::UnhandledExceptionEventArgs const& args) {
            std::fprintf(stderr, "XAML unhandled exception: %s\n", to_string(args.Message()).c_str());
            std::fflush(stderr);
        });
        Resources().MergedDictionaries().Append(muxc::XamlControlsResources());
        g_queue = mud::DispatcherQueue::GetForCurrentThread();

        g_window = mux::Window();
        g_window.Title(L"WinSwiftUI bridge spike");

        muxc::Grid root;
        root.Background(mux::Media::SolidColorBrush(Windows::UI::Color{255, 27, 30, 35}));
        for (int row = 0; row < 5; ++row)
        {
            muxc::RowDefinition definition;
            definition.Height(row < 4 ? mux::GridLengthHelper::Auto()
                                      : mux::GridLengthHelper::FromValueAndType(1, mux::GridUnitType::Star));
            root.RowDefinitions().Append(definition);
        }

        muxc::MenuBar menuBar;
        muxc::MenuBarItem fileMenu;
        fileMenu.Title(L"File");
        muxc::MenuFlyoutItem openItem;
        openItem.Text(L"Open Design\x2026");
        openItem.Click([](auto&&, auto&&) {
            if (g_callbacks.menu_chosen) g_callbacks.menu_chosen(g_callbacks.context, "Open Design");
        });
        fileMenu.Items().Append(openItem);
        menuBar.Items().Append(fileMenu);

        muxc::TextBox textBox;
        textBox.PlaceholderText(L"Describe a design");
        textBox.Margin(mux::ThicknessHelper::FromUniformLength(8));
        textBox.TextChanged([](Windows::Foundation::IInspectable const& sender, auto&&) {
            const std::string text = to_string(sender.as<muxc::TextBox>().Text());
            if (g_callbacks.text_changed) g_callbacks.text_changed(g_callbacks.context, text.c_str());
        });

        muxc::Button button;
        button.Content(box_value(L"Build"));
        button.Margin(mux::ThicknessHelper::FromUniformLength(8));
        button.Click([](auto&&, auto&&) {
            if (g_callbacks.button_clicked) g_callbacks.button_clicked(g_callbacks.context);
        });

        muxc::TextBlock label;
        label.Text(L"Hello from Swift, through WinUI 3");
        label.Margin(mux::ThicknessHelper::FromUniformLength(8));

        muxc::SwapChainPanel panel;

        muxc::Grid::SetRow(menuBar, 0);
        muxc::Grid::SetRow(textBox, 1);
        muxc::Grid::SetRow(button, 2);
        muxc::Grid::SetRow(label, 3);
        muxc::Grid::SetRow(panel, 4);
        root.Children().Append(menuBar);
        root.Children().Append(textBox);
        root.Children().Append(button);
        root.Children().Append(label);
        root.Children().Append(panel);
        g_window.Content(root);
        g_window.Closed([](auto&&, auto&&) {
            g_rendering = false;
            if (g_callbacks.closed) g_callbacks.closed(g_callbacks.context);
        });

        if (!flag("WSU_SPIKE_NO_PANEL")) attach_swap_chain(panel);
        // Present from a thread of its own, as LAD's render loop does. Present
        // waits for vertical sync, so doing it on the UI thread would block
        // the UI once per frame.
        g_rendering = !flag("WSU_SPIKE_NO_PANEL");
        std::thread([] {
            while (g_rendering) render_frame();
        }).detach();

        if (g_autotest && !flag("WSU_SPIKE_NO_PLACE"))
        {
            // A fixed, always-on-top rectangle, so that a capture of that
            // rectangle shows this window and nothing else.
            auto appWindow = g_window.AppWindow();
            appWindow.MoveAndResize({120, 120, 900, 640});
            if (auto presenter = appWindow.Presenter().try_as<Microsoft::UI::Windowing::OverlappedPresenter>())
                presenter.IsAlwaysOnTop(true);
        }
        g_window.Activate();
        if (g_callbacks.launched) g_callbacks.launched(g_callbacks.context);

        if (g_autotest)
        {
            g_testTimer = g_queue.CreateTimer();
            g_testTimer.Interval(std::chrono::milliseconds(1500));
            g_testTimer.Tick([root, textBox, button, label, panel, openItem](auto&&, auto&&) {
                auto size = [](mux::FrameworkElement const& e) {
                    return std::to_string(static_cast<int>(e.ActualWidth())) + "x" + std::to_string(static_cast<int>(e.ActualHeight()));
                };
                auto bounds = g_window.Bounds();
                auto xamlRoot = root.XamlRoot();
                std::fprintf(stderr, "step %d: window %dx%d visible=%d | root %s textBox %s button %s label %s panel %s | xamlRoot=%d scale=%.2f hostVisible=%d\n",
                             g_testStep, static_cast<int>(bounds.Width), static_cast<int>(bounds.Height), g_window.Visible() ? 1 : 0,
                             size(root).c_str(), size(textBox).c_str(), size(button).c_str(), size(label).c_str(), size(panel).c_str(),
                             xamlRoot ? 1 : 0, xamlRoot ? xamlRoot.RasterizationScale() : 0.0, xamlRoot && xamlRoot.IsHostVisible() ? 1 : 0);
                std::fflush(stderr);
                switch (g_testStep++)
                {
                case 0:
                    textBox.Text(L"a bracket with two holes");
                    mux::Automation::Peers::ButtonAutomationPeer(button)
                        .as<mux::Automation::Provider::IInvokeProvider>().Invoke();
                    mux::Automation::Peers::MenuFlyoutItemAutomationPeer(openItem)
                        .as<mux::Automation::Provider::IInvokeProvider>().Invoke();
                    break;
                case 1:
                    report_rendered_pixels(root); // Also leaves the window up for a screenshot.
                    break;
                default:
                    g_testTimer.Stop();
                    g_window.Close();
                    break;
                }
            });
            g_testTimer.Start();
        }
    }

    mux::Markup::IXamlType GetXamlType(Windows::UI::Xaml::Interop::TypeName const& type)
    {
        return provider.GetXamlType(type);
    }
    mux::Markup::IXamlType GetXamlType(hstring const& fullName) { return provider.GetXamlType(fullName); }
    com_array<mux::Markup::XmlnsDefinition> GetXmlnsDefinitions() { return provider.GetXmlnsDefinitions(); }

    mux::XamlTypeInfo::XamlControlsXamlMetaDataProvider provider;
};

struct EventWatch
{
    HANDLE event;
    void (*drain)(void *);
    void *context;
    HANDLE wait;
};

void arm(EventWatch *watch);

void CALLBACK event_signalled(PVOID parameter, BOOLEAN)
{
    auto watch = static_cast<EventWatch *>(parameter);
    g_queue.TryEnqueue([watch] {
        UnregisterWait(watch->wait);
        // Clear the signal before draining: work queued from here on signals
        // again, and work queued earlier is picked up by this drain.
        ResetEvent(watch->event);
        watch->drain(watch->context);
        arm(watch);
    });
}

void arm(EventWatch *watch)
{
    RegisterWaitForSingleObject(&watch->wait, watch->event, event_signalled, watch, INFINITE,
                                WT_EXECUTEONLYONCE);
}

} // namespace

extern "C" int32_t wsu_spike_run(const WSUSpikeCallbacks *callbacks, int32_t autotest)
{
    try
    {
        g_callbacks = *callbacks;
        g_autotest = autotest != 0;
        // Windows App SDK 1.7, any servicing release that is installed.
        const HRESULT bootstrap = MddBootstrapInitialize2(0x00010007, L"", PACKAGE_VERSION{},
                                                          MddBootstrapInitializeOptions_None);
        if (FAILED(bootstrap)) return bootstrap;
        init_apartment(apartment_type::single_threaded);
        mux::Application::Start([](auto&&) { make<SpikeApp>(); });
        MddBootstrapShutdown();
        return 0;
    }
    catch (hresult_error const& error)
    {
        return error.code();
    }
}

extern "C" void wsu_spike_post(void (*function)(void *), void *context)
{
    g_queue.TryEnqueue([function, context] { function(context); });
}

extern "C" void wsu_spike_watch_event(void *event, void (*drain)(void *), void *context)
{
    arm(new EventWatch{static_cast<HANDLE>(event), drain, context, nullptr});
}

extern "C" int32_t wsu_spike_frames_presented(void) { return g_frames.load(); }

#ifdef WSU_SPIKE_EXE
// Control experiment: the same code as a plain C++ program, with no Swift and
// no DLL boundary.
int main()
{
    WSUSpikeCallbacks callbacks{};
    callbacks.closed = [](void *) { std::fputs("control exe: window closed\n", stderr); std::fflush(stderr); };
    return wsu_spike_run(&callbacks, 1);
}
#endif
