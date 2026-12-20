//
//  StreamController.swift
//  FiPlayer
//

import Foundation

@MainActor
final class StreamController: ObservableObject {
    @Published var isPresented = false
    @Published var urlText = ""
    @Published private(set) var isInspecting = false
    @Published private(set) var inspection: StreamInspection?
    @Published private(set) var errorMessage: String?

    private let resolver: StreamResolver
    private var inspectionTask: Task<Void, Never>?

    init(resolver: StreamResolver = StreamResolver()) {
        self.resolver = resolver
    }

    func present() {
        errorMessage = nil
        isPresented = true
    }

    func inspect() {
        inspectionTask?.cancel()
        inspection = nil
        errorMessage = nil
        isInspecting = true
        inspectionTask = Task {
            do {
                inspection = try await resolver.inspect(urlText)
            } catch is CancellationError {
                return
            } catch {
                errorMessage = error.localizedDescription
            }
            isInspecting = false
        }
    }

    func dismiss() {
        inspectionTask?.cancel()
        isInspecting = false
        isPresented = false
    }
}
