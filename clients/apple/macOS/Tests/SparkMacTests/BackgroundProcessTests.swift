// Run only against an isolated development bundle. No production preference domain is used.
import Foundation
import Testing
@testable import SparkMac
import Darwin

private struct AgentDefinition: Codable {
    var Label: String
    var BundleProgram: String?
    var ProgramArguments: [String]
    var StartInterval: Int
    let ProcessType: String
    var EnvironmentVariables: [String:String]?
}

private struct ProbeError: Error { let operation: String }

@discardableResult
private func execute(_ executable: String, _ arguments: [String], success: Bool = true) throws -> String {
    let process = Process()
    let pipe = Pipe()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    process.standardOutput = pipe
    process.standardError = pipe
    try process.run()
    let response = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    process.waitUntilExit()
    guard success == (process.terminationStatus == 0) else {
        throw ProbeError(operation:executable + " " + (arguments.first ?? "") + " status " + String(process.terminationStatus))
    }
    return response
}

@Test(.enabled(if:ProcessInfo.processInfo.environment["SPARK_BACKGROUND_BUNDLE"] != nil))
@MainActor func backgroundProcess() async throws {
    let source = try #require(ProcessInfo.processInfo.environment["SPARK_BACKGROUND_BUNDLE"])
    let fm = FileManager.default
    let label = "local.spark2.test." + UUID().uuidString.lowercased()
    let root = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(label)
    let library = root.appendingPathComponent("Library", isDirectory:true)
    let spark = library.appendingPathComponent("Spark")
    try fm.createDirectory(at:spark,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
    let app = root.appendingPathComponent("Test.app")
    try fm.copyItem(at:URL(fileURLWithPath:source),to:app)
    let info = app.appendingPathComponent("Contents/Info.plist")
    try execute("/usr/bin/plutil",["-replace","CFBundleIdentifier","-string",label,info.path])
    try execute("/usr/bin/codesign",["--force","--sign","-",app.path])
    guard Bundle(url:app)?.bundleIdentifier == label else {throw ProbeError(operation:"bundle identity")}
    let binary = app.appendingPathComponent("Contents/MacOS/SparkMac")
    let domain = "gui/" + String(getuid())
    let id = domain + "/" + label
    let definition = root.appendingPathComponent(label+".plist")
    let plist = app.appendingPathComponent("Contents/Library/LaunchAgents/local.spark2.refresh.plist")
    var config = try PropertyListDecoder().decode(AgentDefinition.self,from:Data(contentsOf:plist))
    try #require(config.BundleProgram == "Contents/MacOS/SparkMac")
    try #require(config.ProgramArguments == ["SparkMac","--refresh-subscriptions"])
    try #require(config.StartInterval == 3600)
    config.Label = label
    config.BundleProgram = nil
    config.ProgramArguments[0] = binary.path
    config.StartInterval = 12
    config.EnvironmentVariables = ["SPARK_NO_BROWSER":"1"]
    let encoder = PropertyListEncoder()
    encoder.outputFormat = .xml
    try encoder.encode(config).write(to:definition)
    let suite = UserDefaults(suiteName:label)!
    let location = try LibraryLocation(library)
    let target = try JSONEncoder().encode(location)
    let decoded = try JSONDecoder().decode(LibraryLocation.self,from:target)
    _ = try await LocalLibrary.load(LocalLibrary.scan(decoded))
    let feed = Subscription(title:"Swift",kind:"信息",url:try #require(URL(string:"https://www.swift.org/atom.xml")),automatic:true)
    let marker = "spark2.subscriptions." + LibraryWriter.hash(location.storageID) + ".outcome." + feed.id.uuidString
    let key = "spark2.subscriptions." + LibraryWriter.hash(location.storageID)
    suite.set(try JSONEncoder().encode([feed]),forKey:key)
    let launch = "/bin/launchctl"
    try BackgroundRefresh.configure(true,library:location,defaults:suite) { enabled in
        try #require(enabled)
        try execute(launch,["bootstrap",domain,definition.path])
    }
    var registered = true
    defer { if registered {_ = try? execute(launch,["bootout",id])} }
    guard suite.synchronize() else {throw ProbeError(operation:"seed")}
    func count() -> Int {
        fm.enumerator(atPath:spark.path)?.compactMap { $0 as? String }.filter{$0.hasSuffix(".md")}.count ?? 0
    }
    func runs(_ details:String) -> Int {
        let value = details.components(separatedBy:"runs = ").dropFirst().first ?? "0"
        return Int(value.prefix(while:{$0.isNumber})) ?? 0
    }
    for _ in 0..<65 {
        try await Task.sleep(for:.seconds(1))
        if count() > 0 && suite.data(forKey:marker) != nil {break}
    }
    let total = count()
    let first = runs(try execute(launch,["print",id]))
    print("Background enabled",first,total)
    guard first > 0, total > 0, suite.data(forKey:marker) != nil else {throw ProbeError(operation:"no timer result")}
    // Keep the timer alive for one invocation after revocation, simulating a delayed unload.
    try BackgroundRefresh.configure(false,library:location,defaults:suite) { enabled in
        try #require(!enabled)
        try #require(BackgroundRefresh.target(suite) == nil)
    }
    suite.removeObject(forKey:marker)
    guard suite.synchronize() else {throw ProbeError(operation:"disable")}
    let baseline = runs(try execute(launch,["print",id]))
    func finished() throws -> Bool {
        let state = try execute(launch,["print",id])
        return runs(state) > baseline && state.contains("state = not running") && state.contains("last exit code = 0")
    }
    for _ in 0..<40 {
        try await Task.sleep(for:.seconds(1))
        if try finished() { break }
    }
    guard try finished(), count() == total, suite.data(forKey:marker) == nil else {
        throw ProbeError(operation:"disabled worker")
    }
    try execute(launch,["bootout",id])
    registered = false
    try execute(launch,["print",id],success:false)
    print("Background disabled and temporary job unloaded")
}
