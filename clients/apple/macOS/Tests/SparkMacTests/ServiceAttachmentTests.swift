import Foundation
import Testing
@testable import SparkMac

struct ServiceAttachmentTests {
    @Test func limitsNamesAndChecksums() throws {
        let root = try WorkflowTests().root()
        let full = try file("exact.pdf",Data(repeating:1,count:ServiceAttachments.maximumBytes),in:root)
        let extra = try file("extra.txt",Data([2]),in:root)
        let selection = try ServiceAttachments(selected:[full])
        #expect(selection.byteCount == ServiceAttachments.maximumBytes)
        #expect(throws:ServiceAttachments.Rejection.capacity) { try ServiceAttachments(selected:[full,extra]) }
        #expect(throws:ServiceAttachments.Rejection.capacity) {
            try ServiceAttachments(selected:Array(repeating:extra,count:33))
        }
        let largeWire = try #require(selection.payload.first)
        let small = try ServiceAttachments(selected:[extra])
        let smallWire = try #require(small.payload.first)
        let fullWire = try wire(largeWire)
        let candidate = try wire(smallWire)
        #expect(try ServiceAttachments(received:[fullWire]).fingerprint == selection.fingerprint)
        #expect(throws:ServiceAttachments.Rejection.capacity) {
            try ServiceAttachments(received:[fullWire,candidate])
        }
        #expect(throws:ServiceAttachments.Rejection.checksum) {
            try ServiceAttachments(received:[.init(name:"extra.txt",data:candidate.data,sha256:String(repeating:"0",count:64))])
        }
        #expect(throws:ServiceAttachments.Rejection.invalidData) {
            try ServiceAttachments(received:[.init(name:"extra.txt",data:"???=",sha256:candidate.sha256)])
        }
        for unsafe in ["../outside","a:b","a\\b",".hidden","",String(repeating:"a",count:181)] {
            #expect(throws:ServiceAttachments.Rejection.name) {
                try ServiceAttachments(received:[.init(name:unsafe,data:candidate.data,sha256:candidate.sha256)])
            }
        }
        #expect(throws:ServiceAttachments.Rejection.name) {
            try ServiceAttachments(received:[candidate,.init(name:"EXTRA.TXT",data:candidate.data,sha256:candidate.sha256)])
        }
        let alias = root.appendingPathComponent("alias.txt")
        try FileManager.default.createSymbolicLink(at:alias,withDestinationURL:extra)
        #expect(throws:ServiceAttachments.Rejection.unsafeFile) { try ServiceAttachments(selected:[alias]) }
        let empty = try file("empty.txt",Data(),in:root)
        #expect(throws:ServiceAttachments.Rejection.invalidData) { try ServiceAttachments(selected:[empty]) }
    }

    @Test func systemRootAliasesAndLinkedSubfolders() throws {
        let physical = URL(fileURLWithPath:"/private/tmp/ServiceAttachment-\(UUID())",isDirectory:true)
        try FileManager.default.createDirectory(at:physical,withIntermediateDirectories:false)
        _ = try file("ordinary.pdf",Data([1,2,3]),in:physical)
        let aliasRoot = URL(fileURLWithPath:"/tmp/\(physical.lastPathComponent)",isDirectory:true)
        let alias = aliasRoot.appendingPathComponent("ordinary.pdf")
        let fromSystemAlias = try ServiceAttachments(selected:[alias])
        #expect(fromSystemAlias.items.first?.bytes == Data([1,2,3]))
        let link = physical.appendingPathComponent("linked",isDirectory:true)
        try FileManager.default.createSymbolicLink(at:link,withDestinationURL:physical)
        #expect(throws:ServiceAttachments.Rejection.unsafeFile) {
            try ServiceAttachments(selected:[link.appendingPathComponent("ordinary.pdf")])
        }
        let aliasedLink = aliasRoot.appendingPathComponent("linked",isDirectory:true)
        #expect(throws:ServiceAttachments.Rejection.unsafeFile) {
            try ServiceAttachments(selected:[aliasedLink.appendingPathComponent("ordinary.pdf")])
        }
    }

    @MainActor
    @Test func indentedHeadingsAndTabContinuationsStayPrivate() {
        let article = Article(id:"private",kind:"随手记",source:"",title:"普通标题",summary:"",sections:[
            "原句 ==划线==[^note-1]\n\n## 读后感\n私人开头\n   # 感想中的一级标题\n后续私密内容",
            "## 正文\n还可发送的原文\n[^note-1]: 私人脚注\n\t单制表符脚注续行",
            "- 备注：私人备注\n\t单制表符备注续行\n\n## 后记\n最后一段"
        ])
        let body = ServiceSync.Outgoing(article).body
        for secret in ["私人开头","感想中的一级标题","后续私密内容","私人脚注","脚注续行","私人备注","备注续行"] {
            #expect(!body.contains(secret))
        }
        for publicText in ["原句 划线","还可发送的原文","## 后记","最后一段"] {
            #expect(body.contains(publicText))
        }
    }

    @MainActor @Test func serviceAddressScopesReceiptsAndDownloadPaths() async throws {
        let (firstSpace, first) = try await fixture()
        let otherSpace = Space()
        let otherAPI = try connection(to:otherSpace,address:"https://other.example.invalid")
        let other = ServiceSync(link:.init(api:otherAPI,info:first.link.info),library:first.library,book:first.book)
        let article = Article(id:"same-local-id",kind:"随手记",source:"",title:"题目",summary:"",sections:["正文"])
        let initial = try await first.send(article)
        let independent = try await other.send(article)
        #expect(initial.rev == 1 && independent.rev == 1)
        #expect(initial.id != independent.id)
        #expect(await firstSpace.writes.count == 1)
        #expect(await otherSpace.writes.count == 1)
        for api in [first.link.api,other.link.api] {
            _ = try await api.save(id:"same-id",base:0,title:"题目",body:"相同内容",request:"create-same-id")
        }
        let preview = try first.previewDownload(await first.link.api.read("same-id"))
        await #expect(throws:LibraryIssue.changed) { _ = try await other.confirmDownload(preview) }
        let firstPath = try await first.confirmDownload(preview).path
        let otherPath = try await other.confirmDownload(other.previewDownload(await otherAPI.read("same-id"))).path
        #expect(firstPath != otherPath)
        let sameAPI = try connection(to:otherSpace,address:"https://OTHER.example.invalid:443/")
        let sameAddress = ServiceSync(link:.init(api:sameAPI,info:first.link.info),library:first.library,book:first.book)
        #expect(try await sameAddress.confirmDownload(sameAddress.previewDownload(await sameAPI.read("same-id"))).path == otherPath)
        let member = ServiceConnection.Info(version:1,workspace:first.link.id,service:"team",member:"other-member",
                                            role:"member",paired:false,episode:false,remaining:0)
        let otherMember = ServiceSync(link:.init(api:first.link.api,info:member),library:first.library,book:first.book)
        let memberDoc = ServiceConnection.Document(id:"same-id",owner:member.member,title:"题目",rev:1,
                                                   body:"相同内容",archived:false)
        let memberPath = try otherMember.accept(memberDoc).path
        #expect(memberPath != firstPath)
    }

    @MainActor @Test func identicalAttachmentsStayIsolatedAcrossAccounts() async throws {
        let (firstSpace, first) = try await fixture()
        let root = first.library.location
        let bytes = Data("合成附件".utf8)
        let selected = try ServiceAttachments(selected:[file("sample.txt",bytes,in:root.folder)])
        let accounts = [
            first,
            ServiceSync(link:.init(api:try connection(to:Space(),address:"https://other.example.invalid"),
                                   info:first.link.info),library:first.library,book:first.book),
            ServiceSync(link:.init(api:try connection(to:Space(),address:"http://127.0.0.1"),
                                   info:.init(version:1,workspace:"other-space",service:"team",member:"owner",
                                              role:"owner",paired:false,episode:false,remaining:0)),
                        library:first.library,book:first.book),
            ServiceSync(link:.init(api:try connection(to:Space(owner:"other-member"),address:"http://127.0.0.1"),
                                   info:.init(version:1,workspace:first.link.id,service:"team",member:"other-member",
                                              role:"member",paired:false,episode:false,remaining:0)),
                        library:first.library,book:first.book)
        ]
        let id = "same-id"
        var copies = [ServiceSync.SavedDownload]()
        var previews = [ServiceSync.Download]()
        for sync in accounts {
            let api = sync.link.api
            _ = try await api.save(id:id,base:0,title:"同名笔记",body:"相同内容",request:"create",attachments:selected)
            let preview = try sync.previewDownload(await api.read(id))
            previews.append(preview)
            copies.append(try await sync.confirmDownload(preview))
        }
        #expect(Set(copies.map(\.path)).count == accounts.count)
        let folders = copies.compactMap(\.attachmentFolder)
        #expect(Set(folders).count == accounts.count)
        let files = try folders.map { folder in
            try #require(FileManager.default.contentsOfDirectory(at:folder,includingPropertiesForKeys:nil).first)
        }
        for (copy,file) in zip(copies,files) {
            #expect(try Data(contentsOf:file) == bytes)
            let link = file.deletingLastPathComponent().lastPathComponent + "/" + file.lastPathComponent
            #expect(try LibraryWriter.latest(root,path:copy.path).contains(link))
        }
        let firstPreview = try #require(previews.first)
        let firstFile = try #require(files.first)
        try Data("本地修改".utf8).write(to:firstFile,options:.atomic)
        await #expect(throws:LibraryWriter.Conflict.self) { _ = try await first.confirmDownload(firstPreview) }
        for index in accounts.indices.dropFirst() {
            let sync = accounts[index]
            await #expect(throws:LibraryIssue.changed) { _ = try await sync.confirmDownload(firstPreview) }
            #expect(try await sync.confirmDownload(previews[index]).attachmentFolder == copies[index].attachmentFolder)
            #expect(try Data(contentsOf:files[index]) == bytes)
        }
        await firstSpace.nextRead(.wrongDocument)
        await #expect(throws:ServiceConnection.Failure.self) { _ = try await first.confirmDownload(firstPreview) }
    }

    @MainActor @Test func bodyOnlyRetryRequiresFullAttachmentReadback() async throws {
        let (server, sync) = try await fixture()
        let fileURL = try file("kept.txt",Data("keep attachments".utf8),in:sync.library.location.folder)
        let selected = try ServiceAttachments(selected:[fileURL])
        var article = Article(id:"retry",kind:"随手记",source:"",title:"题目",summary:"",sections:["初稿"])
        let first = try await sync.send(.init(article),attachments:selected)
        article.sections = ["正文更新"]
        await server.nextRead(.omitManifest)
        await #expect(throws:ServiceConnection.Failure.self) { _ = try await sync.send(article) }
        let replay = try await sync.send(article)
        #expect(replay.id == first.id && replay.rev == 2)
        let writes = await server.writes
        #expect(writes.count == 3)
        #expect(writes[1] == writes[2] && writes[1].attachments == nil)
        await server.nextRead(.omitManifest)
        await #expect(throws:ServiceConnection.Failure.self) { _ = try await sync.send(article) }
        await server.nextRead(.dropAttachments)
        await #expect(throws:ServiceConnection.Failure.self) { _ = try await sync.send(article) }
        #expect(await server.writes.count == 3)
        #expect(try await sync.link.api.read(first.id).attachments?.map(\.name) == ["kept.txt"])

        let empty = Article(id:"empty-manifest",kind:"随手记",source:"",title:"题目",summary:"",sections:["正文"])
        await server.nextRead(.omitManifest)
        await #expect(throws:ServiceConnection.Failure.self) { _ = try await sync.send(empty) }
        #expect(try await sync.send(empty).rev == 1)
    }

    @MainActor @Test func explicitUploadRetryAndConsent() async throws {
        let (server, sync) = try await fixture()
        let location = sync.library.location
        let api = sync.link.api
        let first = try file("a.pdf",Data([1,2,3]),in:location.folder)
        let second = try file("b.txt",Data([4,5]),in:location.folder)
        _ = try file("unselected.txt",Data("unselected attachment".utf8),in:location.folder)
        let selection = try ServiceAttachments(selected:[second,first])
        var article = Article(id:"note-1",kind:"随手记",source:"personal source",title:"预览标题",summary:"personal summary",
                              sections:["公开 ==划线原句==[^note-1]", "- 备注：私人备注", "## 读后感", "我的感想",
                                        "## 正文", "正文后段", "[^note-1]: 私人批注\n    批注续行"])
        article.tags = ["private tag"]
        article.remark = "private remark"
        article.wasStarred = true
        article.wasLater = true
        article.excerpts = [.init(text:"划线原句",comment:"journal comment")]
        let plan = ServiceSync.Outgoing(article)
        #expect(plan.body.contains("公开 划线原句"))
        #expect(plan.body.contains("正文后段"))
        for secret in ["==","[^note-","私人","我的感想","批注续行"] { #expect(!plan.body.contains(secret)) }
        await server.loseNextReceipt()
        await #expect(throws:URLError.self) { _ = try await sync.send(plan,attachments:selection) }
        let reopened = ServiceSync(link:sync.link,library:sync.library,book:SyncReceipts(nil))
        let reordered = try ServiceAttachments(selected:[first,second])
        let sent = try await reopened.send(plan,attachments:reordered)
        #expect(sent.rev == 1)
        let requests = await server.writes
        #expect(requests.count == 2)
        #expect(requests[0] == requests[1])
        #expect(requests[0].attachments?.map(\.name) == ["a.pdf","b.txt"])
        #expect(try await reopened.send(plan,attachments:selection).rev == 1)
        let original = try await api.read(sent.id)
        #expect(original.body == plan.body)
        #expect(try ServiceAttachments(received:original.attachments ?? []).fingerprint == selection.fingerprint)

        article.sections.append("仅编辑正文")
        let bodyOnly = try await reopened.send(article)
        #expect(bodyOnly.rev == 2)
        #expect(await server.writes.last?.attachments == nil)
        #expect(try await api.read(sent.id).attachments?.count == 2)

        let subset = try ServiceAttachments(selected:[first])
        await #expect(throws:LibraryWriter.Failure.self) { _ = try await reopened.send(.init(article),attachments:subset) }
        #expect(await server.writes.count == 3)
        #expect(try await api.read(sent.id).attachments?.count == 2)
        let replacement = try await reopened.send(.init(article),attachments:subset,replacingAttachments:true)
        #expect(replacement.rev == 3)
        #expect(try await api.read(sent.id).attachments?.map(\.name) == ["a.pdf"])

        // The old initializer and body-only save callers retain their signatures.
        let metadata = ServiceConnection.Document(id:sent.id,owner:"owner",title:"预览标题",rev:3,body:nil,archived:false)
        #expect(metadata.attachments == nil)
        _ = try await api.save(id:sent.id,base:3,title:"远端编辑",body:"远端正文",request:"other-editor")
        #expect(try await api.read(sent.id).attachments?.map(\.name) == ["a.pdf"])
        article.sections = ["本机另改"]
        await #expect(throws:ServiceConnection.Failure.self) {
            _ = try await reopened.send(.init(article),attachments:selection,replacingAttachments:true)
        }
        #expect(try await api.read(sent.id).body == "远端正文")
        #expect(article.sections == ["本机另改"])

        let remoteOnly = try ServiceAttachments(received:original.attachments ?? [])
        await #expect(throws:ServiceConnection.Failure.self) {
            _ = try await api.save(id:"different",base:0,title:"copy",body:"body",request:"remote-only",attachments:remoteOnly)
        }
    }

    @MainActor @Test func downloadPreviewReopenAndConflicts() async throws {
        let (_, sync) = try await fixture()
        let root = sync.library.location
        let api = sync.link.api
        let selected = try ServiceAttachments(selected:[file("original.pdf",Data([5,6,7]),in:root.folder)])
        _ = try await api.save(id:"doc",base:0,title:"原题",body:"原文",request:"create",attachments:selected)
        let doc = try await api.read("doc")
        let plan = try sync.previewDownload(doc)
        let parent = root.folder.appendingPathComponent(sync.library.prefix + "笔记/服务同步")
        #expect(plan.attachments.items.map(\.sha256) == selected.items.map(\.sha256))
        #expect(!FileManager.default.fileExists(atPath:parent.path))
        #expect(throws:LibraryWriter.Failure.self) { try sync.accept(doc) }
        await #expect(throws:LibraryIssue.changed) {
            _ = try await sync.confirmDownload(plan) { throw LibraryIssue.changed }
        }
        #expect(!FileManager.default.fileExists(atPath:parent.path))
        let saved = try await sync.confirmDownload(plan)
        let path = saved.path
        #expect(path.hasPrefix(sync.library.prefix + "笔记/服务同步/原题（服务副本）"))
        let folder = try #require(saved.attachmentFolder)
        let names = try FileManager.default.contentsOfDirectory(atPath:folder.path)
        let attachment = folder.appendingPathComponent(try #require(names.first))
        #expect(names.count == 1)
        #expect(try Data(contentsOf:attachment) == Data([5,6,7]))
        let reopened = ServiceSync(link:sync.link,library:sync.library,book:SyncReceipts(nil))
        #expect(try await reopened.confirmDownload(plan).attachmentFolder == folder)
        #expect(try LibraryWriter.latest(root,path:path).contains("## 服务同步附件"))
        let indexed = try await LocalLibrary.load(LocalLibrary.scan(root))
        #expect(indexed.asset(attachment.path.replacingOccurrences(of:root.folder.path + "/",with:"")) != nil)

        _ = try await api.save(id:"doc",base:1,title:"改名",body:"原文",request:"rename")
        await #expect(throws:ServiceConnection.Failure.self) { _ = try await sync.confirmDownload(plan) }
        let renamed = try sync.previewDownload(await api.read("doc"))
        let unverified = ServiceSync(link:sync.link,library:sync.library,book:SyncReceipts(nil))
        await #expect(throws:LibraryWriter.Conflict.self) { _ = try await unverified.confirmDownload(renamed) }
        #expect(try await sync.confirmDownload(renamed).path == path)
        let text = try LibraryWriter.latest(root,path:path)
        #expect(text.contains("改名"))
        let noReceipt = ServiceSync(link:sync.link,library:sync.library,book:SyncReceipts(nil))
        let editedAttachment = Data([8,9,10])
        try editedAttachment.write(to:attachment,options:.atomic)
        await #expect(throws:LibraryWriter.Conflict.self) { _ = try await sync.confirmDownload(renamed) }
        await #expect(throws:LibraryWriter.Conflict.self) { _ = try await noReceipt.confirmDownload(renamed) }
        try LibraryWriter.write(root,path:path,text:text + "\n本机离线编辑",expected:text)
        _ = try await api.save(id:"doc",base:2,title:"改名",body:"远端离线编辑",request:"offline-edit")
        let changed = try sync.previewDownload(await api.read("doc"))
        await #expect(throws:LibraryWriter.Conflict.self) { _ = try await sync.confirmDownload(changed) }
        let copy = try await sync.confirmDownload(changed,separateCopy:true)
        #expect(copy.path != path)
        #expect(try LibraryWriter.latest(root,path:path).contains("本机离线编辑"))
        #expect(try Data(contentsOf:attachment) == editedAttachment)
        #expect(try LibraryWriter.latest(root,path:copy.path).contains("远端离线编辑"))
        #expect(try await sync.confirmDownload(changed,separateCopy:true).path == copy.path)
        let afterReopen = ServiceSync(link:sync.link,library:sync.library,book:SyncReceipts(nil))
        #expect(try await afterReopen.confirmDownload(changed,separateCopy:true).path == copy.path)
        #expect(try FileManager.default.contentsOfDirectory(atPath:parent.path).filter { $0.hasSuffix(".md") }.count == 2)
        let recoveredFolder = try #require(copy.attachmentFolder)
        let recovered = try #require(FileManager.default.contentsOfDirectory(at:recoveredFolder,includingPropertiesForKeys:nil).first)
        #expect(try Data(contentsOf:recovered) == Data([5,6,7]))
        #expect(try await api.read("doc").body == "远端离线编辑")

        let _: ServiceConnection.Revision = try await api.call("archive",["id":"doc","rev":3])
        await #expect(throws:ServiceConnection.Failure.self) { _ = try await sync.confirmDownload(changed,separateCopy:true) }
        let _: ServiceConnection.Revision = try await api.call("restore",["id":"doc","rev":4])
        await #expect(throws:ServiceConnection.Failure.self) { _ = try await sync.confirmDownload(changed,separateCopy:true) }
        let restored = try sync.previewDownload(await api.read("doc"))
        #expect(restored.revision == 5)
        #expect(restored.attachments.fingerprint == selected.fingerprint)
    }

    @MainActor @Test func legacyHashCopyIsReusedWithItsOriginalAttachmentFolder() async throws {
        let (_, sync) = try await fixture()
        let root = sync.library.location
        let selected = try ServiceAttachments(selected:[file("legacy.pdf",Data([1,2,3]),in:root.folder)])
        let api = sync.link.api
        _ = try await api.save(id:"legacy",base:0,title:"旧标题",body:"旧副本",request:"create",attachments:selected)
        let plan = try sync.previewDownload(await api.read("legacy"))
        func digest(_ parts: [String]) -> String {
            LibraryWriter.hash(parts.map { "\($0.utf8.count):\($0)" }.joined())
        }
        let account = digest([root.storageID,"http://127.0.0.1",sync.link.id,sync.link.info.member])
        let prefix = sync.library.prefix + "笔记/服务同步/"
        let path = prefix + digest([account,plan.id]) + ".md"
        let bundle = try #require(plan.attachments.bundle(beside:path))
        let first = try #require(plan.attachments.items.first)
        #expect(plan.attachments.placing("![图](<\(AttachmentText.address(first.name))>)",in:bundle)
                == "![图](<\(bundle.folder)/\(bundle.files[0].name)>)")
        let oldText = """
        ---
        title: "旧标题"
        kind: 随手记
        source: Spark Team
        sync_revision: 1
        sync_digest: \(LibraryWriter.hash(plan.body))
        ---

        """ + plan.body + plan.attachments.markdown(for:bundle)
        try plan.attachments.publish(bundle,in:root,beside:path)
        try LibraryWriter.write(root,path:path,text:oldText)
        let original = try await sync.confirmDownload(plan)
        #expect(original.path == path)
        #expect(original.attachmentFolder?.lastPathComponent == bundle.folder)
        #expect(try LibraryWriter.latest(root,path:path) == oldText)
        _ = try await api.save(id:plan.id,base:1,title:"更新标题",body:"新版",request:"rename")
        let changed = try sync.previewDownload(await api.read(plan.id))
        let reopened = ServiceSync(link:sync.link,library:sync.library,book:SyncReceipts(nil))
        await #expect(throws:LibraryWriter.Conflict.self) { _ = try await reopened.confirmDownload(changed) }
        let updated = try await sync.confirmDownload(changed)
        #expect(updated.path == path)
        #expect(updated.attachmentFolder == original.attachmentFolder)
        let parent = root.folder.appendingPathComponent(prefix)
        #expect(try FileManager.default.contentsOfDirectory(atPath:parent.path).filter { $0.hasSuffix(".md") }
                == [(path as NSString).lastPathComponent])
    }

    private func file(_ name: String, _ data: Data, in root: URL) throws -> URL {
        let url = root.appendingPathComponent(name)
        try data.write(to:url)
        return url
    }

    private func wire(_ payload: [String:String]) throws -> ServiceAttachments.Wire {
        try JSONDecoder().decode(ServiceAttachments.Wire.self,from:JSONEncoder().encode(payload))
    }

    @MainActor private func fixture() async throws -> (Space,ServiceSync) {
        let space = Space()
        let api = try connection(to:space,address:"http://127.0.0.1")
        let info = ServiceConnection.Info(version:1,workspace:"workspace",service:"team",member:"owner",role:"owner",
                                          paired:false,episode:false,remaining:0)
        let location = try LibraryLocation(WorkflowTests().root())
        let library = try await LocalLibrary.load(LocalLibrary.scan(location))
        return (space,ServiceSync(link:ServiceLink(api:api,info:info),library:library,book:SyncReceipts(nil)))
    }

    private func connection(to space: Space, address: String) throws -> ServiceConnection {
        try ServiceConnection(address:address,token:String(repeating:"a",count:32)) { try await space.respond($0) }
    }

    /// v1 replay at the HTTP boundary. No socket, defaults, production credentials or real library.
    private actor Space {
        enum ReadFault: Sendable { case omitManifest, dropAttachments, wrongDocument }

        struct Put: Decodable, Equatable, Sendable {
            struct Attachment: Codable, Equatable, Sendable { let name, data, sha256: String }
            let id, title, body, request: String
            let base: Int
            let attachments: [Attachment]?
        }

        private struct Document: Encodable {
            let id, title, body: String
            let owner: String
            var rev: Int
            var archived: Bool
            let attachments: [Put.Attachment]
        }

        private let owner: String
        private var docs = [String:Document]()
        private var receipts = [String:Put]()
        private(set) var writes = [Put]()
        private var lostReceipt = false
        private var readFault: ReadFault?

        init(owner: String = "owner") { self.owner = owner }

        func loseNextReceipt() { lostReceipt = true }
        func nextRead(_ fault: ReadFault) { readFault = fault }

        func respond(_ request: URLRequest) throws -> (Data,URLResponse) {
            let url = try #require(request.url)
            let body = try #require(request.httpBody)
            func reply(_ status: Int, _ data: Data = Data()) throws -> (Data,URLResponse) {
                (data,try #require(HTTPURLResponse(url:url,statusCode:status,httpVersion:"HTTP/1.1",headerFields:nil)))
            }
            func revision(_ id: String, _ rev: Int) throws -> (Data,URLResponse) {
                try reply(200,JSONSerialization.data(withJSONObject:["id":id,"rev":rev]))
            }

            if url.lastPathComponent == "put" {
                let put = try JSONDecoder().decode(Put.self,from:body)
                let raw = try #require(JSONSerialization.jsonObject(with:body) as? [String:Any])
                let keys = Set(["id","base","title","body","request"])
                #expect(Set(raw.keys) == (put.attachments == nil ? keys : keys.union(["attachments"])))
                writes.append(put)
                if let replay = receipts[put.request] {
                    return try replay == put ? revision(put.id,put.base + 1) : reply(409)
                }
                let old = docs[put.id]
                guard put.base == (old?.rev ?? 0), old?.archived != true else { return try reply(409) }
                if let attachments = put.attachments {
                    _ = try ServiceAttachments(received:attachments.map { .init(name:$0.name,data:$0.data,sha256:$0.sha256) })
                }
                docs[put.id] = Document(id:put.id,title:put.title,body:put.body,owner:owner,rev:put.base + 1,archived:false,
                                        attachments:put.attachments ?? old?.attachments ?? [])
                receipts[put.request] = put
                if lostReceipt {
                    lostReceipt = false
                    throw URLError(.networkConnectionLost)
                }
                return try revision(put.id,put.base + 1)
            }

            let args = try #require(JSONSerialization.jsonObject(with:body) as? [String:Any])
            guard let id = args["id"] as? String, var doc = docs[id] else { return try reply(404) }
            switch url.lastPathComponent {
            case "read":
                let data = try JSONEncoder().encode(doc)
                guard let fault = readFault else { return try reply(200,data) }
                readFault = nil
                var fields = try #require(JSONSerialization.jsonObject(with:data) as? [String:Any])
                switch fault {
                case .omitManifest: fields["attachments"] = nil
                case .dropAttachments: fields["attachments"] = [String]()
                case .wrongDocument: fields["id"] = "wrong-document"
                }
                return try reply(200,JSONSerialization.data(withJSONObject:fields))
            case "archive", "restore":
                let archived = url.lastPathComponent == "archive"
                guard args["rev"] as? Int == doc.rev, doc.archived != archived else { return try reply(409) }
                doc.archived = archived
                doc.rev += 1
                docs[id] = doc
                return try revision(id,doc.rev)
            default:
                return try reply(404)
            }
        }
    }
}
