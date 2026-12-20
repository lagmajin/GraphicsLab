#include "dx12.h"
#include "pngsave.h"
#include <d3d12sdklayers.h>
#include <d3dcompiler.h>
#pragma comment(lib, "d3dcompiler.lib")
#include "exr_pack.h"
#include <cfloat>
#include <chrono>
#include <cstdio>
#include <fstream>
static void tlog(const char* s) { std::ofstream f(".shaderlab_trace.txt", std::ios::app); f << "dx12: " << s << "\n"; }

static void throwHr(const char* what, HRESULT hr) {
  char buf[256];
  sprintf_s(buf, "%s failed: HRESULT 0x%08lX\n", what, (unsigned long)hr);
  OutputDebugStringA(buf);
}

static ComPtr<IDXGIAdapter1> preferredAdapter(IDXGIFactory6* factory) {
  ComPtr<IDXGIAdapter1> adapter;
  if (FAILED(factory->EnumAdapterByGpuPreference(0, DXGI_GPU_PREFERENCE_HIGH_PERFORMANCE,
                                                IID_PPV_ARGS(&adapter)))) return {};
  return adapter;
}

std::string Dx12Renderer::waveAdapterKey() {
  // Query exactly the adapter that init() would choose. On fallback to the
  // system default, skip persistent calibration instead of guessing a device.
  ComPtr<IDXGIFactory6> factory;
  if (FAILED(CreateDXGIFactory2(0,IID_PPV_ARGS(&factory)))) return {};
  auto adapter = preferredAdapter(factory.Get());
  DXGI_ADAPTER_DESC1 info{};
  LARGE_INTEGER driver{};
  if (!adapter || FAILED(adapter->GetDesc1(&info)) ||
      FAILED(adapter->CheckInterfaceSupport(__uuidof(IDXGIDevice), &driver)) ||
      !driver.QuadPart) return {};
  char id[128];
  sprintf_s(id,"%04x:%04x:%08x:%02x %u.%u.%u.%u",info.VendorId,info.DeviceId,
            info.SubSysId,info.Revision,HIWORD(driver.HighPart),LOWORD(driver.HighPart),
            HIWORD(driver.LowPart),LOWORD(driver.LowPart));
  return id;
}

bool Dx12Renderer::init(HWND hwnd, uint32_t w, uint32_t h) {
  hwnd_ = hwnd; w_ = w; h_ = h;
  UINT dxgiFactoryFlags = 0;
  {
    ComPtr<ID3D12Debug> dbg;
    if (SUCCEEDED(D3D12GetDebugInterface(IID_PPV_ARGS(&dbg)))) { dbg->EnableDebugLayer(); dxgiFactoryFlags = DXGI_CREATE_FACTORY_DEBUG; }
  }
  tlog("factory");
  ComPtr<IDXGIFactory6> factory;
  if (FAILED(CreateDXGIFactory2(dxgiFactoryFlags, IID_PPV_ARGS(&factory)))) return false;
  {
    if (auto adapter = preferredAdapter(factory.Get())) {
      if (FAILED(D3D12CreateDevice(adapter.Get(), D3D_FEATURE_LEVEL_11_0, IID_PPV_ARGS(&dev_)))) return false;
    } else if (FAILED(D3D12CreateDevice(nullptr, D3D_FEATURE_LEVEL_11_0, IID_PPV_ARGS(&dev_)))) return false;
  }
  tlog("device ok");
  if (requireWaveOps) {
    D3D12_FEATURE_DATA_D3D12_OPTIONS1 wave{};
    if (FAILED(dev_->CheckFeatureSupport(D3D12_FEATURE_D3D12_OPTIONS1,&wave,sizeof(wave))) ||
        !wave.WaveOps) {
      tlog("Selected shader requires DX12 WaveOps"); return false;
    }
  }
  if (inlineRays) {
    D3D12_FEATURE_DATA_D3D12_OPTIONS5 caps{};
    D3D12_FEATURE_DATA_SHADER_MODEL sm{D3D_SHADER_MODEL_6_5};
    if (FAILED(dev_->CheckFeatureSupport(D3D12_FEATURE_D3D12_OPTIONS5, &caps, sizeof(caps))) ||
        caps.RaytracingTier < D3D12_RAYTRACING_TIER_1_1 ||
        FAILED(dev_->CheckFeatureSupport(D3D12_FEATURE_SHADER_MODEL, &sm, sizeof(sm))) ||
        sm.HighestShaderModel < D3D_SHADER_MODEL_6_5) {
      tlog("DXR requires tier 1.1 and SM 6.5"); return false;
    }
  }
  D3D12_COMMAND_QUEUE_DESC qd{}; qd.Type = D3D12_COMMAND_LIST_TYPE_DIRECT;
  if (FAILED(dev_->CreateCommandQueue(&qd, IID_PPV_ARGS(&queue_)))) return false;
  if (FAILED(dev_->CreateFence(0, D3D12_FENCE_FLAG_NONE, IID_PPV_ARGS(&fence_)))) return false;
  fenceEvent_ = CreateEvent(nullptr, FALSE, FALSE, nullptr);

  tlog("queue/fence ok");
  DXGI_SWAP_CHAIN_DESC1 sd{};
  sd.Width = w; sd.Height = h; sd.Format = DXGI_FORMAT_R8G8B8A8_UNORM;
  sd.SampleDesc.Count = 1; sd.BufferUsage = DXGI_USAGE_RENDER_TARGET_OUTPUT;
  sd.BufferCount = kFrames; sd.SwapEffect = DXGI_SWAP_EFFECT_FLIP_DISCARD;
  ComPtr<IDXGISwapChain1> sc1;
  tlog("before swapchain");
  if (FAILED(factory->CreateSwapChainForHwnd(queue_.Get(), hwnd, &sd, nullptr, nullptr, &sc1))) return false;
  tlog("swapchain created");
  { char buf[128]; sprintf_s(buf, "backbuffer %ux%u", sd.Width, sd.Height); tlog(buf); }
  if (FAILED(sc1.As(&swap_))) return false;

  D3D12_DESCRIPTOR_HEAP_DESC rtv{};
  rtv.Type = D3D12_DESCRIPTOR_HEAP_TYPE_RTV; rtv.NumDescriptors = kFrames;
  if (FAILED(dev_->CreateDescriptorHeap(&rtv, IID_PPV_ARGS(&rtvHeap_)))) return false;
  createRtvs();

  // Single shader-visible heap: [0..kFrames-1] = sand SRVs, [kFrames..2*kFrames-1] = instance SRVs,
  // [2*kFrames] = atlas SRV, [2*kFrames+1] = scene triangles SRV, [2*kFrames+2] = BVH SRV.
  // (Two-heap SetDescriptorHeaps broke draws on this driver; one heap avoids it.)
  D3D12_DESCRIPTOR_HEAP_DESC cbv{};
  cbv.Type = D3D12_DESCRIPTOR_HEAP_TYPE_CBV_SRV_UAV; cbv.NumDescriptors = 2 * kFrames + 5;
  cbv.Flags = D3D12_DESCRIPTOR_HEAP_FLAG_SHADER_VISIBLE;
  if (FAILED(dev_->CreateDescriptorHeap(&cbv, IID_PPV_ARGS(&cbvHeap_)))) return false;

  // Per-frame constant buffers + sand grid + instance upload buffers.
  D3D12_HEAP_PROPERTIES hp{}; hp.Type = D3D12_HEAP_TYPE_UPLOAD;
  for (int i = 0; i < kFrames; ++i) {
    D3D12_RESOURCE_DESC rd{};
    rd.Dimension = D3D12_RESOURCE_DIMENSION_BUFFER; rd.Width = 256;
    rd.Height = 1; rd.DepthOrArraySize = 1; rd.MipLevels = 1;
    rd.Format = DXGI_FORMAT_UNKNOWN; rd.SampleDesc.Count = 1;
    rd.Layout = D3D12_TEXTURE_LAYOUT_ROW_MAJOR;
    if (FAILED(dev_->CreateCommittedResource(&hp, D3D12_HEAP_FLAG_NONE, &rd,
        D3D12_RESOURCE_STATE_GENERIC_READ, nullptr, IID_PPV_ARGS(&cb_[i])))) return false;
    D3D12_RANGE range{0, 0};
    if (FAILED(cb_[i]->Map(0, &range, (void**)&cbData_[i]))) return false;

    // Sand grid upload buffer (StructuredBuffer SRV t1)
    D3D12_RESOURCE_DESC srd{};
    srd.Dimension = D3D12_RESOURCE_DIMENSION_BUFFER;
    srd.Width = (UINT64)kSandMaxCells * sizeof(uint32_t);
    srd.Height = 1; srd.DepthOrArraySize = 1; srd.MipLevels = 1;
    srd.Format = DXGI_FORMAT_UNKNOWN; srd.SampleDesc.Count = 1;
    srd.Layout = D3D12_TEXTURE_LAYOUT_ROW_MAJOR;
    if (FAILED(dev_->CreateCommittedResource(&hp, D3D12_HEAP_FLAG_NONE, &srd,
        D3D12_RESOURCE_STATE_GENERIC_READ, nullptr, IID_PPV_ARGS(&sandBuf_[i])))) return false;
    D3D12_RANGE sr{0, 0};
    if (FAILED(sandBuf_[i]->Map(0, &sr, (void**)&sandData_[i]))) return false;
    D3D12_SHADER_RESOURCE_VIEW_DESC svd{};
    svd.Shader4ComponentMapping = D3D12_DEFAULT_SHADER_4_COMPONENT_MAPPING;
    svd.ViewDimension = D3D12_SRV_DIMENSION_BUFFER;
    svd.Buffer.FirstElement = 0; svd.Buffer.NumElements = kSandMaxCells;
    svd.Buffer.StructureByteStride = sizeof(uint32_t);
    D3D12_CPU_DESCRIPTOR_HANDLE srvH = cbvHeap_->GetCPUDescriptorHandleForHeapStart();
    srvH.ptr += descriptorOffset(i);
    dev_->CreateShaderResourceView(sandBuf_[i].Get(), &svd, srvH);

    // Instance buffer for sorted grain splats (uint4 per grain, SRV t2)
    D3D12_RESOURCE_DESC ird{};
    ird.Dimension = D3D12_RESOURCE_DIMENSION_BUFFER;
    ird.Width = (UINT64)1000000 * 16;
    ird.Height = 1; ird.DepthOrArraySize = 1; ird.MipLevels = 1;
    ird.Format = DXGI_FORMAT_UNKNOWN; ird.SampleDesc.Count = 1;
    ird.Layout = D3D12_TEXTURE_LAYOUT_ROW_MAJOR;
    if (FAILED(dev_->CreateCommittedResource(&hp, D3D12_HEAP_FLAG_NONE, &ird,
        D3D12_RESOURCE_STATE_GENERIC_READ, nullptr, IID_PPV_ARGS(&instBuf_[i])))) return false;
    D3D12_RANGE ir{0, 0};
    if (FAILED(instBuf_[i]->Map(0, &ir, (void**)&instData_[i]))) return false;
    D3D12_SHADER_RESOURCE_VIEW_DESC isvd{};
    isvd.Shader4ComponentMapping = D3D12_DEFAULT_SHADER_4_COMPONENT_MAPPING;
    isvd.ViewDimension = D3D12_SRV_DIMENSION_BUFFER;
    isvd.Buffer.FirstElement = 0; isvd.Buffer.NumElements = 1000000;
    isvd.Buffer.StructureByteStride = 16;
    D3D12_CPU_DESCRIPTOR_HANDLE ih = cbvHeap_->GetCPUDescriptorHandleForHeapStart();
    ih.ptr += descriptorOffset(kFrames + i);
    dev_->CreateShaderResourceView(instBuf_[i].Get(), &isvd, ih);
  }

  if (!uploadSceneBuffer(sceneTriBuf_, nullptr, 0, kSceneTriangleStride, 2 * kFrames + 1)) return false;
  if (!uploadSceneBuffer(sceneBvhBuf_, nullptr, 0, kSceneBvhNodeStride, 2 * kFrames + 2)) return false;

  // Caustic photon grid: UAV u0 for the photon pass, SRV t7 for the main pass.
  {
    D3D12_HEAP_PROPERTIES php{}; php.Type = D3D12_HEAP_TYPE_DEFAULT;
    D3D12_RESOURCE_DESC prd{};
    prd.Dimension = D3D12_RESOURCE_DIMENSION_BUFFER;
    prd.Width = (UINT64)(kPhotonCells + linearPixels + historyCells) * 16;
    prd.Height = 1; prd.DepthOrArraySize = 1; prd.MipLevels = 1;
    prd.Format = DXGI_FORMAT_UNKNOWN; prd.SampleDesc.Count = 1;
    prd.Layout = D3D12_TEXTURE_LAYOUT_ROW_MAJOR;
    prd.Flags = D3D12_RESOURCE_FLAG_ALLOW_UNORDERED_ACCESS;
    if (FAILED(dev_->CreateCommittedResource(&php, D3D12_HEAP_FLAG_NONE, &prd,
        D3D12_RESOURCE_STATE_COMMON, nullptr, IID_PPV_ARGS(&photonBuf_)))) return false;
    D3D12_UNORDERED_ACCESS_VIEW_DESC uavd{};
    uavd.ViewDimension = D3D12_UAV_DIMENSION_BUFFER;
    uavd.Buffer.FirstElement = 0; uavd.Buffer.NumElements = kPhotonCells + linearPixels + historyCells; uavd.Buffer.StructureByteStride = 16;
    D3D12_CPU_DESCRIPTOR_HANDLE uh = cbvHeap_->GetCPUDescriptorHandleForHeapStart();
    uh.ptr += descriptorOffset(2 * kFrames + 3);
    dev_->CreateUnorderedAccessView(photonBuf_.Get(), nullptr, &uavd, uh);
    if (historyCells || skipPhotonClear) {
      // Clear only transient planes when SKIP_CAUSTIC_PHOTONS is active.
      // The shader still binds the original full view.
      uh.ptr += descriptorOffset(1);
      uavd.Buffer.NumElements -= historyCells;
      if (skipPhotonClear) {
        uavd.Buffer.FirstElement = kPhotonCells;
        uavd.Buffer.NumElements = linearPixels;
      }
      dev_->CreateUnorderedAccessView(photonBuf_.Get(), nullptr, &uavd, uh);
    }

  }

  tlog("cb/rtv ok");
  // Root signature: CBV b0 + SRV t1 (sand grid) + SRV t2 (instances) + SRV t3 (atlas)
  // + SRV t5 (scene triangles) + SRV t6 (scene BVH) + static sampler
  D3D12_ROOT_PARAMETER rp[8]{};
  rp[0].ParameterType = D3D12_ROOT_PARAMETER_TYPE_CBV;
  rp[0].Descriptor.ShaderRegister = 0; rp[0].Descriptor.RegisterSpace = 0;
  rp[0].ShaderVisibility = D3D12_SHADER_VISIBILITY_ALL;
  D3D12_DESCRIPTOR_RANGE srg{};
  srg.RangeType = D3D12_DESCRIPTOR_RANGE_TYPE_SRV; srg.NumDescriptors = 1;
  srg.BaseShaderRegister = 1; srg.RegisterSpace = 0;
  srg.OffsetInDescriptorsFromTableStart = 0;
  rp[1].ParameterType = D3D12_ROOT_PARAMETER_TYPE_DESCRIPTOR_TABLE;
  rp[1].DescriptorTable.NumDescriptorRanges = 1; rp[1].DescriptorTable.pDescriptorRanges = &srg;
  rp[1].ShaderVisibility = D3D12_SHADER_VISIBILITY_ALL; // splat VS also reads SandGrid
  D3D12_DESCRIPTOR_RANGE irg{};
  irg.RangeType = D3D12_DESCRIPTOR_RANGE_TYPE_SRV; irg.NumDescriptors = 1;
  irg.BaseShaderRegister = 2; irg.RegisterSpace = 0;
  irg.OffsetInDescriptorsFromTableStart = 0;
  rp[2].ParameterType = D3D12_ROOT_PARAMETER_TYPE_DESCRIPTOR_TABLE;
  rp[2].DescriptorTable.NumDescriptorRanges = 1; rp[2].DescriptorTable.pDescriptorRanges = &irg;
  rp[2].ShaderVisibility = D3D12_SHADER_VISIBILITY_VERTEX; // instances read in VS only
  D3D12_DESCRIPTOR_RANGE arg{};
  arg.RangeType = D3D12_DESCRIPTOR_RANGE_TYPE_SRV; arg.NumDescriptors = 1;
  arg.BaseShaderRegister = 3; arg.RegisterSpace = 0;
  arg.OffsetInDescriptorsFromTableStart = 0;
  rp[3].ParameterType = D3D12_ROOT_PARAMETER_TYPE_DESCRIPTOR_TABLE;
  rp[3].DescriptorTable.NumDescriptorRanges = 1; rp[3].DescriptorTable.pDescriptorRanges = &arg;
  rp[3].ShaderVisibility = D3D12_SHADER_VISIBILITY_PIXEL;
  D3D12_DESCRIPTOR_RANGE trg{};
  trg.RangeType = D3D12_DESCRIPTOR_RANGE_TYPE_SRV; trg.NumDescriptors = 1;
  trg.BaseShaderRegister = 5; trg.RegisterSpace = 0;
  trg.OffsetInDescriptorsFromTableStart = 0;
  rp[4].ParameterType = D3D12_ROOT_PARAMETER_TYPE_DESCRIPTOR_TABLE;
  rp[4].DescriptorTable.NumDescriptorRanges = 1; rp[4].DescriptorTable.pDescriptorRanges = &trg;
  rp[4].ShaderVisibility = D3D12_SHADER_VISIBILITY_PIXEL;
  D3D12_DESCRIPTOR_RANGE brg{};
  brg.RangeType = D3D12_DESCRIPTOR_RANGE_TYPE_SRV; brg.NumDescriptors = 1;
  brg.BaseShaderRegister = 6; brg.RegisterSpace = 0;
  brg.OffsetInDescriptorsFromTableStart = 0;
  rp[5].ParameterType = D3D12_ROOT_PARAMETER_TYPE_DESCRIPTOR_TABLE;
  rp[5].DescriptorTable.NumDescriptorRanges = 1; rp[5].DescriptorTable.pDescriptorRanges = &brg;
  rp[5].ShaderVisibility = D3D12_SHADER_VISIBILITY_PIXEL;
  D3D12_DESCRIPTOR_RANGE urg{};
  urg.RangeType = D3D12_DESCRIPTOR_RANGE_TYPE_UAV; urg.NumDescriptors = 1;
  urg.BaseShaderRegister = 7; urg.RegisterSpace = 0;
  urg.OffsetInDescriptorsFromTableStart = 0;
  rp[6].ParameterType = D3D12_ROOT_PARAMETER_TYPE_DESCRIPTOR_TABLE;
  rp[6].DescriptorTable.NumDescriptorRanges = 1; rp[6].DescriptorTable.pDescriptorRanges = &urg;
  rp[6].ShaderVisibility = D3D12_SHADER_VISIBILITY_ALL;
  D3D12_STATIC_SAMPLER_DESC samp{};
  samp.Filter = D3D12_FILTER_MIN_MAG_MIP_LINEAR;
  samp.AddressU = samp.AddressV = samp.AddressW = D3D12_TEXTURE_ADDRESS_MODE_WRAP;
  samp.MipLODBias = 0; samp.MaxAnisotropy = 1;
  samp.ComparisonFunc = D3D12_COMPARISON_FUNC_ALWAYS;
  samp.BorderColor = D3D12_STATIC_BORDER_COLOR_TRANSPARENT_BLACK;
  samp.MinLOD = 0; samp.MaxLOD = FLT_MAX;
  samp.ShaderRegister = 4; samp.RegisterSpace = 0; // matches SandSamp register(s4) in HLSL
  samp.ShaderVisibility = D3D12_SHADER_VISIBILITY_PIXEL;
  D3D12_ROOT_SIGNATURE_DESC rsd{};
  rp[7].ParameterType = D3D12_ROOT_PARAMETER_TYPE_SRV;
  rp[7].Descriptor.ShaderRegister = 8;
  rp[7].ShaderVisibility = D3D12_SHADER_VISIBILITY_PIXEL;
  rsd.NumParameters = inlineRays ? 8 : 7; rsd.pParameters = rp;
  rsd.pStaticSamplers = &samp; rsd.NumStaticSamplers = 1;
  ComPtr<ID3DBlob> rsBlob, rsErr;
  if (FAILED(D3D12SerializeRootSignature(&rsd, D3D_ROOT_SIGNATURE_VERSION_1, &rsBlob, &rsErr))) return false;
  if (FAILED(dev_->CreateRootSignature(0, rsBlob->GetBufferPointer(), rsBlob->GetBufferSize(), IID_PPV_ARGS(&rootSig_)))) return false;

  tlog("rootsig ok");
  for (int i = 0; i < kFrames; ++i) {
    if (FAILED(dev_->CreateCommandAllocator(D3D12_COMMAND_LIST_TYPE_DIRECT, IID_PPV_ARGS(&alloc_[i])))) return false;
    HRESULT hr = dev_->CreateCommandList(0, D3D12_COMMAND_LIST_TYPE_DIRECT, alloc_[i].Get(), nullptr, IID_PPV_ARGS(&cmd_[i]));
    char buf[128]; sprintf_s(buf, "CreateCommandList hr=0x%08lX", (unsigned long)hr); tlog(buf);
    if (FAILED(hr)) return false;
    cmd_[i]->Close();
  }
  tlog("cmdlist ok");
  {
    ComPtr<ID3D12InfoQueue> iq;
    if (SUCCEEDED(dev_.As(&iq))) { iq->ClearStoredMessages(); tlog("infoqueue enabled"); }
    else tlog("infoqueue unavailable");
  }
  {
    // 1x1 white placeholder atlas (replaced by setAtlasTexture in sand mode)
    std::vector<uint8_t> white(512, 255);
    uint32_t off0 = 0, pitch0 = 512;
    setAtlasTexture(white.data(), 1, 1, 1, &off0, &pitch0, 512);
  }
  return true;
}

void Dx12Renderer::createRtvs() {
  auto heapStart = rtvHeap_->GetCPUDescriptorHandleForHeapStart();
  UINT inc = dev_->GetDescriptorHandleIncrementSize(D3D12_DESCRIPTOR_HEAP_TYPE_RTV);
  for (int i = 0; i < kFrames; ++i) {
    swap_->GetBuffer(i, IID_PPV_ARGS(&rts_[i]));
    D3D12_CPU_DESCRIPTOR_HANDLE h = heapStart; h.ptr += (UINT64)i * inc;
    dev_->CreateRenderTargetView(rts_[i].Get(), nullptr, h);
  }
}

UINT Dx12Renderer::descriptorOffset(int index) const {
  return dev_->GetDescriptorHandleIncrementSize(D3D12_DESCRIPTOR_HEAP_TYPE_CBV_SRV_UAV) * (UINT)index;
}

void Dx12Renderer::waitFrameSlot(int slot) {
  const UINT64 pending = slotFence_[slot];
  if (pending == 0 || !fence_ || fence_->GetCompletedValue() >= pending) return;
  fence_->SetEventOnCompletion(pending, fenceEvent_);
  WaitForSingleObject(fenceEvent_, INFINITE);
}

void Dx12Renderer::waitGpuIdle() {
  if (!queue_ || !fence_) return;
  if (fence_->GetCompletedValue() < fenceVal_) {
    queue_->Signal(fence_.Get(), ++fenceVal_);
    fence_->SetEventOnCompletion(fenceVal_, fenceEvent_);
    WaitForSingleObject(fenceEvent_, INFINITE);
  }
}

bool Dx12Renderer::setShaders(const std::vector<uint8_t>& vs, const std::vector<uint8_t>& ps) {
  waitGpuIdle();
  return createFullscreen(vs,ps,pso_);
}

bool Dx12Renderer::setWaveShaders(const std::vector<uint8_t>& vs, const std::vector<uint8_t>& trace,
                                    const std::vector<uint8_t>& resolve) {
  waitGpuIdle();
  ComPtr<ID3D12PipelineState> a,b;
  if (!createFullscreen(vs,trace,a) || !createFullscreen(vs,resolve,b)) return false;
  waveTrace_=a;
  waveResolve_=b;
  return true;
}

bool Dx12Renderer::createFullscreen(const std::vector<uint8_t>& vs, const std::vector<uint8_t>& ps,
                                    ComPtr<ID3D12PipelineState>& result) {
  if (vs.empty() || ps.empty()) return false;
  D3D12_GRAPHICS_PIPELINE_STATE_DESC pd{};
  pd.pRootSignature = rootSig_.Get();
  pd.VS = {vs.data(), vs.size()}; pd.PS = {ps.data(), ps.size()};
  pd.SampleMask = UINT_MAX;
  pd.PrimitiveTopologyType = D3D12_PRIMITIVE_TOPOLOGY_TYPE_TRIANGLE;
  pd.RasterizerState.FillMode = D3D12_FILL_MODE_SOLID;
  pd.RasterizerState.CullMode = D3D12_CULL_MODE_NONE;
  pd.RasterizerState.FrontCounterClockwise = FALSE;
  pd.RasterizerState.DepthBias = D3D12_DEFAULT_DEPTH_BIAS;
  pd.RasterizerState.DepthBiasClamp = D3D12_DEFAULT_DEPTH_BIAS_CLAMP;
  pd.RasterizerState.SlopeScaledDepthBias = D3D12_DEFAULT_SLOPE_SCALED_DEPTH_BIAS;
  pd.RasterizerState.DepthClipEnable = TRUE;
  for (int i = 0; i < 8; ++i) {
    pd.BlendState.RenderTarget[i].BlendEnable = FALSE;
    pd.BlendState.RenderTarget[i].LogicOpEnable = FALSE;
    pd.BlendState.RenderTarget[i].SrcBlend = D3D12_BLEND_ONE;
    pd.BlendState.RenderTarget[i].DestBlend = D3D12_BLEND_ZERO;
    pd.BlendState.RenderTarget[i].BlendOp = D3D12_BLEND_OP_ADD;
    pd.BlendState.RenderTarget[i].SrcBlendAlpha = D3D12_BLEND_ONE;
    pd.BlendState.RenderTarget[i].DestBlendAlpha = D3D12_BLEND_ZERO;
    pd.BlendState.RenderTarget[i].BlendOpAlpha = D3D12_BLEND_OP_ADD;
    pd.BlendState.RenderTarget[i].LogicOp = D3D12_LOGIC_OP_NOOP;
    pd.BlendState.RenderTarget[i].RenderTargetWriteMask = skipCapturePresent ? 0 : D3D12_COLOR_WRITE_ENABLE_ALL;
  }
  pd.DepthStencilState.DepthEnable = FALSE;
  pd.DepthStencilState.DepthWriteMask = D3D12_DEPTH_WRITE_MASK_ZERO;
  pd.DepthStencilState.DepthFunc = D3D12_COMPARISON_FUNC_LESS_EQUAL;
  pd.NumRenderTargets = 1; pd.RTVFormats[0] = DXGI_FORMAT_R8G8B8A8_UNORM;
  pd.SampleDesc.Count = 1;
  ComPtr<ID3D12PipelineState> newPso;
  HRESULT hr = dev_->CreateGraphicsPipelineState(&pd, IID_PPV_ARGS(&newPso));
  if (FAILED(hr)) { throwHr("CreateGraphicsPipelineState", hr); return false; }
  result = newPso;
  return true;
}

bool Dx12Renderer::setSplatShaders(const std::vector<uint8_t>& vs, const std::vector<uint8_t>& ps, int cellCount) {
  waitGpuIdle();
  D3D12_GRAPHICS_PIPELINE_STATE_DESC pd{};
  pd.pRootSignature = rootSig_.Get();
  pd.VS = {vs.data(), vs.size()}; pd.PS = {ps.data(), ps.size()};
  pd.SampleMask = UINT_MAX;
  pd.PrimitiveTopologyType = D3D12_PRIMITIVE_TOPOLOGY_TYPE_TRIANGLE;
  pd.RasterizerState.FillMode = D3D12_FILL_MODE_SOLID;
  pd.RasterizerState.CullMode = D3D12_CULL_MODE_NONE;
  pd.RasterizerState.FrontCounterClockwise = FALSE;
  pd.RasterizerState.DepthClipEnable = TRUE;
  auto& rt = pd.BlendState.RenderTarget[0];
  rt.BlendEnable = TRUE;
  rt.SrcBlend = D3D12_BLEND_SRC_ALPHA; rt.DestBlend = D3D12_BLEND_INV_SRC_ALPHA;
  rt.BlendOp = D3D12_BLEND_OP_ADD;
  rt.SrcBlendAlpha = D3D12_BLEND_ONE; rt.DestBlendAlpha = D3D12_BLEND_ZERO;
  rt.BlendOpAlpha = D3D12_BLEND_OP_ADD;
  rt.RenderTargetWriteMask = D3D12_COLOR_WRITE_ENABLE_ALL;
  pd.DepthStencilState.DepthEnable = FALSE;
  pd.NumRenderTargets = 1; pd.RTVFormats[0] = DXGI_FORMAT_R8G8B8A8_UNORM;
  pd.SampleDesc.Count = 1;
  ComPtr<ID3D12PipelineState> newPso;
  HRESULT hr = dev_->CreateGraphicsPipelineState(&pd, IID_PPV_ARGS(&newPso));
  if (FAILED(hr)) { throwHr("CreateSplatPipelineState", hr); return false; }
  splatPso_ = newPso;
  splatCells_ = cellCount;
  tlog("splat pso ok");
  return true;
}

bool Dx12Renderer::setPhotonShaders(const std::vector<uint8_t>& vs, const std::vector<uint8_t>& ps) {
  waitGpuIdle();
  D3D12_GRAPHICS_PIPELINE_STATE_DESC pd{};
  pd.pRootSignature = rootSig_.Get();
  pd.VS = {vs.data(), vs.size()}; pd.PS = {ps.data(), ps.size()};
  pd.SampleMask = UINT_MAX;
  pd.PrimitiveTopologyType = D3D12_PRIMITIVE_TOPOLOGY_TYPE_TRIANGLE;
  pd.RasterizerState.FillMode = D3D12_FILL_MODE_SOLID;
  pd.RasterizerState.CullMode = D3D12_CULL_MODE_NONE;
  pd.RasterizerState.FrontCounterClockwise = FALSE;
  pd.RasterizerState.DepthClipEnable = TRUE;
  for (int i = 0; i < 8; ++i) {
    pd.BlendState.RenderTarget[i].BlendEnable = FALSE;
    pd.BlendState.RenderTarget[i].SrcBlend = D3D12_BLEND_ONE;
    pd.BlendState.RenderTarget[i].DestBlend = D3D12_BLEND_ZERO;
    pd.BlendState.RenderTarget[i].BlendOp = D3D12_BLEND_OP_ADD;
    pd.BlendState.RenderTarget[i].RenderTargetWriteMask = skipCapturePresent ? 0 : D3D12_COLOR_WRITE_ENABLE_ALL;
  }
  pd.DepthStencilState.DepthEnable = FALSE;
  pd.DepthStencilState.DepthWriteMask = D3D12_DEPTH_WRITE_MASK_ZERO;
  pd.DepthStencilState.DepthFunc = D3D12_COMPARISON_FUNC_LESS_EQUAL;
  pd.NumRenderTargets = 1; pd.RTVFormats[0] = DXGI_FORMAT_R8G8B8A8_UNORM;
  pd.SampleDesc.Count = 1;
  ComPtr<ID3D12PipelineState> newPso;
  HRESULT hr = dev_->CreateGraphicsPipelineState(&pd, IID_PPV_ARGS(&newPso));
  if (FAILED(hr)) {
    char buf[128]; sprintf_s(buf, "photon pso hr=0x%08lX", (unsigned long)hr); tlog(buf);
    ComPtr<ID3D12InfoQueue> iq;
    if (SUCCEEDED(dev_.As(&iq))) {
      UINT64 n = iq->GetNumStoredMessages();
      for (UINT64 i = 0; i < n && i < 8; ++i) {
        SIZE_T sz = 0; iq->GetMessage(i, nullptr, &sz);
        if (!sz) continue;
        std::vector<BYTE> mbuf(sz);
        auto* msg = (D3D12_MESSAGE*)mbuf.data();
        iq->GetMessage(i, msg, &sz);
        tlog(msg->pDescription);
      }
      iq->ClearStoredMessages();
    }
    throwHr("CreatePhotonPipelineState", hr); return false;
  }
  photonPso_ = newPso;
  tlog("photon pso ok");
  return true;
}

void Dx12Renderer::resize(uint32_t w, uint32_t h) {
  if (w == 0 || h == 0 || (w == w_ && h == h_)) return;
  // wait for GPU
  waitGpuIdle();
  for (auto& r : rts_) r.Reset();
  swap_->ResizeBuffers(kFrames, w, h, DXGI_FORMAT_R8G8B8A8_UNORM, (DXGI_SWAP_CHAIN_FLAG)0);
  w_ = w; h_ = h;
  createRtvs();
}

bool Dx12Renderer::enableGpuTiming() {
  D3D12_QUERY_HEAP_DESC desc{};
  desc.Type = D3D12_QUERY_HEAP_TYPE_TIMESTAMP;
  // Setup boundary pair, then camera/trace/resolve per scissored batch.
  queryCount_ = waveRows ? 2+3*((h_+waveRows-1)/waveRows) : 3;
  desc.Count = queryCount_;
  if (FAILED(queue_->GetTimestampFrequency(&ticksPerSecond_)) || !ticksPerSecond_ ||
      FAILED(dev_->CreateQueryHeap(&desc, IID_PPV_ARGS(&timestamps_)))) return false;
  D3D12_HEAP_PROPERTIES hp{};
  hp.Type = D3D12_HEAP_TYPE_READBACK;
  D3D12_RESOURCE_DESC bd{};
  bd.Dimension = D3D12_RESOURCE_DIMENSION_BUFFER;
  bd.Width = kFrames * queryCount_ * sizeof(UINT64);
  bd.Height = bd.DepthOrArraySize = bd.MipLevels = bd.SampleDesc.Count = 1;
  bd.Layout = D3D12_TEXTURE_LAYOUT_ROW_MAJOR;
  return SUCCEEDED(dev_->CreateCommittedResource(&hp,D3D12_HEAP_FLAG_NONE,&bd,
      D3D12_RESOURCE_STATE_COPY_DEST,nullptr,IID_PPV_ARGS(&timeReadback_)));
}

// Keep timestamp results distinct while the previous frame is being consumed.
bool Dx12Renderer::readGpuTiming(double& setupMs, double& mainMs, double& traceMs, double& resolveMs, int slot) {
  void* ptr = nullptr;
  // A timing-only replay does not call dumpPhotonGrid (which normally
  // waits for the copy). Wait for the most recent timestamp resolve.
  // Explicit slots have already completed readStream(). The copy fence
  // includes the timestamp resolve; only synchronous replay uses frameSlot_.
  if (slot < 0) {
    slot = (frameSlot_+kFrames-1)%kFrames;
    waitFrameSlot(slot);
  }
  const size_t offset = size_t(slot)*queryCount_;
  const UINT last = queryCount_-1;
  D3D12_RANGE range{offset*sizeof(UINT64),(offset+last+1)*sizeof(UINT64)}, written{0,0};
  if (!timeReadback_ || FAILED(timeReadback_->Map(0,&range,&ptr))) return false;
  const auto* ticks = static_cast<const UINT64*>(ptr)+offset;
  if (copyQueries_) drawStartMs = (double(ticks[0])-double(directOrigin_))*1000.0/double(ticksPerSecond_);
  bool valid = ticks[1]<ticks[last];
  for (UINT i=1; i<=last; ++i) valid = valid && ticks[i]>=ticks[i-1];
  setupMs = double(ticks[1]-ticks[0])*1000.0/double(ticksPerSecond_);
  mainMs = double(ticks[last]-ticks[1])*1000.0/double(ticksPerSecond_);
  UINT64 traceTicks=0, resolveTicks=0;
  for (UINT i=2; i+2<=last; i+=3) {
    traceTicks+=ticks[i+1]-ticks[i];
    resolveTicks+=ticks[i+2]-ticks[i+1];
  }
  traceMs = double(traceTicks)*1000.0/double(ticksPerSecond_);
  resolveMs = double(resolveTicks)*1000.0/double(ticksPerSecond_);
  timeReadback_->Unmap(0,&written);
  return valid && traceMs+resolveMs<=mainMs+1e-9;
}

// Immutable lists, one per readback slot. No CPU reset or allocation in draw().
// Only the DIRECT queue touches the live image. Snapshot buffers cross queues
// in COMMON and decay back to COMMON after the COPY submission.
bool Dx12Renderer::initCopyQueue(bool timing) {
  D3D12_COMMAND_QUEUE_DESC q{};
  q.Type = D3D12_COMMAND_LIST_TYPE_COPY;
  if (FAILED(dev_->CreateCommandQueue(&q,IID_PPV_ARGS(&copyQueue_))) ||
      FAILED(dev_->CreateFence(0,D3D12_FENCE_FLAG_NONE,IID_PPV_ARGS(&copyFence_)))) return false;

  D3D12_HEAP_PROPERTIES hp{};
  D3D12_RESOURCE_DESC bd{};
  bd.Dimension = D3D12_RESOURCE_DIMENSION_BUFFER;
  bd.Height = bd.DepthOrArraySize = bd.MipLevels = bd.SampleDesc.Count = 1;
  bd.Layout = D3D12_TEXTURE_LAYOUT_ROW_MAJOR;
  D3D12_FEATURE_DATA_D3D12_OPTIONS3 caps{};
  UINT64 directCpu = 0, copyCpu = 0;
  LARGE_INTEGER frequency{};
  if (timing && SUCCEEDED(dev_->CheckFeatureSupport(D3D12_FEATURE_D3D12_OPTIONS3,&caps,sizeof(caps))) &&
      caps.CopyQueueTimestampQueriesSupported && QueryPerformanceFrequency(&frequency) &&
      SUCCEEDED(copyQueue_->GetTimestampFrequency(&copyHz_)) && copyHz_ &&
      SUCCEEDED(queue_->GetClockCalibration(&directOrigin_,&directCpu)) &&
      SUCCEEDED(copyQueue_->GetClockCalibration(&copyOrigin_,&copyCpu))) {
    clockOffsetMs_ = (double(copyCpu)-double(directCpu))*1000.0/double(frequency.QuadPart);
    D3D12_QUERY_HEAP_DESC query{};
    query.Type = D3D12_QUERY_HEAP_TYPE_COPY_QUEUE_TIMESTAMP;
    query.Count = 2*streamDepth;
    hp.Type = D3D12_HEAP_TYPE_READBACK;
    bd.Width = query.Count*sizeof(UINT64);
    if (FAILED(dev_->CreateQueryHeap(&query,IID_PPV_ARGS(&copyQueries_))) ||
        FAILED(dev_->CreateCommittedResource(&hp,D3D12_HEAP_FLAG_NONE,&bd,
            D3D12_RESOURCE_STATE_COPY_DEST,nullptr,IID_PPV_ARGS(&copyTimes_)))) return false;
  }
  hp.Type = D3D12_HEAP_TYPE_DEFAULT;
  bd.Width = streamBytes_;
  if (packedBytes_) bd.Flags = D3D12_RESOURCE_FLAG_ALLOW_UNORDERED_ACCESS;
  for (int i=0; i<streamDepth; ++i) {
    if (FAILED(dev_->CreateCommittedResource(&hp,D3D12_HEAP_FLAG_NONE,&bd,
            D3D12_RESOURCE_STATE_COMMON,nullptr,IID_PPV_ARGS(&snapshot_[i]))) ||
        FAILED(dev_->CreateCommandAllocator(q.Type,IID_PPV_ARGS(&copyAlloc_[i]))) ||
        FAILED(dev_->CreateCommandList(0,q.Type,copyAlloc_[i].Get(),nullptr,IID_PPV_ARGS(&copyCmd_[i]))))
      return false;
    auto* cmd = copyCmd_[i].Get();
    if (copyQueries_) cmd->EndQuery(copyQueries_.Get(),D3D12_QUERY_TYPE_TIMESTAMP,2*i);
    cmd->CopyBufferRegion(captures_[i].Get(),0,snapshot_[i].Get(),0,streamBytes_);
    if (copyQueries_) {
      cmd->EndQuery(copyQueries_.Get(),D3D12_QUERY_TYPE_TIMESTAMP,2*i+1);
      cmd->ResolveQueryData(copyQueries_.Get(),D3D12_QUERY_TYPE_TIMESTAMP,2*i,2,
                            copyTimes_.Get(),2*i*sizeof(UINT64));
    }
    if (FAILED(cmd->Close())) return false;
  }
  return true;
}

bool Dx12Renderer::submitCopy(int i) {
  if (pendingCopy_[i] || FAILED(queue_->Signal(fence_.Get(),++fenceVal_)) ||
      FAILED(copyQueue_->Wait(fence_.Get(),fenceVal_))) return false;
  ID3D12CommandList* lists[] = {copyCmd_[i].Get()};
  copyQueue_->ExecuteCommandLists(1,lists);
  if (FAILED(copyQueue_->Signal(copyFence_.Get(),++copySerial_))) return false;
  pendingCopy_[i] = copySerial_;
  return true;
}

bool Dx12Renderer::waitCopy(int i) {
  const UINT64 value = pendingCopy_[i];
  if (!value) return false;
  if (copyFence_->GetCompletedValue()<value &&
      FAILED(copyFence_->SetEventOnCompletion(value,nullptr))) return false;
  if (FAILED(dev_->GetDeviceRemovedReason()) || copyFence_->GetCompletedValue()<value) return false;
  pendingCopy_[i] = 0;
  return true;
}

static void streamBarrier(ID3D12GraphicsCommandList* cmd, ID3D12Resource* resource,
                          D3D12_RESOURCE_STATES before, D3D12_RESOURCE_STATES after) {
  D3D12_RESOURCE_BARRIER barrier{};
  barrier.Type = D3D12_RESOURCE_BARRIER_TYPE_TRANSITION;
  barrier.Transition.pResource = resource;
  barrier.Transition.Subresource = D3D12_RESOURCE_BARRIER_ALL_SUBRESOURCES;
  barrier.Transition.StateBefore = before;
  barrier.Transition.StateAfter = after;
  cmd->ResourceBarrier(1,&barrier);
}

void Dx12Renderer::draw(const Uniforms& u) {
  if (!pso_) return;
  const int slot = frameSlot_;
  frameSlot_ = (frameSlot_ + 1) % kFrames;
  // Only wait for this slot's previous submission, which still owns its
  // command allocator, constant buffer and upload buffers. Later slots can
  // stay in flight concurrently with the CPU.
  waitFrameSlot(slot);
  memcpy(cbData_[slot], &u, sizeof(Uniforms));
  alloc_[slot]->Reset();
  cmd_[slot]->Reset(alloc_[slot].Get(), pso_.Get());
  ID3D12GraphicsCommandList* cmd = cmd_[slot].Get();
  ID3D12DescriptorHeap* heaps[] = {cbvHeap_.Get()};
  cmd->SetDescriptorHeaps(1, heaps);
  cmd->SetGraphicsRootSignature(rootSig_.Get());
  if (inlineRays && tlas_) cmd->SetGraphicsRootShaderResourceView(7, tlas_->GetGPUVirtualAddress());
  cmd->SetGraphicsRootConstantBufferView(0, cb_[slot]->GetGPUVirtualAddress());
  {
    auto tbl = cbvHeap_->GetGPUDescriptorHandleForHeapStart();
    tbl.ptr += descriptorOffset(slot);
    cmd->SetGraphicsRootDescriptorTable(1, tbl); // sand grid for this frame slot
    tbl = cbvHeap_->GetGPUDescriptorHandleForHeapStart();
    tbl.ptr += descriptorOffset(kFrames + slot);
    cmd->SetGraphicsRootDescriptorTable(2, tbl); // instance buffer for this frame slot
    tbl = cbvHeap_->GetGPUDescriptorHandleForHeapStart();
    tbl.ptr += descriptorOffset(2 * kFrames);
    cmd->SetGraphicsRootDescriptorTable(3, tbl); // atlas texture
    tbl = cbvHeap_->GetGPUDescriptorHandleForHeapStart();
    tbl.ptr += descriptorOffset(2 * kFrames + 1);
    cmd->SetGraphicsRootDescriptorTable(4, tbl); // scene triangles
    tbl = cbvHeap_->GetGPUDescriptorHandleForHeapStart();
    tbl.ptr += descriptorOffset(2 * kFrames + 2);
    cmd->SetGraphicsRootDescriptorTable(5, tbl); // scene BVH

  }
  cmd->SetPipelineState(pso_.Get());
  UINT idx = swap_->GetCurrentBackBufferIndex();
  auto rtv = rtvHeap_->GetCPUDescriptorHandleForHeapStart();
  rtv.ptr += (UINT64)idx * dev_->GetDescriptorHandleIncrementSize(D3D12_DESCRIPTOR_HEAP_TYPE_RTV);
  D3D12_RESOURCE_BARRIER b{};
  b.Type = D3D12_RESOURCE_BARRIER_TYPE_TRANSITION;
  b.Transition.pResource = rts_[idx].Get();
  b.Transition.StateBefore = D3D12_RESOURCE_STATE_PRESENT;
  b.Transition.StateAfter = D3D12_RESOURCE_STATE_RENDER_TARGET;
  b.Transition.Subresource = D3D12_RESOURCE_BARRIER_ALL_SUBRESOURCES;
  cmd->ResourceBarrier(1, &b);
  cmd->OMSetRenderTargets(1, &rtv, FALSE, nullptr);
  D3D12_VIEWPORT vp{0, 0, (float)w_, (float)h_, 0, 1};
  D3D12_RECT sc{0, 0, (LONG)w_, (LONG)h_};
  cmd->RSSetViewports(1, &vp); cmd->RSSetScissorRects(1, &sc);
  cmd->IASetPrimitiveTopology(D3D_PRIMITIVE_TOPOLOGY_TRIANGLELIST);
  if (timestamps_) cmd->EndQuery(timestamps_.Get(),D3D12_QUERY_TYPE_TIMESTAMP,0);
  if (photonPso_) {
    // Trace photons into the grid, then hand it to the main pass as an SRV.
    if (photonState_ != D3D12_RESOURCE_STATE_UNORDERED_ACCESS) {
      D3D12_RESOURCE_BARRIER pb{};
      pb.Type = D3D12_RESOURCE_BARRIER_TYPE_TRANSITION;
      pb.Transition.pResource = photonBuf_.Get();
      pb.Transition.StateBefore = photonState_;
      pb.Transition.StateAfter = D3D12_RESOURCE_STATE_UNORDERED_ACCESS;
      pb.Transition.Subresource = D3D12_RESOURCE_BARRIER_ALL_SUBRESOURCES;
      cmd->ResourceBarrier(1, &pb);
      photonState_ = D3D12_RESOURCE_STATE_UNORDERED_ACCESS;
    }
    D3D12_CPU_DESCRIPTOR_HANDLE uavCpu = cbvHeap_->GetCPUDescriptorHandleForHeapStart();
    uavCpu.ptr += descriptorOffset(2 * kFrames + 3);
    D3D12_GPU_DESCRIPTOR_HANDLE uavGpu = cbvHeap_->GetGPUDescriptorHandleForHeapStart();
    uavGpu.ptr += descriptorOffset(2 * kFrames + 3);
    const auto fullView = uavGpu;
    if (historyCells || skipPhotonClear) {
      uavGpu.ptr += descriptorOffset(1);
      uavCpu.ptr += descriptorOffset(1);
    }
    const UINT zeros[4] = {0, 0, 0, 0};
    cmd->ClearUnorderedAccessViewUint(uavGpu, uavCpu, photonBuf_.Get(), zeros, 0, nullptr);
    cmd->SetPipelineState(photonPso_.Get());
    cmd->SetGraphicsRootDescriptorTable(6, fullView);
    cmd->IASetPrimitiveTopology(D3D_PRIMITIVE_TOPOLOGY_TRIANGLELIST);
    cmd->DrawInstanced(3, 1, 0, 0);
    D3D12_RESOURCE_BARRIER ub{};
    ub.Type = D3D12_RESOURCE_BARRIER_TYPE_UAV;
    ub.UAV.pResource = photonBuf_.Get();
    cmd->ResourceBarrier(1, &ub);
    // The grid stays in the UAV state: the main pass reads it through the
    // same UAV descriptor (RWStructuredBuffer reads are legal in a PS).
    cmd->SetPipelineState(pso_.Get());
    cmd->IASetPrimitiveTopology(D3D_PRIMITIVE_TOPOLOGY_TRIANGLELIST);
  }
  if (ghostGridScale) {
    // Rasterize one invocation per ghost cell. Depth selects directory
    // construction, then temporal resolve. The final draw upsamples RGB.
    auto grid = vp;
    grid.Width = float((w_ + ghostGridScale - 1) / ghostGridScale);
    grid.Height = float((h_ + ghostGridScale - 1) / ghostGridScale);
    D3D12_RESOURCE_BARRIER sync{};
    sync.Type = D3D12_RESOURCE_BARRIER_TYPE_UAV;
    sync.UAV.pResource = photonBuf_.Get();
    for (float depth : {0.75f,0.625f,0.5f}) {
      auto pass = grid;
      if (depth==0.625f) {
        if (!ghostVariable) continue;
        pass.Width = float((UINT(grid.Width)+1)/2);
        pass.Height = float((UINT(grid.Height)+1)/2);
      }
      pass.MinDepth = depth;
      cmd->RSSetViewports(1, &pass);
      cmd->DrawInstanced(3, 1, 0, 0);
      cmd->ResourceBarrier(1, &sync);
    }
    cmd->RSSetViewports(1, &vp);
  }
  if (adaptivePixels) {
    // The fullscreen VS writes z=0. Use the viewport depth to identify the
    // pilot without changing the shader bindings or the pixel coordinates.
    auto pilotViewport = vp;
    pilotViewport.MinDepth = 0.5f;
    cmd->RSSetViewports(1, &pilotViewport);
    cmd->DrawInstanced(3, 1, 0, 0);
    cmd->RSSetViewports(1, &vp);
    D3D12_RESOURCE_BARRIER done{};
    done.Type = D3D12_RESOURCE_BARRIER_TYPE_UAV;
    done.UAV.pResource = photonBuf_.Get();
    cmd->ResourceBarrier(1, &done);
  }
  if (timestamps_) cmd->EndQuery(timestamps_.Get(),D3D12_QUERY_TYPE_TIMESTAMP,1);
  if (waveTrace_) {
    D3D12_RESOURCE_BARRIER sync{};
    sync.Type = D3D12_RESOURCE_BARRIER_TYPE_UAV;
    sync.UAV.pResource = photonBuf_.Get();
    // Keep absolute pixel coordinates. Each band owns disjoint output
    // pixels, and the resolve pass releases the queue for the next band.
    UINT stamp=2;
    for (UINT y=0; y<h_; y+=waveRows) {
      D3D12_RECT band{0,LONG(y),LONG(w_),LONG(y+waveRows<h_ ? y+waveRows : h_)};
      cmd->RSSetScissorRects(1,&band);
      for (UINT pass=0; pass<3; ++pass) {
        if (y || pass) cmd->ResourceBarrier(1,&sync);
        cmd->SetPipelineState(pass==0 ? pso_.Get() : pass==1 ? waveTrace_.Get() : waveResolve_.Get());
        cmd->DrawInstanced(3,1,0,0);
        if (timestamps_) cmd->EndQuery(timestamps_.Get(),D3D12_QUERY_TYPE_TIMESTAMP,stamp++);
      }
    }
    cmd->RSSetScissorRects(1,&sc);
  } else {
    cmd->DrawInstanced(3,1,0,0);
    if (timestamps_) cmd->EndQuery(timestamps_.Get(),D3D12_QUERY_TYPE_TIMESTAMP,2);
  }
  if (timestamps_) {
    cmd->ResolveQueryData(timestamps_.Get(),D3D12_QUERY_TYPE_TIMESTAMP,0,queryCount_,timeReadback_.Get(),UINT64(slot)*queryCount_*sizeof(UINT64));
  }
  if (splatPso_ && instCount_ > 0) {
    cmd->SetPipelineState(splatPso_.Get());
    cmd->DrawInstanced(splatVertices(u), (UINT)instCount_, 0, 0);
  }
  const int capture = captureIndex_ >= 0 ? captureIndex_%streamDepth : -1;
  if (capture >= 0) {
    const int i = capture;
    captureSlots_[i] = slot;
    captureIndex_ = -1;
    D3D12_RESOURCE_BARRIER copy{};
    copy.Type = D3D12_RESOURCE_BARRIER_TYPE_TRANSITION;
    copy.Transition.pResource = photonBuf_.Get();
    copy.Transition.Subresource = D3D12_RESOURCE_BARRIER_ALL_SUBRESOURCES;
    copy.Transition.StateBefore = photonState_;
    copy.Transition.StateAfter = packedBytes_ ?
        D3D12_RESOURCE_STATE_COPY_SOURCE | D3D12_RESOURCE_STATE_NON_PIXEL_SHADER_RESOURCE :
        D3D12_RESOURCE_STATE_COPY_SOURCE;
    cmd->ResourceBarrier(1, &copy);
    if (packedBytes_) packHalf(cmd,i);
    else {
      // A full float image is also live history. Snapshot it before reuse.
      auto* target = copyQueue_ ? snapshot_[i].Get() : captures_[i].Get();
      if (copyQueue_) streamBarrier(cmd,target,D3D12_RESOURCE_STATE_COMMON,D3D12_RESOURCE_STATE_COPY_DEST);
      cmd->CopyBufferRegion(target,0,photonBuf_.Get(),UINT64(kPhotonCells)*16,streamBytes_);
      if (copyQueue_) streamBarrier(cmd,target,D3D12_RESOURCE_STATE_COPY_DEST,D3D12_RESOURCE_STATE_COMMON);
    }
    if (verifyCopy) {
      // Compare one immutable image twice, independent of path tracer variance.
      auto* src = snapshot_[i].Get();
      streamBarrier(cmd,src,D3D12_RESOURCE_STATE_COMMON,D3D12_RESOURCE_STATE_COPY_SOURCE);
      cmd->CopyBufferRegion(reference_[i].Get(),0,src,0,streamBytes_);
      streamBarrier(cmd,src,D3D12_RESOURCE_STATE_COPY_SOURCE,D3D12_RESOURCE_STATE_COMMON);
    }
    copy.Transition.StateBefore = copy.Transition.StateAfter;
    copy.Transition.StateAfter = photonState_;
    cmd->ResourceBarrier(1, &copy);
  }
  b.Transition.StateBefore = D3D12_RESOURCE_STATE_RENDER_TARGET;
  b.Transition.StateAfter = D3D12_RESOURCE_STATE_PRESENT;
  cmd->ResourceBarrier(1, &b);
  cmd->Close();
  ID3D12CommandList* lists[] = {cmd};
  queue_->ExecuteCommandLists(1, lists);
  const bool dedicatedCapture = capture >= 0 && copyQueue_;
  const bool submitted = dedicatedCapture && submitCopy(capture);
  if (dedicatedCapture && !submitted) copyFailed_ = true;
  // Offline EXR reads the snapshot. The direct fence signalled by
  // submitCopy already protects the frame allocator and constants.
  if (!skipCapturePresent || !submitted) {
    // A synchronous offline ghost sequence reads the UAV, never the swap
    // chain. Avoid queueing invisible presents, but still fence each draw.
    if (!ghostGridScale || capture>=0) swap_->Present(0, 0);
    queue_->Signal(fence_.Get(), ++fenceVal_);
  }
  else ++skippedCapturePresents;
  slotFence_[slot] = fenceVal_;
  if (frameIdx_ < 3) tlog("frame submitted");
  frameIdx_++;
}

bool Dx12Renderer::initHalfPack(bool variance, bool dedicated) {
  const UINT pixels = w_*h_;
  if (linearPixels < pixels) return false;
  packedBytes_ = 3*((pixels+1)/2)*4 + (variance ? 4*pixels : 0);
  checkOffset_ = dedicated ? packedBytes_ : 0;
  if (dedicated) packedBytes_ += ((pixels+511)/512)*4;
  streamBytes_ = packedBytes_ + (linearPixels-pixels)*16;

  D3D12_ROOT_PARAMETER params[3]{};
  params[0].ParameterType = D3D12_ROOT_PARAMETER_TYPE_SRV;
  params[1].ParameterType = D3D12_ROOT_PARAMETER_TYPE_UAV;
  params[2].ParameterType = D3D12_ROOT_PARAMETER_TYPE_32BIT_CONSTANTS;
  params[2].Constants.Num32BitValues = 4;
  D3D12_ROOT_SIGNATURE_DESC desc{};
  desc.NumParameters = 3;
  desc.pParameters = params;
  ComPtr<ID3DBlob> sig, shader, errors;
  if (FAILED(D3D12SerializeRootSignature(&desc,D3D_ROOT_SIGNATURE_VERSION_1,&sig,&errors)) ||
      FAILED(dev_->CreateRootSignature(0,sig->GetBufferPointer(),sig->GetBufferSize(),
                                       IID_PPV_ARGS(&packRoot_)))) return false;
  if (FAILED(D3DCompile(kExrPackShader,sizeof(kExrPackShader)-1,"exr_pack",nullptr,nullptr,
                        "main","cs_5_0",D3DCOMPILE_IEEE_STRICTNESS,0,&shader,&errors))) {
    if (errors) tlog(static_cast<const char*>(errors->GetBufferPointer()));
    return false;
  }
  D3D12_COMPUTE_PIPELINE_STATE_DESC pd{};
  pd.pRootSignature = packRoot_.Get();
  pd.CS = {shader->GetBufferPointer(),shader->GetBufferSize()};
  if (FAILED(dev_->CreateComputePipelineState(&pd,IID_PPV_ARGS(&packPso_)))) return false;
  if (dedicated) return true;
  D3D12_HEAP_PROPERTIES hp{};
  hp.Type = D3D12_HEAP_TYPE_DEFAULT;
  D3D12_RESOURCE_DESC bd{};
  bd.Dimension = D3D12_RESOURCE_DIMENSION_BUFFER;
  bd.Width = packedBytes_;
  bd.Height = bd.DepthOrArraySize = bd.MipLevels = bd.SampleDesc.Count = 1;
  bd.Layout = D3D12_TEXTURE_LAYOUT_ROW_MAJOR;
  bd.Flags = D3D12_RESOURCE_FLAG_ALLOW_UNORDERED_ACCESS;
  return SUCCEEDED(dev_->CreateCommittedResource(&hp,D3D12_HEAP_FLAG_NONE,&bd,
      D3D12_RESOURCE_STATE_UNORDERED_ACCESS,nullptr,IID_PPV_ARGS(&packed_)));
}

void Dx12Renderer::packHalf(ID3D12GraphicsCommandList* cmd, int i) {
  auto* target = copyQueue_ ? snapshot_[i].Get() : packed_.Get();
  if (copyQueue_) streamBarrier(cmd,target,D3D12_RESOURCE_STATE_COMMON,D3D12_RESOURCE_STATE_UNORDERED_ACCESS);
  const UINT pixels = w_*h_, pitch = ((pixels+1)/2)*4;
  const UINT colorBytes = checkOffset_ ? checkOffset_ : packedBytes_;
  const UINT layout[] = {pixels,pitch,UINT(colorBytes > 3*pitch),checkOffset_};
  cmd->SetComputeRootSignature(packRoot_.Get());
  cmd->SetPipelineState(packPso_.Get());
  cmd->SetComputeRootShaderResourceView(0,photonBuf_->GetGPUVirtualAddress()+UINT64(kPhotonCells)*16);
  cmd->SetComputeRootUnorderedAccessView(1,target->GetGPUVirtualAddress());
  cmd->SetComputeRoot32BitConstants(2,4,layout,0);
  const UINT groups = (pixels+511)/512;
  cmd->Dispatch(groups<32768 ? groups : 32768,(groups+32767)/32768,1);
  const bool aux = streamBytes_ > packedBytes_;
  // Write directly to the snapshot. No extra local RGB copy in HALF mode.
  if (copyQueue_) {
    if (aux) streamBarrier(cmd,target,D3D12_RESOURCE_STATE_UNORDERED_ACCESS,D3D12_RESOURCE_STATE_COPY_DEST);
  } else {
    streamBarrier(cmd,target,D3D12_RESOURCE_STATE_UNORDERED_ACCESS,D3D12_RESOURCE_STATE_COPY_SOURCE);
    cmd->CopyBufferRegion(captures_[i].Get(),0,target,0,packedBytes_);
  }
  if (aux)
    cmd->CopyBufferRegion(copyQueue_ ? target : captures_[i].Get(),packedBytes_,photonBuf_.Get(),
                          UINT64(kPhotonCells+pixels)*16,streamBytes_-packedBytes_);
  if (copyQueue_)
    streamBarrier(cmd,target,aux ? D3D12_RESOURCE_STATE_COPY_DEST : D3D12_RESOURCE_STATE_UNORDERED_ACCESS,
                  D3D12_RESOURCE_STATE_COMMON);
  else
    streamBarrier(cmd,target,D3D12_RESOURCE_STATE_COPY_SOURCE,D3D12_RESOURCE_STATE_UNORDERED_ACCESS);
}

bool Dx12Renderer::beginStream(bool half, bool variance, bool dedicated, bool timing) {
  if (streamDepth<2 || streamDepth>kFrames || !linearPixels || !photonBuf_ || (verifyCopy && !dedicated)) return false;
  streamBytes_ = linearPixels*16;
  if (half && !initHalfPack(variance,dedicated)) return false;
  D3D12_HEAP_PROPERTIES hp{};
  hp.Type = D3D12_HEAP_TYPE_READBACK;
  D3D12_RESOURCE_DESC bd{};
  bd.Dimension = D3D12_RESOURCE_DIMENSION_BUFFER;
  bd.Width = streamBytes_;
  bd.Height = bd.DepthOrArraySize = bd.MipLevels = bd.SampleDesc.Count = 1;
  bd.Layout = D3D12_TEXTURE_LAYOUT_ROW_MAJOR;
  for (int i=0; i<streamDepth; ++i) {
    auto& buffer = captures_[i];
    if (FAILED(dev_->CreateCommittedResource(&hp,D3D12_HEAP_FLAG_NONE,&bd,
        D3D12_RESOURCE_STATE_COPY_DEST,nullptr,IID_PPV_ARGS(&buffer)))) return false;
  }
  if (verifyCopy) {
    for (int i=0; i<streamDepth; ++i) {
      auto& buffer = reference_[i];
      if (FAILED(dev_->CreateCommittedResource(&hp,D3D12_HEAP_FLAG_NONE,&bd,
          D3D12_RESOURCE_STATE_COPY_DEST,nullptr,IID_PPV_ARGS(&buffer)))) return false;
    }
  }
  return !dedicated || initCopyQueue(timing);
}

bool Dx12Renderer::readStream(int index, void* destination, StreamSample* sample) {
  using Clock = std::chrono::steady_clock;
  const int slot = streamSlot(index);
  if (slot < 0 || copyFailed_) return false;
  if (copyQueue_) {
    const auto begin = sample ? Clock::now() : Clock::time_point{};
    if (!waitCopy(index%streamDepth)) return false;
    if (sample) sample->fenceMs = std::chrono::duration<double,std::milli>(Clock::now()-begin).count();
    if (copyQueries_) {
      const size_t start = (index%streamDepth)*2;
      D3D12_RANGE region{start*8,(start+2)*8}, written{0,0};
      void* mapped = nullptr;
      if (FAILED(copyTimes_->Map(0,&region,&mapped))) return false;
      const auto* ts = static_cast<const UINT64*>(mapped)+start;
      copyStartMs = clockOffsetMs_+(double(ts[0])-double(copyOrigin_))*1000.0/double(copyHz_);
      copyEndMs = copyStartMs+double(ts[1]-ts[0])*1000.0/double(copyHz_);
      copyTimes_->Unmap(0,&written);
    }
  } else {
    waitFrameSlot(slot);
    if (FAILED(dev_->GetDeviceRemovedReason()) || fence_->GetCompletedValue()<slotFence_[slot]) return false;
  }
  const auto mapStart = sample ? Clock::now() : Clock::time_point{};
  auto& buffer = captures_[index % streamDepth];
  D3D12_RANGE range{0, streamBytes_}, written{0,0};
  void* data = nullptr;
  if (FAILED(buffer->Map(0,&range,&data))) return false;
  memcpy(destination,data,range.End);
  buffer->Unmap(0,&written);
  if (sample) sample->hostCopyMs = std::chrono::duration<double,std::milli>(Clock::now()-mapStart).count();
  if (verifyCopy) {
    auto& ref = reference_[index%streamDepth];
    if (FAILED(ref->Map(0,&range,&data))) return false;
    const bool same = memcmp(destination,data,range.End)==0;
    ref->Unmap(0,&written);
    if (!same) {
      tlog(("direct/copy readback mismatch at sequence offset "+std::to_string(index)).c_str());
      return false;
    }
  }
  return true;
}

bool Dx12Renderer::dumpPhotonGrid(const std::string& path, bool linear) {
  if (!dev_ || !photonBuf_ || !queue_ || !cmd_[0]) return false;
  using Clock = std::chrono::steady_clock;
  const auto start = Clock::now();
  waitGpuIdle();
  const auto waited = Clock::now();
  drawWaitMs = std::chrono::duration<double,std::milli>(waited-start).count();
  auto check = [&](HRESULT hr, const char* step) {
    if (SUCCEEDED(hr)) return true;
    char msg[160];
    sprintf_s(msg, "grid readback %s hr=0x%08lX device=0x%08lX", step,
              (unsigned long)hr, (unsigned long)dev_->GetDeviceRemovedReason());
    tlog(msg);
    return false;
  };
  if (!check(dev_->GetDeviceRemovedReason(), "before copy")) return false;
  bool saved = false;
  const UINT64 bytes = (UINT64)(linear ? linearPixels : kPhotonCells) * 16;
  D3D12_HEAP_PROPERTIES hp{}; hp.Type = D3D12_HEAP_TYPE_READBACK;
  D3D12_RESOURCE_DESC bd{};
  const bool readPages = ghostGridScale && linear && timestamps_;
  const UINT counterBytes = ghostVariable ? 20 : 4;
  bd.Dimension = D3D12_RESOURCE_DIMENSION_BUFFER; bd.Width = bytes + (readPages ? counterBytes : 0);
  bd.Height = 1; bd.DepthOrArraySize = 1; bd.MipLevels = 1;
  bd.Format = DXGI_FORMAT_UNKNOWN; bd.SampleDesc.Count = 1;
  bd.Layout = D3D12_TEXTURE_LAYOUT_ROW_MAJOR;
  // The previous capture completed and was unmapped before returning.
  // Reuse its staging allocation rather than allocating per frame.
  auto& staging = gridReadback_;
  if (!staging || staging->GetDesc().Width < bd.Width) {
    staging.Reset();
    if (!check(dev_->CreateCommittedResource(&hp, D3D12_HEAP_FLAG_NONE, &bd,
        D3D12_RESOURCE_STATE_COPY_DEST, nullptr, IID_PPV_ARGS(&staging)), "allocate")) return false;
    tlog("grid readback allocated");
  }
  if (!check(alloc_[0]->Reset(), "allocator reset") ||
      !check(cmd_[0]->Reset(alloc_[0].Get(), nullptr), "list reset")) return false;
  ID3D12GraphicsCommandList* cmd = cmd_[0].Get();
  D3D12_RESOURCE_BARRIER b{};
  b.Type = D3D12_RESOURCE_BARRIER_TYPE_TRANSITION;
  b.Transition.pResource = photonBuf_.Get();
  b.Transition.StateBefore = photonState_;
  b.Transition.StateAfter = D3D12_RESOURCE_STATE_COPY_SOURCE;
  b.Transition.Subresource = D3D12_RESOURCE_BARRIER_ALL_SUBRESOURCES;
  cmd->ResourceBarrier(1, &b);
  if (readPages) cmd->CopyBufferRegion(staging.Get(), bytes, photonBuf_.Get(), 12, counterBytes);
  cmd->CopyBufferRegion(staging.Get(), 0, photonBuf_.Get(), linear ? UINT64(kPhotonCells) * 16 : 0, bytes);
  b.Transition.StateBefore = D3D12_RESOURCE_STATE_COPY_SOURCE;
  b.Transition.StateAfter = photonState_;
  cmd->ResourceBarrier(1, &b);
  if (!check(cmd->Close(), "close")) return false;
  ID3D12CommandList* lists[] = {cmd};
  queue_->ExecuteCommandLists(1, lists);
  if (!check(queue_->Signal(fence_.Get(), ++fenceVal_), "signal") ||
      !check(fence_->SetEventOnCompletion(fenceVal_, fenceEvent_), "event")) return false;
  if (WaitForSingleObject(fenceEvent_, INFINITE) != WAIT_OBJECT_0) {
    tlog("grid readback wait failed");
    return false;
  }
  if (!check(dev_->GetDeviceRemovedReason(), "after copy")) return false;
  void* mapped = nullptr;
  D3D12_RANGE range{0, (SIZE_T)bd.Width};
  if (!check(staging->Map(0, &range, &mapped), "map")) return false;
  if (readPages && ghostVariable) memcpy(&ghostCoarsePages, static_cast<const char*>(mapped)+bytes+16, 4);
  if (readPages) memcpy(&ghostActivePages, static_cast<const char*>(mapped)+bytes, 4);
  const auto copied = Clock::now();
  readbackMs = std::chrono::duration<double,std::milli>(copied-waited).count();
  if (syncTarget && linear) {
    memcpy(syncTarget,mapped,size_t(bytes));
    saved = true;
  } else {
    std::ofstream out(path, std::ios::binary);
    out.write((const char*)mapped, (std::streamsize)bytes);
    out.close();
    saved = out.good();
    if (!saved) tlog("grid readback file write failed");
  }
  D3D12_RANGE written{0, 0};
  staging->Unmap(0, &written);
  handoffMs = std::chrono::duration<double,std::milli>(Clock::now()-copied).count();
  return saved;
}

bool Dx12Renderer::capturePNG(const std::string& path) {
  if (!dev_ || !swap_ || !rts_[0]) return false;
  waitGpuIdle();
  UINT idx = (swap_->GetCurrentBackBufferIndex() + kFrames - 1) % kFrames; // last presented
  D3D12_RESOURCE_DESC rd{};
  rd.Dimension = D3D12_RESOURCE_DIMENSION_TEXTURE2D;
  rd.Width = w_; rd.Height = h_; rd.DepthOrArraySize = 1; rd.MipLevels = 1;
  rd.Format = DXGI_FORMAT_R8G8B8A8_UNORM;
  rd.SampleDesc.Count = 1; rd.SampleDesc.Quality = 0;
  rd.Layout = D3D12_TEXTURE_LAYOUT_ROW_MAJOR;
  D3D12_PLACED_SUBRESOURCE_FOOTPRINT layout{};
  UINT64 totalBytes = 0;
  // Manual footprint (GetCopyableFootprints returned 0 for this desc on this driver).
  layout.Offset = 0;
  layout.Footprint.Format = DXGI_FORMAT_R8G8B8A8_UNORM;
  layout.Footprint.Width = w_;
  layout.Footprint.Height = h_;
  layout.Footprint.Depth = 1;
  layout.Footprint.RowPitch = (w_ * 4 + 255) & ~255u;
  totalBytes = (UINT64)layout.Footprint.RowPitch * h_;
  { char b[160]; sprintf_s(b, "capture footprints total=%llu pitch=%u w=%u h=%u", (unsigned long long)totalBytes, layout.Footprint.RowPitch, w_, h_); tlog(b); }
  // Staging buffer on a READBACK heap + CopyTextureRegion (textures cannot be
  // created on UPLOAD/READBACK heaps, per validation layer).
  D3D12_HEAP_PROPERTIES hp{}; hp.Type = D3D12_HEAP_TYPE_READBACK;
  ComPtr<ID3D12Resource> staging;
  {
    D3D12_RESOURCE_DESC bd{};
    bd.Dimension = D3D12_RESOURCE_DIMENSION_BUFFER;
    bd.Width = totalBytes; bd.Height = 1; bd.DepthOrArraySize = 1; bd.MipLevels = 1;
    bd.Format = DXGI_FORMAT_UNKNOWN; bd.SampleDesc.Count = 1;
    bd.Layout = D3D12_TEXTURE_LAYOUT_ROW_MAJOR;
    HRESULT hr = dev_->CreateCommittedResource(&hp, D3D12_HEAP_FLAG_NONE, &bd,
        D3D12_RESOURCE_STATE_COPY_DEST, nullptr, IID_PPV_ARGS(&staging)); // READBACK heap: only COMMON/COPY_DEST allowed
    if (FAILED(hr)) {
      char b[128]; sprintf_s(b, "capture staging create hr=0x%08lX", (unsigned long)hr); tlog(b);
      ComPtr<ID3D12InfoQueue> iq;
      if (SUCCEEDED(dev_.As(&iq))) {
        UINT64 n = iq->GetNumStoredMessages();
        tlog("validation messages:");
        for (UINT64 i = 0; i < n && i < 6; ++i) {
          SIZE_T sz = 0; iq->GetMessage(i, nullptr, &sz);
          if (!sz) continue;
          std::vector<BYTE> buf(sz);
          auto* m = (D3D12_MESSAGE*)buf.data();
          iq->GetMessage(i, m, &sz);
          tlog(m->pDescription ? m->pDescription : "(null)");
        }
      }
      return false;
    }
  }
  alloc_[0]->Reset();
  cmd_[0]->Reset(alloc_[0].Get(), pso_.Get());
  D3D12_RESOURCE_BARRIER b{};
  b.Type = D3D12_RESOURCE_BARRIER_TYPE_TRANSITION;
  b.Transition.pResource = rts_[idx].Get();
  b.Transition.StateBefore = D3D12_RESOURCE_STATE_PRESENT;
  b.Transition.StateAfter = D3D12_RESOURCE_STATE_COPY_SOURCE;
  b.Transition.Subresource = D3D12_RESOURCE_BARRIER_ALL_SUBRESOURCES;
  cmd_[0]->ResourceBarrier(1, &b);
  {
    D3D12_TEXTURE_COPY_LOCATION dst{staging.Get(), D3D12_TEXTURE_COPY_TYPE_PLACED_FOOTPRINT, layout};
    D3D12_TEXTURE_COPY_LOCATION src{rts_[idx].Get(), D3D12_TEXTURE_COPY_TYPE_SUBRESOURCE_INDEX, 0};
    cmd_[0]->CopyTextureRegion(&dst, 0, 0, 0, &src, nullptr);
  }
  b.Transition.StateBefore = D3D12_RESOURCE_STATE_COPY_SOURCE;
  b.Transition.StateAfter = D3D12_RESOURCE_STATE_PRESENT;
  cmd_[0]->ResourceBarrier(1, &b);
  cmd_[0]->Close();
  ID3D12CommandList* lists[] = {cmd_[0].Get()};
  queue_->ExecuteCommandLists(1, lists);
  queue_->Signal(fence_.Get(), ++fenceVal_);
  fence_->SetEventOnCompletion(fenceVal_, fenceEvent_);
  WaitForSingleObject(fenceEvent_, INFINITE);
  D3D12_RANGE range{0, (SIZE_T)totalBytes};
  uint8_t* mapped = nullptr;
  {
    HRESULT hr = staging->Map(0, &range, (void**)&mapped);
    if (FAILED(hr)) { char b[128]; sprintf_s(b, "capture staging map hr=0x%08lX pitch=%u total=%llu", (unsigned long)hr, layout.Footprint.RowPitch, (unsigned long long)totalBytes); tlog(b); return false; }
  }
  std::vector<uint8_t> tight((size_t)w_ * h_ * 4);
  for (uint32_t y = 0; y < h_; ++y)
    memcpy(tight.data() + (size_t)y * w_ * 4, mapped + (size_t)y * layout.Footprint.RowPitch, (size_t)w_ * 4);
  staging->Unmap(0, nullptr);
  bool okSave = savePNGFromRGBA(path, tight.data(), (int)w_, (int)h_);
  tlog(okSave ? "capturePNG save ok" : "capturePNG savePNG FAILED");
  return okSave;
}

bool Dx12Renderer::setAtlasTexture(const uint8_t* data, int w, int h, int mips,
                                   const uint32_t* offsets, const uint32_t* pitches, int totalBytes) {
  if (!dev_ || !data || w <= 0 || h <= 0 || mips <= 0) return false;
  waitGpuIdle();
  D3D12_RESOURCE_DESC rd{};
  rd.Dimension = D3D12_RESOURCE_DIMENSION_TEXTURE2D;
  rd.Width = (UINT64)w; rd.Height = (UINT)h; rd.DepthOrArraySize = 1;
  rd.MipLevels = (UINT16)mips;
  rd.Format = DXGI_FORMAT_R8G8B8A8_UNORM;
  rd.SampleDesc.Count = 1; rd.SampleDesc.Quality = 0;
  rd.Layout = D3D12_TEXTURE_LAYOUT_UNKNOWN;
  D3D12_HEAP_PROPERTIES hp{};
  hp.Type = D3D12_HEAP_TYPE_DEFAULT;
  ComPtr<ID3D12Resource> tex;
  if (FAILED(dev_->CreateCommittedResource(&hp, D3D12_HEAP_FLAG_NONE, &rd,
      D3D12_RESOURCE_STATE_COPY_DEST, nullptr, IID_PPV_ARGS(&tex)))) return false;
  hp.Type = D3D12_HEAP_TYPE_UPLOAD;
  D3D12_RESOURCE_DESC bd{};
  bd.Dimension = D3D12_RESOURCE_DIMENSION_BUFFER;
  bd.Width = (UINT64)totalBytes; bd.Height = 1; bd.DepthOrArraySize = 1; bd.MipLevels = 1;
  bd.Format = DXGI_FORMAT_UNKNOWN; bd.SampleDesc.Count = 1;
  bd.Layout = D3D12_TEXTURE_LAYOUT_ROW_MAJOR;
  ComPtr<ID3D12Resource> staging;
  if (FAILED(dev_->CreateCommittedResource(&hp, D3D12_HEAP_FLAG_NONE, &bd,
      D3D12_RESOURCE_STATE_GENERIC_READ, nullptr, IID_PPV_ARGS(&staging)))) return false;
  uint8_t* mapped = nullptr;
  D3D12_RANGE range{0, (SIZE_T)totalBytes};
  if (FAILED(staging->Map(0, &range, (void**)&mapped))) return false;
  memcpy(mapped, data, (size_t)totalBytes);
  staging->Unmap(0, nullptr);

  alloc_[0]->Reset();
  cmd_[0]->Reset(alloc_[0].Get(), pso_.Get());
  for (int lvl = 0; lvl < mips; ++lvl) {
    D3D12_PLACED_SUBRESOURCE_FOOTPRINT fp{};
    fp.Offset = offsets[lvl];
    fp.Footprint.Format = DXGI_FORMAT_R8G8B8A8_UNORM;
    fp.Footprint.Width = (UINT)std::max(1, w >> lvl);
    fp.Footprint.Height = (UINT)std::max(1, h >> lvl);
    fp.Footprint.Depth = 1;
    fp.Footprint.RowPitch = pitches[lvl];
    D3D12_TEXTURE_COPY_LOCATION dst{};
    dst.pResource = tex.Get();
    dst.Type = D3D12_TEXTURE_COPY_TYPE_SUBRESOURCE_INDEX;
    dst.SubresourceIndex = static_cast<UINT>(lvl);
    D3D12_TEXTURE_COPY_LOCATION src{staging.Get(), D3D12_TEXTURE_COPY_TYPE_PLACED_FOOTPRINT, fp};
    cmd_[0]->CopyTextureRegion(&dst, 0, 0, 0, &src, nullptr);
  }
  D3D12_RESOURCE_BARRIER b{};
  b.Type = D3D12_RESOURCE_BARRIER_TYPE_TRANSITION;
  b.Transition.pResource = tex.Get();
  b.Transition.StateBefore = D3D12_RESOURCE_STATE_COPY_DEST;
  b.Transition.StateAfter = D3D12_RESOURCE_STATE_PIXEL_SHADER_RESOURCE;
  b.Transition.Subresource = D3D12_RESOURCE_BARRIER_ALL_SUBRESOURCES;
  cmd_[0]->ResourceBarrier(1, &b);
  cmd_[0]->Close();
  ID3D12CommandList* lists[] = {cmd_[0].Get()};
  queue_->ExecuteCommandLists(1, lists);
  queue_->Signal(fence_.Get(), ++fenceVal_);
  fence_->SetEventOnCompletion(fenceVal_, fenceEvent_);
  WaitForSingleObject(fenceEvent_, INFINITE);

  D3D12_SHADER_RESOURCE_VIEW_DESC svd{};
  svd.Shader4ComponentMapping = D3D12_DEFAULT_SHADER_4_COMPONENT_MAPPING;
  svd.ViewDimension = D3D12_SRV_DIMENSION_TEXTURE2D;
  svd.Texture2D.MipLevels = (UINT)mips;
  D3D12_CPU_DESCRIPTOR_HANDLE hd = cbvHeap_->GetCPUDescriptorHandleForHeapStart();
  hd.ptr += descriptorOffset(2 * kFrames);
  dev_->CreateShaderResourceView(tex.Get(), &svd, hd);
  atlasTex_ = tex;
  tlog("atlas texture applied");
  return true;
}

bool Dx12Renderer::uploadSceneBuffer(ComPtr<ID3D12Resource>& buffer, const void* data, uint32_t count,
                                     uint32_t stride, UINT descriptorIndex) {
  if (!dev_ || !cbvHeap_) return false;
  waitGpuIdle();
  const UINT elems = count > 0 ? count : 1;
  const UINT64 bytes = (UINT64)elems * stride;
  D3D12_HEAP_PROPERTIES hp{};
  hp.Type = D3D12_HEAP_TYPE_UPLOAD;
  D3D12_RESOURCE_DESC rd{};
  rd.Dimension = D3D12_RESOURCE_DIMENSION_BUFFER; rd.Width = bytes;
  rd.Height = 1; rd.DepthOrArraySize = 1; rd.MipLevels = 1;
  rd.Format = DXGI_FORMAT_UNKNOWN; rd.SampleDesc.Count = 1;
  rd.Layout = D3D12_TEXTURE_LAYOUT_ROW_MAJOR;
  ComPtr<ID3D12Resource> res;
  if (FAILED(dev_->CreateCommittedResource(&hp, D3D12_HEAP_FLAG_NONE, &rd,
      D3D12_RESOURCE_STATE_GENERIC_READ, nullptr, IID_PPV_ARGS(&res)))) return false;
  uint8_t* mapped = nullptr;
  D3D12_RANGE range{0, 0};
  if (FAILED(res->Map(0, &range, (void**)&mapped))) return false;
  if (count > 0 && data) memcpy(mapped, data, (size_t)bytes);
  else memset(mapped, 0, (size_t)bytes);
  D3D12_RANGE written{0, (SIZE_T)bytes};
  res->Unmap(0, &written);
  D3D12_SHADER_RESOURCE_VIEW_DESC svd{};
  svd.Shader4ComponentMapping = D3D12_DEFAULT_SHADER_4_COMPONENT_MAPPING;
  svd.ViewDimension = D3D12_SRV_DIMENSION_BUFFER;
  svd.Buffer.FirstElement = 0; svd.Buffer.NumElements = elems;
  svd.Buffer.StructureByteStride = stride;
  D3D12_CPU_DESCRIPTOR_HANDLE h = cbvHeap_->GetCPUDescriptorHandleForHeapStart();
  h.ptr += descriptorOffset(descriptorIndex);
  dev_->CreateShaderResourceView(res.Get(), &svd, h);
  buffer = res;
  return true;
}

bool Dx12Renderer::setSceneGeometry(const uint8_t* triangles, uint32_t triangleCount,
                                    const uint8_t* bvh, uint32_t bvhNodeCount) {
  bool okTri = uploadSceneBuffer(sceneTriBuf_, triangles, triangleCount, kSceneTriangleStride, 2 * kFrames + 1);
  bool okBvh = uploadSceneBuffer(sceneBvhBuf_, bvh, bvhNodeCount, kSceneBvhNodeStride, 2 * kFrames + 2);
  return okTri && okBvh && (!inlineRays || buildAcceleration(triangles, triangleCount));
}

void Dx12Renderer::setSplatInstances(const uint32_t* data, int count) {
  const int slot = frameSlot_; // buffer used by the next draw()
  if (!instData_[slot] || !data || count <= 0) { instCount_ = 0; return; }
  waitFrameSlot(slot);
  int n = std::min(count, 1000000);
  memcpy(instData_[slot], data, (size_t)n * 16);
  instCount_ = n;
}

void Dx12Renderer::setSandData(const uint32_t* data, int w, int h) {
  const int slot = frameSlot_; // buffer used by the next draw()
  if (!sandData_[slot] || !data) return;
  waitFrameSlot(slot);
  size_t n = (size_t)std::min(w * h, kSandMaxCells);
  memcpy(sandData_[slot], data, n * sizeof(uint32_t));
}

void Dx12Renderer::shutdown() {
  waitGpuIdle();
  for (int i=0; i<streamDepth; ++i) if (pendingCopy_[i]) waitCopy(i);
  gridReadback_.Reset();
  for (int i = 0; i < kFrames; ++i) {
    if (instBuf_[i]) { instBuf_[i]->Unmap(0, nullptr); instBuf_[i].Reset(); }
    if (sandBuf_[i]) { sandBuf_[i]->Unmap(0, nullptr); sandBuf_[i].Reset(); }
    if (cb_[i]) { cb_[i]->Unmap(0, nullptr); cb_[i].Reset(); }
  }
  if (fenceEvent_) CloseHandle(fenceEvent_);
  dev_.Reset(); queue_.Reset(); swap_.Reset();
}

bool Dx12Renderer::buildAcceleration(const uint8_t* triangles, uint32_t count) {
  ComPtr<ID3D12Device5> device;
  ComPtr<ID3D12GraphicsCommandList4> list;
  if (!count || !triangles || FAILED(dev_.As(&device)) || FAILED(cmd_[0].As(&list))) return false;
  waitGpuIdle();
  auto buffer = [&](ComPtr<ID3D12Resource>& out, UINT64 bytes, D3D12_RESOURCE_STATES state) {
    D3D12_HEAP_PROPERTIES heap{};
    bool upload = state == D3D12_RESOURCE_STATE_GENERIC_READ;
    heap.Type = upload ? D3D12_HEAP_TYPE_UPLOAD : D3D12_HEAP_TYPE_DEFAULT;
    D3D12_RESOURCE_DESC d{};
    d.Dimension = D3D12_RESOURCE_DIMENSION_BUFFER;
    d.Width = bytes;
    d.Height = d.DepthOrArraySize = d.MipLevels = d.SampleDesc.Count = 1;
    d.Layout = D3D12_TEXTURE_LAYOUT_ROW_MAJOR;
    if (!upload) d.Flags = D3D12_RESOURCE_FLAG_ALLOW_UNORDERED_ACCESS;
    return bytes && SUCCEEDED(device->CreateCommittedResource(&heap, D3D12_HEAP_FLAG_NONE,
      &d, state, nullptr, IID_PPV_ARGS(&out)));
  };
  ComPtr<ID3D12Resource> vertices, instances, scratch;
  if (!buffer(vertices, 36ull*count, D3D12_RESOURCE_STATE_GENERIC_READ) ||
      !buffer(instances, sizeof(D3D12_RAYTRACING_INSTANCE_DESC), D3D12_RESOURCE_STATE_GENERIC_READ)) return false;
  void* data;
  if (FAILED(vertices->Map(0, nullptr, &data))) return false;
  // Keep primitive IDs identical to the scene's ordered triangle records.
  for (uint32_t i=0; i<count; ++i)
    for (unsigned v=0; v<3; ++v)
      memcpy(static_cast<uint8_t*>(data)+36ull*i+12*v,
             triangles+size_t(i)*kSceneTriangleStride+16*v, 12);
  vertices->Unmap(0, nullptr);
  D3D12_RAYTRACING_GEOMETRY_DESC geom{};
  geom.Type = D3D12_RAYTRACING_GEOMETRY_TYPE_TRIANGLES;
  geom.Triangles.VertexBuffer = {vertices->GetGPUVirtualAddress(), 12};
  geom.Triangles.VertexCount = 3*count;
  geom.Triangles.VertexFormat = DXGI_FORMAT_R32G32B32_FLOAT;
  D3D12_BUILD_RAYTRACING_ACCELERATION_STRUCTURE_DESC bottom{}, top{};
  bottom.Inputs.Type = D3D12_RAYTRACING_ACCELERATION_STRUCTURE_TYPE_BOTTOM_LEVEL;
  bottom.Inputs.pGeometryDescs = &geom;
  top.Inputs.Type = D3D12_RAYTRACING_ACCELERATION_STRUCTURE_TYPE_TOP_LEVEL;
  top.Inputs.InstanceDescs = instances->GetGPUVirtualAddress();
  UINT64 scratchSize = 0;
  auto prepare = [&](auto& build, auto& result) {
    build.Inputs.NumDescs = 1;
    build.Inputs.Flags = D3D12_RAYTRACING_ACCELERATION_STRUCTURE_BUILD_FLAG_PREFER_FAST_TRACE;
    D3D12_RAYTRACING_ACCELERATION_STRUCTURE_PREBUILD_INFO info{};
    device->GetRaytracingAccelerationStructurePrebuildInfo(&build.Inputs, &info);
    if (!buffer(result, info.ResultDataMaxSizeInBytes, D3D12_RESOURCE_STATE_RAYTRACING_ACCELERATION_STRUCTURE)) return false;
    build.DestAccelerationStructureData = result->GetGPUVirtualAddress();
    if (scratchSize < info.ScratchDataSizeInBytes) scratchSize = info.ScratchDataSizeInBytes;
    return true;
  };
  if (!prepare(bottom, blas_) || !prepare(top, tlas_) ||
      !buffer(scratch, scratchSize, D3D12_RESOURCE_STATE_UNORDERED_ACCESS)) return false;
  D3D12_RAYTRACING_INSTANCE_DESC instance{};
  instance.Transform[0][0] = instance.Transform[1][1] = instance.Transform[2][2] = 1;
  instance.InstanceMask = 255;
  instance.AccelerationStructure = bottom.DestAccelerationStructureData;
  if (FAILED(instances->Map(0, nullptr, &data))) return false;
  memcpy(data, &instance, sizeof(instance));
  instances->Unmap(0, nullptr);
  if (FAILED(alloc_[0]->Reset()) || FAILED(list->Reset(alloc_[0].Get(), nullptr))) return false;
  D3D12_RESOURCE_BARRIER barrier{};
  barrier.Type = D3D12_RESOURCE_BARRIER_TYPE_UAV;
  for (auto build : {bottom, top}) {
    build.ScratchAccelerationStructureData = scratch->GetGPUVirtualAddress();
    list->BuildRaytracingAccelerationStructure(&build, 0, nullptr);
    list->ResourceBarrier(1, &barrier);
  }
  if (FAILED(list->Close())) return false;
  ID3D12CommandList* lists[] = {list.Get()};
  queue_->ExecuteCommandLists(1, lists);
  if (FAILED(queue_->Signal(fence_.Get(), ++fenceVal_))) return false;
  waitGpuIdle();
  tlog("DXR acceleration built");
  return SUCCEEDED(device->GetDeviceRemovedReason());
}
