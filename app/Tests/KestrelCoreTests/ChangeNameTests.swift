import Foundation
import Testing
@testable import KestrelCore

/// Names of branch, commit and pull request (Besluiten, *Namen van branch, commit en PR*).
@Suite struct ChangeNameTests {
    @Test func kindFromTheFirstWords() {
        #expect(ChangeKind.guess(from: "Voeg Apple Pay toe als betaalmethode") == .feat)
        #expect(ChangeKind.guess(from: "Fix de afronding van kortingen") == .fix)
        #expect(ChangeKind.guess(from: "De checkout crasht bij een lege mand") == .fix)
        #expect(ChangeKind.guess(from: "Documentatie voor de API bijwerken") == .docs)
        #expect(ChangeKind.guess(from: "Routing omzetten naar react-router v6") == .refactor)
        #expect(ChangeKind.guess(from: "Maak de zoekpagina sneller") == .perf)
        #expect(ChangeKind.guess(from: "Tests voor de winkelmand") == .test)
        #expect(ChangeKind.guess(from: "chore: dependencies bijwerken") == .chore)
        #expect(ChangeKind.guess(from: "refactor(WEB-48): Move routes") == .refactor)
        // Only the first words: tests at the end of a feature do not count.
        #expect(ChangeKind.guess(from: "Voeg een exportknop toe aan het overzicht van alle ritten van vandaag en draai de tests") == .feat)
        #expect(ChangeKind.find(in: "Een nieuwe pagina") == nil)
    }

    @Test func errorMessagesAreNoFix() {
        #expect(ChangeKind.guess(from: "Foutmeldingen onder het veld tonen") == .feat)
        #expect(ChangeKind.guess(from: "Toon een fout-melding bij een leeg veld") == .feat)
        #expect(ChangeKind.guess(from: "Foutafhandeling voor de import") == .feat)
        #expect(ChangeKind.guess(from: "Add error messages to the form") == .feat)
        #expect(ChangeKind.guess(from: "De gebruiker krijgt een foutmelding bij een leeg veld") == .feat)
        // Another word in the text still decides.
        #expect(ChangeKind.guess(from: "Tests voor de foutmeldingen") == .test)
        #expect(ChangeKind.guess(from: "Fix de foutmelding bij het inloggen") == .fix)
        #expect(ChangeKind.guess(from: "De foutmelding bij het inloggen is fout") == .fix)
        // Someone who runs into the message reports a fault.
        #expect(ChangeKind.guess(from: "Ik krijg een foutmelding bij het opslaan") == .fix)
        #expect(ChangeKind.guess(from: "Opslaan geeft een foutmelding") == .fix)
        #expect(ChangeKind.guess(from: "I get an error message when saving") == .fix)
        // An error itself stays a fix.
        #expect(ChangeKind.guess(from: "Fouten in de afronding") == .fix)
        #expect(ChangeKind.guess(from: "Error when saving a trip") == .fix)
        let message = "Voeg validatie toe aan het bestelformulier en het adresformulier. Foutmeldingen onder het veld."
        #expect(BranchName.conventional(from: "Formulieren valideren", message: message) == "feat/formulieren-valideren")
    }

    @Test func issuesFromTextAndLinks() {
        #expect(IssueRef.find(in: "Los #48 op") == IssueRef("#48"))
        #expect(IssueRef.find(in: "WEB-48: routing omzetten") == IssueRef("WEB-48"))
        #expect(IssueRef.find(in: "Zie https://github.com/example/demo/issues/12 voor de fout")?.text == "#12")
        #expect(IssueRef.find(in: "https://gitlab.com/example/demo/-/issues/9")?.text == "#9")
        #expect(IssueRef.find(in: "https://example.atlassian.net/browse/web-48")?.text == "WEB-48")
        #expect(IssueRef.find(in: "https://linear.app/example/issue/ENG-7/iets")?.text == "ENG-7")
        // No issues: encodings, standards, plain numbers.
        #expect(IssueRef.find(in: "Lees het bestand als UTF-8 en sorteer volgens ISO-8601") == nil)
        #expect(IssueRef.find(in: "Maak 2 knoppen") == nil)
        #expect(IssueRef.find(in: "kleur#48") == nil)
        // Nor what a pasted log or stack says in a code block, closed or not.
        #expect(IssueRef.find(in: "Dit ging mis:\n```\nclosure #1 in f()\n```\nLos het op") == nil)
        #expect(IssueRef.find(in: "Dit ging mis:\n```\nclosure #1 in f()") == nil)
        #expect(IssueRef.find(in: "```\nclosure #1 in f()\n```\nZie #48")?.text == "#48")
    }

    @Test func issueField() {
        #expect(IssueRef("48")?.text == "#48")
        #expect(IssueRef(" #48 ")?.text == "#48")
        #expect(IssueRef("web-48")?.text == "WEB-48")
        #expect(IssueRef("") == nil)
        #expect(IssueRef("geen") == nil)
        #expect(IssueRef("-") == nil)
        #expect(IssueRef("SHA-256") == nil)
        #expect(IssueRef("#48")?.bodyLine == "Closes #48")
        #expect(IssueRef("WEB-48")?.bodyLine == "Issue: WEB-48")
        #expect(IssueRef("#48")?.branchPart == "48")
    }

    @Test func titles() {
        #expect(ChangeTitle.compose(kind: .refactor, issue: IssueRef("WEB-48"), subject: " Move routes ")
                == "refactor(WEB-48): Move routes")
        #expect(ChangeTitle.compose(kind: .fix, issue: nil, subject: "Round discounts") == "fix: Round discounts")
        #expect(ChangeTitle.parse("fix(#48): Round discounts") == ChangeTitle(kind: .fix, issue: IssueRef("#48"), subject: "Round discounts"))
        #expect(ChangeTitle.parse("feat!: Breaking")?.kind == .feat)
        #expect(ChangeTitle.parse("style: Spaces")?.kind == nil)
        #expect(ChangeTitle.parse("Note: something") == nil)
        #expect(ChangeTitle.parse("Round discounts") == nil)

        let message = "fix(#48): Round discounts\n\nUse cents."
        #expect(ChangeTitle.retag(message, kind: .refactor, issue: IssueRef("WEB-1")) == "refactor(WEB-1): Round discounts\n\nUse cents.")
        #expect(ChangeTitle.retag("Round discounts", kind: .fix, issue: nil) == "fix: Round discounts")
    }

    @Test func branchOfANewAgent() {
        #expect(BranchName.conventional(from: "Valuta-omrekening") == "feat/valuta-omrekening")
        #expect(BranchName.conventional(from: "WEB-48 Routing omzetten") == "refactor/WEB-48-routing-omzetten")
        #expect(BranchName.conventional(from: "Fix de afronding (#48)") == "fix/48-de-afronding")
        #expect(BranchName.conventional(from: "Kortingen", message: "Zie https://github.com/example/demo/issues/7: fix de afronding")
                == "fix/7-kortingen")
        #expect(BranchName.conventional(from: "!!!") == "feat/agent")
    }

    @Test func branchAtThePush() {
        #expect(BranchName.retag("feat/routing-omzetten", kind: .refactor, issue: IssueRef("WEB-48")) == "refactor/WEB-48-routing-omzetten")
        #expect(BranchName.retag("refactor/WEB-48-routing", kind: .refactor, issue: IssueRef("WEB-49")) == "refactor/WEB-49-routing")
        #expect(BranchName.retag("refactor/WEB-48-routing", kind: .fix, issue: nil) == "fix/routing")
        #expect(BranchName.retag("fix/48-afronding", kind: .fix, issue: IssueRef("#48")) == "fix/48-afronding")
        // From before v0.24.0.
        #expect(BranchName.retag("kestrel/valuta", kind: .feat, issue: nil) == "feat/valuta")
        // A name you chose yourself stays.
        #expect(BranchName.retag("mijn-branch", kind: .fix, issue: nil) == nil)
        #expect(BranchName.retag("stefan/proef", kind: .fix, issue: nil) == nil)

        #expect(BranchName.issue(in: "refactor/WEB-48-routing") == IssueRef("WEB-48"))
        #expect(BranchName.issue(in: "feat/2-factor") == nil)
        #expect(BranchName.issue(in: "feat/routing") == nil)
    }
}
