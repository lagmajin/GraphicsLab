#include "renderer.h"
#include "dx12.h"
#include "vulkan_backend.h"
#include "sand.h"
#include <filesystem>
#include <fstream>
#include <iostream>
#include <sstream>
#include <algorithm>
#include <chrono>
#include <cmath>
#include <memory>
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
                   std::string& logOut) {
  if (dxcPath.empty()) { logOut = "dxc.exe not found. Install Vulkan SDK or put dxc on PATH.\n"; return false; }
  std::string dir = fs::path(hlslPath).parent_path().string();
  auto runOne = [&](const char* entry, const char* stage, const std::string& out) -> int {
    std::string spirv = vulkan ? " -spirv" : "";
    std::string cmd = quote(dxcPath) + " -T " + stage + " -E " + entry + spirv +
      " -Fo " + quote(out) + " " + quote(hlslPath);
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

int WINAPI WinMain(HINSTANCE hInst, HINSTANCE, LPSTR lpCmdLine, int) {
  // Physical pixels for window sizing (sand captures must fit the screen).
  SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
  traceLog("== start ==");
  traceLog(lpCmdLine ? lpCmdLine : "(no args)");
  // args: --vulkan | --dx12(default) [shader.hlsl]
  bool useVulkan = false;
  bool sandMode = false;
  bool startPaused = false;
  bool pourMode = false;
  bool underwaterMode = false; // drives splat-pass mode uniform (iTweakA.w)
  bool heightfieldMode = false; // 05_heightfield3d: 3D surface pass replaces splats entirely
  bool headless = false;
  bool noSplat = false;
  int headlessFrames = 3;
  std::string headlessOut = "captures\\headless.png";
  std::string shaderPath;
  {
    std::string cmd = lpCmdLine ? lpCmdLine : "";
    std::transform(cmd.begin(), cmd.end(), cmd.begin(), ::tolower);
    useVulkan = cmd.find("--vulkan") != std::string::npos;
    sandMode = cmd.find("--sand") != std::string::npos;
    startPaused = cmd.find("--pause") != std::string::npos;
    pourMode = cmd.find("--pour") != std::string::npos;
    headless = cmd.find("--headless") != std::string::npos;
    noSplat = cmd.find("--nosplat") != std::string::npos;
    {
      auto getArg = [&](const char* key) -> std::string {
        size_t p = cmd.find(key);
        if (p == std::string::npos) return "";
        size_t s = p + strlen(key), e = cmd.find(' ', s);
        return cmd.substr(s, e == std::string::npos ? cmd.size() - s : e - s);
      };
      std::string o = getArg("--out=");
      if (!o.empty()) headlessOut = o;
      std::string f = getArg("--frames=");
      if (!f.empty()) headlessFrames = std::max(1, atoi(f.c_str()));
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

  WNDCLASSA wc{};
  wc.lpfnWndProc = WndProc; wc.hInstance = hInst; wc.lpszClassName = "ShaderLab";
  RegisterClassA(&wc);
  int winX = sandMode ? 80 : 120, winY = sandMode ? 25 : 60;
  int winW = sandMode ? 1450 : 1000, winH = sandMode ? 830 : 800; // DIP; 125% scaling -> ~1810x1040 physical
  g_hwnd = CreateWindowA("ShaderLab", useVulkan ? "ShaderLab [Vulkan] - editing shader auto-reloads"
                                                 : "ShaderLab [DX12] - editing shader auto-reloads",
                         WS_OVERLAPPEDWINDOW, winX, winY, winW, winH,
                         nullptr, nullptr, hInst, nullptr);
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
  float ssFactor = headless ? 2.0f : 1.0f; // headless captures render at 2x backbuffer (supersampled)
  RECT rc{}; GetClientRect(g_hwnd, &rc);
  uint32_t W = (uint32_t)std::max<LONG>(rc.right, 1), H = (uint32_t)std::max<LONG>(rc.bottom, 1);
  W = (uint32_t)std::lround(W * dpiScale * ssFactor); H = (uint32_t)std::lround(H * dpiScale * ssFactor); // physical (xSS headless) pixels
  traceLog("before init");
  if (!renderer->init(g_hwnd, W, H)) {
    MessageBoxA(g_hwnd, useVulkan ? "Vulkan init failed (driver/SDK?). See README." : "DX12 init failed (GPU/driver?).", "ShaderLab", MB_ICONERROR);
    return 1;
  }

  SandSim sand;
  if (sandMode) sand.initScene();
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
  traceLog("init ok");
  std::string tmpDir = (fs::temp_directory_path() / "shaderlab").string();
  { std::string m = "shader=" + shaderPath + " tmp=" + tmpDir + " exists=" + (fs::exists(shaderPath) ? "1" : "0"); traceLog(m.c_str()); }
  fs::create_directories(tmpDir);
  std::string vsOut = tmpDir + (useVulkan ? "\\vs.spv" : "\\vs.dxil");
  std::string psOut = tmpDir + (useVulkan ? "\\ps.spv" : "\\ps.dxil");

  auto tryCompileAndSet = [&]() -> bool {
    traceLog("compile start");
    fs::remove(vsOut); fs::remove(psOut);
    std::string log;
    bool ok = compileShader(dxc, useVulkan, shaderPath, vsOut, psOut, log);
    { std::string m = std::string("compile ok=") + (ok ? "1" : "0") + " log: " + log.substr(0, 400); traceLog(m.c_str()); }
    if (!ok) {
      OutputDebugStringA(log.c_str());
      std::string title = (useVulkan ? "ShaderLab [Vulkan] COMPILE ERROR - " : "ShaderLab [DX12] COMPILE ERROR - ");
      SetWindowTextA(g_hwnd, (title + log.substr(0, 200)).c_str());
      // write human readable log next to exe
      std::ofstream(".shader_errors.txt") << log;
      return false;
    }
    auto vs = readFile(vsOut), ps = readFile(psOut);
    { std::string m = "setShaders blobs vs=" + std::to_string(vs.size()) + " ps=" + std::to_string(ps.size()); traceLog(m.c_str()); }
    if (!renderer->setShaders(vs, ps)) {
      SetWindowTextA(g_hwnd, "ShaderLab pipeline create failed (check log)");
      return false;
    }
    underwaterMode = (shaderPath.find("underwater") != std::string::npos);
    heightfieldMode = (shaderPath.find("heightfield3d") != std::string::npos);
    // Instanced grain splats (sand mode): compile splat.hlsl alongside the main shader.
    if (sandMode && !noSplat && !heightfieldMode) {
      std::string splatPath;
      {
        fs::path dir = fs::path(shaderPath).parent_path();
        std::vector<fs::path> cands = {dir / "splat.hlsl", dir / ".." / "splat.hlsl", fs::path("shaders") / "splat.hlsl"};
        char exeBuf[MAX_PATH]{};
        GetModuleFileNameA(nullptr, exeBuf, MAX_PATH);
        cands.push_back(fs::path(exeBuf).parent_path() / "shaders" / "splat.hlsl");
        for (auto& c : cands) if (fs::exists(c)) { splatPath = c.string(); break; }
      }
      if (!splatPath.empty()) {
        std::string svs = tmpDir + (useVulkan ? "\\splat_vs.spv" : "\\splat_vs.dxil");
        std::string sps = tmpDir + (useVulkan ? "\\splat_ps.spv" : "\\splat_ps.dxil");
        fs::remove(svs); fs::remove(sps);
        std::string slog;
        bool sok = compileShader(dxc, useVulkan, splatPath, svs, sps, slog);
        if (sok) {
          bool applied = renderer->setSplatShaders(readFile(svs), readFile(sps), SandSim::W * SandSim::H);
          traceLog(applied ? "splat shaders applied" : "splat pipeline create FAILED");
          if (!applied) { std::ofstream(".shader_errors.txt") << "splat pipeline failed\n" << slog; }
        } else {
          traceLog(("splat compile FAILED: " + slog).c_str());
          std::ofstream(".shader_errors.txt") << "splat compile failed\n" << slog;
        }
      }
    }
    SetWindowTextA(g_hwnd, useVulkan ? "ShaderLab [Vulkan] OK - drag=mouse, WASD/QE=tweakB, R=reset, F=fullscreen, Esc=quit"
                                     : "ShaderLab [DX12] OK - drag=mouse, WASD/QE=tweakB, R=reset, F=fullscreen, Esc=quit");
    return true;
  };

  int64_t lastMtime = 0;
  if (fs::exists(shaderPath)) { tryCompileAndSet(); lastMtime = fileMtime(shaderPath); }
  else {
    SetWindowTextA(g_hwnd, ("Shader not found: " + shaderPath).c_str());
  }

  auto t0 = std::chrono::steady_clock::now();
  float pausedTime = 0; bool paused = startPaused; float lastFrameTime = 0;
  double simAcc = 0.0; auto simLast = std::chrono::steady_clock::now();
  bool running = true;
  while (running) {
    MSG msg{};
    while (PeekMessageA(&msg, nullptr, 0, 0, PM_REMOVE)) {
      if (msg.message == WM_QUIT) running = false;
      TranslateMessage(&msg); DispatchMessageA(&msg);
    }
    if (!running) break;
    // poll shader (handles hlsl + any #include'd files roughly by hlsl mtime only)
    int64_t mt = fileMtime(shaderPath);
    if (mt != 0 && mt != lastMtime) { lastMtime = mt; tryCompileAndSet(); }

    // keyboard tweaks
    float dt = 0.016f;
    if (GetAsyncKeyState('W') & 0x8000) g_tweakBY += dt;
    if (GetAsyncKeyState('S') & 0x8000) g_tweakBY -= dt;
    if (GetAsyncKeyState('A') & 0x8000) g_tweakBX -= dt;
    if (GetAsyncKeyState('D') & 0x8000) g_tweakBX += dt;
    if (GetAsyncKeyState('Q') & 0x8000) g_tweakBZ -= dt;
    if (GetAsyncKeyState('E') & 0x8000) g_tweakBZ += dt;
    if (GetAsyncKeyState('R') & 1) {
      if (sandMode) sand.initScene();
      pausedTime = 0; paused = false; g_tweakAX = g_tweakAY = g_tweakAZ = 0;
      g_tweakBX = g_tweakBY = g_tweakBZ = 0; g_dragBaseX = g_dragBaseY = 0;
      t0 = std::chrono::steady_clock::now();
    }
    if (GetAsyncKeyState(VK_SPACE) & 1) paused = !paused;
    if (GetAsyncKeyState(VK_ESCAPE) & 0x8000) break;

    RECT cur{}; GetClientRect(g_hwnd, &cur);
    uint32_t cw = (uint32_t)std::lround(std::max<LONG>(cur.right, 1) * dpiScale * ssFactor);
    uint32_t ch = (uint32_t)std::lround(std::max<LONG>(cur.bottom, 1) * dpiScale * ssFactor);
    if (cw != W || ch != H) { W = cw; H = ch; renderer->resize(W, H); }

    float now = std::chrono::duration<float>(std::chrono::steady_clock::now() - t0).count();
    float t = paused ? pausedTime : now;
    if (paused) pausedTime = t; else pausedTime = now;
    lastFrameTime = t; (void)lastFrameTime;

    Uniforms u{};
    u.iTime = t;
    u.iResolutionX = (float)W; u.iResolutionY = (float)H;
    u.iMouseX = g_mouseX; u.iMouseY = g_mouseY;
    u.iTweakAX = g_tweakAX; u.iTweakAY = g_tweakAY; u.iTweakAZ = g_tweakAZ; u.iTweakAW = underwaterMode ? 1.0f : 0.0f;
    u.iTweakBX = g_tweakBX; u.iTweakBY = g_tweakBY; u.iTweakBZ = g_tweakBZ; u.iTweakBW = paused ? 1 : 0;
    if (sandMode) {
      u.iSandGridX = (float)SandSim::W; u.iSandGridY = (float)SandSim::H;
      int gx = (int)(g_mouseX * SandSim::W), gy = (int)(g_mouseY * SandSim::H);
      bool shift = (GetAsyncKeyState(VK_SHIFT) & 0x8000) != 0;
      if (pourMode && headless) {
        // Headless pour: single-grain emitter (no solid stamp disc artifact in
        // captures). Grains spawn jittered above the crest and free-fall.
        int ex = (int)(SandSim::W * 0.42f), ey = (int)(SandSim::H * 0.85f);
        for (int k = 0; k < 14; ++k)
          sand.stamp(ex + (int)(sand.nextRand() % 31) - 15, ey + (int)(sand.nextRand() % 5) - 2, 1, 1, false);
      } else if (pourMode) {
        // Dense narrow stream: small emitter, jittered spawn points, 3 stamps/frame.
        // Per-grain spawn velocity (rand -1..1) is assigned in stamp().
        int ex = (int)(SandSim::W * 0.42f), ey = (int)(SandSim::H * 0.85f); // above the crest: grows it taller
        for (int k = 0; k < 8; ++k)
          sand.stamp(ex + (int)(sand.nextRand() % 11) - 5, ey + (int)(sand.nextRand() % 5) - 2, 10, 1, false);
      }
      bool focused = !headless && (GetForegroundWindow() == g_hwnd);
      if (focused && (GetAsyncKeyState(VK_LBUTTON) & 0x8000)) sand.stamp(gx, gy, 13, 1, shift);
      if (focused && (GetAsyncKeyState(VK_RBUTTON) & 0x8000)) sand.stamp(gx, gy, 10, 2, shift);
      if (!paused) {
        // Fixed 60 Hz sim timestep (render loop is unthrottled).
        auto simNow = std::chrono::steady_clock::now();
        simAcc += std::chrono::duration<double>(simNow - simLast).count();
        simLast = simNow;
        int steps = (int)(simAcc * 60.0);
        if (steps > 3) steps = 3;
        for (int s = 0; s < steps; ++s) sand.step();
        simAcc -= steps / 60.0;
        if (simAcc > 0.25) simAcc = 0.0;
      } else {
        simLast = std::chrono::steady_clock::now();
      }
      // Upload layout: [cells W*H][per-column top height W][distance-to-air W*H]
      // Distance field is computed sim-side (2-pass chamfer, units of half-cells):
      // sources = empty or water cells. The shader uses it as "exposure" so mass
      // shading stays cohesive instead of being faked per-column in the fragment.
      static std::vector<uint32_t> upload;
      static std::vector<int> dist;
      const int SW = SandSim::W, SH = SandSim::H;
      const int INF = 1 << 28;
      dist.assign((size_t)SW * SH, INF);
      for (int i = 0; i < SW * SH; ++i) {
        uint8_t tt = SandSim::typeOf(sand.cells[(size_t)i]);
        if (tt == 0 || tt == 3) dist[(size_t)i] = 0;
      }
      auto dAt = [&](int x, int y) -> int& { return dist[(size_t)y * SW + x]; };
      for (int y = 0; y < SH; ++y)
        for (int x = 0; x < SW; ++x) {
          int d = dAt(x, y);
          if (x > 0) d = std::min(d, dAt(x - 1, y) + 2);
          if (y > 0) d = std::min(d, dAt(x, y - 1) + 2);
          if (x > 0 && y > 0) d = std::min(d, dAt(x - 1, y - 1) + 3);
          if (x + 1 < SW && y > 0) d = std::min(d, dAt(x + 1, y - 1) + 3);
          dAt(x, y) = d;
        }
      for (int y = SH - 1; y >= 0; --y)
        for (int x = SW - 1; x >= 0; --x) {
          int d = dAt(x, y);
          if (x + 1 < SW) d = std::min(d, dAt(x + 1, y) + 2);
          if (y + 1 < SH) d = std::min(d, dAt(x, y + 1) + 2);
          if (x + 1 < SW && y + 1 < SH) d = std::min(d, dAt(x + 1, y + 1) + 3);
          if (x > 0 && y + 1 < SH) d = std::min(d, dAt(x - 1, y + 1) + 3);
          dAt(x, y) = d;
        }
      upload.assign(sand.cells.begin(), sand.cells.end());
      // layout: [cells][heights W][dist][adv][velx+128][texOff packed] each SW*SH
      upload.resize((size_t)SW * SH + SW + (size_t)SW * SH * 5, 0xFFFFFFFFu);
      {
        int bestX = 0, bestY = -1;
        for (int x = 0; x < SW; ++x)
          for (int y = SH - 1; y >= 0; --y) {
            uint8_t tt = SandSim::typeOf(sand.atRef(x, y));
            // A falling stream must not move the dune crest (dust and wind masks).
            // Settled centers lie 0.2..0.8 cells above the bottom. Allow a
            // little settling lag and require support below the candidate.
            if (tt == 1 && !underwaterMode && !heightfieldMode && y > 0) {
              size_t idx = (size_t)y * SW + x;
              if (sand.rposY[idx] > y + 0.9f || SandSim::typeOf(sand.cells[idx - SW]) == 0)
                continue;
            }
            if (tt == 1 || tt == 2) {
              upload[(size_t)SW * SH + x] = (uint32_t)y;
              if (y > bestY) { bestY = y; bestX = x; }
              break;
            }
          }
        u.iSandGridZ = (float)bestX;  // cone center x (for azimuth shading)
        u.iSandGridW = (float)bestY;  // cone peak y
      }
      for (int i = 0; i < SW * SH; ++i)
        upload[(size_t)SW * SH + SW + (size_t)i] = (uint32_t)std::min(dist[(size_t)i], 255);
      for (int i = 0; i < SW * SH; ++i)
        upload[(size_t)SW * SH + SW + (size_t)SW * SH + (size_t)i] = sand.adv[(size_t)i];
      for (int i = 0; i < SW * SH; ++i)
        upload[(size_t)SW * SH + SW + (size_t)SW * SH + (size_t)SW * SH + (size_t)i] =
            (uint32_t)(sand.velx[(size_t)i] + 128);
      for (int i = 0; i < SW * SH; ++i)
        upload[(size_t)SW * SH + SW + (size_t)SW * SH * 3 + (size_t)i] =
            (uint32_t)(uint16_t)sand.texOX[(size_t)i] | ((uint32_t)(uint16_t)sand.texOY[(size_t)i] << 16);
      for (int i = 0; i < SW * SH; ++i) {
        uint32_t rx = (uint32_t)(uint16_t)std::lround(sand.rposX[(size_t)i] * 16.0f);
        uint32_t ry = (uint32_t)(uint16_t)std::lround(sand.rposY[(size_t)i] * 16.0f);
        upload[(size_t)SW * SH + SW + (size_t)SW * SH * 4 + (size_t)i] = rx | (ry << 16);
      }
      renderer->setSandData(upload.data(), (int)upload.size(), 1);
      // Give nearby dry grains a stable depth offset. Strict row order
      // hides their sunlit upper edges behind the next row's lower rims.
      {
        static std::vector<int> order;
        static std::vector<uint32_t> inst;
        static std::vector<float> depthKey;
        depthKey.resize(SW * SH);
        order.clear();
        order.reserve(300000);
        for (int i = 0; i < SW * SH; ++i) {
          if (SandSim::typeOf(sand.cells[(size_t)i]) != 1) continue;
          uint32_t seed = (sand.cells[(size_t)i] >> 8) & 0xffffu;
          float layer = float((seed * 2654435761u) >> 16) / 65536.0f;
          depthKey[i] = sand.rposY[i] + (underwaterMode ? 0.0f : 12.0f * (layer - 0.5f));
          order.push_back(i);
        }
        std::sort(order.begin(), order.end(),
                  [&](int a, int b) { return depthKey[a] < depthKey[b]; });
        inst.clear();
        inst.reserve(order.size() * 4);
        for (int idx : order) {
          int cx = idx % SW, cy = idx / SW;
          int occN = 0;
          if (SandSim::typeOf(sand.at(cx - 1, cy)) == 1) ++occN;
          if (SandSim::typeOf(sand.at(cx + 1, cy)) == 1) ++occN;
          if (SandSim::typeOf(sand.at(cx, cy - 1)) == 1) ++occN;
          if (SandSim::typeOf(sand.at(cx, cy + 1)) == 1) ++occN;
          uint32_t rx = (uint32_t)(uint16_t)std::lround(sand.rposX[(size_t)idx] * 16.0f);
          uint32_t ry = (uint32_t)(uint16_t)std::lround(sand.rposY[(size_t)idx] * 16.0f);
          uint32_t seed = (sand.cells[(size_t)idx] >> 8) & 0xFFFF;
          uint32_t w1 = seed | ((uint32_t)(sand.velx[(size_t)idx] + 128) << 16) |
                        ((uint32_t)(occN * 63) << 24);
          uint32_t w3 = (uint32_t)(uint16_t)sand.texOX[(size_t)idx] |
                        ((uint32_t)(uint16_t)sand.texOY[(size_t)idx] << 16);
          inst.push_back(rx | (ry << 16));
          inst.push_back(w1);
          inst.push_back(sand.adv[(size_t)idx]);
          inst.push_back(w3);
        }
        renderer->setSplatInstances(heightfieldMode ? nullptr : inst.data(),
                                    heightfieldMode ? 0 : (int)order.size());
      }
    }
    renderer->draw(u);
    if (headless && --headlessFrames <= 0) break;
  }
  if (headless) {
    bool okc = renderer->capturePNG(headlessOut);
    traceLog(okc ? "headless capture ok" : "headless capture FAILED");
    if (!okc) { std::ofstream(".shader_errors.txt") << "headless capturePNG failed backend=" << (useVulkan ? "vulkan" : "dx12") << "\n"; }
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
