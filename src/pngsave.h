#pragma once
#include <windows.h>
#include <cstdint>
#include <cstdio>
#include <string>
#include <vector>

// Write a tight RGBA8 image as a 32bpp BMP next to the requested path
// (".png" -> ".bmp"); the capture script converts it to PNG afterwards.
// (GDI+ PNG saving proved unreliable in this process; BMP needs no deps.)
inline bool savePNGFromRGBA(const std::string& path, const uint8_t* rgba, int w, int h) {
  std::string actual = path;
  if (actual.size() > 4 && actual.compare(actual.size() - 4, 4, ".png") == 0)
    actual.replace(actual.size() - 4, 4, ".bmp");
  FILE* f = nullptr;
  if (fopen_s(&f, actual.c_str(), "wb") != 0 || !f) return false;
  const int rowBytes = w * 4;
  const int imgBytes = rowBytes * h;
  BITMAPFILEHEADER fh{};
  fh.bfType = 0x4D42;
  fh.bfSize = (DWORD)(54 + imgBytes);
  fh.bfOffBits = 54;
  BITMAPINFOHEADER ih{};
  ih.biSize = 40;
  ih.biWidth = w;
  ih.biHeight = -h; // top-down
  ih.biPlanes = 1;
  ih.biBitCount = 32;
  ih.biCompression = 0;
  ih.biSizeImage = (DWORD)imgBytes;
  fwrite(&fh, sizeof(fh), 1, f);
  fwrite(&ih, sizeof(ih), 1, f);
  std::vector<uint8_t> row((size_t)rowBytes);
  for (int y = 0; y < h; ++y) {
    const uint8_t* src = rgba + (size_t)y * rowBytes;
    for (int x = 0; x < w; ++x) {
      row[x * 4 + 0] = src[x * 4 + 2]; // B
      row[x * 4 + 1] = src[x * 4 + 1]; // G
      row[x * 4 + 2] = src[x * 4 + 0]; // R
      row[x * 4 + 3] = 255;
    }
    fwrite(row.data(), 1, (size_t)rowBytes, f);
  }
  fclose(f);
  return true;
}
