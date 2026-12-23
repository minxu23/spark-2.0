import Foundation
import Testing
@testable import SparkMac
@MainActor struct RoundTwo {
 @Test func unconfirmedReplacement() async throws {
  let (loc,_,prefs)=try await RoundOne().fixture()
  var journal=ReadingJournal(loc,defaults:prefs)
  journal.setFlag("star","doc1",value:true)
  let parent=try WorkflowTests().root()
  let place=loc.folder
  try FileManager.default.moveItem(at:place,to:parent.appendingPathComponent("prior"))
  try FileManager.default.createDirectory(at:place,withIntermediateDirectories:true)
  try Data("# different library".utf8).write(to:place.appendingPathComponent("foreign.md"))
  let source=try LibraryLocation(place)
  #expect(source != loc)
  let destination=try WorkflowTests().root()
  let state=try ReadingJournal.exportState(loc,defaults:prefs)
  let before=try FileManager.default.contentsOfDirectory(atPath:destination.path).sorted()
  await #expect(throws:(any Error).self) {
   _ = try await LibraryBackup.transfer(from:source,to:destination,state:state,active:loc)
  }
  #expect(try FileManager.default.contentsOfDirectory(atPath:destination.path).sorted()==before)
 }
 @Test func diskIdentity() throws {
  let prefs=try #require(UserDefaults(suiteName:testSuite("disk-"+UUID().uuidString)))
  let loc=try LibraryLocation(WorkflowTests().root())
  var fields=try #require(JSONSerialization.jsonObject(with:JSONEncoder().encode(loc)) as? [String:Any])
  fields["volume"]=UUID().uuidString
  let other=try JSONDecoder().decode(LibraryLocation.self,from:JSONSerialization.data(withJSONObject:fields))
  #expect(loc != other)
  let first=LibraryJobs(loc,defaults:prefs)
  first.autoTranscribe=true
  first.subscriptions=[Subscription(title:"Only A",kind:"信息",url:URL(string:"https://example.org")!,automatic:true)]
  let second=LibraryJobs(other,defaults:prefs)
  print("PROBE different Volume",second.subscriptions.count,second.autoTranscribe)
  #expect(second.subscriptions.isEmpty && !second.autoTranscribe)
 }
 @Test func standaloneLegacy() async throws {
  let root=try WorkflowTests().root().appendingPathComponent("Spark")
  let loc=try LibraryLocation(root)
  try LibraryWriter.write(loc,path:"Show/transcripts/a.md",text:"# transcript\n\none")
  try LibraryWriter.write(loc,path:"Show/notes/a.md",text:"# note\n\ntwo")
  let manifest=#"{"content_type":"series","entries":{"x":{"ok":true,"entry":{"title":"Episode"},"note_relative_path":"notes/a.md","relative_path":"transcripts/a.md"}}}"#
  try Data(manifest.utf8).write(to:root.appendingPathComponent("Show/.manifest.json"))
  let first=try await LocalLibrary.load(LocalLibrary.scan(loc))
  let copy=try await LibraryBackup.transfer(from:loc,to:WorkflowTests().root(),state:Data())
  let restored=try await LibraryBackup.transfer(from:copy.0,to:WorkflowTests().root())
  let second=try await LocalLibrary.load(LocalLibrary.scan(restored.0))
  print("PROBE legacy grouping",first.articles.count,second.articles.count)
  #expect(first.articles.count==1 && second.articles.count==1)
 }
 @Test func distinctEpisodes() async throws {
  let (_,lib,_)=try await RoundOne().fixture()
  let feed=Subscription(title:"节目",kind:"播客",url:URL(string:"https://example.org/rss")!)
  let rows=["one","two"].map{FeedParser.Entry(title:$0,link:"https://example.org/show",key:$0,enclosure:"https://example.org/\($0).mp3")}
  let n=try LocalTasks.store(feed,library:lib,entries:rows)
  print("PROBE distinct guids",n)
  #expect(n==2)
 }
 @Test func unknownGUID() async throws {
  let (_,lib,_)=try await RoundOne().fixture()
  let feed=Subscription(title:"节目",kind:"播客",url:URL(string:"https://example.org/rss")!)
  let a=FeedParser.Entry(title:"Part one",enclosure:"https://example.org/a.mp3")
  let b=FeedParser.Entry(title:"Part one",enclosure:"https://example.org/b.mp3")
  let n=try LocalTasks.store(feed,library:lib,entries:[a,b])
  print("PROBE no guid same title",n)
  #expect(n==2)
 }
 @Test func sameVideo() async throws {
  let (loc,lib,prefs)=try await RoundOne().fixture()
  let first=Subscription(title:"A",kind:"播客",url:URL(string:"https://www.youtube.com/@example")!,format:"youtube")
  let second=Subscription(title:"B",kind:"播客",url:URL(string:"https://www.youtube.com/@another")!,format:"youtube")
  let ws=Workspace(local:lib,defaults:prefs)
  let jobs=try #require(ws.jobs)
  jobs.subscriptions=[first,second]
  jobs.presentedFeeds=[first.id,second.id]
  let video="V0000000001"
  let entry=FeedParser.Entry(title:"节目",link:"https://www.youtube.com/watch?v="+video,key:"yt:video:"+video)
  await jobs.perform(jobs.subscriptions,library:lib,media:nil,automatic:false,videoEntries:{_,_ in [entry]})
  jobs.collect([video],mode:.link,workspace:ws)
  await jobs.task?.value
  let reload=LibraryJobs(loc,defaults:prefs)
  let count=reload.results.values.flatMap{$0}.filter{$0.status == .pending}.count
  print("PROBE video pending after collect",count)
  #expect(count==0)
 }
 @Test func duplicateParagraph() async throws {
  let (_,lib,_)=try await RoundOne().fixture()
  let item=try #require(lib.articles.first)
  let anchor=try #require(EvidenceAnchor(item,block:0))
  var changed=item;changed.sections+=item.sections
  #expect(anchor.locate(in:changed)==nil)
 }

}
