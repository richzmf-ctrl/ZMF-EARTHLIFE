// ZMF EarthLife Engine (ELE) — native C++ computational core.
// Plain C interface so it can be called from Swift without C++ interop.
// Copyright (c) ZMF Studios. Original source code.

#ifndef ELE_NATIVE_H
#define ELE_NATIVE_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Version of the native core (major * 10000 + minor * 100 + patch).
int32_t ele_native_version(void);

// ---------------------------------------------------------------------------
// Geometry
// ---------------------------------------------------------------------------

/// Signed area of a polygon given as interleaved x,y pairs. Positive = CCW.
float ele_polygon_signed_area(const float *xy, int32_t pointCount);

/// Triangulates a simple polygon (no holes) by ear clipping.
/// Accepts CW or CCW winding; output triangles are CCW (in x,y).
/// Duplicate closing vertex (first == last) is tolerated.
/// Returns the number of indices written (a multiple of 3) or -1 on failure.
int32_t ele_triangulate_polygon(const float *xy, int32_t pointCount,
                                uint32_t *outIndices, int32_t maxIndices);

/// Batch frustum culling of axis-aligned boxes.
/// planes: 6 planes * 4 floats (a,b,c,d), inside when a*x+b*y+c*z+d >= 0.
/// mins/maxs: count * 3 floats. outVisible: count bytes (1 visible, 0 culled).
/// Returns the number of visible boxes.
int32_t ele_cull_aabbs(const float *planes, const float *mins, const float *maxs,
                       int32_t count, uint8_t *outVisible);

// ---------------------------------------------------------------------------
// Navigation grid
// ---------------------------------------------------------------------------

/// Rasterizes a polygon (world x,y pairs) into a grid, writing `value` to
/// every cell whose centre lies inside the polygon.
void ele_grid_rasterize_polygon(uint8_t *grid, int32_t width, int32_t height,
                                const float *xy, int32_t pointCount,
                                float originX, float originY, float cellSize,
                                uint8_t value);

/// Marks cells within `radius` of a polyline segment chain with `value`.
void ele_grid_rasterize_polyline(uint8_t *grid, int32_t width, int32_t height,
                                 const float *xy, int32_t pointCount, float radius,
                                 float originX, float originY, float cellSize,
                                 uint8_t value);

/// 8-connected A* over a cost grid. Cell value 0 = blocked, 1..255 = cost.
/// Diagonal moves may not cut blocked corners.
/// outPath receives (x,y) int pairs from start to goal.
/// Returns the number of cells in the path, 0 if start == goal handled as 1,
/// or -1 when no path exists / buffer too small.
int32_t ele_grid_astar(const uint8_t *grid, int32_t width, int32_t height,
                       int32_t sx, int32_t sy, int32_t gx, int32_t gy,
                       int32_t *outPath, int32_t maxPathCells);

/// Returns 1 when the straight line between two cells crosses only walkable cells.
int32_t ele_grid_line_of_sight(const uint8_t *grid, int32_t width, int32_t height,
                               int32_t x0, int32_t y0, int32_t x1, int32_t y1);

/// String-pulls a cell path using line of sight. Returns cells written.
int32_t ele_grid_smooth_path(const uint8_t *grid, int32_t width, int32_t height,
                             const int32_t *path, int32_t pathCells,
                             int32_t *outPath, int32_t maxPathCells);

#ifdef __cplusplus
}
#endif

#endif
