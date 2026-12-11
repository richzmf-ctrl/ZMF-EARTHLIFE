// Standalone tests for the ELE native core. Build: scripts/test-native.sh
#include "ELENative.h"
#include <cmath>
#include <cstdio>
#include <vector>

static int failures = 0;
#define CHECK(cond) do { if (!(cond)) { std::printf("FAIL %s:%d %s\n", __FILE__, __LINE__, #cond); ++failures; } } while (0)

static float triArea(const float *xy, const uint32_t *t, int n) {
    double a = 0;
    for (int i = 0; i < n; i += 3) {
        const float *p = xy + t[i] * 2, *q = xy + t[i + 1] * 2, *r = xy + t[i + 2] * 2;
        a += 0.5 * ((q[0] - p[0]) * (r[1] - p[1]) - (q[1] - p[1]) * (r[0] - p[0]));
    }
    return (float)a;
}

int main() {
    CHECK(ele_native_version() == 100);
    // Square, CCW.
    float sq[] = {0,0, 10,0, 10,10, 0,10};
    CHECK(std::fabs(ele_polygon_signed_area(sq, 4) - 100.f) < 1e-3f);
    uint32_t idx[64];
    int n = ele_triangulate_polygon(sq, 4, idx, 64);
    CHECK(n == 6);
    CHECK(std::fabs(triArea(sq, idx, n) - 100.f) < 1e-3f);
    // L shape, clockwise, closed ring.
    float L[] = {0,0, 0,20, 10,20, 10,10, 20,10, 20,0, 0,0};
    n = ele_triangulate_polygon(L, 7, idx, 64);
    CHECK(n == 12);
    CHECK(std::fabs(triArea(L, idx, n) - 300.f) < 1e-3f); // output CCW -> positive
    CHECK(ele_triangulate_polygon(sq, 2, idx, 64) == -1);

    // Culling: frustum = box [-1,1]^3 as 6 planes.
    float planes[] = {1,0,0,1, -1,0,0,1, 0,1,0,1, 0,-1,0,1, 0,0,1,1, 0,0,-1,1};
    float mins[] = {-0.5f,-0.5f,-0.5f, 5,5,5, 0.9f,0.9f,0.9f};
    float maxs[] = {0.5f,0.5f,0.5f, 6,6,6, 3,3,3};
    uint8_t vis[3];
    CHECK(ele_cull_aabbs(planes, mins, maxs, 3, vis) == 2);
    CHECK(vis[0] == 1 && vis[1] == 0 && vis[2] == 1);

    // A* around a wall.
    const int W = 10, H = 10;
    std::vector<uint8_t> grid(W * H, 1);
    for (int y = 0; y < 8; ++y) grid[y * W + 5] = 0;
    std::vector<int32_t> path(W * H * 2);
    int len = ele_grid_astar(grid.data(), W, H, 0, 0, 9, 0, path.data(), W * H);
    CHECK(len > 10);
    CHECK(path[0] == 0 && path[1] == 0);
    CHECK(path[(len - 1) * 2] == 9 && path[(len - 1) * 2 + 1] == 0);
    for (int i = 0; i < len; ++i) CHECK(grid[path[i * 2 + 1] * W + path[i * 2]] != 0);
    std::vector<int32_t> smooth(W * H * 2);
    int sl = ele_grid_smooth_path(grid.data(), W, H, path.data(), len, smooth.data(), W * H);
    CHECK(sl >= 2 && sl < len);
    CHECK(smooth[(sl - 1) * 2] == 9);
    // Fully blocked.
    for (int y = 0; y < H; ++y) grid[y * W + 5] = 0;
    CHECK(ele_grid_astar(grid.data(), W, H, 0, 0, 9, 0, path.data(), W * H) == -1);
    // Same cell.
    CHECK(ele_grid_astar(grid.data(), W, H, 1, 1, 1, 1, path.data(), W * H) == 1);

    // Rasterize.
    std::vector<uint8_t> g2(W * H, 1);
    float poly[] = {2,2, 6,2, 6,6, 2,6};
    ele_grid_rasterize_polygon(g2.data(), W, H, poly, 4, 0, 0, 1, 0);
    int blocked = 0; for (auto c : g2) blocked += c == 0;
    CHECK(blocked == 16);
    std::vector<uint8_t> g3(W * H, 0);
    float line[] = {0.5f,5.5f, 9.5f,5.5f};
    ele_grid_rasterize_polyline(g3.data(), W, H, line, 2, 0.6f, 0, 0, 1, 3);
    int road = 0; for (auto c : g3) road += c == 3;
    CHECK(road == 10);

    if (failures == 0) std::printf("ELENative: all tests passed\n");
    return failures == 0 ? 0 : 1;
}
