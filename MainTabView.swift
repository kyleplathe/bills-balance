//
//  MainTabView.swift
//  BillsAndBalance
//
//  Created on 11/8/25.
//

import SwiftUI

enum ScreenshotLaunch {
    static var scene: String? {
        #if DEBUG
        ProcessInfo.processInfo.environment["SCREENSHOT_SCENE"]
        #else
        nil
        #endif
    }

    /// Dedicated screenshot books live on a separate cloud account. Credentials
    /// come from the launch environment and are never stored in the app.
    static var cloudEmail: String? {
        #if DEBUG
        trimmedEnvironment("SCREENSHOT_CLOUD_EMAIL")
        #else
        nil
        #endif
    }

    static var cloudPassword: String? {
        #if DEBUG
        trimmedEnvironment("SCREENSHOT_CLOUD_PASSWORD")
        #else
        nil
        #endif
    }

    static var usesCloudSample: Bool {
        cloudEmail != nil && cloudPassword != nil
    }

    static var initialTab: Int {
        switch scene {
        case "balance", "activity", "account": return 1
        case "calendar": return 2
        default: return 0
        }
    }

    #if DEBUG
    private static func trimmedEnvironment(_ key: String) -> String? {
        let value = ProcessInfo.processInfo.environment[key]?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return value.isEmpty ? nil : value
    }
    #endif
}

struct MainTabView: View {
    @EnvironmentObject private var billViewModel: BillViewModel
    @EnvironmentObject private var appLockManager: AppLockManager
    @Environment(\.scenePhase) private var scenePhase
    @State private var selectedTab: Int = ScreenshotLaunch.initialTab
    @State private var selectedMonth: Date? = Date()

    var body: some View {
        tabContent
            .hideTopScrollEdgeEffect()
            .billDeletionErrorAlert(billViewModel)
            .onChange(of: scenePhase) { _, phase in
                if phase == .background {
                    appLockManager.lockIfNeeded()
                } else if phase == .active {
                    Task {
                        await CloudSyncService.shared.syncAutomatically(
                            context: PersistenceController.shared.container.viewContext
                        )
                    }
                }
            }
    }

    @ViewBuilder
    private var tabContent: some View {
        if #available(iOS 18.0, *) {
            TabView(selection: $selectedTab.animation(.smooth(duration: 0.32))) {
                Tab("Bills", systemImage: "list.bullet.circle", value: 0) {
                    BillListView()
                }
                Tab("Balance", systemImage: "creditcard", value: 1) {
                    BalanceView()
                }
                Tab("Calendar", systemImage: "calendar", value: 2) {
                    CalendarTabView(selectedMonth: $selectedMonth)
                }
            }
        } else {
            TabView(selection: $selectedTab.animation(.easeInOut(duration: 0.28))) {
                BillListView()
                    .tag(0)
                    .tabItem {
                        Label("Bills", systemImage: "list.bullet.circle")
                    }

                BalanceView()
                    .tag(1)
                    .tabItem {
                        Label("Balance", systemImage: "creditcard")
                    }

                CalendarTabView(selectedMonth: $selectedMonth)
                    .tag(2)
                    .tabItem {
                        Label("Calendar", systemImage: "calendar")
                    }
            }
        }
    }
}
