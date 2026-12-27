import Foundation
import Testing
@testable import MeuDock

@Suite struct LanguageTests {
    @Test("The saved language choice selects its row in the picker")
    func savedLanguage() {
        #expect(L10n.pickerTag(for: nil) == "")
        #expect(L10n.pickerTag(for: []) == "")
        #expect(L10n.pickerTag(for: ["pt-BR"]) == "pt-BR")
        #expect(L10n.pickerTag(for: ["pt-PT", "en"]) == "pt-BR")
        #expect(L10n.pickerTag(for: ["en"]) == "en")
        #expect(L10n.pickerTag(for: ["en-GB", "pt-BR"]) == "en")
        #expect(L10n.pickerTag(for: ["es-ES"]) == "")
        #expect(L10n.pickerTag(for: ["de-DE", "en"]) == "en")
        #expect(L10n.pickerTag(for: ["fr", "pt-PT"]) == "pt-BR")
        #expect(L10n.pickerTag(for: ["es-ES", "pt-BR"]) == "pt-BR")
    }

    @Test("City search asks for names in the interface language")
    func citySearchLanguage() throws {
        for language in ["en", "pt"] {
            let url = try #require(GeoSearch.searchURL(text: "  São Paulo  ", language: language))
            let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
            #expect(components.host == "geocoding-api.open-meteo.com")
            #expect(components.queryItems?.first { $0.name == "language" }?.value == language)
            #expect(components.queryItems?.first { $0.name == "name" }?.value == "São Paulo")
        }
        #expect(GeoSearch.searchURL(text: " x ", language: "en") == nil)
    }
}
