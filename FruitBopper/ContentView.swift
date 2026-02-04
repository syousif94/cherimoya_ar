//
//  ContentView.swift
//  FruitBopper
//
//  Created by Sammy Yousif on 1/26/26.
//

import SwiftUI
import RealityKit
import ARKit

struct ContentView: View {
    @State private var showDebug = true
    
    var body: some View {
        ARViewContainer()
            .edgesIgnoringSafeArea(.all)
            .overlay(alignment: .topTrailing) {
                Toggle(isOn: $showDebug) {
                    Text("Debug")
                        .font(.caption)
                        .foregroundColor(.white)
                }
                .toggleStyle(.button)
                .tint(showDebug ? .blue : .gray)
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
    
    func makeUIView(context: Context) -> ARView {
        let arView = ARView(frame: .zero)
        
        // Configure AR session for LiDAR mesh scanning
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
        
        // Debug visualization: show LiDAR mesh as wireframe
        arView.debugOptions.insert(.showSceneUnderstanding)
        // Debug visualization: show physics collision shapes
        arView.debugOptions.insert(.showPhysics)
        
        // Add coaching overlay to guide user to find surfaces
        let coachingOverlay = ARCoachingOverlayView()
        coachingOverlay.session = arView.session
        coachingOverlay.goal = .horizontalPlane
        coachingOverlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        arView.addSubview(coachingOverlay)
        
        // Store arView in coordinator for spawning
        context.coordinator.arView = arView
        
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
    
    func updateUIView(_ uiView: ARView, context: Context) {}
    
    func makeCoordinator() -> Coordinator {
        Coordinator()
    }
    
    class Coordinator: NSObject {
        weak var arView: ARView?
        var cherimoyaEntity: ModelEntity?
        var sceneAnchor: AnchorEntity?
        
        override init() {
            super.init()
            loadCherimoyaModel()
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
            
            // Get the camera transform to spawn in front of user
            let cameraTransform = arView.cameraTransform
            
            // Spawn 0.5m in front of camera and 0.3m above
            var spawnPosition = cameraTransform.translation
            let forward = cameraTransform.matrix.columns.2
            spawnPosition.x -= forward.x * 1.5
            spawnPosition.y += 0.3
            spawnPosition.z -= forward.z * 0.5
            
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
