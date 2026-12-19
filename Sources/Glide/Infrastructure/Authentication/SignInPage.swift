import Foundation

/// Only local copy and artwork go into the response. Never reflect callback
/// parameters, provider errors or account details into the browser.
enum SignInPage: CaseIterable {
    case connected, cancelled, expired, failed, invalid

    private var copy:(String,String,String) {
        switch self {
        case .connected:
            return ("You’re connected", "Return to Glide to start your first task.", "You can close this tab.")
        case .cancelled:
            return ("Sign-in cancelled", "You can close this tab. To try again, return to Glide and choose Continue with ChatGPT.", "This link is no longer active.")
        case .expired, .invalid:
            return ("This link has expired", "Return to Glide and choose Continue with ChatGPT to start a new sign-in.", "You can close this tab.")
        case .failed:
            return ("Sign-in didn’t finish", "Return to Glide to check your connection and try again.", "You can close this tab.")
        }
    }

    func response() -> Data {
        let (heading,message,footnote) = copy
        let nonce = UUID().uuidString
        let mark = self == .connected ? "M6 12l4 4 8-8" : "M12 6v7m0 4v.2"
        let body = """
        <!doctype html><html lang="en"><head><meta charset="utf-8">
        <meta name="viewport" content="width=device-width,initial-scale=1">
        <title>\(heading) · Glide</title><link rel="icon" href="data:,">
        <script nonce="\(nonce)">history.replaceState(null,"","/sign-in")</script>
        <style nonce="\(nonce)">
        :root{color-scheme:light dark;--bg:#f5f7fc;--ink:#151a28;--muted:#535d74;--line:#1b295319;--card:#ffffffde;--tint:#e4edff;--icon:#315bca}
        @media(prefers-color-scheme:dark){:root{--bg:#0d1019;--ink:#f7f8ff;--muted:#b3bbd0;--line:#ffffff1c;--card:#191e2cec;--tint:#273655;--icon:#a3c2ff}}
        *{box-sizing:border-box}body{margin:0;min-height:100vh;display:grid;place-items:center;padding:24px;color:var(--ink);
        background:radial-gradient(ellipse at 50% 35%,#657dff24,transparent 58%),var(--bg);font:16px/1.55 -apple-system,BlinkMacSystemFont,system-ui,sans-serif}
        main{width:min(100%,440px);text-align:center;background:var(--card);border:1px solid var(--line);border-radius:30px;
        padding:44px clamp(24px,6vw,44px) 28px;box-shadow:0 22px 66px #060d2514}
        .logo{display:inline-block;position:relative}.badge{position:absolute;right:-7px;bottom:0;width:32px;height:32px;
        border-radius:50%;color:var(--icon);background:var(--tint);padding:5px;box-shadow:0 0 0 3px var(--card)}
        h1{font-size:clamp(24px,5vw,30px);line-height:1.15;letter-spacing:-.035em;margin:24px 0 12px}
        p{color:var(--muted);margin:0 auto;max-width:32ch}footer{border-top:1px solid var(--line);margin-top:28px;padding-top:21px;font-size:13px;color:var(--muted)}
        </style></head><body><main>
        <div class="logo"><svg width="82" height="82" viewBox="0 0 82 82" role="img" aria-label="Glide">
        <defs><linearGradient id="sky" x2=".7" y2="1"><stop stop-color="#456aff"/><stop offset="1" stop-color="#0d164a"/></linearGradient></defs>
        <rect width="82" height="82" rx="21" fill="url(#sky)"/>
        <path d="M13 39Q16 14 41 14T69 39Q61 30 54 39Q41 29 28 39Q20 30 13 39Z" fill="#72e1ff"/>
        <path d="M28 39Q28 19 41 14Q54 19 54 39Q41 29 28 39Z" fill="white"/>
        <path d="M14 39L41 62 68 39M28 39L41 62 54 39" stroke="#c7eaff" stroke-width="1.5" fill="none"/>
        <path d="M38 51L51 63 44 64 40 70Z" fill="#ffc36b"/></svg>
        <svg class="badge" viewBox="0 0 24 24" aria-hidden="true"><path d="\(mark)" fill="none" stroke="currentColor" stroke-width="2.8" stroke-linecap="round" stroke-linejoin="round"/></svg></div>
        <h1>\(heading)</h1><p>\(message)</p><footer>\(footnote)</footer></main></body></html>
        """
        let status = self == .invalid ? "400 Bad Request" : "200 OK"
        let headers = ["HTTP/1.1 "+status, "Content-Type: text/html; charset=utf-8",
                       "Content-Length: \(body.utf8.count)", "Cache-Control: no-store",
                       "Referrer-Policy: no-referrer", "X-Content-Type-Options: nosniff",
                       "Content-Security-Policy: default-src 'none'; script-src 'nonce-\(nonce)'; style-src 'nonce-\(nonce)'; img-src data:; base-uri 'none'; frame-ancestors 'none'; form-action 'none'",
                       "Connection: close", "", ""]
        return Data((headers.joined(separator:"\r\n")+body).utf8)
    }
}
