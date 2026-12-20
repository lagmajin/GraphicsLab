cmake_minimum_required(VERSION 3.20)
project(ShaderLab CXX)
set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

if(NOT WIN32)
  message(FATAL_ERROR "ShaderLab is Windows-only (Win32 + DX12/Vulkan)")
endif()

# Vulkan SDK (loader + headers) -dxc.exe also lives there
find_path(VULKAN_INCLUDE_DIR vulkan/vulkan.h
  HINTS "$ENV{VULKAN_SDK}/Include" "C:/VulkanSDK/1.4.341.1/Include")
find_library(VULKAN_LIB vulkan-1
  HINTS "$ENV{VULKAN_SDK}/Lib" "C:/VulkanSDK/1.4.341.1/Lib")
if(NOT VULKAN_INCLUDE_DIR OR NOT VULKAN_LIB)
  message(FATAL_ERROR "Vulkan SDK not found. Set VULKAN_SDK or install https://vulkan.lunarg.com/sdk/home")
endif()
message(STATUS "Vulkan include: ${VULKAN_INCLUDE_DIR}")
message(STATUS "Vulkan lib:     ${VULKAN_LIB}")

add_executable(shaderlab WIN32
  src/main.cpp
  src/dx12.cpp
  src/vulkan_backend.cpp
  src/sand.cpp
  src/sand_frame.cpp
)
target_include_directories(shaderlab PRIVATE src ${VULKAN_INCLUDE_DIR})
add_executable(normal_mips_test EXCLUDE_FROM_ALL tests/normal_mips_test.cpp)
target_include_directories(normal_mips_test PRIVATE src)
add_executable(exr_publisher_test EXCLUDE_FROM_ALL tests/exr_publisher_test.cpp)
target_include_directories(exr_publisher_test PRIVATE src)
target_link_libraries(shaderlab PRIVATE d3d12 dxgi shcore gdiplus ${VULKAN_LIB})
target_compile_definitions(shaderlab PRIVATE UNICODE _UNICODE WIN32_LEAN_AND_MEAN NOMINMAX)
target_compile_options(shaderlab PRIVATE /MP /W3 /permissive-)
# Per-monitor DPI aware from process start: without this Windows virtualizes the
# window and the swapchain backbuffer ends up smaller than the physical pixels,
# making the whole image look like a blurry low-res upscale.
set_property(TARGET shaderlab PROPERTY VS_DPI_AWARE "PerMonitor")

# Optional coastal example. The viewer and CPU cache builder need no CUDA.
add_executable(headland_cache EXCLUDE_FROM_ALL liquid/headland.cpp)
add_executable(headland_runoff EXCLUDE_FROM_ALL src/headland_runoff.cpp)
target_compile_features(headland_runoff PRIVATE cxx_std_17)
add_executable(headland_dxr EXCLUDE_FROM_ALL src/headland_dxr.cpp)
target_link_libraries(headland_dxr PRIVATE d3d12 dxgi)
option(HEADLAND_CUDA "Build the 3D FLIP cache generator for example 27" OFF)
if(HEADLAND_CUDA)
  enable_language(CUDA)
  add_executable(headland_flip EXCLUDE_FROM_ALL liquid/headland.cpp liquid/headland_flip.cu)
  target_compile_definitions(headland_flip PRIVATE HEADLAND_FLIP)
  set_target_properties(headland_flip PROPERTIES CUDA_STANDARD 17 CUDA_STANDARD_REQUIRED ON)
  if(MSVC)
    target_link_options(headland_flip PRIVATE /NODEFAULTLIB:LIBCMT)
  endif()
endif()
