import Foundation
import TVServices

final class TopShelfProvider: TVTopShelfContentProvider {
    override func loadTopShelfContent(completionHandler: @escaping ((any TVTopShelfContent)?) -> Void) {
        guard let directory = RecentTopShelf.directory, let snapshot = RecentTopShelf.read(from: directory) else {
            completionHandler(nil)
            return
        }

        let items = snapshot.posters.compactMap { poster -> TVTopShelfSectionedItem? in
            let image = directory.appendingPathComponent(poster.filename)
            guard !poster.filename.hasPrefix("captioned-"), !poster.filename.hasPrefix("wide-compact-"),
                  FileManager.default.fileExists(atPath: image.path), let detailURL = poster.detailURL else { return nil }
            let item = TVTopShelfSectionedItem(identifier: poster.id)
            item.title = poster.title
            item.imageShape = poster.filename.hasPrefix("wide-") ? .hdtv : .poster
            item.setImageURL(image, for: .screenScale1x)
            item.setImageURL(image, for: .screenScale2x)
            item.displayAction = TVTopShelfAction(url: detailURL)
            return item
        }
        guard !items.isEmpty else {
            completionHandler(nil)
            return
        }
        let section = TVTopShelfItemCollection(items: items)
        section.title = String(localized: "Recently Watched")
        completionHandler(TVTopShelfSectionedContent(sections: [section]))
    }
}
