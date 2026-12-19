#include "dx12.h"
#include "pngsave.h"
#include <d3d12sdklayers.h>
#include <cfloat>
#include <cstdio>
#include <fstream>
static void tlog(const char* s) { std::ofstream f(".shaderlab_trace.txt", std::ios::app); f << "dx12: " << s << "\n"; }

static void throwHr(const char* what, HRESULT hr) {
  char buf[256];
  sprintf_s(buf, "%s failed: HRESULT 0x%08lX\n", what, (unsigned long)hr);
  OutputDebugStringA(buf);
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
    ComPtr<IDXGIAdapter1> adapter;
    if (SUCCEEDED(factory->EnumAdapterByGpuPreference(0, DXGI_GPU_PREFERENCE_HIGH_PERFORMANCE, IID_PPV_ARGS(&adapter)))) {
      if (FAILED(D3D12CreateDevice(adapter.Get(), D3D_FEATURE_LEVEL_11_0, IID_PPV_ARGS(&dev_)))) return false;
    } else if (FAILED(D3D12CreateDevice(nullptr, D3D_FEATURE_LEVEL_11_0, IID_PPV_ARGS(&dev_)))) return false;
  }
  tlog("device ok");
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
  cbv.Type = D3D12_DESCRIPTOR_HEAP_TYPE_CBV_SRV_UAV; cbv.NumDescriptors = 2 * kFrames + 4;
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
    prd.Width = (UINT64)kPhotonCells * 16;
    prd.Height = 1; prd.DepthOrArraySize = 1; prd.MipLevels = 1;
    prd.Format = DXGI_FORMAT_UNKNOWN; prd.SampleDesc.Count = 1;
    prd.Layout = D3D12_TEXTURE_LAYOUT_ROW_MAJOR;
    prd.Flags = D3D12_RESOURCE_FLAG_ALLOW_UNORDERED_ACCESS;
    if (FAILED(dev_->CreateCommittedResource(&php, D3D12_HEAP_FLAG_NONE, &prd,
        D3D12_RESOURCE_STATE_COMMON, nullptr, IID_PPV_ARGS(&photonBuf_)))) return false;
    D3D12_UNORDERED_ACCESS_VIEW_DESC uavd{};
    uavd.ViewDimension = D3D12_UAV_DIMENSION_BUFFER;
    uavd.Buffer.FirstElement = 0; uavd.Buffer.NumElements = kPhotonCells; uavd.Buffer.StructureByteStride = 16;
    D3D12_CPU_DESCRIPTOR_HANDLE uh = cbvHeap_->GetCPUDescriptorHandleForHeapStart();
    uh.ptr += descriptorOffset(2 * kFrames + 3);
    dev_->CreateUnorderedAccessView(photonBuf_.Get(), nullptr, &uavd, uh);

  }

  tlog("cb/rtv ok");
  // Root signature: CBV b0 + SRV t1 (sand grid) + SRV t2 (instances) + SRV t3 (atlas)
  // + SRV t5 (scene triangles) + SRV t6 (scene BVH) + static sampler
  D3D12_ROOT_PARAMETER rp[7]{};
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
  rsd.NumParameters = 7; rsd.pParameters = rp;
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
  // The previous PSO may still be referenced by submitted frames; release it only when idle.
  waitGpuIdle();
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
    pd.BlendState.RenderTarget[i].RenderTargetWriteMask = D3D12_COLOR_WRITE_ENABLE_ALL;
  }
  pd.DepthStencilState.DepthEnable = FALSE;
  pd.DepthStencilState.DepthWriteMask = D3D12_DEPTH_WRITE_MASK_ZERO;
  pd.DepthStencilState.DepthFunc = D3D12_COMPARISON_FUNC_LESS_EQUAL;
  pd.NumRenderTargets = 1; pd.RTVFormats[0] = DXGI_FORMAT_R8G8B8A8_UNORM;
  pd.SampleDesc.Count = 1;
  ComPtr<ID3D12PipelineState> newPso;
  HRESULT hr = dev_->CreateGraphicsPipelineState(&pd, IID_PPV_ARGS(&newPso));
  if (FAILED(hr)) { throwHr("CreateGraphicsPipelineState", hr); return false; }
  pso_ = newPso; // old PSO released after previous GPU work completes (fence waited in draw loop pattern)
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
    pd.BlendState.RenderTarget[i].RenderTargetWriteMask = D3D12_COLOR_WRITE_ENABLE_ALL;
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
    const UINT zeros[4] = {0, 0, 0, 0};
    cmd->ClearUnorderedAccessViewUint(uavGpu, uavCpu, photonBuf_.Get(), zeros, 0, nullptr);
    cmd->SetPipelineState(photonPso_.Get());
    cmd->SetGraphicsRootDescriptorTable(6, uavGpu);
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
  cmd->DrawInstanced(3, 1, 0, 0);
  if (splatPso_ && instCount_ > 0) {
    cmd->SetPipelineState(splatPso_.Get());
    cmd->DrawInstanced(splatVertices(u), (UINT)instCount_, 0, 0);
  }
  b.Transition.StateBefore = D3D12_RESOURCE_STATE_RENDER_TARGET;
  b.Transition.StateAfter = D3D12_RESOURCE_STATE_PRESENT;
  cmd->ResourceBarrier(1, &b);
  cmd->Close();
  ID3D12CommandList* lists[] = {cmd};
  queue_->ExecuteCommandLists(1, lists);
  swap_->Present(0, 0);
  queue_->Signal(fence_.Get(), ++fenceVal_);
  slotFence_[slot] = fenceVal_;
  if (frameIdx_ < 3) tlog("frame presented");
  frameIdx_++;
}

bool Dx12Renderer::dumpPhotonGrid(const std::string& path) {
  if (!dev_ || !photonBuf_ || !queue_ || !cmd_[0]) return false;
  waitGpuIdle();
  const UINT64 bytes = (UINT64)kPhotonCells * 16;
  D3D12_HEAP_PROPERTIES hp{}; hp.Type = D3D12_HEAP_TYPE_READBACK;
  D3D12_RESOURCE_DESC bd{};
  bd.Dimension = D3D12_RESOURCE_DIMENSION_BUFFER; bd.Width = bytes;
  bd.Height = 1; bd.DepthOrArraySize = 1; bd.MipLevels = 1;
  bd.Format = DXGI_FORMAT_UNKNOWN; bd.SampleDesc.Count = 1;
  bd.Layout = D3D12_TEXTURE_LAYOUT_ROW_MAJOR;
  ComPtr<ID3D12Resource> staging;
  if (FAILED(dev_->CreateCommittedResource(&hp, D3D12_HEAP_FLAG_NONE, &bd,
      D3D12_RESOURCE_STATE_COPY_DEST, nullptr, IID_PPV_ARGS(&staging)))) return false;
  alloc_[0]->Reset();
  cmd_[0]->Reset(alloc_[0].Get(), nullptr);
  ID3D12GraphicsCommandList* cmd = cmd_[0].Get();
  D3D12_RESOURCE_BARRIER b{};
  b.Type = D3D12_RESOURCE_BARRIER_TYPE_TRANSITION;
  b.Transition.pResource = photonBuf_.Get();
  b.Transition.StateBefore = photonState_;
  b.Transition.StateAfter = D3D12_RESOURCE_STATE_COPY_SOURCE;
  b.Transition.Subresource = D3D12_RESOURCE_BARRIER_ALL_SUBRESOURCES;
  cmd->ResourceBarrier(1, &b);
  cmd->CopyBufferRegion(staging.Get(), 0, photonBuf_.Get(), 0, bytes);
  b.Transition.StateBefore = D3D12_RESOURCE_STATE_COPY_SOURCE;
  b.Transition.StateAfter = photonState_;
  cmd->ResourceBarrier(1, &b);
  cmd->Close();
  ID3D12CommandList* lists[] = {cmd};
  queue_->ExecuteCommandLists(1, lists);
  queue_->Signal(fence_.Get(), ++fenceVal_);
  fence_->SetEventOnCompletion(fenceVal_, fenceEvent_);
  WaitForSingleObject(fenceEvent_, INFINITE);
  void* mapped = nullptr;
  D3D12_RANGE range{0, (SIZE_T)bytes};
  if (FAILED(staging->Map(0, &range, &mapped))) return false;
  {
    std::ofstream out(path, std::ios::binary);
    out.write((const char*)mapped, (std::streamsize)bytes);
  }
  D3D12_RANGE written{0, 0};
  staging->Unmap(0, &written);
  return true;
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
  return okTri && okBvh;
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
  for (int i = 0; i < kFrames; ++i) {
    if (instBuf_[i]) { instBuf_[i]->Unmap(0, nullptr); instBuf_[i].Reset(); }
    if (sandBuf_[i]) { sandBuf_[i]->Unmap(0, nullptr); sandBuf_[i].Reset(); }
    if (cb_[i]) { cb_[i]->Unmap(0, nullptr); cb_[i].Reset(); }
  }
  if (fenceEvent_) CloseHandle(fenceEvent_);
  dev_.Reset(); queue_.Reset(); swap_.Reset();
}
