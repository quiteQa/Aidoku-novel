//
//  OPDSSetupView.swift
//  Aidoku
//

import SwiftUI

struct OPDSSetupView: View {
    var body: some View {
        SelfHostedSourceSetupView(
            icon: Image(systemName: "books.vertical.circle.fill"),
            title: NSLocalizedString("OPDS_SETUP"),
            sourceName: NSLocalizedString("OPDS"),
            info: NSLocalizedString("OPDS_INFO"),
            learnMoreUrl: URL(string: "https://specs.opds.io/opds-1.2"),
            sourceKeyPrefix: OPDSSourceRunner.sourceKeyPrefix,
            useEmail: false,
            placeholderServer: "https://books.example.com/opds",
            checkServer: check(server:),
            logIn: logIn(name:server:username:password:),
            noLogIn: noLogIn(name:server:)
        )
    }

    private func check(server: String) async -> ServerCheck {
        guard let url = URL(string: server) else {
            return ServerCheck()
        }
        var request = URLRequest(url: url)
        request.setValue(
            "application/atom+xml, application/opds+json, application/xml, text/xml, */*",
            forHTTPHeaderField: "Accept"
        )
        guard
            let (data, response) = try? await URLSession.shared.data(for: request),
            let http = response as? HTTPURLResponse
        else {
            return ServerCheck()
        }

        if http.statusCode == 401 || http.statusCode == 403 {
            return ServerCheck(canSkipLogin: false, canLoginBasic: true)
        }

        if (200..<300).contains(http.statusCode),
            OPDSParser.parseFeed(data: data, baseURL: url) != nil
        {
            return ServerCheck(canSkipLogin: true, canLoginBasic: false)
        }

        return ServerCheck()
    }

    private func logIn(name: String, server: URL, username: String, password: String) async -> Bool {
        var request = URLRequest(url: server)
        let auth = Data("\(username):\(password)".utf8).base64EncodedString()
        request.setValue("Basic \(auth)", forHTTPHeaderField: "Authorization")
        request.setValue(
            "application/atom+xml, application/opds+json, application/xml, text/xml, */*",
            forHTTPHeaderField: "Accept"
        )
        guard
            let (data, response) = try? await URLSession.shared.data(for: request),
            let http = response as? HTTPURLResponse,
            (200..<300).contains(http.statusCode),
            OPDSParser.parseFeed(data: data, baseURL: server) != nil
        else {
            return false
        }

        return await SourceManager.shared.createCustomSource(
            .opds(.init(
                name: name,
                server: server,
                username: username,
                password: password
            ))
        ) != nil
    }

    private func noLogIn(name: String, server: URL) async -> Bool {
        await SourceManager.shared.createCustomSource(
            .opds(.init(
                name: name,
                server: server
            ))
        ) != nil
    }
}
