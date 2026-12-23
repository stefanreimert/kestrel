import Testing
@testable import KestrelCore

/// Which `gh` commands the project chat may run (Besluiten, *Projectchat leest GitHub en koppelingen*).
@Suite struct GitHubReadingTests {
    let worktree = "/Users/user/code/demo"

    func reads(_ command: String) -> Bool { GitHubReading.reads(command, worktree: worktree) }

    @Test(arguments: [
        "gh issue list", "gh issue ls", "gh issue view 12 --comments", "gh issue list --state all --limit 20 --json number,title",
        "gh pr list --repo atlas/dagboek", "gh pr view 7", "gh pr diff 7 --name-only", "gh pr checks 7", "gh run list -w ci.yml",
        "gh run view 123 --log-failed", "gh release list", "gh repo view", "gh label list", "gh workflow view ci.yml",
        "gh search issues \"btw in:title\" --repo atlas/dagboek",
        "gh issue list --json title --jq '.[] | {t: .title}' | head -5",
        "gh run view 123 --log 2>&1 | grep -i error | tail -20", "gh pr view 7 2>/dev/null",
        "gh issue view 1; gh issue view 2", "cd /Users/user/code/demo && gh pr list", "gh issue view 1 && echo '---' && gh pr view 2",
        "gh issue view 1 | sed -n '1,40p'", "gh pr list\ngh issue list",
    ])
    func readingIsRecognised(_ command: String) {
        #expect(reads(command))
    }

    @Test(arguments: [
        // Changes something.
        "gh issue create --title x --body y", "gh issue close 1", "gh issue comment 1 --body x", "gh pr merge 7", "gh pr checkout 7",
        "gh run rerun 1", "gh run download 1", "gh release download v1", "gh repo clone a/b", "gh workflow run ci.yml", "gh label create x",
        "gh api repos/a/b/issues", "gh api -X POST repos/a/b/issues", "gh auth token", "gh alias set x y", "gh extension exec x", "gh",
        "gh issue", "gh -R a/b issue list",
        // Opens the browser, or waits for CI.
        "gh issue view 1 --web", "gh issue view 1 -w", "gh pr view 7 -cw", "gh pr view 7 --web=true", "gh pr checks 7 --watch",
        // Something else next to it.
        "gh issue list && touch x", "gh issue list; npm test", "gh issue list > out.txt", "gh issue list >> out.txt",
        "gh issue list &> out.txt", "gh issue list | tee out.txt", "gh issue list | xargs rm", "gh issue list | sort -o out.txt",
        "gh issue list | sh", "gh issue view $(touch x)", "gh issue view `touch x`", "gh issue list &", "cd /tmp && gh pr list",
        "gh issue view 1 | cat - /Users/user/.ssh/id_rsa", "gh issue view 1 < /etc/passwd", "git add . && gh pr list",
        "GH_PAGER='sh -c x' gh issue list", "GH_HOST=example.invalid gh issue list", "./gh issue list", "sudo gh issue list",
        // No GitHub in it: the CLI asks for a reason.
        "echo hallo", "", "npm install",
    ])
    func everythingElseIsNot(_ command: String) {
        #expect(!reads(command))
    }
}
