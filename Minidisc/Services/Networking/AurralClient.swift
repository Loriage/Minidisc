import Foundation

nonisolated struct AurralUser: Decodable, Sendable {
    let username: String?
    let role: String
    let permissions: Permissions?

    struct Permissions: Decodable, Sendable {
        let addArtist: Bool?
        let addAlbum: Bool?
        let accessPlaylists: Bool?
        let changeMonitoring: Bool?
        let deleteArtist: Bool?
    }

    var canRequestAlbums: Bool { role == "admin" || permissions?.addAlbum == true }
    var canRequestArtists: Bool { role == "admin" || permissions?.addArtist == true }
    var canAccessPlaylists: Bool { role == "admin" || permissions?.accessPlaylists == true }
    var canChangeMonitoring: Bool { role == "admin" || permissions?.changeMonitoring == true }
    var canDeleteArtist: Bool { role == "admin" || permissions?.deleteArtist == true }
}

nonisolated struct AurralSearchItem: Decodable, Identifiable, Sendable {
    enum Kind: String, Codable, Sendable { case artist, album }
    let type: Kind
    let id: String
    let name: String?
    let title: String?
    let artistName: String?
    let artistMbid: String?
    let inLibrary: Bool
    let disambiguation: String?
    let coverUrl: String?
    let imageUrl: String?

    var displayName: String { title ?? name ?? id }

    var canRequest: Bool {
        guard !id.isEmpty else { return false }
        switch type {
        case .artist: return name?.isEmpty == false
        case .album: return title?.isEmpty == false && artistName?.isEmpty == false && artistMbid?.isEmpty == false
        }
    }
}

nonisolated struct AurralFlow: Decodable, Identifiable, Sendable {
    let id: String
    let name: String
    let size: Int
    let enabled: Bool
    let scheduleDays: [Int]
    let scheduleTime: String
    let discoverPresetId: String?
    let artworkRevision: Int?
}

nonisolated struct AurralFlowTemplate: Decodable, Identifiable, Sendable {
    let id: String
    let name: String
    let description: String?
    let available: Bool
    let artworkUrl: String?
}

nonisolated struct AurralFlowEdit: Encodable, Sendable {
    let name: String
    let size: Int
    let scheduleDays: [Int]
    let scheduleTime: String
}

actor AurralClient {
    enum Credential: Sendable {
        case account(username: String, password: String)
        case apiKey(String)
    }

    private struct Login: Decodable {
        let token: String
        let user: AurralUser
    }

    private struct APIError: Decodable {
        let message: String?
        let error: String?
    }

    private struct ResponseError: LocalizedError {
        let status: Int
        let message: String?
        var errorDescription: String? { message ?? HTTPURLResponse.localizedString(forStatusCode: status) }
    }

    private final class RedirectPolicy: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            guard let original = task.originalRequest, original.httpMethod == "GET",
                  original.value(forHTTPHeaderField: "Accept") == "image/*",
                  let url = request.url, url.scheme?.lowercased() == "https",
                  url.user == nil, url.password == nil else {
                completionHandler(nil)
                return
            }
            var image = URLRequest(url: url)
            image.setValue("image/*", forHTTPHeaderField: "Accept")
            image.httpShouldHandleCookies = false
            completionHandler(image)
        }
    }

    nonisolated let baseURL: URL
    nonisolated let playbackScope: String
    private let credential: Credential
    private let headers: [String: String]
    private let session: URLSession
    private let redirectPolicy = RedirectPolicy()
    private var login: Login?
    private var pendingLogin: Task<Login, Error>?
    private var artistPosters: [String: URL] = [:]

    init(baseURL: URL, credential: Credential, headers: [String: String] = [:],
         session: URLSession = URLSession(configuration: .ephemeral)) {
        self.baseURL = baseURL
        let identity: String
        switch credential {
        case .account(let username, _): identity = username
        case .apiKey(let key): identity = key
        }
        playbackScope = ServerLibraryScopes.key(url: baseURL.absoluteString, user: identity)
        self.credential = credential
        self.headers = headers
        self.session = session
    }

    private func apiURL(_ path: [String]) throws -> URL {
        var url = baseURL.appending(component: "api")
        for part in path {
            guard !part.isEmpty, part != ".", part != "..", !part.contains("/") else { throw URLError(.badURL) }
            url.append(component: part)
        }
        return url
    }

    private func send(_ path: [String], method: String, query: [URLQueryItem] = [],
                      body: Data? = nil, token: String? = nil, accept: String = "application/json",
                      timeout: TimeInterval = 30) async throws -> Data {
        var url = try apiURL(path)
        if !query.isEmpty { url.append(queryItems: query) }
        let cachePolicy: URLRequest.CachePolicy = accept == "image/*" ? .useProtocolCachePolicy : .reloadIgnoringLocalCacheData
        var request = URLRequest(url: url, cachePolicy: cachePolicy, timeoutInterval: timeout)
        request.httpMethod = method
        request.httpBody = body
        authorize(&request, token: token)
        request.setValue(accept, forHTTPHeaderField: "Accept")
        if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        let (data, response) = try await session.data(for: request, delegate: redirectPolicy)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        guard (200..<300).contains(http.statusCode) else {
            let error = try? JSONDecoder().decode(APIError.self, from: data)
            throw ResponseError(status: http.statusCode, message: error?.message ?? error?.error)
        }
        return data
    }

    private func authorize(_ request: inout URLRequest, token: String?) {
        request.allHTTPHeaderFields = headers
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if case .apiKey(let key) = credential { request.setValue(key, forHTTPHeaderField: "X-Api-Key") }
    }

    private func authenticate() async throws -> Login {
        if let login { return login }
        if let pendingLogin { return try await pendingLogin.value }
        guard case let .account(username, password) = credential else { throw URLError(.userAuthenticationRequired) }
        let task = Task {
            let body = try JSONEncoder().encode(["username": username, "password": password])
            let data = try await send(["auth", "login"], method: "POST", body: body)
            return try JSONDecoder().decode(Login.self, from: data)
        }
        pendingLogin = task
        defer { pendingLogin = nil }
        let result = try await task.value
        login = result
        return result
    }

    private func data(_ path: [String], method: String = "GET", query: [URLQueryItem] = [],
                      body: Data? = nil, accept: String = "application/json", timeout: TimeInterval = 30) async throws -> Data {
        let token: String?
        switch credential {
        case .account: token = try await authenticate().token
        case .apiKey: token = nil
        }
        do {
            return try await send(path, method: method, query: query, body: body, token: token, accept: accept, timeout: timeout)
        } catch let error as ResponseError where error.status == 401 && token != nil {
            if login?.token == token { login = nil }
            let renewed = try await authenticate()
            return try await send(path, method: method, query: query, body: body, token: renewed.token, accept: accept, timeout: timeout)
        }
    }

    func user() async throws -> AurralUser {
        if case .account = credential { return try await authenticate().user }
        return try await currentUser()
    }

    func currentUser() async throws -> AurralUser {
        struct Response: Decodable { let user: AurralUser }
        return try await JSONDecoder().decode(Response.self, from: data(["auth", "me"])).user
    }

    func history(offset: Int = 0, limit: Int = 50) async throws -> AurralHistoryPage {
        let query = [URLQueryItem(name: "view", value: "history"),
                     URLQueryItem(name: "offset", value: String(offset)),
                     URLQueryItem(name: "limit", value: String(limit))]
        return try await JSONDecoder().decode(AurralHistoryPage.self, from: data(["requests", "page"], query: query))
    }

    func reviewJobs() async throws -> [AurralActivityJob] {
        let response = try await data(["playlists", "jobs"], query: [.init(name: "status", value: "blocked")])
        let jobs = try JSONDecoder().decode([AurralActivityJob].self, from: response)
        var seen = Set<String>()
        return jobs.filter { $0.status == "blocked" && seen.insert($0.id).inserted }
    }

    func resolve(_ job: AurralActivityJob, action: AurralActivityJob.Action) async throws {
        // Aurral can spend up to 16 minutes importing a reviewed download.
        _ = try await data(["playlists", "jobs", job.id, action.rawValue], method: "POST", timeout: 16 * 60 + 30)
    }

    func serverVersion() async throws -> String {
        struct Bootstrap: Decodable { let appVersion: String }
        return try await JSONDecoder().decode(Bootstrap.self, from: data(["health", "bootstrap"])).appVersion
    }

    func artists() async throws -> [AurralArtist] {
        let limit = 1000
        var artists: [AurralArtist] = []
        while true {
            try Task.checkCancellation()
            let query = [URLQueryItem(name: "offset", value: String(artists.count)), .init(name: "limit", value: String(limit))]
            let page = try await JSONDecoder().decode([AurralArtist].self, from: data(["library", "artists"], query: query))
            artists.append(contentsOf: page)
            if page.count < limit { return artists }
        }
    }

    func albums(for artistID: String) async throws -> [AurralLibraryAlbum] {
        let query = [URLQueryItem(name: "artistId", value: artistID)]
        return try await JSONDecoder().decode([AurralLibraryAlbum].self, from: data(["library", "albums"], query: query))
    }

    func discographyAlbums(for artist: AurralArtist) async throws -> [AurralLibraryAlbum] {
        var albums: [AurralLibraryAlbum] = []
        var seen = Set<Int>()
        var page = 1
        while true {
            try Task.checkCancellation()
            let query: [URLQueryItem] = [.init(name: "kind", value: "albums"), .init(name: "artistId", value: artist.id),
                                         .init(name: "availableOnly", value: "false"), .init(name: "pageSize", value: "100"),
                                         .init(name: "page", value: String(page))]
            let result: AurralLibraryAlbumPage
            do {
                result = try await JSONDecoder().decode(AurralLibraryAlbumPage.self, from: data(["library"], query: query))
            } catch let error as ResponseError where page == 1 && error.status == 404 {
                return try await self.albums(for: artist.id)
            }
            let items = result.items.filter { seen.insert($0.id).inserted }
            albums += items.filter { String($0.artistId) == artist.id }.map { $0.album(for: artist) }
            guard result.hasMore, !items.isEmpty else { return albums }
            page += 1
        }
    }

    func artistCover(_ mbid: String) async throws -> URL? {
        if let cached = artistPosters[mbid] { return cached }
        struct Cover: Decodable { let images: [AurralArtist.Picture] }
        let cover = try await JSONDecoder().decode(Cover.self, from: data(["artists", mbid, "cover"]))
        let poster = AurralArtist.poster(in: cover.images)
        artistPosters[mbid] = poster
        return poster
    }

    func libraryArtistCover(_ id: String) async throws -> Data {
        try await data(["library", "artists", id, "cover"], accept: "image/*")
    }

    func albumCover(_ id: String) async throws -> Data {
        do {
            return try await data(["library", "albums", id, "cover"], accept: "image/*")
        } catch let error as ResponseError where error.status == 404 {
            return try await data(["library", "artwork", "album", id], query: [.init(name: "w", value: "180")], accept: "image/*")
        }
    }

    nonisolated func isAPIArtwork(_ url: URL) -> Bool {
        let prefix = baseURL.appending(component: "api").path + "/"
        return ServerConnection.isSameOrigin(url, baseURL) && url.path.hasPrefix(prefix)
    }

    func artwork(at url: URL) async throws -> Data {
        guard isAPIArtwork(url) else { throw URLError(.badURL) }
        let prefix = baseURL.appending(component: "api").path + "/"
        let parts = url.path.dropFirst(prefix.count).split(separator: "/").map(String.init)
        let query = URLComponents(url: url, resolvingAgainstBaseURL: true)?.queryItems ?? []
        return try await data(parts, query: query, accept: "image/*")
    }

    func search(_ text: String, kind: AurralSearchItem.Kind) async throws -> [AurralSearchItem] {
        struct Results: Decodable { let items: [AurralSearchItem] }
        let query = [URLQueryItem(name: "q", value: text), .init(name: "scope", value: kind.rawValue)]
        return try await JSONDecoder().decode(Results.self, from: data(["search"], query: query)).items
    }

    func request(_ item: AurralSearchItem) async throws {
        guard item.canRequest else { throw URLError(.cannotParseResponse) }
        switch item.type {
        case .album:
            guard let mbid = item.artistMbid, let name = item.artistName else { throw URLError(.cannotParseResponse) }
            try await requestAlbum(id: item.id, title: item.displayName, artistMbid: mbid, artistName: name)
        case .artist:
            _ = try await data(["library", "artists"], method: "POST",
                               body: JSONEncoder().encode(["foreignArtistId": item.id, "artistName": item.displayName]))
        }
    }

    @discardableResult
    func requestAlbum(id: String, title: String, artistMbid: String, artistName: String) async throws -> String? {
        struct Response: Decodable {
            struct Album: Decodable { let id: String }
            let album: Album?
        }
        let payload = ["albumMbid": id, "albumName": title, "artistMbid": artistMbid, "artistName": artistName]
        let response = try await data(["library", "albums", "request"], method: "POST", body: JSONEncoder().encode(payload))
        return (try? JSONDecoder().decode(Response.self, from: response))?.album?.id
    }

    func monitorCatalogAlbum(_ source: AurralAlbumSource) async throws -> String {
        guard let id = source.releaseID else { throw URLError(.cannotParseResponse) }
        let key = id.lowercased()
        if let match = try await albumLibraryMatches([id])[key] {
            if match.monitored != true { try await setAlbumMonitoring(true, id: match.libraryAlbumId) }
            return match.libraryAlbumId
        }

        var credit = source.credit
        var title = source.title
        if title == nil || credit?.artist?.id == nil || (credit?.name ?? credit?.artist?.name) == nil {
            let release = try await releaseGroup(id: id)
            credit = release.credits?.first
            title = release.title
        }
        guard let title, let artistID = credit?.artist?.id, let artistName = credit?.name ?? credit?.artist?.name else {
            throw URLError(.cannotParseResponse)
        }
        if let createdID = try await requestAlbum(id: id, title: title, artistMbid: artistID, artistName: artistName) {
            return createdID
        }
        guard let created = try await albumLibraryMatches([id])[key] else { throw URLError(.cannotParseResponse) }
        return created.libraryAlbumId
    }

    func libraryArtist(mbid: String) async throws -> AurralArtist? {
        do {
            return try await JSONDecoder().decode(AurralArtist.self, from: data(["library", "artists", mbid]))
        } catch let error as ResponseError where error.status == 404 {
            return nil
        }
    }

    func addArtist(mbid: String, name: String, monitor: Bool = false) async throws -> AurralArtist {
        struct Request: Encodable {
            let foreignArtistId: String
            let artistName: String
            let monitoring: [String: Bool]?
        }
        struct Result: Decodable { let artist: AurralArtist }
        let request = Request(foreignArtistId: mbid, artistName: name,
                              monitoring: monitor ? ["monitored": true, "useDefault": true] : nil)
        let body = try JSONEncoder().encode(request)
        var artist = try await JSONDecoder().decode(Result.self, from: data(["library", "artists"], method: "POST", body: body)).artist
        if monitor, artist.monitored != true {
            try await setArtistMonitoring(true, mbid: mbid)
            artist.monitored = true
        }
        return artist
    }

    struct ArtistRemoval: Decodable { let remains: Bool? }

    func deleteArtist(_ artist: AurralArtist) async throws -> ArtistRemoval {
        let reference = artist.mbid.flatMap { $0.isEmpty ? nil : $0 } ?? artist.id
        let result = try await data(["library", "artists", reference], method: "DELETE",
                                    query: [.init(name: "deleteFiles", value: "false")])
        return try JSONDecoder().decode(ArtistRemoval.self, from: result)
    }

    func monitoring(mbid: String) async throws -> AurralMonitoring {
        try await JSONDecoder().decode(AurralMonitoring.self, from: data(["library", "artists", mbid, "monitoring"]))
    }

    func previewMonitoring(_ draft: AurralMonitoring, mbid: String) async throws -> AurralMonitoringPlan {
        struct Result: Decodable { let monitoring: AurralMonitoringPlan }
        let body = try JSONEncoder().encode(["monitoring": draft.payload])
        return try await JSONDecoder().decode(Result.self, from: data(["library", "artists", mbid, "monitoring", "preview"],
                                                                       method: "POST", body: body)).monitoring
    }

    func saveMonitoring(_ draft: AurralMonitoring, mbid: String) async throws {
        _ = try await data(["library", "artists", mbid], method: "PUT",
                           body: JSONEncoder().encode(["monitoring": draft.payload]))
    }

    func setArtistMonitoring(_ enabled: Bool, mbid: String) async throws {
        var current = try await monitoring(mbid: mbid)
        guard current.monitored != enabled else { return }
        current.monitored = enabled
        try await saveMonitoring(current, mbid: mbid)
    }

    func exclusions(mbid: String) async throws -> [AurralExclusion] {
        try await JSONDecoder().decode([AurralExclusion].self, from: data(["library", "monitoring", "exclusions"],
                                                                         query: [.init(name: "artistMbid", value: mbid)]))
    }

    func allowAgain(_ exclusion: AurralExclusion) async throws {
        _ = try await data(["library", "monitoring", "exclusions", String(exclusion.id)], method: "DELETE")
    }

    func setAlbumMonitoring(_ monitored: Bool, id: String) async throws {
        _ = try await data(["library", "albums", id], method: "PUT", body: JSONEncoder().encode(["monitored": monitored]))
    }

    func releaseGroup(id: String) async throws -> AurralReleaseGroup {
        try await JSONDecoder().decode(AurralReleaseGroup.self, from: data(["artists", "release-group", id]))
    }

    func albumTracks(for source: AurralAlbumSource) async throws -> [AurralAlbumTrack] {
        let decoder = JSONDecoder()
        if let album = source.libraryAlbum {
            let tracks = try await libraryTracks(albumID: album.id)
            if !tracks.isEmpty { return tracks }
        }
        guard let id = source.releaseID else { return [] }
        return try await decoder.decode([AurralAlbumTrack].self, from: data(["artists", "release-group", id, "tracks"]))
    }

    private func libraryTracks(albumID: String) async throws -> [AurralAlbumTrack] {
        try await JSONDecoder().decode([AurralAlbumTrack].self, from: data(["library", "tracks"],
            query: [.init(name: "albumId", value: albumID)]))
    }

    func playbackQueue(albumID: String, title: String, artist: String?, metadata: [AurralAlbumTrack]) async throws -> PreparedPlaybackQueue {
        let files = try await libraryTracks(albumID: albumID)
        let credits = Dictionary(metadata.compactMap { track in track.mbid.map { ($0, track) } }, uniquingKeysWith: { first, _ in first })
        let ordered = files.sorted {
            ($0.discNumber ?? 1, $0.trackNumber ?? 0) < ($1.discNumber ?? 1, $1.trackNumber ?? 0)
        }
        let songs = ordered.compactMap { file in
            fileSong(file, albumID: albumID, title: title, artist: artist, details: file.mbid.flatMap { credits[$0] })
        }
        guard !songs.isEmpty else { throw MinidiscError.playbackPositionUnavailable }
        return PreparedPlaybackQueue(tracks: songs, startIndex: 0)
    }

    private func fileSong(_ file: AurralAlbumTrack, albumID: String, title: String?, artist: String?,
                          details: AurralAlbumTrack? = nil) -> DisplayableSong? {
        guard let album = Int(albumID), let path = file.streamPath,
              let id = Int(path.split(separator: "/").last ?? ""), path == "/library/file-stream/\(album)/\(id)" else { return nil }
        return AurralFileReference(scope: playbackScope, albumID: album, trackID: id)
            .song(title: file.title, artist: file.artistNames ?? details?.artistNames ?? artist, album: title,
                  durationMS: file.length ?? details?.length, format: file.streamFormat,
                  discNumber: file.discNumber, trackNumber: file.trackNumber)
    }

    func playbackQueue(for track: AurralArtistCatalog.Track, artist: String, source: AurralTrackSource) async throws -> PreparedPlaybackQueue {
        let song: DisplayableSong
        switch source {
        case let .queued(file, albumID, trackID):
            song = AurralFileReference(scope: playbackScope, albumID: albumID, trackID: trackID, route: .recording)
                .song(title: file.title, artist: file.artist, album: file.album ?? track.album,
                      durationMS: file.durationMs ?? track.durationMS, format: file.streamFormat)
        case let .albumFile(albumID, recordingID):
            let files = try await libraryTracks(albumID: albumID)
            guard let match = files.lazy.filter({ $0.mbid?.lowercased() == recordingID }).compactMap({
                self.fileSong($0, albumID: albumID, title: track.album, artist: artist)
            }).first else { throw MinidiscError.playbackPositionUnavailable }
            song = match
        }
        return PreparedPlaybackQueue(tracks: [song], startIndex: 0)
    }

    func stream(for file: AurralFileReference) async throws -> MediaSource {
        guard file.scope == playbackScope else { throw URLError(.userAuthenticationRequired) }
        let token: String?
        switch credential {
        case .account: token = try await authenticate().token
        case .apiKey: token = nil
        }
        let url: URL
        switch file.source {
        case let .library(albumID, trackID, route):
            url = try apiURL(["library", route.rawValue, String(albumID), String(trackID)])
        case let .playlist(_, jobID):
            url = try apiURL(["playlists", "stream", jobID])
        }
        var request = URLRequest(url: url)
        authorize(&request, token: token)
        return .stream(url, customHeaders: request.allHTTPHeaderFields ?? [:])
    }

    func artwork(forPlaybackID id: String) async -> Data? {
        let playlistPrefix = "aurral:\(playbackScope):playlist:"
        if id.hasPrefix(playlistPrefix) {
            let playlistID = String(id.dropFirst(playlistPrefix.count))
            return try? await data(["playlists", "artwork", playlistID], accept: "image/*")
        }
        let prefix = "aurral:\(playbackScope):album:"
        guard id.hasPrefix(prefix), let album = Int(id.dropFirst(prefix.count)) else { return nil }
        return try? await albumCover(String(album))
    }

    func albumLibraryMatches(_ releaseIDs: [String]) async throws -> [String: AurralAlbumMatch] {
        let ids = Set(releaseIDs.filter { !$0.isEmpty }.map { $0.lowercased() }).sorted()
        var matches: [String: AurralAlbumMatch] = [:]
        for start in stride(from: 0, to: ids.count, by: 100) {
            try Task.checkCancellation()
            let batch = Array(ids[start..<min(start + 100, ids.count)])
            let body = try JSONEncoder().encode(["mbids": batch])
            let result = try await JSONDecoder().decode([String: AurralAlbumMatch].self,
                from: data(["library", "albums", "lookup", "batch"], method: "POST", body: body))
            for (id, match) in result { matches[id.lowercased()] = match }
        }
        return matches
    }

    func availableTracks(forArtist id: String) async throws -> [AurralAvailableTrack] {
        struct Response: Decodable { let tracks: [AurralAvailableTrack] }
        return try await JSONDecoder().decode(Response.self, from: data(["library", "artists", id, "queue"])).tracks
    }

    func albumRequestState(releaseID: String) async throws -> AurralAlbumRequestState {
        struct Activity: Decodable { let status: String }
        let matches = try await albumLibraryMatches([releaseID])
        guard let album = matches[releaseID.lowercased()] else { return .canRequest }
        if album.status == "available" { return .inLibrary(albumID: album.libraryAlbumId) }
        guard album.managed else { return .canRequest }
        let activity = try await JSONDecoder().decode(Activity.self, from: data(["library", "albums", album.libraryAlbumId, "status"]))
        switch activity.status {
        case "complete": return .inLibrary(albumID: album.libraryAlbumId)
        case "queued", "downloading", "unreleased": return .requested
        default: return .canRequest
        }
    }

    func artistCatalog(mbid: String, name: String) async throws -> AurralArtistCatalog {
        let query = [URLQueryItem(name: "artistName", value: name), .init(name: "appearsOnLimit", value: "24")]
        return try await JSONDecoder().decode(AurralArtistCatalog.self, from: data(["artists", mbid], query: query))
    }

    func popularTracks(mbid: String, name: String) async throws -> [AurralArtistCatalog.Track] {
        struct Response: Decodable { let tracks: [AurralArtistCatalog.Track] }
        let query = [URLQueryItem(name: "artistName", value: name)]
        return try await JSONDecoder().decode(Response.self, from: data(["artists", mbid, "preview"], query: query)).tracks
    }

    func relatedArtists(mbid: String, name: String) async throws -> [AurralArtistCatalog.RelatedArtist] {
        struct Response: Decodable { let artists: [AurralArtistCatalog.RelatedArtist] }
        let query = [URLQueryItem(name: "artistName", value: name)]
        return try await JSONDecoder().decode(Response.self, from: data(["artists", mbid, "similar"], query: query)).artists
    }

    struct AppearancesPage: Decodable {
        let items: [AurralReleaseGroup]
        let hasMore: Bool
    }

    func moreAppearances(mbid: String, excluding ids: [String]) async throws -> AppearancesPage {
        struct PageRequest: Encodable {
            let offset: Int
            let limit: Int
            let excludeIds: [String]
        }
        let body = try JSONEncoder().encode(PageRequest(offset: ids.count, limit: 24, excludeIds: ids))
        return try await JSONDecoder().decode(AppearancesPage.self, from: data(["artists", mbid, "appears-on"],
                                                                              method: "POST", body: body))
    }

    private struct PlaylistList: Decodable { let playlists: [AurralBrowsePlaylist] }

    func artistPlaylists(mbid: String, name: String) async throws -> [AurralBrowsePlaylist] {
        let query = [URLQueryItem(name: "artistName", value: name)]
        return try await JSONDecoder().decode(PlaylistList.self, from: data(["artists", mbid, "playlists"], query: query)).playlists
    }

    func madeForYouPlaylists() async throws -> [AurralBrowsePlaylist] {
        struct Response: Decodable { let discovery, mixes: [AurralBrowsePlaylist] }
        let result = try await JSONDecoder().decode(Response.self, from: data(["discover", "playlists", "made-for-you"]))
        let split = result.discovery.firstIndex { $0.playlistID == "new-to-you" }.map { $0 + 1 } ?? 0
        func isBlend(_ mix: AurralBrowsePlaylist) -> Bool {
            mix.playlistID.hasPrefix("blend-") || mix.playlistID.hasPrefix("friend-blend-")
        }
        return Array(result.discovery.prefix(split)) + result.mixes.filter(isBlend)
            + result.discovery.dropFirst(split) + result.mixes.filter { !isBlend($0) }
    }

    func playlistShelf() async throws -> AurralPlaylistShelf {
        try await JSONDecoder().decode(AurralPlaylistShelf.self, from: data(["discover", "playlists"]))
    }

    func communityPlaylists() async throws -> [AurralBrowsePlaylist] {
        try await JSONDecoder().decode(PlaylistList.self, from: data(["discover", "playlists", "community"])).playlists
    }

    func browsePlaylist(_ playlist: AurralBrowsePlaylist) async throws -> AurralBrowsePlaylistDetail {
        try await JSONDecoder().decode(AurralBrowsePlaylistDetail.self,
                                       from: data(["discover", "playlists", playlist.provider, playlist.playlistID]))
    }

    func saveBrowsePlaylist(_ playlist: AurralBrowsePlaylist) async throws -> String {
        struct Response: Decodable { let playlistId: String }
        let response = try await data(["discover", "playlists", playlist.provider, playlist.playlistID, "library"], method: "POST")
        return try JSONDecoder().decode(Response.self, from: response).playlistId
    }

    func playbackQueue(playlistID: String) async throws -> PreparedPlaybackQueue {
        let response = try await data(["playlists", "jobs", playlistID])
        let jobs = try JSONDecoder().decode([AurralPlaylistJob].self, from: response)
        // Jobs arrive in playlist order. "saved" only streams a preview.
        let songs = jobs.compactMap { job -> DisplayableSong? in
            guard job.status == "done", !job.id.isEmpty else { return nil }
            return AurralFileReference(scope: playbackScope, source: .playlist(playlistID: playlistID, jobID: job.id))
                .song(title: job.trackName, artist: job.artistName, album: job.albumName,
                      durationMS: job.durationMs, format: job.streamFormat)
        }
        guard !songs.isEmpty else { throw AurralNoPlayableTracks() }
        return PreparedPlaybackQueue(tracks: songs, startIndex: 0)
    }

    func missingReleases(mbid: String, artistID: String) async throws -> [AurralReleaseGroup] {
        struct Discography: Decodable {
            let releases: [AurralReleaseGroup]
            enum CodingKeys: String, CodingKey { case releases = "release-groups" }
        }
        async let albums = albums(for: artistID)
        let result = try await JSONDecoder().decode(Discography.self, from: data(["artists", mbid], query: [.init(name: "mode", value: "core")]))
        let present = try await Set(albums.flatMap { [$0.mbid, $0.releaseGroupMbid].compactMap { $0?.lowercased() } })
        return result.releases.filter { !present.contains($0.id.lowercased()) }
    }

    func flows() async throws -> [AurralFlow] {
        struct Response: Decodable { let flows: [AurralFlow] }
        return try await JSONDecoder().decode(Response.self, from: data(["playlists", "status"])).flows
    }

    func templates() async throws -> [AurralFlowTemplate] {
        struct Response: Decodable { let templates: [AurralFlowTemplate] }
        return try await JSONDecoder().decode(Response.self, from: data(["playlists", "flow-templates"])).templates.filter(\.available)
    }

    func createFlow(name: String, templateID: String) async throws {
        _ = try await data(["playlists", "flows"], method: "POST",
                           body: JSONEncoder().encode(["name": name, "templateId": templateID]))
    }

    func editFlow(id: String, changes: AurralFlowEdit) async throws {
        _ = try await data(["playlists", "flows", id], method: "PUT", body: JSONEncoder().encode(changes))
    }

    func setEnabled(_ enabled: Bool, id: String) async throws {
        _ = try await data(["playlists", "flows", id, "enabled"], method: "PUT", body: JSONEncoder().encode(["enabled": enabled]))
    }

    func generateFlow(id: String) async throws {
        _ = try await data(["playlists", "start", id], method: "POST", body: Data("{}".utf8))
    }

    func deleteFlow(id: String) async throws {
        _ = try await data(["playlists", "flows", id], method: "DELETE")
    }
}
