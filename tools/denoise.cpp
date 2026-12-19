// Minimal CPU spatial denoiser for ShaderLab headless BMP captures.
// The app writes 32bpp top-down BMPs (see src/pngsave.h); this tool reads those
// (and common 24/32bpp BMPs) and writes a filtered BMP using a color-guided
// bilateral filter. It is a prototype for low-spp path stills; the 27 headland
// resolve pass is the GPU/feature-based reference for the production denoiser.
#define NOMINMAX
#include <windows.h>
#include <vector>
#include <string>
#include <cmath>
#include <cstdio>
#include <algorithm>

struct Image {
  int w = 0;
  int h = 0;
  std::vector<float> rgb; // 0..1, RGB
};

static bool loadBmp(const std::wstring& path, Image& img) {
  FILE* f = nullptr;
  if (_wfopen_s(&f, path.c_str(), L"rb") != 0 || !f) return false;
  BITMAPFILEHEADER fh{};
  BITMAPINFOHEADER ih{};
  if (fread(&fh, sizeof(fh), 1, f) != 1 || fh.bfType != 0x4D42 ||
      fread(&ih, sizeof(ih), 1, f) != 1 ||
      (ih.biBitCount != 24 && ih.biBitCount != 32) || ih.biCompression != 0) {
    fclose(f); return false;
  }
  const int w = ih.biWidth;
  const int h = (int)std::lround((float)ih.biHeight);
  if (w <= 0 || h == 0) { fclose(f); return false; }
  const bool topDown = ih.biHeight < 0;
  const int bpp = ih.biBitCount;
  const int rowBytes = ((w * bpp / 8 + 3) & ~3);
  std::vector<BYTE> data((size_t)rowBytes * h);
  if (fread(data.data(), 1, data.size(), f) != data.size()) {
    fclose(f); return false;
  }
  fclose(f);
  img.w = w; img.h = h;
  img.rgb.resize((size_t)w * h * 3);
  for (int y = 0; y < h; ++y) {
    const int srcY = topDown ? y : (h - 1 - y);
    const BYTE* row = &data[(size_t)srcY * rowBytes];
    for (int x = 0; x < w; ++x) {
      float r, g, b;
      if (bpp == 32) {
        b = row[x * 4 + 0] / 255.0f;
        g = row[x * 4 + 1] / 255.0f;
        r = row[x * 4 + 2] / 255.0f;
      } else {
        b = row[x * 3 + 0] / 255.0f;
        g = row[x * 3 + 1] / 255.0f;
        r = row[x * 3 + 2] / 255.0f;
      }
      const size_t i = ((size_t)y * w + x) * 3;
      img.rgb[i + 0] = r; img.rgb[i + 1] = g; img.rgb[i + 2] = b;
    }
  }
  return true;
}

static bool saveBmp(const std::wstring& path, const Image& img) {
  FILE* f = nullptr;
  if (_wfopen_s(&f, path.c_str(), L"wb") != 0 || !f) return false;
  const int rowBytes = img.w * 4;
  const int imgBytes = rowBytes * img.h;
  BITMAPFILEHEADER fh{};
  fh.bfType = 0x4D42;
  fh.bfSize = (DWORD)(54 + imgBytes);
  fh.bfOffBits = 54;
  BITMAPINFOHEADER ih{};
  ih.biSize = 40;
  ih.biWidth = img.w;
  ih.biHeight = -img.h; // top-down
  ih.biPlanes = 1;
  ih.biBitCount = 32;
  ih.biCompression = 0;
  ih.biSizeImage = (DWORD)imgBytes;
  fwrite(&fh, sizeof(fh), 1, f);
  fwrite(&ih, sizeof(ih), 1, f);
  std::vector<BYTE> row((size_t)rowBytes);
  for (int y = 0; y < img.h; ++y) {
    for (int x = 0; x < img.w; ++x) {
      const size_t i = ((size_t)y * img.w + x) * 3;
      row[x * 4 + 0] = (BYTE)std::max(0, std::min(255, (int)std::lround(img.rgb[i + 2] * 255.0f))); // B
      row[x * 4 + 1] = (BYTE)std::max(0, std::min(255, (int)std::lround(img.rgb[i + 1] * 255.0f))); // G
      row[x * 4 + 2] = (BYTE)std::max(0, std::min(255, (int)std::lround(img.rgb[i + 0] * 255.0f))); // R
      row[x * 4 + 3] = 255;
    }
    fwrite(row.data(), 1, (size_t)rowBytes, f);
  }
  fclose(f);
  return true;
}

static Image bilateral(const Image& in, int radius, float sigmaColor, float sigmaSpace) {
  Image out = in;
  const float c2 = 2.0f * sigmaColor * sigmaColor;
  const float s2 = 2.0f * sigmaSpace * sigmaSpace;
  const int w = in.w, h = in.h;
  for (int y = 0; y < h; ++y) {
    for (int x = 0; x < w; ++x) {
      const size_t i = ((size_t)y * w + x) * 3;
      const float cr = in.rgb[i + 0];
      const float cg = in.rgb[i + 1];
      const float cb = in.rgb[i + 2];
      float sr = 0, sg = 0, sb = 0, wsum = 0;
      for (int dy = -radius; dy <= radius; ++dy) {
        const int qy = std::clamp(y + dy, 0, h - 1);
        for (int dx = -radius; dx <= radius; ++dx) {
          const int qx = std::clamp(x + dx, 0, w - 1);
          const size_t j = ((size_t)qy * w + qx) * 3;
          const float dr = in.rgb[j + 0] - cr;
          const float dg = in.rgb[j + 1] - cg;
          const float db = in.rgb[j + 2] - cb;
          const float d2 = dr * dr + dg * dg + db * db;
          const float w = std::exp(-d2 / c2) * std::exp(-(dx * dx + dy * dy) / s2);
          sr += in.rgb[j + 0] * w;
          sg += in.rgb[j + 1] * w;
          sb += in.rgb[j + 2] * w;
          wsum += w;
        }
      }
      out.rgb[i + 0] = sr / wsum;
      out.rgb[i + 1] = sg / wsum;
      out.rgb[i + 2] = sb / wsum;
    }
  }
  return out;
}

int wmain(int argc, wchar_t** argv) {
  if (argc < 3) {
    wprintf(L"usage: denoise input.bmp output.bmp [radius=3] [sigmaColor=0.10]\n");
    return 1;
  }
  std::wstring in = argv[1];
  std::wstring out = argv[2];
  int radius = argc > 3 ? _wtoi(argv[3]) : 3;
  float sigmaColor = argc > 4 ? (float)_wtof(argv[4]) : 0.10f;
  if (radius < 1) radius = 1;
  if (sigmaColor <= 0.0f) sigmaColor = 0.10f;

  Image img;
  if (!loadBmp(in, img)) {
    wprintf(L"failed to load %s\n", in.c_str());
    return 1;
  }
  Image denoised = bilateral(img, radius, sigmaColor, 2.0f);
  if (!saveBmp(out, denoised)) {
    wprintf(L"failed to save %s\n", out.c_str());
    return 1;
  }
  wprintf(L"denoised %dx%d -> %s (radius=%d sigmaColor=%.2f)\n",
          img.w, img.h, out.c_str(), radius, sigmaColor);
  return 0;
}