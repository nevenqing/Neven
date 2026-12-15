#if os(iOS)
import UIKit
typealias C = UIColor
typealias F = CGFloat
typealias P = CGPoint
typealias R = CGRect
private let flowPi = CGFloat.pi
func col(_ hex: Int, _ alpha: CGFloat = 1) -> UIColor {
    UIColor(red: CGFloat(hex >> 16)/255, green: CGFloat((hex >> 8) & 255)/255, blue: CGFloat(hex & 255)/255, alpha: alpha)
}
#else
import AppKit
#endif
import SceneKit

typealias N = SCNNode
typealias V = SCNVector3
func mat(_ c: C, _ flowMetal: F = 0.0, _ rough: F = 0.35) -> SCNMaterial {
    let m = SCNMaterial()
    m.lightingModel = .physicallyBased
    m.diffuse.contents = c
    m.metalness.contents = flowMetal
    m.roughness.contents = rough
    return m
}
func flat(_ tex: Any) -> SCNMaterial {
    let m = SCNMaterial()
    m.lightingModel = .constant
    m.diffuse.contents = tex
    m.diffuse.mipFilter = .linear
    m.diffuse.magnificationFilter = .linear
    m.diffuse.minificationFilter = .linear
    m.diffuse.maxAnisotropy = 8
    return m
}
extension SCNNode {
    @discardableResult func add(_ geo: SCNGeometry?, _ m: SCNMaterial?, _ x: F = 0, _ y: F = 0, _ z: F = 0) -> N {
        let n = N(geometry: geo)
        if let m { geo?.firstMaterial = m }
        n.position = V(x, y, z)
        addChildNode(n)
        return n
    }
    @discardableResult func group(_ x: F = 0, _ y: F = 0, _ z: F = 0) -> N { add(nil, nil, x, y, z) }
    @discardableResult func slab(
        _ w: F, _ h: F, _ depth: F, _ corner: F, _ bevel: F, _ m: SCNMaterial, _ x: F = 0, _ y: F = 0, _ z: F = 0,
        punch: Bool = false
    ) -> N {
        #if os(iOS)
        let p = UIBezierPath(roundedRect: R(x: -w/2, y: -h/2, width: w, height: h), cornerRadius: corner)
        if punch { p.append(UIBezierPath(ovalIn: R(x: w/2-24, y: h/2-24, width: 13, height: 13)).reversing()) }
        #else
        let p = NSBezierPath(
            roundedRect: R(x: -w / 2, y: -h / 2, width: w, height: h), xRadius: corner, yRadius: corner)
        if punch {
            p.append(NSBezierPath(ovalIn: R(x: w / 2 - 24, y: h / 2 - 24, width: 13, height: 13)).reversed)
        }
        #endif
        p.flatness = 0.08
        let g = SCNShape(path: p, extrusionDepth: depth)
        g.chamferRadius = bevel
        let b = g.boundingBox
        let node = add(g, m, x, y, z)
        node.pivot = SCNMatrix4MakeTranslation(0, 0, (b.min.z + b.max.z) / 2)
        return node
    }
    @discardableResult func deck(
        _ w: F, _ d: F, _ h: F, _ corner: F, _ bevel: F, _ m: SCNMaterial, _ x: F = 0, _ y: F = 0, _ z: F = 0
    ) -> N {
        let n = slab(w, d, h, corner, bevel, m, x, y, z)
        n.eulerAngles.x = -.pi / 2
        return n
    }
    @discardableResult func plane(_ w: F, _ h: F, _ m: SCNMaterial, _ x: F, _ y: F, _ z: F) -> N {
        let g = SCNPlane(width: w, height: h)
        return add(g, m, x, y, z)
    }
}
let flowMetal = mat(col(0xd9e0e9), 0.85, 0.21)
let flowTrim = mat(col(0x69717e), 0.85, 0.24)
let flowBlackGlass = mat(col(0x080b10), 0.18, 0.14)
let flowKeys = mat(col(0x141923), 0.22, 0.32)
let flowBand = mat(col(0x223251), 0.11, 0.51)
let flowChrome = mat(col(0xfcfdff), 0.91, 0.14)
let flowDeep = mat(col(0x193e99), 0.32, 0.42)

final class FlowModels {
    let scene = SCNScene()
    let camera = N()
    var roots = [N]()
    var macLid = N()
    #if os(iOS)
    let faceWatch = flat(UIImage(named: "FlowWatch") ?? UIImage())
    let facePhone = flat(UIImage(named: "FlowPhone") ?? UIImage())
    let faceMac = flat(UIImage(named: "FlowMac") ?? UIImage())
    #else
    let faceWatch = flat(watchFace(0)), facePhone = flat(phoneFace(7)), faceMac = flat(macFace(7))
    var faces = [Int: NSImage]()
    var lastFrame = -1
    #endif
    let rotations: [V] = [
        V(0.25, -0.44, 0.14), V(0.115, 0.47, -0.108), V(0, 0.44, 0),
        V(0.15, -0.41, 0.12), V(0.15, -0.39, 0.11),
    ]
    init() {
        camera.camera = SCNCamera()
        camera.camera!.usesOrthographicProjection = true
        camera.camera!.zNear = 1
        camera.camera!.zFar = 2000
        camera.camera!.orthographicScale = 720
        camera.camera!.wantsHDR = false
        camera.position = V(0, 0, 900)
        scene.rootNode.addChildNode(camera)
        scene.background.contents = C.clear
        #if os(iOS)
        scene.lightingEnvironment.contents = UIImage(named: "FlowLight")
        #else
        scene.lightingEnvironment.contents = deskMap()
        #endif
        scene.lightingEnvironment.intensity = 0.71
        func light(_ angle: V, _ c: C, _ power: F) {
            let n = scene.rootNode.group()
            n.light = SCNLight()
            n.light!.type = .directional
            n.light!.intensity = power
            n.light!.color = c
            n.eulerAngles = angle
        }
        light(V(-0.62, -0.63, 0), col(0xfffcf7), 600)
        light(V(0.1, 0.83, 0), col(0xd5e2ff), 240)
        light(V(-0.72, 2.7, 0), col(0xd4e3ff), 520)
        for _ in rotations { roots.append(scene.rootNode.group()) }
        buildWatch(roots[FlowSource.watch.rawValue])
        buildPhone(roots[FlowSource.phone.rawValue])
        buildMac(roots[FlowSource.mac.rawValue])
        buildBadge(roots[FlowSource.wechat.rawValue], "WeChat.icns", true)
        buildBadge(roots[FlowSource.feishu.rawValue], "Lark.icns", false)
    }
    func buildWatch(_ n: N) {
        for s: F in [-1, 1] {
            n.slab(39, 37, 12, 7, 3.9, flowBand, 0, s * 32, -7)
            n.slab(38, 9, 24, 4, 3.6, flowBand, 0, s * 45, -15)
            n.slab(38, 22, 7, 6, 3, flowBand, 0, s * 38, -25)
            for i in -8...8 {
                n.slab(0.56, 15, 0.22, 0.25, 0.09, mat(col(0x3c4b65), 0, 0.78), F(i) * 1.92, s * 40, -0.97)
            }
        }
        n.slab(39, 68, 6, 4, 2, flowBand, 0, 0, -25)
        n.slab(60, 71.5, 17, 17, 6.5, flowMetal)
        n.slab(58.5, 70.5, 9, 16.5, 4.35, flowBlackGlass, 0, 0, 5)
        n.plane(53, 63.1, faceWatch, 0, 0, 9.59)
        let crown = n.group(31, 15, 0)
        crown.eulerAngles.z = .pi / 2
        func cylinder(_ radius: F, _ length: F, _ m: SCNMaterial, _ y: F) {
            let g = SCNCylinder(radius: radius, height: length)
            g.radialSegmentCount = 48
            crown.add(g, m, 0, y, 0)
        }
        cylinder(6.9, 5, flowTrim, 0)
        for k in 0..<28 {
            let a = F(k) * flowPi / 14
            crown.add(SCNCylinder(radius: 0.34, height: 4.85), flowMetal, 6.94 * cos(a), 0, 6.94 * sin(a))
        }
        cylinder(6.85, 0.8, flowChrome, -2.6)
        cylinder(5.25, 0.18, mat(col(0xe63324), 0.35, 0.24), -3.02)
        cylinder(4.4, 0.25, flowMetal, -3.2)
        n.slab(5, 20, 1.5, 2.4, 0.56, flowTrim, 30, -13, 0).eulerAngles.y = .pi / 2
        n.slab(3.8, 18.5, 1.2, 1.8, 0.4, flowMetal, 30.4, -13, 0).eulerAngles.y = .pi / 2
    }
    func buildPhone(_ n: N) {
        n.slab(53, 108.5, 8, 12, 1.7, flowMetal)
        n.slab(52.4, 108, 2.2, 11.7, 0.88, flowTrim, 0, 0, 3.18)
        n.slab(51.6, 107, 1.6, 11.3, 0.77, flowBlackGlass, 0, 0, 3.85)
        n.plane(48.6, 101.2, facePhone, 0, 0, 4.75)
        for y: F in [-43, 43] { n.slab(53.2, 1.1, 5.8, 0.36, 0.25, flowTrim, 0, y, 0) }
        for side: F in [-1, 1] {
            n.slab(3.6, 16, 1.6, 1.7, 0.6, flowTrim, side * 26.5, 11, -0.5).eulerAngles.y = .pi / 2
        }
        n.slab(3.6, 9, 1.1, 1.7, 0.51, flowTrim, 26.5, -29, -0.5).eulerAngles.y = .pi / 2
    }
    func buildMac(_ n: N) {
        let laptop = n.group(1, -23, 0)
        laptop.eulerAngles.x = 0.33
        laptop.deck(118, 82, 4.9, 6, 1.55, flowMetal)
        laptop.deck(111, 80, 2, 5, 0.75, flowTrim, 0, -1.8, -0.3)
        laptop.deck(93, 39, 0.42, 2, 0.19, flowTrim, 0, 2.53, -12)
        laptop.deck(41, 25, 0.45, 2, 0.18, flowTrim, 0, 2.48, 21)
        laptop.deck(40, 24, 0.42, 1.8, 0.17, flowMetal, 0, 2.61, 21)
        laptop.slab(23, 2, 1.2, 1, 0.51, flowTrim, 0, 1.58, 40.5)
        for i in 0..<6 {
            for j in 0..<14 {
                if i == 5 && (4...9).contains(j) { continue }
                laptop.deck(5.74, 5.42, 0.96, 0.82, 0.36, flowKeys, F(j) * 6.55 - 42.56, 2.92, F(i) * 6.13 - 27.32)
            }
        }
        laptop.deck(38.4, 5.42, 0.93, 0.76, 0.34, flowKeys, 0, 2.92, 3.3)
        for i in 0...1 {
            laptop.slab(6.2, 1.6, 0.58, 0.78, 0.24, flowKeys, 59, 0, F(i) * 9 - 21).eulerAngles.y = .pi / 2
        }
        macLid = laptop.group(0, 2.4, -38)
        macLid.slab(118, 76, 3.45, 5.75, 1.28, flowMetal, 0, 37, 0)
        macLid.slab(116.9, 75, 1.38, 5, 0.61, flowBlackGlass, 0, 37, 1.41)
        macLid.plane(112.8, 70.9, faceMac, 0, 37.5, 2.19)
        macLid.slab(111, 3.2, 2.1, 1.35, 0.85, flowKeys, 0, 0, 1.48)
    }
    func buildBadge(_ n: N, _ file: String, _ wechat: Bool) {
        #if os(iOS)
        let tex = UIImage(named: wechat ? "FlowWeChat" : "FlowLark") ?? UIImage()
        #else
        let flowLogo = image(file)
        let tex = artwork(512, 512) {
            flowLogo.draw(
                in: R(x: -66, y: -66, width: 644, height: 644), from: .zero, operation: .sourceOver, fraction: 1,
                respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high])
        }
        #endif
        let edge = mat(wechat ? col(0x0fc264) : col(0xe2eafa), 0.22, 0.28)
        n.slab(83, 83, 15, 19, 6.8, edge)
        n.slab(82, 82, 7, 18.6, 3.2, mat(wechat ? col(0x21e674) : .white, 0.04, 0.25), 0, 0, 5)
        n.plane(81.7, 81.7, flat(tex), 0, 0, 8.6)
    }
}
