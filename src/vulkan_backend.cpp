#include "vulkan_backend.h"
#include "pngsave.h"
#include <cstdio>
#include <cstring>
#include <fstream>
static void vtlog(const char* s) { std::ofstream f(".shaderlab_trace.txt", std::ios::app); f << "vk: " << s << "\n"; }

#define VK_CHECK(x) do { VkResult _r = (x); if (_r != VK_SUCCESS) { char _b[256]; sprintf_s(_b, "Vulkan call failed %d at %s:%d\n", (int)_r, __FILE__, __LINE__); OutputDebugStringA(_b); return false; } } while(0)

uint32_t VulkanRenderer::findMemory(uint32_t typeBits, VkMemoryPropertyFlags props) {
  VkPhysicalDeviceMemoryProperties mp{};
  vkGetPhysicalDeviceMemoryProperties(phys_, &mp);
  for (uint32_t i = 0; i < mp.memoryTypeCount; ++i)
    if ((typeBits & (1u << i)) && (mp.memoryTypes[i].propertyFlags & props) == props) return i;
  return UINT32_MAX;
}

bool VulkanRenderer::init(HWND hwnd, uint32_t w, uint32_t h) {
  hwnd_ = hwnd; w_ = w; h_ = h;
  VkApplicationInfo app{VK_STRUCTURE_TYPE_APPLICATION_INFO};
  app.apiVersion = VK_API_VERSION_1_0; app.pApplicationName = "ShaderLab";
  const char* exts[] = {VK_KHR_SURFACE_EXTENSION_NAME, VK_KHR_WIN32_SURFACE_EXTENSION_NAME};
  VkInstanceCreateInfo ici{VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO};
  ici.pApplicationInfo = &app; ici.enabledExtensionCount = 2; ici.ppEnabledExtensionNames = exts;
  VK_CHECK(vkCreateInstance(&ici, nullptr, &inst_));
  VkWin32SurfaceCreateInfoKHR sci{VK_STRUCTURE_TYPE_WIN32_SURFACE_CREATE_INFO_KHR};
  sci.hwnd = hwnd; sci.hinstance = GetModuleHandle(nullptr);
  VK_CHECK(vkCreateWin32SurfaceKHR(inst_, &sci, nullptr, &surface_));

  uint32_t pdCount = 0;
  vkEnumeratePhysicalDevices(inst_, &pdCount, nullptr);
  if (pdCount == 0) return false;
  std::vector<VkPhysicalDevice> pds(pdCount);
  vkEnumeratePhysicalDevices(inst_, &pdCount, pds.data());
  // Prefer discrete GPU, else first
  phys_ = pds[0];
  for (auto pd : pds) {
    VkPhysicalDeviceProperties pp{}; vkGetPhysicalDeviceProperties(pd, &pp);
    if (pp.deviceType == VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU) { phys_ = pd; break; }
  }
  uint32_t qCount = 0;
  vkGetPhysicalDeviceQueueFamilyProperties(phys_, &qCount, nullptr);
  std::vector<VkQueueFamilyProperties> qs(qCount);
  vkGetPhysicalDeviceQueueFamilyProperties(phys_, &qCount, qs.data());
  for (uint32_t i = 0; i < qCount; ++i) {
    VkBool32 present = VK_FALSE;
    vkGetPhysicalDeviceSurfaceSupportKHR(phys_, i, surface_, &present);
    if ((qs[i].queueFlags & VK_QUEUE_GRAPHICS_BIT) && present) { queueFamily_ = i; break; }
  }
  if (queueFamily_ == UINT32_MAX) return false;

  float prio = 1.0f;
  VkDeviceQueueCreateInfo qci{VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO};
  qci.queueFamilyIndex = queueFamily_; qci.queueCount = 1; qci.pQueuePriorities = &prio;
  const char* devExts[] = {VK_KHR_SWAPCHAIN_EXTENSION_NAME};
  VkDeviceCreateInfo dci{VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO};
  dci.queueCreateInfoCount = 1; dci.pQueueCreateInfos = &qci;
  dci.enabledExtensionCount = 1; dci.ppEnabledExtensionNames = devExts;
  VK_CHECK(vkCreateDevice(phys_, &dci, nullptr, &dev_));
  vkGetDeviceQueue(dev_, queueFamily_, 0, &queue_);

  // render pass: single color attachment, present layout transitions handled by pass
  VkAttachmentDescription att{};
  att.format = VK_FORMAT_B8G8R8A8_UNORM; att.samples = VK_SAMPLE_COUNT_1_BIT;
  att.loadOp = VK_ATTACHMENT_LOAD_OP_CLEAR; att.storeOp = VK_ATTACHMENT_STORE_OP_STORE;
  att.initialLayout = VK_IMAGE_LAYOUT_UNDEFINED; att.finalLayout = VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL;
  VkAttachmentReference attRef{0, VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL};
  VkSubpassDescription sub{}; sub.pipelineBindPoint = VK_PIPELINE_BIND_POINT_GRAPHICS;
  sub.colorAttachmentCount = 1; sub.pColorAttachments = &attRef;
  VkRenderPassCreateInfo rp{VK_STRUCTURE_TYPE_RENDER_PASS_CREATE_INFO};
  rp.attachmentCount = 1; rp.pAttachments = &att; rp.subpassCount = 1; rp.pSubpasses = &sub;
  VK_CHECK(vkCreateRenderPass(dev_, &rp, nullptr, &renderPass_));
  // Second pass for grain splats: loads the base image, blends, then presents.
  {
    VkAttachmentDescription satt = att;
    satt.loadOp = VK_ATTACHMENT_LOAD_OP_LOAD;
    satt.initialLayout = VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL;
    satt.finalLayout = VK_IMAGE_LAYOUT_PRESENT_SRC_KHR;
    VkRenderPassCreateInfo srp{VK_STRUCTURE_TYPE_RENDER_PASS_CREATE_INFO};
    srp.attachmentCount = 1; srp.pAttachments = &satt; srp.subpassCount = 1; srp.pSubpasses = &sub;
    VK_CHECK(vkCreateRenderPass(dev_, &srp, nullptr, &splatPass_));
  }

  // Per-frame UBO, sand grid (binding 1) and grain instance (binding 2) buffers.
  for (int i = 0; i < kFrames; ++i) {
    VkMemoryRequirements mr{}, smr{}, imr{};
    VkMemoryAllocateInfo mai{VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO};
    VkBufferCreateInfo bci{VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO};
    bci.size = sizeof(Uniforms); bci.usage = VK_BUFFER_USAGE_UNIFORM_BUFFER_BIT;
    bci.sharingMode = VK_SHARING_MODE_EXCLUSIVE;
    VK_CHECK(vkCreateBuffer(dev_, &bci, nullptr, &ubo_[i]));
    vkGetBufferMemoryRequirements(dev_, ubo_[i], &mr);
    mai.allocationSize = mr.size;
    mai.memoryTypeIndex = findMemory(mr.memoryTypeBits, VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | VK_MEMORY_PROPERTY_HOST_COHERENT_BIT);
    VK_CHECK(vkAllocateMemory(dev_, &mai, nullptr, &uboMem_[i]));
    vkBindBufferMemory(dev_, ubo_[i], uboMem_[i], 0);
    vkMapMemory(dev_, uboMem_[i], 0, sizeof(Uniforms), 0, &uboData_[i]);

    VkBufferCreateInfo sbci{VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO};
    sbci.size = (VkDeviceSize)kSandMaxCells * sizeof(uint32_t);
    sbci.usage = VK_BUFFER_USAGE_STORAGE_BUFFER_BIT;
    sbci.sharingMode = VK_SHARING_MODE_EXCLUSIVE;
    VK_CHECK(vkCreateBuffer(dev_, &sbci, nullptr, &sandBuf_[i]));
    vkGetBufferMemoryRequirements(dev_, sandBuf_[i], &smr);
    VkMemoryAllocateInfo smai{VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO};
    smai.allocationSize = smr.size;
    smai.memoryTypeIndex = findMemory(smr.memoryTypeBits, VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | VK_MEMORY_PROPERTY_HOST_COHERENT_BIT);
    VK_CHECK(vkAllocateMemory(dev_, &smai, nullptr, &sandMem_[i]));
    vkBindBufferMemory(dev_, sandBuf_[i], sandMem_[i], 0);
    vkMapMemory(dev_, sandMem_[i], 0, sbci.size, 0, &sandData_[i]);

    VkBufferCreateInfo ibci{VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO};
    ibci.size = (VkDeviceSize)1000000 * 16;
    ibci.usage = VK_BUFFER_USAGE_STORAGE_BUFFER_BIT;
    ibci.sharingMode = VK_SHARING_MODE_EXCLUSIVE;
    VK_CHECK(vkCreateBuffer(dev_, &ibci, nullptr, &instBuf_[i]));
    vkGetBufferMemoryRequirements(dev_, instBuf_[i], &imr);
    VkMemoryAllocateInfo imai{VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO};
    imai.allocationSize = imr.size;
    imai.memoryTypeIndex = findMemory(imr.memoryTypeBits, VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | VK_MEMORY_PROPERTY_HOST_COHERENT_BIT);
    VK_CHECK(vkAllocateMemory(dev_, &imai, nullptr, &instMem_[i]));
    vkBindBufferMemory(dev_, instBuf_[i], instMem_[i], 0);
    vkMapMemory(dev_, instMem_[i], 0, ibci.size, 0, &instData_[i]);
  }

  // descriptor layout: 0=UBO, 1=sand grid, 2=grain instances, 3=atlas sampled
  // image, 4=atlas sampler (dxc SPIR-V emits texture/sampler as separate
  // descriptors; a combined sampler at binding 3 left the sampler bound to
  // the UBO at binding 0 in SPIR-V and the atlas sampled near-black),
  // 5=scene triangles, 6=scene BVH.
  VkDescriptorSetLayoutBinding db[8]{};
  db[0].binding = 0; db[0].descriptorType = VK_DESCRIPTOR_TYPE_UNIFORM_BUFFER; db[0].descriptorCount = 1;
  db[0].stageFlags = VK_SHADER_STAGE_FRAGMENT_BIT | VK_SHADER_STAGE_VERTEX_BIT;
  db[1].binding = 1; db[1].descriptorType = VK_DESCRIPTOR_TYPE_STORAGE_BUFFER; db[1].descriptorCount = 1;
  db[1].stageFlags = VK_SHADER_STAGE_FRAGMENT_BIT | VK_SHADER_STAGE_VERTEX_BIT; // splat VS reads grains too
  db[2].binding = 2; db[2].descriptorType = VK_DESCRIPTOR_TYPE_STORAGE_BUFFER; db[2].descriptorCount = 1;
  db[2].stageFlags = VK_SHADER_STAGE_VERTEX_BIT; // instance buffer read in splat VS
  db[3].binding = 3; db[3].descriptorType = VK_DESCRIPTOR_TYPE_SAMPLED_IMAGE; db[3].descriptorCount = 1;
  db[3].stageFlags = VK_SHADER_STAGE_FRAGMENT_BIT; // grain atlas sampled in PS
  db[4].binding = 4; db[4].descriptorType = VK_DESCRIPTOR_TYPE_SAMPLER; db[4].descriptorCount = 1;
  db[4].stageFlags = VK_SHADER_STAGE_FRAGMENT_BIT; // SandSamp register(s4)
  db[5].binding = 5; db[5].descriptorType = VK_DESCRIPTOR_TYPE_STORAGE_BUFFER; db[5].descriptorCount = 1;
  db[5].stageFlags = VK_SHADER_STAGE_FRAGMENT_BIT; // scene triangles (t5)
  db[6].binding = 6; db[6].descriptorType = VK_DESCRIPTOR_TYPE_STORAGE_BUFFER; db[6].descriptorCount = 1;
  db[6].stageFlags = VK_SHADER_STAGE_FRAGMENT_BIT; // scene BVH (t6)
  db[7].binding = 7; db[7].descriptorType = VK_DESCRIPTOR_TYPE_STORAGE_BUFFER; db[7].descriptorCount = 1;
  db[7].stageFlags = VK_SHADER_STAGE_VERTEX_BIT | VK_SHADER_STAGE_FRAGMENT_BIT; // photon grid u0/t7
  VkDescriptorSetLayoutCreateInfo dsl{VK_STRUCTURE_TYPE_DESCRIPTOR_SET_LAYOUT_CREATE_INFO};
  dsl.bindingCount = 8; dsl.pBindings = db;
  VK_CHECK(vkCreateDescriptorSetLayout(dev_, &dsl, nullptr, &dsl_));

  VkDescriptorPoolSize dps[4]{
    {VK_DESCRIPTOR_TYPE_UNIFORM_BUFFER, kFrames},
    {VK_DESCRIPTOR_TYPE_STORAGE_BUFFER, 5 * kFrames},
    {VK_DESCRIPTOR_TYPE_SAMPLED_IMAGE, kFrames},
    {VK_DESCRIPTOR_TYPE_SAMPLER, kFrames}};
  VkDescriptorPoolCreateInfo dpc{VK_STRUCTURE_TYPE_DESCRIPTOR_POOL_CREATE_INFO};
  dpc.maxSets = kFrames; dpc.poolSizeCount = 4; dpc.pPoolSizes = dps;
  VK_CHECK(vkCreateDescriptorPool(dev_, &dpc, nullptr, &descPool_));
  VkDescriptorSetLayout setLayouts[kFrames];
  for (int i = 0; i < kFrames; ++i) setLayouts[i] = dsl_;
  VkDescriptorSetAllocateInfo dsai{VK_STRUCTURE_TYPE_DESCRIPTOR_SET_ALLOCATE_INFO};
  dsai.descriptorPool = descPool_; dsai.descriptorSetCount = kFrames; dsai.pSetLayouts = setLayouts;
  VK_CHECK(vkAllocateDescriptorSets(dev_, &dsai, descSets_));
  for (int i = 0; i < kFrames; ++i) {
    VkDescriptorBufferInfo dbi{ubo_[i], 0, sizeof(Uniforms)};
    VkDescriptorBufferInfo sdbi{sandBuf_[i], 0, (VkDeviceSize)kSandMaxCells * sizeof(uint32_t)};
    VkDescriptorBufferInfo idbi{instBuf_[i], 0, (VkDeviceSize)1000000 * 16};
    VkWriteDescriptorSet wds[3]{};
    wds[0] = {VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET};
    wds[0].dstSet = descSets_[i]; wds[0].dstBinding = 0; wds[0].descriptorCount = 1;
    wds[0].descriptorType = VK_DESCRIPTOR_TYPE_UNIFORM_BUFFER; wds[0].pBufferInfo = &dbi;
    wds[1] = {VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET};
    wds[1].dstSet = descSets_[i]; wds[1].dstBinding = 1; wds[1].descriptorCount = 1;
    wds[1].descriptorType = VK_DESCRIPTOR_TYPE_STORAGE_BUFFER; wds[1].pBufferInfo = &sdbi;
    wds[2] = {VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET};
    wds[2].dstSet = descSets_[i]; wds[2].dstBinding = 2; wds[2].descriptorCount = 1;
    wds[2].descriptorType = VK_DESCRIPTOR_TYPE_STORAGE_BUFFER; wds[2].pBufferInfo = &idbi;
    vkUpdateDescriptorSets(dev_, 3, wds, 0, nullptr);
  }
  if (!setSceneGeometry(nullptr, 0, nullptr, 0)) return false;

  // Caustic photon grid (u7 shared by the photon and main passes).
  {
    VkBufferCreateInfo pb{VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO};
    pb.size = (VkDeviceSize)(kPhotonCells + linearPixels + historyCells) * 16;
    pb.usage = VK_BUFFER_USAGE_STORAGE_BUFFER_BIT | VK_BUFFER_USAGE_TRANSFER_DST_BIT | VK_BUFFER_USAGE_TRANSFER_SRC_BIT;
    pb.sharingMode = VK_SHARING_MODE_EXCLUSIVE;
    VK_CHECK(vkCreateBuffer(dev_, &pb, nullptr, &photonBuf_));
    VkMemoryRequirements pmr{};
    vkGetBufferMemoryRequirements(dev_, photonBuf_, &pmr);
    VkMemoryAllocateInfo pmai{VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO};
    pmai.allocationSize = pmr.size;
    pmai.memoryTypeIndex = findMemory(pmr.memoryTypeBits, VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT);
    VK_CHECK(vkAllocateMemory(dev_, &pmai, nullptr, &photonMem_));
    vkBindBufferMemory(dev_, photonBuf_, photonMem_, 0);
    for (int i = 0; i < kFrames; ++i) {
      VkDescriptorBufferInfo pdbi{photonBuf_, 0, pb.size};
      VkWriteDescriptorSet pw{VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET};
      pw.dstSet = descSets_[i]; pw.dstBinding = 7; pw.descriptorCount = 1;
      pw.descriptorType = VK_DESCRIPTOR_TYPE_STORAGE_BUFFER; pw.pBufferInfo = &pdbi;
      vkUpdateDescriptorSets(dev_, 1, &pw, 0, nullptr);
    }
  }

  VkPipelineLayoutCreateInfo pli{VK_STRUCTURE_TYPE_PIPELINE_LAYOUT_CREATE_INFO};
  pli.setLayoutCount = 1; pli.pSetLayouts = &dsl_;
  VK_CHECK(vkCreatePipelineLayout(dev_, &pli, nullptr, &pipeLayout_));

  VkCommandPoolCreateInfo cpc{VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO};
  cpc.flags = VK_COMMAND_POOL_CREATE_RESET_COMMAND_BUFFER_BIT; cpc.queueFamilyIndex = queueFamily_;
  VK_CHECK(vkCreateCommandPool(dev_, &cpc, nullptr, &cmdPool_));
  VkCommandBufferAllocateInfo cbai{VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO};
  cbai.commandPool = cmdPool_; cbai.level = VK_COMMAND_BUFFER_LEVEL_PRIMARY; cbai.commandBufferCount = kFrames;
  VK_CHECK(vkAllocateCommandBuffers(dev_, &cbai, cmd_));

  VkSemaphoreCreateInfo sem{VK_STRUCTURE_TYPE_SEMAPHORE_CREATE_INFO};
  VkFenceCreateInfo fen{VK_STRUCTURE_TYPE_FENCE_CREATE_INFO}; fen.flags = VK_FENCE_CREATE_SIGNALED_BIT;
  for (int i = 0; i < kFrames; ++i) {
    vkCreateSemaphore(dev_, &sem, nullptr, &imgAvail_[i]);
    vkCreateFence(dev_, &fen, nullptr, &fences_[i]);
  }

  {
    // 1x1 white placeholder atlas (replaced by setAtlasTexture in sand mode)
    std::vector<uint8_t> white(512, 255);
    uint32_t off0 = 0, pitch0 = 512;
    setAtlasTexture(white.data(), 1, 1, 1, &off0, &pitch0, 512);
  }
  if (!createSwapchain(w, h)) return false;
  return true;
}

bool VulkanRenderer::createSwapchain(uint32_t w, uint32_t h) {
  VkSurfaceCapabilitiesKHR caps{};
  vkGetPhysicalDeviceSurfaceCapabilitiesKHR(phys_, surface_, &caps);
  uint32_t fmtCount = 0;
  vkGetPhysicalDeviceSurfaceFormatsKHR(phys_, surface_, &fmtCount, nullptr);
  std::vector<VkSurfaceFormatKHR> fmts(fmtCount);
  vkGetPhysicalDeviceSurfaceFormatsKHR(phys_, surface_, &fmtCount, fmts.data());
  format_ = VK_FORMAT_B8G8R8A8_UNORM;
  for (auto& f : fmts) if (f.format == VK_FORMAT_B8G8R8A8_UNORM || f.format == VK_FORMAT_R8G8B8A8_UNORM) { format_ = f.format; break; }
  uint32_t imgCount = caps.minImageCount + 1;
  if (caps.maxImageCount > 0 && imgCount > caps.maxImageCount) imgCount = caps.maxImageCount;
  // Use the requested (physical-pixel) size, not caps.currentExtent: under DPI
  // virtualization the caps extent can be in logical units while iResolution is
  // physical, which shifted the base pass relative to the splat pass.
  VkExtent2D ext = VkExtent2D{w, h};
  // clamp
  if (ext.width < caps.minImageExtent.width) ext.width = caps.minImageExtent.width;
  if (ext.height < caps.minImageExtent.height) ext.height = caps.minImageExtent.height;
  if (ext.width > caps.maxImageExtent.width) ext.width = caps.maxImageExtent.width;
  if (ext.height > caps.maxImageExtent.height) ext.height = caps.maxImageExtent.height;

  VkSwapchainCreateInfoKHR sci{VK_STRUCTURE_TYPE_SWAPCHAIN_CREATE_INFO_KHR};
  sci.surface = surface_; sci.minImageCount = imgCount; sci.imageFormat = format_;
  sci.imageColorSpace = VK_COLOR_SPACE_SRGB_NONLINEAR_KHR;
  sci.imageExtent = ext; sci.imageArrayLayers = 1; sci.imageUsage = VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT;
  sci.imageSharingMode = VK_SHARING_MODE_EXCLUSIVE;
  sci.preTransform = caps.currentTransform;
  sci.compositeAlpha = VK_COMPOSITE_ALPHA_OPAQUE_BIT_KHR;
  sci.presentMode = VK_PRESENT_MODE_FIFO_KHR;
  sci.clipped = VK_TRUE;
  VK_CHECK(vkCreateSwapchainKHR(dev_, &sci, nullptr, &swap_));
  w_ = ext.width; h_ = ext.height;
  { char buf[128]; sprintf_s(buf, "swapchain extent %ux%u (requested %ux%u, caps %ux%u)", ext.width, ext.height, w, h, caps.currentExtent.width, caps.currentExtent.height); vtlog(buf); }

  uint32_t count = 0;
  vkGetSwapchainImagesKHR(dev_, swap_, &count, nullptr);
  swapImages_.resize(count); swapViews_.resize(count);
  vkGetSwapchainImagesKHR(dev_, swap_, &count, swapImages_.data());
  for (size_t i = 0; i < swapImages_.size(); ++i) {
    VkImageViewCreateInfo vi{VK_STRUCTURE_TYPE_IMAGE_VIEW_CREATE_INFO};
    vi.image = swapImages_[i]; vi.viewType = VK_IMAGE_VIEW_TYPE_2D; vi.format = format_;
    vi.subresourceRange = {VK_IMAGE_ASPECT_COLOR_BIT, 0, 1, 0, 1};
    vkCreateImageView(dev_, &vi, nullptr, &swapViews_[i]);
  }
  framebuffers_.resize(swapImages_.size());
  splatFramebuffers_.resize(swapImages_.size());
  renderDone_.resize(swapImages_.size(), VK_NULL_HANDLE);
  VkSemaphoreCreateInfo sem{VK_STRUCTURE_TYPE_SEMAPHORE_CREATE_INFO};
  for (size_t i = 0; i < swapImages_.size(); ++i) {
    vkCreateSemaphore(dev_, &sem, nullptr, &renderDone_[i]);
    VkFramebufferCreateInfo fi{VK_STRUCTURE_TYPE_FRAMEBUFFER_CREATE_INFO};
    fi.renderPass = renderPass_; fi.attachmentCount = 1; fi.pAttachments = &swapViews_[i];
    fi.width = w_; fi.height = h_; fi.layers = 1;
    vkCreateFramebuffer(dev_, &fi, nullptr, &framebuffers_[i]);
    fi.renderPass = splatPass_;
    vkCreateFramebuffer(dev_, &fi, nullptr, &splatFramebuffers_[i]);
  }
  return true;
}

void VulkanRenderer::destroySwapchain() {
  if (dev_ == VK_NULL_HANDLE) return;
  vkDeviceWaitIdle(dev_);
  for (auto fb : framebuffers_) if (fb) vkDestroyFramebuffer(dev_, fb, nullptr);
  for (auto fb : splatFramebuffers_) if (fb) vkDestroyFramebuffer(dev_, fb, nullptr);
  for (auto sem : renderDone_) if (sem) vkDestroySemaphore(dev_, sem, nullptr);
  renderDone_.clear();
  for (auto v : swapViews_) if (v) vkDestroyImageView(dev_, v, nullptr);
  framebuffers_.clear(); splatFramebuffers_.clear(); swapViews_.clear(); swapImages_.clear();
  if (swap_) { vkDestroySwapchainKHR(dev_, swap_, nullptr); swap_ = VK_NULL_HANDLE; }
}

bool VulkanRenderer::createPipeline(const std::vector<uint8_t>& vs, const std::vector<uint8_t>& ps) {
  VkShaderModuleCreateInfo smi{VK_STRUCTURE_TYPE_SHADER_MODULE_CREATE_INFO};
  smi.codeSize = vs.size(); smi.pCode = reinterpret_cast<const uint32_t*>(vs.data());
  VkShaderModule vsm = VK_NULL_HANDLE, psm = VK_NULL_HANDLE;
  if (vkCreateShaderModule(dev_, &smi, nullptr, &vsm) != VK_SUCCESS) return false;
  smi.codeSize = ps.size(); smi.pCode = reinterpret_cast<const uint32_t*>(ps.data());
  if (vkCreateShaderModule(dev_, &smi, nullptr, &psm) != VK_SUCCESS) { vkDestroyShaderModule(dev_, vsm, nullptr); return false; }

  VkPipelineShaderStageCreateInfo stages[2]{};
  stages[0] = {VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO};
  stages[0].stage = VK_SHADER_STAGE_VERTEX_BIT; stages[0].module = vsm; stages[0].pName = "VSMain";
  stages[1] = {VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO};
  stages[1].stage = VK_SHADER_STAGE_FRAGMENT_BIT; stages[1].module = psm; stages[1].pName = "PSMain";

  VkPipelineVertexInputStateCreateInfo vi{VK_STRUCTURE_TYPE_PIPELINE_VERTEX_INPUT_STATE_CREATE_INFO};
  VkPipelineInputAssemblyStateCreateInfo ia{VK_STRUCTURE_TYPE_PIPELINE_INPUT_ASSEMBLY_STATE_CREATE_INFO};
  ia.topology = VK_PRIMITIVE_TOPOLOGY_TRIANGLE_LIST;
  VkPipelineViewportStateCreateInfo vp{VK_STRUCTURE_TYPE_PIPELINE_VIEWPORT_STATE_CREATE_INFO};
  vp.viewportCount = 1; vp.scissorCount = 1;
  VkPipelineRasterizationStateCreateInfo rs{VK_STRUCTURE_TYPE_PIPELINE_RASTERIZATION_STATE_CREATE_INFO};
  rs.polygonMode = VK_POLYGON_MODE_FILL; rs.cullMode = VK_CULL_MODE_NONE;
  rs.frontFace = VK_FRONT_FACE_COUNTER_CLOCKWISE; rs.lineWidth = 1.0f;
  VkPipelineMultisampleStateCreateInfo ms{VK_STRUCTURE_TYPE_PIPELINE_MULTISAMPLE_STATE_CREATE_INFO};
  ms.rasterizationSamples = VK_SAMPLE_COUNT_1_BIT;
  VkPipelineColorBlendAttachmentState cb{};
  cb.colorWriteMask = VK_COLOR_COMPONENT_R_BIT | VK_COLOR_COMPONENT_G_BIT | VK_COLOR_COMPONENT_B_BIT | VK_COLOR_COMPONENT_A_BIT;
  VkPipelineColorBlendStateCreateInfo cbs{VK_STRUCTURE_TYPE_PIPELINE_COLOR_BLEND_STATE_CREATE_INFO};
  cbs.attachmentCount = 1; cbs.pAttachments = &cb;
  VkDynamicState dynStates[] = {VK_DYNAMIC_STATE_VIEWPORT, VK_DYNAMIC_STATE_SCISSOR};
  VkPipelineDynamicStateCreateInfo dyn{VK_STRUCTURE_TYPE_PIPELINE_DYNAMIC_STATE_CREATE_INFO};
  dyn.dynamicStateCount = 2; dyn.pDynamicStates = dynStates;

  VkGraphicsPipelineCreateInfo gp{VK_STRUCTURE_TYPE_GRAPHICS_PIPELINE_CREATE_INFO};
  gp.stageCount = 2; gp.pStages = stages;
  gp.pVertexInputState = &vi; gp.pInputAssemblyState = &ia;
  gp.pViewportState = &vp; gp.pRasterizationState = &rs; gp.pMultisampleState = &ms;
  gp.pColorBlendState = &cbs; gp.pDynamicState = &dyn;
  gp.layout = pipeLayout_; gp.renderPass = renderPass_; gp.subpass = 0;

  VkPipeline pipe = VK_NULL_HANDLE;
  VkResult r = vkCreateGraphicsPipelines(dev_, VK_NULL_HANDLE, 1, &gp, nullptr, &pipe);
  vkDestroyShaderModule(dev_, vsm, nullptr);
  vkDestroyShaderModule(dev_, psm, nullptr);
  if (r != VK_SUCCESS) return false;
  if (pipeline_) vkDestroyPipeline(dev_, pipeline_, nullptr); // old already idle (fence waited before swap in draw)
  pipeline_ = pipe;
  return true;
}

bool VulkanRenderer::setShaders(const std::vector<uint8_t>& vs, const std::vector<uint8_t>& ps) {
  vkDeviceWaitIdle(dev_);
  return createPipeline(vs, ps);
}

bool VulkanRenderer::setSplatShaders(const std::vector<uint8_t>& vs, const std::vector<uint8_t>& ps, int cellCount) {
  vkDeviceWaitIdle(dev_);
  VkShaderModuleCreateInfo smi{VK_STRUCTURE_TYPE_SHADER_MODULE_CREATE_INFO};
  smi.codeSize = vs.size(); smi.pCode = reinterpret_cast<const uint32_t*>(vs.data());
  VkShaderModule vsm = VK_NULL_HANDLE, psm = VK_NULL_HANDLE;
  if (vkCreateShaderModule(dev_, &smi, nullptr, &vsm) != VK_SUCCESS) return false;
  smi.codeSize = ps.size(); smi.pCode = reinterpret_cast<const uint32_t*>(ps.data());
  if (vkCreateShaderModule(dev_, &smi, nullptr, &psm) != VK_SUCCESS) { vkDestroyShaderModule(dev_, vsm, nullptr); return false; }
  VkPipelineShaderStageCreateInfo stages[2]{};
  stages[0] = {VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO};
  stages[0].stage = VK_SHADER_STAGE_VERTEX_BIT; stages[0].module = vsm; stages[0].pName = "VSMain";
  stages[1] = {VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO};
  stages[1].stage = VK_SHADER_STAGE_FRAGMENT_BIT; stages[1].module = psm; stages[1].pName = "PSMain";
  VkPipelineVertexInputStateCreateInfo vi{VK_STRUCTURE_TYPE_PIPELINE_VERTEX_INPUT_STATE_CREATE_INFO};
  VkPipelineInputAssemblyStateCreateInfo ia{VK_STRUCTURE_TYPE_PIPELINE_INPUT_ASSEMBLY_STATE_CREATE_INFO};
  ia.topology = VK_PRIMITIVE_TOPOLOGY_TRIANGLE_LIST;
  VkPipelineViewportStateCreateInfo vp{VK_STRUCTURE_TYPE_PIPELINE_VIEWPORT_STATE_CREATE_INFO};
  vp.viewportCount = 1; vp.scissorCount = 1;
  VkPipelineRasterizationStateCreateInfo rs{VK_STRUCTURE_TYPE_PIPELINE_RASTERIZATION_STATE_CREATE_INFO};
  rs.polygonMode = VK_POLYGON_MODE_FILL; rs.cullMode = VK_CULL_MODE_NONE;
  rs.frontFace = VK_FRONT_FACE_COUNTER_CLOCKWISE; rs.lineWidth = 1.0f;
  VkPipelineMultisampleStateCreateInfo ms{VK_STRUCTURE_TYPE_PIPELINE_MULTISAMPLE_STATE_CREATE_INFO};
  ms.rasterizationSamples = VK_SAMPLE_COUNT_1_BIT;
  VkPipelineColorBlendAttachmentState cb{};
  cb.blendEnable = VK_TRUE;
  cb.srcColorBlendFactor = VK_BLEND_FACTOR_SRC_ALPHA;
  cb.dstColorBlendFactor = VK_BLEND_FACTOR_ONE_MINUS_SRC_ALPHA;
  cb.colorBlendOp = VK_BLEND_OP_ADD;
  cb.srcAlphaBlendFactor = VK_BLEND_FACTOR_ONE;
  cb.dstAlphaBlendFactor = VK_BLEND_FACTOR_ZERO;
  cb.alphaBlendOp = VK_BLEND_OP_ADD;
  cb.colorWriteMask = VK_COLOR_COMPONENT_R_BIT | VK_COLOR_COMPONENT_G_BIT | VK_COLOR_COMPONENT_B_BIT | VK_COLOR_COMPONENT_A_BIT;
  VkPipelineColorBlendStateCreateInfo cbs{VK_STRUCTURE_TYPE_PIPELINE_COLOR_BLEND_STATE_CREATE_INFO};
  cbs.attachmentCount = 1; cbs.pAttachments = &cb;
  VkDynamicState dynStates[] = {VK_DYNAMIC_STATE_VIEWPORT, VK_DYNAMIC_STATE_SCISSOR};
  VkPipelineDynamicStateCreateInfo dyn{VK_STRUCTURE_TYPE_PIPELINE_DYNAMIC_STATE_CREATE_INFO};
  dyn.dynamicStateCount = 2; dyn.pDynamicStates = dynStates;
  VkGraphicsPipelineCreateInfo gp{VK_STRUCTURE_TYPE_GRAPHICS_PIPELINE_CREATE_INFO};
  gp.stageCount = 2; gp.pStages = stages;
  gp.pVertexInputState = &vi; gp.pInputAssemblyState = &ia;
  gp.pViewportState = &vp; gp.pRasterizationState = &rs; gp.pMultisampleState = &ms;
  gp.pColorBlendState = &cbs; gp.pDynamicState = &dyn;
  gp.layout = pipeLayout_; gp.renderPass = splatPass_; gp.subpass = 0;
  VkPipeline pipe = VK_NULL_HANDLE;
  VkResult r = vkCreateGraphicsPipelines(dev_, VK_NULL_HANDLE, 1, &gp, nullptr, &pipe);
  vkDestroyShaderModule(dev_, vsm, nullptr);
  vkDestroyShaderModule(dev_, psm, nullptr);
  if (r != VK_SUCCESS) return false;
  if (splatPipeline_) vkDestroyPipeline(dev_, splatPipeline_, nullptr);
  splatPipeline_ = pipe;
  splatCells_ = cellCount;
  return true;
}

bool VulkanRenderer::setPhotonShaders(const std::vector<uint8_t>& vs, const std::vector<uint8_t>& ps) {
  vkDeviceWaitIdle(dev_);
  VkShaderModuleCreateInfo smi{VK_STRUCTURE_TYPE_SHADER_MODULE_CREATE_INFO};
  smi.codeSize = vs.size(); smi.pCode = reinterpret_cast<const uint32_t*>(vs.data());
  VkShaderModule vsm = VK_NULL_HANDLE, psm = VK_NULL_HANDLE;
  if (vkCreateShaderModule(dev_, &smi, nullptr, &vsm) != VK_SUCCESS) return false;
  smi.codeSize = ps.size(); smi.pCode = reinterpret_cast<const uint32_t*>(ps.data());
  if (vkCreateShaderModule(dev_, &smi, nullptr, &psm) != VK_SUCCESS) { vkDestroyShaderModule(dev_, vsm, nullptr); return false; }
  VkPipelineShaderStageCreateInfo stages[2]{};
  stages[0] = {VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO};
  stages[0].stage = VK_SHADER_STAGE_VERTEX_BIT; stages[0].module = vsm; stages[0].pName = "VSMain";
  stages[1] = {VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO};
  stages[1].stage = VK_SHADER_STAGE_FRAGMENT_BIT; stages[1].module = psm; stages[1].pName = "PSPhoton";
  VkPipelineVertexInputStateCreateInfo vi{VK_STRUCTURE_TYPE_PIPELINE_VERTEX_INPUT_STATE_CREATE_INFO};
  VkPipelineInputAssemblyStateCreateInfo ia{VK_STRUCTURE_TYPE_PIPELINE_INPUT_ASSEMBLY_STATE_CREATE_INFO};
  ia.topology = VK_PRIMITIVE_TOPOLOGY_TRIANGLE_LIST;
  VkPipelineViewportStateCreateInfo vp{VK_STRUCTURE_TYPE_PIPELINE_VIEWPORT_STATE_CREATE_INFO};
  vp.viewportCount = 1; vp.scissorCount = 1;
  VkPipelineRasterizationStateCreateInfo rs{VK_STRUCTURE_TYPE_PIPELINE_RASTERIZATION_STATE_CREATE_INFO};
  rs.polygonMode = VK_POLYGON_MODE_FILL; rs.cullMode = VK_CULL_MODE_NONE;
  rs.frontFace = VK_FRONT_FACE_COUNTER_CLOCKWISE; rs.lineWidth = 1.0f;
  VkPipelineMultisampleStateCreateInfo ms{VK_STRUCTURE_TYPE_PIPELINE_MULTISAMPLE_STATE_CREATE_INFO};
  ms.rasterizationSamples = VK_SAMPLE_COUNT_1_BIT;
  VkPipelineColorBlendAttachmentState cb{};
  cb.colorWriteMask = VK_COLOR_COMPONENT_R_BIT | VK_COLOR_COMPONENT_G_BIT | VK_COLOR_COMPONENT_B_BIT | VK_COLOR_COMPONENT_A_BIT;
  VkPipelineColorBlendStateCreateInfo cbs{VK_STRUCTURE_TYPE_PIPELINE_COLOR_BLEND_STATE_CREATE_INFO};
  cbs.attachmentCount = 1; cbs.pAttachments = &cb;
  VkDynamicState dynStates[] = {VK_DYNAMIC_STATE_VIEWPORT, VK_DYNAMIC_STATE_SCISSOR};
  VkPipelineDynamicStateCreateInfo dyn{VK_STRUCTURE_TYPE_PIPELINE_DYNAMIC_STATE_CREATE_INFO};
  dyn.dynamicStateCount = 2; dyn.pDynamicStates = dynStates;
  VkGraphicsPipelineCreateInfo gp{VK_STRUCTURE_TYPE_GRAPHICS_PIPELINE_CREATE_INFO};
  gp.stageCount = 2; gp.pStages = stages;
  gp.pVertexInputState = &vi; gp.pInputAssemblyState = &ia;
  gp.pViewportState = &vp; gp.pRasterizationState = &rs; gp.pMultisampleState = &ms;
  gp.pColorBlendState = &cbs; gp.pDynamicState = &dyn;
  gp.layout = pipeLayout_; gp.renderPass = renderPass_; gp.subpass = 0;
  VkPipeline pipe = VK_NULL_HANDLE;
  VkResult r = vkCreateGraphicsPipelines(dev_, VK_NULL_HANDLE, 1, &gp, nullptr, &pipe);
  vkDestroyShaderModule(dev_, vsm, nullptr);
  vkDestroyShaderModule(dev_, psm, nullptr);
  if (r != VK_SUCCESS) return false;
  if (photonPipeline_) vkDestroyPipeline(dev_, photonPipeline_, nullptr);
  photonPipeline_ = pipe;
  return true;
}

void VulkanRenderer::resize(uint32_t w, uint32_t h) {
  if (w == 0 || h == 0 || (w == w_ && h == h_)) return;
  destroySwapchain();
  // render pass was created with B8... format; if swap format differs on some drivers,
  // recreate swapchain only (format chosen prefers B8/R8 which usually matches B8)
  createSwapchain(w, h);
}

void VulkanRenderer::waitAllFrames() {
  if (!dev_ || fences_[0] == VK_NULL_HANDLE) return;
  vkWaitForFences(dev_, kFrames, fences_, VK_TRUE, UINT64_MAX);
}

void VulkanRenderer::draw(const Uniforms& u) {
  if (!pipeline_ || !swap_) return;
  // iResolution must match the actual framebuffer extent, otherwise the base
  // pass (which derives grid coords from iResolution) shifts vs the splat pass
  // (which derives coords from iSandGrid) under DPI virtualization.
  Uniforms uu = u;
  uu.iResolutionX = (float)w_; uu.iResolutionY = (float)h_;
  const int slot = frameSlot_;
  frameSlot_ = (frameSlot_ + 1) % kFrames;
  // Reuse this slot's command buffer, UBO and dynamic buffers only after its
  // previous submission completes. The other slot may still be in flight.
  if (vkWaitForFences(dev_, 1, &fences_[slot], VK_TRUE, UINT64_MAX) != VK_SUCCESS) return;
  memcpy(uboData_[slot], &uu, sizeof(Uniforms));
  uint32_t imgIdx = 0;
  VkResult r = vkAcquireNextImageKHR(dev_, swap_, UINT64_MAX, imgAvail_[slot], VK_NULL_HANDLE, &imgIdx);
  // SUBOPTIMAL still acquires an image and signals the semaphore. Submit
  // the frame normally. Other failures must leave the fence signaled.
  if (r != VK_SUCCESS && r != VK_SUBOPTIMAL_KHR) return;
  lastImgIdx_ = (int)imgIdx;

  VkCommandBuffer cb = cmd_[slot];
  vkResetCommandBuffer(cb, 0);
  VkCommandBufferBeginInfo bi{VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO};
  vkBeginCommandBuffer(cb, &bi);
  VkClearValue clear{}; clear.color.float32[0] = 0; clear.color.float32[1] = 0;
  clear.color.float32[2] = 0; clear.color.float32[3] = 1;
  VkRenderPassBeginInfo rpbi{VK_STRUCTURE_TYPE_RENDER_PASS_BEGIN_INFO};
  rpbi.renderPass = renderPass_; rpbi.framebuffer = framebuffers_[imgIdx];
  rpbi.renderArea = {{0, 0}, {w_, h_}}; rpbi.clearValueCount = 1; rpbi.pClearValues = &clear;
  if (photonPipeline_) {
    // Clear the caustic photon grid, then make it writable by the photon pass.
    if (historyCells) {
      VkMemoryBarrier history{VK_STRUCTURE_TYPE_MEMORY_BARRIER};
      history.srcAccessMask = VK_ACCESS_SHADER_WRITE_BIT;
      history.dstAccessMask = VK_ACCESS_SHADER_READ_BIT | VK_ACCESS_SHADER_WRITE_BIT;
      vkCmdPipelineBarrier(cb, VK_PIPELINE_STAGE_FRAGMENT_SHADER_BIT,
                           VK_PIPELINE_STAGE_FRAGMENT_SHADER_BIT, 0,
                           1, &history, 0, nullptr, 0, nullptr);
    }
    vkCmdFillBuffer(cb, photonBuf_, 0, VkDeviceSize(kPhotonCells + linearPixels) * 16, 0);
    VkBufferMemoryBarrier fb{VK_STRUCTURE_TYPE_BUFFER_MEMORY_BARRIER};
    fb.srcAccessMask = VK_ACCESS_TRANSFER_WRITE_BIT;
    fb.dstAccessMask = VK_ACCESS_SHADER_WRITE_BIT;
    fb.srcQueueFamilyIndex = fb.dstQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED;
    fb.buffer = photonBuf_; fb.offset = 0; fb.size = VK_WHOLE_SIZE;
    vkCmdPipelineBarrier(cb, VK_PIPELINE_STAGE_TRANSFER_BIT,
                         VK_PIPELINE_STAGE_VERTEX_SHADER_BIT | VK_PIPELINE_STAGE_FRAGMENT_SHADER_BIT,
                         0, 0, nullptr, 1, &fb, 0, nullptr);
  }
  // A pilot reads the photon grid; the final draw reads other pixels' pilots.
  // Cross-pixel storage dependencies require a barrier outside the render pass.
  auto finishStoragePass = [&]() {
    vkCmdEndRenderPass(cb);
    VkMemoryBarrier done{VK_STRUCTURE_TYPE_MEMORY_BARRIER};
    done.srcAccessMask = VK_ACCESS_SHADER_WRITE_BIT | VK_ACCESS_COLOR_ATTACHMENT_WRITE_BIT;
    done.dstAccessMask = done.srcAccessMask | VK_ACCESS_SHADER_READ_BIT;
    const VkPipelineStageFlags stages = VK_PIPELINE_STAGE_FRAGMENT_SHADER_BIT |
                                        VK_PIPELINE_STAGE_COLOR_ATTACHMENT_OUTPUT_BIT;
    vkCmdPipelineBarrier(cb, stages, stages, 0, 1, &done, 0, nullptr, 0, nullptr);
    vkCmdBeginRenderPass(cb, &rpbi, VK_SUBPASS_CONTENTS_INLINE);
  };
  vkCmdBeginRenderPass(cb, &rpbi, VK_SUBPASS_CONTENTS_INLINE);
  VkViewport vp2{0, (float)h_, (float)w_, -(float)h_, 0, 1};
  VkRect2D sc{{0, 0}, {w_, h_}};
  if (photonPipeline_) {
    vkCmdBindPipeline(cb, VK_PIPELINE_BIND_POINT_GRAPHICS, photonPipeline_);
    vkCmdBindDescriptorSets(cb, VK_PIPELINE_BIND_POINT_GRAPHICS, pipeLayout_, 0, 1, &descSets_[slot], 0, nullptr);
    vkCmdSetViewport(cb, 0, 1, &vp2);
    vkCmdSetScissor(cb, 0, 1, &sc);
    vkCmdDraw(cb, 3, 1, 0, 0);
    finishStoragePass();
  }
  vkCmdBindPipeline(cb, VK_PIPELINE_BIND_POINT_GRAPHICS, pipeline_);
  vkCmdBindDescriptorSets(cb, VK_PIPELINE_BIND_POINT_GRAPHICS, pipeLayout_, 0, 1, &descSets_[slot], 0, nullptr);
  vkCmdSetViewport(cb, 0, 1, &vp2);
  vkCmdSetScissor(cb, 0, 1, &sc);
  if (adaptivePixels) {
    auto pilotViewport = vp2;
    pilotViewport.minDepth = 0.5f;
    vkCmdSetViewport(cb, 0, 1, &pilotViewport);
    vkCmdDraw(cb, 3, 1, 0, 0);
    vkCmdSetViewport(cb, 0, 1, &vp2);
    finishStoragePass();
  }
  vkCmdDraw(cb, 3, 1, 0, 0);
  vkCmdEndRenderPass(cb);
  // Second pass: instanced grain splats (also performs the PRESENT layout transition).
  {
    VkRenderPassBeginInfo spbi{VK_STRUCTURE_TYPE_RENDER_PASS_BEGIN_INFO};
    spbi.renderPass = splatPass_; spbi.framebuffer = splatFramebuffers_[imgIdx];
    spbi.renderArea = {{0, 0}, {w_, h_}};
    vkCmdBeginRenderPass(cb, &spbi, VK_SUBPASS_CONTENTS_INLINE);
    if (splatPipeline_ && instCount_ > 0) {
      vkCmdBindPipeline(cb, VK_PIPELINE_BIND_POINT_GRAPHICS, splatPipeline_);
      vkCmdBindDescriptorSets(cb, VK_PIPELINE_BIND_POINT_GRAPHICS, pipeLayout_, 0, 1, &descSets_[slot], 0, nullptr);
      vkCmdSetViewport(cb, 0, 1, &vp2);
      vkCmdSetScissor(cb, 0, 1, &sc);
      vkCmdDraw(cb, splatVertices(u), (uint32_t)instCount_, 0, 0);
    }
    vkCmdEndRenderPass(cb);
  }
  vkEndCommandBuffer(cb);

  VkPipelineStageFlags waitStage = VK_PIPELINE_STAGE_COLOR_ATTACHMENT_OUTPUT_BIT;
  VkSubmitInfo si{VK_STRUCTURE_TYPE_SUBMIT_INFO};
  si.waitSemaphoreCount = 1; si.pWaitSemaphores = &imgAvail_[slot]; si.pWaitDstStageMask = &waitStage;
  si.commandBufferCount = 1; si.pCommandBuffers = &cb;
  si.signalSemaphoreCount = 1; si.pSignalSemaphores = &renderDone_[imgIdx];
  vkResetFences(dev_, 1, &fences_[slot]);
  if (vkQueueSubmit(queue_, 1, &si, fences_[slot]) != VK_SUCCESS) {
    lastImgIdx_ = -1;
    vtlog("draw submission failed");
    PostQuitMessage(1);
    return;
  }

  VkPresentInfoKHR pi{VK_STRUCTURE_TYPE_PRESENT_INFO_KHR};
  pi.waitSemaphoreCount = 1; pi.pWaitSemaphores = &renderDone_[imgIdx];
  pi.swapchainCount = 1; pi.pSwapchains = &swap_; pi.pImageIndices = &imgIdx;
  vkQueuePresentKHR(queue_, &pi);
}

bool VulkanRenderer::dumpPhotonGrid(const std::string& path, bool linear) {
  if (!dev_ || !photonBuf_ || !cmd_[0]) return false;
  if (fences_[0] != VK_NULL_HANDLE) vkWaitForFences(dev_, 1, &fences_[0], VK_TRUE, UINT64_MAX);
  bool saved = false;
  const VkDeviceSize bytes = (VkDeviceSize)(linear ? linearPixels : kPhotonCells) * 16;
  VkBuffer staging = VK_NULL_HANDLE;
  VkDeviceMemory mem = VK_NULL_HANDLE;
  VkBufferCreateInfo bci{VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO};
  bci.size = bytes; bci.usage = VK_BUFFER_USAGE_TRANSFER_DST_BIT; bci.sharingMode = VK_SHARING_MODE_EXCLUSIVE;
  if (vkCreateBuffer(dev_, &bci, nullptr, &staging) != VK_SUCCESS) return false;
  VkMemoryRequirements mr{}; vkGetBufferMemoryRequirements(dev_, staging, &mr);
  VkMemoryAllocateInfo mai{VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO};
  mai.allocationSize = mr.size;
  mai.memoryTypeIndex = findMemory(mr.memoryTypeBits, VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | VK_MEMORY_PROPERTY_HOST_COHERENT_BIT);
  if (vkAllocateMemory(dev_, &mai, nullptr, &mem) != VK_SUCCESS) { vkDestroyBuffer(dev_, staging, nullptr); return false; }
  vkBindBufferMemory(dev_, staging, mem, 0);
  VkCommandBuffer cb = cmd_[0];
  vkResetCommandBuffer(cb, 0);
  VkCommandBufferBeginInfo bi{VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO};
  vkBeginCommandBuffer(cb, &bi);
  VkMemoryBarrier ready{VK_STRUCTURE_TYPE_MEMORY_BARRIER};
  ready.srcAccessMask = VK_ACCESS_SHADER_WRITE_BIT;
  ready.dstAccessMask = VK_ACCESS_TRANSFER_READ_BIT;
  vkCmdPipelineBarrier(cb, VK_PIPELINE_STAGE_FRAGMENT_SHADER_BIT, VK_PIPELINE_STAGE_TRANSFER_BIT,
                       0, 1, &ready, 0, nullptr, 0, nullptr);
  VkBufferCopy region{linear ? VkDeviceSize(kPhotonCells) * 16 : 0, 0, bytes};
  vkCmdCopyBuffer(cb, photonBuf_, staging, 1, &region);
  vkEndCommandBuffer(cb);
  VkSubmitInfo si{VK_STRUCTURE_TYPE_SUBMIT_INFO};
  si.commandBufferCount = 1; si.pCommandBuffers = &cb;
  if (vkQueueSubmit(queue_, 1, &si, VK_NULL_HANDLE) != VK_SUCCESS) {
    vkDestroyBuffer(dev_, staging, nullptr); vkFreeMemory(dev_, mem, nullptr); return false;
  }
  vkQueueWaitIdle(queue_);
  void* mapped = nullptr;
  if (vkMapMemory(dev_, mem, 0, bytes, 0, &mapped) != VK_SUCCESS) {
    vkDestroyBuffer(dev_, staging, nullptr); vkFreeMemory(dev_, mem, nullptr); return false;
  }
  {
    std::ofstream out(path, std::ios::binary);
    out.write((const char*)mapped, (std::streamsize)bytes);
    out.close();
    saved = out.good();
  }
  vkUnmapMemory(dev_, mem);
  vkDestroyBuffer(dev_, staging, nullptr);
  vkFreeMemory(dev_, mem, nullptr);
  return saved;
}

bool VulkanRenderer::capturePNG(const std::string& path) {
  if (!dev_ || !swap_ || lastImgIdx_ < 0 || w_ == 0 || h_ == 0) return false;
  waitAllFrames();
  VkDeviceSize bufSize = (VkDeviceSize)w_ * h_ * 4;
  VkBufferCreateInfo bci{VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO};
  bci.size = bufSize; bci.usage = VK_BUFFER_USAGE_TRANSFER_DST_BIT;
  bci.sharingMode = VK_SHARING_MODE_EXCLUSIVE;
  VkBuffer buf = VK_NULL_HANDLE;
  if (vkCreateBuffer(dev_, &bci, nullptr, &buf) != VK_SUCCESS) return false;
  VkMemoryRequirements mr{}; vkGetBufferMemoryRequirements(dev_, buf, &mr);
  VkMemoryAllocateInfo mai{VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO};
  mai.allocationSize = mr.size;
  mai.memoryTypeIndex = findMemory(mr.memoryTypeBits, VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | VK_MEMORY_PROPERTY_HOST_COHERENT_BIT);
  VkDeviceMemory mem = VK_NULL_HANDLE;
  if (vkAllocateMemory(dev_, &mai, nullptr, &mem) != VK_SUCCESS) { vkDestroyBuffer(dev_, buf, nullptr); return false; }
  vkBindBufferMemory(dev_, buf, mem, 0);

  VkCommandBuffer cb = cmd_[0];
  vkResetCommandBuffer(cb, 0);
  VkCommandBufferBeginInfo bi{VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO};
  vkBeginCommandBuffer(cb, &bi);
  VkImageMemoryBarrier bar{VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER};
  bar.srcAccessMask = 0; bar.dstAccessMask = VK_ACCESS_TRANSFER_READ_BIT;
  bar.oldLayout = VK_IMAGE_LAYOUT_PRESENT_SRC_KHR; bar.newLayout = VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL;
  bar.srcQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED; bar.dstQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED;
  bar.image = swapImages_[lastImgIdx_];
  bar.subresourceRange = {VK_IMAGE_ASPECT_COLOR_BIT, 0, 1, 0, 1};
  vkCmdPipelineBarrier(cb, VK_PIPELINE_STAGE_BOTTOM_OF_PIPE_BIT, VK_PIPELINE_STAGE_TRANSFER_BIT, 0, 0, nullptr, 0, nullptr, 1, &bar);
  VkBufferImageCopy region{};
  region.imageSubresource = {VK_IMAGE_ASPECT_COLOR_BIT, 0, 0, 1};
  region.imageExtent = {w_, h_, 1};
  vkCmdCopyImageToBuffer(cb, swapImages_[lastImgIdx_], VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL, buf, 1, &region);
  bar.srcAccessMask = VK_ACCESS_TRANSFER_READ_BIT; bar.dstAccessMask = 0;
  bar.oldLayout = VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL; bar.newLayout = VK_IMAGE_LAYOUT_PRESENT_SRC_KHR;
  vkCmdPipelineBarrier(cb, VK_PIPELINE_STAGE_TRANSFER_BIT, VK_PIPELINE_STAGE_BOTTOM_OF_PIPE_BIT, 0, 0, nullptr, 0, nullptr, 1, &bar);
  vkEndCommandBuffer(cb);
  vkResetFences(dev_, 1, &fences_[0]);
  VkSubmitInfo si{VK_STRUCTURE_TYPE_SUBMIT_INFO};
  si.commandBufferCount = 1; si.pCommandBuffers = &cb;
  if (vkQueueSubmit(queue_, 1, &si, fences_[0]) != VK_SUCCESS) { vkFreeMemory(dev_, mem, nullptr); vkDestroyBuffer(dev_, buf, nullptr); return false; }
  vkWaitForFences(dev_, 1, &fences_[0], VK_TRUE, UINT64_MAX);
  void* mapped = nullptr;
  if (vkMapMemory(dev_, mem, 0, bufSize, 0, &mapped) != VK_SUCCESS) { vkFreeMemory(dev_, mem, nullptr); vkDestroyBuffer(dev_, buf, nullptr); return false; }
  bool ok;
  if (format_ == VK_FORMAT_B8G8R8A8_UNORM) {
    // Swapchain is BGRA: convert to RGBA for the saver.
    std::vector<uint8_t> rgba((size_t)w_ * h_ * 4);
    const uint8_t* src = (const uint8_t*)mapped;
    for (size_t i = 0; i < (size_t)w_ * h_; ++i) {
      rgba[i * 4 + 0] = src[i * 4 + 2];
      rgba[i * 4 + 1] = src[i * 4 + 1];
      rgba[i * 4 + 2] = src[i * 4 + 0];
      rgba[i * 4 + 3] = src[i * 4 + 3];
    }
    ok = savePNGFromRGBA(path, rgba.data(), (int)w_, (int)h_);
  } else {
    ok = savePNGFromRGBA(path, (const uint8_t*)mapped, (int)w_, (int)h_);
  }
  vkUnmapMemory(dev_, mem);
  vkFreeMemory(dev_, mem, nullptr);
  vkDestroyBuffer(dev_, buf, nullptr);
  return ok;
}

bool VulkanRenderer::setAtlasTexture(const uint8_t* data, int w, int h, int mips,
                                     const uint32_t* offsets, const uint32_t* pitches, int totalBytes) {
  if (!dev_ || !data || w <= 0 || h <= 0 || mips <= 0) return false;
  vkDeviceWaitIdle(dev_);
  VkImageCreateInfo ii{VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO};
  ii.imageType = VK_IMAGE_TYPE_2D;
  ii.format = VK_FORMAT_R8G8B8A8_UNORM;
  ii.extent = {(uint32_t)w, (uint32_t)h, 1};
  ii.mipLevels = (uint32_t)mips;
  ii.arrayLayers = 1;
  ii.samples = VK_SAMPLE_COUNT_1_BIT;
  ii.tiling = VK_IMAGE_TILING_OPTIMAL;
  ii.usage = VK_IMAGE_USAGE_TRANSFER_DST_BIT | VK_IMAGE_USAGE_SAMPLED_BIT;
  ii.initialLayout = VK_IMAGE_LAYOUT_UNDEFINED;
  VkImage img = VK_NULL_HANDLE;
  if (vkCreateImage(dev_, &ii, nullptr, &img) != VK_SUCCESS) return false;
  VkMemoryRequirements mr{}; vkGetImageMemoryRequirements(dev_, img, &mr);
  VkMemoryAllocateInfo mai{VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO};
  mai.allocationSize = mr.size;
  mai.memoryTypeIndex = findMemory(mr.memoryTypeBits, VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT);
  VkDeviceMemory mem = VK_NULL_HANDLE;
  if (vkAllocateMemory(dev_, &mai, nullptr, &mem) != VK_SUCCESS) { vkDestroyImage(dev_, img, nullptr); return false; }
  vkBindImageMemory(dev_, img, mem, 0);

  VkBuffer sbuf = VK_NULL_HANDLE;
  VkDeviceMemory smem = VK_NULL_HANDLE;
  VkBufferCreateInfo sbci{VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO};
  sbci.size = (VkDeviceSize)totalBytes;
  sbci.usage = VK_BUFFER_USAGE_TRANSFER_SRC_BIT;
  if (vkCreateBuffer(dev_, &sbci, nullptr, &sbuf) != VK_SUCCESS) { vkFreeMemory(dev_, mem, nullptr); vkDestroyImage(dev_, img, nullptr); return false; }
  VkMemoryRequirements smr{}; vkGetBufferMemoryRequirements(dev_, sbuf, &smr);
  VkMemoryAllocateInfo smai{VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO};
  smai.allocationSize = smr.size;
  smai.memoryTypeIndex = findMemory(smr.memoryTypeBits, VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | VK_MEMORY_PROPERTY_HOST_COHERENT_BIT);
  if (vkAllocateMemory(dev_, &smai, nullptr, &smem) != VK_SUCCESS) { vkDestroyBuffer(dev_, sbuf, nullptr); vkFreeMemory(dev_, mem, nullptr); vkDestroyImage(dev_, img, nullptr); return false; }
  vkBindBufferMemory(dev_, sbuf, smem, 0);
  void* smapped = nullptr;
  vkMapMemory(dev_, smem, 0, (VkDeviceSize)totalBytes, 0, &smapped);
  memcpy(smapped, data, (size_t)totalBytes);

  VkCommandBuffer cb = cmd_[0];
  vkResetCommandBuffer(cb, 0);
  VkCommandBufferBeginInfo bi{VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO};
  vkBeginCommandBuffer(cb, &bi);
  VkImageMemoryBarrier bar{VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER};
  bar.srcAccessMask = 0; bar.dstAccessMask = VK_ACCESS_TRANSFER_WRITE_BIT;
  bar.oldLayout = VK_IMAGE_LAYOUT_UNDEFINED; bar.newLayout = VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL;
  bar.srcQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED; bar.dstQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED;
  bar.image = img;
  bar.subresourceRange = {VK_IMAGE_ASPECT_COLOR_BIT, 0, (uint32_t)mips, 0, 1};
  vkCmdPipelineBarrier(cb, VK_PIPELINE_STAGE_TOP_OF_PIPE_BIT, VK_PIPELINE_STAGE_TRANSFER_BIT, 0, 0, nullptr, 0, nullptr, 1, &bar);
  for (int lvl = 0; lvl < mips; ++lvl) {
    VkBufferImageCopy region{};
    region.bufferOffset = offsets[lvl];
    region.bufferRowLength = pitches[lvl] / 4;
    region.imageSubresource = {VK_IMAGE_ASPECT_COLOR_BIT, (uint32_t)lvl, 0, 1};
    region.imageExtent = {(uint32_t)std::max(1, w >> lvl), (uint32_t)std::max(1, h >> lvl), 1};
    vkCmdCopyBufferToImage(cb, sbuf, img, VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, 1, &region);
  }
  bar.srcAccessMask = VK_ACCESS_TRANSFER_WRITE_BIT; bar.dstAccessMask = VK_ACCESS_SHADER_READ_BIT;
  bar.oldLayout = VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL; bar.newLayout = VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL;
  vkCmdPipelineBarrier(cb, VK_PIPELINE_STAGE_TRANSFER_BIT, VK_PIPELINE_STAGE_FRAGMENT_SHADER_BIT, 0, 0, nullptr, 0, nullptr, 1, &bar);
  vkEndCommandBuffer(cb);
  vkResetFences(dev_, 1, &fences_[0]);
  VkSubmitInfo si{VK_STRUCTURE_TYPE_SUBMIT_INFO};
  si.commandBufferCount = 1; si.pCommandBuffers = &cb;
  vkQueueSubmit(queue_, 1, &si, fences_[0]);
  vkWaitForFences(dev_, 1, &fences_[0], VK_TRUE, UINT64_MAX);
  vkUnmapMemory(dev_, smem);
  vkDestroyBuffer(dev_, sbuf, nullptr);
  vkFreeMemory(dev_, smem, nullptr);

  VkImageViewCreateInfo vi{VK_STRUCTURE_TYPE_IMAGE_VIEW_CREATE_INFO};
  vi.image = img; vi.viewType = VK_IMAGE_VIEW_TYPE_2D; vi.format = VK_FORMAT_R8G8B8A8_UNORM;
  vi.subresourceRange = {VK_IMAGE_ASPECT_COLOR_BIT, 0, (uint32_t)mips, 0, 1};
  VkImageView view = VK_NULL_HANDLE;
  if (vkCreateImageView(dev_, &vi, nullptr, &view) != VK_SUCCESS) { vkFreeMemory(dev_, mem, nullptr); vkDestroyImage(dev_, img, nullptr); return false; }

  VkSampler sampler = VK_NULL_HANDLE;
  {
    VkSamplerCreateInfo sci{VK_STRUCTURE_TYPE_SAMPLER_CREATE_INFO};
    sci.magFilter = VK_FILTER_LINEAR; sci.minFilter = VK_FILTER_LINEAR;
    sci.mipmapMode = VK_SAMPLER_MIPMAP_MODE_LINEAR;
    sci.addressModeU = sci.addressModeV = sci.addressModeW = VK_SAMPLER_ADDRESS_MODE_REPEAT;
    sci.maxAnisotropy = 1.0f;
    sci.maxLod = (float)mips;
    vkCreateSampler(dev_, &sci, nullptr, &sampler);
  }
  VkDescriptorImageInfo diiImg{VK_NULL_HANDLE, view, VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL};
  VkDescriptorImageInfo diiSamp{sampler, VK_NULL_HANDLE, VK_IMAGE_LAYOUT_UNDEFINED};
  VkWriteDescriptorSet wds[2 * kFrames]{};
  for (int i = 0; i < kFrames; ++i) {
    wds[2 * i] = {VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET};
    wds[2 * i].dstSet = descSets_[i]; wds[2 * i].dstBinding = 3; wds[2 * i].descriptorCount = 1;
    wds[2 * i].descriptorType = VK_DESCRIPTOR_TYPE_SAMPLED_IMAGE; wds[2 * i].pImageInfo = &diiImg;
    wds[2 * i + 1] = {VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET};
    wds[2 * i + 1].dstSet = descSets_[i]; wds[2 * i + 1].dstBinding = 4; wds[2 * i + 1].descriptorCount = 1;
    wds[2 * i + 1].descriptorType = VK_DESCRIPTOR_TYPE_SAMPLER; wds[2 * i + 1].pImageInfo = &diiSamp;
  }
  vkUpdateDescriptorSets(dev_, 2 * kFrames, wds, 0, nullptr);

  if (atlasView_) vkDestroyImageView(dev_, atlasView_, nullptr);
  if (atlasSampler_) vkDestroySampler(dev_, atlasSampler_, nullptr);
  if (atlasImg_) vkDestroyImage(dev_, atlasImg_, nullptr);
  if (atlasMem_) vkFreeMemory(dev_, atlasMem_, nullptr);
  atlasImg_ = img; atlasMem_ = mem; atlasView_ = view; atlasSampler_ = sampler;
  vtlog("atlas texture applied");
  return true;
}

bool VulkanRenderer::setSceneGeometry(const uint8_t* triangles, uint32_t triangleCount,
                                      const uint8_t* bvh, uint32_t bvhNodeCount) {
  if (!dev_) return false;
  vkDeviceWaitIdle(dev_);
  auto makeBuf = [&](const void* data, uint32_t count, uint32_t stride,
                     VkBuffer& outBuf, VkDeviceMemory& outMem) -> bool {
    const uint32_t elems = count > 0 ? count : 1;
    const VkDeviceSize bytes = (VkDeviceSize)elems * stride;
    VkBufferCreateInfo bci{VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO};
    bci.size = bytes; bci.usage = VK_BUFFER_USAGE_STORAGE_BUFFER_BIT;
    bci.sharingMode = VK_SHARING_MODE_EXCLUSIVE;
    VkBuffer buf = VK_NULL_HANDLE;
    if (vkCreateBuffer(dev_, &bci, nullptr, &buf) != VK_SUCCESS) return false;
    VkMemoryRequirements mr{};
    vkGetBufferMemoryRequirements(dev_, buf, &mr);
    VkMemoryAllocateInfo mai{VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO};
    mai.allocationSize = mr.size;
    mai.memoryTypeIndex = findMemory(mr.memoryTypeBits, VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | VK_MEMORY_PROPERTY_HOST_COHERENT_BIT);
    VkDeviceMemory mem = VK_NULL_HANDLE;
    if (mai.memoryTypeIndex == UINT32_MAX || vkAllocateMemory(dev_, &mai, nullptr, &mem) != VK_SUCCESS) {
      vkDestroyBuffer(dev_, buf, nullptr);
      return false;
    }
    if (vkBindBufferMemory(dev_, buf, mem, 0) != VK_SUCCESS) {
      vkFreeMemory(dev_, mem, nullptr); vkDestroyBuffer(dev_, buf, nullptr); return false;
    }
    void* mapped = nullptr;
    if (vkMapMemory(dev_, mem, 0, bytes, 0, &mapped) != VK_SUCCESS) {
      vkFreeMemory(dev_, mem, nullptr); vkDestroyBuffer(dev_, buf, nullptr); return false;
    }
    if (count > 0 && data) memcpy(mapped, data, (size_t)bytes);
    else memset(mapped, 0, (size_t)bytes);
    vkUnmapMemory(dev_, mem);
    outBuf = buf; outMem = mem;
    return true;
  };
  VkBuffer triBuf = VK_NULL_HANDLE, bvhBuf = VK_NULL_HANDLE;
  VkDeviceMemory triMem = VK_NULL_HANDLE, bvhMem = VK_NULL_HANDLE;
  if (!makeBuf(triangles, triangleCount, kSceneTriangleStride, triBuf, triMem)) return false;
  if (!makeBuf(bvh, bvhNodeCount, kSceneBvhNodeStride, bvhBuf, bvhMem)) {
    vkDestroyBuffer(dev_, triBuf, nullptr); vkFreeMemory(dev_, triMem, nullptr); return false;
  }
  VkDescriptorBufferInfo tbi[kFrames], bbi[kFrames];
  for (int i = 0; i < kFrames; ++i) {
    tbi[i] = {triBuf, 0, VK_WHOLE_SIZE};
    bbi[i] = {bvhBuf, 0, VK_WHOLE_SIZE};
  }
  VkWriteDescriptorSet wds[2 * kFrames]{};
  for (int i = 0; i < kFrames; ++i) {
    wds[2 * i] = {VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET};
    wds[2 * i].dstSet = descSets_[i]; wds[2 * i].dstBinding = 5; wds[2 * i].descriptorCount = 1;
    wds[2 * i].descriptorType = VK_DESCRIPTOR_TYPE_STORAGE_BUFFER; wds[2 * i].pBufferInfo = &tbi[i];
    wds[2 * i + 1] = {VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET};
    wds[2 * i + 1].dstSet = descSets_[i]; wds[2 * i + 1].dstBinding = 6; wds[2 * i + 1].descriptorCount = 1;
    wds[2 * i + 1].descriptorType = VK_DESCRIPTOR_TYPE_STORAGE_BUFFER; wds[2 * i + 1].pBufferInfo = &bbi[i];
  }
  vkUpdateDescriptorSets(dev_, 2 * kFrames, wds, 0, nullptr);
  if (sceneTriBuf_) vkDestroyBuffer(dev_, sceneTriBuf_, nullptr);
  if (sceneTriMem_) vkFreeMemory(dev_, sceneTriMem_, nullptr);
  if (sceneBvhBuf_) vkDestroyBuffer(dev_, sceneBvhBuf_, nullptr);
  if (sceneBvhMem_) vkFreeMemory(dev_, sceneBvhMem_, nullptr);
  sceneTriBuf_ = triBuf; sceneTriMem_ = triMem;
  sceneBvhBuf_ = bvhBuf; sceneBvhMem_ = bvhMem;
  return true;
}

void VulkanRenderer::setSplatInstances(const uint32_t* data, int count) {
  const int slot = frameSlot_; // buffer used by the next draw()
  if (!instData_[slot] || !data || count <= 0) { instCount_ = 0; return; }
  if (vkWaitForFences(dev_, 1, &fences_[slot], VK_TRUE, UINT64_MAX) != VK_SUCCESS) return;
  int n = std::min(count, 1000000);
  memcpy(instData_[slot], data, (size_t)n * 16);
  instCount_ = n;
}

void VulkanRenderer::setSandData(const uint32_t* data, int w, int h) {
  const int slot = frameSlot_; // buffer used by the next draw()
  if (!sandData_[slot] || !data) return;
  if (vkWaitForFences(dev_, 1, &fences_[slot], VK_TRUE, UINT64_MAX) != VK_SUCCESS) return;
  size_t n = (size_t)std::min(w * h, kSandMaxCells);
  memcpy(sandData_[slot], data, n * sizeof(uint32_t));
}

void VulkanRenderer::shutdown() {
  if (dev_) vkDeviceWaitIdle(dev_);
  if (pipeline_) vkDestroyPipeline(dev_, pipeline_, nullptr);
  if (splatPipeline_) vkDestroyPipeline(dev_, splatPipeline_, nullptr);
  destroySwapchain();
  if (atlasView_) vkDestroyImageView(dev_, atlasView_, nullptr);
  if (atlasSampler_) vkDestroySampler(dev_, atlasSampler_, nullptr);
  if (atlasImg_) vkDestroyImage(dev_, atlasImg_, nullptr);
  if (atlasMem_) vkFreeMemory(dev_, atlasMem_, nullptr);
  if (photonBuf_) vkDestroyBuffer(dev_, photonBuf_, nullptr);
  if (photonMem_) vkFreeMemory(dev_, photonMem_, nullptr);
  if (sceneTriBuf_) vkDestroyBuffer(dev_, sceneTriBuf_, nullptr);
  if (sceneTriMem_) vkFreeMemory(dev_, sceneTriMem_, nullptr);
  if (sceneBvhBuf_) vkDestroyBuffer(dev_, sceneBvhBuf_, nullptr);
  if (sceneBvhMem_) vkFreeMemory(dev_, sceneBvhMem_, nullptr);
  for (int i = 0; i < kFrames; ++i) {
    if (instBuf_[i]) vkDestroyBuffer(dev_, instBuf_[i], nullptr);
    if (instMem_[i]) { if (instData_[i]) vkUnmapMemory(dev_, instMem_[i]); vkFreeMemory(dev_, instMem_[i], nullptr); }
    if (sandBuf_[i]) vkDestroyBuffer(dev_, sandBuf_[i], nullptr);
    if (sandMem_[i]) { if (sandData_[i]) vkUnmapMemory(dev_, sandMem_[i]); vkFreeMemory(dev_, sandMem_[i], nullptr); }
    if (ubo_[i]) vkDestroyBuffer(dev_, ubo_[i], nullptr);
    if (uboMem_[i]) { if (uboData_[i]) vkUnmapMemory(dev_, uboMem_[i]); vkFreeMemory(dev_, uboMem_[i], nullptr); }
    if (imgAvail_[i]) vkDestroySemaphore(dev_, imgAvail_[i], nullptr);
    if (fences_[i]) vkDestroyFence(dev_, fences_[i], nullptr);
  }
  if (cmdPool_) vkDestroyCommandPool(dev_, cmdPool_, nullptr);
  if (descPool_) vkDestroyDescriptorPool(dev_, descPool_, nullptr);
  if (pipeLayout_) vkDestroyPipelineLayout(dev_, pipeLayout_, nullptr);
  if (dsl_) vkDestroyDescriptorSetLayout(dev_, dsl_, nullptr);
  if (renderPass_) vkDestroyRenderPass(dev_, renderPass_, nullptr);
  if (splatPass_) vkDestroyRenderPass(dev_, splatPass_, nullptr);
  if (dev_) vkDestroyDevice(dev_, nullptr);
  if (surface_) vkDestroySurfaceKHR(inst_, surface_, nullptr);
  if (inst_) vkDestroyInstance(inst_, nullptr);
}
