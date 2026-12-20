#pragma once
#include "renderer.h"
#include <atomic>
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
  bool dumpPhotonGrid(const std::string& path, bool linear) override;
  bool capturePNG(const std::string& path) override;
  void setSplatInstances(const uint32_t* data, int count) override;
  bool setAtlasTexture(const uint8_t* data, int w, int h, int mips,
                       const uint32_t* offsets, const uint32_t* pitches, int totalBytes) override;
  bool setSceneGeometry(const uint8_t* triangles, uint32_t triangleCount,
                        const uint8_t* bvh, uint32_t bvhNodeCount) override;
  void draw(const Uniforms& u) override;
  void shutdown() override;
  bool skipPhotonClear = false;
  uint32_t ghostGridScale = 0, ghostActivePages = 0, ghostCoarsePages = 0;
  bool ghostVariable = false;
  void* syncTarget = nullptr;
  double drawWaitMs=0, readbackMs=0, handoffMs=0;
  bool requireWaveOps = false;
  uint32_t waveRows = 0;
  static std::string waveAdapterKey();
  bool enableGpuTiming();
  bool readGpuTiming(double& setupMs, double& mainMs, double& traceMs, double& resolveMs, int slot = -1);
  bool beginStream(bool half, bool variance, bool dedicated, bool timing);
  int streamDepth = 2;
  bool skipCapturePresent = false;
  unsigned skippedCapturePresents = 0;
  bool verifyCopy = false;
  bool copyTiming() const { return copyQueries_.Get() != nullptr; }
  double drawStartMs = 0, copyStartMs = 0, copyEndMs = 0;
  uint32_t streamBytes() const { return streamBytes_; }
  bool captureNext(int index) {
    if (copyFailed_ || pendingCopy_[index%streamDepth]) return false;
    captureIndex_ = index;
    return true;
  }
  struct StreamSample {
    double slotWaitMs = 0, receiverMs = 0, fenceMs = 0, hostCopyMs = 0;
  };
  bool readStream(int index, void* destination, StreamSample* sample);
  int streamSlot(int index) const { return captureSlots_[index % streamDepth]; }
  bool setWaveShaders(const std::vector<uint8_t>& vs, const std::vector<uint8_t>& trace,
                        const std::vector<uint8_t>& resolve);
private:
  void createRtvs();
  void waitGpuIdle();
  bool buildAcceleration(const uint8_t* triangles, uint32_t count);
  ComPtr<ID3D12Resource> blas_, tlas_;
  void waitFrameSlot(int slot);
  UINT descriptorOffset(int index) const;
  bool uploadSceneBuffer(ComPtr<ID3D12Resource>& buffer, const void* data, uint32_t count,
                         uint32_t stride, UINT descriptorIndex);
  HWND hwnd_ = nullptr;
  ComPtr<ID3D12QueryHeap> timestamps_;
  ComPtr<ID3D12Resource> timeReadback_;
  UINT64 ticksPerSecond_ = 0;
  UINT queryCount_ = 0;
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
  bool createFullscreen(const std::vector<uint8_t>& vs, const std::vector<uint8_t>& ps,
                        ComPtr<ID3D12PipelineState>& result);
  ComPtr<ID3D12PipelineState> waveTrace_, waveResolve_;
  ComPtr<ID3D12PipelineState> pso_;
  ComPtr<ID3D12PipelineState> splatPso_;
  ComPtr<ID3D12PipelineState> photonPso_;
  bool initHalfPack(bool variance, bool dedicated);
  void packHalf(ID3D12GraphicsCommandList* cmd, int i);
  bool initCopyQueue(bool timing);
  bool submitCopy(int i);
  bool waitCopy(int i);
  ComPtr<ID3D12CommandQueue> copyQueue_;
  ComPtr<ID3D12Fence> copyFence_;
  ComPtr<ID3D12CommandAllocator> copyAlloc_[kFrames];
  ComPtr<ID3D12GraphicsCommandList> copyCmd_[kFrames];
  ComPtr<ID3D12Resource> snapshot_[kFrames], copyTimes_;
  ComPtr<ID3D12QueryHeap> copyQueries_;
  UINT64 copySerial_ = 0, pendingCopy_[kFrames]{};
  UINT64 copyHz_ = 0, directOrigin_ = 0, copyOrigin_ = 0;
  double clockOffsetMs_ = 0;
  std::atomic<bool> copyFailed_{false};
  uint32_t streamBytes_ = 0, packedBytes_ = 0, checkOffset_ = 0;
  ComPtr<ID3D12RootSignature> packRoot_;
  ComPtr<ID3D12PipelineState> packPso_;
  ComPtr<ID3D12Resource> packed_;
  ComPtr<ID3D12Resource> captures_[kFrames], reference_[kFrames];
  int captureSlots_[kFrames] = {-1,-1,-1};
  int captureIndex_ = -1;
  ComPtr<ID3D12Resource> gridReadback_; // reused after synchronous sequence capture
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
