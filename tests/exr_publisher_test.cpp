#include "exr_publisher.h"
#include <array>
#include <future>
#include <iostream>
#include <stdexcept>

int main() {
  // Exercise slot reuse under contention without depending on wall-clock time.
  for (const int count : {0, 1, 2, 3, 4, 50000}) {
    std::array<int,3> ring{};
    int expected = 0;
    ExrPublisher output;
    output.start([&](int frame) {
      if (frame != expected++ || ring[frame%3] != frame) return false;
      if (!(frame%97)) std::this_thread::yield();
      return ring[frame%3] == frame;
    });
    for (int i=0; i<count; ++i) {
      if (!output.reserve(3)) return 1;
      ring[i%3] = i;
      output.submit();
    }
    if (!output.finish() || expected != count || !output.finish()) return 2;
  }
  // An error in the first pending transfer must wake a producer waiting for space.
  for (bool throwing : {false,true}) {
    std::promise<void> gate;
    auto ready = gate.get_future();
    ExrPublisher output;
    output.start([&](int) {
      ready.wait();
      if (throwing) throw std::runtime_error("pipe closed");
      return false;
    });
    for (int i=0; i<3; ++i) {
      if (!output.reserve(3)) return 3;
      output.submit();
    }
    gate.set_value();
    if (output.reserve(3) || output.finish()) return 4;
  }
  std::cout << "Publisher ordering, ring reuse, drain and failure tests passed.\n";
}
