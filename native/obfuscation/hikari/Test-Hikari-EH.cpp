#include <stdio.h>

__declspec(noinline) int throwing_leaf(int n) {
    if (n < 0) throw n;
    return n * 7;
}

__declspec(noinline) int bridge(int n) { return throwing_leaf(n) + 4; }

struct Guard {
    int *value;
    ~Guard() { ++*value; }
};

int main() {
    int destroyed = 0;
    int caught = 0;
    for (int i = -100; i < 100; ++i) {
        try {
            Guard g{&destroyed};
            if (bridge(i) != i * 7 + 4) return 2;
        } catch (int error) {
            if (error != i) return 3;
            ++caught;
        }
    }
    printf("caught=%d destroyed=%d\n", caught, destroyed);
    return caught != 100 || destroyed != 200;
}
