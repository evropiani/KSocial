import Foundation

/**
 * Reads the follower files of a data download: Instagram's "Download your
 * information" (JSON format) and X's archive. These need no sign-in, so the
 * lists, the non-followers and the exports work from them alone.
 *
 * Instagram: connections/followers_and_following/followers_1.json (2, 3… for
 * big accounts) and following.json. X: data/follower.js and data/following.js.
 */
enum DataImport {
    enum ListType: Equatable { case followers, following }

    struct Part: Equatable {
        var type: ListType
        var users: [SocialUser]
    }

    enum Failure: Error, LocalizedError, Equatable {
        case unrecognised(String)
        case wrongPlatform(String)
        case nothingFound

        var errorDescription: String? {
            switch self {
            case .unrecognised(let name):
                return "\(name) isn't a followers or following file KSocial knows. For Instagram, ask for the JSON format."
            case .wrongPlatform(let name):
                return "\(name) comes from the other platform."
            case .nothingFound:
                return "No followers or following lists were found in the files you chose."
            }
        }
    }

    /** The lists in a set of files, merged: followers_1 and followers_2 become one list. */
    static func read(files: [(name: String, data: Data)], platform: Platform) throws -> (followers: [SocialUser]?, following: [SocialUser]?) {
        var followers: [SocialUser]?
        var following: [SocialUser]?
        for file in files {
            let part = try parse(name: file.name, data: file.data, platform: platform)
            switch part.type {
            case .followers: followers = (followers ?? []) + part.users
            case .following: following = (following ?? []) + part.users
            }
        }
        if followers == nil && following == nil { throw Failure.nothingFound }
        return (followers.map(dedupe), following.map(dedupe))
    }

    static func parse(name: String, data: Data, platform: Platform) throws -> Part {
        let text = String(decoding: data, as: UTF8.self)
        let looksX = text.hasPrefix("window.YTD.")
        switch platform {
        case .x:
            guard looksX else {
                if (try? JSON(data: data)) != nil { throw Failure.wrongPlatform(name) }
                throw Failure.unrecognised(name)
            }
            return try parseX(name: name, text: text)
        case .instagram:
            if looksX { throw Failure.wrongPlatform(name) }
            guard let json = try? JSON(data: data) else { throw Failure.unrecognised(name) }
            return try parseInstagram(name: name, json: json)
        }
    }

    private static func parseInstagram(name: String, json: JSON) throws -> Part {
        let lower = name.lowercased()
        var type: ListType
        var entries: [JSON]
        if case .array(let a) = json {
            // followers_1.json is a bare array.
            entries = a
            type = lower.contains("following") ? .following : .followers
        } else if !json["relationships_following"].isNull {
            entries = json["relationships_following"].array
            type = .following
        } else if !json["relationships_followers"].isNull {
            entries = json["relationships_followers"].array
            type = .followers
        } else {
            throw Failure.unrecognised(name)
        }
        if entries.isEmpty && !(lower.contains("follow")) { throw Failure.unrecognised(name) }
        var users: [SocialUser] = []
        for entry in entries {
            let item = entry["string_list_data"][0]
            // Older downloads put the name in "value"; newer ones in "title", with only a link in the list.
            var username = item["value"].text ?? entry["title"].text
            if username == nil, let href = item["href"].text { username = usernameFromInstagramLink(href) }
            guard let u = username?.trimmingCharacters(in: .whitespaces), !u.isEmpty else { continue }
            users.append(SocialUser(id: "u:\(u.lowercased())", username: u))
        }
        if users.isEmpty && !entries.isEmpty { throw Failure.unrecognised(name) }
        return Part(type: type, users: users)
    }

    static func usernameFromInstagramLink(_ href: String) -> String? {
        guard let url = URL(string: href) else { return nil }
        let parts = url.path.split(separator: "/").map(String.init).filter { $0 != "_u" }
        return parts.last
    }

    private static func parseX(name: String, text: String) throws -> Part {
        // "window.YTD.follower.part0 = [ … ]"
        guard let eq = text.firstIndex(of: "=") else { throw Failure.unrecognised(name) }
        let header = text[..<eq]
        let body = text[text.index(after: eq)...]
        guard let json = try? JSON(data: Data(body.utf8)) else { throw Failure.unrecognised(name) }
        let type: ListType
        let key: String
        if header.contains(".following.") {
            type = .following
            key = "following"
        } else if header.contains(".follower.") {
            type = .followers
            key = "follower"
        } else {
            throw Failure.unrecognised(name)
        }
        let users: [SocialUser] = json.array.compactMap { entry in
            let item = entry[key]
            guard let id = item["accountId"].text else { return nil }
            // The archive has only ids; a later sync fills in the names.
            return SocialUser(id: id, username: "")
        }
        return Part(type: type, users: users)
    }

    private static func dedupe(_ users: [SocialUser]) -> [SocialUser] {
        var seen = Set<String>()
        return users.filter { seen.insert($0.id).inserted }
    }
}
