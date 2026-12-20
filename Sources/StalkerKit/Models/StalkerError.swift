import Foundation

public enum StalkerError: Error, LocalizedError, Sendable, Equatable {
    case invalidPortalURL(String)
    case invalidMACAddress(String)
    case endpointNotFound(String)
    case authenticationFailed(String)
    case accountBlocked(message: String, isDeviceConflict: Bool)
    case credentialsRequired
    case networkError(String)
    case httpError(statusCode: Int, message: String)
    case decodingError(String)
    case streamResolutionFailed(String)
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .invalidPortalURL(let raw):
            return "Invalid portal URL: \(raw)"
        case .invalidMACAddress(let raw):
            return "Invalid MAC address: \(raw). Expected format XX:XX:XX:XX:XX:XX."
        case .endpointNotFound(let url):
            return "Could not find a working Stalker/Ministra endpoint at \(url)."
        case .authenticationFailed(let detail):
            return "Portal authentication failed: \(detail)"
        case .accountBlocked(let message, let isDeviceConflict):
            if isDeviceConflict {
                return "Device ID conflict: \(message). Check Advanced STB Identity settings (Serial Number / Device ID) to match what the portal pinned."
            }
            return "Portal blocked this account: \(message)"
        case .credentialsRequired:
            return "This portal requires a username and password (status 2). Add them under Advanced Identity & Credentials."
        case .networkError(let detail):
            return "Network error: \(detail)"
        case .httpError(let statusCode, let message):
            return "HTTP \(statusCode): \(message)"
        case .decodingError(let detail):
            return "Unexpected portal response: \(detail)"
        case .streamResolutionFailed(let detail):
            return "Could not resolve playable stream URL: \(detail)"
        case .cancelled:
            return "Request cancelled."
        }
    }
}
