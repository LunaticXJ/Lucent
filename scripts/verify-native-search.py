#!/usr/bin/env python3
"""Production search-state contracts, isolated defaults and in-process server fixtures; no app/network."""
from pathlib import Path
import subprocess, tempfile
root = Path(__file__).resolve().parents[1]
base = root/'scripts/verify-native-home.py'
namespace = {'__file__':str(base)}
exec(base.read_text().split("source += r'''\n@main struct Checks {")[0], namespace)
source = namespace['source']
source = source.replace('struct NativeCatalog: Sendable {', 'struct NativeCatalog: Sendable {\n var name: String { id }')
source = source.replace('{ library.embySources.map { .init(id:', '{ [.init(id:"library",sourceID:nil)] + library.embySources.map { .init(id:')
source += '\ntypealias JellyfinSource = Source\ntypealias PlexSource = Source\n'
source = source.replace('let local: Int?', 'let local: SearchLocal?')
source = source.replace('@MainActor final class LibraryStore {', '@MainActor final class LibraryStore {\n var visibleItems: [SearchLocal] = []; var localCatalogCards: [SearchLocal] = []')
source = source.replace(' var reads = 0', ''' var reads = 0
 var searchReads = 0
 var holdSearch = false
 func searchCount() -> Int { searchReads }
 func holdSearchRequests() { holdSearch = true }
 func search(_ term: String) async throws -> [JellyfinItem] {
  searchReads += 1
  while holdSearch { try await Task.sleep(for:.milliseconds(5)) }
  return [.init(id:"movie",name:term), .init(id:"series",name:term,type:"Series"), .init(id:"episode",name:term,type:"Episode")]
 }''')
source = source.replace('enum EmbyClient {', '''enum EmbyClient {
 static func search(source: Source, token: String, term: String) async throws -> Page {
  .init(items:try await Fixture.shared.search(term))
 }''')
source = source.replace('enum JellyfinClient {', '''enum JellyfinClient {
 static func search(source: Source, token: String, term: String) async throws -> [JellyfinItem] { [] }''')
source = source.replace('enum PlexClient {', '''enum PlexClient {
 static func search(source: Source, token: String, term: String) async throws -> [PlexItem] { [] }''')
source += '''
struct SearchLocal: Sendable { let id: UUID; let catalogDisplayTitle: String }
@MainActor let fixtureSuite = "LucentSearchCheck-" + UUID().uuidString
@MainActor let fixtureDefaults = UserDefaults(suiteName:fixtureSuite)!
'''
gate = (root/'Sources/LucentApp/ArtworkDiskStore.swift').read_text()
source += gate[gate.index('actor ArtworkWorkGate {'):]
search = (root/'Sources/LucentApp/NativeSearchView.swift').read_text()
source += search[search.index('@MainActor final class NativeSearchModel:'):search.index('#if os(macOS)\nstruct MacSidebarSearchField:')].replace('UserDefaults.standard', 'fixtureDefaults')
source += search[search.index('private enum NativeSearchRequest:'):search.index('private struct NativeSearchShelf:')]
source += r'''
@main struct SearchChecks {
 @MainActor static func settled(_ model: NativeSearchModel) async throws {
  for _ in 0..<200 { if !model.busy { return }; try await Task.sleep(for:.milliseconds(5)) }
  fatalError("Search did not finish")
 }
 @MainActor static func main() async throws {
  defer { fixtureDefaults.removePersistentDomain(forName:fixtureSuite) }
  let library = LibraryStore()
  library.embySources = [.init(id:UUID(),baseAddress:"https://fixture.invalid",userID:"one")]
  let local = SearchLocal(id:UUID(),catalogDisplayTitle:"Dune")
  let hidden = SearchLocal(id:UUID(),catalogDisplayTitle:"Dune hidden")
  library.visibleItems = [local]; library.localCatalogCards = [local,hidden]
  let model = NativeSearchModel(); model.prepare(in:library)
  model.query = "Dune"
  precondition(model.submitted.isEmpty && model.results.isEmpty)
  let untouched = await Fixture.shared.searchCount(); precondition(untouched == 0)
  model.search(in:library); try await settled(model)
  precondition(model.submitted == "Dune" && model.history.first == "Dune")
  precondition(model.results.first { $0.id == "library" }?.entries.count == 1)
  precondition(model.results.first { $0.id != "library" }?.entries.count == 2)
  let calls = await Fixture.shared.searchCount(); precondition(calls == 1)
  let ids = model.results.map(\.id)
  model.scope = 0; model.scope = 1; model.cancel(); model.prepare(in:library)
  precondition(model.results.map(\.id) == ids && model.submitted == "Dune" && model.query == "Dune")
  let stillCached = await Fixture.shared.searchCount(); precondition(stillCached == calls)
  library.activeProfile = Profile(id:UUID()); model.prepare(in:library)
  precondition(model.results.isEmpty && model.submitted.isEmpty)
  await Fixture.shared.holdSearchRequests()
  model.query = "old account"; model.search(in:library)
  try await Task.sleep(for:.milliseconds(25))
  library.embySources[0].userID = "two"; model.prepare(in:library)
  try await Task.sleep(for:.milliseconds(25))
  precondition(!model.busy && model.results.isEmpty && model.submitted.isEmpty && model.errors.isEmpty)
  print("PASS: submit-only search, shared history, movie/series filtering, child visibility, cached scope/sidebar state, account/profile reset and stale-request cancellation")
 }
}
'''
with tempfile.TemporaryDirectory(prefix='lucent-native-search-') as directory:
    p=Path(directory); (p/'check.swift').write_text(source)
    subprocess.run(['swiftc','-swift-version','6','-parse-as-library','-module-cache-path',str(p/'modules'),str(p/'check.swift'),'-o',str(p/'verify')],check=True)
    subprocess.run([str(p/'verify')],check=True)
