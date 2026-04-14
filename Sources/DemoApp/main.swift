//
//  main.swift
//  CodeReviewerPlugin
//
//  Created by Smriti on 12/04/26.
//

import Foundation

actor MetricsStore {
    var totalEvents = 0

    func record(_ value: Int) {
        totalEvents += value
    }
}

final class DemoViewModel {
    private let metrics = MetricsStore()
    private var cachedResults: [String] = []

    func runReviewSamples() {
        startLeakyTask()
        mutateCapturedState()
        validateActorIsolation()
        llmSuggestionBait()
    }

    private func startLeakyTask() {
        Task {
            self.cachedResults.append("background refresh")
            print("Strong self capture should be reviewed: \(self.cachedResults.count)")
        }
    }

    private func mutateCapturedState() {
        var retryCount = 0

        DispatchQueue.global().async {
            retryCount += 1
            print("Captured mutable retry count: \(retryCount)")
        }
    }

    private func validateActorIsolation() {
        Task {
            await self.metrics.record(1)
            let total = await self.metrics.totalEvents
            print("Safe actor access: \(total)")
        }

        /*
         Review-only sample: uncomment this block to see the actor-isolation checker
         flag missing `await` on actor member access. Swift will also reject it at compile time.

         Task.detached {
             self.cachedResults.append("detached access")
             self.metrics.record(1)
             print("Actor total: \(self.metrics.totalEvents)")
         }
         */
    }

    private func llmSuggestionBait() {
        let numbers = [1, 2, 3, 4]
        let mapped = numbers.map { value in
            return String(value)
        }

        if mapped.count > 0 {
            print("LLM suggestions can recommend cleaner style here: \(mapped.joined(separator: ","))")
        }
    }
}

let demo = DemoViewModel()
demo.runReviewSamples()
RunLoop.main.run(until: Date().addingTimeInterval(0.1))
