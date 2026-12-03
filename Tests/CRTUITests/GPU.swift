import Metal
import Testing

/// Whether this machine has a Metal GPU. GitHub's macOS runners are virtual machines without
/// one, so suites that render (or build the app engine, which needs Metal) skip themselves there.
enum GPU {
    static let available = MTLCreateSystemDefaultDevice() != nil
    static let reason: Comment = "needs a Metal GPU (not available on CI runners)"
}
