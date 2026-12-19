//
//  EvoModels.swift
//  Pocket Evo
//

import Foundation

struct EvoSiteStats: Codable, Hashable {
    var uploaded: String?
    var downloaded: String?
    var ratio: String?
    var bonus: String?
    var level: String?
    var seedingCount: Int?
    var seedingVolume: String?
    var userId: String?
    var username: String?
}

struct EvoLastRead: Codable, Hashable {
    var ok: Bool
    var message: String
    var at: Double?
}

struct EvoSitePage: Codable, Hashable {
    var name: String
    var path: String
    var tags: String?
    var selected: Bool
}

struct EvoSite: Codable, Identifiable, Hashable {
    var id: String
    var name: String
    var address: String
    var architecture: String
    var cookie: String
    var passkey: String?
    var token: String?
    var userAgent: String?
    var tags: [String]?
    var downloadTags: String?
    var pages: [EvoSitePage]?
    var enabled: Bool
    var createdAt: Double?
    var stats: EvoSiteStats?
    var lastRead: EvoLastRead?
}

struct EvoPreset: Codable, Identifiable, Hashable {
    var id: String
    var name: String
    var siteIds: [String]
}

struct EvoHit: Codable, Identifiable, Hashable {
    var id: String { "\(siteId)|\(downloadUrl ?? link)|\(title)" }
    var siteId: String
    var siteName: String
    var title: String
    var subtitle: String?
    var subtitleText: String?
    var size: String?
    var seeders: String?
    var leechers: String?
    var completed: String?
    var downloadUrl: String?
    var link: String
    var tags: [String]?
    var resolution: String?
    var source: String?
    var publishedAt: String?

    var seederInt: Int {
        Int((seeders ?? "").replacingOccurrences(of: ",", with: "")) ?? 0
    }
}

struct EvoMediaGroup: Codable, Identifiable, Hashable {
    var id: String { key }
    var key: String
    var title: String
    var year: String?
    var poster: String?
    var backdrop: String?
    var mediaType: String?
    var rating: String?
    var doubanRating: String?
    var imdbRating: String?
    var tmdbRating: String?
    var rtCritics: String?
    var rtAudience: String?
    var mtcCritic: String?
    var mtcUser: String?
    var doubanUrl: String?
    var imdbUrl: String?
    var tmdbUrl: String?
    var rtUrl: String?
    var mtcUrl: String?
    var doubanId: String?
    var imdbId: String?
    var genres: [String]?
    var overview: String?
    var hits: [EvoHit]

    var totalSeeders: Int {
        hits.reduce(0) { $0 + $1.seederInt }
    }
}

struct EvoCastMember: Codable, Identifiable, Hashable {
    var id: String { "\(name)|\(role ?? "")" }
    var name: String
    var role: String?
    var avatar: String?
}

struct EvoDoubanComment: Codable, Identifiable, Hashable {
    var id: String
    var author: String
    var avatar: String?
    var rating: Double?
    var time: String?
    var comment: String
    var voteCount: Int?
}

struct EvoDoubanReview: Codable, Identifiable, Hashable {
    var id: String
    var title: String
    var author: String
    var avatar: String?
    var rating: Double?
    var time: String?
    var abstract: String
    var voteCount: Int?
}

struct EvoDoubanReviewFull: Codable, Hashable {
    var id: String
    var title: String
    var author: String
    var avatar: String?
    var rating: Double?
    var time: String?
    var content: String
    var voteCount: Int?
    var url: String?
}

struct EvoMediaDetail: Codable, Hashable {
    var title: String
    var originalTitle: String?
    var tagline: String?
    var year: String?
    var releaseDate: String?
    var countries: [String]?
    var mediaType: String?
    var runtime: String?
    var certification: String?
    var poster: String?
    var backdrop: String?
    var logoUrl: String?
    var overview: String?
    var genres: [String]?
    var imdbRating: String?
    var tmdbRating: String?
    var doubanRating: String?
    var doubanVotes: String?
    var rtCritics: String?
    var rtAudience: String?
    var mtcCritic: String?
    var mtcUser: String?
    var doubanUrl: String?
    var imdbUrl: String?
    var tmdbUrl: String?
    var rtUrl: String?
    var mtcUrl: String?
    var doubanId: String?
    var imdbId: String?
    var casts: [EvoCastMember]?
    var comments: [EvoDoubanComment]?
    var reviews: [EvoDoubanReview]?
}

struct EvoApiKeys: Codable {
    var tmdbKey: String
    var omdbKey: String
}

struct EvoDownloaderDirectory: Codable, Identifiable, Hashable {
    var id: String { "\(name)|\(path)" }
    var name: String
    var path: String
    var isDefault: Bool?
}

struct EvoDownloaderServer: Codable, Identifiable, Hashable {
    var id: String
    var name: String
    var kind: String
    var url: String
    var username: String?
    var password: String?
    var isDefault: Bool?
    var directories: [EvoDownloaderDirectory]?
}

struct EvoLogEntry: Codable, Identifiable, Hashable {
    var id: String
    var at: Double
    var level: String
    var scope: String
    var message: String
    var detail: String?

    var formattedTime: String {
        let date = Date(timeIntervalSince1970: at / 1000.0)
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm:ss"
        return f.string(from: date)
    }
}

struct EvoCatalogRecord: Codable, Identifiable, Hashable {
    var id: String
    var name: String
    var hosts: [String]
    var schema: String
    var buckets: [String]
}

struct EvoSearchError: Codable, Identifiable, Hashable {
    var id: String { siteId }
    var siteId: String
    var siteName: String
    var message: String
}
