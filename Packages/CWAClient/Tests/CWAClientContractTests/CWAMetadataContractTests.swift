import Foundation
import Testing
@testable import CWAClient

/// Metadata providers against the live test server. The provider search asks real internet
/// services through the server, so results vary; the tests check shapes, not titles, and fall
/// back to the recorded fixture (unit tests) with the reason printed when the internet is not
/// reachable. The per-provider route stores the provider's switch, so it is only called for
/// providers that are already on, and the provider list must be the same afterwards.
@Suite(
    "CWA metadata providers (live local test server)",
    .serialized,
    .enabled(if: ContractEnvironment.isAvailable, "set CWA_CONTRACT_* (scripts/test-contract.sh) and start colophon-cwa-test")
)
struct CWAMetadataContractTests {
    func client() async throws -> CWAClient {
        try await ContractContext.shared.client()
    }

    @Test func providerList() async throws {
        let providers = try await client().metadataProviders()
        #expect(providers.count >= 5)
        #expect(Set(providers.map(\.id)).count == providers.count)
        #expect(providers.contains { $0.id == "google" })
        #expect(providers.allSatisfy { !$0.name.isEmpty })
        await ContractContext.shared.saveCookies()
    }

    @Test func searchOneProviderLeavesTheSwitchesAlone() async throws {
        let client = try await client()
        let before = try await client.metadataProviders()
        // ibdb answers in well under a second; any other searchable provider will do.
        guard let provider = before.first(where: { $0.id == "ibdb" && $0.isSearchable }) ?? before.first(where: \.isSearchable) else {
            print("metadata search contract: every provider is switched off for this account; parser covered by fixtures")
            return
        }
        do {
            let records = try await client.searchMetadata(query: "The War of the Worlds Wells", providerID: provider.id)
            if records.isEmpty {
                print("metadata search contract: \(provider.id) returned nothing (provider offline?); parser covered by fixtures")
            }
            for record in records {
                #expect(record.providerID == provider.id)
                #expect(!record.title.isEmpty)
                #expect(record.id.hasPrefix(provider.id + ":"))
            }
            if !records.isEmpty {
                #expect(records.contains { $0.title.localizedCaseInsensitiveContains("war of the worlds") })
            }
        } catch let error as CWAError {
            if case .network = error {
                print("metadata search contract: no internet from the test server (\(error)); parser covered by fixtures")
            } else {
                throw error
            }
        }
        let after = try await client.metadataProviders()
        #expect(after.map(\.isActive) == before.map(\.isActive), "searching does not change which providers are on")
        await ContractContext.shared.saveCookies()
    }
}
