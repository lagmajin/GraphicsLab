#pragma once
#include "renderer.h"
#include <wrl/client.h>
#include <d3d12.h>
#include <dxgi1_6.h>
using Microsoft::WRL::ComPtr;

class Dx12Renderer : public IRenderer {
public:
  bool init(HWND hwnd, uint32_t w, uint32_t h) override;
  bool setShaders(const std::vector<uint8_t>& vs, const std::vector<uint8_t>& ps) override;
  void resize(uint32_t w, uint32_t h) override;
  void setSandData(const uint32_t* data, int w, int h) override;
  bool setSplatShaders(const std::vector<uint8_t>& vs, const std::vector<uint8_t>& ps, int cellCount) override;
  bool setPhotonShaders(const std::vector<uint8_t>& vs, const std::vector<uint8_t>& ps) override;
  bool dumpPhotonGrid(const std::string& path) override;
  bool capturePNG(const std::string& path) override;
  void setSplatInstances(const uint32_t* data, int count) override;
  bool setAtlasTexture(const uint8_t* data, int w, int h, int mips,
                       const uint32_t* offsets, const uint32_t* pitches, int totalBytes) override;
  bool setSceneGeometry(const uint8_t* triangles, uint32_t triangleCount,
                        const uint8_t* bvh, uint32_t bvhNodeCount) override;
  void draw(const Uniforms& u) override;
  void shutdown() override;
private:
  void createRtvs();
  void waitGpuIdle();
  void waitFrameSlot(int slot);
  UINT descriptorOffset(int index) const;
  bool uploadSceneBuffer(ComPtr<ID3D12Resource>& buffer, const void* data, uint32_t count,
                         uint32_t stride, UINT descriptorIndex);
  HWND hwnd_ = nullptr;
  ComPtr<ID3D12Device> dev_;
  ComPtr<ID3D12CommandQueue> queue_;
  ComPtr<IDXGISwapChain3> swap_;
  static constexpr int kFrames = 3; // swapchain buffers and frames-in-flight
  ComPtr<ID3D12GraphicsCommandList> cmd_[kFrames];
  ComPtr<ID3D12CommandAllocator> alloc_[kFrames];
  ComPtr<ID3D12Fence> fence_;
  UINT64 fenceVal_ = 0;
  UINT64 slotFence_[kFrames] = {}; // last fence signaled for each frame slot
  HANDLE fenceEvent_ = nullptr;
  ComPtr<ID3D12Resource> rts_[kFrames];
  ComPtr<ID3D12DescriptorHeap> rtvHeap_, cbvHeap_;
  // Per-frame dynamic upload buffers: the GPU may still read a slot while the
  // CPU prepares later slots, so every slot owns its own resource.
  ComPtr<ID3D12Resource> sandBuf_[kFrames];
  uint8_t* sandData_[kFrames] = {};
  static constexpr int kSandMaxCells = 6000000; // cells + heights + dist + advcoords at 1280x720
  ComPtr<ID3D12RootSignature> rootSig_;
  ComPtr<ID3D12PipelineState> pso_;
  ComPtr<ID3D12PipelineState> splatPso_;
  ComPtr<ID3D12PipelineState> photonPso_;
  ComPtr<ID3D12Resource> photonBuf_; // caustic photon grid (UAV u0 / SRV t7)
  D3D12_RESOURCE_STATES photonState_ = D3D12_RESOURCE_STATE_COMMON;
  int splatCells_ = 0;
  ComPtr<ID3D12Resource> instBuf_[kFrames];
  uint8_t* instData_[kFrames] = {};
  int instCount_ = 0;
  ComPtr<ID3D12Resource> atlasTex_;
  ComPtr<ID3D12Resource> sceneTriBuf_, sceneBvhBuf_; // static SRVs t5/t6
  ComPtr<ID3D12Resource> cb_[kFrames];
  uint8_t* cbData_[kFrames] = {};
  uint32_t w_ = 0, h_ = 0;
  int frameIdx_ = 0;
  int frameSlot_ = 0; // slot the next draw/submission will use
};
