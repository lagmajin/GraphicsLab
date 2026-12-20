#include "renderer.h"
#include <cstdio>
#include "dx12.h"
#include "exr_publisher.h"
#include "vulkan_backend.h"
#include "../include/shaderlab/render_settings.h"
#include "sand_frame.h"
#include "normal_mips.h"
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
                   const std::string& photonPsOut, bool inlineRays, bool waveQueues) {
  if (dxcPath.empty()) { logOut = "dxc.exe not found. Install Vulkan SDK or put dxc on PATH.\n"; return false; }
  // DXC starts in the shader directory. Resolve relative paths before
  // changing directory, including scripts launched from the repository root.
  const auto source = fs::absolute(hlslPath).lexically_normal();
  std::string dir = source.parent_path().string();
  auto runOne = [&](const char* entry, const char* stage, const std::string& out) -> int {
    std::string spirv = vulkan ? " -spirv" : "";
    std::string cmd = quote(dxcPath) + " -T " + stage + " -E " + entry + spirv + (inlineRays ? " -D USE_INLINE_DXR=1" : "") +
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
  int rcVs = runOne("VSMain", inlineRays ? "vs_6_5" : "vs_6_0", vsOut);
  int rcPs = runOne("PSMain", inlineRays ? "ps_6_5" : "ps_6_0", psOut);
  logOut = readText(vsOut + ".log") + readText(psOut + ".log");
  // Optional photon entry in the same file (caustic photon pass). The photon
  // pass is a fullscreen pixel shader at FL11.0, so it reuses VSMain.
  if (!photonPsOut.empty() && readText(source.string()).find("PSPhoton") != std::string::npos) {
    int rcPp = runOne("PSPhoton", inlineRays ? "ps_6_5" : "ps_6_0", photonPsOut);
    logOut += readText(photonPsOut + ".log");
    if (rcPp != 0) logOut += "photon compile failed\n";
  }
  if (waveQueues) {
    for (const char* entry : {"PSWaveTrace","PSWaveResolve"}) {
      const std::string output = psOut + "." + entry;
      const int rc = runOne(entry,inlineRays ? "ps_6_5" : "ps_6_0",output);
      logOut += readText(output + ".log");
      if (rc != 0) return false;
    }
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
  if (lpCmdLine && std::strcmp(lpCmdLine,"--wave-device")==0) {
    const auto key = Dx12Renderer::waveAdapterKey();
    DWORD written = 0;
    return !key.empty() && WriteFile(GetStdHandle(STD_OUTPUT_HANDLE), key.data(),
            DWORD(key.size()), &written, nullptr) && written==key.size() ? 0 : 1;
  }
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
  bool inlineRays = false, restirDI = false, restirGI = false, pathGuiding = false;
  bool adaptiveProduct = false, gpuTiming = false, skipPhotonClear = false, ghostTemporal = false;
  bool ghostVariable = false;
  uint32_t tileSize = 0, tileCells = 0, ghostHistoryCells = 0, ghostGridScale = 0;
  bool waveProposals = false;
  bool runtimeSeed = false;
  uint32_t waveSeed = 0;
  uint32_t waveCapacity = 0, waveCells = 0, waveStride = 3, waveRows = 0;
  bool streamHalf = false, streamVariance = false, dedicatedCopy = false;
  bool verifyCopy = false, pipeline = false, noPresent = false;
  unsigned streamSlots = 1;
  bool syncMapped = false;
  std::string streamName;
  bool gpuReplay = false, gpuProbe = false;
  bool wavePrepare = false, wavePrepared = false;
  std::vector<Uniforms> replayFrames;
  std::ofstream gpuTimes;
  int gpuWarmupMs = 0, probeGapMs = 0;
  bool ptFilter = false, rgbGuiding = false, restirPT = false, refineGuide = false, indirectBudget = false;
  bool normalMips = false;
  int headlessFrames = 3;
  int sequenceCount = 0, sequenceStart = 0, sequenceIndex = 0;
  double sequenceFps = 24.0;
  bool linearOutput = false, pathGuide = false, splitGuide = false, branchStats = false, branchHistory = false, adaptivePixels = false, temporalPixels = false, oidnGuides = false;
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
    // Match the cinematic example switch separately from path guiding.
    std::istringstream options(cmd);
    for (std::string arg; options >> arg;) {
      if (arg == "--path") pathMode = true;
      if (arg == "--path-guiding") pathGuiding = true;
      if (arg == "--pt-filter") ptFilter = true;
      if (arg == "--rgb-guiding") rgbGuiding = true;
      if (arg == "--restir-pt") restirPT = true;
      if (arg == "--refine-guide") refineGuide = true;
      if (arg=="--ghost-variable") ghostVariable=true;
      if (arg.rfind("--ghost-grid-scale=",0)==0) {
        ghostGridScale = uint32_t(strtoul(arg.c_str()+19,nullptr,10));
        if (!ghostGridScale || ghostGridScale>65535) return 1;
      }
      if (arg == "--skip-photon-clear") skipPhotonClear = true;
      if (arg.rfind("--gpu-warmup-ms=",0)==0)
        gpuWarmupMs = std::clamp(atoi(arg.c_str()+16),0,5000);
      if (arg == "--wave-proposals") waveProposals = true;
      if (arg.rfind("--wave-seed=",0)==0) {
        runtimeSeed = true;
        waveSeed = uint32_t(std::strtoul(arg.c_str()+12,nullptr,10));
      }
      if (arg.rfind("--wave-rows=",0)==0) {
        waveRows=uint32_t(atoi(arg.c_str()+12));
        if (!waveRows || waveRows>8192) return 1;
      }
      if (arg.rfind("--wave-capacity=",0)==0) {
        waveCapacity=uint32_t(atoi(arg.c_str()+16));
        if (!waveCapacity || waveCapacity>8388608) return 1;
      }
      if (arg.rfind("--wave-stride=",0)==0) {
        waveStride=uint32_t(atoi(arg.c_str()+14));
        if (waveStride!=3 && waveStride!=4 && waveStride!=5 && waveStride!=8) return 1;
      }
      if (arg == "--gpu-timing") gpuTiming = true;
      if (arg == "--sync-mapped") syncMapped=true;
      if (arg == "--exr-pipeline") pipeline = true;
      if (arg == "--exr-no-present") noPresent = true;
      if (arg == "--verify-exr-copy") verifyCopy = true;
      if (arg == "--exr-copy-queue") dedicatedCopy = true;
      if (arg == "--exr-pair") streamSlots = 2;
      if (arg == "--exr-triple") streamSlots = 3;
      if (arg == "--exr-half") streamHalf = true;
      if (arg == "--exr-variance") streamVariance = true;
      if (arg.rfind("--exr-stream=",0)==0) streamName = arg.substr(13);
      if (arg == "--gpu-replay") gpuReplay = true;
      if (arg == "--gpu-probe") gpuProbe = true;
      if (arg.rfind("--probe-gap-ms=",0)==0) probeGapMs = std::clamp(atoi(arg.c_str()+15),0,5000);
      if (arg == "--wave-prepare") wavePrepare = true;
      if (arg == "--wave-prepared") wavePrepared = true;
      if (arg.rfind("--product-tile=",0)==0) {
        tileSize = uint32_t(atoi(arg.c_str()+15));
        if (tileSize!=4 && tileSize!=8 && tileSize!=16) return 1;
        adaptiveProduct = true;
      }
      if (arg == "--ghost-temporal") ghostTemporal = true;
      if (arg.rfind("--ghost-history-cells=",0)==0) {
        const auto cells = strtoull(arg.c_str()+22,nullptr,10);
        if (!cells || cells>16121856ull) return 1;
        ghostHistoryCells = uint32_t(cells);
        ghostTemporal = true;
      }
      if (arg == "--adaptive-product") adaptiveProduct = true;
      if (arg == "--indirect-budget") indirectBudget = true;
    }
    startPaused = cmd.find("--pause") != std::string::npos;
    pourMode = cmd.find("--pour") != std::string::npos;
    mpm = cmd.find("--mpm") != std::string::npos;
    studio = sandMode && (mpm || cmd.find("--studio") != std::string::npos);
    closeUp = sandMode && cmd.find("--closeup") != std::string::npos;
    showcase = sandMode && cmd.find("--showcase") != std::string::npos;
    fixedLight = cmd.find("--fixedlight") != std::string::npos;
    headless = cmd.find("--headless") != std::string::npos;
    inlineRays = cmd.find("--dxr") != std::string::npos;
    restirGI = cmd.find("--restir-gi") != std::string::npos;
    restirDI = cmd.find("--restir-di") != std::string::npos;
    normalMips = cmd.find("--normal-mips") != std::string::npos;
    noSplat = cmd.find("--nosplat") != std::string::npos;
    {
      auto getArg = [&](const char* key) -> std::string {
        size_t p = cmd.find(key);
        if (p == std::string::npos) return "";
        size_t s = p + strlen(key);
        const bool quoted = p > 0 && cmd[p - 1] == '"';
        size_t e = cmd.find(quoted ? '"' : ' ', s);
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
      auto count = getArg("--sequence=");
      if (!count.empty()) {
        sequenceCount = atoi(count.c_str());
        linearOutput = cmd.find("--linear-output") != std::string::npos;
        pathGuide = linearOutput && cmd.find("--specular-guide") != std::string::npos;
        splitGuide = pathGuide && cmd.find("--split-dielectric") != std::string::npos;
        branchStats = splitGuide && cmd.find("--branch-stats") != std::string::npos;
        branchHistory = branchStats && cmd.find("--branch-history") != std::string::npos;
        oidnGuides = linearOutput && cmd.find("--oidn-guides") != std::string::npos;
        temporalPixels = cmd.find("--temporal-pixels") != std::string::npos;
        adaptivePixels = linearOutput && cmd.find("--adaptive-pixels") != std::string::npos;
        auto fps = getArg("--fps=");
        auto start = getArg("--start-frame=");
        if (!fps.empty()) sequenceFps = atof(fps.c_str());
        if (!start.empty()) sequenceStart = atoi(start.c_str());
        if (!headless || sequenceCount < 1 || sequenceStart < 0 ||
            !(sequenceFps > 0 && sequenceFps <= 1000)) return 1;
        headlessFrames = 2; // warm up once, then capture frame zero
      }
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
  // The tuner compiles each candidate into its own temporary directory.
  // No DX12 device is created until all CPU compilation jobs have ended.
  if (wavePrepare || wavePrepared) {
    if (!headless || !noSplat || useVulkan || !tileSize || !linearOutput ||
        !sequenceCount || pathMode || wavePrepare==wavePrepared) return 1;
    if (wavePrepare) {
      fs::path out = shaderPath + ".compiled";
      if (!fs::create_directory(out)) return 1;
      std::string log;
      const bool ok = compileShader(dxc,false,shaderPath,(out/"vs.dxil").string(),
          (out/"ps.dxil").string(),log,(out/"pps.dxil").string(),inlineRays,waveCapacity!=0);
      return ok && fs::exists(out/"pps.dxil") ? 0 : 1;
    }
  }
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
  if (sequenceCount && widthArg.empty()) winW = 640;
  if (sequenceCount && heightArg.empty()) winH = 360;
  g_hwnd = CreateWindowA("ShaderLab", useVulkan ? "ShaderLab [Vulkan] - editing shader auto-reloads"
                                                 : "ShaderLab [DX12] - editing shader auto-reloads",
                         sequenceCount ? WS_POPUP : WS_OVERLAPPEDWINDOW, winX, winY, winW, winH,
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
  if (gpuProbe && (gpuReplay || !headless || !gpuTiming || (!tileSize && !ghostGridScale) || useVulkan ||
                   !linearOutput || !sequenceCount)) return 1;
  if (gpuReplay && (!gpuTiming || !tileSize || adaptivePixels || pathGuiding ||
                    restirDI || restirGI || branchHistory || temporalPixels)) return 1;
  if (waveProposals && useVulkan) return 1;
  if (waveCapacity && (useVulkan || !linearOutput || !sequenceCount)) return 1;
  if (useVulkan) renderer = std::make_unique<VulkanRenderer>();
  else renderer = std::make_unique<Dx12Renderer>();

  const uint32_t guideCells = 32768u * (restirPT ? 3u : 2u) * ((refineGuide ? 14u : 9u) + (rgbGuiding ? 2u : 0u));
  if (ptFilter && (!restirGI || !pathGuiding)) return 1;
  if (restirPT && restirGI) return 1;
  if ((indirectBudget || refineGuide || restirPT || rgbGuiding) && !pathGuiding) return 1;
  if (indirectBudget && (samplesOverride < 2 || samplesOverride >= 128)) return 1;
  if ((inlineRays && (useVulkan || !headless)) || ((restirDI || restirGI || pathGuiding) && !linearOutput) || ((restirGI || pathGuiding) && adaptivePixels)) return 1;
  renderer->inlineRays = inlineRays;
  float dpiScale = dpiScaleFor(g_hwnd);
  float ssFactor = headless ? (ssArg.empty() ? 2.0f : std::max(1.0f, (float)atof(ssArg.c_str()))) : 1.0f; // headless captures render at 2x backbuffer (supersampled)
  RECT rc{}; GetClientRect(g_hwnd, &rc);
  uint32_t W = (uint32_t)std::max<LONG>(rc.right, 1), H = (uint32_t)std::max<LONG>(rc.bottom, 1);
  W = (uint32_t)std::lround(W * dpiScale * ssFactor); H = (uint32_t)std::lround(H * dpiScale * ssFactor); // physical (xSS headless) pixels
  if (sequenceCount) {
    // Offline frame dimensions are physical pixels, independent of window DPI.
    W = widthArg.empty() ? 640 : std::max(1, atoi(widthArg.c_str()));
    H = heightArg.empty() ? 360 : std::max(1, atoi(heightArg.c_str()));
  }
  bool explicitSize = !widthArg.empty() || !heightArg.empty();
  if(coast && headless && !explicitSize){W=1280;H=720;}
  if (!useVulkan) static_cast<Dx12Renderer*>(renderer.get())->requireWaveOps = waveProposals || waveCapacity;
  if (linearOutput) {
    if (ghostGridScale) {
      if (useVulkan || !ghostHistoryCells || adaptivePixels) return 1;
      static_cast<Dx12Renderer*>(renderer.get())->ghostGridScale = ghostGridScale;
      static_cast<Dx12Renderer*>(renderer.get())->ghostVariable = ghostVariable;
    }
    if (!useVulkan && skipPhotonClear)
      static_cast<Dx12Renderer*>(renderer.get())->skipPhotonClear = true;
    if (uint64_t(W) * H > 8192ull * 8192ull) return 1;
    // Each additional float4 plane shares the existing linear UAV and readback.
    if (adaptivePixels && (samplesOverride < 4 || samplesOverride >= 128)) return 1;
    if (temporalPixels && !adaptivePixels) return 1;
    renderer->adaptivePixels = adaptivePixels;
    const uint32_t planes = branchHistory ? 6 : branchStats ? 5 : splitGuide ? 4 : pathGuide ? 2 : 1;
    const uint64_t elements = uint64_t(W) * H * (planes + uint32_t(adaptivePixels || indirectBudget) + 2 * uint32_t(oidnGuides));
    renderer->historyCells = uint32_t(W) * H * ((branchHistory ? 2 : 0) + uint32_t(adaptivePixels) + uint32_t(temporalPixels) + (restirDI ? 4 : 0) + (ptFilter ? 4 : 0) + (restirGI ? 8 : 0) + (restirPT ? 6 : 0));
    // One sensor history or two ping-pong banks per reflection pair.
    if (ghostTemporal) renderer->historyCells += ghostHistoryCells ? ghostHistoryCells : uint32_t(W) * H;
    if (indirectBudget) renderer->historyCells += 2u * uint32_t(W) * H;
    if (pathGuiding) renderer->historyCells += guideCells;
    // Last plane is GPU-only and follows all path-guide records.
    if (adaptiveProduct) renderer->historyCells += uint32_t(W) * H;
    if (tileSize) {
      tileCells = ((W+tileSize-1)/tileSize)*((H+tileSize-1)/tileSize);
      renderer->historyCells += tileCells;
    }
    if (waveCapacity) {
      if (!waveRows || waveRows>uint32_t(H)) return 1;
      static_cast<Dx12Renderer*>(renderer.get())->waveRows = waveRows;
      // Two bounded queues, a uint4 counter and one list head per band pixel.
      // At most one continuation per sample. When both lists fit in
      // one pool they can grow in opposite directions without collisions.
      const bool packedPaths = waveStride!=3 && samplesOverride>0 &&
          uint64_t(W)*waveRows*samplesOverride <= waveCapacity;
      waveCells = 1u + uint32_t(W)*waveRows + (packedPaths ? 1u : 2u)*waveStride*waveCapacity;
      renderer->historyCells += waveCells;
    }
    if (elements + renderer->historyCells > 8192ull * 8192ull) return 1;
    renderer->linearPixels = static_cast<uint32_t>(elements);
  }
  traceLog("before init");
  traceLog("init: calling");
  if (!renderer->init(g_hwnd, W, H)) {
    if (gpuProbe) return 1;
    MessageBoxA(g_hwnd, useVulkan ? "Vulkan init failed (driver/SDK?). See README." : "DX12 init failed (GPU/driver?).", "ShaderLab", MB_ICONERROR);
    return 1;
  }

  Dx12Renderer* stream = nullptr;
  std::unique_ptr<void,decltype(&UnmapViewOfFile)> streamView(nullptr,UnmapViewOfFile);
  if (noPresent && (!pipeline || !headless)) return 1;
  if (pipeline && (!dedicatedCopy || streamName.empty())) return 1;
  DWORD mappedBytes=0;
  if (syncMapped) {
    if (streamName.empty() || useVulkan || !headless || !linearOutput || !sequenceCount ||
        pipeline || streamHalf || dedicatedCopy || gpuProbe || gpuReplay || streamSlots!=1) return 1;
    mappedBytes = renderer->linearPixels*16u;
    HANDLE mapping = OpenFileMappingA(FILE_MAP_WRITE,FALSE,streamName.c_str());
    if (!mapping) return 1;
    streamView.reset(MapViewOfFile(mapping,FILE_MAP_WRITE,0,0,mappedBytes));
    CloseHandle(mapping);
    if (!streamView) return 1;
    static_cast<Dx12Renderer*>(renderer.get())->syncTarget=streamView.get();
  } else if (!streamName.empty()) {
    if (useVulkan || !linearOutput || !sequenceCount || gpuProbe) return 1;
    stream = static_cast<Dx12Renderer*>(renderer.get());
    stream->skipCapturePresent = noPresent;
    stream->verifyCopy = verifyCopy;
    stream->streamDepth = pipeline ? 3 : 2;
    if (!stream->beginStream(streamHalf,streamVariance,dedicatedCopy,gpuTiming)) { traceLog("EXR stream allocation failed"); return 1; }
    HANDLE mapping = OpenFileMappingA(FILE_MAP_WRITE,FALSE,streamName.c_str());
    if (!mapping) { traceLog("EXR stream could not open shared mapping"); return 1; }
    streamView.reset(MapViewOfFile(mapping,FILE_MAP_WRITE,0,0,SIZE_T(stream->streamBytes())*streamSlots));
    CloseHandle(mapping);
    if (!streamView) { traceLog("EXR stream allocation failed"); return 1; }
  }
  const int replayWarmupMs = gpuWarmupMs;
  const bool reportPages = ghostGridScale && !stream && !gpuReplay && !gpuProbe;
  const bool reportSync = !stream && linearOutput && !gpuProbe && !gpuReplay;
  double receiverWaitMs=0;
  auto beginTiming = [&](const std::string& path) {
    gpuTimes.open(path);
    gpuTimes << "frame,setup_ms,main_ms,total_ms,trace_ms,resolve_ms" << (reportPages ? (ghostVariable ? ",ghost_active_pages,ghost_coarse_pages" : ",ghost_active_pages") : "")
             << (reportSync ? ",draw_wait_ms,readback_ms,handoff_ms,receiver_wait_ms" : "") << '\n';
    return bool(gpuTimes);
  };
  auto recordTiming = [&](int frame, int slot = -1) {
    double setupMs, mainMs, traceMs, resolveMs;
    if (!static_cast<Dx12Renderer*>(renderer.get())->readGpuTiming(setupMs,mainMs,traceMs,resolveMs,slot)) return false;
    gpuTimes << frame << ',' << setupMs << ',' << mainMs << ',' << setupMs+mainMs
             << ',' << traceMs << ',' << resolveMs;
    if (reportPages) gpuTimes << ',' << static_cast<Dx12Renderer*>(renderer.get())->ghostActivePages;
    if (reportPages && ghostVariable) gpuTimes << ',' << static_cast<Dx12Renderer*>(renderer.get())->ghostCoarsePages;
    if (reportSync) {
      auto* dx=static_cast<Dx12Renderer*>(renderer.get());
      gpuTimes << ',' << dx->drawWaitMs << ',' << dx->readbackMs << ',' << dx->handoffMs << ',' << receiverWaitMs;
    }
    gpuTimes << '\n';
    return bool(gpuTimes);
  };
  if (gpuTiming) {
    if (useVulkan || !linearOutput || !sequenceCount ||
        !static_cast<Dx12Renderer*>(renderer.get())->enableGpuTiming()) return 1;
    if (!beginTiming(headlessOut + (gpuReplay ? "_capture_gpu.csv" : "_gpu.csv"))) return 1;
  }
  std::ofstream transferTimes;
  if (stream && stream->copyTiming()) {
    transferTimes.open(headlessOut + "_transfer_gpu.csv");
    transferTimes.precision(12);
    transferTimes << "frame,draw_start_ms,copy_start_ms,copy_end_ms,copy_ms\n";
    if (!transferTimes) return 1;
  }
  std::vector<Dx12Renderer::StreamSample> handoff;
  if (stream && dedicatedCopy && gpuTiming) handoff.resize(sequenceCount);
  // Python owns the mapping. Acknowledge consumption before overwriting it.
  auto publish = [&](int index) {
    DWORD n = 0;
    char token = 0;
    auto* sample = handoff.empty() ? nullptr : &handoff[index];
    using Clock = std::chrono::steady_clock;
    const auto beforeAck = sample ? Clock::now() : Clock::time_point{};
    if (unsigned(index)>=streamSlots && (!ReadFile(GetStdHandle(STD_INPUT_HANDLE),&token,1,&n,nullptr) ||
                  n != 1 || token != 'A')) return false;
    if (sample && unsigned(index)>=streamSlots)
      sample->receiverMs = std::chrono::duration<double,std::milli>(Clock::now()-beforeAck).count();
    auto* target = static_cast<uint8_t*>(streamView.get()) + SIZE_T(index%streamSlots)*stream->streamBytes();
    if (!stream->readStream(index,target,sample)) return false;
    if (gpuTiming && !recordTiming(sequenceStart+index,stream->streamSlot(index))) return false;
    if (stream->copyTiming()) {
      transferTimes << sequenceStart+index << ',' << stream->drawStartMs << ','
                    << stream->copyStartMs << ',' << stream->copyEndMs << ','
                    << stream->copyEndMs-stream->copyStartMs << '\n';
      if (!transferTimes) return false;
    }
    const uint32_t packet[] = {uint32_t(index), uint32_t(sequenceStart+index),
                               stream->streamBytes(), uint32_t(sequenceCount)};
    return WriteFile(GetStdHandle(STD_OUTPUT_HANDLE),packet,sizeof(packet),&n,nullptr) && n==sizeof(packet);
  };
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
    std::vector<uint32_t> offs, pits;
    if (!normal_mips::pack(px,aw,ah,normalMips,offs,pits)) {
      std::ofstream(".shader_errors.txt") << "atlas override: invalid size or layer count\n";
      traceLog("atlas override: invalid size or layer count");
      if (headless) return 1;
    } else {
      bool ok = renderer->setAtlasTexture(px.data(), aw, ah, (int)offs.size(), offs.data(), pits.data(), (int)px.size());
      traceLog(ok ? "atlas override applied" : "atlas override FAILED");
      if (!ok) {
        std::ofstream(".shader_errors.txt") << "atlas override upload failed\n";
        if (headless) return 1;
      }
    }
  }
  traceLog("init ok");
  std::string tmpDir = wavePrepared ? shaderPath + ".compiled" : (fs::temp_directory_path() / "shaderlab").string();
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
    std::string ppsOut = tmpDir + (useVulkan ? "\\pps.spv" : "\\pps.dxil");
    if (!wavePrepared) { fs::remove(vsOut); fs::remove(psOut); fs::remove(ppsOut); }
    std::string log;
    bool ok = wavePrepared ? (fs::exists(vsOut) && fs::exists(psOut) && fs::exists(ppsOut))
                           : compileShader(dxc, useVulkan, shaderPath, vsOut, psOut, log, ppsOut, inlineRays, waveCapacity!=0);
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
      if (pps.empty() || !renderer->setPhotonShaders(vs, pps)) {
        traceLog("photon pipeline failed");
        if (restirDI || pathGuiding || tileSize || waveCapacity) return false;
      }
    } else if (restirDI || pathGuiding || tileSize || waveCapacity) return false;
    if (waveCapacity && !static_cast<Dx12Renderer*>(renderer.get())->setWaveShaders(
            vs,readFile(psOut+".PSWaveTrace"),readFile(psOut+".PSWaveResolve"))) return false;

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
      if (inlineRays && !applied) return false;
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
  ExrPublisher publisher;
  if (pipeline) publisher.start(publish);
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
    if (sequenceCount) { cw = W; ch = H; }
    if (cw != W || ch != H) { W = cw; H = ch; renderer->resize(W, H); }

    if (!paused) animationTime += dt;
    Uniforms u{};
    if (coast) {
      // Coast replay cycles the cached clip on active time; pausing freezes it.
      float t = float((headless ? 0LL : std::llround(animationTime * 30)) % coast->size()) / 30.f;
      try { renderer->setSandData(coast->sample(t), Coast::words, 1); }
      catch (const std::exception& e) { traceLog(e.what()); publisher.finish(); renderer->shutdown(); return 1; }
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
    if (sequenceCount) {
      // Generic wave calibration uses the unused grid dimensions for the
      // seed. Two 16-bit halves are exact in float, even for 0xffffffff.
      if (runtimeSeed) {
        u.iSandGridX = float(waveSeed & 0xffffu);
        u.iSandGridY = float(waveSeed >> 16);
      }
      // Negative iTime.w selects the generic offline clock (seconds/frame).
      u.iTime = float((double(sequenceStart) + sequenceIndex) / sequenceFps);
      u.mpmPlayback = -float(1.0 / sequenceFps);
      if (adaptivePixels || indirectBudget || oidnGuides) u.iTweakAW = float(renderer->linearPixels / (uint32_t(W) * H));
      if (pathGuiding) u.iTweakBZ = headlessFrames > 1 ? -1.0f : 0.0f;
      const uint32_t imageCells = renderer->linearPixels + renderer->historyCells
          - waveCells - tileCells - (pathGuiding ? guideCells : 0) - (adaptiveProduct ? uint32_t(W)*H : 0);
      if ((adaptiveProduct || waveCapacity) && linearOutput) {
        u.iTweakBX = float(imageCells / (uint32_t(W)*H));
        u.iTweakBY = pathGuiding ? float(guideCells) : 0.0f;
      }
      if (restirDI || restirGI || pathGuiding) {
        u.iTweakBW = float(imageCells / (uint32_t(W)*H) - (restirDI ? 4 : 0) - (ptFilter ? 4 : 0) - (restirGI ? 8 : 0) - (restirPT ? 6 : 0));
      }
      if (ghostTemporal) u.iTweakBW = float(renderer->linearPixels / (uint32_t(W) * H));
      if (ghostTemporal || adaptiveProduct || branchHistory || temporalPixels || restirDI || restirGI || pathGuiding) u.sandFloor = float(sequenceIndex); // reset on each new sequence
      if (linearOutput) u.sandDust = branchHistory ? -5.0f : branchStats ? -4.0f : splitGuide ? -3.0f : pathGuide ? -2.0f : -1.0f;
    }
    if (gpuTiming && gpuWarmupMs>0) {
      // Repeat the uncaptured frame; leave sequenceIndex and shader time frozen.
      const auto until = std::chrono::steady_clock::now()+std::chrono::milliseconds(gpuWarmupMs);
      do { renderer->draw(u); } while (std::chrono::steady_clock::now()<until);
      gpuWarmupMs=0;
    }
    if (stream && headlessFrames == 1) {
      if (pipeline) {
        const double previous = publisher.blockedMs;
        if (!publisher.reserve(stream->streamDepth)) return 1;
        if (!handoff.empty()) handoff[sequenceIndex].slotWaitMs = publisher.blockedMs-previous;
      }
      if (!stream->captureNext(sequenceIndex)) return 1;
    }
    renderer->draw(u);
    if (headless && --headlessFrames <= 0) {
      if (!sequenceCount) break;
      // Calibration uses the normal sequence and per-frame fences,
      // but never allocates a readback buffer for the image or writes pixels.
      if (gpuProbe) {
        if (!recordTiming(sequenceStart+sequenceIndex)) return 1;
        if (++sequenceIndex == sequenceCount) break;
        if (probeGapMs) Sleep(DWORD(probeGapMs));
        headlessFrames = 1;
        continue;
      }
      if (stream) {
        if (pipeline) publisher.submit();
        else if (sequenceIndex && !publish(sequenceIndex-1)) return 1;
        if (gpuReplay) replayFrames.push_back(u);
        if (++sequenceIndex == sequenceCount) {
          if (!pipeline && !publish(sequenceIndex-1)) return 1;
          break;
        }
        headlessFrames = 1;
        continue;
      }
      char suffix[48];
      std::snprintf(suffix, sizeof(suffix), "_%06lld.bmp", (long long)sequenceStart + sequenceIndex);
      if (linearOutput) std::snprintf(suffix, sizeof(suffix), "_%06lld.rgba32f", (long long)sequenceStart + sequenceIndex);
      bool ok = linearOutput ? renderer->dumpPhotonGrid(headlessOut + suffix, true)
                             : renderer->capturePNG(headlessOut + suffix);
      if (!ok) {
        traceLog("sequence capture failed");
        renderer->shutdown();
        return 1;
      }
      if (syncMapped) {
        // The consumer releases the shared frame after copying it and
        // withholds the last ACK of each batch until saving completes.
        const uint32_t packet[]={uint32_t(sequenceIndex),uint32_t(sequenceStart+sequenceIndex),
                                 mappedBytes,uint32_t(sequenceCount)};
        DWORD n=0;
        char ack=0;
        const auto start=std::chrono::steady_clock::now();
        if (!WriteFile(GetStdHandle(STD_OUTPUT_HANDLE),packet,sizeof(packet),&n,nullptr) ||
            n!=sizeof(packet) || !ReadFile(GetStdHandle(STD_INPUT_HANDLE),&ack,1,&n,nullptr) ||
            n!=1 || ack!='A') return 1;
        receiverWaitMs=std::chrono::duration<double,std::milli>(std::chrono::steady_clock::now()-start).count();
      }
      if (gpuTiming && !recordTiming(sequenceStart+sequenceIndex)) return 1;
      if (gpuReplay) replayFrames.push_back(u);
      if (++sequenceIndex == sequenceCount) break;
      headlessFrames = 1;
    }
  }
  if (!publisher.finish()) return 1;
  if (!handoff.empty()) {
    std::ofstream stats(headlessOut + "_handoff.csv");
    stats << "frame,slot_wait_ms,receiver_wait_ms,fence_wait_ms,host_copy_ms\n";
    for (int i=0; i<sequenceIndex; ++i) {
      const auto& s = handoff[i];
      stats << sequenceStart+i << ',' << s.slotWaitMs << ',' << s.receiverMs << ','
            << s.fenceMs << ',' << s.hostCopyMs << '\n';
    }
    stats.close();
    if (!stats) return 1;
  }
  if (pipeline) {
    std::ofstream stats(headlessOut + "_publisher.csv");
    stats << "frames,slots,stalls,blocked_ms,skipped_presents\n" << sequenceIndex << ',' << stream->streamDepth
          << ',' << publisher.stalls << ',' << publisher.blockedMs << ',' << stream->skippedCapturePresents << '\n';
    stats.close();
    if (!stats) return 1;
  }
  if (gpuReplay) {
    // Frame zero resets the adaptive tile history. Replay captured uniforms
    // exactly, without staging copies, host file IO or camera updates.
    if (int(replayFrames.size())!=sequenceCount || replayFrames.empty()) return 1;
    gpuTimes.close();
    if (!gpuTimes || !beginTiming(headlessOut + "_gpu.csv")) return 1;
    const auto until = std::chrono::steady_clock::now()+std::chrono::milliseconds(replayWarmupMs);
    do { renderer->draw(replayFrames.front()); } while (std::chrono::steady_clock::now()<until);
    for (int i=0; i<sequenceCount; ++i) {
      renderer->draw(replayFrames[i]);
      if (!recordTiming(sequenceStart+i)) return 1;
    }
  }
  if (!dumpPhotonsArg.empty()) {
    bool okp = renderer->dumpPhotonGrid(dumpPhotonsArg);
    traceLog(okp ? "photon grid dump ok" : "photon grid dump FAILED");
  }
  if (sequenceCount && sequenceIndex != sequenceCount) { renderer->shutdown(); return 1; }
  if (headless && !sequenceCount) {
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
