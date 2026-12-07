import Foundation
import Security
import MicroCore

/// Optional official Slack user-token integration. Never includes a token in
/// exported keymaps, state responses, preferences or diagnostic messages.
@MainActor enum SlackOAuth {
    private static let query: [String:Any] = [
        kSecClass as String:kSecClassGenericPassword,
        kSecAttrService as String:"local.kent.microcmux.slack",
        kSecAttrAccount as String:"user-oauth"
    ]
    private struct Auth: Decodable { let ok:Bool; let team_id,user_id,team:String? }
    private struct Page: Decodable {
        struct Conversation:Decodable { let id:String; let name,user:String?; let is_im,is_mpim,is_archived:Bool? }
        struct Metadata:Decodable { let next_cursor:String? }
        let ok:Bool; let channels:[Conversation]?; let response_metadata:Metadata?
    }
    private struct Users:Decodable {
        struct Person:Decodable { let id:String; let name,real_name:String?; let profile:Profile? }
        struct Profile:Decodable { let display_name,real_name:String? }
        let ok:Bool; let members:[Person]?; let response_metadata:Page.Metadata?
    }
    private static func token() throws -> String? {
        var q=query; q[kSecReturnData as String]=true; q[kSecMatchLimit as String]=kSecMatchLimitOne
        var data:CFTypeRef?
        let status=SecItemCopyMatching(q as CFDictionary,&data)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let bytes=data as? Data, let value=String(data:bytes,encoding:.utf8) else {
            throw CompanionError("Slack 키체인 접근을 확인하세요.")
        }
        return value
    }
    static func store(_ raw:String) async throws -> [String:Any] {
        let value=raw.trimmingCharacters(in:.whitespacesAndNewlines)
        guard (value.hasPrefix("xoxp-") || value.hasPrefix("xoxe.xoxp-")), value.count<4096,
              value.rangeOfCharacter(from:.whitespacesAndNewlines)==nil else {
            throw CompanionError("공식 Slack 앱의 사용자 OAuth 액세스 토큰을 입력하세요.")
        }
        let identity=try await authenticate(value)
        // Require the base conversation-list call to work before enabling.
        _ = try await listPage(value,cursor:nil)
        let bytes=Data(value.utf8)
        let update=[kSecValueData as String:bytes]
        var status=SecItemUpdate(query as CFDictionary,update as CFDictionary)
        if status == errSecItemNotFound {
            var item=query; item[kSecValueData as String]=bytes
            status=SecItemAdd(item as CFDictionary,nil)
        }
        guard status==errSecSuccess else { throw CompanionError("Slack 토큰을 키체인에 저장하지 못했습니다.") }
        return ["connected":true,"team":identity.team ?? identity.team_id ?? "Slack"]
    }
    static func disconnect() throws -> [String:Any] {
        let status=SecItemDelete(query as CFDictionary)
        guard status==errSecSuccess || status==errSecItemNotFound else { throw CompanionError("Slack 키체인 항목을 삭제하지 못했습니다.") }
        return ["connected":false]
    }
    static func status() throws -> [String:Any] {
        // Stored does not imply a current successful network check.
        ["connected":try token() != nil]
    }
    private static func call<T:Decodable>(_ method:String,token:String,arguments:[String:String]=[:]) async throws -> T {
        var url=URLComponents(string:"https://slack.com/api/"+method)!
        url.queryItems=arguments.sorted(by:{$0.key<$1.key}).map{URLQueryItem(name:$0.key,value:$0.value)}
        var req=URLRequest(url:url.url!,timeoutInterval:8)
        req.setValue("Bearer "+token,forHTTPHeaderField:"Authorization")
        let config=URLSessionConfiguration.ephemeral
        config.urlCache=nil; config.httpCookieStorage=nil
        let session=URLSession(configuration:config,delegate:NoRedirect(),delegateQueue:nil)
        defer { session.finishTasksAndInvalidate() }
        do {
            let (data,response)=try await session.data(for:req)
            guard let http=response as? HTTPURLResponse, http.statusCode==200 else {
                throw CompanionError("Slack API 응답 오류 또는 요청 제한입니다.")
            }
            return try JSONDecoder().decode(T.self,from:data)
        } catch { throw CompanionError("Slack API 연결을 확인하세요. 토큰이나 권한, 네트워크 또는 호출 제한 문제일 수 있습니다.") }
    }
    private final class NoRedirect:NSObject,URLSessionTaskDelegate {
        func urlSession(_ session:URLSession,task:URLSessionTask,willPerformHTTPRedirection response:HTTPURLResponse,newRequest request:URLRequest,completionHandler:@escaping (URLRequest?)->Void) { completionHandler(nil) }
    }
    private static func authenticate(_ token:String) async throws -> Auth {
        let auth:Auth=try await call("auth.test",token:token)
        guard auth.ok, let team=auth.team_id, let user=auth.user_id, !user.isEmpty,
              SlackConversation(team:team,channel:"C0") != nil else { throw CompanionError("Slack 사용자 토큰을 인증할 수 없습니다.") }
        return auth
    }
    private static func listPage(_ token:String,cursor:String?) async throws -> Page {
        var args=["types":"public_channel,private_channel,im,mpim","exclude_archived":"true","limit":"200"]
        if let cursor,!cursor.isEmpty {args["cursor"]=cursor}
        let page:Page=try await call("users.conversations",token:token,arguments:args)
        guard page.ok, page.channels != nil else { throw CompanionError("Slack 대화 조회 권한을 확인하세요.") }
        return page
    }
    static func conversations() async throws -> [[String:String]] {
        guard let value=try token() else { throw CompanionError("Slack OAuth 토큰을 먼저 연결하세요.") }
        let auth=try await authenticate(value)
        guard let team=auth.team_id else { throw CompanionError("Slack 워크스페이스를 확인할 수 없습니다.") }
        var cursor:String?, seen=Set<String>(), seenCursors=Set<String>(), output=[[String:String]]()
        var directory=[String:String]()
        // User names are optional; missing users:read never blocks channel lookup.
        var userCursor:String?, userCursors=Set<String>()
        repeat {
            var args=["limit":"200"]
            if let userCursor { args["cursor"]=userCursor }
            guard let users:Users=try? await call("users.list",token:value,arguments:args), users.ok else { break }
            for user in users.members ?? [] {
                directory[user.id]=[user.profile?.display_name,user.profile?.real_name,user.real_name,user.name].compactMap{$0}.first{!$0.isEmpty} ?? user.id
            }
            userCursor=users.response_metadata?.next_cursor
            if let userCursor,!userCursor.isEmpty,!userCursors.insert(userCursor).inserted { break }
        } while !(userCursor ?? "").isEmpty
        repeat {
            let page=try await listPage(value,cursor:cursor)
            for c in page.channels ?? [] where c.is_archived != true {
                guard let id=SlackConversation(team:team,channel:c.id),seen.insert(c.id).inserted else { continue }
                let name=c.is_im == true ? "DM · "+(c.user.flatMap{directory[$0]} ?? c.user ?? c.id) : c.is_mpim == true ? "그룹 DM · "+(c.name ?? c.id) : "#"+(c.name ?? c.id)
                output.append(["name":name,"url":id.deepLink.absoluteString])
            }
            cursor=page.response_metadata?.next_cursor
            if let cursor,!cursor.isEmpty,!seenCursors.insert(cursor).inserted { throw CompanionError("Slack 대화 목록 페이지가 반복되었습니다.") }
        } while !(cursor ?? "").isEmpty
        return output.sorted{$0["name"]!.localizedStandardCompare($1["name"]!) == .orderedAscending}
    }
}
