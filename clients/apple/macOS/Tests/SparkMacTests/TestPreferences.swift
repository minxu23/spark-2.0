import Foundation

/// 测试偏好的存放位置。直接用名称建偏好域，会在 ~/Library/Preferences 里留下文件，
/// 调用 removePersistentDomain 也不一定删掉。改用绝对路径后，文件只写进临时目录，
/// 测试进程正常退出时一并删除。
private let testPreferencesFolder: URL = {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("SparkTestPreferences-\(UUID().uuidString)", isDirectory: true)
    try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    atexit { try? FileManager.default.removeItem(at: testPreferencesFolder) }
    return folder
}()

/// 把测试用的偏好域名称换成临时目录里的绝对路径，同一名称始终对应同一份偏好。
func testSuite(_ name: String) -> String {
    testPreferencesFolder.appendingPathComponent(name).path
}
