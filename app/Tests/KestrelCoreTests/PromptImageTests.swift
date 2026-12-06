import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import KestrelCore

/// Images in a message to Claude (NOTES, "Afbeeldingen en bestanden in een bericht"; SPEC, Besluiten).
enum TestImages {
    /// A red rectangle on blue, encoded as `type`, with an EXIF orientation when given.
    static func make(width: Int, height: Int, type: UTType = .png, orientation: Int? = nil) -> Data {
        let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(red: 0.1, green: 0.2, blue: 0.8, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(CGColor(red: 0.9, green: 0.1, blue: 0.1, alpha: 1))
        context.fill(CGRect(x: width / 4, y: height / 4, width: width / 2, height: height / 2))
        let image = context.makeImage()!
        let output = NSMutableData()
        let destination = CGImageDestinationCreateWithData(output, type.identifier as CFString, 1, nil)!
        var properties: [CFString: Any] = [:]
        if let orientation { properties[kCGImagePropertyOrientation] = orientation }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        CGImageDestinationFinalize(destination)
        return output as Data
    }

    /// The images in the recorded stdin of `image-prompt` (two PNGs made by the probe).
    static func recorded() throws -> [PromptImage] {
        try Fixtures.lines("image-prompt.stdin.jsonl").flatMap { line -> [PromptImage] in
            let content = try #require(JSONValue.parse(line)?["message"]?["content"]?.array)
            return content.compactMap(PromptImage.init(block:))
        }
    }
}

@Suite struct PromptImageTests {
    @Test func smallImagesInAnAPIFormatStayAsTheyAre() throws {
        for (type, mediaType) in [(UTType.png, "image/png"), (.jpeg, "image/jpeg"), (.gif, "image/gif")] {
            let data = TestImages.make(width: 300, height: 200, type: type)
            let image = try PromptImage.prepare(data, name: "a")
            #expect(image.mediaType == mediaType)
            #expect(image.data == data)
            #expect(image.pixelWidth == 300 && image.pixelHeight == 200)
        }
    }

    @Test func otherFormatsBecomePNGOrJPEG() throws {
        let tiff = try PromptImage.prepare(TestImages.make(width: 120, height: 80, type: .tiff))
        #expect(tiff.mediaType == "image/png")
        #expect(tiff.pixelWidth == 120 && tiff.pixelHeight == 80)
        #expect(PromptImage.pixelSize(of: tiff.data)?.width == 120)

        let bmp = try PromptImage.prepare(TestImages.make(width: 50, height: 50, type: .bmp))
        #expect(bmp.mediaType == "image/png")

        // A photo turned on its side is turned upright, so Claude sees it the way it was taken.
        let rotated = try PromptImage.prepare(TestImages.make(width: 300, height: 200, type: .jpeg, orientation: 6))
        #expect(rotated.mediaType == "image/jpeg")
        #expect(rotated.pixelWidth == 200 && rotated.pixelHeight == 300)
    }

    @Test func largeImagesAreScaledDownToTheLongestSide() throws {
        let image = try PromptImage.prepare(TestImages.make(width: 3000, height: 1200))
        #expect(image.mediaType == "image/png")
        #expect(image.pixelWidth == PromptImage.maxPixelSize)
        #expect(image.pixelHeight == 800)
        #expect(image.data.count <= PromptImage.maxBytes)
    }

    @Test func whatIsNoImageOrTooLargeIsRefused() throws {
        #expect(throws: PromptImageError.notAnImage(name: "notes.txt")) {
            try PromptImage.prepare(Data("geen afbeelding".utf8), name: "notes.txt")
        }
        let huge = Data(count: PromptImage.maxSourceBytes + 1)
        #expect(throws: PromptImageError.tooLarge(name: nil, bytes: huge.count)) { try PromptImage.prepare(huge) }

        // The messages say what is wrong, in Dutch in tests.
        #expect(PromptImageError.notAnImage(name: "notes.txt").localizedDescription
            == "‘notes.txt’ is geen afbeelding die Kestrel kan lezen.")
        #expect(PromptImageError.tooLarge(name: "foto.heic", bytes: 42 * 1_048_576).localizedDescription
            == "‘foto.heic’ is te groot (42 MB); het maximum is 30 MB.")
        #expect(PromptImageError.tooMany.localizedDescription == "Hooguit 10 afbeeldingen per bericht.")
        #expect(Localization.string("Hooguit \(10) afbeeldingen per bericht.", language: "en") == "At most 10 images per message.")
    }

    @Test func filesAreReadAndRecognisedByType() throws {
        let dir = try TempDir()
        let png = dir.url.appendingPathComponent("scherm foto.png")
        try TestImages.make(width: 40, height: 30).write(to: png)
        #expect(PromptImage.isImageFile(png))
        #expect(try PromptImage.prepare(contentsOf: png).pixelWidth == 40)
        #expect(!PromptImage.isImageFile(dir.url.appendingPathComponent("film.mov")))
        #expect(!PromptImage.isImageFile(dir.url.appendingPathComponent("logo.svg")))
        #expect(!PromptImage.isImageFile(dir.url.appendingPathComponent("rapport.pdf")))

        let fake = dir.url.appendingPathComponent("kapot.png")
        try Data("tekst".utf8).write(to: fake)
        #expect(throws: PromptImageError.notAnImage(name: "kapot.png")) { try PromptImage.prepare(contentsOf: fake) }
    }

    @Test func draggedFilesBecomeQuotedPaths() {
        let urls = [URL(fileURLWithPath: "/tmp/film met spaties.mov"), URL(fileURLWithPath: "/tmp/it's.pdf")]
        #expect(PromptPaths.quoted(urls) == #"'/tmp/film met spaties.mov' "/tmp/it's.pdf""#)
    }

    @Test func thumbnailsAreSmall() throws {
        let image = try PromptImage.prepare(TestImages.make(width: 1600, height: 800))
        let thumbnail = try #require(image.thumbnail(maxPixelSize: 96))
        #expect(thumbnail.width == 96 && thumbnail.height == 48)
    }

    @Test func messagesJoinTheirTextsAndKeepAllImages() throws {
        let images = try TestImages.recorded()
        let joined = UserMessage.joined([
            UserMessage(text: "een", images: [images[0]]), UserMessage(images: [images[1]]), UserMessage(text: "twee"),
        ])
        #expect(joined.text == "een\n\ntwee")
        #expect(joined.images == images)
        #expect(UserMessage(text: "  \n").isEmpty)
        #expect(!UserMessage(images: [images[0]]).isEmpty)
        #expect(UserMessage(text: " hoi \n", images: [images[0]]).trimmed.text == "hoi")
    }

    // MARK: Stdin

    @Test func imagesGoBeforeTheTextLikeTheRecordedProbe() throws {
        let images = try TestImages.recorded()
        #expect(images.count == 2)
        #expect(images.allSatisfy { $0.mediaType == "image/png" })
        #expect(images[0].pixelWidth == 200)
        let recorded = try Fixtures.lines("image-prompt.stdin.jsonl").map { JSONValue.parse($0) }

        let first = StdinMessage.user(UserMessage(
            text: "In one short sentence: which shapes and colours are in the image?", images: [images[0]]))
        #expect(first.hasSuffix("\n"))
        #expect(JSONValue.parse(first) == recorded[0])
        // An image without text has no text block.
        #expect(JSONValue.parse(StdinMessage.user(UserMessage(images: [images[1]]))) == recorded[1])
        // Text alone is what it always was.
        #expect(StdinMessage.user("hoi") == StdinMessage.user(UserMessage(text: "hoi")))
        #expect(StdinMessage.user("hoi").contains(#""content":[{"text":"hoi","type":"text"}]"#)
            || StdinMessage.user("hoi").contains(#""content":[{"type":"text","text":"hoi"}]"#))
    }

    @Test func theLogKeepsNoImageData() throws {
        let image = try #require(TestImages.recorded().first)
        let json = StdinMessage.userJSON(UserMessage(text: "kijk", images: [image]), includeData: false)
        let block = try #require(json["message"]?["content"]?.array?.first)
        #expect(block["source"]?["data"]?.string == "<\(image.data.count) bytes>")
        #expect(SessionLog.short(UserMessage(text: "kijk", images: [image, image])) == "kijk · 2 afbeeldingen")
        #expect(SessionLog.short(UserMessage(images: [image])) == "1 afbeelding")
    }

    // MARK: Reading

    @Test func imageBlocksAreParsedTolerantly() throws {
        let image = try #require(TestImages.recorded().first)
        let good: JSONValue = ["type": "image", "source": ["type": "base64", "media_type": "image/png", "data": .string(image.data.base64EncodedString())]]
        guard case .image(let parsed?) = ContentBlock(good) else {
            Issue.record("no image")
            return
        }
        #expect(parsed.data == image.data)
        #expect(parsed.pixelWidth == 200 && parsed.pixelHeight == 200)
        // Broken data or another kind of source: still an image block, without the image.
        #expect(ContentBlock(["type": "image", "source": ["type": "base64", "data": "%%%"]]) == .image(nil))
        #expect(ContentBlock(["type": "image", "source": ["type": "url", "url": "https://example.com/a.png"]]) == .image(nil))
    }

    @Test func theTranscriptShowsTheImagesWithTheirMessage() throws {
        let entries = TranscriptReader.parse(try Fixtures.lines("transcript-image.jsonl"))
        let kinds = Conversation.from(transcript: entries).items.map(\.kind)
        // The `[Image: source: …]` lines Claude Code adds (`isMeta`) stay out.
        #expect(kinds.count == 4)
        guard case .user(let text, let images) = kinds[0], case .user(let second, let more) = kinds[2] else {
            Issue.record("no user messages: \(kinds)")
            return
        }
        #expect(text == "In one short sentence: which shapes and colours are in the image?")
        #expect(images.count == 1 && images[0].mediaType == "image/png" && images[0].pixelWidth == 200)
        #expect(second.isEmpty)
        #expect(more.count == 1 && more[0].pixelWidth == 120)
        #expect(kinds[1] == .assistant("A blue background with a centered red square."))
    }
}

// MARK: - Sessions

@MainActor
@Suite struct PromptImageSessionTests {
    let fixture = Fixtures.cli("image-prompt.jsonl")

    @Test func aSessionSendsImagesWithItsFirstMessageAndAFollowUp() async throws {
        let h = try await SessionHarness(fixture: fixture)
        let images = try TestImages.recorded()
        let prompt = "In one short sentence: which shapes and colours are in the image?"
        let session = try h.manager.startSession(worktreeId: h.worktreeId, prompt: prompt, images: [images[0]],
                                                 model: .haiku, mode: .acceptEdits)
        let id = try #require(session.id)
        try await h.wait("first turn") { h.status(id) == .idle }
        // Delivered: nothing waits in the database any more.
        #expect(try h.database.pendingImages(sessionId: id).isEmpty)

        h.manager.send(UserMessage(images: [images[1]]), to: id)
        let runtime = try #require(h.manager.runtime(id))
        try await h.wait("second turn") { h.status(id) == .idle && !runtime.turnActive }

        let recorded = try Fixtures.lines("image-prompt.stdin.jsonl").map { JSONValue.parse($0) }
        let sent = h.sentLines.map { JSONValue.parse(String($0.dropFirst(3))) }
        #expect(sent == recorded)
        #expect(runtime.conversation.items.map(\.kind) == [
            .user(prompt, images: [images[0]]),
            .assistant("A blue background with a centered red square."),
            .user("", images: [images[1]]),
            .assistant("A green shape, a circle cut off at the bottom and left edges, on a white background."),
        ])
        // The log has the message without the image data.
        let logged = runtime.log.entries.filter { $0.kind == .user }
        #expect(logged.map(\.summary) == [SessionLog.short(prompt) + " · 1 afbeelding", "1 afbeelding"])
        #expect(logged.allSatisfy { $0.json?.compactText.contains(images[0].data.base64EncodedString()) == false })
        await h.manager.shutdown()
    }

    @Test func queuedImagesSurviveARestart() async throws {
        let h = try await SessionHarness(fixture: fixture, maxParallel: 1, worktreeCount: 2)
        let images = try TestImages.recorded()
        let busy = try h.manager.startSession(worktreeId: h.worktrees[0].id!, prompt: "een", model: .haiku, mode: .acceptEdits).id!
        let waiting = try h.manager.startSession(
            worktreeId: h.worktrees[1].id!, prompt: "kijk", images: [images[0]], model: .haiku, mode: .acceptEdits).id!
        #expect(h.status(waiting) == .queued)
        #expect(try h.database.pendingImages(sessionId: waiting) == [images[0]])
        await h.manager.shutdown()
        _ = busy

        h.restart()
        h.manager.restore()
        try await h.wait("queued session ran") { h.status(waiting) == .idle }
        let line = try #require(h.sentLines.first { $0.contains("kijk") })
        #expect(line.contains(images[0].data.base64EncodedString()))
        #expect(try h.database.pendingImages(sessionId: waiting).isEmpty)
        await h.manager.shutdown()
    }

    @Test func aFollowUpAfterTheIdleStopKeepsItsImages() async throws {
        let h = try await SessionHarness(fixture: Fixtures.cli("basic-two-turns.jsonl"), idleTimeout: .milliseconds(300))
        let images = try TestImages.recorded()
        let id = try h.manager.startSession(worktreeId: h.worktreeId, prompt: "hoi", model: .haiku, mode: .acceptEdits).id!
        try await h.wait("turn done") { h.status(id) == .idle }
        let runtime = try #require(h.manager.runtime(id))
        try await h.wait("idle process stopped") { !runtime.hasProcess }

        // No process: the message waits in the queue, its image in the database.
        h.manager.send(UserMessage(text: "en dit?", images: [images[1]]), to: id)
        try await h.wait("resumed") { h.launches.count == 2 && h.status(id) == .idle }
        let last = try #require(h.sentLines.last)
        #expect(last.contains("en dit?") && last.contains(images[1].data.base64EncodedString()))
        #expect(try h.database.pendingImages(sessionId: id).isEmpty)
        #expect(runtime.conversation.items.contains { $0.kind == .user("en dit?", images: [images[1]]) })
        await h.manager.shutdown()
    }

    @Test func stoppingOrArchivingAQueuedSessionDropsItsImages() async throws {
        let h = try await SessionHarness(fixture: fixture, maxParallel: 1, worktreeCount: 3)
        let images = try TestImages.recorded()
        _ = try h.manager.startSession(worktreeId: h.worktrees[0].id!, prompt: "een", model: .haiku, mode: .acceptEdits)
        let stopped = try h.manager.startSession(
            worktreeId: h.worktrees[1].id!, prompt: "twee", images: images, model: .haiku, mode: .acceptEdits).id!
        let archived = try h.manager.startSession(
            worktreeId: h.worktrees[2].id!, prompt: "drie", images: [images[0]], model: .haiku, mode: .acceptEdits).id!
        #expect(try h.database.pendingImages(sessionId: stopped).count == 2)

        h.manager.stop(stopped)
        h.manager.archive(archived)
        #expect(try h.database.pendingImages(sessionId: stopped).isEmpty)
        #expect(try h.database.pendingImages(sessionId: archived).isEmpty)
        await h.manager.shutdown()
    }

    @Test func pendingImagesGoWithTheirSession() throws {
        let database = try AppDatabase.inMemory()
        let repo = try database.insert(Repo(name: "r", path: "/tmp/r", remote: nil, defaultBranch: "main", worktreeRoot: "/tmp/wt",
                                            portRangeStart: 3001, portRangeEnd: 3002))
        let worktree = try database.insert(Worktree(repoId: repo.id!, path: "/tmp/wt/a", branch: "a", baseBranch: "main", port: nil,
                                                    setupState: .skipped))
        let session = try database.insert(Session(worktreeId: worktree.id!, title: "t", model: .haiku, permissionMode: .default))
        let image = PromptImage(mediaType: "image/png", data: Data([1, 2, 3]), pixelWidth: 1, pixelHeight: 1)
        try database.appendPendingImages([image, image], sessionId: session.id!)
        let read = try database.pendingImages(sessionId: session.id!)
        #expect(read.map(\.data) == [image.data, image.data])
        #expect(read.map(\.mediaType) == ["image/png", "image/png"])
        try database.deleteRepo(id: repo.id!)
        #expect(try database.pendingImages(sessionId: session.id!).isEmpty)
    }
}

// MARK: - Orchestrator

@MainActor
@Suite struct PromptImageOrchestratorTests {
    @Test func theOrchestratorSeesTheImagesOfAGoalAndKnowsItsSubtasksDoNot() async throws {
        let h = try await OrchestratorHarness()
        let images = try TestImages.recorded()
        let goal = try await h.orchestrator.startGoal(repoId: h.repoId, text: "Maak het zo", images: [images[0]])
        let sessionId = try #require(goal.sessionId)
        try await h.wait("first turn of the orchestrator") { h.idle(sessionId) }
        let first = try #require(h.sentLines.first { $0.contains("Maak het zo") })
        #expect(first.contains(images[0].data.base64EncodedString()))
        #expect(first.contains("Alleen jij ziet ze"))
        let item = try #require(h.manager.runtime(sessionId)?.conversation.items.first)
        guard case .user(_, let shown) = item.kind else {
            Issue.record("no user message")
            return
        }
        #expect(shown == [images[0]])
        await h.manager.shutdown()
    }

    @Test func textsWithoutImagesStayTheSame() {
        #expect(!OrchestratorText.firstMessage(goal: "Doel", digest: "-").contains("afbeeldingen"))
        #expect(OrchestratorText.planRevision("Korter", images: 1).contains("Alleen jij ziet ze"))
        #expect(!OrchestratorText.planRevision("Korter").contains("Alleen jij ziet ze"))
    }
}
