import AppKit
import CurtainCore
import Foundation
import XCTest
@testable import Curtain

/// QA round 1 (24 Dec 2026) on held installs, from QA's probes in
/// `qa/work/2026-12-24-curtain-updater/QAProbes.swift`: the gate in every phase, a close and
/// reopen during a manual install, Not Now, and the restore record.
@MainActor
final class HeldInstallTests: XCTestCase {
    /// One updater with stand-ins, and a record of what the curtain was doing at each swap and relaunch.
    @MainActor
    final class Rig: UpdateBackend {
        let b = FakeBackend(), c = FakeCurtain(), p = FakePrompts()
        var auto = false
        let suite = "curtain.tests.held." + UUID().uuidString
        var observed: [String] = []
        var clock = Date(timeIntervalSince1970: 1_800_000_000)
        lazy var u: Updater = {
            let u = Updater(backend: self, prompts: p, current: AppVersion("0.3.0"), defaults: UserDefaults(suiteName: suite)!,
                            autoCheck: { true }, autoInstall: { [unowned self] in auto },
                            canAct: { [unowned self] in c.canAct }, isQuiet: { [unowned self] in c.isQuiet },
                            closeCount: { [unowned self] in c.closes })
            u.now = { [unowned self] in clock }
            u.restoreRecordPresent = { [unowned self] in c.restoreRecordExists }
            return u
        }()

        /// The updater after a restart: a new one on the same defaults.
        func restarted() -> Updater {
            let u = Updater(backend: self, prompts: p, current: AppVersion("0.3.0"), defaults: UserDefaults(suiteName: suite)!,
                            autoCheck: { true }, autoInstall: { [unowned self] in auto },
                            canAct: { [unowned self] in c.canAct }, isQuiet: { [unowned self] in c.isQuiet },
                            closeCount: { [unowned self] in c.closes })
            u.now = { [unowned self] in clock }
            u.restoreRecordPresent = { [unowned self] in c.restoreRecordExists }
            return u
        }

        func fetchRelease() async throws -> ReleaseInfo { try await b.fetchRelease() }
        func prepare(_ r: ReleaseInfo, current: AppVersion?) async throws -> UpdateInstaller.Staged { try await b.prepare(r, current: current) }
        func reverify(_ s: UpdateInstaller.Staged) async throws -> UpdateInstaller.Verified { try await b.reverify(s) }
        func swap(_ s: UpdateInstaller.Staged, verified: UpdateInstaller.Verified) throws {
            observed.append("swap \(c.machine.phase) open \(c.now - c.openSince)")
            try b.swap(s, verified: verified)
        }
        func relaunch() -> Bool { observed.append("relaunch"); return b.relaunch() }
        func checkReplaceable() throws {}
        func discard(_ s: UpdateInstaller.Staged, committed: Bool) -> UpdateInstaller.Cleanup { b.discard(s, committed: committed) }
        func clean() { UserDefaults(suiteName: suite)!.removePersistentDomain(forName: suite) }

        /// Starts a check (manual unless automatic installs are on) and holds it at the fetch (0),
        /// the download (1) or the final verification (2).
        func suspend(_ stage: Int) async -> Task<Void, Never> {
            b.holdFetch = stage == 0
            b.holdPrepare = stage == 1
            b.holdReverify = stage == 2
            if stage == 2 { c.wait(60) }  // an automatic install only reaches the final check when quiet
            let t = Task { await u.check(userInitiated: !auto) }
            for _ in 0..<10_000 {
                if b.fetchHold != nil || b.prepareHold != nil || b.reverifyHold != nil { return t }
                await Task.yield()
            }
            XCTFail("hold timeout")
            return t
        }

        func resume(_ t: Task<Void, Never>) async {
            b.holdFetch = false; b.holdPrepare = false; b.holdReverify = false
            b.resumeFetch(); b.resumePrepare(); b.resumeReverify()
            await t.value
        }
    }

    // MARK: The gate in every phase (QA's 24 combinations)

    func testEveryInterruptionIsHeldUntilAFullMinuteOpen() async {
        var cases = 0
        for auto in [true, false] {
            for stage in 0...2 {
                for stop in 0...3 {
                    let r = Rig()
                    defer { r.clean() }
                    r.auto = auto
                    let t = await r.suspend(stage)
                    // 0: a close on its way; 1: closing; 2: closed; 3: opening.
                    if stop == 0 { r.c.closePending = true }
                    if stop > 0 { r.c.handle(.closeRequested) }
                    if stop > 1 { r.c.handle(.fadeFinished) }
                    if stop > 2 { r.c.handle(.wakeRequested) }
                    r.p.dismissAll()
                    await r.resume(t)
                    let label = "auto \(auto) stage \(stage) stop \(stop)"
                    XCTAssertEqual(r.observed, [], label)
                    XCTAssertEqual(r.p.informed, [], label)
                    XCTAssertEqual(r.p.offers, auto || stage == 0 ? 0 : 1, label)
                    if stop == 0 { r.c.closePending = false; r.c.close() }
                    if r.c.machine.phase == .opening { r.c.handle(.fadeFinished) } else { r.c.open() }
                    r.c.wait(59.999)
                    await r.u.tick()
                    XCTAssertEqual(r.observed, [], label)
                    r.c.wait(0.002)
                    await r.u.tick()
                    // A manual check held at the fetch never showed its offer, so there is no click.
                    XCTAssertEqual(r.b.relaunches, auto || stage != 0 ? 1 : 0, label)
                    XCTAssertEqual(r.b.commits, r.b.relaunches, label)
                    cases += 1
                }
            }
        }
        XCTAssertEqual(cases, 24)
    }

    // MARK: QA P2 2: a close and reopen during a manual install

    func testACloseAndReopenDuringAManualInstallWaitsTheFullMinute() async {
        for stage in [1, 2] {
            let r = Rig()
            defer { r.clean() }
            let t = await r.suspend(stage)
            XCTAssertEqual(r.p.offers, 1, "clicked Install in the offer")
            r.c.close(); r.p.dismissAll(); r.c.wait(2); r.c.open(); r.c.wait(0.1)
            await r.resume(t)
            XCTAssertEqual(r.observed, [], "stage \(stage): no swap 0.1 s after opening")
            XCTAssertTrue(r.u.approved, "the click is kept")
            r.c.wait(59.8)
            await r.u.tick()
            XCTAssertEqual(r.observed, [], "stage \(stage): 59.9 s")
            r.c.wait(0.2)
            await r.u.tick()
            XCTAssertEqual(r.b.commits, 1, "stage \(stage): after a full minute open, with automatic installs off")
        }
    }

    /// A close interrupted mid-fade (Esc while fading to black) is a close too.
    func testACloseInterruptedMidFadeCounts() async {
        let r = Rig()
        defer { r.clean() }
        let t = await r.suspend(1)
        r.c.handle(.closeRequested)
        r.c.handle(.wakeRequested)   // straight back
        r.c.handle(.fadeFinished)
        XCTAssertEqual(r.c.machine.phase, .open)
        await r.resume(t)
        XCTAssertEqual(r.b.commits, 0)
        r.c.wait(60)
        await r.u.tick()
        XCTAssertEqual(r.b.commits, 1)
    }

    func testAFreshClickInTheSameOpenPeriodStillGoesStraightIn() async {
        let r = Rig()
        defer { r.clean() }
        r.c.close(); r.c.open()  // an earlier close, before the click
        await r.u.check(userInitiated: true)
        XCTAssertEqual(r.b.commits, 1, "no close since the click: immediate")
        XCTAssertEqual(r.observed.first, "swap open open 0.0", "phase open, open for 0 s")
    }

    func testAFreshClickAfterAHeldOneGoesStraightIn() async {
        let r = Rig()
        defer { r.clean() }
        let t = await r.suspend(1)
        r.c.close(); r.p.dismissAll(); await r.resume(t)
        r.c.open()
        XCTAssertEqual(r.b.commits, 0)
        await r.u.installPending()  // the menu's Install, clicked now, in this open period
        XCTAssertEqual(r.b.commits, 1)
    }

    // MARK: QA P2 3: Not Now

    func testNotNowWithdrawsAnEarlierClick() async {
        let r = Rig()
        defer { r.clean() }
        let t = await r.suspend(1)
        r.c.close(); await r.resume(t)
        XCTAssertTrue(r.u.approved)
        r.c.open(); r.c.wait(59)
        r.p.accepts = false
        await r.u.check(userInitiated: true)
        XCTAssertEqual(r.p.offers, 2)
        XCTAssertFalse(r.u.approved, "Not Now withdrew the click")
        XCTAssertNotNil(r.u.staged, "the copy stays for a fresh click")
        r.c.wait(1); await r.u.tick()
        r.c.wait(3600); await r.u.tick()
        XCTAssertEqual(r.b.relaunches, 0)
        await r.u.installPending()
        XCTAssertEqual(r.b.relaunches, 1, "a fresh click still works")
    }

    func testNotNowHoldsBackAnAutomaticInstallForADay() async {
        let r = Rig()
        defer { r.clean() }
        r.auto = true
        r.c.close()
        await r.u.check(userInitiated: false)  // downloaded behind the curtain
        r.c.open(); r.c.wait(30)
        r.p.accepts = false
        await r.u.check(userInitiated: true)   // Not Now at 30 s
        r.c.wait(60); await r.u.tick()
        XCTAssertEqual(r.b.commits, 0, "not reversed by the next tick")
        r.clock += 23 * 3600; r.c.wait(23 * 3600); await r.u.tick()
        XCTAssertEqual(r.b.commits, 0, "23 hours")
        r.clock += 3600; r.c.wait(3600); await r.u.tick()
        XCTAssertEqual(r.b.commits, 1, "a day later, automatic installs resume")
    }

    /// A window the curtain closed isn't a Not Now: the earlier click stands.
    func testAWindowClosedByTheCurtainKeepsTheClick() async {
        let r = Rig()
        defer { r.clean() }
        let t = await r.suspend(1)
        r.c.close(); await r.resume(t)
        r.c.open()
        r.p.holdOffer = true
        let check = Task { await r.u.check(userInitiated: true) }
        for _ in 0..<1000 where r.p.offerHold == nil { await Task.yield() }
        r.c.close(); r.p.dismissAll()
        await check.value
        XCTAssertTrue(r.u.approved)
        r.c.open(); r.c.wait(60); await r.u.tick()
        XCTAssertEqual(r.b.commits, 1)
    }

    func testApprovalBelongsToTheVersionApproved() async {
        let r = Rig()
        defer { r.clean() }
        let t = await r.suspend(1)
        r.c.close(); await r.resume(t)
        XCTAssertEqual(r.u.approval?.version, AppVersion("0.4.0"))
        r.b.publish("0.5.0")
        r.clock += 25 * 3600
        await r.u.tick()  // the due check replaces 0.4.0; automatic installs are off
        XCTAssertNil(r.u.staged)
        XCTAssertFalse(r.u.approved, "the click was for 0.4.0")
        r.c.open(); r.c.wait(60); await r.u.tick()
        XCTAssertEqual(r.b.commits, 0)
    }

    // MARK: QA P3 10: the restore record

    func testNoAutomaticRestartWhileARestoreRecordIsLeft() async {
        let r = Rig()
        defer { r.clean() }
        r.auto = true
        r.c.restoreRecordExists = true  // a failed delete when the curtain opened
        r.c.wait(120)
        await r.u.check(userInitiated: false)
        r.c.wait(3600); await r.u.tick()
        XCTAssertEqual(r.b.commits, 0)
        r.c.restoreRecordExists = false
        await r.u.tick()
        XCTAssertEqual(r.b.commits, 1)
    }

    /// QA round 2: with a record present the automatic and held paths wait, and the status line
    /// says why rather than "installs once the curtain has been open a minute". A fresh click
    /// still goes in.
    func testARestoreRecordHoldsBackAndTheStatusSaysSo() async {
        for k in 0..<3 {
            let r = Rig()
            defer { r.clean() }
            r.auto = k == 0
            let task = await r.suspend(2)
            if k == 1 { r.c.close(); r.c.open(); r.c.wait(120) }
            r.c.restoreRecordExists = true
            await r.resume(task); await r.u.tick()
            let label = ["automatic", "held", "fresh"][k]
            XCTAssertEqual(r.b.commits, k == 2 ? 1 : 0, label)
            if k < 2 { XCTAssertTrue(r.u.statusText.contains("brightness record"), "\(label): \(r.u.statusText)") }
            r.c.restoreRecordExists = false; await r.u.tick()
            XCTAssertEqual(r.b.commits, 1, label)
        }
    }

    // MARK: QA round 2: Not Now lasts a day per version, across restarts

    func testNotNowSurvivesARestart() async {
        let r = Rig()
        defer { r.clean() }
        r.auto = true; r.p.accepts = false
        await r.u.check(userInitiated: true)  // Not Now to 0.4.0
        XCTAssertTrue(r.u.isDeclined(AppVersion("0.4.0")!))
        r.u.discardStaged()
        let next = r.restarted()
        XCTAssertTrue(next.isDeclined(AppVersion("0.4.0")!), "kept in the defaults")
        r.clock += 30; r.c.openSince = r.c.now; r.c.wait(30)
        await next.check(userInitiated: false)  // the launch check downloads it
        r.clock += 30; r.c.wait(30); await next.tick()
        XCTAssertEqual(r.b.commits, 0, "a day's deferral, across the restart")
        XCTAssertTrue(next.statusText.hasSuffix("is ready to install"), next.statusText)
    }

    func testNotNowHoldsForEachVersionDeclined() async {
        let r = Rig()
        defer { r.clean() }
        r.auto = true; r.p.accepts = false
        await r.u.check(userInitiated: true)          // Not Now to 0.4.0
        r.b.publish("0.5.0"); await r.u.check(userInitiated: true)  // and to 0.5.0
        r.b.publish("0.4.0"); r.c.wait(120)
        await r.u.check(userInitiated: false)         // 0.5.0 withdrawn: 0.4.0 is the latest again
        XCTAssertEqual(r.b.commits, 0, "both deferrals kept")
        XCTAssertTrue(r.u.isDeclined(AppVersion("0.4.0")!) && r.u.isDeclined(AppVersion("0.5.0")!))
        XCTAssertFalse(r.u.isDeclined(AppVersion("0.6.0")!), "a version never declined")
    }

    func testAClickOverridesNotNowForThatVersion() async {
        let r = Rig()
        defer { r.clean() }
        r.auto = true; r.p.accepts = false
        await r.u.check(userInitiated: true)
        XCTAssertTrue(r.u.isDeclined(AppVersion("0.4.0")!))
        r.p.accepts = true
        await r.u.check(userInitiated: true)          // Install this time
        XCTAssertEqual(r.b.commits, 1)
        XCTAssertFalse(r.u.isDeclined(AppVersion("0.4.0")!))
    }

    /// QA's expiry probe: a copy staged behind the curtain, Not Now, then the feed changes. Just
    /// before a day nothing happens; at a day the check runs first, then whatever is current goes in.
    func testNotNowExpiresAtADayAndTheCheckComesFirst() async {
        for latest in ["0.3.0", "0.4.0", "0.5.0"] {
            let r = Rig()
            defer { r.clean() }
            r.auto = true; r.p.accepts = false
            r.c.close(); await r.u.check(userInitiated: false)
            r.c.open(); r.c.wait(15)
            await r.u.check(userInitiated: true)      // Not Now
            r.b.publish(latest)
            r.c.wait(86_400); r.clock += 86_399.99
            await r.u.tick()
            XCTAssertEqual(r.b.commits, 0, latest)
            r.clock += 0.01; await r.u.tick()
            XCTAssertEqual(r.u.installed, latest == "0.3.0" ? nil : AppVersion(latest), latest)
        }
    }

    // MARK: QA round 3

    /// The daily check falls due while a waiting copy is being verified (at 86,399 s, then two
    /// seconds pass). The check runs first: the release was withdrawn, so nothing goes in.
    /// Both the automatic and the held path.
    func testACheckThatFallsDueDuringVerificationComesFirst() async {
        for held in [false, true] {
            let r = Rig()
            defer { r.clean() }
            r.auto = !held
            if held {
                let t = await r.suspend(1)          // click Install, then the curtain closes
                r.c.close(); await r.resume(t)
            } else {
                r.c.close(); await r.u.check(userInitiated: false)
            }
            XCTAssertNotNil(r.u.staged)
            r.c.open(); r.c.wait(60)
            r.clock += 86_399
            r.b.holdReverify = true
            let tick = Task { await r.u.tick() }
            for _ in 0..<1000 where r.b.reverifyHold == nil { await Task.yield() }
            r.b.publish("0.3.0")                    // withdrawn meanwhile
            r.clock += 2
            await r.u.tick()                         // busy: does nothing
            r.b.holdReverify = false
            r.b.resumeReverify()
            await tick.value
            let label = held ? "held" : "automatic"
            XCTAssertEqual(r.b.fetches, 2, "\(label): checked before the decision")
            XCTAssertEqual(r.b.commits, 0, "\(label): the withdrawn copy didn't go in")
            XCTAssertNil(r.u.staged, label)
        }
    }

    func testACheckThatFallsDueDuringVerificationThenInstallsTheSameVersion() async {
        let r = Rig()
        defer { r.clean() }
        r.auto = true
        r.c.close(); await r.u.check(userInitiated: false)
        r.c.open(); r.c.wait(60)
        r.clock += 86_399
        r.b.holdReverify = true
        let tick = Task { await r.u.tick() }
        for _ in 0..<1000 where r.b.reverifyHold == nil { await Task.yield() }
        r.clock += 2
        r.b.holdReverify = false
        r.b.resumeReverify()
        await tick.value
        XCTAssertEqual(r.b.fetches, 2)
        XCTAssertEqual(r.b.commits, 1, "still the latest: installed after the check")
    }

    /// QA round 3: with automatic installs off, an offer, then a failed check, then a click on
    /// the shown version, then the curtain closes during the final check. The click is now
    /// held, and a held click waits for a check that succeeds, although the copy downloaded
    /// after the failure.
    func testAHeldClickAfterAFailedCheckWaitsForASuccessfulCheck() async {
        struct Down: Error {}
        let r = Rig()
        defer { r.clean() }
        await r.u.check(userInitiated: false)        // finds 0.4.0, nothing downloaded
        XCTAssertNotNil(r.u.pending)
        r.b.fetchError = Down()
        r.clock += 24 * 3600
        await r.u.tick()                              // the daily check fails
        XCTAssertFalse(r.u.confirmed)
        r.b.holdReverify = true
        let click = Task { await r.u.installPending(shown: AppVersion("0.4.0")) }
        for _ in 0..<1000 where r.b.reverifyHold == nil { await Task.yield() }
        r.c.close()
        r.b.holdReverify = false
        r.b.resumeReverify()
        await click.value
        XCTAssertNotNil(r.u.staged)
        XCTAssertTrue(r.u.approved)
        XCTAssertFalse(r.u.confirmed, "downloading isn't a successful check")
        r.c.open(); r.c.wait(60)
        await r.u.tick()
        XCTAssertEqual(r.b.commits, 0, "held, and the last check failed")
        r.b.fetchError = nil
        r.clock += 3600
        await r.u.tick()                              // the hourly retry succeeds
        XCTAssertEqual(r.b.commits, 1)
    }

    func testAnImmediateClickAfterAFailedCheckStillGoesIn() async {
        struct Down: Error {}
        let r = Rig()
        defer { r.clean() }
        await r.u.check(userInitiated: false)
        r.b.fetchError = Down()
        r.clock += 24 * 3600
        await r.u.tick()
        await r.u.installPending(shown: AppVersion("0.4.0"))
        XCTAssertEqual(r.b.commits, 1, "the user's own click, curtain open throughout")
    }

    // MARK: QA's other probes, kept

    func testFailuresBehindTheCurtainShowNothing() async {
        for step in [1, 2] {
            let r = Rig()
            defer { r.clean() }
            let t = await r.suspend(step)
            r.c.close()
            r.b.prepareError = UpdateInstaller.Failure.checksumMismatch
            r.b.reverifyError = UpdateInstaller.Failure.untrustedApp("QA")
            await r.resume(t)
            XCTAssertTrue(r.p.informed.isEmpty)
            XCTAssertTrue(r.observed.isEmpty)
            XCTAssertNil(r.u.staged)
            XCTAssertFalse(r.u.approved)
        }
    }

    func testQuitDuringTheFinalCheckExchangesNothing() async {
        let r = Rig()
        defer { r.clean() }
        let t = await r.suspend(2)
        r.u.discardStaged()
        await r.resume(t)
        XCTAssertNil(r.u.staged)
        XCTAssertEqual(r.b.discards, [false])
        XCTAssertTrue(r.observed.isEmpty)
    }

    /// Every mix of saved and unsaved old switches keeps its value, and the update switches
    /// default on and round-trip.
    func testOldOptionsAndEveryUpdateSwitchCombination() {
        let name = "curtain.tests.options." + UUID().uuidString
        let d = UserDefaults(suiteName: name)!
        defer { d.removePersistentDomain(forName: name) }
        let keys = ["keyboardLightOff", "dimDisplay", "keepAwake"]
        for i in 0..<27 {
            d.removePersistentDomain(forName: name)
            var j = i, expected: [Bool] = []
            for k in keys {
                if j % 3 != 0 { d.set(j % 3 == 2, forKey: k) }
                expected.append(j % 3 != 1); j /= 3
            }
            var o = CurtainOptions(defaults: d)
            XCTAssertEqual([o.keyboardLightOff, o.dimDisplay, o.keepAwake], expected)
            XCTAssertTrue(o.autoCheckUpdates && o.autoInstallUpdates)
            for n in 0..<4 {
                o.autoCheckUpdates = n & 1 != 0; o.autoInstallUpdates = n & 2 != 0
                o.save(to: d)
                XCTAssertEqual(CurtainOptions(defaults: d), o)
                XCTAssertEqual(o.installsUpdatesAutomatically, n == 3)
            }
        }
    }
}
