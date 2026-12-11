// Swift wrappers over the ELE native C++ geometry routines.
import Foundation
import ELENative

public enum Triangulator {
    /// Ear-clipping triangulation of a simple polygon. Returns CCW triangle indices.
    public static func triangulate(_ polygon: [Vec2]) -> [UInt32] {
        guard polygon.count >= 3 else { return [] }
        let flat = polygon.flatMap { [$0.x, $0.y] }
        var out = [UInt32](repeating: 0, count: (polygon.count - 2) * 3)
        let n: Int32 = flat.withUnsafeBufferPointer { fp in
            out.withUnsafeMutableBufferPointer { op in
                ele_triangulate_polygon(fp.baseAddress, Int32(polygon.count), op.baseAddress, Int32(op.count))
            }
        }
        return n > 0 ? Array(out.prefix(Int(n))) : []
    }
}

public enum BatchCuller {
    /// Frustum-culls many boxes at once in native code. Returns a visibility mask.
    public static func cull(_ boxes: [AABB], frustum: Frustum) -> [Bool] {
        guard !boxes.isEmpty else { return [] }
        let planes = frustum.flattened
        let mins = boxes.flatMap { [$0.min.x, $0.min.y, $0.min.z] }
        let maxs = boxes.flatMap { [$0.max.x, $0.max.y, $0.max.z] }
        var vis = [UInt8](repeating: 0, count: boxes.count)
        planes.withUnsafeBufferPointer { pp in
            mins.withUnsafeBufferPointer { mn in
                maxs.withUnsafeBufferPointer { mx in
                    vis.withUnsafeMutableBufferPointer { vp in
                        _ = ele_cull_aabbs(pp.baseAddress, mn.baseAddress, mx.baseAddress, Int32(boxes.count), vp.baseAddress)
                    }
                }
            }
        }
        return vis.map { $0 != 0 }
    }
}
