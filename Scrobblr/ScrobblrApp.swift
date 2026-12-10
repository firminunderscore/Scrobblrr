//
//  ScrobblrApp.swift
//  Scroblrr
//
//  Created by Renan Martins on 11/2/26.
//

import AppIntents
import SwiftUI
import SwiftData
import Sentry

@main struct MyApp: App {
    @State private var manager: ScrobblerManager
    @State private var model: MediaModel
    @State private var webAuth = WebAuthCoordinator()
    #if os(macOS)
    @AppStorage("menuBarShowArtist") private var menuBarShowArtist = true
    @AppStorage("menuBarDisplay") private var menuBarDisplay = MenuBarDisplay.icon
    @State private var menuBar = MenuBarController()
    @Environment(\.openSettings) private var openSettings
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var updater = SparkleUpdater()
    @Environment(\.openWindow) private var openWindow
    #endif

    #if !os(macOS)
    @Environment(\.scenePhase) private var scenePhase
    #endif
    private let modelContainer: ModelContainer
    private let settings: Settings

    init() {
        SentrySDK.start { options in
            options.dsn = "https://dcb7bad1545563d59006da73925fa1d9@o1160503.ingest.us.sentry.io/4511828284276736"
            options.tracesSampleRate = 0
            options.enableLogs = true
            // no showing third-party requests in sentry
            options.failedRequestTargets = ["musicorum.cloud"]
        }
        SentrySDK.logger.info("App launched")

        let container: ModelContainer
        do {
            container = try AppModelContainer.make()
        } catch {
            fatalError("Failed to create ModelContainer: \(error)")
        }

        Correction.seedDefaultsIfNeeded(in: container.mainContext)
        CachedArtist.dedupe(in: container.mainContext)

        let settings = Settings.shared(in: container.mainContext)
        let manager = ScrobblerManager(modelContainer: container, settings: settings, services: TestPlayback.isEnabled ? [] : nil)
        if !TestPlayback.isEnabled {
            manager.onLastFMChange = WidgetSync.update
            manager.onLovedChange = WidgetSync.setLoved
            AppDependencyManager.shared.add(dependency: manager as any TrackLoving)
            AppDependencyManager.shared.add(dependency: manager)
            WidgetSync.update(username: manager.lastFM.username)
            manager.queue.watchNetwork()
        }
        #if DEBUG
        if TestPlayback.isEnabled { Task { await TestPlayback.run(on: manager) } }
        #endif

        modelContainer = container
        self.settings = settings

        _manager = State(initialValue: manager)
        _model = State(initialValue: MediaModel(manager: manager, settings: settings, modelContainer: container))
    }

    var body: some Scene {
        #if os(macOS)
        Window("Scrobblrr", id: idOfMainWindow) {
            RootView(manager: manager, settings: settings, updater: updater)
                .toolbar {
                    SettingsLink { Label("Settings…", systemImage: "gearshape") }
                }
        }
        .defaultLaunchBehavior(menuBarDisplay == .hidden ? .presented : .suppressed)
        .onChange(of: menuBarPresentation, initial: true) {
            appDelegate.openMainWindow = showMainWindow
            menuBar.update(menuBarPresentation) {
                NSHostingMenu(rootView: StatusMenu(
                    manager: manager, settings: settings, updater: updater, webAuth: webAuth,
                    showMainWindow: showMainWindow, showSettings: {
                        openSettings()
                        NSApp.activate(ignoringOtherApps: true)
                    }
                ))
            }
        }
        .modelContainer(modelContainer)
        #else
        WindowGroup(id: "main") {
            RootView(manager: manager, settings: settings, model: model)
                .task { if !TestPlayback.isEnabled { await model.start() } }
                // reloads from the foreground skip the widget budget, which background reloads use up
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active, !TestPlayback.isEnabled { WidgetSync.update(username: manager.lastFM.username) }
                }
        }
        .modelContainer(modelContainer)
        #endif

        #if os(macOS)
        SwiftUI.Settings {
            SettingsView(settings: settings, scrobbler: manager.lastFM, updater: updater, onSignOut: { manager.signOut() })
                .modelContainer(modelContainer)
        }
        #endif
    }

    #if os(macOS)
    private let idOfMainWindow = "main"

    private func showMainWindow() {
        openWindow(id: idOfMainWindow)
        NSApp.activate(ignoringOtherApps: true)
    }

    private var menuBarPresentation: MenuBarPresentation {
        switch menuBarDisplay {
        case .hidden: return .hidden
        case .nowPlaying:
            if let track = manager.displayInfo {
                return .track(title: track.title, artist: menuBarShowArtist ? track.artist : "", artwork: manager.displayCoverURL)
            }
            return .icon(hasTrack: false)
        case .titleOnly:
            if let track = manager.displayInfo { return .titleOnly(track.title) }
            return .icon(hasTrack: false)
        case .icon: return .icon(hasTrack: manager.displayInfo != nil)
        }
    }
    #endif
}

#if os(macOS)
private struct StatusMenu: View {
    let manager: ScrobblerManager
    let settings: Settings
    let updater: SparkleUpdater
    let webAuth: WebAuthCoordinator
    let showMainWindow: () -> Void
    let showSettings: () -> Void

    var body: some View {
        let scrobbler = manager.lastFM
        if scrobbler.isAuthenticated {
            Text("Signed in as \(scrobbler.username ?? "—")")
        } else {
            Button("Sign In to Last.fm…") {
                Task { await webAuth.signIn(scrobbler) }
            }
        }
        Divider()

        if settings.showNowPlayingInMenu {
            if let device = manager.displayDeviceName {
                Text("\(manager.displayInfo?.displayName ?? "No playback detected") · \(manager.displayInfo?.isPlaying == false ? "Paused on \(device)" : device)")
            } else {
                Text(manager.displayInfo?.displayName ?? "No playback detected")
            }
            if settings.discordPresenceEnabled {
                discordStatusLabel
            }
            Divider()
        }

        if manager.queue.pendingCount > 0 || !manager.queue.pendingLoves.isEmpty {
            Text(PendingScrobblesBanner.title(for: manager.queue))
            if manager.queue.isFailing { Text("Can't reach Last.fm, retrying") }
            Button("Retry Now", systemImage: "arrow.clockwise") { manager.queue.retryNow() }
            Divider()
        }

        if scrobbler.isAuthenticated, let track = manager.displayInfo {
            let loved = manager.isLoved(track)
            Button(loved ? "Unlove This Track" : "Love This Track", systemImage: loved ? "heart.slash" : "heart") {
                Task { try? await manager.setLoved(!loved, artist: track.artist, track: track.title) }
            }
            Divider()
        }

        Button("Open Scrobblrr") {
            showMainWindow()
        }

        Button("Check for Updates…") {
            updater.checkForUpdates()
        }
        .disabled(!updater.canCheckForUpdates)

        Button("Settings…", action: showSettings)
        Button("Quit") {
            NSApplication.shared.terminate(nil)
        }
    }

    @ViewBuilder
    private var discordStatusLabel: some View {
        switch manager.discordPresence.status {
        case .disabled:
            Label("Discord integration disabled", systemImage: "circle")
        case .connecting:
            Label("Connecting to Discord...", systemImage: "circle.dotted")
        case .connected:
            Label("Broadcasting to Discord", systemImage: "checkmark.circle.fill")
        case .error(let message):
            Label("Discord: \(message)", systemImage: "exclamationmark.circle.fill")
        }
    }
}

private final class AppDelegate: NSObject, NSApplicationDelegate {
    var openMainWindow: (() -> Void)?

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openMainWindow?()
        return false
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }
}
#endif
