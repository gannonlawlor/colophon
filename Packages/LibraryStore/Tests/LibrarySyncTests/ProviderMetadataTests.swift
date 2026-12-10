import CWAClient
import Foundation
import Testing
@testable import LibrarySync

@Suite("provider normalisation")
struct ProviderNormalisationTests {
    let vocabulary = LibraryVocabulary(
        authors: ["Arthur Conan Doyle", "H. G. Wells", "Jane Austen"],
        tags: ["Science Fiction", "Detective and mystery stories", "Classics"],
        series: ["Sherlock Holmes"],
        publishers: ["Penguin Classics"],
        languages: ["English", "French"]
    )

    func record(_ edit: (inout ProviderRecord) -> Void = { _ in }) -> ProviderRecord {
        var record = ProviderRecord(id: "p:1", providerID: "p", providerName: "Provider", title: "  The   Hound of the  Baskervilles ")
        edit(&record)
        return record
    }

    @Test func cleansTextAndReusesLibrarySpellings() {
        let normaliser = ProviderMetadataNormaliser(vocabulary: vocabulary)
        let proposal = normaliser.proposal(from: record {
            $0.authors = ["Doyle, Arthur Conan", "arthur conan doyle", "  "]
            $0.tags = ["science-fiction", "Fiction, general", "Classics", "classics "]
            $0.series = " sherlock  holmes "
            $0.seriesIndex = nil
            $0.publisher = "PENGUIN classics"
        })
        #expect(proposal.title == "The Hound of the Baskervilles")
        #expect(proposal.authors == ["Arthur Conan Doyle"], "last-first converted, duplicates and blanks dropped")
        #expect(proposal.tags == ["Science Fiction", "Fiction; general", "Classics"], "near-duplicates reuse the library's tag; commas become semicolons")
        #expect(proposal.series == "Sherlock Holmes")
        #expect(proposal.seriesIndex == 1, "a series without a number is book 1")
        #expect(proposal.publisher == "Penguin Classics")
    }

    @Test func authorsStayLastFirstInALastFirstLibrary() {
        let lastFirst = LibraryVocabulary(authors: ["Doyle, Arthur Conan", "Wells, H. G.", "Austen, Jane"])
        #expect(AuthorConvention.detect(from: lastFirst.authors) == .lastFirst)
        let proposal = ProviderMetadataNormaliser(vocabulary: lastFirst).proposal(from: record { $0.authors = ["Shelley, Mary"] })
        #expect(proposal.authors == ["Shelley, Mary"])
        #expect(ProviderMetadataNormaliser.authorName("King, Jr.", convention: .firstLast) == "King, Jr.")
        #expect(ProviderMetadataNormaliser.authorName("A, B, C", convention: .firstLast) == "A, B, C")
    }

    @Test func mapsLanguageCodesAndNames() {
        #expect(ProviderMetadataNormaliser.languageName("en") == "English")
        #expect(ProviderMetadataNormaliser.languageName("eng") == "English")
        #expect(ProviderMetadataNormaliser.languageName("fre") == "French")
        #expect(ProviderMetadataNormaliser.languageName("de-DE") == "German")
        #expect(ProviderMetadataNormaliser.languageName("english") == "English")
        #expect(ProviderMetadataNormaliser.languageName("ENGLISH", known: ["English"]) == "English")
        #expect(ProviderMetadataNormaliser.languageName("zz") == nil)
        #expect(ProviderMetadataNormaliser.languageName(" ") == nil)
        let proposal = ProviderMetadataNormaliser(vocabulary: vocabulary).proposal(from: record { $0.languages = ["en", "English", "fra"] })
        #expect(proposal.languages == ["English", "French"])
    }

    @Test func languageNamesFollowTheAccountLocale() {
        // A German account: the server lists and accepts "Englisch", not "English".
        #expect(LanguageNames.displayName("eng", locale: "de") == "Englisch")
        #expect(LanguageNames.displayName("English", locale: "de") == "Englisch", "provider names in English are translated")
        #expect(LanguageNames.displayName("fre", locale: "de") == "Französisch")
        #expect(LanguageNames.displayName("en", locale: "de", known: ["englisch"]) == "englisch", "the library's spelling wins")
        #expect(LanguageNames.displayName("Klingonisch", locale: "de") == "Klingonisch", "kept for the server check to refuse")
        let german = LibraryVocabulary(languages: ["Deutsch"], accountLocale: "de")
        let proposal = ProviderMetadataNormaliser(vocabulary: german).proposal(from: record { $0.languages = ["en", "German", "de"] })
        #expect(proposal.languages == ["Englisch", "Deutsch"])
        let choices = LanguageNames.choices(known: [(name: "Deutsch", count: 3)], locale: "de")
        #expect(choices.first == "Deutsch")
        #expect(choices.contains("Englisch") && !choices.contains("English") && !choices.contains("Deutsch".lowercased()))
        #expect(LanguageNames.choices(known: [], locale: nil).contains("English"))
    }

    @Test func stripsTrackingFromCoverURLs() {
        let clean = ProviderMetadataNormaliser.cleanCoverURL("https://img.example.com/c/1.jpg?utm_source=x&size=L&fbclid=y&tag=aff-20#top")
        #expect(clean == "https://img.example.com/c/1.jpg?size=L")
        #expect(ProviderMetadataNormaliser.cleanCoverURL("https://m.media-amazon.com/images/I/a.jpg?ref_=x&pd_rd_w=1") == "https://m.media-amazon.com/images/I/a.jpg")
        #expect(ProviderMetadataNormaliser.cleanCoverURL("ftp://x/y.jpg") == nil)
        #expect(ProviderMetadataNormaliser.cleanCoverURL("/static/generic_cover.svg") == nil)
        #expect(ProviderMetadataNormaliser.cleanCoverURL("http://cwa.local/static/generic_cover.svg") == nil)
    }

    @Test func parsesDatesRatingsAndIdentifiers() {
        #expect(ProviderMetadataNormaliser.publicationDate("2013-02-13").0 == PublicationDate(year: 2013, month: 2, day: 13))
        #expect(ProviderMetadataNormaliser.publicationDate("2013-02-13T00:00:00Z").0 == PublicationDate(year: 2013, month: 2, day: 13))
        #expect(ProviderMetadataNormaliser.publicationDate("2013-02").0 == PublicationDate(year: 2013, month: 2, day: 1))
        let year = ProviderMetadataNormaliser.publicationDate("1902")
        #expect(year.0 == PublicationDate(year: 1902, month: 1, day: 1) && year.1)
        #expect(ProviderMetadataNormaliser.publicationDate("n.d.").0 == nil)
        #expect(ProviderMetadataNormaliser.rating(4.3) == 9)
        #expect(ProviderMetadataNormaliser.rating(3.5) == 7)
        #expect(ProviderMetadataNormaliser.rating(8) == 8, "a 0–10 rating is kept")
        #expect(ProviderMetadataNormaliser.rating(0) == nil)
        let proposal = ProviderMetadataNormaliser(vocabulary: vocabulary).proposal(from: record {
            $0.identifiers = ["ISBN": "978-0-14-043786-7", "google": " abc "]
        })
        #expect(proposal.identifiers == [BookIdentifier(type: "google", value: "abc"), BookIdentifier(type: "isbn", value: "9780140437867")])
    }

    @Test func descriptionsBecomeSafeHTML() {
        let proposal = ProviderMetadataNormaliser(vocabulary: vocabulary).proposal(from: record { $0.description = "First.\n\nSecond <u>line</u>" })
        #expect(proposal.description == "<p>First.</p><p>Second line</p>")
        #expect(ServerValueRules.descriptionHazards(proposal.description).isEmpty)
    }
}

@Suite("provider ranking")
struct ProviderRankingTests {
    func proposal(_ title: String, _ authors: [String], provider: String = "p", cover: Bool = false) -> MetadataProposal {
        MetadataProposal(record: ProviderRecord(id: "\(provider):\(title)\(authors)", providerID: provider, providerName: provider, title: title),
                         title: title, authors: authors, coverURL: cover ? "https://x/c.jpg" : nil)
    }

    @Test func closestTitleAndAuthorFirst() {
        let results = [
            proposal("Sherlock Holmes#13 - Hound of the Baskervilles", []),
            proposal("The Hound of the Baskervilles (Dover Thrift Editions)", ["Arthur Conan Doyle"]),
            proposal("The Hound of the Baskervilles", ["Conan Doyle"]),
            proposal("The Hound of the Baskervilles", ["Arthur Conan Doyle"]),
            proposal("A Study in Scarlet", ["Arthur Conan Doyle"]),
        ]
        let ranked = ProviderRanking.rank(results, title: "The Hound of the Baskervilles", authors: ["Arthur Conan Doyle"])
        #expect(ranked.map(\.title) == [
            "The Hound of the Baskervilles", "The Hound of the Baskervilles",
            "The Hound of the Baskervilles (Dover Thrift Editions)",
            "Sherlock Holmes#13 - Hound of the Baskervilles", "A Study in Scarlet",
        ])
        #expect(ranked[0].authors == ["Arthur Conan Doyle"], "exact author beats surname match")
    }

    @Test func tiesKeepProviderOrderAndPlaceholdersDoNotMatch() {
        let a = proposal("Emma", ["Jane Austen"], provider: "a")
        let b = proposal("Emma", ["Jane Austen"], provider: "b")
        #expect(ProviderRanking.rank([a, b], title: "Emma", authors: ["Jane Austen"]).map(\.record.providerID) == ["a", "b"])
        #expect(ProviderRanking.authorScore(["Unknown"], ["Unknown"]) == 0)
        #expect(ProviderRanking.titleScore("THE EMMA!", "emma") > 0.8)
    }
}

@Suite("proposal comparison")
struct ProposalComparisonTests {
    let vocabulary = LibraryVocabulary(authors: ["Arthur Conan Doyle"], tags: ["Classics", "Mystery", "Jazz Age"], series: [], publishers: [])

    func current(_ edit: (inout BookMetadata) -> Void = { _ in }) -> BookMetadata {
        var book = BookMetadata(title: "The Hound of the Baskervilles", titleSort: "Hound of the Baskervilles, The",
                                authors: ["Arthur Conan Doyle"], authorSort: "Doyle, Arthur Conan", tags: ["Classics"],
                                languages: ["English"], comments: "<p>A hound.</p>",
                                identifiers: [BookIdentifier(type: "isbn", value: "111")])
        edit(&book)
        return book
    }

    func proposal(_ edit: (inout MetadataProposal) -> Void = { _ in }) -> MetadataProposal {
        var proposal = MetadataProposal(
            record: ProviderRecord(id: "p:1", providerID: "p", providerName: "P", title: "x"),
            title: "The Hound of the Baskervilles", authors: ["Arthur Conan Doyle"], description: "<p>A spectral hound.</p>",
            publisher: "Penguin", pubdate: PublicationDate(year: 1902, month: 4, day: 1), languages: ["English"], rating: 8,
            identifiers: [BookIdentifier(type: "isbn", value: "222"), BookIdentifier(type: "google", value: "g1")],
            tags: ["Classics", "Detective"], coverURL: "https://x/c.jpg"
        )
        edit(&proposal)
        return proposal
    }

    @Test func defaultsFillEmptyFieldsAndLeavePopulatedOnes() {
        let comparison = ProposalComparison(current: current(), identifiersKnown: true, hasCover: true, proposal: proposal(), vocabulary: vocabulary)
        #expect(comparison.identicalRows.map(\.field) == [.title, .authors, .languages], "identical fields are collapsed")
        #expect(comparison.changedRows.map(\.field) == [.cover, .description, .publisher, .pubdate, .rating, .identifiers, .tags])
        #expect(comparison.row(.cover)?.isOn == false, "the book has a cover")
        #expect(comparison.row(.description)?.isOn == false, "populated: off")
        #expect(comparison.row(.publisher)?.isOn == true, "empty: on")
        #expect(comparison.row(.pubdate)?.isOn == true)
        #expect(comparison.row(.rating)?.isOn == true)
        let identifiers = comparison.row(.identifiers)?.items ?? []
        #expect(identifiers.map(\.id) == ["isbn", "google"])
        #expect(identifiers[0].change == .replace(old: "111") && !identifiers[0].isOn, "a different value is not replaced by default")
        #expect(identifiers[1].change == .add && identifiers[1].isOn, "a missing type is added by default")
        let tags = comparison.row(.tags)?.items ?? []
        #expect(tags.map(\.change) == [.same, .add])
        #expect(tags[1].isOn == false, "the book has tags: new tags start off")
        #expect(Set(comparison.selectedFields) == [.publisher, .pubdate, .rating, .identifiers])
    }

    @Test func editedMergesTagsAndIdentifiersItemByItem() {
        var comparison = ProposalComparison(current: current(), identifiersKnown: true, hasCover: true, proposal: proposal(), vocabulary: vocabulary)
        comparison.set(.tags, item: "Detective", on: true)
        comparison.set(.identifiers, item: "isbn", on: true)
        comparison.set(.identifiers, item: "google", on: false)
        comparison.set(.rating, on: false)
        comparison.set(.cover, on: true)
        let edited = comparison.edited
        #expect(edited.tags == ["Classics", "Detective"], "existing tags are kept")
        #expect(edited.identifiers == [BookIdentifier(type: "isbn", value: "222")])
        #expect(edited.rating == nil)
        #expect(edited.publisher == "Penguin")
        #expect(edited.comments == "<p>A hound.</p>", "the description stays")
        #expect(comparison.coverURL == "https://x/c.jpg")
        #expect(EditableField.changes(from: current(), to: edited) == [.tags, .publisher, .pubdate, .identifiers])
        comparison.setAll(false)
        #expect(!comparison.hasSelection)
        #expect(comparison.edited == current())
    }

    @Test func emptyBookTakesEverythingByDefault() {
        let empty = current {
            $0.authors = ["Unknown"]
            $0.tags = []
            $0.comments = nil
            $0.languages = []
            $0.identifiers = []
        }
        let comparison = ProposalComparison(current: empty, identifiersKnown: true, hasCover: false, proposal: proposal(), vocabulary: vocabulary)
        #expect(comparison.row(.authors)?.isOn == true, "“Unknown” counts as empty")
        #expect(comparison.row(.cover)?.isOn == true)
        #expect(comparison.row(.description)?.isOn == true)
        #expect(comparison.row(.tags)?.items.map(\.isOn) == [true, true])
        #expect(comparison.edited.tags == ["Classics", "Detective"])
        #expect(comparison.edited.identifiers.map(\.type) == ["isbn", "google"])
    }

    @Test func refusalsAreShownBeforeCommitting() {
        let commaBook = current { $0.tags = ["Holmes, Sherlock"] }
        let comparison = ProposalComparison(current: commaBook, identifiersKnown: true, hasCover: false,
                                            proposal: proposal { $0.tags = ["jazz age", "Mys_ery"] }, vocabulary: vocabulary)
        for field in [ProposalField.cover, .pubdate, .identifiers] {
            #expect(comparison.row(field)?.unavailable?.contains("comma") == true, "\(field) needs the full form")
            #expect(comparison.row(field)?.isOn == false)
        }
        #expect(comparison.row(.publisher)?.unavailable == nil, "single-field routes are unaffected")
        let tags = comparison.row(.tags)?.items ?? []
        #expect(tags.first { $0.id == "Mys_ery" }?.unavailable?.contains("rename") == true, "a wildcard would rename “Mystery”")
        var attempt = comparison
        attempt.set(.pubdate, on: true)
        attempt.set(.tags, item: "Mys_ery", on: true)
        #expect(!attempt.selectedFields.contains(.pubdate))
        #expect(!attempt.edited.tags.contains("Mys_ery"))

        let unknownIDs = ProposalComparison(current: current(), identifiersKnown: false, hasCover: true, proposal: proposal(), vocabulary: vocabulary)
        #expect(unknownIDs.row(.identifiers)?.unavailable?.contains("could not be loaded") == true)

        let readOnly = ProposalComparison(current: current(), identifiersKnown: true, hasCover: true, proposal: proposal(), vocabulary: vocabulary, canEdit: false)
        #expect(readOnly.changedRows.allSatisfy { $0.unavailable != nil })
        #expect(!readOnly.hasSelection)
    }

    @Test func seriesAndYearOnlyDates() {
        let comparison = ProposalComparison(
            current: current { $0.pubdate = PublicationDate(year: 1902, month: 3, day: 25) }, identifiersKnown: true, hasCover: true,
            proposal: proposal {
                $0.series = "Sherlock Holmes"
                $0.seriesIndex = 5
                $0.pubdate = PublicationDate(year: 1902, month: 1, day: 1)
                $0.pubdateIsYearOnly = true
            }, vocabulary: vocabulary)
        #expect(comparison.row(.pubdate)?.status == .identical, "a bare year that matches is no change")
        #expect(comparison.row(.series)?.proposed == "Sherlock Holmes #5")
        #expect(comparison.row(.series)?.isOn == true)
        #expect(comparison.edited.series == "Sherlock Holmes" && comparison.edited.seriesIndex == 5)
    }
}
