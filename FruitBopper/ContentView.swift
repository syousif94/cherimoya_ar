//
//  ContentView.swift
//  FruitBopper
//
//  Created by Sammy Yousif on 1/26/26.
//

import SwiftUI
import RealityKit
import ARKit
import Vision

enum InteractionMode: String, CaseIterable {
    case tapDrag = "Tap & Drag"
    case handPinch = "Hand Pinch"
}

struct ContentView: View {
    @State private var showDebug = false
    @State private var interactionMode: InteractionMode = .tapDrag
    
    var body: some View {
        ARViewContainer(interactionMode: $interactionMode)
            .edgesIgnoringSafeArea(.all)
            .overlay(alignment: .topTrailing) {
                VStack(alignment: .trailing, spacing: 10) {
                    Toggle(isOn: $showDebug) {
                        Text("Debug")
                            .font(.caption)
                            .foregroundColor(.white)
                    }
                    .toggleStyle(.button)
                    .tint(showDebug ? .blue : .gray)
                    
                    Picker("Mode", selection: $interactionMode) {
                        ForEach(InteractionMode.allCases, id: \.self) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 200)
                }
                .padding()
            }
            .overlay(alignment: .bottom) {
                Button(action: {
                    NotificationCenter.default.post(name: .spawnCherimoya, object: nil)
                }) {
                    Text("Spawn Cherimoya")
                        .font(.headline)
                        .foregroundColor(.white)
                        .padding()
                        .background(Color.green)
                        .cornerRadius(10)
                }
                .padding(.bottom, 50)
            }
            .onChange(of: showDebug) { _, newValue in
                NotificationCenter.default.post(name: .toggleDebug, object: newValue)
            }
    }
}

extension Notification.Name {
    static let spawnCherimoya = Notification.Name("spawnCherimoya")
    static let toggleDebug = Notification.Name("toggleDebug")
}

struct ARViewContainer: UIViewRepresentable {
    @Binding var interactionMode: InteractionMode
    
    func makeUIView(context: Context) -> ARView {
        let arView = ARView(frame: .zero)
        
        // Configure AR session for LiDAR mesh scanning and hand tracking
        let config = ARWorldTrackingConfiguration()
        config.planeDetection = [.horizontal]
        
        // Enable scene reconstruction (LiDAR mesh) if available
        if ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh) {
            config.sceneReconstruction = .mesh
        }
        
        arView.session.run(config)
        
        // Enable occlusion from the mesh so objects hide behind real surfaces
        arView.environment.sceneUnderstanding.options.insert(.occlusion)
        // Enable physics for the scanned mesh so objects collide with it
        arView.environment.sceneUnderstanding.options.insert(.physics)
        
        // Add coaching overlay to guide user to scan their environment
        let coachingOverlay = ARCoachingOverlayView()
        coachingOverlay.session = arView.session
        coachingOverlay.goal = .horizontalPlane
        coachingOverlay.activatesAutomatically = true
        coachingOverlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        arView.addSubview(coachingOverlay)
        
        // Store arView in coordinator for spawning
        context.coordinator.arView = arView
        
        // Set up hand tracking
        context.coordinator.setupHandTracking(arView: arView)
        
        // Listen for spawn notifications
        NotificationCenter.default.addObserver(
            context.coordinator,
            selector: #selector(Coordinator.spawnCherimoya),
            name: .spawnCherimoya,
            object: nil
        )
        
        // Listen for debug toggle notifications
        NotificationCenter.default.addObserver(
            context.coordinator,
            selector: #selector(Coordinator.toggleDebug),
            name: .toggleDebug,
            object: nil
        )
        
        return arView
    }
    
    func updateUIView(_ uiView: ARView, context: Context) {
        context.coordinator.interactionMode = interactionMode
    }
    
    func makeCoordinator() -> Coordinator {
        Coordinator()
    }
    
    class Coordinator: NSObject, ARSessionDelegate {
        weak var arView: ARView?
        var cherimoyaEntity: ModelEntity?
        var sceneAnchor: AnchorEntity?
        var interactionMode: InteractionMode = .tapDrag
        
        // Distance from camera used for hand-pinch dragging
        var dragDistance: Float = 0
        
        // Hand tracking state
        var handPoseRequest = VNDetectHumanHandPoseRequest()
        var pinnedEntity: ModelEntity?
        var pinchStartPosition: SIMD3<Float>?
        var wasPinching = false
        var lastPinchScreenPoint: CGPoint?
        
        // Pinch threshold in normalized coordinates (0-1)
        let pinchThreshold: CGFloat = 0.05
        
        override init() {
            super.init()
            handPoseRequest.maximumHandCount = 2
            loadCherimoyaModel()
        }
        
        func setupHandTracking(arView: ARView) {
            arView.session.delegate = self
        }
        
        // MARK: - ARSessionDelegate for hand tracking
        func session(_ session: ARSession, didUpdate frame: ARFrame) {
            guard interactionMode == .handPinch else { return }
            processHandTracking(frame: frame)
        }
        
        func processHandTracking(frame: ARFrame) {
            guard let arView = arView else { return }
            
            let pixelBuffer = frame.capturedImage
            
            let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .right, options: [:])
            
            do {
                try handler.perform([handPoseRequest])
                
                guard let observations = handPoseRequest.results, !observations.isEmpty else {
                    // No hands detected - if we were pinching, release
                    if wasPinching {
                        releasePinnedEntity()
                    }
                    return
                }
                
                // Check each detected hand for pinch gesture
                var foundPinch = false
                var pinchMidpoint: CGPoint?
                
                for observation in observations {
                    if let (isPinching, midpoint) = detectPinch(observation: observation, in: arView) {
                        if isPinching {
                            foundPinch = true
                            pinchMidpoint = midpoint
                            break
                        }
                    }
                }
                
                handlePinchState(isPinching: foundPinch, screenPoint: pinchMidpoint)
                
            } catch {
                print("Hand pose detection failed: \(error)")
            }
        }
        
        func detectPinch(observation: VNHumanHandPoseObservation, in arView: ARView) -> (Bool, CGPoint)? {
            do {
                // Get thumb tip and index finger tip points
                let thumbTip = try observation.recognizedPoint(.thumbTip)
                let indexTip = try observation.recognizedPoint(.indexTip)
                
                // Only use points with high confidence
                guard thumbTip.confidence > 0.3 && indexTip.confidence > 0.3 else {
                    return nil
                }
                
                // Calculate distance between thumb and index finger
                let distance = hypot(thumbTip.location.x - indexTip.location.x,
                                    thumbTip.location.y - indexTip.location.y)
                
                let isPinching = distance < pinchThreshold
                
                // Calculate midpoint between thumb and index in normalized coordinates
                let midpointNormalized = CGPoint(
                    x: (thumbTip.location.x + indexTip.location.x) / 2,
                    y: (thumbTip.location.y + indexTip.location.y) / 2
                )
                
                // Convert from Vision coordinates (bottom-left origin, 0-1) to screen coordinates
                let screenPoint = CGPoint(
                    x: midpointNormalized.x * arView.bounds.width,
                    y: (1 - midpointNormalized.y) * arView.bounds.height
                )
                
                return (isPinching, screenPoint)
                
            } catch {
                return nil
            }
        }
        
        func handlePinchState(isPinching: Bool, screenPoint: CGPoint?) {
            guard let arView = arView else { return }
            
            if isPinching && !wasPinching {
                // Pinch started - try to grab entity
                if let point = screenPoint {
                    lastPinchScreenPoint = point
                    if let hitEntity = arView.entity(at: point) as? ModelEntity,
                       hitEntity.physicsBody != nil {
                        pinnedEntity = hitEntity
                        pinchStartPosition = hitEntity.position(relativeTo: nil)
                        
                        let cameraPos = arView.cameraTransform.translation
                        dragDistance = simd_distance(cameraPos, pinchStartPosition!)
                        
                        hitEntity.physicsBody?.mode = .kinematic
                        print("Grabbed cherimoya with pinch!")
                    }
                }
            } else if isPinching && wasPinching {
                // Pinch continuing - move entity
                if let entity = pinnedEntity, let point = screenPoint {
                    lastPinchScreenPoint = point
                    if let ray = arView.ray(through: point) {
                        let newPosition = ray.origin + ray.direction * dragDistance
                        entity.setPosition(newPosition, relativeTo: nil)
                    }
                }
            } else if !isPinching && wasPinching {
                // Pinch released - drop entity
                releasePinnedEntity()
            }
            
            wasPinching = isPinching
        }
        
        func releasePinnedEntity() {
            if let entity = pinnedEntity {
                entity.physicsBody?.mode = .dynamic
                print("Released cherimoya")
            }
            pinnedEntity = nil
            pinchStartPosition = nil
            lastPinchScreenPoint = nil
            wasPinching = false
        }
        
        func loadCherimoyaModel() {
            // Load the cherimoya model asynchronously
            Task {
                do {
                    guard let url = Bundle.main.url(forResource: "cherimoya3", withExtension: "usdz") else {
                        print("Could not find cherimoya3.usdz in bundle")
                        return
                    }
                    let entity = try await Entity(contentsOf: url)
                    // Find the first ModelEntity in the loaded hierarchy
                    let modelEntity = entity.findFirstModelEntity()
                    await MainActor.run {
                        self.cherimoyaEntity = modelEntity
                    }
                } catch {
                    print("Failed to load cherimoya model: \(error)")
                }
            }
        }
        
        @objc func spawnCherimoya() {
            guard let arView = arView else { return }
            guard let cherimoyaTemplate = cherimoyaEntity else {
                print("Cherimoya model not loaded yet")
                return
            }
            
            // Create scene anchor once if needed
            if sceneAnchor == nil {
                let anchor = AnchorEntity(world: .zero)
                arView.scene.addAnchor(anchor)
                sceneAnchor = anchor
            }
            
            // Clone the model for each spawn
            let cherimoya = cherimoyaTemplate.clone(recursive: true)
            
            // Get the camera transform to spawn centered in front of user
            let cameraTransform = arView.cameraTransform
            
            // The camera's forward direction is the negative z-axis of its transform
            let forward = -SIMD3<Float>(cameraTransform.matrix.columns.2.x,
                                        cameraTransform.matrix.columns.2.y,
                                        cameraTransform.matrix.columns.2.z)
            
            // Spawn 0.6m directly in front of where the camera is looking
            let spawnPosition = cameraTransform.translation + forward * 0.6
            
            // Position the cherimoya directly
            cherimoya.position = spawnPosition
            
            // Generate collision shape (non-recursive to avoid duplicates)
            cherimoya.generateCollisionShapes(recursive: false)
            
            // Add physics body so it falls and lands on the LiDAR mesh
            cherimoya.physicsBody = PhysicsBodyComponent(
                massProperties: .init(mass: 0.1),
                material: .generate(friction: 0.5, restitution: 0.3),
                mode: .dynamic
            )
            
            sceneAnchor?.addChild(cherimoya)
            
            // Install built-in RealityKit gestures for touch interaction
            arView.installGestures([.translation, .rotation], for: cherimoya)
        }
        
        @objc func toggleDebug(_ notification: Notification) {
            guard let arView = arView else { return }
            guard let showDebug = notification.object as? Bool else { return }
            
            if showDebug {
                arView.debugOptions.insert(.showSceneUnderstanding)
                arView.debugOptions.insert(.showPhysics)
            } else {
                arView.debugOptions.remove(.showSceneUnderstanding)
                arView.debugOptions.remove(.showPhysics)
            }
        }
    }
}

extension Entity {
    func findFirstModelEntity() -> ModelEntity? {
        if let model = self as? ModelEntity {
            return model
        }
        for child in children {
            if let found = child.findFirstModelEntity() {
                return found
            }
        }
        return nil
    }
}

#Preview {
    ContentView()
}
