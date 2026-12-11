// ZMF EarthLife Engine (ELE) — native C++ computational core.
// Copyright (c) ZMF Studios. Original source code.

#include "ELENative.h"

#include <algorithm>
#include <cmath>
#include <cstdlib>
#include <queue>
#include <vector>

namespace {

struct P2 { float x, y; };

inline float cross(const P2 &o, const P2 &a, const P2 &b) {
    return (a.x - o.x) * (b.y - o.y) - (a.y - o.y) * (b.x - o.x);
}

bool pointInTriangle(const P2 &p, const P2 &a, const P2 &b, const P2 &c) {
    // Strictly inside or on edge (for CCW triangle).
    const float c1 = cross(a, b, p);
    const float c2 = cross(b, c, p);
    const float c3 = cross(c, a, p);
    return c1 >= 0.0f && c2 >= 0.0f && c3 >= 0.0f;
}

bool pointInPolygon(float x, float y, const float *xy, int32_t n) {
    bool inside = false;
    for (int32_t i = 0, j = n - 1; i < n; j = i++) {
        const float xi = xy[i * 2], yi = xy[i * 2 + 1];
        const float xj = xy[j * 2], yj = xy[j * 2 + 1];
        if (((yi > y) != (yj > y)) &&
            (x < (xj - xi) * (y - yi) / (yj - yi + 1e-20f) + xi)) {
            inside = !inside;
        }
    }
    return inside;
}

} // namespace

extern "C" {

int32_t ele_native_version(void) { return 100; }

float ele_polygon_signed_area(const float *xy, int32_t n) {
    if (!xy || n < 3) return 0.0f;
    double area = 0.0;
    for (int32_t i = 0; i < n; ++i) {
        const int32_t j = (i + 1) % n;
        area += (double)xy[i * 2] * xy[j * 2 + 1] - (double)xy[j * 2] * xy[i * 2 + 1];
    }
    return (float)(area * 0.5);
}

int32_t ele_triangulate_polygon(const float *xy, int32_t pointCount,
                                uint32_t *outIndices, int32_t maxIndices) {
    if (!xy || !outIndices || pointCount < 3) return -1;
    int32_t n = pointCount;
    // Drop duplicated closing vertex.
    if (n > 3 && std::fabs(xy[0] - xy[(n - 1) * 2]) < 1e-6f &&
        std::fabs(xy[1] - xy[(n - 1) * 2 + 1]) < 1e-6f) {
        n -= 1;
    }
    if (n < 3) return -1;
    if (maxIndices < (n - 2) * 3) return -1;

    std::vector<P2> pts(n);
    for (int32_t i = 0; i < n; ++i) pts[i] = {xy[i * 2], xy[i * 2 + 1]};

    std::vector<int32_t> idx(n);
    const bool ccw = ele_polygon_signed_area(xy, n) > 0.0f;
    for (int32_t i = 0; i < n; ++i) idx[i] = ccw ? i : (n - 1 - i);

    int32_t written = 0;
    int32_t guard = 0;
    while (idx.size() > 3 && guard < 10 * n * n) {
        ++guard;
        bool clipped = false;
        const int32_t m = (int32_t)idx.size();
        for (int32_t i = 0; i < m; ++i) {
            const int32_t ia = idx[(i + m - 1) % m];
            const int32_t ib = idx[i];
            const int32_t ic = idx[(i + 1) % m];
            const P2 &a = pts[ia], &b = pts[ib], &c = pts[ic];
            if (cross(a, b, c) <= 1e-9f) continue; // reflex or degenerate
            bool ear = true;
            for (int32_t k = 0; k < m && ear; ++k) {
                const int32_t ik = idx[k];
                if (ik == ia || ik == ib || ik == ic) continue;
                const P2 &p = pts[ik];
                // Ignore coincident points (shared vertices on touching rings).
                if ((p.x == a.x && p.y == a.y) || (p.x == b.x && p.y == b.y) ||
                    (p.x == c.x && p.y == c.y)) continue;
                if (pointInTriangle(p, a, b, c)) ear = false;
            }
            if (!ear) continue;
            outIndices[written++] = (uint32_t)ia;
            outIndices[written++] = (uint32_t)ib;
            outIndices[written++] = (uint32_t)ic;
            idx.erase(idx.begin() + i);
            clipped = true;
            break;
        }
        if (!clipped) {
            // Degenerate / self-intersecting input: drop the flattest vertex
            // to guarantee progress instead of failing the whole building.
            int32_t best = 0;
            float bestArea = INFINITY;
            const int32_t mm = (int32_t)idx.size();
            for (int32_t i = 0; i < mm; ++i) {
                const float ar = std::fabs(cross(pts[idx[(i + mm - 1) % mm]], pts[idx[i]], pts[idx[(i + 1) % mm]]));
                if (ar < bestArea) { bestArea = ar; best = i; }
            }
            idx.erase(idx.begin() + best);
        }
    }
    if (idx.size() == 3 && cross(pts[idx[0]], pts[idx[1]], pts[idx[2]]) > 0.0f) {
        outIndices[written++] = (uint32_t)idx[0];
        outIndices[written++] = (uint32_t)idx[1];
        outIndices[written++] = (uint32_t)idx[2];
    }
    return written;
}

int32_t ele_cull_aabbs(const float *planes, const float *mins, const float *maxs,
                       int32_t count, uint8_t *outVisible) {
    if (!planes || !mins || !maxs || !outVisible || count <= 0) return 0;
    int32_t visible = 0;
    for (int32_t i = 0; i < count; ++i) {
        const float *mn = mins + i * 3;
        const float *mx = maxs + i * 3;
        bool inside = true;
        for (int p = 0; p < 6 && inside; ++p) {
            const float a = planes[p * 4], b = planes[p * 4 + 1],
                        c = planes[p * 4 + 2], d = planes[p * 4 + 3];
            // Positive vertex test.
            const float px = a >= 0 ? mx[0] : mn[0];
            const float py = b >= 0 ? mx[1] : mn[1];
            const float pz = c >= 0 ? mx[2] : mn[2];
            if (a * px + b * py + c * pz + d < 0.0f) inside = false;
        }
        outVisible[i] = inside ? 1 : 0;
        visible += inside ? 1 : 0;
    }
    return visible;
}

void ele_grid_rasterize_polygon(uint8_t *grid, int32_t width, int32_t height,
                                const float *xy, int32_t n,
                                float originX, float originY, float cellSize,
                                uint8_t value) {
    if (!grid || !xy || n < 3 || cellSize <= 0) return;
    float minX = xy[0], maxX = xy[0], minY = xy[1], maxY = xy[1];
    for (int32_t i = 1; i < n; ++i) {
        minX = std::min(minX, xy[i * 2]); maxX = std::max(maxX, xy[i * 2]);
        minY = std::min(minY, xy[i * 2 + 1]); maxY = std::max(maxY, xy[i * 2 + 1]);
    }
    const int32_t x0 = std::max(0, (int32_t)std::floor((minX - originX) / cellSize));
    const int32_t x1 = std::min(width - 1, (int32_t)std::floor((maxX - originX) / cellSize));
    const int32_t y0 = std::max(0, (int32_t)std::floor((minY - originY) / cellSize));
    const int32_t y1 = std::min(height - 1, (int32_t)std::floor((maxY - originY) / cellSize));
    for (int32_t y = y0; y <= y1; ++y) {
        for (int32_t x = x0; x <= x1; ++x) {
            const float cx = originX + (x + 0.5f) * cellSize;
            const float cy = originY + (y + 0.5f) * cellSize;
            if (pointInPolygon(cx, cy, xy, n)) grid[y * width + x] = value;
        }
    }
}

void ele_grid_rasterize_polyline(uint8_t *grid, int32_t width, int32_t height,
                                 const float *xy, int32_t n, float radius,
                                 float originX, float originY, float cellSize,
                                 uint8_t value) {
    if (!grid || !xy || n < 2 || cellSize <= 0) return;
    for (int32_t s = 0; s + 1 < n; ++s) {
        const float ax = xy[s * 2], ay = xy[s * 2 + 1];
        const float bx = xy[s * 2 + 2], by = xy[s * 2 + 3];
        const int32_t x0 = std::max(0, (int32_t)std::floor((std::min(ax, bx) - radius - originX) / cellSize));
        const int32_t x1 = std::min(width - 1, (int32_t)std::floor((std::max(ax, bx) + radius - originX) / cellSize));
        const int32_t y0 = std::max(0, (int32_t)std::floor((std::min(ay, by) - radius - originY) / cellSize));
        const int32_t y1 = std::min(height - 1, (int32_t)std::floor((std::max(ay, by) + radius - originY) / cellSize));
        const float dx = bx - ax, dy = by - ay;
        const float len2 = dx * dx + dy * dy;
        for (int32_t y = y0; y <= y1; ++y) {
            for (int32_t x = x0; x <= x1; ++x) {
                const float cx = originX + (x + 0.5f) * cellSize;
                const float cy = originY + (y + 0.5f) * cellSize;
                float t = len2 > 0 ? ((cx - ax) * dx + (cy - ay) * dy) / len2 : 0.0f;
                t = std::max(0.0f, std::min(1.0f, t));
                const float px = ax + t * dx - cx, py = ay + t * dy - cy;
                if (px * px + py * py <= radius * radius) grid[y * width + x] = value;
            }
        }
    }
}

int32_t ele_grid_astar(const uint8_t *grid, int32_t width, int32_t height,
                       int32_t sx, int32_t sy, int32_t gx, int32_t gy,
                       int32_t *outPath, int32_t maxPathCells) {
    if (!grid || !outPath || width <= 0 || height <= 0) return -1;
    auto inb = [&](int32_t x, int32_t y) { return x >= 0 && y >= 0 && x < width && y < height; };
    if (!inb(sx, sy) || !inb(gx, gy)) return -1;
    if (grid[sy * width + sx] == 0 || grid[gy * width + gx] == 0) return -1;
    if (sx == gx && sy == gy) {
        if (maxPathCells < 1) return -1;
        outPath[0] = sx; outPath[1] = sy;
        return 1;
    }
    const int32_t total = width * height;
    std::vector<float> g(total, INFINITY);
    std::vector<int32_t> parent(total, -1);
    std::vector<uint8_t> closed(total, 0);
    typedef std::pair<float, int32_t> Node;
    std::priority_queue<Node, std::vector<Node>, std::greater<Node>> open;
    auto h = [&](int32_t x, int32_t y) {
        const float dx = (float)std::abs(x - gx), dy = (float)std::abs(y - gy);
        return (dx + dy) + (1.41421356f - 2.0f) * std::min(dx, dy); // octile
    };
    const int32_t start = sy * width + sx, goal = gy * width + gx;
    g[start] = 0;
    open.push({h(sx, sy), start});
    static const int32_t DX[8] = {1, -1, 0, 0, 1, 1, -1, -1};
    static const int32_t DY[8] = {0, 0, 1, -1, 1, -1, 1, -1};
    bool found = false;
    while (!open.empty()) {
        const int32_t cur = open.top().second;
        open.pop();
        if (closed[cur]) continue;
        closed[cur] = 1;
        if (cur == goal) { found = true; break; }
        const int32_t cx = cur % width, cy = cur / width;
        for (int d = 0; d < 8; ++d) {
            const int32_t nx = cx + DX[d], ny = cy + DY[d];
            if (!inb(nx, ny)) continue;
            const int32_t ni = ny * width + nx;
            const uint8_t cost = grid[ni];
            if (cost == 0 || closed[ni]) continue;
            const bool diag = DX[d] != 0 && DY[d] != 0;
            if (diag && (grid[cy * width + nx] == 0 || grid[ny * width + cx] == 0)) continue;
            const float step = (diag ? 1.41421356f : 1.0f) * (float)cost;
            const float ng = g[cur] + step;
            if (ng < g[ni]) {
                g[ni] = ng;
                parent[ni] = cur;
                open.push({ng + h(nx, ny), ni});
            }
        }
    }
    if (!found) return -1;
    int32_t len = 0;
    for (int32_t c = goal; c != -1; c = parent[c]) ++len;
    if (len > maxPathCells) return -1;
    int32_t i = len - 1;
    for (int32_t c = goal; c != -1; c = parent[c], --i) {
        outPath[i * 2] = c % width;
        outPath[i * 2 + 1] = c / width;
    }
    return len;
}

int32_t ele_grid_line_of_sight(const uint8_t *grid, int32_t width, int32_t height,
                               int32_t x0, int32_t y0, int32_t x1, int32_t y1) {
    // Bresenham with conservative corner checks.
    int32_t dx = std::abs(x1 - x0), dy = -std::abs(y1 - y0);
    int32_t stx = x0 < x1 ? 1 : -1, sty = y0 < y1 ? 1 : -1;
    int32_t err = dx + dy;
    int32_t x = x0, y = y0;
    while (true) {
        if (x < 0 || y < 0 || x >= width || y >= height) return 0;
        if (grid[y * width + x] == 0) return 0;
        if (x == x1 && y == y1) return 1;
        const int32_t e2 = 2 * err;
        const int32_t px = x, py = y;
        if (e2 >= dy) { err += dy; x += stx; }
        if (e2 <= dx) { err += dx; y += sty; }
        if (x != px && y != py) {
            if (grid[py * width + x] == 0 || grid[y * width + px] == 0) return 0;
        }
    }
}

int32_t ele_grid_smooth_path(const uint8_t *grid, int32_t width, int32_t height,
                             const int32_t *path, int32_t n,
                             int32_t *outPath, int32_t maxPathCells) {
    if (!grid || !path || !outPath || n <= 0 || maxPathCells <= 0) return 0;
    int32_t written = 0;
    outPath[written * 2] = path[0];
    outPath[written * 2 + 1] = path[1];
    ++written;
    int32_t anchor = 0;
    while (anchor < n - 1) {
        int32_t next = anchor + 1;
        for (int32_t j = n - 1; j > anchor + 1; --j) {
            if (ele_grid_line_of_sight(grid, width, height, path[anchor * 2], path[anchor * 2 + 1],
                                       path[j * 2], path[j * 2 + 1])) {
                next = j;
                break;
            }
        }
        if (written >= maxPathCells) return written;
        outPath[written * 2] = path[next * 2];
        outPath[written * 2 + 1] = path[next * 2 + 1];
        ++written;
        anchor = next;
    }
    return written;
}

} // extern "C"
