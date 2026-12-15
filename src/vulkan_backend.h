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
  bool capturePNG(const std::string& path) override;
  void setSplatInstances(const uint32_t* data, int count) override;
  bool setAtlasTexture(const uint8_t* data, int w, int h, int mips,
                       const uint32_t* offsets, const uint32_t* pitches, int totalBytes) override;
  void draw(const Uniforms& u) override;
  void shutdown() override;
private:
  bool createSwapchain(uint32_t w, uint32_t h);
  void destroySwapchain();
  bool createPipeline(const std::vector<uint8_t>& vs, const std::vector<uint8_t>& ps);
  uint32_t findMemory(uint32_t typeBits, VkMemoryPropertyFlags props);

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
  VkDescriptorSet descSet_ = VK_NULL_HANDLE;
  VkPipelineLayout pipeLayout_ = VK_NULL_HANDLE;
  VkPipeline pipeline_ = VK_NULL_HANDLE;
  VkPipeline splatPipeline_ = VK_NULL_HANDLE;
  VkRenderPass splatPass_ = VK_NULL_HANDLE;
  std::vector<VkFramebuffer> splatFramebuffers_;
  int splatCells_ = 0;
  VkBuffer instBuf_ = VK_NULL_HANDLE;
  VkDeviceMemory instMem_ = VK_NULL_HANDLE;
  void* instData_ = nullptr;
  int instCount_ = 0;
  VkImage atlasImg_ = VK_NULL_HANDLE;
  VkDeviceMemory atlasMem_ = VK_NULL_HANDLE;
  VkImageView atlasView_ = VK_NULL_HANDLE;
  VkSampler atlasSampler_ = VK_NULL_HANDLE;
  int lastImgIdx_ = -1;
  VkBuffer ubo_ = VK_NULL_HANDLE;
  VkDeviceMemory uboMem_ = VK_NULL_HANDLE;
  void* uboData_ = nullptr;
  VkBuffer sandBuf_ = VK_NULL_HANDLE;
  VkDeviceMemory sandMem_ = VK_NULL_HANDLE;
  void* sandData_ = nullptr;
  static constexpr int kSandMaxCells = 6000000; // cells + heights + dist + advcoords at 1280x720
  VkCommandPool cmdPool_ = VK_NULL_HANDLE;
  VkCommandBuffer cmd_ = VK_NULL_HANDLE;
  VkSemaphore imgAvail_ = VK_NULL_HANDLE, renderDone_ = VK_NULL_HANDLE;
  VkFence fence_ = VK_NULL_HANDLE;
  uint32_t w_ = 0, h_ = 0;
  VkShaderModule vsMod_ = VK_NULL_HANDLE, psMod_ = VK_NULL_HANDLE;
};


