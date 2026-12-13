// 模拟模式键选择逻辑：验证 M1/M4（大写）与 M5（小写）的分支
#include <stdio.h>
#include <string.h>

static int failures = 0;

static const char *choose(int lower_exists, int upper_exists) {
    static char out[5];
    const char *cands[2] = {"F0md", "F0Md"};
    int exists[2] = {lower_exists, upper_exists};
    for (int i = 0; i < 2; i++) {
        if (exists[i]) { strncpy(out, cands[i], 4); out[4] = 0; return out; }
    }
    strcpy(out, "F0Md");
    return out;
}

static void expect(const char *name, int lo, int up, const char *want) {
    const char *got = choose(lo, up);
    int ok = strcmp(got, want) == 0;
    printf("%-28s -> %s (%s)\n", name, got, ok ? "PASS" : "FAIL");
    if (!ok) failures++;
}

int main(void) {
    expect("M1/M4 (upper only)", 0, 1, "F0Md");
    expect("M5 (lower only)", 1, 0, "F0md");
    expect("both present (prefer lower)", 1, 1, "F0md");
    expect("neither (fallback upper)", 0, 0, "F0Md");
    printf("RESULT: %s\n", failures == 0 ? "PASS" : "FAIL");
    return failures ? 1 : 0;
}
