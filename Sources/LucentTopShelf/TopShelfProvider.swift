import Foundation
import TVServices

final class TopShelfProvider: TVTopShelfContentProvider {
    override func loadTopShelfContent(completionHandler: @escaping ((any TVTopShelfContent)?) -> Void) {
        guard let directory = RecentTopShelf.directory else {
            completionHandler(nil)
            return
        }

        let items = (RecentTopShelf.read(from: directory)?.posters ?? []).compactMap { poster -> TVTopShelfSectionedItem? in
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
            completionHandler(emptyArtwork(in: directory))
            return
        }
        let section = TVTopShelfItemCollection(items: items)
        section.title = String(localized: "Recently Watched")
        completionHandler(TVTopShelfSectionedContent(sections: [section]))
    }

    private func emptyArtwork(in directory: URL) -> TVTopShelfInsetContent? {
        guard let homeURL = RecentTopShelf.homeURL else { return nil }
        let item: TVTopShelfItem
        if let image = RecentTopShelf.emptyArtwork(in: directory) {
            item = TVTopShelfItem(identifier: image.deletingPathExtension().lastPathComponent)
            item.setImageURL(image, for: .screenScale1x)
            item.setImageURL(image, for: .screenScale2x)
        } else {
            guard let standard = Bundle.main.url(forResource: "LucentBanner-1x", withExtension: "png"),
                  let retina = Bundle.main.url(forResource: "LucentBanner-2x", withExtension: "png") else { return nil }
            item = TVTopShelfItem(identifier: RecentTopShelf.originalArtworkName)
            item.setImageURL(standard, for: .screenScale1x)
            item.setImageURL(retina, for: .screenScale2x)
        }
        item.displayAction = TVTopShelfAction(url: homeURL)
        return TVTopShelfInsetContent(items: [item])
    }

}
