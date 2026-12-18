#pragma once
#include <cstdint>
#include <cmath>
#include <filesystem>
#include <fstream>
#include <stdexcept>
#include <vector>

namespace liquid {
// Paired little-endian 30 Hz caches. Wave words retain the shader float bit patterns.
template<class Word, int Words> class CoastCache {
  std::ifstream input;
  std::streamoff frames;
  std::streamoff current=-1;
public:
  static constexpr int words=Words;
  static constexpr std::streamoff stride=words*sizeof(Word);
  std::streamoff size() const { return frames; }
  explicit CoastCache(const std::filesystem::path& path)
      :input(path,std::ios::binary|std::ios::ate),frames(0){
    std::streamoff size=input.tellg();
    if(size<=0 || size%stride) throw std::runtime_error("Invalid coast cache");
    frames=size/stride;
  }
  const Word* sample(float seconds){
    if(!std::isfinite(seconds)||seconds<0) throw std::invalid_argument("Invalid coast time");
    double t=std::round(double(seconds)*30);
    if(t>=double(frames)) throw std::out_of_range("Coast cache exhausted");
    auto frame=static_cast<std::streamoff>(t);
    if(current!=frame){
      input.seekg(frame*stride);
      if(!input.read(reinterpret_cast<char*>(values.data()),stride))
        throw std::runtime_error("Cannot read coast frame");
      current=frame;
    }
    return values.data();
  }
private:
  std::vector<Word> values=std::vector<Word>(words);
};
using SandCache=CoastCache<float,384*160*6>;
using WaveCache=CoastCache<std::uint32_t,256*96*5>;
}
