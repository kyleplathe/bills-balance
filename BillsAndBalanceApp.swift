import SwiftUI

@MainActor
final class AppBootstrap: ObservableObject {
    @Published private(set) var isReady = false

    let notificationManager = NotificationManager()
    let creditCardManager = CreditCardManager()
    let categoryManager = CategoryManager()
    let bitcoinPriceService = BitcoinPriceService.shared

    private(set) var billViewModel: BillViewModel!
    private(set) var accountViewModel: AccountViewModel!
    private(set) var paycheckViewModel: PaycheckViewModel!
    private(set) var reportsViewModel: ReportsViewModel!

    func prepareIfNeeded() async {
        guard !isReady else { return }

        await PersistenceController.waitForStores()

        let context = PersistenceController.shared.container.viewContext
        let accountVM = AccountViewModel(context: context)
        let paycheckVM = PaycheckViewModel(context: context, accountViewModel: accountVM)

        LedgerLocalMigration.bootstrap(
            context: context,
            cardNames: creditCardManager.cards,
            customCategories: categoryManager.customCategories
        )

        let billVM = BillViewModel(
            context: context,
            notificationManager: notificationManager,
            accountViewModel: accountVM,
            billRepository: nil,
            deferGenerationUntilSync: SupabaseConfig.isConfigured
        )
        CloudSyncService.shared.onDeletionsPulled = { [weak billVM] in
            billVM?.finishInitialDeletionSync()
        }

        accountViewModel = accountVM
        paycheckViewModel = paycheckVM
        billViewModel = billVM
        reportsViewModel = ReportsViewModel(
            context: context,
            bitcoinPriceService: bitcoinPriceService,
            creditCardManager: creditCardManager
        )
        isReady = true
    }
}

@main
struct BillsAndBalanceApp: App {
    let persistenceController = PersistenceController.shared
    @StateObject private var bootstrap = AppBootstrap()
    @StateObject private var onboardingManager = OnboardingManager.shared
    @StateObject private var appLockManager = AppLockManager.shared
    @State private var showSplash = true

    init() {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-UITestingSampleData") {
            UserDefaults.standard.set(true, forKey: "hasCompletedOnboarding")
            // Cloud screenshot launches pull a dedicated account instead of seeding locally.
            UserDefaults.standard.set(!ScreenshotLaunch.usesCloudSample, forKey: "shouldLoadSampleData")
        }
        #endif
    }

    var body: some Scene {
        WindowGroup {
            ZStack {
                if !onboardingManager.hasCompletedOnboarding {
                    if !showSplash {
                        OnboardingView()
                            .environmentObject(bootstrap.notificationManager)
                    }
                } else if bootstrap.isReady {
                    MainTabView()
                        .environment(\.managedObjectContext, persistenceController.container.viewContext)
                        .environmentObject(bootstrap.billViewModel)
                        .environmentObject(bootstrap.accountViewModel)
                        .environmentObject(bootstrap.paycheckViewModel)
                        .environmentObject(bootstrap.notificationManager)
                        .environmentObject(bootstrap.creditCardManager)
                        .environmentObject(bootstrap.categoryManager)
                        .environmentObject(bootstrap.bitcoinPriceService)
                        .environmentObject(bootstrap.reportsViewModel)
                        .environmentObject(ProjectionPreferences.shared)
                        .environmentObject(appLockManager)
                        .preferredColorScheme(nil)
                        .onAppear {
                            bootstrap.billViewModel.updateAppBadge()
                            SampleDataSeeder.seedIfNeeded(
                                accountViewModel: bootstrap.accountViewModel,
                                billViewModel: bootstrap.billViewModel,
                                paycheckViewModel: bootstrap.paycheckViewModel
                            )
                        }
                        .overlay {
                            if appLockManager.requireFaceID && !appLockManager.isUnlocked {
                                AppLockOverlay()
                                    .environmentObject(appLockManager)
                            }
                        }
                }

                if showSplash || (onboardingManager.hasCompletedOnboarding && !bootstrap.isReady) {
                    SplashScreenView()
                        .transition(.opacity)
                        .zIndex(1)
                }
            }
            .task {
                _ = ShakeDetection.install
                let started = ContinuousClock.now
                await bootstrap.prepareIfNeeded()
                await CloudSyncService.shared.prepareSession()
                CloudSyncService.shared.startObservingLocalSaves()
                let screenshotting = ProcessInfo.processInfo.arguments.contains("-UITestingSampleData")
                if ScreenshotLaunch.usesCloudSample {
                    await CloudSyncService.shared.pullScreenshotBooks(
                        context: persistenceController.container.viewContext
                    )
                }
                let minimum: Duration = screenshotting ? .zero : .milliseconds(900)
                let elapsed = started.duration(to: .now)
                if elapsed < minimum {
                    try? await Task.sleep(for: minimum - elapsed)
                }
                withAnimation(screenshotting ? nil : .easeOut(duration: 0.32)) {
                    showSplash = false
                }
                if !ScreenshotLaunch.usesCloudSample {
                    await CloudSyncService.shared.syncAutomatically(
                        context: persistenceController.container.viewContext
                    )
                }
                await CloudSyncService.shared.waitForActiveSync()
                // Offline or signed out: continue using the locally cached deletion markers.
                bootstrap.billViewModel?.finishInitialDeletionSync()
            }
        }
    }
}
