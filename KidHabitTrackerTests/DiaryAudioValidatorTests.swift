import XCTest
import AVFoundation
@testable import KidHabitTracker

/// 1.11 修復批 — DiaryAudioValidator 測試。
///
/// 負樣本 fixture 重現 1.10 blocker 實測撈到的壞檔 byte pattern
/// （升級容器的 upgraded_rec.m4a）：`ftyp`(M4A) box＋size=0 全零佔位
/// ＋裸 AAC 資料——moov 從未落盤，afinfo/AVAudioPlayer 都打不開。
/// 正樣本用 DataSeeder.makeDemoToneM4A()（AVAudioFile 出 scope 即
/// dealloc/flush 的乾淨路徑，1.10 起就正常）。
final class DiaryAudioValidatorTests: XCTestCase {

    // MARK: - fixtures

    /// 壞檔：ftyp(M4A)＋size=0 全零佔位＋裸資料（無 moov）。
    /// byte 佈局對齊實測損壞樣本：
    /// `0000001c 66747970 4d344120 00000000 4d344120 6d703432 69736f6d`
    /// 之後自 offset 0x1C 起是 size=0 的佔位（AVAudioFile 預留、
    /// finalize 前永遠不會回填 moov）。
    static func makeCorruptedFixture(payloadBytes: Int = 4096) -> Data {
        var data = Data()
        data.append(contentsOf: [0x00, 0x00, 0x00, 0x1C])          // size 28
        data.append(contentsOf: Array("ftypM4A ".utf8))            // type+major
        data.append(contentsOf: [0x00, 0x00, 0x00, 0x00])          // minor
        data.append(contentsOf: Array("M4A mp42isom".utf8))        // brands
        data.append(Data(count: 64))                               // size=0 全零佔位
        // 裸 AAC frame 資料（無 mdat header、無 moov）
        data.append(Data((0..<payloadBytes).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) }))
        return data
    }

    /// 正常 m4a（1.2 秒 660Hz demo tone；moov 已落盤、可播放）。
    private func makeValidM4A() throws -> Data {
        let data = try XCTUnwrap(DataSeeder.makeDemoToneM4A(), "demo tone 生成失敗")
        return data
    }

    // MARK: - containsMoovBox

    func testCorruptedFixtureHasNoMoov() {
        let bad = Self.makeCorruptedFixture()
        XCTAssertFalse(DiaryAudioValidator.containsMoovBox(in: bad),
                       "ftyp＋size=0 佔位＋裸資料不得判為含 moov")
    }

    func testValidM4AHasMoov() throws {
        let good = try makeValidM4A()
        XCTAssertTrue(DiaryAudioValidator.containsMoovBox(in: good),
                      "AVAudioFile 正常 finalize 的 m4a 應含 moov")
    }

    func testEmptyAndTinyDataHaveNoMoov() {
        XCTAssertFalse(DiaryAudioValidator.containsMoovBox(in: Data()))
        XCTAssertFalse(DiaryAudioValidator.containsMoovBox(in: Data([0x00, 0x00, 0x00])))
        // 只有 8 bytes 的 ftyp header 也不算
        XCTAssertFalse(DiaryAudioValidator.containsMoovBox(in: Data([0, 0, 0, 8]) + Data("ftyp".utf8)))
    }

    func testTruncatedValidM4AFailsMoovScan() throws {
        // AVAudioFile 產物佈局＝ftyp→moov(回填)→free→mdat（host 實測）。
        // (a) 截到 moov 之前（只剩 ftyp）→ 不含 moov；
        // (b) 截在 moov 中間（header 在、本體缺）→ 尺寸聲明溢出，
        //     截斷的 moov 不得誤判為存在；
        // (c) 對照組：整檔 → true。
        let good = try makeValidM4A()
        let beforeMoov = good.prefix(30)   // ftyp(28)＋2 bytes
        XCTAssertFalse(DiaryAudioValidator.containsMoovBox(in: Data(beforeMoov)))
        let midMoov = good.prefix(200)     // moov 聲明約 1KB，僅剩零頭
        XCTAssertFalse(DiaryAudioValidator.containsMoovBox(in: Data(midMoov)))
        XCTAssertTrue(DiaryAudioValidator.containsMoovBox(in: good))
    }

    // MARK: - validate（三道閘門合體）

    func testValidateRejectsCorruptedFixture() {
        XCTAssertFalse(DiaryAudioValidator.validate(Self.makeCorruptedFixture()))
    }

    func testValidateRejectsEmptyData() {
        XCTAssertFalse(DiaryAudioValidator.validate(Data()))
    }

    func testValidateAcceptsValidM4A() throws {
        let good = try makeValidM4A()
        XCTAssertTrue(DiaryAudioValidator.validate(good))
        // 交叉驗證：AVAudioPlayer 真的開得起來、時長合理（約 1.2 秒）
        let player = try AVAudioPlayer(data: good)
        XCTAssertGreaterThan(player.duration, 0.5)
    }

    func testValidateRejectsFakeMoovWithGarbage() {
        // 只有 moov 四個字但內容是垃圾：第一道閘門會過（box 掃描），
        // 第二道（AVAudioPlayer init）必須擋下——證明雙閘門缺一不可。
        var fake = Data()
        fake.append(contentsOf: [0x00, 0x00, 0x00, 0x10])          // size 16
        fake.append(contentsOf: Array("moov".utf8))
        fake.append(Data(repeating: 0xAB, count: 8))
        fake.append(Data(repeating: 0xCD, count: 256))
        XCTAssertTrue(DiaryAudioValidator.containsMoovBox(in: fake))
        XCTAssertFalse(DiaryAudioValidator.validate(fake))
    }

    // MARK: - validatedAudio（1.13：連實際時長一起回）

    func testValidatedAudioReportsMeasuredDuration() throws {
        let good = try makeValidM4A()
        let validated = try XCTUnwrap(DiaryAudioValidator.validatedAudio(good))
        XCTAssertEqual(validated.data, good)
        // demo tone 1.2 秒（AAC priming 誤差內）
        XCTAssertEqual(validated.duration, 1.2, accuracy: 0.15)
        // 壞檔／空檔 → nil（validate(_:) 只是它的 != nil）
        XCTAssertNil(DiaryAudioValidator.validatedAudio(Self.makeCorruptedFixture()))
        XCTAssertNil(DiaryAudioValidator.validatedAudio(Data()))
    }

    func testAwaitValidatedRecordingReturnsDataAndDuration() async throws {
        let good = try makeValidM4A()
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("validator-duration-\(UUID().uuidString).m4a")
        try good.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        let awaited = await DiaryAudioValidator.awaitValidatedRecording(at: url, timeout: 3)
        let result = try XCTUnwrap(awaited)
        XCTAssertEqual(result.data, good)
        XCTAssertEqual(result.duration, 1.2, accuracy: 0.15)
        // 舊 API 仍是同一份資料
        let legacy = await DiaryAudioValidator.awaitValidatedAudio(at: url, timeout: 3)
        XCTAssertEqual(legacy, good)
    }

    // MARK: - awaitValidatedAudio（輪詢重讀）

    func testAwaitReturnsImmediatelyForValidFile() async throws {
        let good = try makeValidM4A()
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("validator-good-\(UUID().uuidString).m4a")
        try good.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        let start = Date()
        let result = await DiaryAudioValidator.awaitValidatedAudio(at: url, timeout: 3)
        XCTAssertNotNil(result)
        XCTAssertEqual(result, good)
        XCTAssertLessThan(Date().timeIntervalSince(start), 1.0, "好檔第一輪就該過，不該吃滿 timeout")
    }

    func testAwaitTimesOutForCorruptedFileAndKeepsFile() async throws {
        let bad = Self.makeCorruptedFixture()
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("validator-bad-\(UUID().uuidString).m4a")
        try bad.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        let result = await DiaryAudioValidator.awaitValidatedAudio(
            at: url, timeout: 0.5, pollInterval: 0.1
        )
        XCTAssertNil(result, "壞檔輪詢到超時必須回 nil（絕不入庫）")
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path),
                      "validator 只讀不刪——驗不過原檔必須還在")
    }

    func testAwaitPicksUpLateFinalize() async throws {
        // 模擬「moov 晚到」：先放壞檔，0.3 秒後原子換成好檔——輪詢要等到它。
        let bad = Self.makeCorruptedFixture()
        let good = try makeValidM4A()
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("validator-late-\(UUID().uuidString).m4a")
        try bad.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        let writer = Task {
            try await Task.sleep(for: .milliseconds(300))
            try good.write(to: url, options: .atomic)
        }
        let result = await DiaryAudioValidator.awaitValidatedAudio(at: url, timeout: 3)
        try await writer.value
        XCTAssertEqual(result, good, "moov 晚到時輪詢應撈到 finalize 完成的內容")
    }

    // MARK: - 真錄 integration（模擬器 mic 可用時）

    /// 錄 1.5 秒→stop→驗 validator 過＋AVAudioPlayer 開得起來。
    /// mic 權限不可用或引擎起不來（headless CI 無輸入裝置）→ XCTSkip，
    /// 真錄全鏈路由乾淨容器 UI 驗證補。
    @MainActor
    func testRealRecordingFinalizesValidatedAudio() async throws {
        let permissions = await DiaryRecorderService.requestPermissions()
        try XCTSkipUnless(permissions.mic, "麥克風權限不可用——跳過真錄 integration（UI 驗證補）")

        let service = DiaryRecorderService()
        do {
            try service.startRecording(speechAuthorized: false)
        } catch {
            throw XCTSkip("無可用音訊輸入裝置（\(error)）——跳過真錄 integration（UI 驗證補）")
        }
        try await Task.sleep(for: .seconds(1.5))
        service.stopRecording()

        // 收尾＝背景 teardown＋驗證輪詢（上限 3s）；寬限 15s 等結果。
        let deadline = Date().addingTimeInterval(15)
        while Date() < deadline {
            if case .finished = service.state { break }
            if case .finalizeFailed = service.state { break }
            try await Task.sleep(for: .milliseconds(100))
        }

        guard case .finished(let result) = service.state else {
            XCTFail("真錄收尾未產出通過驗證的音檔，state=\(service.state)——finalize 修復失效")
            return
        }
        XCTAssertTrue(DiaryAudioValidator.containsMoovBox(in: result.audioData),
                      "入庫資料必含 moov")
        XCTAssertTrue(DiaryAudioValidator.validate(result.audioData))
        let player = try AVAudioPlayer(data: result.audioData)
        XCTAssertGreaterThan(player.duration, 0.5, "1.5 秒錄音的可播放時長應顯著大於零")
    }
}
