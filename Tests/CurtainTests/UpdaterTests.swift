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

    /// Thrown by every fetch while set: the feed is down.
    var fetchError: Error?

    func fetchRelease() async throws -> ReleaseInfo {
        fetches += 1
        if holdFetch { await withCheckedContinuation { fetchHold = $0 } }
        if let fetchError { throw fetchError }
        return release
    }

    func prepare(_ release: ReleaseInfo, current: AppVersion?) async throws -> UpdateInstaller.Staged {
        prepares += 1
        if holdPrepare { await withCheckedContinuation { prepareHold = $0 } }
        if let prepareError { throw prepareError }
        let u = URL(fileURLWithPath: "/nonexistent/staging/Curtain.app")
        let target = UpdateInstaller.Target(url: URL(fileURLWithPath: "/nonexistent/Curtain.app"), device: 1, inode: 1,
                                            version: current ?? AppVersion("0.0.1")!)
        return UpdateInstaller.Staged(version: release.version, app: u, folder: u.deletingLastPathComponent(),
                                      target: target, current: current)
    }

    static let verified = UpdateInstaller.Verified(device: 1, inode: 2)

    func reverify(_ staged: UpdateInstaller.Staged) async throws -> UpdateInstaller.Verified {
        reverifies += 1
        if holdReverify { await withCheckedContinuation { reverifyHold = $0 } }
        if let reverifyError { throw reverifyError }
        return Self.verified
    }

    func swap(_ staged: UpdateInstaller.Staged, verified: UpdateInstaller.Verified) throws {
        XCTAssertEqual(verified, Self.verified, "the swap gets what the check returned")
        commits += 1
        onSwap?()
        if let commitError { throw commitError }
    }

    /// What the next committed discard reports (the Trash refusing, for one test).
    var cleanup: UpdateInstaller.Cleanup = .trashed(nil)
    func discard(_ staged: UpdateInstaller.Staged, committed: Bool) -> UpdateInstaller.Cleanup {
        discards.append(committed)
        return committed ? cleanup : .removed
    }
    func checkReplaceable() throws {}
    /// False stands for a relaunch helper that couldn't start.
    var relaunchWorks = true
    func relaunch() -> Bool { relaunches += 1; return relaunchWorks }
    /// What the feed says from now on.
    func publish(_ version: String) { release = FakeBackend(version: version).release }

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
    private(set) var offerHold: CheckedContinuation<OfferAnswer, Never>?

    func inform(_ title: String, _ text: String) { informed.append(title) }
    func offer(_ release: ReleaseInfo, current: AppVersion?) async -> OfferAnswer {
        offers += 1
        if holdOffer { return await withCheckedContinuation { offerHold = $0 } }
        return accepts ? .install : .later
    }
    func dismissAll() { answer(.dismissed) }
    func answer(_ a: OfferAnswer) { let c = offerHold; offerHold = nil; c?.resume(returning: a) }
}

/// The curtain as the updater sees it: a phase, a close on its way, and how long it has been open.
@MainActor
final class FakeCurtain {
    private(set) var machine = CurtainMachine()
    var closePending = false
    var openSince: TimeInterval = 0
    var now: TimeInterval = 1000
    /// As the app counts them: each time the curtain starts to close.
    private(set) var closes = 0
    var restoreRecordExists = false

    var canAct: Bool { UpdateTiming.mayAct(phase: machine.phase, closePending: closePending) }
    var isQuiet: Bool {
        UpdateTiming.isQuiet(phase: machine.phase, closePending: closePending, openSince: openSince, now: now)
    }

    /// One event, with the app's bookkeeping: a close counts; finishing opening restarts the minute.
    func handle(_ event: CurtainEvent) {
        let before = machine.phase
        _ = machine.handle(event)
        if machine.phase == .closing, before != .closing { closes += 1 }
        if machine.phase == .open, before != .open { openSince = now }
    }
    func close() { handle(.closeRequested); handle(.fadeFinished) }
    /// Esc, and the fade back in; the clock starts again.
    func open() { handle(.wakeRequested); handle(.fadeFinished) }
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
        let u = Updater(backend: backend, prompts: prompts, current: AppVersion("0.3.0"), defaults: UserDefaults(suiteName: suite)!,
                        autoCheck: { true }, autoInstall: { [unowned self] in self.autoInstall },
                        canAct: { [unowned self] in self.curtain.canAct }, isQuiet: { [unowned self] in self.curtain.isQuiet },
                        closeCount: { [unowned self] in self.curtain.closes })
        u.restoreRecordPresent = { [unowned self] in self.curtain.restoreRecordExists }
        return u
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
        curtain.handle(.closeRequested)  // fading to black
        await u.check(userInitiated: false)
        XCTAssertEqual(backend.commits, 0)
        curtain.handle(.fadeFinished)
        curtain.handle(.wakeRequested)   // Esc: fading back in
        XCTAssertEqual(curtain.machine.phase, .opening)
        curtain.wait(120)
        await u.tick()
        XCTAssertEqual(backend.commits, 0, "opening is not open")
        curtain.handle(.fadeFinished)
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
            func reverify(_ staged: UpdateInstaller.Staged) async throws -> UpdateInstaller.Verified { FakeBackend.verified }
            func swap(_ staged: UpdateInstaller.Staged, verified: UpdateInstaller.Verified) throws {}
            func discard(_ staged: UpdateInstaller.Staged, committed: Bool) -> UpdateInstaller.Cleanup { .removed }
            func checkReplaceable() throws {}
            func relaunch() -> Bool { true }
        }
        let failing = Failing()
        let u = Updater(backend: failing, prompts: prompts, current: AppVersion("0.3.0"), defaults: UserDefaults(suiteName: suite)!,
                        autoCheck: { true }, autoInstall: { true }, canAct: { true }, isQuiet: { true })
        await u.tick()
        await u.tick()
        await u.tick()
        XCTAssertEqual(failing.fetches, 1)
    }

    // MARK: QA round 1, generic updater findings

    /// P2 4: a declined 0.4.0 stays in memory; the next automatic check fails. Nothing is installed.
    func testAFailedCheckNeverInstallsAnEarlierOffer() async {
        struct Down: Error {}
        final class Flaky: UpdateBackend {
            let inner: FakeBackend
            var broken = false
            init(_ inner: FakeBackend) { self.inner = inner }
            func fetchRelease() async throws -> ReleaseInfo { if broken { throw Down() }; return try await inner.fetchRelease() }
            func prepare(_ r: ReleaseInfo, current: AppVersion?) async throws -> UpdateInstaller.Staged { try await inner.prepare(r, current: current) }
            func reverify(_ s: UpdateInstaller.Staged) async throws -> UpdateInstaller.Verified { try await inner.reverify(s) }
            func swap(_ s: UpdateInstaller.Staged, verified: UpdateInstaller.Verified) throws { try inner.swap(s, verified: verified) }
            func discard(_ s: UpdateInstaller.Staged, committed: Bool) -> UpdateInstaller.Cleanup { inner.discard(s, committed: committed) }
            func checkReplaceable() throws {}
            func relaunch() -> Bool { inner.relaunch() }
        }
        curtain.wait(120)
        let flaky = Flaky(backend)
        prompts.accepts = false
        let u = Updater(backend: flaky, prompts: prompts, current: AppVersion("0.3.0"), defaults: UserDefaults(suiteName: suite)!,
                        autoCheck: { true }, autoInstall: { true },
                        canAct: { [unowned self] in curtain.canAct }, isQuiet: { [unowned self] in curtain.isQuiet })
        await u.check(userInitiated: true)
        XCTAssertNotNil(u.pending)
        flaky.broken = true
        await u.check(userInitiated: false)
        XCTAssertEqual(backend.prepares, 0)
        XCTAssertEqual(backend.commits, 0)
        XCTAssertEqual(backend.relaunches, 0)
        if case .failed = u.state {} else { XCTFail("\(u.state)") }
    }

    /// P2 5: a copy waiting (automatic installs switched off during the final check) doesn't stop
    /// checks. An asked-for check finds 0.5.0, drops the waiting 0.4.0 and offers 0.5.0.
    func testAWaitingCopyIsReplacedByANewerRelease() async {
        curtain.wait(120)
        let u = makeUpdater()
        backend.holdReverify = true
        let check = Task { await u.check(userInitiated: false) }
        await until { backend.reverifyHold != nil }
        autoInstall = false
        backend.holdReverify = false
        backend.resumeReverify()
        await check.value
        XCTAssertEqual(backend.commits, 0)
        XCTAssertEqual(u.staged?.version, AppVersion("0.4.0"))

        backend.publish("0.5.0")
        prompts.accepts = false
        await u.check(userInitiated: true)
        XCTAssertEqual(backend.fetches, 2, "the feed was read again")
        XCTAssertEqual(backend.discards, [false], "the superseded copy was dropped")
        XCTAssertNil(u.staged)
        XCTAssertEqual(u.pending?.version, AppVersion("0.5.0"))
        XCTAssertEqual(prompts.offers, 1, "0.5.0 was offered")

        prompts.accepts = true
        await u.installPending()
        XCTAssertEqual(backend.prepares, 2)
        XCTAssertEqual(backend.commits, 1)
    }

    /// A copy held by a closed curtain for more than a day: the daily check still runs, and
    /// with automatic installs on, the newer release replaces the waiting one.
    func testADueCheckRunsWhileACopyWaits() async {
        var clock = Date(timeIntervalSince1970: 1_800_000_000)
        let u = makeUpdater()
        u.now = { clock }
        curtain.close()
        await u.check(userInitiated: false)
        XCTAssertEqual(u.staged?.version, AppVersion("0.4.0"))
        backend.publish("0.5.0")
        clock += 3600
        await u.tick()
        XCTAssertEqual(backend.fetches, 1, "not due yet")
        clock += 24 * 3600
        await u.tick()
        XCTAssertEqual(backend.fetches, 2, "due: read again although a copy waits")
        XCTAssertEqual(backend.discards, [false], "0.4.0 dropped")
        XCTAssertEqual(u.staged?.version, AppVersion("0.5.0"), "0.5.0 downloaded in its place")
        XCTAssertEqual(backend.commits, 0, "still closed")
        curtain.open()
        curtain.wait(60)
        await u.tick()
        XCTAssertEqual(backend.commits, 1)
    }

    func testAWithdrawnReleaseDropsTheWaitingCopy() async {
        let u = makeUpdater()
        curtain.close()
        await u.check(userInitiated: false)
        XCTAssertNotNil(u.staged)
        backend.publish("0.3.0")  // 0.4.0 was pulled; the latest is what is running
        curtain.open()
        await u.check(userInitiated: true)
        XCTAssertNil(u.staged)
        XCTAssertNil(u.pending)
        XCTAssertEqual(backend.discards, [false])
        XCTAssertEqual(u.state, .upToDate)
        curtain.wait(120)
        await u.tick()
        XCTAssertEqual(backend.commits, 0)
    }

    /// P3 7: the copy is swapped but the helper that reopens it couldn't start. The updater says
    /// so, isn't left busy, and never exchanges again.
    func testARelaunchThatCannotStartSaysSoAndExchangesNothingMore() async {
        backend.relaunchWorks = false
        autoInstall = false
        let u = makeUpdater()
        await u.check(userInitiated: true)
        XCTAssertEqual(backend.commits, 1)
        XCTAssertEqual(backend.relaunches, 1)
        XCTAssertFalse(u.busy)
        XCTAssertNil(u.pending)
        XCTAssertNil(u.staged)
        XCTAssertEqual(u.state, .installed(AppVersion("0.4.0")!))
        XCTAssertEqual(prompts.informed, ["Curtain 0.4.0 is installed."])

        backend.publish("0.5.0")
        await u.check(userInitiated: true)
        await u.installPending()
        curtain.wait(3600)
        await u.tick()
        XCTAssertEqual(backend.fetches, 1, "no more checks: this process is the old copy")
        XCTAssertEqual(backend.commits, 1, "no second exchange")
        XCTAssertEqual(prompts.informed, ["Curtain 0.4.0 is installed.", "Curtain 0.4.0 is installed.", "Curtain 0.4.0 is installed."])
    }

    /// Round 3: when the Trash refuses the old copy, the status line says where it is, and
    /// keeps saying so after a restart, until nothing is at that path.
    func testAnOldCopyTheTrashRefusedIsShownUntilItIsGone() async throws {
        let left = FileManager.default.temporaryDirectory.appendingPathComponent("curtain-left-\(UUID().uuidString)")
        try Data([1]).write(to: left)
        defer { try? FileManager.default.removeItem(at: left) }
        backend.cleanup = .left(left, "no Trash")
        autoInstall = false
        let u = makeUpdater()
        await u.check(userInitiated: true)
        XCTAssertEqual(backend.commits, 1)
        XCTAssertTrue(u.statusText.contains(left.path), u.statusText)
        let next = makeUpdater()  // the restarted copy, same defaults
        XCTAssertTrue(next.statusText.contains(left.path))
        try FileManager.default.removeItem(at: left)
        XCTAssertFalse(next.statusText.contains(left.path))
        XCTAssertNil(makeUpdater().leftover, "forgotten once it is gone")
    }

    // MARK: QA round 2, generic

    /// A copy waits behind the curtain; a day later the check and the install are due at the
    /// same tick. The check runs first, so a withdrawn or superseded copy never goes in.
    func testADueCheckRunsBeforeAWaitingCopyMayGoIn() async {
        for latest in ["0.3.0", "0.4.0", "0.5.0"] {
            backend = FakeBackend()
            curtain = FakeCurtain()
            UserDefaults(suiteName: suite)!.removePersistentDomain(forName: suite)
            var clock = Date(timeIntervalSince1970: 1_800_000_000)
            let u = makeUpdater()
            u.now = { clock }
            curtain.close()
            await u.check(userInitiated: false)
            XCTAssertEqual(u.staged?.version, AppVersion("0.4.0"))
            backend.publish(latest)
            curtain.open()
            clock += 24 * 3600
            curtain.wait(24 * 3600)
            await u.tick()
            XCTAssertEqual(backend.fetches, 2, latest)
            XCTAssertEqual(u.installed, latest == "0.3.0" ? nil : AppVersion(latest), latest)
        }
    }

    /// A check fails while a copy waits: it isn't installed by itself, the check is retried
    /// hourly, and once one succeeds it goes in. A fresh click still installs it meanwhile.
    func testAfterAFailedCheckAWaitingCopyWaitsForASuccessfulOne() async {
        struct Down: Error {}
        var clock = Date(timeIntervalSince1970: 1_800_000_000)
        let u = makeUpdater()
        u.now = { clock }
        curtain.close()
        await u.check(userInitiated: false)
        XCTAssertTrue(u.confirmed)
        backend.fetchError = Down()
        clock += 24 * 3600
        await u.tick()  // due, fails, while closed
        XCTAssertFalse(u.confirmed)
        curtain.open(); curtain.wait(60)
        clock += 60
        await u.tick()
        XCTAssertEqual(backend.commits, 0, "not on stale information")
        XCTAssertTrue(u.statusText.contains("waits for the next successful check"), u.statusText)
        XCTAssertEqual(backend.fetches, 2, "no retry within the hour")
        clock += 3600
        await u.tick()
        XCTAssertEqual(backend.fetches, 3, "retried after an hour, not a day")
        XCTAssertEqual(backend.commits, 0)
        backend.fetchError = nil
        clock += 3600
        await u.tick()
        XCTAssertEqual(backend.fetches, 4)
        XCTAssertEqual(backend.commits, 1, "confirmed, then installed")
    }

    func testAFreshClickInstallsAnUnconfirmedCopy() async {
        struct Down: Error {}
        let u = makeUpdater()
        curtain.close()
        await u.check(userInitiated: false)
        curtain.open()
        backend.fetchError = Down()
        await u.check(userInitiated: true)  // fails: not confirmed any more
        XCTAssertFalse(u.confirmed)
        await u.installPending(shown: AppVersion("0.4.0"))
        XCTAssertEqual(backend.commits, 1, "the user's own click")
    }

    /// The menu was drawn for 0.4.0; a background check then found 0.5.0. Choosing the item
    /// offers 0.5.0 in a window instead of installing a version the user didn't see.
    func testTheMenuItemInstallsOnlyTheVersionItShows() async {
        for stagedFirst in [false, true] {
            backend = FakeBackend()
            prompts = FakePrompts()
            autoInstall = stagedFirst
            if stagedFirst { curtain.close() }
            let u = makeUpdater()
            await u.check(userInitiated: false)
            XCTAssertEqual((u.staged?.version ?? u.pending?.version), AppVersion("0.4.0"))
            let shown = AppVersion("0.4.0")
            backend.publish("0.5.0")
            await u.check(userInitiated: false)
            if stagedFirst { curtain.open() }
            prompts.accepts = false
            await u.installPending(shown: shown)
            XCTAssertEqual(prompts.offers, 1, "asked about 0.5.0")
            XCTAssertEqual(backend.commits, 0, "declined: nothing installed")
            prompts.accepts = true
            await u.installPending(shown: shown)
            XCTAssertEqual(u.installed, AppVersion("0.5.0"), "accepted in the window: 0.5.0")
            curtain = FakeCurtain()
        }
    }

    // MARK: Trading Clock's tests, restored

    func testSwitchingOffDuringCommitTimeVerificationKeepsItStaged() async {
        let u = makeUpdater()
        curtain.close()
        await u.check(userInitiated: false)
        curtain.open()
        curtain.wait(60)
        backend.holdReverify = true
        let tick = Task { await u.tick() }
        await until { backend.reverifyHold != nil }
        autoInstall = false
        backend.resumeReverify()
        await tick.value
        XCTAssertEqual(backend.commits, 0)
        XCTAssertNotNil(u.staged)
    }

    /// No launch-time sweep: given a path recorded under the old key and a folder with the
    /// download prefix, the real updater's `start()`, `tick()` and `discardStaged()` delete neither.
    func testStartDeletesNothing() async throws {
        let fm = FileManager.default
        let recorded = fm.temporaryDirectory.appendingPathComponent("QA-recorded-\(UUID().uuidString)", isDirectory: true)
        let prefixed = fm.temporaryDirectory.appendingPathComponent("\(UpdateInstaller.workPrefix)QA-\(UUID().uuidString)", isDirectory: true)
        for d in [recorded, prefixed] {
            try fm.createDirectory(at: d, withIntermediateDirectories: true)
            try Data("keep".utf8).write(to: d.appendingPathComponent("marker"))
        }
        let defaults = UserDefaults(suiteName: suite)!
        defaults.set(recorded.path, forKey: "updateStagingFolder")
        defer { try? fm.removeItem(at: recorded); try? fm.removeItem(at: prefixed) }
        let u = Updater(backend: LiveUpdateBackend(current: AppVersion("0.3.0")), prompts: prompts, current: AppVersion("0.3.0"),
                        defaults: defaults, autoCheck: { false }, autoInstall: { false }, canAct: { false }, isQuiet: { false })
        u.start()
        await u.tick()
        u.discardStaged()
        XCTAssertTrue(fm.fileExists(atPath: recorded.appendingPathComponent("marker").path))
        XCTAssertTrue(fm.fileExists(atPath: prefixed.appendingPathComponent("marker").path))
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
        let got = await answer.value
        XCTAssertEqual(got, .install)
        XCTAssertTrue(prompts.windows.isEmpty)
    }

    func testNotNowAnswersLater() async throws {
        let answer = Task { await prompts.offer(release, current: AppVersion("0.3.0")) }
        await until { presented.count == 1 }
        let notNow = try XCTUnwrap(button("Not Now", in: presented[0]))
        XCTAssertEqual(notNow.keyEquivalent, "\u{1b}", "Esc is Not Now")
        notNow.performClick(nil)
        let got = await answer.value
        XCTAssertEqual(got, .later)
    }

    /// What happens as the curtain starts to close: every update window goes, and an offer
    /// answers `.dismissed`, which isn't a Not Now.
    func testDismissAllClosesEveryWindowWithoutAnAnswer() async {
        prompts.inform("Curtain is up to date.", "x")
        let answer = Task { await prompts.offer(release, current: AppVersion("0.3.0")) }
        await until { presented.count == 2 }
        XCTAssertEqual(prompts.windows.count, 2)
        prompts.dismissAll()
        let got = await answer.value
        XCTAssertEqual(got, .dismissed)
        XCTAssertTrue(prompts.windows.isEmpty)
    }

    func testANewerMessageReplacesAnOlderOne() {
        prompts.inform("One", "x")
        prompts.inform("Two", "y")
        XCTAssertEqual(prompts.windows.count, 1)
    }
}
