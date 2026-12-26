//
//  StreamResolver.swift
//  FiPlayer
//

import Foundation

protocol StreamHTTPInspecting: Sendable {
    func inspect(_ url: URL) async throws -> StreamHTTPResponse
}

struct StreamResolver: Sendable {
    private let inspector: any StreamHTTPInspecting
    private let maximumPlaylistHops = 5

    init(inspector: any StreamHTTPInspecting = URLSessionStreamHTTPInspector()) {
        self.inspector = inspector
    }

    func inspect(_ input: String) async throws -> StreamInspection {
        let requestedURL = try StreamURLValidator.validatedURL(from: input)
        var nextURL = requestedURL
        var visited = Set<URL>()

        for _ in 0...maximumPlaylistHops {
            guard visited.insert(nextURL).inserted else { throw StreamError.playlistLoop }
            let response = try await inspector.inspect(nextURL)
            _ = try StreamURLValidator.validatedURL(response.finalURL)
            guard (200...299).contains(response.statusCode) else {
                throw StreamError.requestFailed(response.statusCode)
            }
            let contentType = response.header("content-type")?.components(separatedBy: ";").first
            if StreamPlaylistParser.isHLS(contentType: contentType, url: response.finalURL, body: response.body) {
                return makeInspection(
                    requestedURL: requestedURL,
                    response: response,
                    contentType: contentType,
                    delivery: .hls
                )
            }
            guard StreamPlaylistParser.isPlaylist(contentType: contentType, url: response.finalURL) else {
                return makeInspection(
                    requestedURL: requestedURL,
                    response: response,
                    contentType: contentType,
                    delivery: .direct
                )
            }
            let candidates = StreamPlaylistParser.streamURLs(in: response.body, relativeTo: response.finalURL)
            guard let candidate = candidates.first else { throw StreamError.emptyPlaylist }
            nextURL = try StreamURLValidator.validatedURL(candidate)
        }
        throw StreamError.tooManyPlaylistHops
    }

    private func makeInspection(
        requestedURL: URL,
        response: StreamHTTPResponse,
        contentType: String?,
        delivery: StreamDelivery
    ) -> StreamInspection {
        let audioInfo = Self.keyValuePairs(response.header("ice-audio-info"))
        let bitrateText = response.header("icy-br") ?? audioInfo["bitrate"]
        let rateText = audioInfo["samplerate"] ?? audioInfo["sample_rate"]
        let codec = Self.codec(contentType: contentType, delivery: delivery, probeBody: response.body)
        let isOggFLAC = codec == .flac && response.body.starts(with: Data("OggS".utf8))
        return StreamInspection(
            requestedURL: requestedURL,
            resolvedURL: response.finalURL,
            stationName: response.header("icy-name"),
            genre: response.header("icy-genre"),
            codec: codec,
            delivery: delivery,
            contentType: isOggFLAC ? "audio/ogg" : contentType,
            reportedBitrateKbps: bitrateText.flatMap(Self.bitrateKbps),
            reportedSampleRate: rateText.flatMap(Double.init),
            metadataInterval: response.header("icy-metaint").flatMap(Int.init)
        )
    }

    private static func codec(
        contentType: String?,
        delivery: StreamDelivery,
        probeBody: Data
    ) -> StreamCodec {
        if delivery == .hls { return .hls }
        let type = contentType?.lowercased() ?? ""
        if OggOpusDecoder.recognizes(probeBody) { return .opus }
        if probeBody.starts(with: Data("OggS".utf8)) {
            return OggFLACDemultiplexer.recognizes(probeBody) ? .flac : .unknown
        }
        if probeBody.starts(with: Data("fLaC".utf8)) { return .flac }
        if type.contains("mpeg") { return .mp3 }
        if type.contains("aacp") { return .aacPlus }
        if type.contains("aac") { return .aac }
        if type.contains("flac") { return .flac }
        return .unknown
    }

    private static func keyValuePairs(_ text: String?) -> [String: String] {
        guard let text else { return [:] }
        return text.split(separator: ";").reduce(into: [:]) { result, entry in
            let pair = entry.split(separator: "=", maxSplits: 1).map(String.init)
            if pair.count == 2 {
                result[pair[0].trimmingCharacters(in: .whitespaces).lowercased()] =
                    pair[1].trimmingCharacters(in: .whitespaces)
            }
        }
    }

    private static func firstInteger(_ text: String) -> Int? {
        let digits = text.prefix { $0.isNumber }
        return Int(digits)
    }

    private static func bitrateKbps(_ text: String) -> Int? {
        guard let value = firstInteger(text) else { return nil }
        return value >= 2_000 ? Int((Double(value) / 1_000).rounded()) : value
    }
}

final class URLSessionStreamHTTPInspector: StreamHTTPInspecting, @unchecked Sendable {
    private let configuration: URLSessionConfiguration

    init(configuration: URLSessionConfiguration = .ephemeral) {
        self.configuration = configuration
    }

    func inspect(_ url: URL) async throws -> StreamHTTPResponse {
        try await StreamResponseProbe(
            url: url, configuration: configuration.copy() as? URLSessionConfiguration ?? .ephemeral
        ).start()
    }
}

private final class StreamResponseProbe: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let url: URL
    private let configuration: URLSessionConfiguration
    private var session: URLSession?
    private var response: HTTPURLResponse?
    private var body = Data()
    private var continuation: CheckedContinuation<StreamHTTPResponse, Error>?
    private var readsBody = false
    private var probesContainer = false
    private let maximumCodecProbeSize = 64 * 1_024

    init(url: URL, configuration: URLSessionConfiguration) {
        self.url = url
        self.configuration = configuration
    }

    func start() async throws -> StreamHTTPResponse {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                self.continuation = continuation
                configuration.timeoutIntervalForRequest = 15
                configuration.timeoutIntervalForResource = 20
                configuration.httpAdditionalHeaders = [
                    "Icy-MetaData": "1",
                    "User-Agent": "FiPlayer/1.0"
                ]
                let queue = OperationQueue()
                queue.maxConcurrentOperationCount = 1
                let session = URLSession(configuration: configuration, delegate: self, delegateQueue: queue)
                self.session = session
                session.dataTask(with: url).resume()
            }
        } onCancel: {
            self.session?.invalidateAndCancel()
        }
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        guard let http = response as? HTTPURLResponse, let finalURL = http.url else {
            finish(.failure(StreamError.invalidResponse))
            completionHandler(.cancel)
            return
        }
        self.response = http
        let contentType = http.value(forHTTPHeaderField: "Content-Type")
        let isPlaylist = StreamPlaylistParser.isPlaylist(contentType: contentType, url: finalURL)
        let type = contentType?.lowercased() ?? ""
        probesContainer = !isPlaylist && (type.contains("ogg") || type.contains("opus")
            || type.contains("flac") || ["ogg", "oga", "opus", "flac"].contains(finalURL.pathExtension.lowercased()))
        readsBody = isPlaylist || probesContainer
        if readsBody {
            completionHandler(.allow)
        } else {
            finish(.success(makeResponse(http, body: Data())))
            completionHandler(.cancel)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard readsBody else { return }
        if probesContainer {
            body.append(data.prefix(maximumCodecProbeSize - body.count))
            if body.starts(with: Data("fLaC".utf8)) || OggOpusDecoder.recognizes(body)
                || OggFLACDemultiplexer.recognizes(body) || body.count >= maximumCodecProbeSize {
                guard let response else { return }
                finish(.success(makeResponse(response, body: body)))
                dataTask.cancel()
            }
            return
        }
        body.append(data)
        if body.count > StreamPlaylistParser.maximumBodySize {
            finish(.failure(StreamError.responseTooLarge))
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard continuation != nil else { return }
        if let error {
            finish(.failure(error))
        } else if let response {
            finish(.success(makeResponse(response, body: body)))
        } else {
            finish(.failure(StreamError.invalidResponse))
        }
    }

    private func makeResponse(_ response: HTTPURLResponse, body: Data) -> StreamHTTPResponse {
        let headers = response.allHeaderFields.reduce(into: [String: String]()) { result, item in
            result[String(describing: item.key).lowercased()] = String(describing: item.value)
        }
        return StreamHTTPResponse(
            finalURL: response.url ?? url,
            statusCode: response.statusCode,
            headers: headers,
            body: body
        )
    }

    private func finish(_ result: Result<StreamHTTPResponse, Error>) {
        guard let continuation else { return }
        self.continuation = nil
        session?.finishTasksAndInvalidate()
        switch result {
        case let .success(value): continuation.resume(returning: value)
        case let .failure(error): continuation.resume(throwing: error)
        }
    }
}
