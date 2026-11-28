#include <vector>
extern "C" int theosmake_sum(int a, int b) {
    const std::vector<int> values{a, b};
    return values[0] + values[1];
}
