//
//  BlockingTask.swift
//  Aidoku
//
//  Created by Skitty on 5/8/25.
//

import Foundation

final class BlockingTask<T>: @unchecked Sendable {
    private let group = DispatchGroup()
    private var result: T?

    init(block: @escaping @Sendable () async -> T) {
        group.enter()
        Task {
            result = await block()
            group.leave()
        }
    }

    func get() -> T {
        group.wait()
        return result!
    }
}

final class BlockingThrowingTask<T>: @unchecked Sendable {
    private let group = DispatchGroup()
    private var result: T?
    private var error: Error?

    init(block: @escaping @Sendable () async throws -> T) {
        group.enter()
        Task {
            do {
                result = try await block()
            } catch {
                self.error = error
            }
            group.leave()
        }
    }

    func get() throws -> T {
        group.wait()
        if let error {
            throw error
        }
        return result!
    }
}
