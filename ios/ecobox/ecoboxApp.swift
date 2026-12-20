//
//  ecoboxApp.swift
//  ecobox
//
//  Created by oriol gomez Sentis on 17/8/25.
//

import SwiftUI
import AVFoundation

@main
struct ecoboxApp: App {
    @StateObject private var importOverlay = ImportOverlayModel()
    @Environment(\.scenePhase) private var scenePhase

    init() {
        cleanupTempZips()
        // Here rather than in a view: the watch can launch the app in the background.
        WatchBridge.shared.start()
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(importOverlay)
                .task { configureAudioSession() }
                .task { importOverlay.startImportFromInboxAndAppGroup() }
                .onOpenURL { url in
                    // Show the in-app progress UI for open-in imports
                    importOverlay.startImport(urls: [url])
                }
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                importOverlay.startImportFromInboxAndAppGroup()
            }
        }
    }

    private func configureAudioSession() {
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, options: [])
            try AVAudioSession.sharedInstance().setActive(true)
        } catch {
            #if DEBUG
            print("Audio session error:", error.localizedDescription)
            #endif
        }
    }

    private func cleanupTempZips() {
        let fileManager = FileManager.default

        // Clean new temp location (system temp directory)
        let tempZipDirectory = fileManager.temporaryDirectory.appendingPathComponent("ecobox_zips", isDirectory: true)
        try? fileManager.removeItem(at: tempZipDirectory)

        // Clean old location (Documents/.temp_zips) for migration from previous versions
        if let documentsDirectory = fileManager.urls(for: .documentDirectory, in: .userDomainMask).first {
            let oldTempZipDirectory = documentsDirectory.appendingPathComponent(".temp_zips", isDirectory: true)
            try? fileManager.removeItem(at: oldTempZipDirectory)
        }
    }
}
