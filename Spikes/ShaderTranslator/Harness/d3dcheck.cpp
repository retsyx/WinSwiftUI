// Run-time check for the shader translator (brief 3.2, part two).
//
// Creates a Direct3D 11 device with no window, compiles translated HLSL with
// D3DCompile (the compiler the Metal layer will use), draws into off-screen
// render targets, reads the pixels back and compares them with expected
// values. The expected values come from plain C++ written here from the
// meaning of the Metal source, with matrices held column-major as Metal and
// simd hold them; several are literal numbers worked out by hand.
//
// Usage: d3dcheck <directory of translated HLSL> [--warp]
// Exit code: the number of failed checks.

#define NOMINMAX
#include <windows.h>
#include <d3d11.h>
#include <d3dcompiler.h>
#include <dxgi.h>
#include <wrl/client.h>

#include <algorithm>
#include <cmath>
#include <cstdarg>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fstream>
#include <sstream>
#include <string>
#include <vector>

using Microsoft::WRL::ComPtr;

static ComPtr<ID3D11Device> g_device;
static ComPtr<ID3D11DeviceContext> g_context;
static ComPtr<ID3D11RasterizerState> g_noCulling;
static std::string g_directory;
static int g_checks = 0;
static int g_failures = 0;

// MARK: Reporting

static void report(bool ok, const std::string& name, const std::string& detail = "") {
    ++g_checks;
    if (!ok) ++g_failures;
    printf("%s  %s%s%s\n", ok ? "PASS" : "FAIL", name.c_str(), detail.empty() ? "" : ": ", detail.c_str());
    fflush(stdout);
}

[[noreturn]] static void fatal(const std::string& message) {
    printf("FATAL  %s\n", message.c_str());
    fflush(stdout);
    exit(100);
}

static void must(HRESULT result, const char* what) {
    if (FAILED(result)) {
        char text[256];
        sprintf_s(text, "%s failed with 0x%08lX", what, static_cast<unsigned long>(result));
        fatal(text);
    }
}

static std::string format(const char* pattern, ...) {
    char text[512];
    va_list arguments;
    va_start(arguments, pattern);
    vsnprintf(text, sizeof(text), pattern, arguments);
    va_end(arguments);
    return text;
}

// MARK: Direct3D helpers

static ComPtr<ID3DBlob> compile(const std::string& file, const char* entry, const char* profile) {
    std::string path = g_directory + "\\" + file;
    std::ifstream stream(path, std::ios::binary);
    if (!stream) fatal("cannot read " + path);
    std::stringstream contents;
    contents << stream.rdbuf();
    std::string source = contents.str();
    ComPtr<ID3DBlob> code, messages;
    HRESULT result = D3DCompile(source.data(), source.size(), file.c_str(), nullptr, nullptr, entry, profile, 0, 0, &code, &messages);
    std::string text = messages ? std::string(static_cast<const char*>(messages->GetBufferPointer()), messages->GetBufferSize()) : "";
    if (FAILED(result)) fatal("D3DCompile rejected " + file + ":\n" + text);
    if (!text.empty() && text[0] != '\0') printf("NOTE  D3DCompile on %s: %s\n", file.c_str(), text.c_str());
    return code;
}

struct Pipeline {
    ComPtr<ID3D11VertexShader> vertex;
    ComPtr<ID3D11PixelShader> pixel;
    ComPtr<ID3DBlob> vertexCode;
};

// `vertexFile` and `pixelFile` are paths below the HLSL directory; the entry
// point is the file's base name, as msl2hlsl writes them.
static Pipeline makePipeline(const std::string& vertexFile, const std::string& pixelFile) {
    auto entryOf = [](const std::string& file) {
        size_t slash = file.find_last_of("\\/");
        std::string name = slash == std::string::npos ? file : file.substr(slash + 1);
        return name.substr(0, name.rfind('.'));
    };
    Pipeline pipeline;
    pipeline.vertexCode = compile(vertexFile, entryOf(vertexFile).c_str(), "vs_5_0");
    ComPtr<ID3DBlob> pixelCode = compile(pixelFile, entryOf(pixelFile).c_str(), "ps_5_0");
    must(g_device->CreateVertexShader(pipeline.vertexCode->GetBufferPointer(), pipeline.vertexCode->GetBufferSize(), nullptr, &pipeline.vertex), "CreateVertexShader");
    must(g_device->CreatePixelShader(pixelCode->GetBufferPointer(), pixelCode->GetBufferSize(), nullptr, &pipeline.pixel), "CreatePixelShader");
    return pipeline;
}

struct Target {
    ComPtr<ID3D11Texture2D> texture;
    ComPtr<ID3D11RenderTargetView> view;
    ComPtr<ID3D11ShaderResourceView> resource;
    UINT width = 0, height = 0;
    DXGI_FORMAT format = DXGI_FORMAT_UNKNOWN;
};

static Target makeTarget(UINT width, UINT height, DXGI_FORMAT format) {
    Target target;
    target.width = width;
    target.height = height;
    target.format = format;
    D3D11_TEXTURE2D_DESC description = {};
    description.Width = width;
    description.Height = height;
    description.MipLevels = 1;
    description.ArraySize = 1;
    description.Format = format;
    description.SampleDesc.Count = 1;
    description.Usage = D3D11_USAGE_DEFAULT;
    description.BindFlags = D3D11_BIND_RENDER_TARGET | D3D11_BIND_SHADER_RESOURCE;
    must(g_device->CreateTexture2D(&description, nullptr, &target.texture), "CreateTexture2D(target)");
    must(g_device->CreateRenderTargetView(target.texture.Get(), nullptr, &target.view), "CreateRenderTargetView");
    must(g_device->CreateShaderResourceView(target.texture.Get(), nullptr, &target.resource), "CreateShaderResourceView(target)");
    return target;
}

// Reads a render target back as tightly packed rows of `Component`, four per pixel.
template <typename Component>
static std::vector<Component> readBack(const Target& target) {
    D3D11_TEXTURE2D_DESC description = {};
    target.texture->GetDesc(&description);
    description.Usage = D3D11_USAGE_STAGING;
    description.BindFlags = 0;
    description.CPUAccessFlags = D3D11_CPU_ACCESS_READ;
    ComPtr<ID3D11Texture2D> staging;
    must(g_device->CreateTexture2D(&description, nullptr, &staging), "CreateTexture2D(staging)");
    g_context->CopyResource(staging.Get(), target.texture.Get());
    D3D11_MAPPED_SUBRESOURCE mapped = {};
    must(g_context->Map(staging.Get(), 0, D3D11_MAP_READ, 0, &mapped), "Map");
    std::vector<Component> pixels(static_cast<size_t>(target.width) * target.height * 4);
    size_t rowBytes = static_cast<size_t>(target.width) * 4 * sizeof(Component);
    for (UINT y = 0; y < target.height; ++y) {
        memcpy(reinterpret_cast<uint8_t*>(pixels.data()) + y * rowBytes, static_cast<const uint8_t*>(mapped.pData) + y * mapped.RowPitch, rowBytes);
    }
    g_context->Unmap(staging.Get(), 0);
    return pixels;
}

static ComPtr<ID3D11ShaderResourceView> makeTexture(UINT width, UINT height, DXGI_FORMAT format, const void* data, UINT rowPitch) {
    D3D11_TEXTURE2D_DESC description = {};
    description.Width = width;
    description.Height = height;
    description.MipLevels = 1;
    description.ArraySize = 1;
    description.Format = format;
    description.SampleDesc.Count = 1;
    description.Usage = D3D11_USAGE_IMMUTABLE;
    description.BindFlags = D3D11_BIND_SHADER_RESOURCE;
    D3D11_SUBRESOURCE_DATA initial = { data, rowPitch, 0 };
    ComPtr<ID3D11Texture2D> texture;
    must(g_device->CreateTexture2D(&description, &initial, &texture), "CreateTexture2D");
    ComPtr<ID3D11ShaderResourceView> view;
    must(g_device->CreateShaderResourceView(texture.Get(), nullptr, &view), "CreateShaderResourceView");
    return view;
}

// A constant buffer holding exactly the bytes a Metal app would hand to
// setVertexBytes/setFragmentBytes. Direct3D wants the size rounded up to 16.
static ComPtr<ID3D11Buffer> makeConstantBuffer(const void* data, size_t size) {
    std::vector<uint8_t> padded((size + 15) / 16 * 16, 0);
    memcpy(padded.data(), data, size);
    D3D11_BUFFER_DESC description = {};
    description.ByteWidth = static_cast<UINT>(padded.size());
    description.Usage = D3D11_USAGE_IMMUTABLE;
    description.BindFlags = D3D11_BIND_CONSTANT_BUFFER;
    D3D11_SUBRESOURCE_DATA initial = { padded.data(), 0, 0 };
    ComPtr<ID3D11Buffer> buffer;
    must(g_device->CreateBuffer(&description, &initial, &buffer), "CreateBuffer(constant)");
    return buffer;
}

// The Direct3D form of a Metal buffer read through `const device T *`.
static ComPtr<ID3D11ShaderResourceView> makeStructuredBuffer(const void* data, UINT stride, UINT count) {
    D3D11_BUFFER_DESC description = {};
    description.ByteWidth = stride * count;
    description.Usage = D3D11_USAGE_IMMUTABLE;
    description.BindFlags = D3D11_BIND_SHADER_RESOURCE;
    description.MiscFlags = D3D11_RESOURCE_MISC_BUFFER_STRUCTURED;
    description.StructureByteStride = stride;
    D3D11_SUBRESOURCE_DATA initial = { data, 0, 0 };
    ComPtr<ID3D11Buffer> buffer;
    must(g_device->CreateBuffer(&description, &initial, &buffer), "CreateBuffer(structured)");
    ComPtr<ID3D11ShaderResourceView> view;
    must(g_device->CreateShaderResourceView(buffer.Get(), nullptr, &view), "CreateShaderResourceView(buffer)");
    return view;
}

static ComPtr<ID3D11Buffer> makeIndexBuffer(const std::vector<uint32_t>& indices) {
    D3D11_BUFFER_DESC description = {};
    description.ByteWidth = static_cast<UINT>(indices.size() * sizeof(uint32_t));
    description.Usage = D3D11_USAGE_IMMUTABLE;
    description.BindFlags = D3D11_BIND_INDEX_BUFFER;
    D3D11_SUBRESOURCE_DATA initial = { indices.data(), 0, 0 };
    ComPtr<ID3D11Buffer> buffer;
    must(g_device->CreateBuffer(&description, &initial, &buffer), "CreateBuffer(index)");
    return buffer;
}

// Starts a pass: clears the target and resets every binding.
static void beginPass(const Target& target, const Pipeline& pipeline, float clear, D3D11_PRIMITIVE_TOPOLOGY topology) {
    g_context->ClearState();
    const float color[4] = { clear, clear, clear, clear };
    g_context->ClearRenderTargetView(target.view.Get(), color);
    ID3D11RenderTargetView* view = target.view.Get();
    g_context->OMSetRenderTargets(1, &view, nullptr);
    D3D11_VIEWPORT viewport = { 0.0f, 0.0f, static_cast<float>(target.width), static_cast<float>(target.height), 0.0f, 1.0f };
    g_context->RSSetViewports(1, &viewport);
    // Metal does not cull by default; Direct3D culls back faces by default.
    g_context->RSSetState(g_noCulling.Get());
    g_context->IASetPrimitiveTopology(topology);
    g_context->VSSetShader(pipeline.vertex.Get(), nullptr, 0);
    g_context->PSSetShader(pipeline.pixel.Get(), nullptr, 0);
}

static void setVertexConstants(UINT slot, const ComPtr<ID3D11Buffer>& buffer) {
    ID3D11Buffer* raw = buffer.Get();
    g_context->VSSetConstantBuffers(slot, 1, &raw);
}

static void setPixelConstants(UINT slot, const ComPtr<ID3D11Buffer>& buffer) {
    ID3D11Buffer* raw = buffer.Get();
    g_context->PSSetConstantBuffers(slot, 1, &raw);
}

static void setVertexResource(UINT slot, const ComPtr<ID3D11ShaderResourceView>& view) {
    ID3D11ShaderResourceView* raw = view.Get();
    g_context->VSSetShaderResources(slot, 1, &raw);
}

static void setPixelResource(UINT slot, const ComPtr<ID3D11ShaderResourceView>& view) {
    ID3D11ShaderResourceView* raw = view.Get();
    g_context->PSSetShaderResources(slot, 1, &raw);
}

// MARK: Reference arithmetic

struct Vec4 {
    float x = 0, y = 0, z = 0, w = 0;
    float operator[](int i) const { return (&x)[i]; }
    float& operator[](int i) { return (&x)[i]; }
};

static Vec4 operator+(Vec4 a, Vec4 b) { return { a.x + b.x, a.y + b.y, a.z + b.z, a.w + b.w }; }
static Vec4 operator*(Vec4 a, float s) { return { a.x * s, a.y * s, a.z * s, a.w * s }; }

// Column-major, like simd_float4x4 and a Metal float4x4: c[column][row].
struct Mat4 {
    float c[4][4] = {};
    Vec4 column(int i) const { return { c[i][0], c[i][1], c[i][2], c[i][3] }; }
};

// M * v: the linear combination of M's columns.
static Vec4 multiply(const Mat4& m, Vec4 v) {
    Vec4 result;
    for (int row = 0; row < 4; ++row)
        for (int column = 0; column < 4; ++column) result[row] += m.c[column][row] * v[column];
    return result;
}

// v * M: v as a row vector; component i is dot(v, column i).
static Vec4 multiply(Vec4 v, const Mat4& m) {
    Vec4 result;
    for (int column = 0; column < 4; ++column)
        for (int row = 0; row < 4; ++row) result[column] += v[row] * m.c[column][row];
    return result;
}

// A * B: column j of the result is A applied to column j of B.
static Mat4 multiply(const Mat4& a, const Mat4& b) {
    Mat4 result;
    for (int column = 0; column < 4; ++column) {
        Vec4 applied = multiply(a, b.column(column));
        for (int row = 0; row < 4; ++row) result.c[column][row] = applied[row];
    }
    return result;
}

static Mat4 transposed(const Mat4& m) {
    Mat4 result;
    for (int column = 0; column < 4; ++column)
        for (int row = 0; row < 4; ++row) result.c[column][row] = m.c[row][column];
    return result;
}

static bool close(float actual, float expected, float tolerance) {
    if (actual == expected) return true;
    if (std::isnan(actual) || std::isnan(expected)) return false;
    return std::fabs(actual - expected) <= tolerance * std::max(1.0f, std::fabs(expected));
}

static bool close(const float* actual, Vec4 expected, float tolerance) {
    return close(actual[0], expected.x, tolerance) && close(actual[1], expected.y, tolerance)
        && close(actual[2], expected.z, tolerance) && close(actual[3], expected.w, tolerance);
}

static std::string describe(const float* actual, Vec4 expected) {
    return format("got (%g, %g, %g, %g), expected (%g, %g, %g, %g)", actual[0], actual[1], actual[2], actual[3],
                  expected.x, expected.y, expected.z, expected.w);
}

// Draws the probe quad over a float target and returns one row of results.
static std::vector<float> runProbe(const Pipeline& pipeline, UINT probes, const ComPtr<ID3D11Buffer>& uniforms) {
    Target target = makeTarget(probes, 1, DXGI_FORMAT_R32G32B32A32_FLOAT);
    beginPass(target, pipeline, -1.0f, D3D11_PRIMITIVE_TOPOLOGY_TRIANGLESTRIP);
    setPixelConstants(0, uniforms);
    g_context->Draw(4, 0);
    return readBack<float>(target);
}

// MARK: Check 1: the matrix convention, by value

static void checkMatrixConvention() {
    Pipeline pipeline = makePipeline("probes\\probe_quad.hlsl", "probes\\matrix_probe.hlsl");

    // The bytes a Swift MatrixUniforms { simd_float4x4 m, n; SIMD4<Float> v; simd_float3x3 r } holds.
    Mat4 m, n;
    for (int column = 0; column < 4; ++column)
        for (int row = 0; row < 4; ++row) m.c[column][row] = static_cast<float>(column * 4 + row + 1);
    const float nValues[4][4] = { { 1, 0, 2, 0 }, { 0, 1, 0, 3 }, { -1, 0, 1, 0 }, { 2, -2, 0, 1 } };
    memcpy(n.c, nValues, sizeof(nValues));
    Vec4 v = { 1, 2, 3, 4 };
    const float r[3][3] = { { 2, 0, 1 }, { 1, 3, 0 }, { 0, 1, 4 } };   // r[column][row]

    float bytes[48];
    for (float& value : bytes) value = 999.0f;   // padding must never be read
    memcpy(bytes, m.c, 64);
    memcpy(bytes + 16, n.c, 64);
    memcpy(bytes + 32, &v, 16);
    for (int column = 0; column < 3; ++column) memcpy(bytes + 36 + column * 4, r[column], 12);   // columns 16 bytes apart
    static_assert(sizeof(bytes) == 192, "MatrixUniforms is 192 bytes in Metal");

    std::vector<float> pixels = runProbe(pipeline, 14, makeConstantBuffer(bytes, sizeof(bytes)));
    auto probe = [&](int index, const char* what, Vec4 expected) {
        const float* actual = &pixels[index * 4];
        report(close(actual, expected, 0.0f), std::string("matrix: ") + what, describe(actual, expected));
    };

    // By hand: M has columns (1,2,3,4) (5,6,7,8) (9,10,11,12) (13,14,15,16) and v = (1,2,3,4).
    // M v = 1 c0 + 2 c1 + 3 c2 + 4 c3; v M = (v.c0, v.c1, v.c2, v.c3).
    probe(0, "M * v", { 90, 100, 110, 120 });
    probe(1, "v * M", { 30, 70, 110, 150 });
    probe(3, "M[1] is column 1", { 5, 6, 7, 8 });
    probe(4, "M[column][row]", { 9, 3, 14, 8 });
    // The same two again from the reference arithmetic, then the rest.
    probe(0, "M * v (reference)", multiply(m, v));
    probe(1, "v * M (reference)", multiply(v, m));
    probe(2, "(M * N) * v", multiply(multiply(m, n), v));
    probe(5, "transpose(M) * v", multiply(transposed(m), v));
    Mat4 built;
    for (int column = 0; column < 4; ++column) memcpy(built.c[column], m.c[3 - column], 16);
    probe(6, "float4x4(columns) * v", multiply(built, v));
    // r v.xyz = 1 (2,0,1) + 2 (1,3,0) + 3 (0,1,4) = (4, 9, 13); det r = 2 (12 - 0) - 1 (0 - 1) + 0 = 25.
    probe(7, "float3x3 * v.xyz, determinant", { 4, 9, 13, 25 });
    probe(8, "M *= N, column 2", multiply(m, n).column(2));
    probe(9, "v *= M", multiply(v, m));
    probe(10, "(M * 2)[1] + (M + N)[3]", m.column(1) * 2.0f + (m.column(3) + n.column(3)));
    // float2x2(1,2,3,4) has columns (1,2) and (3,4): times (1,10) is (31,42); column 1 is (3,4).
    probe(11, "float2x2 from scalars", { 31, 42, 3, 4 });
    probe(12, "float3x3(2) is diagonal", { 2, 4, 6, 2 });
    // float2x3 with columns (1,2,3) and (5,6,7), times (1,2): (11, 14, 17).
    probe(13, "float2x3 * float2", { 11, 14, 17, 0 });
}

// MARK: Check 2: buffer layout

static void checkBufferLayout() {
    Pipeline pipeline = makePipeline("probes\\probe_quad.hlsl", "probes\\layout_probe.hlsl");

    // Offsets by Metal's rules, worked out by hand (and compared with the
    // translator's own layout calculation in LayoutTests.swift):
    //   a float 0 | b float3 16 | c float 32 | d packed_float3 36 | e float2 48 | f int 56 | g uint 60
    //   m float4x4 64 | n float3x3 128 | h int4 176 | i float2 192 | j float 200 | k uint2 208 | l float 216
    //   size 224
    uint8_t bytes[224];
    memset(bytes, 0xCD, sizeof(bytes));   // padding must never be read
    auto putFloats = [&](size_t offset, std::initializer_list<float> values) {
        for (float value : values) { memcpy(bytes + offset, &value, 4); offset += 4; }
    };
    auto putInts = [&](size_t offset, std::initializer_list<int32_t> values) {
        for (int32_t value : values) { memcpy(bytes + offset, &value, 4); offset += 4; }
    };
    putFloats(0, { 1.5f });
    putFloats(16, { 2.0f, 3.0f, 4.0f });
    putFloats(32, { 5.5f });
    putFloats(36, { 6.0f, 7.0f, 8.0f });
    putFloats(48, { 9.0f, 10.0f });
    putInts(56, { -7 });
    uint32_t g = 3000000000u;
    memcpy(bytes + 60, &g, 4);
    for (int column = 0; column < 4; ++column) putFloats(64 + column * 16, { 100.0f + column * 10, 101.0f + column * 10, 102.0f + column * 10, 103.0f + column * 10 });
    for (int column = 0; column < 3; ++column) putFloats(128 + column * 16, { 200.0f + column * 10, 201.0f + column * 10, 202.0f + column * 10 });
    putInts(176, { -1, 2, -3, 4 });
    putFloats(192, { 11.0f, 12.0f });
    putFloats(200, { 13.0f });
    putInts(208, { 14, 15 });
    putFloats(216, { 16.0f });

    std::vector<float> pixels = runProbe(pipeline, 13, makeConstantBuffer(bytes, sizeof(bytes)));
    auto probe = [&](int index, const char* what, Vec4 expected) {
        const float* actual = &pixels[index * 4];
        report(close(actual, expected, 0.0f), std::string("layout: ") + what, describe(actual, expected));
    };
    probe(0, "floats a, c, j, l", { 1.5f, 5.5f, 13.0f, 16.0f });
    probe(1, "float3 b at 16", { 2, 3, 4, 0 });
    probe(2, "packed_float3 d at 36", { 6, 7, 8, 0 });
    probe(3, "float2 e at 48 and i at 192", { 9, 10, 11, 12 });
    probe(4, "int f, uint g, uint2 k", { -7.0f, 3000000000.0f, 14, 15 });
    probe(5, "int4 h at 176", { -1, 2, -3, 4 });
    for (int column = 0; column < 4; ++column) {
        probe(6 + column, format("float4x4 m column %d", column).c_str(),
              { 100.0f + column * 10, 101.0f + column * 10, 102.0f + column * 10, 103.0f + column * 10 });
    }
    for (int column = 0; column < 3; ++column) {
        probe(10 + column, format("float3x3 n column %d", column).c_str(),
              { 200.0f + column * 10, 201.0f + column * 10, 202.0f + column * 10, 0 });
    }
}

// MARK: Textures: read() and the size queries

static void checkTextureAccess() {
    Pipeline pipeline = makePipeline("probes\\probe_quad.hlsl", "probes\\texture_probe.hlsl");
    // A 7 x 3 texture whose texel (x, y) holds (x, y, 10 x + y, 1).
    const UINT width = 7, height = 3;
    std::vector<float> texels(width * height * 4);
    for (UINT y = 0; y < height; ++y)
        for (UINT x = 0; x < width; ++x) {
            const float texel[4] = { static_cast<float>(x), static_cast<float>(y), static_cast<float>(10 * x + y), 1.0f };
            memcpy(&texels[(y * width + x) * 4], texel, 16);
        }
    Target target = makeTarget(4, 1, DXGI_FORMAT_R32G32B32A32_FLOAT);
    beginPass(target, pipeline, -1.0f, D3D11_PRIMITIVE_TOPOLOGY_TRIANGLESTRIP);
    setPixelResource(1, makeTexture(width, height, DXGI_FORMAT_R32G32B32A32_FLOAT, texels.data(), width * 16));   // [[texture(1)]]: t1
    g_context->Draw(4, 0);
    std::vector<float> pixels = readBack<float>(target);
    Vec4 size = { 7, 3, 0, 0 };
    report(close(&pixels[0], size, 0.0f), "texture: get_width() and get_height()", describe(&pixels[0], size));
    bool texelsMatch = true;
    for (int probe = 1; probe < 4; ++probe) {
        Vec4 expected = { static_cast<float>(probe), 2, static_cast<float>(10 * probe + 2), 1 };
        texelsMatch = texelsMatch && close(&pixels[probe * 4], expected, 0.0f);
    }
    report(texelsMatch, "texture: read(uint2) returns texels (1,2) (2,2) (3,2)", describe(&pixels[4], { 1, 2, 12, 1 }));
}

// MARK: Check 3: a vertex transformed by a known matrix lands on the expected pixel

// LAD's MaskUniforms, as Swift lays it out.
struct MaskUniforms {
    float modelViewProjection[4][4];   // [column][row]
    float remap[4];
    float channel[4];
    float localSectionPlane[4];
};
static_assert(sizeof(MaskUniforms) == 112, "MaskUniforms is 112 bytes");

static const UINT kMaskSize = 64;

static std::string litPixels(const std::vector<uint8_t>& pixels, UINT width, UINT height) {
    std::string list;
    for (UINT y = 0; y < height; ++y)
        for (UINT x = 0; x < width; ++x) {
            const uint8_t* p = &pixels[(y * width + x) * 4];
            if (p[0] || p[1] || p[2] || p[3]) list += format("(%u,%u)=%u,%u,%u,%u ", x, y, p[0], p[1], p[2], p[3]);
        }
    return list.empty() ? "none" : list;
}

static void checkVertexPlacement() {
    // LAD's own seed pipeline: cad_mask_vertex pulls packed_float3 positions
    // through a pointer and multiplies by modelViewProjection.
    Pipeline pipeline = makePipeline("corpus\\cad_mask_vertex.hlsl", "corpus\\cad_mask_fragment.hlsl");

    // Scale by (1/4, 1/2, 1), then translate by (0.40625, 1.71875, 0.5), with w = 2.
    // In column-major storage the translation is column 3. Read as its
    // transpose, the same bytes would put the translation into w instead.
    MaskUniforms uniforms = {};
    uniforms.modelViewProjection[0][0] = 0.25f;
    uniforms.modelViewProjection[1][1] = 0.5f;
    uniforms.modelViewProjection[2][2] = 1.0f;
    uniforms.modelViewProjection[3][0] = 0.40625f;
    uniforms.modelViewProjection[3][1] = 1.71875f;
    uniforms.modelViewProjection[3][2] = 0.5f;
    uniforms.modelViewProjection[3][3] = 2.0f;
    const float remap[4] = { -1, -1, 1, 1 };            // the whole viewport
    const float channel[4] = { 1, 0, 1, 1 };
    const float visible[4] = { 0, 0, 0, -1 };           // section distance -1: kept
    memcpy(uniforms.remap, remap, 16);
    memcpy(uniforms.channel, channel, 16);
    memcpy(uniforms.localSectionPlane, visible, 16);

    // Three points. For p = (0.5, -1, 0.25): clip = (0.125 + 0.40625, -0.5 + 1.71875, 0.75, 2)
    // = (0.53125, 1.21875, 0.75, 2), NDC (0.265625, 0.609375). On a 64-pixel target that is
    // x = (0.265625 + 1) * 32 = 40.5 and y = (1 - 0.609375) * 32 = 12.5: the centre of pixel (40, 12).
    // Likewise (-4.5, -5.75) lands on (20, 50) and (-8.25, -0.125) on (5, 5).
    const float positions[9] = { 0.5f, -1.0f, 0.25f, -4.5f, -5.75f, 0.25f, -8.25f, -0.125f, 0.25f };
    ComPtr<ID3D11ShaderResourceView> positionBuffer = makeStructuredBuffer(positions, 12, 3);
    typedef std::pair<UINT, UINT> Pixel;
    const Pixel landing[3] = { { 40, 12 }, { 20, 50 }, { 5, 5 } };

    auto run = [&](const MaskUniforms& data, const std::vector<uint32_t>* indices, UINT count = 3, UINT start = 0) {
        Target target = makeTarget(kMaskSize, kMaskSize, DXGI_FORMAT_R8G8B8A8_UNORM);
        beginPass(target, pipeline, 0.0f, D3D11_PRIMITIVE_TOPOLOGY_POINTLIST);
        ComPtr<ID3D11Buffer> constants = makeConstantBuffer(&data, sizeof(data));
        setVertexResource(96, positionBuffer);    // Metal buffer(0) read through a pointer: t96
        setVertexConstants(1, constants);          // Metal buffer(1): b1
        setPixelConstants(1, constants);
        if (indices) {
            ComPtr<ID3D11Buffer> indexBuffer = makeIndexBuffer(*indices);
            g_context->IASetIndexBuffer(indexBuffer.Get(), DXGI_FORMAT_R32_UINT, 0);
            g_context->DrawIndexed(static_cast<UINT>(indices->size()), 0, 0);
        } else {
            g_context->Draw(count, start);
        }
        return readBack<uint8_t>(target);
    };
    // Exactly the listed pixels must carry the channel colour (1, 0, 1, 1); every other pixel stays clear.
    auto verify = [&](const std::vector<uint8_t>& pixels, const std::vector<Pixel>& expected, const char* name) {
        size_t lit = 0;
        for (size_t i = 0; i < pixels.size(); i += 4) lit += (pixels[i] || pixels[i + 1] || pixels[i + 2] || pixels[i + 3]) ? 1 : 0;
        bool ok = lit == expected.size();
        for (const Pixel& pixel : expected) {
            const uint8_t* p = &pixels[(pixel.second * kMaskSize + pixel.first) * 4];
            ok = ok && p[0] == 255 && p[1] == 0 && p[2] == 255 && p[3] == 255;
        }
        report(ok, name, "lit pixels: " + litPixels(pixels, kMaskSize, kMaskSize));
    };

    verify(run(uniforms, nullptr), { landing[0], landing[1], landing[2] }, "placement: three points land on (40,12) (20,50) (5,5)");

    // Indexed, as LAD draws faces and edges: the vertex id is the index value.
    std::vector<uint32_t> indices = { 2, 0 };
    verify(run(uniforms, &indices), { landing[2], landing[0] }, "placement: indexed draw pulls vertices 2 and 0 only");

    // cad_mask_clip's remap stretches an NDC sub-rectangle of the frame over the pass viewport.
    // Take the rectangle with centre (-83/128, 83/128) and half extent 1/2. In pixels that doubles
    // every coordinate and adds 10.5: a point at pixel centre p + 0.5 moves to 2 (p + 0.5) + 9.5 = 2p + 10.5.
    // So (5,5) moves to the centre of (20,20), while (40,12) and (20,50) leave the 64-pixel target.
    MaskUniforms remapped = uniforms;
    const float rectangle[4] = { -1.1484375f, 0.1484375f, -0.1484375f, 1.1484375f };
    memcpy(remapped.remap, rectangle, 16);
    verify(run(remapped, nullptr), { Pixel(20, 20) }, "placement: remap moves (5,5) to (20,20) and the others off the target");

    // A positive section distance discards every fragment.
    MaskUniforms clipped = uniforms;
    const float hidden[4] = { 0, 0, 0, 1 };
    memcpy(clipped.localSectionPlane, hidden, 16);
    verify(run(clipped, nullptr), {}, "placement: discard_fragment() removes points beyond the section plane");

    // Not a check of the translator but a fact the Metal layer must handle. Metal's [[vertex_id]]
    // counts from the draw's vertexStart; Direct3D's SV_VertexID counts from 0 whatever the start
    // vertex. A draw of one vertex starting at vertex 2 therefore pulls positions[0], not positions[2].
    // LAD always starts at 0, so it is unaffected.
    verify(run(uniforms, nullptr, 1, 2), { landing[0] },
           "difference: Draw(1 vertex, start 2) has SV_VertexID 0 and lands on (40,12); Metal's vertex_id would be 2");
}

// MARK: Check 4: stage plumbing

static void checkStagePlumbing() {
    Pipeline varyings = makePipeline("probes\\plumbing_vertex.hlsl", "probes\\plumbing_fragment.hlsl");
    Pipeline position = makePipeline("probes\\plumbing_vertex.hlsl", "probes\\position_fragment.hlsl");

    // `const device float3 *`: 16 bytes per element in Metal. The fourth float is padding.
    const float positions[8] = { 0.5f, -1.0f, 0.25f, 777.0f, -4.5f, -5.75f, 0.25f, 777.0f };
    ComPtr<ID3D11ShaderResourceView> positionBuffer = makeStructuredBuffer(positions, 16, 2);
    float transform[4][4] = {};
    transform[0][0] = 0.25f;
    transform[1][1] = 0.5f;
    transform[2][2] = 1.0f;
    transform[3][0] = 0.40625f;
    transform[3][1] = 1.71875f;
    transform[3][2] = 0.5f;
    transform[3][3] = 2.0f;
    ComPtr<ID3D11Buffer> constants = makeConstantBuffer(transform, sizeof(transform));

    auto run = [&](const Pipeline& pipeline) {
        Target target = makeTarget(kMaskSize, kMaskSize, DXGI_FORMAT_R32G32B32A32_FLOAT);
        beginPass(target, pipeline, 0.0f, D3D11_PRIMITIVE_TOPOLOGY_POINTLIST);
        setVertexResource(96, positionBuffer);
        setVertexConstants(1, constants);
        g_context->Draw(2, 0);
        return readBack<float>(target);
    };
    std::vector<float> pixels = run(varyings);
    // uv = position.xy, tag = vertex id + 7, and Metal's position.w is 1/w = 0.5.
    Vec4 first = { 0.5f, -1.0f, 7.0f, 0.5f };
    Vec4 second = { -4.5f, -5.75f, 8.0f, 0.5f };
    report(close(&pixels[(12 * kMaskSize + 40) * 4], first, 0.0f), "plumbing: varyings, flat int and 1/w at (40,12)",
           describe(&pixels[(12 * kMaskSize + 40) * 4], first));
    report(close(&pixels[(50 * kMaskSize + 20) * 4], second, 0.0f), "plumbing: varyings, flat int and 1/w at (20,50)",
           describe(&pixels[(50 * kMaskSize + 20) * 4], second));

    pixels = run(position);
    // Window position: pixel centre, depth 0.75 / 2, and 1/w.
    Vec4 window = { 40.5f, 12.5f, 0.375f, 0.5f };
    report(close(&pixels[(12 * kMaskSize + 40) * 4], window, 1.0e-6f), "plumbing: fragment [[position]] is (x + 0.5, y + 0.5, depth, 1/w)",
           describe(&pixels[(12 * kMaskSize + 40) * 4], window));

    // A fragment input that names fewer members than the vertex function produces: position and
    // uv, but not tag. The vertex output is (uv, tag, position); the fragment input is (uv, position).
    // The varyings agree register for register, and the rasterizer supplies the position wherever
    // the pixel shader declares it.
    Pipeline shortInput = makePipeline("probes\\plumbing_vertex.hlsl", "probes\\short_fragment.hlsl");
    pixels = run(shortInput);
    Vec4 byName = { 0.5f, -1.0f, 40.5f, 12.5f };
    report(close(&pixels[(12 * kMaskSize + 40) * 4], byName, 0.0f), "plumbing: a fragment input naming a leading run of the varyings links",
           describe(&pixels[(12 * kMaskSize + 40) * 4], byName));
}

// MARK: Checks 5 to 7: LAD's full-screen passes

// LAD's HighlightUniforms, as Swift lays it out: five SIMD4<Float>, four Float, one SIMD4<Int32>.
struct HighlightUniforms {
    float selected[4];
    float hover[4];
    float hoverHalo[4];
    float ink[4];
    float background[4];
    float referenceHeight;
    float verticesEnabled;
    float hasHighlights;
    float frameHeight;
    int32_t highlightArea[4];
};
static_assert(sizeof(HighlightUniforms) == 112, "HighlightUniforms is 112 bytes");

struct Image {
    UINT width = 0, height = 0;
    std::vector<float> data;
    Image(UINT w, UINT h) : width(w), height(h), data(static_cast<size_t>(w) * h * 4, 0.0f) {}
    Vec4 at(int x, int y) const {
        if (x < 0 || y < 0 || x >= static_cast<int>(width) || y >= static_cast<int>(height)) return {};
        const float* p = &data[(static_cast<size_t>(y) * width + x) * 4];
        return { p[0], p[1], p[2], p[3] };
    }
    void set(int x, int y, Vec4 value) { memcpy(&data[(static_cast<size_t>(y) * width + x) * 4], &value, 16); }
    ComPtr<ID3D11ShaderResourceView> texture() const {
        return makeTexture(width, height, DXGI_FORMAT_R32G32B32A32_FLOAT, data.data(), width * 16);
    }
};

static float saturate(float value) { return std::min(1.0f, std::max(0.0f, value)); }
static float mix(float a, float b, float t) { return a + (b - a) * t; }

// cad_quad with `rect`, then one fragment function, over `target`.
static void drawQuadPass(const Target& target, const Pipeline& pipeline, const float rect[4], float clear) {
    beginPass(target, pipeline, clear, D3D11_PRIMITIVE_TOPOLOGY_TRIANGLESTRIP);
    setVertexConstants(0, makeConstantBuffer(rect, 16));
}

static void checkContourPass() {
    Pipeline pipeline = makePipeline("corpus\\cad_quad.hlsl", "corpus\\cad_contour.hlsl");
    const UINT size = 16;

    // A coverage mask: a filled block in red, an L shape in green. Both reach
    // the edges of the 12 x 13 region below and stop there. The shader clamps
    // its neighbour reads to the region, so no outline may appear on those edges.
    std::vector<uint8_t> mask(size * size * 4, 0);
    auto covered = [&](int x, int y, int channel) { return mask[(y * size + x) * 4 + channel] >= 128; };
    for (int y = 0; y < static_cast<int>(size); ++y)
        for (int x = 0; x < static_cast<int>(size); ++x) {
            if (x >= 3 && x <= 11 && y >= 0 && y <= 7) mask[(y * size + x) * 4 + 0] = 255;
            if ((x >= 0 && x <= 10 && y >= 9 && y <= 12) || (x >= 0 && x <= 3 && y >= 4 && y <= 12)) mask[(y * size + x) * 4 + 1] = 255;
        }
    ComPtr<ID3D11ShaderResourceView> maskTexture = makeTexture(size, size, DXGI_FORMAT_R8G8B8A8_UNORM, mask.data(), size * 4);

    // The quad covers pixel columns 2..13 and rows 1..13: NDC x -0.75..0.75, y -0.75..0.875.
    const float rect[4] = { -0.75f, -0.75f, 0.75f, 0.875f };
    // `region` is (origin x, origin y, width, height) of the batch inside the mask.
    const int32_t region[4] = { 2, 1, 12, 13 };

    Target target = makeTarget(size, size, DXGI_FORMAT_R8G8B8A8_UNORM);
    drawQuadPass(target, pipeline, rect, 1.0f);
    setPixelResource(0, maskTexture);
    setPixelConstants(0, makeConstantBuffer(region, sizeof(region)));
    g_context->Draw(4, 0);
    std::vector<uint8_t> pixels = readBack<uint8_t>(target);

    // From the Metal source: coverage minus its four-neighbour interior, with reads clamped to the region.
    int mismatches = 0;
    std::string firstMismatch;
    for (int y = 0; y < static_cast<int>(size); ++y)
        for (int x = 0; x < static_cast<int>(size); ++x) {
            uint8_t expected[4] = { 255, 255, 255, 255 };   // the clear colour, outside the quad
            if (x >= 2 && x < 14 && y >= 1 && y < 14) {
                int lastX = region[2] - 1, lastY = region[3] - 1;
                int px = std::min(std::max(x - region[0], 0), lastX);
                int py = std::min(std::max(y - region[1], 0), lastY);
                for (int channel = 0; channel < 2; ++channel) {
                    bool here = covered(px, py, channel);
                    bool interior = here && covered(std::max(px - 1, 0), py, channel) && covered(std::min(px + 1, lastX), py, channel)
                        && covered(px, std::max(py - 1, 0), channel) && covered(px, std::min(py + 1, lastY), channel);
                    expected[channel] = (here && !interior) ? 255 : 0;
                }
                expected[2] = 0;
                expected[3] = 0;
            }
            const uint8_t* actual = &pixels[(y * size + x) * 4];
            if (memcmp(actual, expected, 4) != 0) {
                if (mismatches++ == 0) {
                    firstMismatch = format("first at (%d,%d): got %u,%u,%u,%u expected %u,%u,%u,%u", x, y, actual[0], actual[1],
                                           actual[2], actual[3], expected[0], expected[1], expected[2], expected[3]);
                }
            }
        }
    report(mismatches == 0, "pass: cad_quad + cad_contour matches the reference on all 256 pixels",
           mismatches == 0 ? "" : format("%d mismatches, ", mismatches) + firstMismatch);

    // Not a check of the translator but a fact the Metal layer must handle. cad_quad's strip is
    // counter-clockwise. Direct3D's default rasterizer state culls it; Metal's default is no culling.
    drawQuadPass(target, pipeline, rect, 1.0f);
    g_context->RSSetState(nullptr);
    setPixelResource(0, maskTexture);
    setPixelConstants(0, makeConstantBuffer(region, sizeof(region)));
    g_context->Draw(4, 0);
    pixels = readBack<uint8_t>(target);
    bool untouched = std::all_of(pixels.begin(), pixels.end(), [](uint8_t value) { return value == 255; });
    report(untouched, "difference: under Direct3D's default rasterizer state cad_quad is culled and draws nothing");
}

static float highlightScale(const HighlightUniforms& u) {
    return std::min(8.0f, std::max(0.125f, u.frameHeight / std::max(u.referenceHeight, 1.0f)));
}

static int highlightRadius(float scale, const HighlightUniforms& u) {
    float maximumRadius = u.verticesEnabled > 0.5f ? 6.0f : 2.75f;
    return std::min(49, static_cast<int>(std::ceil(maximumRadius * scale + 0.5f)));
}

// cad_highlight_horizontal, from the Metal source.
static Image referenceHorizontal(const Image& seeds, const HighlightUniforms& u, UINT width, UINT height) {
    Image result(width, height);
    for (int y = 0; y < static_cast<int>(height); ++y)
        for (int x = 0; x < static_cast<int>(width); ++x) {
            int lastColumn = u.highlightArea[2] - u.highlightArea[0];
            float scale = highlightScale(u);
            bool verticesEnabled = u.verticesEnabled > 0.5f;
            int radius = highlightRadius(scale, u);
            Vec4 best = { 65504.0f, 65504.0f, 65504.0f, 65504.0f };
            int first = std::max(-radius, -x);
            int last = std::min(radius, lastColumn - x);
            for (int dx = first; dx <= last; ++dx) {
                Vec4 seed = seeds.at(x + dx, y);
                float distance = static_cast<float>(dx) * static_cast<float>(dx);
                if (seed.x > 0.01f) best.x = std::min(best.x, distance);
                if (seed.y > 0.01f) best.y = std::min(best.y, distance);
                if (verticesEnabled) {
                    if (seed.z > 0.01f) best.z = std::min(best.z, distance);
                    if (seed.w > 0.01f) best.w = std::min(best.w, distance);
                }
            }
            result.set(x, y, best);
        }
    return result;
}

// cad_distances and cad_highlight, from the Metal source.
static Vec4 referenceHighlight(int localX, int localY, const Image& horizontal, float scale, const HighlightUniforms& u) {
    int radius = highlightRadius(scale, u);
    int lastRow = u.highlightArea[3] - u.highlightArea[1];
    int first = std::max(-radius, -localY);
    int last = std::min(radius, lastRow - localY);
    Vec4 best = { 65504.0f, 65504.0f, 65504.0f, 65504.0f };
    for (int dy = first; dy <= last; ++dy) {
        Vec4 sample = horizontal.at(localX, localY + dy);
        float squared = static_cast<float>(dy) * static_cast<float>(dy);
        for (int i = 0; i < 4; ++i) best[i] = std::min(best[i], sample[i] + squared);
    }
    Vec4 distance = { std::sqrt(best.x), std::sqrt(best.y), std::sqrt(best.z), std::sqrt(best.w) };

    float color[3] = { 0, 0, 0 };
    float transmittance = 1.0f;
    auto layer = [&](const float* style, float coverage) {
        float alpha = coverage * style[3];
        for (int i = 0; i < 3; ++i) color[i] = mix(color[i], style[i], alpha);
        transmittance *= 1.0f - alpha;
    };
    bool verticesEnabled = u.verticesEnabled > 0.5f;
    layer(u.hoverHalo, saturate(2.5f * scale + 0.5f - distance.y));
    layer(u.hover, saturate(1.5f * scale + 0.5f - distance.y));
    if (verticesEnabled) {
        layer(u.hoverHalo, saturate(5.5f * scale + 0.5f - distance.w));
        layer(u.hover, saturate(3.5f * scale + 0.5f - distance.w));
    }
    layer(u.ink, saturate(2.75f * scale + 0.5f - distance.x));
    layer(u.selected, saturate(2.0f * scale + 0.5f - distance.x));
    if (verticesEnabled) {
        layer(u.ink, saturate(6.0f * scale + 0.5f - distance.z));
        layer(u.selected, saturate(4.5f * scale + 0.5f - distance.z));
    }
    return { color[0], color[1], color[2], 1.0f - transmittance };
}

static int compareImages(const std::vector<float>& actual, const Image& expected, float tolerance, std::string& firstMismatch) {
    int mismatches = 0;
    for (UINT y = 0; y < expected.height; ++y)
        for (UINT x = 0; x < expected.width; ++x) {
            const float* got = &actual[(static_cast<size_t>(y) * expected.width + x) * 4];
            Vec4 want = expected.at(static_cast<int>(x), static_cast<int>(y));
            if (!close(got, want, tolerance) && mismatches++ == 0) firstMismatch = format("first at (%u,%u): ", x, y) + describe(got, want);
        }
    return mismatches;
}

static void checkHighlightPasses() {
    const UINT size = 24;
    const float fullScreen[4] = { -1, -1, 1, 1 };

    HighlightUniforms u = {};
    const float selected[4] = { 0.9f, 0.6f, 0.2f, 1.0f };
    const float hover[4] = { 0.95f, 0.7f, 0.4f, 0.9f };
    const float hoverHalo[4] = { 1.0f, 0.9f, 0.8f, 0.5f };
    const float ink[4] = { 0.02f, 0.03f, 0.05f, 0.8f };
    const float background[4] = { 0.07f, 0.09f, 0.11f, 1.0f };
    memcpy(u.selected, selected, 16);
    memcpy(u.hover, hover, 16);
    memcpy(u.hoverHalo, hoverHalo, 16);
    memcpy(u.ink, ink, 16);
    memcpy(u.background, background, 16);
    u.referenceHeight = 24.0f;
    u.verticesEnabled = 1.0f;
    u.hasHighlights = 1.0f;
    u.frameHeight = 18.0f;                 // scale 0.75
    const int32_t area[4] = { 0, 0, 23, 23 };
    memcpy(u.highlightArea, area, 16);
    ComPtr<ID3D11Buffer> constants = makeConstantBuffer(&u, sizeof(u));

    // Seeds: RG are selected and hovered edges, BA selected and hovered vertices.
    Image seeds(size, size);
    for (int i = 4; i < 20; ++i) seeds.set(i, 6, { 1, 0, 0, 0 });        // a selected edge
    for (int i = 3; i < 15; ++i) seeds.set(12, i + 6, { 0, 1, 0, 0 });   // a hovered edge crossing below it
    seeds.set(19, 6, { 1, 0, 1, 0 });                                    // a selected vertex at the edge's end
    seeds.set(5, 17, { 0, 0, 0, 1 });                                    // a hovered vertex

    // Pass one: cad_highlight_horizontal.
    Pipeline horizontalPipeline = makePipeline("corpus\\cad_quad.hlsl", "corpus\\cad_highlight_horizontal.hlsl");
    Target horizontalTarget = makeTarget(size, size, DXGI_FORMAT_R32G32B32A32_FLOAT);
    drawQuadPass(horizontalTarget, horizontalPipeline, fullScreen, -1.0f);
    setPixelResource(0, seeds.texture());
    setPixelConstants(0, constants);
    g_context->Draw(4, 0);
    std::vector<float> horizontalPixels = readBack<float>(horizontalTarget);
    Image horizontal = referenceHorizontal(seeds, u, size, size);
    std::string firstMismatch;
    int mismatches = compareImages(horizontalPixels, horizontal, 0.0f, firstMismatch);
    report(mismatches == 0, "pass: cad_quad + cad_highlight_horizontal matches the reference on all 576 pixels",
           mismatches == 0 ? "" : format("%d mismatches, ", mismatches) + firstMismatch);

    // Pass two: cad_translucent_composite, reading pass one's output as LAD does.
    Image accumulated(size, size), revealage(size, size), decorations(size, size);
    for (int y = 0; y < static_cast<int>(size); ++y)
        for (int x = 0; x < static_cast<int>(size); ++x) {
            bool face = x >= 6 && x < 18 && y >= 8 && y < 20;
            float weight = face ? 0.56f : 0.0f;
            accumulated.set(x, y, { 0.3f * weight, 0.5f * weight, 0.7f * weight, weight });
            revealage.set(x, y, { face ? 0.5184f : 1.0f, 0, 0, 0 });
            bool edge = y == 8 && x >= 6 && x < 18;
            decorations.set(x, y, edge ? Vec4{ 0.01f, 0.02f, 0.03f, 0.75f } : Vec4{});
        }
    Pipeline compositePipeline = makePipeline("corpus\\cad_quad.hlsl", "corpus\\cad_translucent_composite.hlsl");
    Target compositeTarget = makeTarget(size, size, DXGI_FORMAT_R32G32B32A32_FLOAT);
    drawQuadPass(compositeTarget, compositePipeline, fullScreen, -1.0f);
    setPixelResource(0, accumulated.texture());
    setPixelResource(1, revealage.texture());
    setPixelResource(2, decorations.texture());
    setPixelResource(3, horizontalTarget.resource);
    setPixelConstants(0, constants);
    g_context->Draw(4, 0);
    std::vector<float> compositePixels = readBack<float>(compositeTarget);

    Image expected(size, size);
    int highlighted = 0;
    for (int y = 0; y < static_cast<int>(size); ++y)
        for (int x = 0; x < static_cast<int>(size); ++x) {
            Vec4 sum = accumulated.at(x, y);
            float reveal = saturate(revealage.at(x, y).x);
            float coverage = 1.0f - reveal;
            float divisor = std::max(sum.w, 1.0e-5f);
            Vec4 result = { sum.x / divisor * coverage + u.background[0] * reveal, sum.y / divisor * coverage + u.background[1] * reveal,
                            sum.z / divisor * coverage + u.background[2] * reveal, coverage + u.background[3] * reveal };
            Vec4 decoration = decorations.at(x, y);
            result = decoration + result * (1.0f - saturate(decoration.w));
            bool inside = x >= u.highlightArea[0] && y >= u.highlightArea[1] && x <= u.highlightArea[2] && y <= u.highlightArea[3];
            if (u.hasHighlights > 0.5f && inside) {
                float scale = highlightScale(u);
                Vec4 highlight = referenceHighlight(x - u.highlightArea[0], y - u.highlightArea[1], horizontal, scale, u);
                if (highlight.w > 0.0f) ++highlighted;
                result = { highlight.x + result.x * (1.0f - highlight.w), highlight.y + result.y * (1.0f - highlight.w),
                           highlight.z + result.z * (1.0f - highlight.w), result.w };
            }
            expected.set(x, y, result);
        }
    mismatches = compareImages(compositePixels, expected, 2.0e-5f, firstMismatch);
    report(mismatches == 0 && highlighted > 40,
           "pass: cad_quad + cad_translucent_composite matches the reference on all 576 pixels",
           format("%d highlighted pixels", highlighted) + (mismatches == 0 ? "" : format(", %d mismatches, ", mismatches) + firstMismatch));
}

// MARK: Check 8: a SceneKit-style pass with spliced shader modifiers

// The host shader of SceneKitShaderHost.swift with two of LAD's modifiers
// spliced in: CADTranslucency's recessed-depth geometry modifier and
// CADSceneView's translucent fragment modifier. One triangle, with vertex
// attributes through an input layout, three constant buffers and a depth target.
static void checkSceneKitPass() {
    Pipeline pipeline = makePipeline("scenekit\\scn_vertex.hlsl", "scenekit\\scn_fragment.hlsl");

    struct Vertex {
        float position[3];
        float normal[3];
        float tangent[4];
        float color[4];
        float texcoords[4][2];
    };
    static_assert(sizeof(Vertex) == 88, "Vertex is 88 bytes");
    const D3D11_INPUT_ELEMENT_DESC elements[] = {
        { "ATTRIBUTE", 0, DXGI_FORMAT_R32G32B32_FLOAT, 0, 0, D3D11_INPUT_PER_VERTEX_DATA, 0 },
        { "ATTRIBUTE", 1, DXGI_FORMAT_R32G32B32_FLOAT, 0, 12, D3D11_INPUT_PER_VERTEX_DATA, 0 },
        { "ATTRIBUTE", 2, DXGI_FORMAT_R32G32B32A32_FLOAT, 0, 24, D3D11_INPUT_PER_VERTEX_DATA, 0 },
        { "ATTRIBUTE", 3, DXGI_FORMAT_R32G32B32A32_FLOAT, 0, 40, D3D11_INPUT_PER_VERTEX_DATA, 0 },
        { "ATTRIBUTE", 4, DXGI_FORMAT_R32G32_FLOAT, 0, 56, D3D11_INPUT_PER_VERTEX_DATA, 0 },
        { "ATTRIBUTE", 5, DXGI_FORMAT_R32G32_FLOAT, 0, 64, D3D11_INPUT_PER_VERTEX_DATA, 0 },
        { "ATTRIBUTE", 6, DXGI_FORMAT_R32G32_FLOAT, 0, 72, D3D11_INPUT_PER_VERTEX_DATA, 0 },
        { "ATTRIBUTE", 7, DXGI_FORMAT_R32G32_FLOAT, 0, 80, D3D11_INPUT_PER_VERTEX_DATA, 0 },
    };
    ComPtr<ID3D11InputLayout> inputLayout;
    must(g_device->CreateInputLayout(elements, 8, pipeline.vertexCode->GetBufferPointer(), pipeline.vertexCode->GetBufferSize(), &inputLayout),
         "CreateInputLayout");

    // A triangle two units in front of the camera, facing it, in one flat colour.
    Vertex vertices[3] = {};
    const float corners[3][3] = { { -1, -1, -2 }, { 1, -1, -2 }, { 0, 1, -2 } };
    for (int i = 0; i < 3; ++i) {
        memcpy(vertices[i].position, corners[i], 12);
        vertices[i].normal[2] = 1.0f;
        vertices[i].tangent[0] = 1.0f;
        vertices[i].tangent[3] = 1.0f;
        const float color[4] = { 0.2f, 0.4f, 0.6f, 1.0f };
        memcpy(vertices[i].color, color, 16);
    }
    D3D11_BUFFER_DESC vertexDescription = {};
    vertexDescription.ByteWidth = sizeof(vertices);
    vertexDescription.Usage = D3D11_USAGE_IMMUTABLE;
    vertexDescription.BindFlags = D3D11_BIND_VERTEX_BUFFER;
    D3D11_SUBRESOURCE_DATA vertexData = { vertices, 0, 0 };
    ComPtr<ID3D11Buffer> vertexBuffer;
    must(g_device->CreateBuffer(&vertexDescription, &vertexData, &vertexBuffer), "CreateBuffer(vertex)");

    // Model and view are the identity. The projection is orthographic with depth = -z / 10,
    // column-major: its third column is (0, 0, -0.1, 0). projection[3][3] is 1, which is how
    // LAD's modifier tells orthographic from perspective.
    Mat4 identity, projection, inverseProjection;
    for (int i = 0; i < 4; ++i) identity.c[i][i] = projection.c[i][i] = inverseProjection.c[i][i] = 1.0f;
    projection.c[2][2] = -0.1f;
    inverseProjection.c[2][2] = -10.0f;

    // SCNSceneBuffer, 352 bytes: four matrices, then ambient at 256, fog colour 272, fog parameters 288,
    // inverseResolution 304, viewportSize 320, times 336.
    float frame[88] = {};
    memcpy(frame + 0, identity.c, 64);
    memcpy(frame + 16, identity.c, 64);
    memcpy(frame + 32, projection.c, 64);
    memcpy(frame + 48, projection.c, 64);
    const float ambient[4] = { 0.25f, 0.25f, 0.25f, 1.0f };
    memcpy(frame + 64, ambient, 16);
    const UINT size = 33;   // odd, so that the centre pixel's centre is exactly NDC (0, 0)
    frame[76] = 1.0f / size;
    frame[77] = 1.0f / size;
    frame[80] = static_cast<float>(size);
    frame[81] = static_cast<float>(size);

    // SCNNodeBuffer, 512 bytes: seven matrices, then two float2x3 bounding boxes.
    float node[128] = {};
    for (int i = 0; i < 5; ++i) memcpy(node + i * 16, identity.c, 64);
    memcpy(node + 80, projection.c, 64);            // modelViewProjectionTransform
    memcpy(node + 96, inverseProjection.c, 64);     // inverseModelViewProjectionTransform

    Target target = makeTarget(size, size, DXGI_FORMAT_R32G32B32A32_FLOAT);
    D3D11_TEXTURE2D_DESC depthDescription = {};
    depthDescription.Width = size;
    depthDescription.Height = size;
    depthDescription.MipLevels = 1;
    depthDescription.ArraySize = 1;
    depthDescription.Format = DXGI_FORMAT_D32_FLOAT;
    depthDescription.SampleDesc.Count = 1;
    depthDescription.Usage = D3D11_USAGE_DEFAULT;
    depthDescription.BindFlags = D3D11_BIND_DEPTH_STENCIL;
    ComPtr<ID3D11Texture2D> depthTexture;
    ComPtr<ID3D11DepthStencilView> depthView;
    must(g_device->CreateTexture2D(&depthDescription, nullptr, &depthTexture), "CreateTexture2D(depth)");
    must(g_device->CreateDepthStencilView(depthTexture.Get(), nullptr, &depthView), "CreateDepthStencilView");

    // Draws with the given modifier arguments and returns the centre pixel's colour and depth.
    auto draw = [&](float depthRecess, float opacity, float* colorOut, float* cornerOut) {
        // scn_modifier_arguments: cadDepthRecess at 0 (geometry modifier), cadOpacity at 4 (fragment modifier).
        const float arguments[2] = { depthRecess, opacity };
        ComPtr<ID3D11Buffer> argumentBuffer = makeConstantBuffer(arguments, sizeof(arguments));
        ComPtr<ID3D11Buffer> frameBuffer = makeConstantBuffer(frame, sizeof(frame));
        ComPtr<ID3D11Buffer> nodeBuffer = makeConstantBuffer(node, sizeof(node));
        beginPass(target, pipeline, -1.0f, D3D11_PRIMITIVE_TOPOLOGY_TRIANGLELIST);
        ID3D11RenderTargetView* view = target.view.Get();
        g_context->OMSetRenderTargets(1, &view, depthView.Get());
        g_context->ClearDepthStencilView(depthView.Get(), D3D11_CLEAR_DEPTH, 1.0f, 0);
        g_context->IASetInputLayout(inputLayout.Get());
        ID3D11Buffer* rawVertexBuffer = vertexBuffer.Get();
        UINT stride = sizeof(Vertex), offset = 0;
        g_context->IASetVertexBuffers(0, 1, &rawVertexBuffer, &stride, &offset);
        for (UINT slot = 0; slot < 3; ++slot) {
            const ComPtr<ID3D11Buffer>& buffer = slot == 0 ? frameBuffer : slot == 1 ? nodeBuffer : argumentBuffer;
            setVertexConstants(slot, buffer);
            setPixelConstants(slot, buffer);
        }
        g_context->Draw(3, 0);

        std::vector<float> pixels = readBack<float>(target);
        memcpy(colorOut, &pixels[(16 * size + 16) * 4], 16);
        memcpy(cornerOut, &pixels[0], 16);
        D3D11_TEXTURE2D_DESC stagingDescription = depthDescription;
        stagingDescription.Usage = D3D11_USAGE_STAGING;
        stagingDescription.BindFlags = 0;
        stagingDescription.CPUAccessFlags = D3D11_CPU_ACCESS_READ;
        ComPtr<ID3D11Texture2D> staging;
        must(g_device->CreateTexture2D(&stagingDescription, nullptr, &staging), "CreateTexture2D(depth staging)");
        g_context->CopyResource(staging.Get(), depthTexture.Get());
        D3D11_MAPPED_SUBRESOURCE mapped = {};
        must(g_context->Map(staging.Get(), 0, D3D11_MAP_READ, 0, &mapped), "Map(depth)");
        float depth = 0;
        memcpy(&depth, static_cast<const uint8_t*>(mapped.pData) + 16 * mapped.RowPitch + 16 * 4, 4);
        g_context->Unmap(staging.Get(), 0);
        return depth;
    };

    // At the centre the surface faces the camera head on, so the stub lighting gives
    // diffuse * (ambient + 1) = (0.2, 0.4, 0.6) * 1.25 = (0.25, 0.5, 0.75) with alpha 1.
    // The translucent modifier multiplies the whole colour by cadOpacity = 0.5.
    float color[4], corner[4];
    float depth = draw(0.5f, 0.5f, color, corner);
    Vec4 expectedColor = { 0.125f, 0.25f, 0.375f, 0.5f };
    Vec4 clearColor = { -1, -1, -1, -1 };
    report(close(color, expectedColor, 1.0e-5f), "scenekit: translucent fragment modifier scales the lit colour by cadOpacity", describe(color, expectedColor));
    report(close(corner, clearColor, 0.0f), "scenekit: pixels outside the triangle keep the clear colour", describe(corner, clearColor));
    // The geometry modifier pushes the vertex 0.5 further from the eye in view space: z = -2.5, depth 0.25.
    report(close(depth, 0.25f, 1.0e-6f), "scenekit: recessed-depth geometry modifier moves depth from 0.2 to 0.25", format("got %.9g", depth));
    // And with no recess and full opacity the same shader gives the unmodified surface.
    depth = draw(0.0f, 1.0f, color, corner);
    Vec4 opaqueColor = { 0.25f, 0.5f, 0.75f, 1.0f };
    report(close(color, opaqueColor, 1.0e-5f) && close(depth, 0.2f, 1.0e-6f),
           "scenekit: with cadDepthRecess 0 and cadOpacity 1 the surface is unmodified at depth 0.2",
           describe(color, opaqueColor) + format(", depth %.9g", depth));
}

// MARK: Main

int main(int argc, char** argv) {
    bool warp = false;
    for (int i = 1; i < argc; ++i) {
        if (strcmp(argv[i], "--warp") == 0) warp = true; else g_directory = argv[i];
    }
    if (g_directory.empty()) fatal("usage: d3dcheck <directory of translated HLSL> [--warp]");

    const D3D_FEATURE_LEVEL wanted[] = { D3D_FEATURE_LEVEL_11_0 };
    D3D_FEATURE_LEVEL level = {};
    HRESULT result = E_FAIL;
    if (!warp) {
        result = D3D11CreateDevice(nullptr, D3D_DRIVER_TYPE_HARDWARE, nullptr, 0, wanted, 1, D3D11_SDK_VERSION, &g_device, &level, &g_context);
    }
    if (FAILED(result)) {
        warp = true;
        must(D3D11CreateDevice(nullptr, D3D_DRIVER_TYPE_WARP, nullptr, 0, wanted, 1, D3D11_SDK_VERSION, &g_device, &level, &g_context),
             "D3D11CreateDevice");
    }
    ComPtr<IDXGIDevice> dxgiDevice;
    ComPtr<IDXGIAdapter> adapter;
    DXGI_ADAPTER_DESC adapterDescription = {};
    if (SUCCEEDED(g_device.As(&dxgiDevice)) && SUCCEEDED(dxgiDevice->GetAdapter(&adapter))) adapter->GetDesc(&adapterDescription);
    printf("Direct3D 11 device: %ls (%s)\n", adapterDescription.Description, warp ? "software, WARP" : "hardware");

    D3D11_RASTERIZER_DESC rasterizer = {};
    rasterizer.FillMode = D3D11_FILL_SOLID;
    rasterizer.CullMode = D3D11_CULL_NONE;
    rasterizer.DepthClipEnable = TRUE;
    must(g_device->CreateRasterizerState(&rasterizer, &g_noCulling), "CreateRasterizerState");

    checkMatrixConvention();
    checkBufferLayout();
    checkTextureAccess();
    checkVertexPlacement();
    checkStagePlumbing();
    checkContourPass();
    checkHighlightPasses();
    checkSceneKitPass();

    printf("%d of %d checks passed\n", g_checks - g_failures, g_checks);
    return g_failures;
}
