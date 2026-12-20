#pragma once
#include "renderer.h"
#ifndef VK_USE_PLATFORM_WIN32_KHR
#define VK_USE_PLATFORM_WIN32_KHR 1
#endif
#include <vulkan/vulkan.h>
#include <vector>

class VulkanRenderer : public IRenderer {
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
private:
  bool createSwapchain(uint32_t w, uint32_t h);
  void destroySwapchain();
  bool createPipeline(const std::vector<uint8_t>& vs, const std::vector<uint8_t>& ps);
  uint32_t findMemory(uint32_t typeBits, VkMemoryPropertyFlags props);
  void waitAllFrames();

  static constexpr int kFrames = 2; // frames in flight (may be less than swapchain image count)
  HWND hwnd_ = nullptr;
  VkInstance inst_ = VK_NULL_HANDLE;
  VkSurfaceKHR surface_ = VK_NULL_HANDLE;
  VkPhysicalDevice phys_ = VK_NULL_HANDLE;
  uint32_t queueFamily_ = UINT32_MAX;
  VkDevice dev_ = VK_NULL_HANDLE;
  VkQueue queue_ = VK_NULL_HANDLE;
  VkFormat format_ = VK_FORMAT_B8G8R8A8_UNORM;
  VkSwapchainKHR swap_ = VK_NULL_HANDLE;
  std::vector<VkImage> swapImages_;
  std::vector<VkImageView> swapViews_;
  std::vector<VkFramebuffer> framebuffers_;
  VkRenderPass renderPass_ = VK_NULL_HANDLE;
  VkDescriptorSetLayout dsl_ = VK_NULL_HANDLE;
  VkDescriptorPool descPool_ = VK_NULL_HANDLE;
  VkDescriptorSet descSets_[kFrames] = {};
  VkPipelineLayout pipeLayout_ = VK_NULL_HANDLE;
  VkPipeline pipeline_ = VK_NULL_HANDLE;
  VkPipeline splatPipeline_ = VK_NULL_HANDLE;
  VkPipeline photonPipeline_ = VK_NULL_HANDLE;
  VkBuffer photonBuf_ = VK_NULL_HANDLE;
  VkDeviceMemory photonMem_ = VK_NULL_HANDLE;
  VkRenderPass splatPass_ = VK_NULL_HANDLE;
  std::vector<VkFramebuffer> splatFramebuffers_;
  int splatCells_ = 0;
  // Per-frame dynamic buffers so the CPU can prepare frame N+1 while the GPU
  // still reads frame N resources.
  VkBuffer instBuf_[kFrames] = {};
  VkDeviceMemory instMem_[kFrames] = {};
  void* instData_[kFrames] = {};
  int instCount_ = 0;
  VkImage atlasImg_ = VK_NULL_HANDLE;
  VkDeviceMemory atlasMem_ = VK_NULL_HANDLE;
  VkImageView atlasView_ = VK_NULL_HANDLE;
  VkSampler atlasSampler_ = VK_NULL_HANDLE;
  VkBuffer sceneTriBuf_ = VK_NULL_HANDLE, sceneBvhBuf_ = VK_NULL_HANDLE;
  VkDeviceMemory sceneTriMem_ = VK_NULL_HANDLE, sceneBvhMem_ = VK_NULL_HANDLE;
  int lastImgIdx_ = -1;
  VkBuffer ubo_[kFrames] = {};
  VkDeviceMemory uboMem_[kFrames] = {};
  void* uboData_[kFrames] = {};
  VkBuffer sandBuf_[kFrames] = {};
  VkDeviceMemory sandMem_[kFrames] = {};
  void* sandData_[kFrames] = {};
  static constexpr int kSandMaxCells = 6000000; // cells + heights + dist + advcoords at 1280x720
  VkCommandPool cmdPool_ = VK_NULL_HANDLE;
  VkCommandBuffer cmd_[kFrames] = {};
  VkSemaphore imgAvail_[kFrames] = {};
  std::vector<VkSemaphore> renderDone_; // one per swapchain image
  VkFence fences_[kFrames] = {};
  uint32_t w_ = 0, h_ = 0;
  int frameSlot_ = 0; // slot the next draw/submission will use
};
