import SwiftUI
import SwiftData
import OfflineEngineKit

/// The app's composition root: the one place that decides which shared services the app runs with.
///
/// `MeetMindApp` builds it once and passes it down with `.environment(\.appEnvironment, …)`. Views read
/// their services from the environment instead of reaching for `.shared` singletons themselves. The
/// `.shared` accessors stay as thin defaults so tests and helpers that build services directly still work.
@MainActor
final class AppEnvironment {
    /// Runs transcription, speaker separation and minutes on the device.
    let pipeline: MeetingAnalysisPipeline
    /// Durable analysis job records (stage, failure, profiles).
    let jobs: AnalysisJobStore
    /// Installs, checks and removes the offline model files.
    let models: OfflineModelStore
    /// Saved minutes, people, decisions and shares for each meeting.
    let records: MeetingRecordStore
    /// Meetings just finished from the live recording page that should start processing by themselves.
    let autoStart: ProcessingAutoStart

    init(pipeline: MeetingAnalysisPipeline, jobs: AnalysisJobStore, models: OfflineModelStore,
         records: MeetingRecordStore, autoStart: ProcessingAutoStart) {
        self.pipeline = pipeline
        self.jobs = jobs
        self.models = models
        self.records = records
        self.autoStart = autoStart
    }

    /// The services the shipping app runs with.
    static let live = AppEnvironment(pipeline: .shared, jobs: .shared, models: .shared,
                                     records: .shared, autoStart: .shared)

    /// An analysis coordinator wired to this environment's pipeline, job, model and record stores.
    func analysisCoordinator(context: ModelContext) -> AnalysisCoordinator {
        AnalysisCoordinator(context: context, jobs: jobs, pipeline: pipeline, models: models,
                            records: records, reprocessor: pipeline)
    }
}

private struct AppEnvironmentKey: EnvironmentKey {
    /// Views outside the app's hierarchy (previews, rendered images) fall back to the live services.
    /// SwiftUI reads environment values on the main actor.
    static var defaultValue: AppEnvironment { MainActor.assumeIsolated { AppEnvironment.live } }
}

extension EnvironmentValues {
    /// The services `MeetMindApp` built for this window.
    var appEnvironment: AppEnvironment {
        get { self[AppEnvironmentKey.self] }
        set { self[AppEnvironmentKey.self] = newValue }
    }
}
