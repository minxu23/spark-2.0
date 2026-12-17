import CryptoKit
import Foundation
import SQLite3

// Disposable, local only. The caller checks the source bytes before any lookup.
final class LibraryDiskIndex {
    private var db: OpaquePointer?
    init?(_ directory: URL?, location: LibraryLocation) {
        guard let directory else {return nil}
        do {
            try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true,
                                                     attributes:[.posixPermissions:0o700])
        } catch {return nil}
        guard let real=try? LibraryLocation(directory) else {return nil}
        let url=real.folder.appendingPathComponent(LibraryWriter.hash(location.storageID)+".sqlite")
        guard sqlite3_open_v2(url.path,&db,SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOFOLLOW,nil)==SQLITE_OK,
              execute("CREATE TABLE IF NOT EXISTS cache (k TEXT PRIMARY KEY, data BLOB, checksum BLOB)"),
              execute("BEGIN IMMEDIATE") else {return nil}
        _=execute("CREATE TEMP TABLE used(k TEXT PRIMARY KEY)")
    }
    deinit {sqlite3_close(db)}
    private func execute(_ sql:String) -> Bool {sqlite3_exec(db,sql,nil,nil,nil)==SQLITE_OK}
    func finish() {
        if execute("DELETE FROM cache WHERE k NOT IN (SELECT k FROM used)") { _=execute("COMMIT") }
    }
    func cached<T:Codable>(_ id:String, _ build:()->T) -> (T,Bool) {
        let key=LibraryWriter.hash("v1:"+id)
        var statement:OpaquePointer?
        _=execute("INSERT OR IGNORE INTO used VALUES ('"+key+"')")
        if sqlite3_prepare_v2(db,"SELECT data,checksum FROM cache WHERE k='"+key+"'",-1,&statement,nil)==SQLITE_OK {
            defer {sqlite3_finalize(statement)}
            if sqlite3_step(statement)==SQLITE_ROW,let ptr=sqlite3_column_blob(statement,0),
               let check=sqlite3_column_blob(statement,1),sqlite3_column_bytes(statement,1)==32 {
                let data=Data(bytes:ptr,count:Int(sqlite3_column_bytes(statement,0)))
                if Data(SHA256.hash(data:data))==Data(bytes:check,count:32),
                   let decoded=try? PropertyListDecoder().decode(T.self,from:data) {return (decoded,true)}
            }
        }
        let value=build()
        if let data=try? PropertyListEncoder().encode(value),
           sqlite3_prepare_v2(db,"INSERT OR REPLACE INTO cache VALUES ('"+key+"',?,?)",-1,&statement,nil)==SQLITE_OK {
            data.withUnsafeBytes { bytes in
                SHA256.hash(data:data).withUnsafeBytes { digest in
                    sqlite3_bind_blob(statement,1,bytes.baseAddress,Int32(bytes.count),nil)
                    sqlite3_bind_blob(statement,2,digest.baseAddress,32,nil)
                    _=sqlite3_step(statement)
                    sqlite3_finalize(statement)
                }
            }
        }
        return (value,false)
    }
}
