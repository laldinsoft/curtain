import AppKit
import CurtainCore
import Foundation
import XCTest
@testable import Curtain

/// The updater's order of operations, with the network, files and relaunch replaced by
/// stand-ins that can be held mid-way.
@MainActor
final class FakeBackend: UpdateBackend {
    var release: ReleaseInfo
    var holdFetch = false, holdPrepare = false, holdReverify = false
    private(set) var fetchHold: CheckedContinuation<Void, Never>?
    private(set) var prepareHold: CheckedContinuation<Void, Never>?
    private(set) var reverifyHold: CheckedContinuation<Void, Never>?
    /// `commits` counts swaps: the moment the installed app changes.
    var fetches = 0, prepares = 0, reverifies = 0, commits = 0, relaunches = 0
    var discards: [Bool] = []
    var commitError: Error?
    var reverifyError: Error?
    var prepareError: Error?
    /// Called at the swap and the relaunch, to record what the curtain was doing then.
    var onSwap: (() -> Void)?

    init(version: String = "0.4.0") {
        let json = """
        {"tag_name": "v\(version)", "assets": [
          {"name": "Curtain.dmg", "browser_download_url": "https://github.com/laldinsoft/curtain/releases/download/v\(version)/Curtain.dmg"},
          {"name": "Curtain.dmg.sha256", "browser_download_url": "https://github.com/laldinsoft/curtain/releases/download/v\(version)/Curtain.dmg.sha256"}]}
        """
        release = try! UpdateFeed.parse(Data(json.utf8))
    }

    func fetchRelease() async throws -> ReleaseInfo {
        fetches += 1
        if holdFetch { await withCheckedContinuation { fetchHold = $0 } }
        return release
    }

    func prepare(_ release: ReleaseInfo, current: AppVersion?) async throws -> UpdateInstaller.Staged {
        prepares += 1
        if holdPrepare { await withCheckedContinuation { prepareHold = $0 } }
        if let prepareError { throw prepareError }
        let u = URL(fileURLWithPath: "/nonexistent/staging/Curtain.app")
        let identity = UpdateInstaller.Identity(device: 1, inode: 1, bundleID: UpdateInstaller.bundleID, version: current?.description,
                                                build: nil, content: nil)
        return UpdateInstaller.Staged(version: release.version, app: u, folder: u.deletingLastPathComponent(),
                                      target: .init(url: URL(fileURLWithPath: "/nonexistent/Curtain.app"), identity: identity),
                                      identity: nil, current: current)
    }

    func reverify(_ staged: UpdateInstaller.Staged) async throws {
        reverifies += 1
        if holdReverify { await withCheckedContinuation { reverifyHold = $0 } }
        if let reverifyError { throw reverifyError }
    }

    func swap(_ staged: UpdateInstaller.Staged) throws {
        commits += 1
        onSwap?()
        if let commitError { throw commitError }
    }

    func discard(_ staged: UpdateInstaller.Staged, committed: Bool) { discards.append(committed) }
    func checkReplaceable() throws {}
    func relaunch() { relaunches += 1 }

    func resumeFetch() { let c = fetchHold; fetchHold = nil; c?.resume() }
    func resumePrepare() { let c = prepareHold; prepareHold = nil; c?.resume() }
    func resumeReverify() { let c = reverifyHold; reverifyHold = nil; c?.resume() }
}

@MainActor
final class FakePrompts: UpdatePrompts {
    var accepts = true
    /// Keep an offer on screen until `answer` or `dismissAll`.
    var holdOffer = false
    var informed: [String] = []
    var offers = 0
    private(set) var offerHold: CheckedContinuation<Bool, Never>?

    func inform(_ title: String, _ text: String) { informed.append(title) }
    func offer(_ release: ReleaseInfo, current: AppVersion?) async -> Bool {
        offers += 1
        if holdOffer { return await withCheckedContinuation { offerHold = $0 } }
        return accepts
    }
    func dismissAll() { answer(false) }
    func answer(_ yes: Bool) { let c = offerHold; offerHold = nil; c?.resume(returning: yes) }
}

/// The curtain as the updater sees it: a phase, a close on its way, and how long it has been open.
@MainActor
final class FakeCurtain {
    var machine = CurtainMachine()
    var closePending = false
    var openSince: TimeInterval = 0
    var now: TimeInterval = 1000

    var canAct: Bool { UpdateTiming.mayAct(phase: machine.phase, closePending: closePending) }
    var isQuiet: Bool { UpdateTiming.isQuiet(phase: machine.phase, closePending: closePending, openSince: openSince, now: now) }

    func close() { _ = machine.handle(.closeRequested); _ = machine.handle(.fadeFinished) }
    /// Esc, and the fade back in; the clock starts again.
    func open() { _ = machine.handle(.wakeRequested); _ = machine.handle(.fadeFinished); openSince = now }
    func wait(_ seconds: TimeInterval) { now += seconds }
}

@MainActor
final class UpdaterTests: XCTestCase {
    private let suite = "com.laldinsoft.curtain.tests.updater"
    private var backend: FakeBackend!
    private var prompts: FakePrompts!
    private var curtain: FakeCurtain!
    private var autoInstall = true

    override func setUp() async throws {
        UserDefaults(suiteName: suite)!.removePersistentDomain(forName: suite)
        backend = FakeBackend()
        prompts = FakePrompts()
        curtain = FakeCurtain()
        autoInstall = true
    }

    override func tearDown() async throws { UserDefaults(suiteName: suite)!.removePersistentDomain(forName: suite) }

    private func makeUpdater() -> Updater {
        Updater(backend: backend, prompts: prompts, current: AppVersion("0.3.0"), defaults: UserDefaults(suiteName: suite)!,
                autoCheck: { true }, autoInstall: { [unowned self] in self.autoInstall },
                canAct: { [unowned self] in self.curtain.canAct }, isQuiet: { [unowned self] in self.curtain.isQuiet })
    }

    /// Lets suspended tasks run until `condition` holds.
    private func until(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async {
        for _ in 0..<1000 where !condition() { await Task.yield() }
        XCTAssertTrue(condition(), "timed out", file: file, line: line)
    }

    // MARK: The curtain

    func testNothingVisibleHappensWhileTheCurtainIsClosed() async {
        curtain.close()
        let u = makeUpdater()
        await u.check(userInitiated: false)
        XCTAssertEqual(backend.prepares, 1, "downloading and verifying behind the curtain changes nothing on screen")
        XCTAssertNotNil(u.staged)
        XCTAssertEqual(backend.reverifies, 0, "a closed curtain costs no verification")
        XCTAssertEqual(backend.commits, 0)
        XCTAssertEqual(backend.relaunches, 0)
        XCTAssertEqual(prompts.offers, 0)
        XCTAssertEqual(prompts.informed, [])

        for _ in 0..<5 { curtain.wait(60); await u.tick() }
        XCTAssertEqual(backend.commits, 0, "still closed after five minutes")

        curtain.open()
        curtain.wait(30)
        await u.tick()
        XCTAssertEqual(backend.commits, 0, "open, but only for 30 seconds")
        curtain.wait(30)
        await u.tick()
        XCTAssertEqual(backend.commits, 1)
        XCTAssertEqual(backend.relaunches, 1)
        XCTAssertEqual(backend.discards, [true])
    }

    func testNoInstallWhileClosingOrOpening() async {
        let u = makeUpdater()
        curtain.wait(120)
        _ = curtain.machine.handle(.closeRequested)  // fading to black
        await u.check(userInitiated: false)
        XCTAssertEqual(backend.commits, 0)
        _ = curtain.machine.handle(.fadeFinished)
        _ = curtain.machine.handle(.wakeRequested)   // Esc: fading back in
        XCTAssertEqual(curtain.machine.phase, .opening)
        curtain.wait(120)
        await u.tick()
        XCTAssertEqual(backend.commits, 0, "opening is not open")
        _ = curtain.machine.handle(.fadeFinished)
        curtain.openSince = curtain.now
        curtain.wait(60)
        await u.tick()
        XCTAssertEqual(backend.commits, 1)
    }

    func testNoInstallWhileACloseIsOnItsWay() async {
        let u = makeUpdater()
        curtain.wait(120)
        curtain.closePending = true  // Close Curtain chosen; the menu is still fading
        await u.check(userInitiated: false)
        XCTAssertEqual(backend.commits, 0)
        await u.installPending()
        XCTAssertEqual(backend.commits, 0, "not even by the user's click")
        curtain.closePending = false
        await u.tick()
        XCTAssertEqual(backend.commits, 1)
    }

    /// The brief: if the curtain closes during a download, hold the install.
    func testClosingDuringAManualDownloadHoldsTheInstallUntilItIsOpenAgain() async {
        autoInstall = false
        let u = makeUpdater()
        await u.check(userInitiated: false)
        XCTAssertNotNil(u.pending)
        backend.holdPrepare = true
        let install = Task { await u.installPending() }
        await until { backend.prepareHold != nil }
        curtain.close()  // ⌃⌥C while downloading
        backend.resumePrepare()
        await install.value
        XCTAssertNotNil(u.staged)
        XCTAssertTrue(u.approved, "the click still stands")
        XCTAssertEqual(backend.commits, 0)
        XCTAssertEqual(backend.relaunches, 0)
        XCTAssertEqual(u.state, .ready(AppVersion("0.4.0")!))

        curtain.wait(3600)
        await u.tick()
        XCTAssertEqual(backend.commits, 0, "closed")
        curtain.open()
        await u.tick()
        XCTAssertEqual(backend.commits, 0, "just opened")
        curtain.wait(60)
        await u.tick()
        XCTAssertEqual(backend.commits, 1, "the user's go-ahead, with automatic installs off")
        XCTAssertEqual(backend.relaunches, 1)
    }

    /// The curtain closes while the staged app is checked again (`spctl` can take a second):
    /// the final go-ahead comes after that check, so nothing is swapped.
    func testClosingDuringCommitTimeVerificationKeepsItStaged() async {
        autoInstall = false
        let v = makeUpdater()
        await v.check(userInitiated: false)
        backend.holdReverify = true
        let click = Task { await v.installPending() }
        await until { backend.reverifyHold != nil }
        curtain.close()
        backend.resumeReverify()
        await click.value
        XCTAssertEqual(backend.reverifies, 1)
        XCTAssertEqual(backend.commits, 0, "no swap once the curtain is closing")
        XCTAssertEqual(backend.relaunches, 0)
        XCTAssertNotNil(v.staged)
        XCTAssertFalse(v.busy)

        backend.holdReverify = false
        curtain.open()
        curtain.wait(60)
        await v.tick()
        XCTAssertEqual(backend.reverifies, 2, "verified again before the later swap")
        XCTAssertEqual(backend.commits, 1)
    }

    /// The swap and the relaunch happen only with the curtain open: quitting then changes nothing
    /// on screen, and the restore record was already used and deleted when it opened.
    func testTheSwapOnlyEverSeesAnOpenCurtain() async {
        var phases: [CurtainPhase] = []
        backend.onSwap = { [unowned self] in phases.append(curtain.machine.phase) }
        let u = makeUpdater()
        curtain.close()
        await u.check(userInitiated: false)
        // Closed for 50 s, then open for 25, 50, 75 s at the ticks, closed again, and so on.
        for step in 0..<20 {
            if step % 5 == 2 { curtain.open() } else if step % 5 == 0, curtain.machine.phase == .open { curtain.close() }
            curtain.wait(25)
            await u.tick()
            if step < 4 { XCTAssertEqual(backend.commits, 0, "step \(step)") }
        }
        XCTAssertEqual(phases, [.open])
        XCTAssertEqual(backend.relaunches, 1)
    }

    func testAManualCheckWhileClosedShowsNoWindow() async {
        let u = makeUpdater()
        curtain.close()
        autoInstall = false
        await u.check(userInitiated: true)
        XCTAssertEqual(prompts.offers, 0)
        XCTAssertEqual(prompts.informed, [])
        XCTAssertEqual(u.state, .available(AppVersion("0.4.0")!), "the menu's status line says it instead")

        // A failure while closed is not shown either.
        backend = FakeBackend()
        backend.prepareError = UpdateInstaller.Failure.checksumMismatch
        let v = makeUpdater()
        await v.check(userInitiated: false)
        await v.installPending()
        XCTAssertEqual(prompts.informed, [])
        if case .failed = v.state {} else { XCTFail("\(v.state)") }
    }

    func testClosingTheCurtainDismissesAnOffer() async {
        autoInstall = false
        prompts.holdOffer = true
        let u = makeUpdater()
        let check = Task { await u.check(userInitiated: true) }
        await until { prompts.offerHold != nil }
        XCTAssertTrue(u.busy, "the offer holds the updater")
        await u.tick()
        XCTAssertEqual(backend.prepares, 0, "no automatic install behind an open offer")
        curtain.close()
        prompts.dismissAll()  // what the app does as the curtain starts to close
        await check.value
        XCTAssertEqual(backend.prepares, 0, "dismissed is Not Now")
        XCTAssertEqual(backend.relaunches, 0)
        XCTAssertFalse(u.busy)
        XCTAssertEqual(u.state, .available(AppVersion("0.4.0")!))
    }

    // MARK: One operation at a time

    func testInstallIsRefusedWhileACheckIsRunning() async {
        autoInstall = false
        let u = makeUpdater()
        await u.check(userInitiated: false)
        XCTAssertNotNil(u.pending)

        backend.holdFetch = true
        let check = Task { await u.check(userInitiated: false) }
        await until { backend.fetchHold != nil }
        XCTAssertTrue(u.busy)
        await u.installPending()
        await u.installPending()
        XCTAssertEqual(backend.prepares, 0, "no install starts while the check owns the updater")
        backend.resumeFetch()
        await check.value
        XCTAssertEqual(backend.prepares, 0)
        XCTAssertEqual(backend.relaunches, 0)
        XCTAssertEqual(u.state, .available(AppVersion("0.4.0")!))
        XCTAssertFalse(u.busy)
    }

    func testAStaleCheckCannotOverwriteAnInstall() async {
        autoInstall = false
        let u = makeUpdater()
        await u.check(userInitiated: false)
        backend.holdPrepare = true
        let install = Task { await u.installPending() }
        await until { backend.prepareHold != nil }
        XCTAssertEqual(u.state, .downloading(AppVersion("0.4.0")!))
        await u.check(userInitiated: false)
        await u.installPending()
        XCTAssertEqual(backend.fetches, 1, "the check was refused, not run")
        XCTAssertEqual(backend.prepares, 1, "one install")
        backend.resumePrepare()
        await install.value
        XCTAssertEqual(backend.commits, 1)
        XCTAssertEqual(backend.relaunches, 1, "exactly one relaunch")
    }

    func testAManualCheckDuringAnInstallSaysSo() async {
        autoInstall = false
        let u = makeUpdater()
        await u.check(userInitiated: false)
        backend.holdPrepare = true
        let install = Task { await u.installPending() }
        await until { backend.prepareHold != nil }
        await u.check(userInitiated: true)
        XCTAssertEqual(prompts.informed, ["An update check or install is already running."])
        backend.resumePrepare()
        await install.value
    }

    // MARK: The rest of Trading Clock's rules

    func testSwitchingAutomaticInstallsOffMidDownloadKeepsItStaged() async {
        curtain.wait(120)
        let u = makeUpdater()
        backend.holdPrepare = true
        let check = Task { await u.check(userInitiated: false) }
        await until { backend.prepareHold != nil }
        autoInstall = false
        backend.resumePrepare()
        await check.value
        await u.tick()
        XCTAssertEqual(backend.relaunches, 0)
        XCTAssertNotNil(u.staged)
        // The menu's "Install … and Relaunch" is the user's own go-ahead.
        await u.installPending()
        XCTAssertEqual(backend.commits, 1)
        XCTAssertEqual(backend.relaunches, 1)
    }

    func testAQuietAutomaticInstallGoesStraightIn() async {
        curtain.wait(120)
        let u = makeUpdater()
        await u.check(userInitiated: false)
        XCTAssertEqual(backend.prepares, 1)
        XCTAssertEqual(backend.commits, 1)
        XCTAssertEqual(backend.relaunches, 1)
        XCTAssertEqual(prompts.offers, 0, "automatic installs don't ask")
    }

    func testAManualInstallNeedsOnlyAnOpenCurtain() async {
        autoInstall = false
        let u = makeUpdater()  // opened a moment ago: not quiet, but the user is asking
        await u.check(userInitiated: true)
        XCTAssertEqual(prompts.offers, 1)
        XCTAssertEqual(backend.commits, 1)
        XCTAssertEqual(backend.relaunches, 1)
    }

    func testNotNowLeavesItInTheMenu() async {
        autoInstall = false
        prompts.accepts = false
        let u = makeUpdater()
        await u.check(userInitiated: true)
        XCTAssertEqual(backend.prepares, 0)
        XCTAssertEqual(u.pending?.version, AppVersion("0.4.0"))
        XCTAssertEqual(u.statusText.hasPrefix("Version 0.4.0 is available"), true)
    }

    func testUpToDateSaysSo() async {
        backend = FakeBackend(version: "0.3.0")
        let u = makeUpdater()
        await u.check(userInitiated: true)
        XCTAssertEqual(prompts.informed, ["Curtain is up to date."])
        XCTAssertEqual(backend.prepares, 0)
    }

    func testAFailedReverificationDropsTheStagedUpdate() async {
        curtain.wait(120)
        backend.reverifyError = UpdateInstaller.Failure.untrustedApp("changed")
        let u = makeUpdater()
        await u.check(userInitiated: false)
        XCTAssertEqual(backend.commits, 0)
        XCTAssertEqual(backend.discards, [false])
        XCTAssertNil(u.staged)
        if case .failed = u.state {} else { XCTFail("\(u.state)") }
    }

    func testAFailedCommitKeepsThisCopyAndDropsStaging() async {
        backend.commitError = UpdateInstaller.Failure.swapUnsupported("/Applications")
        autoInstall = false
        let u = makeUpdater()
        await u.check(userInitiated: true)
        XCTAssertEqual(backend.relaunches, 0)
        XCTAssertEqual(backend.discards, [false])
        XCTAssertNil(u.staged)
        XCTAssertEqual(prompts.informed, ["The update wasn't installed."])
        if case .failed = u.state {} else { XCTFail("\(u.state)") }
    }

    func testAFailingFeedIsNotRetriedEveryMinute() async {
        struct Down: Error {}
        final class Failing: UpdateBackend {
            var fetches = 0
            func fetchRelease() async throws -> ReleaseInfo { fetches += 1; throw Down() }
            func prepare(_ release: ReleaseInfo, current: AppVersion?) async throws -> UpdateInstaller.Staged { throw Down() }
            func reverify(_ staged: UpdateInstaller.Staged) async throws {}
            func swap(_ staged: UpdateInstaller.Staged) throws {}
            func discard(_ staged: UpdateInstaller.Staged, committed: Bool) {}
            func checkReplaceable() throws {}
            func relaunch() {}
        }
        let failing = Failing()
        let u = Updater(backend: failing, prompts: prompts, current: AppVersion("0.3.0"), defaults: UserDefaults(suiteName: suite)!,
                        autoCheck: { true }, autoInstall: { true }, canAct: { true }, isQuiet: { true })
        await u.tick()
        await u.tick()
        await u.tick()
        XCTAssertEqual(failing.fetches, 1)
    }
}

/// The update windows, built but never put on screen.
@MainActor
final class AlertPromptsTests: XCTestCase {
    private var prompts: AlertPrompts!
    private var presented: [NSWindow] = []

    override func setUp() async throws {
        _ = NSApplication.shared
        prompts = AlertPrompts()
        presented = []
        prompts.present = { [unowned self] in presented.append($0) }
    }

    private var release: ReleaseInfo { FakeBackend().release }

    private func button(_ title: String, in window: NSWindow) -> NSButton? {
        func find(_ view: NSView) -> NSButton? {
            if let b = view as? NSButton, b.title == title { return b }
            for sub in view.subviews { if let b = find(sub) { return b } }
            return nil
        }
        return window.contentView.flatMap(find)
    }

    private func until(_ condition: () -> Bool) async {
        for _ in 0..<1000 where !condition() { await Task.yield() }
        XCTAssertTrue(condition(), "timed out")
    }

    func testInstallButtonAnswersYes() async throws {
        let answer = Task { await prompts.offer(release, current: AppVersion("0.3.0")) }
        await until { presented.count == 1 }
        XCTAssertFalse(presented[0].isVisible, "the test never shows it")
        let install = try XCTUnwrap(button("Install and Relaunch", in: presented[0]))
        install.performClick(nil)
        let yes = await answer.value
        XCTAssertTrue(yes)
        XCTAssertTrue(prompts.windows.isEmpty)
    }

    func testNotNowAnswersNo() async throws {
        let answer = Task { await prompts.offer(release, current: AppVersion("0.3.0")) }
        await until { presented.count == 1 }
        try XCTUnwrap(button("Not Now", in: presented[0])).performClick(nil)
        let yes = await answer.value
        XCTAssertFalse(yes)
    }

    /// What happens as the curtain starts to close: every update window goes, and an offer is "Not Now".
    func testDismissAllClosesEveryWindowAndAnswersNo() async {
        prompts.inform("Curtain is up to date.", "x")
        let answer = Task { await prompts.offer(release, current: AppVersion("0.3.0")) }
        await until { presented.count == 2 }
        XCTAssertEqual(prompts.windows.count, 2)
        prompts.dismissAll()
        let yes = await answer.value
        XCTAssertFalse(yes)
        XCTAssertTrue(prompts.windows.isEmpty)
    }

    func testANewerMessageReplacesAnOlderOne() {
        prompts.inform("One", "x")
        prompts.inform("Two", "y")
        XCTAssertEqual(prompts.windows.count, 1)
    }
}
