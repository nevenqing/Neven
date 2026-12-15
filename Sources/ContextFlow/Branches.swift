import AppKit
import SceneKit

extension FlowModels {
    func layout(_ f: FlowFrame) {
        let l = f.layout
        SCNTransaction.begin()
        SCNTransaction.disableActions = true
        defer { SCNTransaction.commit() }
        camera.camera?.orthographicScale = Double(l.height / 2)

        func place(_ index: Int, at point: P, scale: F, lift: F, dim: Bool) {
            let n = roots[index], angle = rotations[index]
            let k = scale * l.unit
            n.position = V(point.x - l.width / 2, l.height / 2 - point.y + lift * 3, 0)
            n.scale = V(k, k, k)
            n.eulerAngles = V(angle.x + 0.03 * lift, angle.y * (1 - 0.45 * lift), angle.z)
            n.opacity = dim ? 0.4 : 1
        }

        let scales: [F] = [0.50, 0.48, 0.422, 0.52, 0.52]
        for s in FlowSource.allCases {
            let selected = f.matches(s)
            let lift: F = f.reduced || !selected ? 0 : f.scene != nil ? sin(f.progress * .pi) : f.hover != nil ? f.focus : 0
            let anchor = l.model(s).move(0, s == .mac ? 6*l.unit : 0)
            place(s.rawValue, at: anchor, scale: scales[s.rawValue] * (1 + lift * 0.09),
                  lift: lift, dim: !selected && f.hover != nil)
        }
        macLid.eulerAngles.x = -0.33
        let frame = f.scene == .voice && !f.reduced ? Int(f.time * 16) % 18 : 18
        if frame != lastFrame {
            if faces[frame] == nil { faces[frame] = watchFace(frame) }
            faceWatch.diffuse.contents = faces[frame]
            lastFrame = frame
        }
    }
}
