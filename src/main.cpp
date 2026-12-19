#include "renderer.h"
#include "dx12.h"
#include "vulkan_backend.h"
#include "../include/shaderlab/render_settings.h"
#include "sand_frame.h"
#include "mpm_clip.h"
#include "sand_showcase.h"
#include "../liquid/sand_cache.h"
#include <filesystem>
#include <fstream>
#include <iostream>
#include <sstream>
#include <algorithm>
#include <cctype>
#include <chrono>
#include <cmath>
#include <cstring>
#include <memory>
#include <set>
#include <utility>
#include <shellscalingapi.h>

namespace fs = std::filesystem;

// Physical-pixel scale for this window's monitor. GetClientRect returns
// logical (DIP) units when the process is not DPI-aware, which made the
// swapchain backbuffer smaller than the physical window (blurry upscale).
static float dpiScaleFor(HWND hwnd) {
  HMONITOR hm = MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST);
  UINT dpiX = 96, dpiY = 96;
  if (SUCCEEDED(GetDpiForMonitor(hm, MDT_EFFECTIVE_DPI, &dpiX, &dpiY)) && dpiX > 0)
    return (float)dpiX / 96.0f;
  return 1.0f;
}

static std::string quote(const std::string& s) { return "\"" + s + "\""; }

std::string findDxc() {
  const char* env = getenv("VULKAN_SDK");
  std::vector<fs::path> cands;
  if (env && *env) cands.push_back(fs::path(env) / "Bin" / "dxc.exe");
  cands.push_back("dxc.exe");
  if (fs::exists("C:\\VulkanSDK")) {
    for (auto& e : fs::directory_iterator("C:\\VulkanSDK"))
      cands.push_back(e.path() / "Bin" / "dxc.exe");
  }
  for (auto& c : cands) {
    if (fs::exists(c)) return c.string();
    if (c.string() == "dxc.exe") {
      // probe PATH
      if (system("where dxc >nul 2>&1") == 0) return "dxc.exe";
    }
  }
  return "";
}

static std::vector<uint8_t> readFile(const std::string& p) {
  std::ifstream f(p, std::ios::binary);
  if (!f) return {};
  return std::vector<uint8_t>((std::istreambuf_iterator<char>(f)), std::istreambuf_iterator<char>());
}
static std::string readText(const std::string& p) {
  std::ifstream f(p); if (!f) return "";
  std::stringstream ss; ss << f.rdbuf(); return ss.str();
}

bool compileShader(const std::string& dxcPath, bool vulkan,
                   const std::string& hlslPath,
                   const std::string& vsOut, const std::string& psOut,
                   std::string& logOut,
                   const std::string& photonPsOut) {
  if (dxcPath.empty()) { logOut = "dxc.exe not found. Install Vulkan SDK or put dxc on PATH.\n"; return false; }
  // DXC starts in the shader directory. Resolve relative paths before
  // changing directory, including scripts launched from the repository root.
  const auto source = fs::absolute(hlslPath).lexically_normal();
  std::string dir = source.parent_path().string();
  auto runOne = [&](const char* entry, const char* stage, const std::string& out) -> int {
    std::string spirv = vulkan ? " -spirv" : "";
    std::string cmd = quote(dxcPath) + " -T " + stage + " -E " + entry + spirv +
      " -Fo " + quote(out) + " " + quote(source.string());
    // Launch dxc directly (no shell): std::system() from this GUI app proved unreliable.
    SECURITY_ATTRIBUTES sa{}; sa.nLength = sizeof(sa); sa.bInheritHandle = TRUE;
    HANDLE hLog = CreateFileA((out + ".log").c_str(), GENERIC_WRITE, FILE_SHARE_READ, &sa, CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, nullptr);
    if (hLog == INVALID_HANDLE_VALUE) {
      std::ofstream f(".shaderlab_trace.txt", std::ios::app); f << "cannot create log for " << out << " err=" << GetLastError() << "\n";
      return -1;
    }
    STARTUPINFOA si{}; si.cb = sizeof(si);
    si.dwFlags = STARTF_USESTDHANDLES | STARTF_USESHOWWINDOW;
    si.wShowWindow = SW_HIDE;
    si.hStdOutput = hLog; si.hStdError = hLog; si.hStdInput = GetStdHandle(STD_INPUT_HANDLE);
    PROCESS_INFORMATION pi{};
    std::string cmdMut = cmd;
    BOOL okc = CreateProcessA(nullptr, cmdMut.data(), nullptr, nullptr, TRUE, CREATE_NO_WINDOW, nullptr,
                               dir.empty() ? nullptr : dir.c_str(), &si, &pi);
    DWORD gle = GetLastError();
    CloseHandle(hLog);
    if (!okc) {
      std::ofstream f(".shaderlab_trace.txt", std::ios::app); f << "CreateProcess failed gle=" << gle << " cmd=" << cmd << "\n";
      return -1;
    }
    WaitForSingleObject(pi.hProcess, INFINITE);
    DWORD rc = 0; GetExitCodeProcess(pi.hProcess, &rc);
    CloseHandle(pi.hThread); CloseHandle(pi.hProcess);
    { std::ofstream f(".shaderlab_trace.txt", std::ios::app); f << "dxc rc=" << rc << " cmd=" << cmd << "\n"; }
    return (int)rc;
  };
  int rcVs = runOne("VSMain", "vs_6_0", vsOut);
  int rcPs = runOne("PSMain", "ps_6_0", psOut);
  logOut = readText(vsOut + ".log") + readText(psOut + ".log");
  // Optional photon entry in the same file (caustic photon pass). The photon
  // pass is a fullscreen pixel shader at FL11.0, so it reuses VSMain.
  if (!photonPsOut.empty() && readText(source.string()).find("PSPhoton") != std::string::npos) {
    int rcPp = runOne("PSPhoton", "ps_6_0", photonPsOut);
    logOut += readText(photonPsOut + ".log");
    if (rcPp != 0) logOut += "photon compile failed\n";
  }
  // std::system return is implementation defined; success = output file exists & non-empty
  // and dxc log contains no "error". Prefer file check (robust on MSVC).
  auto outOk = [&](const std::string& p) { std::error_code ec; auto sz = fs::file_size(p, ec); return !ec && sz > 0; };
  bool ok = rcVs == 0 && rcPs == 0 && outOk(vsOut) && outOk(psOut) &&
            logOut.find("error") == std::string::npos &&
            logOut.find("FAILED") == std::string::npos;
  // Recompile freshness: dxc only writes Fo on success, so stale file risk:
  // delete outputs first in caller. Here treat missing log error as ok only if just written.
  return ok;
}

static LRESULT CALLBACK WndProc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp);
static HWND g_hwnd = nullptr;
static bool g_dragging = false;
static float g_mouseX = 0.5f, g_mouseY = 0.5f;
static float g_tweakAX = 0, g_tweakAY = 0, g_tweakAZ = 0;
static float g_tweakBX = 0, g_tweakBY = 0, g_tweakBZ = 0;
static float g_dragStartX = 0, g_dragStartY = 0, g_dragBaseX = 0, g_dragBaseY = 0;

static int64_t fileMtime(const std::string& p) {
  std::error_code ec; auto t = fs::last_write_time(p, ec);
  if (ec) return 0;
  return (int64_t)std::chrono::duration_cast<std::chrono::milliseconds>(t.time_since_epoch()).count();
}

static void traceLog(const char* s) {
  std::ofstream f(".shaderlab_trace.txt", std::ios::app);
  f << s << "\n";
}

static fs::path normalizeWatchPath(const fs::path& p) {
  std::error_code ec;
  fs::path abs = fs::absolute(p, ec);
  if (ec) abs = p;
  fs::path canon = fs::weakly_canonical(abs, ec);
  if (!ec) return canon;
  return abs.lexically_normal();
}

static bool parseIncludeLine(const std::string& line, std::string& out) {
  size_t i = 0;
  if (line.size() >= 3 && (unsigned char)line[0] == 0xEF && (unsigned char)line[1] == 0xBB && (unsigned char)line[2] == 0xBF) i = 3;
  while (i < line.size() && (line[i] == ' ' || line[i] == '\t')) ++i;
  if (i >= line.size() || line[i] != '#') return false;
  ++i;
  while (i < line.size() && (line[i] == ' ' || line[i] == '\t')) ++i;
  if (line.compare(i, 7, "include") != 0) return false;
  i += 7;
  while (i < line.size() && (line[i] == ' ' || line[i] == '\t')) ++i;
  if (i >= line.size() || (line[i] != '"' && line[i] != '<')) return false;
  const char close = line[i] == '"' ? '"' : '>';
  size_t end = line.find(close, i + 1);
  if (end == std::string::npos || end == i + 1) return false;
  out = line.substr(i + 1, end - i - 1);
  return true;
}

// Collect the shader itself plus every recursively included file. Missing
// includes stay in the list so creating the file later still triggers reload.
static void collectShaderDeps(const fs::path& root, std::vector<fs::path>& out) {
  std::vector<fs::path> stack{normalizeWatchPath(root)};
  std::set<std::string> seen;
  while (!stack.empty()) {
    fs::path p = stack.back();
    stack.pop_back();
    std::string key = p.string();
    std::transform(key.begin(), key.end(), key.begin(), [](unsigned char c) {
      return (char)std::tolower(c);
    });
    if (!seen.insert(key).second) continue;
    out.push_back(p);
    std::ifstream f(p);
    if (!f) continue;
    std::string line;
    while (std::getline(f, line)) {
      std::string inc;
      if (!parseIncludeLine(line, inc)) continue;
      fs::path ip(inc);
      if (ip.is_relative()) ip = p.parent_path() / ip;
      stack.push_back(normalizeWatchPath(ip));
    }
  }
}

int WINAPI WinMain(HINSTANCE hInst, HINSTANCE, LPSTR lpCmdLine, int) {
  // Physical pixels for window sizing (sand captures must fit the screen).
  SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
  traceLog("== start ==");
  traceLog(lpCmdLine ? lpCmdLine : "(no args)");
  // args: --vulkan | --dx12(default) [shader.hlsl]
  bool useVulkan = false;
  bool sandMode = false;
  bool pathMode = false;
  bool startPaused = false;
  bool pourMode = false;
  std::string clipName = "studio";
  bool mpm = false;
  bool studio = false;
  bool rightKey = false;
  bool showcase = false;
  bool closeUp = false;
  bool fixedLight = false;
  bool underwaterMode = false; // drives splat-pass mode uniform (iTweakA.w)
  bool heightfieldMode = false; // 05_heightfield3d: 3D surface pass replaces splats entirely
  bool headless = false;
  bool noSplat = false;
  int headlessFrames = 3;
  std::string headlessOut = "captures\\headless.png";
  std::string shaderPath, coastFile;
  std::string widthArg, heightArg, ssArg, atlasArg, atlasWArg, atlasHArg, aovArg, dumpPhotonsArg, samplesArg;
  int aov = 0;
  int samplesOverride = 0;
  {
    std::string cmd = lpCmdLine ? lpCmdLine : "";
    std::transform(cmd.begin(), cmd.end(), cmd.begin(), ::tolower);
    useVulkan = cmd.find("--vulkan") != std::string::npos;
    sandMode = cmd.find("--sand") != std::string::npos;
      pathMode = cmd.find("--path") != std::string::npos;
    startPaused = cmd.find("--pause") != std::string::npos;
    pourMode = cmd.find("--pour") != std::string::npos;
    mpm = cmd.find("--mpm") != std::string::npos;
    studio = sandMode && (mpm || cmd.find("--studio") != std::string::npos);
    closeUp = sandMode && cmd.find("--closeup") != std::string::npos;
    showcase = sandMode && cmd.find("--showcase") != std::string::npos;
    fixedLight = cmd.find("--fixedlight") != std::string::npos;
    headless = cmd.find("--headless") != std::string::npos;
    noSplat = cmd.find("--nosplat") != std::string::npos;
    {
      auto getArg = [&](const char* key) -> std::string {
        size_t p = cmd.find(key);
        if (p == std::string::npos) return "";
        size_t s = p + strlen(key), e = cmd.find(' ', s);
        return cmd.substr(s, e == std::string::npos ? cmd.size() - s : e - s);
      };
      std::string name = getArg("--clip=");
      if (!name.empty()) {
        if (name.size() > 48 || name.find_first_not_of("abcdefghijklmnopqrstuvwxyz0123456789_-") != std::string::npos)
          return 1;
        clipName = name;
      }
      coastFile=getArg("--headland-cache=");
      std::string o = getArg("--out=");
      if (!o.empty()) headlessOut = o;
      std::string f = getArg("--frames=");
      if (!f.empty()) headlessFrames = std::max(1, atoi(f.c_str()));
      if (headless) headlessFrames = std::max(2, headlessFrames); // the first present can be a warmup frame
      widthArg = getArg("--width=");
      heightArg = getArg("--height=");
      ssArg = getArg("--ss=");
      atlasArg = getArg("--atlas=");
      atlasWArg = getArg("--atlasw=");
      atlasHArg = getArg("--atlash=");
      aovArg = getArg("--aov=");
      if (!aovArg.empty()) aov = atoi(aovArg.c_str());
      dumpPhotonsArg = getArg("--dumpphotons=");
      samplesArg = getArg("--samples=");
      if (!samplesArg.empty()) samplesOverride = atoi(samplesArg.c_str());
    }
    // shader path: first token not starting with --
    std::stringstream ss(lpCmdLine ? lpCmdLine : "");
    std::string tok;
    while (ss >> tok) {
      if (tok.rfind("--", 0) != 0) { shaderPath = tok; break; }
    }
  }

  std::string dxc = findDxc();
  { std::string m = "dxc=" + dxc + " vulkan=" + (useVulkan ? "1" : "0"); traceLog(m.c_str()); }
  // default shader path: exe dir /shaders/main.hlsl, else cwd
  if (shaderPath.empty()) {
    char exeBuf[MAX_PATH]{};
    GetModuleFileNameA(nullptr, exeBuf, MAX_PATH);
    fs::path exeDir = fs::path(exeBuf).parent_path();
    fs::path cand = exeDir / "shaders" / "main.hlsl";
    if (!fs::exists(cand)) cand = fs::path("shaders") / "main.hlsl";
    shaderPath = cand.string();
  }
  // Strip quotes from shaderPath if present
  if (shaderPath.size() >= 2 && shaderPath.front() == '"') shaderPath.erase(shaderPath.begin());
  if (!shaderPath.empty() && shaderPath.back() == '"') shaderPath.pop_back();

  shaderPath=fs::absolute(shaderPath).string();
  if (pathMode) shaderPath = (fs::current_path() / "shaders/examples/30_path_cinematic.hlsl").string();
  using Coast=liquid::CoastCache<uint32_t,320*240*12+1280*720>;
  std::unique_ptr<Coast> coast;
  if(fs::path(shaderPath).filename()=="27_headland.hlsl"){
    if(sandMode){traceLog("Sand and coast require separate grid bindings");return 1;}
    try {coast=std::make_unique<Coast>(coastFile.empty()?"build/headland/sea.bin":coastFile);}
    catch(const std::exception& e){traceLog(e.what());return 1;}
  }
  WNDCLASSA wc{};
  wc.lpfnWndProc = WndProc; wc.hInstance = hInst; wc.lpszClassName = "ShaderLab";
  RegisterClassA(&wc);
  int winX = sandMode ? 80 : 120, winY = sandMode ? 25 : 60;
  int winW = sandMode ? 1450 : 1000, winH = sandMode ? 830 : 800; // DIP; 125% scaling -> ~1810x1040 physical
  if (!widthArg.empty()) winW = std::max(1, atoi(widthArg.c_str()));
  if (!heightArg.empty()) winH = std::max(1, atoi(heightArg.c_str()));
  g_hwnd = CreateWindowA("ShaderLab", useVulkan ? "ShaderLab [Vulkan] - editing shader auto-reloads"
                                                 : "ShaderLab [DX12] - editing shader auto-reloads",
                         WS_OVERLAPPEDWINDOW, winX, winY, winW, winH,
                         nullptr, nullptr, hInst, nullptr);
  if(coast){
    RECT rect{0,0,1280,720};
    AdjustWindowRect(&rect,WS_OVERLAPPEDWINDOW,FALSE);
    winW=rect.right-rect.left;winH=rect.bottom-rect.top;
    SetWindowPos(g_hwnd,nullptr,0,0,winW,winH,SWP_NOMOVE|SWP_NOZORDER);
  }
  if (!headless) { // headless: window is never shown (offscreen capture only)
    ShowWindow(g_hwnd, SW_SHOW);
    SetForegroundWindow(g_hwnd);
    SetWindowPos(g_hwnd, HWND_TOPMOST, winX, winY, winW, winH, SWP_SHOWWINDOW);
    SetWindowPos(g_hwnd, HWND_NOTOPMOST, winX, winY, winW, winH, SWP_SHOWWINDOW);
  }

  std::unique_ptr<IRenderer> renderer;
  if (useVulkan) renderer = std::make_unique<VulkanRenderer>();
  else renderer = std::make_unique<Dx12Renderer>();

  float dpiScale = dpiScaleFor(g_hwnd);
  float ssFactor = headless ? (ssArg.empty() ? 2.0f : std::max(1.0f, (float)atof(ssArg.c_str()))) : 1.0f; // headless captures render at 2x backbuffer (supersampled)
  RECT rc{}; GetClientRect(g_hwnd, &rc);
  uint32_t W = (uint32_t)std::max<LONG>(rc.right, 1), H = (uint32_t)std::max<LONG>(rc.bottom, 1);
  W = (uint32_t)std::lround(W * dpiScale * ssFactor); H = (uint32_t)std::lround(H * dpiScale * ssFactor); // physical (xSS headless) pixels
  bool explicitSize = !widthArg.empty() || !heightArg.empty();
  if(coast && headless && !explicitSize){W=1280;H=720;}
  traceLog("before init");
  traceLog("init: calling");
  if (!renderer->init(g_hwnd, W, H)) {
    MessageBoxA(g_hwnd, useVulkan ? "Vulkan init failed (driver/SDK?). See README." : "DX12 init failed (GPU/driver?).", "ShaderLab", MB_ICONERROR);
    return 1;
  }

  studio = studio && fs::path(shaderPath).filename() == "03_sand.hlsl";
  MpmClip clip;
  bool depthLayers = true;
  if (mpm) {
    std::ifstream input("build/"+clipName+".mpm", std::ios::binary);
    if (!studio || pourMode || !clip.load(input)) {
      MessageBoxA(g_hwnd, ("Check build/"+clipName+".mpm and use -Mpm with 03_sand.hlsl.").c_str(), "Studio", MB_ICONERROR);
      return 1;
    }
  }
  if (studio && !pourMode) showcase = true;
  SandSim sand;
  SandFrame frame;
  // Replaying the 2,400 growth steps on every reset stalls the UI.
  // Keep one pristine copy only in interactive sand sessions.
  std::unique_ptr<SandSim> initialSand;
  if (sandMode) {
    if (studio) sand.initStudio(); else sand.initScene();
    if (!headless) initialSand = std::make_unique<SandSim>(sand);
  }
  const bool startShowcase = showcase;
  const bool startPour = pourMode;
  if (sandMode) {
    std::vector<uint8_t> atlasBytes;
    int aw = 0, ah = 0, am = 0;
    std::vector<uint32_t> aoffs, apitch;
    if (generateSandAtlas(atlasBytes, aw, ah, am, aoffs, apitch)) {
      bool okAtlas = renderer->setAtlasTexture(atlasBytes.data(), aw, ah, am, aoffs.data(), apitch.data(), (int)atlasBytes.size());
      traceLog(okAtlas ? "atlas applied" : "atlas FAILED");
      if (!okAtlas) { std::ofstream(".shader_errors.txt") << "atlas texture upload failed\n"; }
    }
  }
  if (!atlasArg.empty()) {
    // Headless/tools path: replace the default atlas with a raw RGBA8 image
    // packed by tools/pack_texture.ps1 so scene shaders can sample real
    // textures through the existing t3 binding.
    std::ifstream af(atlasArg, std::ios::binary);
    std::vector<uint8_t> px((std::istreambuf_iterator<char>(af)), std::istreambuf_iterator<char>());
    int aw = atlasWArg.empty() ? 0 : atoi(atlasWArg.c_str());
    int ah = atlasHArg.empty() ? 0 : atoi(atlasHArg.c_str());
    if (aw <= 0 || ah <= 0 || px.size() != (size_t)aw * (size_t)ah * 4) {
      std::ofstream(".shader_errors.txt") << "atlas override: bad size\n";
      traceLog("atlas override: bad size");
    } else {
      std::vector<uint32_t> offs{0};
      std::vector<uint32_t> pits{(uint32_t)(aw * 4)};
      bool ok = renderer->setAtlasTexture(px.data(), aw, ah, 1, offs.data(), pits.data(), (int)px.size());
      traceLog(ok ? "atlas override applied" : "atlas override FAILED");
      if (!ok) std::ofstream(".shader_errors.txt") << "atlas override upload failed\n";
    }
  }
  traceLog("init ok");
  std::string tmpDir = (fs::temp_directory_path() / "shaderlab").string();
  { std::string m = "shader=" + shaderPath + " tmp=" + tmpDir + " exists=" + (fs::exists(shaderPath) ? "1" : "0"); traceLog(m.c_str()); }
  fs::create_directories(tmpDir);
  std::string vsOut = tmpDir + (useVulkan ? "\\vs.spv" : "\\vs.dxil");
  std::string psOut = tmpDir + (useVulkan ? "\\ps.spv" : "\\ps.dxil");

  bool frameDirty = true;
  std::string splatPath;
  if (sandMode && !noSplat) {
    fs::path dir = fs::path(shaderPath).parent_path();
    std::vector<fs::path> cands = {dir / "splat.hlsl", dir / ".." / "splat.hlsl", fs::path("shaders") / "splat.hlsl"};
    char exeBuf[MAX_PATH]{};
    GetModuleFileNameA(nullptr, exeBuf, MAX_PATH);
    cands.push_back(fs::path(exeBuf).parent_path() / "shaders" / "splat.hlsl");
    for (auto& c : cands) if (fs::exists(c)) { splatPath = c.lexically_normal().string(); break; }
  }

  // Generated geometry binary sits next to scene_generated.hlsl (shader dir).
  const std::string sceneBinPath = (fs::path(shaderPath).parent_path() / "scene_generated.bin").string();

  // Watch the shader, splat pass and their recursively included files, even
  // when a previous compile failed. Resolving timestamps independently also
  // catches edits to an include that predates the primary shader.
  std::vector<std::pair<std::string, int64_t>> watched;
  auto watch = [&](const fs::path& root) {
    std::vector<fs::path> deps;
    collectShaderDeps(root, deps);
    for (const auto& dep : deps) {
      std::string name = dep.string();
      bool known = false;
      for (const auto& [watchPath, modified] : watched) {
        if (watchPath.size() == name.size() &&
            _stricmp(watchPath.c_str(), name.c_str()) == 0) { known = true; break; }
      }
      if (!known) watched.emplace_back(name, fileMtime(name));
    }
  };
  auto tryCompileAndSet = [&]() -> bool {
    watch(shaderPath);
    watch(sceneBinPath);
    if (!splatPath.empty()) watch(splatPath);
    traceLog("compile start");
    fs::remove(vsOut); fs::remove(psOut);
    std::string ppsOut = tmpDir + (useVulkan ? "\\pps.spv" : "\\pps.dxil");
    fs::remove(ppsOut);
    std::string log;
    bool ok = compileShader(dxc, useVulkan, shaderPath, vsOut, psOut, log, ppsOut);
    { std::string m = std::string("compile ok=") + (ok ? "1" : "0") + " log: " + log.substr(0, 400); traceLog(m.c_str()); }
    if (!ok) {
      OutputDebugStringA(log.c_str());
      std::string title = (useVulkan ? "ShaderLab [Vulkan] COMPILE ERROR - " : "ShaderLab [DX12] COMPILE ERROR - ");
      SetWindowTextA(g_hwnd, (title + log.substr(0, 200)).c_str());
      // write human readable log next to exe
      std::ofstream(".shader_errors.txt") << log;
      return false;
    }
    underwaterMode = (shaderPath.find("underwater") != std::string::npos);
    heightfieldMode = (shaderPath.find("heightfield3d") != std::string::npos);
    // Compile both programs before replacing either pipeline. A syntax
    // error in splat.hlsl must leave the previous background in place.
    const bool splats = sandMode && !noSplat && !heightfieldMode;
    std::string svs = tmpDir + (useVulkan ? "\\splat_vs.spv" : "\\splat_vs.dxil");
    std::string sps = tmpDir + (useVulkan ? "\\splat_ps.spv" : "\\splat_ps.dxil");
    if (splats) {
      std::string slog;
      if (splatPath.empty() || !compileShader(dxc, useVulkan, splatPath, svs, sps, slog)) {
        const char* problem = splatPath.empty() ? "splat.hlsl not found" : "splat compile failed";
        traceLog(problem);
        std::ofstream(".shader_errors.txt") << problem << "\n" << slog;
        SetWindowTextA(g_hwnd, (std::string("ShaderLab - ") + problem).c_str());
        return false;
      }
    }
    auto vs = readFile(vsOut), ps = readFile(psOut);
    if (fs::exists(ppsOut)) {
      auto pps = readFile(ppsOut);
      if (!pps.empty() && !renderer->setPhotonShaders(vs, pps)) traceLog("photon pipeline failed");
    }

    { std::string m = "setShaders blobs vs=" + std::to_string(vs.size()) + " ps=" + std::to_string(ps.size()); traceLog(m.c_str()); }
    if (!renderer->setShaders(vs, ps)) {
      SetWindowTextA(g_hwnd, "ShaderLab pipeline create failed (check log)");
      return false;
    }
    {
      // scene_generated.bin: "SLM1" magic, u32 version=1, triangleCount, bvhNodeCount,
      // then triangleCount * 112-byte records and bvhNodeCount * 48-byte records.
      auto bin = readFile(sceneBinPath);
      bool applied = false;
      if (bin.size() >= 16 && memcmp(bin.data(), "SLM1", 4) == 0) {
        uint32_t ver = 0, triCount = 0, bvhCount = 0;
        memcpy(&ver, bin.data() + 4, 4);
        memcpy(&triCount, bin.data() + 8, 4);
        memcpy(&bvhCount, bin.data() + 12, 4);
        const uint64_t need = 16ull + (uint64_t)triCount * kSceneTriangleStride +
                              (uint64_t)bvhCount * kSceneBvhNodeStride;
        if (ver == 1 && bin.size() >= need) {
          applied = renderer->setSceneGeometry(
              bin.data() + 16, triCount,
              bin.data() + 16 + (size_t)triCount * kSceneTriangleStride, bvhCount);
        }
      }
      if (!applied) { std::string m = "scene geometry not applied: " + sceneBinPath; traceLog(m.c_str()); }
    }
    frameDirty = true;
    if (splats && !renderer->setSplatShaders(readFile(svs), readFile(sps), SandSim::W * SandSim::H)) {
      std::ofstream(".shader_errors.txt") << "splat pipeline failed\n";
      SetWindowTextA(g_hwnd, "ShaderLab - splat pipeline failed");
      return false;
    }
    if (sandMode && !heightfieldMode && !underwaterMode) {
      std::string title = useVulkan ? "ShaderLab [Vulkan]" : "ShaderLab [DX12]";
      if (mpm) title += " - " + clipName;
      title += mpm ? " - MLS-MPM   V: depth   C: close-up   Space: pause   Arrows: step   1/2/3: speed   R: restart" : " - P: pour   C: close-up   Space: pause   .: step   R: restart   WASD: sun";
      if (studio) title += "   L: switch key light";
      SetWindowTextA(g_hwnd, title.c_str());
    } else SetWindowTextA(g_hwnd, useVulkan ? "ShaderLab [Vulkan] OK - drag=mouse, WASD/QE=tweakB, R=reset, F=fullscreen, Esc=quit"
                                     : "ShaderLab [DX12] OK - drag=mouse, WASD/QE=tweakB, R=reset, F=fullscreen, Esc=quit");
    return true;
  };

  if (fs::exists(shaderPath)) {
    // Headless runs abort on the first failed compile so batch captures stay reproducible.
    if (!tryCompileAndSet() && headless) { renderer->shutdown(); return 1; }
  }
  else {
    SetWindowTextA(g_hwnd, ("Shader not found: " + shaderPath).c_str());
  }

  bool paused = startPaused;
  float animationTime = 0.0f;
  int sceneStep = 0;
  double playbackRate = 1.0;
  auto previous = std::chrono::steady_clock::now();
  double simAcc = 0.0; auto simLast = std::chrono::steady_clock::now();
  bool running = true;
  while (running) {
    MSG msg{};
    while (PeekMessageA(&msg, nullptr, 0, 0, PM_REMOVE)) {
      if (msg.message == WM_QUIT) running = false;
      TranslateMessage(&msg); DispatchMessageA(&msg);
    }
    if (!running) break;
    bool changed = false;
    for (auto& [path, modified] : watched) {
      auto now = fileMtime(path);
      if (now != 0 && now != modified) {
        modified = now;
        changed = true;
      }
    }
    if (changed) tryCompileAndSet();

    // keyboard tweaks
    auto tick = std::chrono::steady_clock::now();
    float dt = std::min(0.1f, std::chrono::duration<float>(tick - previous).count());
    previous = tick;
    bool focused = !headless && GetForegroundWindow() == g_hwnd;
    auto key = [focused](int code) { return focused ? GetAsyncKeyState(code) : 0; };
    if (!mpm && sandMode && (key('P') & 1)) {
      if (showcase) {
        auto light = SandShowcase::light(sceneStep, fixedLight || studio);
        g_tweakBX += light.first;
        g_tweakBY += light.second;
        pourMode = sceneStep < SandShowcase::pourSteps;
        showcase = false;
      }
      pourMode = !pourMode;
    }
    if (key('W') & 0x8000) g_tweakBY += dt;
    if (key('S') & 0x8000) g_tweakBY -= dt;
    if (key('A') & 0x8000) g_tweakBX -= dt;
    if (key('D') & 0x8000) g_tweakBX += dt;
    if (key('Q') & 0x8000) g_tweakBZ -= dt;
    if (key('E') & 0x8000) g_tweakBZ += dt;
    if (key('R') & 1) {
      if (initialSand) sand = *initialSand;
      else if (studio) sand.initStudio();
      else if (sandMode) sand.initScene();
      rightKey = false;
      showcase = startShowcase;
      pourMode = startPour;
      sceneStep = 0;
      frameDirty = true;
      simAcc = 0.0;
      simLast = std::chrono::steady_clock::now();
      paused = false; g_tweakAX = g_tweakAY = g_tweakAZ = 0;
      g_tweakBX = g_tweakBY = g_tweakBZ = 0; g_dragBaseX = g_dragBaseY = 0;
      animationTime = 0;
      previous = simLast;
    }
    if (key(VK_SPACE) & 1) paused = !paused;
    if (mpm && focused) {
      if (key('V') & 1) { depthLayers = !depthLayers; frameDirty = true; }
      if (key('1') & 1) playbackRate = 0.25;
      if (key('2') & 1) playbackRate = 0.5;
      if (key('3') & 1) playbackRate = 1.0;
      int direction = (key(VK_RIGHT) & 1) - (key(VK_LEFT) & 1);
      bool home = key(VK_HOME) & 1, end = key(VK_END) & 1;
      if (direction || home || end) {
        int jump = (key(VK_SHIFT) & 0x8000) ? 30 : 1;
        sceneStep = home ? 1 : end ? MpmClip::duration :
                    std::clamp(sceneStep + direction*jump, 1, MpmClip::duration);
        frameDirty = true;
        paused = true;
        simAcc = 0;
      }
    }
    if (key(VK_ESCAPE) & 0x8000) break;

    RECT cur{}; GetClientRect(g_hwnd, &cur);
    uint32_t cw = (uint32_t)std::lround(std::max<LONG>(cur.right, 1) * dpiScale * ssFactor);
    uint32_t ch = (uint32_t)std::lround(std::max<LONG>(cur.bottom, 1) * dpiScale * ssFactor);
    if(coast && headless && !explicitSize){cw=1280;ch=720;}
    if (cw != W || ch != H) { W = cw; H = ch; renderer->resize(W, H); }

    if (!paused) animationTime += dt;
    Uniforms u{};
    if (coast) {
      // Coast replay cycles the cached clip on active time; pausing freezes it.
      float t = float((headless ? 0LL : std::llround(animationTime * 30)) % coast->size()) / 30.f;
      try { renderer->setSandData(coast->sample(t), Coast::words, 1); }
      catch (const std::exception& e) { traceLog(e.what()); renderer->shutdown(); return 1; }
      u.iSandGridX = 320; u.iSandGridY = 240; u.iSandGridZ = .085f; u.iSandGridW = 28;
      u.iTime = t;
    } else {
      u.iTime = animationTime;
    }
    u.iResolutionX = (float)W; u.iResolutionY = (float)H;
    u.iMouseX = g_mouseX; u.iMouseY = g_mouseY;
    u.iTweakAX = g_tweakAX; u.iTweakAY = g_tweakAY; u.iTweakAZ = g_tweakAZ; u.iTweakAW = underwaterMode ? 1.0f : 0.0f;
    u.iTweakBX = g_tweakBX; u.iTweakBY = g_tweakBY; u.iTweakBZ = g_tweakBZ; u.iTweakBW = paused ? 1 : 0;
    if (sandMode) {
      u.iSandGridX = (float)SandSim::W; u.iSandGridY = (float)SandSim::H;
      if (key('C') & 1) closeUp = !closeUp;
      bool detail = closeUp && !heightfieldMode && !underwaterMode;
      // Both passes and the brush use this same bottom-left view rectangle.
      if (studio) {
        if (key('L') & 1) rightKey = !rightKey;
        if (rightKey) u.iTweakBX += 1.66f;
        u.sandFloor = SandSim::studioFloor;
        u.mpmPlayback = mpm ? clip.playbackMode() : 0.0f;
        if (mpm) u.iTweakAZ = clip.snow() ? -1.0f : clip.moisture();
        u.viewWidth = detail ? 128.0f : 224.0f;
        u.viewHeight = u.viewWidth * 9 / 16;
        u.viewX = (SandSim::W - u.viewWidth) * 0.5f;
        u.viewY = detail ? 30.0f : 18.0f;
      } else if (detail) {
        u.viewX = 345.0f; u.viewY = 340.0f;
        u.viewWidth = 560.0f; u.viewHeight = 315.0f;
      }
      int gx = int(u.viewX + g_mouseX * ((studio || detail) ? u.viewWidth : float(SandSim::W)));
      int gy = int(u.viewY + g_mouseY * ((studio || detail) ? u.viewHeight : float(SandSim::H)));
      bool shift = (key(VK_SHIFT) & 0x8000) != 0;
      if (!mpm && (key(VK_LBUTTON) & 0x8000)) {
        sand.stamp(gx, gy, studio ? (detail ? 1 : 2) : detail ? 6 : 13, 1, shift);
        frameDirty = true;
      }
      if (!mpm && (key(VK_RBUTTON) & 0x8000)) {
        sand.stamp(gx, gy, studio ? 1 : detail ? 4 : 10, 2, shift);
        frameDirty = true;
      }
      // One fixed step per offline showcase frame, independent of GPU speed.
      auto simNow = std::chrono::steady_clock::now();
      bool singleStep = (key(VK_OEM_PERIOD) & 1) && paused;
      if (!paused || singleStep) {
        int steps = 1;
        if (!singleStep && (!headless || !showcase)) {
          simAcc += std::chrono::duration<double>(simNow - simLast).count() * playbackRate;
          steps = std::min(3, int(simAcc * 60.0));
          simAcc -= steps / 60.0;
          if (simAcc > 0.25) simAcc = 0.0;
        }
        for (int s = 0; s < steps; ++s) {
          if (mpm) {
            if (sceneStep == MpmClip::duration) break;
            ++sceneStep;
            frameDirty = true;
            continue;
          }
          if (showcase ? sceneStep < SandShowcase::pourSteps : pourMode) sand.pourStep();
          sand.step(!underwaterMode && !heightfieldMode);
          frameDirty = true;
          ++sceneStep;
        }
      }
      simLast = simNow;
      if (showcase) {
        // A single daylight sweep over 720 simulation ticks, then hold sunset.
        auto [lightX, lightY] = SandShowcase::light(sceneStep, fixedLight || studio);
        u.iTweakBX += lightX;
        u.iTweakBY += lightY;
      }
      if (!underwaterMode && !heightfieldMode) u.iTime = sceneStep / 60.0f;
      if (frameDirty) {
        if (mpm) clip.build(sceneStep, sand, frame, depthLayers);
        else frame.build(sand, underwaterMode, heightfieldMode);
        renderer->setSandData(frame.grid.data(), int(frame.grid.size()), 1);
        renderer->setSplatInstances(frame.instances.empty() ? nullptr : frame.instances.data(),
                                    int(frame.instances.size() / 4));
        frameDirty = false;
      }
      u.iSandGridZ = float(frame.crestX);
      u.iSandGridW = float(frame.crestY);
      u.sandDust = frame.hasDust ? 1.0f : 0.0f;
    }
    // Debug AOV selector: rides in iMouse.z, which the generic scene shaders
    // do not otherwise use. Only set when requested so the sand path is intact.
    if (aov > 0) u.viewX = (float)aov;
    // Runtime sample count rides in iMouse.w (unused by the generic shaders),
    // so heavy scenes can be captured at high resolution inside the GPU
    // timeout. Only set when requested, to leave the sand path intact.
    if (samplesOverride > 0) u.viewY = (float)samplesOverride;
    renderer->draw(u);
    if (headless && --headlessFrames <= 0) break;
  }
  if (!dumpPhotonsArg.empty()) {
    bool okp = renderer->dumpPhotonGrid(dumpPhotonsArg);
    traceLog(okp ? "photon grid dump ok" : "photon grid dump FAILED");
  }
  if (headless) {
    bool okc = renderer->capturePNG(headlessOut);
    traceLog(okc ? "headless capture ok" : "headless capture FAILED");
    if (!okc) { std::ofstream(".shader_errors.txt") << "headless capturePNG failed backend=" << (useVulkan ? "vulkan" : "dx12") << "\n"; }
    if(!okc){renderer->shutdown();return 1;}
  }
  renderer->shutdown();
  return 0;
}

static LRESULT CALLBACK WndProc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp) {
  switch (msg) {
    case WM_DESTROY: PostQuitMessage(0); return 0;
    case WM_LBUTTONDOWN:
      g_dragging = true; g_dragStartX = (float)LOWORD(lp); g_dragStartY = (float)HIWORD(lp);
      g_dragBaseX = g_tweakAX; g_dragBaseY = g_tweakAY;
      SetCapture(hwnd); return 0;
    case WM_MOUSEMOVE: {
      RECT rc{}; GetClientRect(hwnd, &rc);
      float w = (float)std::max<LONG>(rc.right, 1), h = (float)std::max<LONG>(rc.bottom, 1);
      g_mouseX = (float)LOWORD(lp) / w; g_mouseY = 1.0f - (float)HIWORD(lp) / h;
      if (g_dragging) {
        g_tweakAX = g_dragBaseX + ((float)LOWORD(lp) - g_dragStartX) / w * 2.0f;
        g_tweakAY = g_dragBaseY - ((float)HIWORD(lp) - g_dragStartY) / h * 2.0f;
      }
      return 0;
    }
    case WM_LBUTTONUP: g_dragging = false; ReleaseCapture(); return 0;
    case WM_KEYDOWN:
      if (wp == 'F') {
        static bool fs = false; fs = !fs;
        if (fs) { SetWindowLongPtrA(hwnd, GWL_STYLE, WS_POPUP | WS_VISIBLE);
                  SetWindowPos(hwnd, HWND_TOP, 0, 0, GetSystemMetrics(SM_CXSCREEN), GetSystemMetrics(SM_CYSCREEN), SWP_FRAMECHANGED); }
        else { SetWindowLongPtrA(hwnd, GWL_STYLE, WS_OVERLAPPEDWINDOW | WS_VISIBLE);
               SetWindowPos(hwnd, nullptr, 100, 100, 1000, 800, SWP_FRAMECHANGED); }
      }
      return 0;
  }
  return DefWindowProcA(hwnd, msg, wp, lp);
}
