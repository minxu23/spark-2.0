import Foundation
import Testing
@testable import SparkMac
@MainActor struct RoundOne {
 func fixture() async throws -> (LibraryLocation, LocalLibrary,UserDefaults) {
  let loc=try LibraryLocation(WorkflowTests().root())
  for i in 1...3 {try LibraryWriter.write(loc,path:"Spark/信息/test\(i).md",text:"# Item \(i)\n\nContent \(i)")}
  let lib=try await LocalLibrary.load(LocalLibrary.scan(loc))
  return (loc,lib,try #require(UserDefaults(suiteName:testSuite("audit-"+UUID().uuidString))))
 }

 @Test func twoWindows() async throws {
  let (loc,lib,prefs)=try await fixture()
  let a=Workspace(local:lib,defaults:prefs), b=Workspace(local:lib,defaults:prefs)
  let x=lib.articles[0],y=lib.articles[1]
  a.toggleFlag(x,star:true)
  a.open(x);a.recordSpot(x,.init(part:0,block:1,percent:51))
  let first=Workspace(local:lib,defaults:prefs)
  #expect(first.stars.contains(x.id) && first.progress[x.id]==51)
  b.toggleFlag(y,star:false)
  b.open(y);b.recordSpot(y,.init(part:0,block:1,percent:63))
  let reopened=Workspace(local:lib,defaults:prefs)
  print("PROBE windows",reopened.stars.count,reopened.later.count,reopened.progress.count)
  #expect(reopened.stars.contains(x.id))
  #expect(reopened.progress[x.id]==51)
  #expect(reopened.progress[y.id]==63)
  let source=Subscription(title:"A",kind:"信息",url:URL(string:"https://example.org/news")!)
  a.jobs?.subscriptions.append(source)
  b.jobs?.subscriptions.append(Subscription(title:"B",kind:"信息",url:URL(string:"https://example.org/feed")!))
  #expect(LibraryJobs(loc,defaults:prefs).subscriptions.count==2)
 }
 @Test func sameBatch() async throws {
  let (loc,lib,_)=try await fixture()
  let e=FeedParser.Entry(title:"Article",link:"https://example.org/article",key:"article-guid")
  let a=Subscription(title:"A",kind:"信息",url:URL(string:"https://example.org/rss")!)
  let b=Subscription(title:"B",kind:"信息",url:URL(string:"https://example.org/feed")!)
  let jobs=LibraryJobs(loc,defaults:nil)
  jobs.subscriptions=[a,b]
  await jobs.perform([a,b],library:lib,media:nil,automatic:false,update:{ f,l in try LocalTasks.store(f,library:l,entries:[e]) })
  let fresh=try await LocalLibrary.load(LocalLibrary.scan(loc))
  let saved=fresh.articles.filter{$0.title=="Article"}.count
  print("PROBE shared URL same refresh",saved)
  #expect(saved==1)
 }
 @Test func staleData() async throws {
  let (loc,lib,prefs)=try await fixture()
  let item=lib.articles[0]
  let path=try #require(item.documents.first?.path)
  let ws=Workspace(local:lib,defaults:prefs)
  ws.toggleFlag(item,star:true)
  ws.applyOrganization([item.id],action:"折叠",tag:"")
  ws.open(item);ws.recordSpot(item,.init(part:0,block:0,percent:100))
  try FileManager.default.moveItem(at:loc.folder.appendingPathComponent(path),to:loc.folder.appendingPathComponent("Spark/信息/moved.md"))
  try LibraryWriter.write(loc,path:path,text:"# 不同文章\n\n完全不同的内容")
  let newLib=try await LocalLibrary.load(LocalLibrary.scan(loc),replacing:lib)
  let newWS=Workspace(local:newLib,defaults:prefs)
  let different=try #require(newWS.articles.first{$0.title=="不同文章"})
  print("PROBE replacement",newWS.stars.contains(different.id),newWS.progress[different.id] ?? -1,newWS.updates.contains{$0.id==different.id})
  #expect(!newWS.stars.contains(different.id))
  #expect(newWS.progress[different.id]==nil)
  #expect(newWS.updates.contains{$0.id==different.id})
 }
 @Test func restart() async throws {
  let (loc,lib,_)=try await fixture()
  let next=try await LocalLibrary.load(LocalLibrary.scan(loc),replacing:lib)
  let cache=try WorkflowTests().root()
  _=try await LocalLibrary.load(LocalLibrary.scan(loc),cacheDirectory:cache)
  let cold=try await LocalLibrary.load(LocalLibrary.scan(loc),cacheDirectory:cache)
  #expect(cold.index?.reused==3)
  try LibraryWriter.write(loc,path:"Spark/信息/new.md",text:"# 新稿")
  let changed=try await LocalLibrary.load(LocalLibrary.scan(loc),cacheDirectory:cache)
  #expect(changed.reused==3 && changed.articles.count==4)
  print("PROBE index warm vs cold",next.reused,cold.reused,next.index?.reused ?? -1,cold.index?.reused ?? -1)
  #expect(next.reused==3 && cold.reused==3)
 }

}
