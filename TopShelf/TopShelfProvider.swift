import TVServices

final class TopShelfProvider: TVTopShelfContentProvider {
    override func loadTopShelfContent(completionHandler: @escaping (TVTopShelfContent?) -> Void) {
        var sections: [TVTopShelfItemCollection<TVTopShelfSectionedItem>] = []
        let defaults = UserDefaults(suiteName: "group.es.edumu.musicaradiotv")
        if let data = defaults?.data(forKey: "topShelf"),
           let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let favs = payload["favorites"] as? [[String: String]], !favs.isEmpty {
                let items = favs.map { fav -> TVTopShelfSectionedItem in
                    let item = TVTopShelfSectionedItem(identifier: "radio:" + (fav["url"] ?? ""))
                    item.title = fav["name"]
                    item.displayAction = TVTopShelfAction(
                        url: URL(string: "musicaradio://radio")!)
                    return item
                }
                let section = TVTopShelfItemCollection(items: items)
                section.title = "Radios favoritas"
                sections.append(section)
            }
            if let videos = payload["continue"] as? [[String: String]], !videos.isEmpty {
                let items = videos.map { video -> TVTopShelfSectionedItem in
                    let item = TVTopShelfSectionedItem(identifier: "video:" + (video["id"] ?? ""))
                    item.title = video["name"]
                    item.displayAction = TVTopShelfAction(
                        url: URL(string: "musicaradio://videos")!)
                    return item
                }
                let section = TVTopShelfItemCollection(items: items)
                section.title = "Continuar viendo"
                sections.append(section)
            }
        }
        completionHandler(TVTopShelfSectionedContent(sections: sections))
    }
}
