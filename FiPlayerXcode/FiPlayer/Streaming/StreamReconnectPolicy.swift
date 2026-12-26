//
//  StreamReconnectPolicy.swift
//  FiPlayer
//

import Foundation

struct StreamReconnectPolicy: Equatable, Sendable {
    let maximumRetries: Int
    let initialDelay: TimeInterval
    let multiplier: Double
    let maximumDelay: TimeInterval

    static let standard = StreamReconnectPolicy(
        maximumRetries: 5,
        initialDelay: 1,
        multiplier: 2,
        maximumDelay: 15
    )

    func delay(forRetry retry: Int) -> TimeInterval? {
        guard retry > 0, retry <= maximumRetries else { return nil }
        let delay = initialDelay * pow(multiplier, Double(retry - 1))
        return min(delay, maximumDelay)
    }

    func permitsRetry(after error: Error) -> Bool {
        if let streamError = error as? StreamError {
            switch streamError {
            case let .requestFailed(status):
                return status == 408 || status == 425 || status == 429 || (500...599).contains(status)
            case .connectionEnded, .connectionStalled, .noAudioReceived, .audioDecodeStalled:
                return true
            case .emptyURL, .invalidURL, .unsupportedScheme, .embeddedCredentials,
                 .responseTooLarge, .emptyPlaylist, .playlistLoop, .tooManyPlaylistHops,
                 .invalidResponse, .unsupportedForPlayback, .invalidHLSPlaylist,
                 .emptyHLSPlaylist, .unsupportedHLSEncryption, .hlsSegmentHasNoAudio:
                return false
            }
        }

        guard let urlError = error as? URLError else { return false }
        switch urlError.code {
        case .timedOut, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed,
             .networkConnectionLost, .notConnectedToInternet, .internationalRoamingOff,
             .callIsActive, .dataNotAllowed, .cannotLoadFromNetwork,
             .backgroundSessionWasDisconnected:
            return true
        case .cancelled, .badURL, .unsupportedURL, .redirectToNonExistentLocation,
             .badServerResponse, .userAuthenticationRequired, .userCancelledAuthentication,
             .secureConnectionFailed, .serverCertificateHasBadDate,
             .serverCertificateUntrusted, .serverCertificateHasUnknownRoot,
             .serverCertificateNotYetValid, .clientCertificateRejected,
             .clientCertificateRequired, .cannotDecodeRawData,
             .cannotDecodeContentData, .cannotParseResponse,
             .appTransportSecurityRequiresSecureConnection,
             .fileDoesNotExist, .fileIsDirectory, .noPermissionsToReadFile,
             .resourceUnavailable, .dataLengthExceedsMaximum,
             .zeroByteResource, .cannotCloseFile, .cannotWriteToFile,
             .cannotRemoveFile, .cannotMoveFile, .downloadDecodingFailedMidStream,
             .downloadDecodingFailedToComplete:
            return false
        default:
            return false
        }
    }
}

struct StreamLivenessPolicy: Equatable, Sendable {
    let networkStallTimeout: Duration
    let audioDecodeStartupTimeout: Duration

    static let standard = StreamLivenessPolicy(
        networkStallTimeout: .seconds(20),
        audioDecodeStartupTimeout: .seconds(10)
    )

    func failure(
        networkIdle: Duration,
        startupElapsed: Duration,
        hasReceivedAudio: Bool,
        hasDecodedAudio: Bool
    ) -> StreamError? {
        if networkIdle >= networkStallTimeout {
            return .connectionStalled
        }
        if !hasDecodedAudio, startupElapsed >= audioDecodeStartupTimeout {
            return hasReceivedAudio ? .audioDecodeStalled : .noAudioReceived
        }
        return nil
    }
}
