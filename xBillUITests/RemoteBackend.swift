//
//  RemoteBackend.swift
//  xBillUITests
//
//  Copyright © 2026 Vijay Goyal. All rights reserved.
//

import Foundation

/// A second client for UI tests: writes to the backend from the test process, **outside the app**,
/// the way another member's phone would.
///
/// LIVE-01: a change made in the app proves nothing about realtime, because the app now refreshes
/// Home itself after its own writes (EDIT-04). Only a write the app did not make can show whether
/// Home hears about other people's changes.
///
/// Uses the public anon key and the UI-test account — the same credentials the app under test
/// signs in with — so every call is subject to the same row-level security as a real member.
struct RemoteBackend {
    let baseURL: URL
    let anonKey: String
    let accessToken: String

    enum Failure: Error, CustomStringConvertible {
        case missingConfig(String)
        case http(Int, String)
        var description: String {
            switch self {
            case .missingConfig(let key): return "RemoteBackend: \(key) is not configured for the UI test bundle"
            case .http(let code, let body): return "RemoteBackend: HTTP \(code): \(body.prefix(300))"
            }
        }
    }

    /// Signs in with the password grant. `credential` resolves a key the same way the UI tests do.
    static func signIn(email: String, password: String, credential: (String) -> String?) throws -> RemoteBackend {
        guard let urlString = credential("SUPABASE_URL"), let base = URL(string: urlString) else {
            throw Failure.missingConfig("SUPABASE_URL")
        }
        guard let key = credential("SUPABASE_ANON_KEY") else { throw Failure.missingConfig("SUPABASE_ANON_KEY") }
        var request = URLRequest(url: base.appendingPathComponent("auth/v1/token"))
        request.url = URL(string: request.url!.absoluteString + "?grant_type=password")
        request.httpMethod = "POST"
        request.setValue(key, forHTTPHeaderField: "apikey")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["email": email, "password": password])
        let data = try send(request)
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let token = json["access_token"] as? String else {
            throw Failure.http(200, "no access_token in sign-in response")
        }
        return RemoteBackend(baseURL: base, anonKey: key, accessToken: token)
    }

    /// The id of the caller's expense with exactly this title.
    func expenseID(titled title: String) throws -> String {
        let query = "expenses?select=id&title=eq.\(title.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? title)"
        let data = try Self.send(request(path: query, method: "GET"))
        guard let rows = try JSONSerialization.jsonObject(with: data) as? [[String: Any]],
              rows.count == 1, let id = rows[0]["id"] as? String else {
            throw Failure.http(200, "expected exactly one expense titled \(title): \(String(decoding: data, as: UTF8.self))")
        }
        return id
    }

    func renameExpense(id: String, to title: String) throws {
        var req = request(path: "expenses?id=eq.\(id)", method: "PATCH")
        req.httpBody = try JSONSerialization.data(withJSONObject: ["title": title])
        try requireOneRow(Self.send(req), action: "rename")
    }

    func deleteExpense(id: String) throws {
        try requireOneRow(Self.send(request(path: "expenses?id=eq.\(id)", method: "DELETE")), action: "delete")
    }

    // MARK: - Plumbing

    private func request(path: String, method: String) -> URLRequest {
        var req = URLRequest(url: URL(string: baseURL.absoluteString + "/rest/v1/" + path)!)
        req.httpMethod = method
        req.setValue(anonKey, forHTTPHeaderField: "apikey")
        req.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        // A zero-row write is a silent success otherwise (reference_supabase_single_row_ack).
        req.setValue("return=representation", forHTTPHeaderField: "Prefer")
        return req
    }

    private func requireOneRow(_ data: Data, action: String) throws {
        let rows = (try? JSONSerialization.jsonObject(with: data) as? [Any]) ?? []
        guard rows.count == 1 else {
            throw Failure.http(200, "\(action) affected \(rows.count) rows: \(String(decoding: data, as: UTF8.self))")
        }
    }

    private static func send(_ request: URLRequest) throws -> Data {
        let done = DispatchSemaphore(value: 0)
        var result: Result<Data, Error> = .failure(Failure.http(0, "no response"))
        URLSession.shared.dataTask(with: request) { data, response, error in
            if let error {
                result = .failure(error)
            } else {
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                let body = data ?? Data()
                result = (200..<300).contains(code)
                    ? .success(body)
                    : .failure(Failure.http(code, String(decoding: body, as: UTF8.self)))
            }
            done.signal()
        }.resume()
        if done.wait(timeout: .now() + 20) == .timedOut { throw Failure.http(0, "timed out") }
        return try result.get()
    }
}
