import AppKit
import ApplicationServices
import Testing
@testable import Findr

@MainActor
struct NativeUploadPickerTests {
    private func dialog() -> UploadDialog {
        _ = NSApplication.shared
        return UploadDialog(application: .current,
                            element: AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier))
    }

    private func selectFixture(in model: BrowserFilePickerModel) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("native-upload.txt")
        try Data("Native upload fixture".utf8).write(to: file)
        model.navigate(folder)
        let row = try #require(model.rows.first { $0.name == file.lastPathComponent })
        model.selection = [row.id]
        return folder
    }

    @Test func nativeDialogsUseTheFolderPickerAndChooseThroughTheOriginalDialog() throws {
        let controller = BrowserUploadController()
        defer { controller.useUploadDialog(nil) }
        var chosen: URL?
        controller.useUploadDialog(dialog(), choose: { url, done in chosen = url; done(.success(())) },
                                   cancel: { done in done(.success(())) })
        let model = try #require(controller.model)
        #expect(controller.hasSession)
        #expect(!controller.hasBrowserSession)
        #expect(model.destination == NSRunningApplication.current.localizedName)
        #expect(!model.request.multiple)
        let folder = try selectFixture(in: model)
        defer { try? FileManager.default.removeItem(at: folder) }
        let selected = try #require(model.selectedFiles.first)
        controller.choose()
        #expect(chosen == selected)
        #expect(!controller.hasSession)
    }

    @Test func finderFallbackAndShortcutPreserveTheNativePickerSearch() throws {
        let controller = BrowserUploadController()
        defer { controller.useUploadDialog(nil) }
        let target = dialog()
        let choose: (URL, @escaping (Result<Void, Error>) -> Void) -> Void = { _, _ in }
        let cancel: (@escaping (Result<Void, Error>) -> Void) -> Void = { _ in }
        controller.useUploadDialog(target, choose: choose, cancel: cancel)
        let model = try #require(controller.model)
        model.search.text = "invoice pdf"
        controller.useFinder()
        #expect(controller.hasSession)
        #expect(controller.window?.isVisible == false)
        controller.useUploadDialog(target, choose: choose, cancel: cancel)
        #expect(controller.window?.isVisible == false, "Observing the same dialog must not reopen Leaf over Finder")
        controller.toggle()
        #expect(controller.window?.isVisible == true)
        #expect(controller.model === model)
        #expect(model.search.text == "invoice pdf")
    }

    @Test func nativeCancelClosesBothPickersButHandoffFailureKeepsLeafAvailable() throws {
        let controller = BrowserUploadController()
        defer { controller.useUploadDialog(nil) }
        var cancellations = 0
        controller.useUploadDialog(dialog(), choose: { _, done in done(.failure(CocoaError(.fileReadNoSuchFile))) },
                                   cancel: { done in cancellations += 1; done(.success(())) })
        let model = try #require(controller.model)
        let folder = try selectFixture(in: model)
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(model.canChoose)
        controller.choose()
        #expect(controller.hasSession)
        #expect(model.error != nil)
        #expect(!model.exporting)
        #expect(controller.window?.level == .normal)
        controller.cancel()
        #expect(cancellations == 1)
        #expect(!controller.hasSession)
    }

    @Test func duplicateChooseAndLateCompletionCannotAffectANewDialog() throws {
        let controller = BrowserUploadController()
        defer { controller.useUploadDialog(nil) }
        var finish: ((Result<Void, Error>) -> Void)?
        var choices = 0
        controller.useUploadDialog(dialog(), choose: { _, done in choices += 1; finish = done }, cancel: { _ in })
        let model = try #require(controller.model)
        let folder = try selectFixture(in: model)
        defer { try? FileManager.default.removeItem(at: folder) }
        controller.choose()
        controller.choose()
        #expect(choices == 1)
        #expect(controller.window?.isVisible == true)
        #expect(controller.window?.level == .floating)
        controller.useUploadDialog(nil)
        controller.useUploadDialog(dialog(), choose: { _, _ in }, cancel: { _ in })
        let nextModel = try #require(controller.model)
        finish?(.success(()))
        #expect(controller.hasSession)
        #expect(controller.model === nextModel)
    }
}
