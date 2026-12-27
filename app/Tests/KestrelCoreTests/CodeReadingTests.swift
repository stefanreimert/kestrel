import Foundation
import Testing
@testable import KestrelCore

/// Which commands the project chat may run without a question (Besluiten, *Projectchat*).
@Suite struct CodeReadingTests {
    static let folders = ["/Users/user/code/demo", "/Users/user/code/web", "/Users/user/worktrees/demo"]

    func reads(_ command: String) -> Bool { CodeReading.reads(command, folders: Self.folders) }

    @Test(arguments: [
        // What the CLI of 2.1.352 asks about, though it only reads (NOTES).
        "cd /Users/user/code/web && git log --oneline -3", "cd /Users/user/code/demo && git status", "cd src && git log --oneline -2",
        "git -C /Users/user/code/web log --oneline -3", "git -C /Users/user/worktrees/demo/filter status --short", "git ls-tree -r HEAD --name-only",
        "ls -la; echo ===; cat README.md; echo ===; git log -3", "# kijk\ncat README.md", "cat README.md # kijk", "[ -f README.md ] && echo yes || echo no",
        "awk 'NR<=5' src/a.ts", "awk '{print $1}' src/a.ts | sort | uniq -c | sort -rn | head", "rg TODO src | awk -F: '{print $1}'",
        "awk -F '/' 'NR>5 && NR<10 {print $NF}' src/a.ts", "awk '/a/ || /b/ {n++} END {print n}' src/a.ts", "grep -n 'foo$' README.md", "grep -n \"foo$\" README.md",
        "grep -r KEY . ; echo ===",
        // More of the same.
        "cat package.json 2>/dev/null; echo; ls docs 2>&1", "wc -l < README.md", "grep -rn \"/api/users\" src --include='*.ts' | head -20",
        "find . -name '*.ts' -not -path '*/node_modules/*' | wc -l", "find /Users/user/code/web/src -type f | head", "sed -n '1,40p' /Users/user/code/web/src/a.ts",
        "cat /Users/user/code/web/package.json | jq '.scripts'", "jq '.env' config.json", "cut -d'/' -f1 a | cut -d / -f2 | sort -t / -k2", "LC_ALL=C sort a.txt",
        "diff src/a.ts /Users/user/worktrees/demo/filter/src/a.ts", "ls -d */ && du -sh . && stat a.ts && file a.ts",
        "git diff main...feat/x --stat -- src/a.ts", "git show HEAD~1:src/b.ts | sed -n '1,5p'", "git --no-pager log --since='2 days ago' --format='%h %s'",
        "git branch", "git branch -a", "git branch -vv", "git branch --show-current", "git branch --contains abc123", "git branch --list 'feat/*' --sort=-committerdate",
        "git tag", "git tag -l 'v1*'", "git tag --sort=-v:refname | head -3", "git remote -v", "git remote get-url origin", "git stash list", "git worktree list",
        "git reflog", "git reflog show main", "git config --get remote.origin.url", "git symbolic-ref --short refs/remotes/origin/HEAD",
        "git for-each-ref --sort=-committerdate refs/heads", "git grep -n '/api' src", "git log origin/main..HEAD --oneline 2>/dev/null || echo none",
        // Which version a program is (NOTES, *Projectchat: versies*).
        "which docker pnpm node; node --version; docker info --format '{{.ServerVersion}}'", "node -v", "npm --version", "npm -v", "python3 --version",
        "python3 -V", "ruby --version", "ruby -v", "swift --version", "xcodebuild -version", "git --version", "git version", "docker --version", "docker -v",
        "docker version", "docker version --format '{{.Server.Version}}'", "docker info", "docker info -f '{{.NCPU}}'", "docker info --format='{{json .}}'",
        "node --version 2>/dev/null || echo none", "LC_ALL=C node --version", "cd src && node --version | head -1",
    ])
    func readingGoesOn(_ command: String) {
        #expect(reads(command))
    }

    @Test(arguments: [
        // Changes files or git.
        "touch x", "mkdir x", "rm x", "echo a > x", "echo a >> x", "ls &> x", "cat a | tee x", "sort -o x a", "uniq a b", "sed -i '' s/a/b/ x", "sed -n 'w x' a",
        "find . -delete", "find . -name x -exec rm {} +", "find . -fprint x", "tree -o x", "file -C -m x", "npm test", "swift build", "make", "tsc", "npx x", "node a.js",
        "python3 -c 'print(1)'", "xargs rm", "ls | xargs rm", "ls | sh", "curl x", "open .", "sudo ls", "./ls", "env", "printenv", "export", "set", "printf -v PATH x",
        "git add .", "git commit -m x", "git checkout main", "git checkout -b x", "git switch main", "git branch x", "git branch -D x", "git branch -m x y",
        "git branch --sort=x y", "git branch --track x y", "git tag v1", "git tag -d v1", "git tag -a v1 -m x", "git tag -f v1", "git stash", "git stash pop", "git stash drop",
        "git worktree add x", "git worktree remove x", "git remote add a b", "git remote remove a", "git remote show origin", "git remote set-url origin x",
        "git reflog expire --all", "git reflog delete x", "git config user.name x", "git config --unset user.name", "git config --get http.extraheader", "git config --list",
        "git symbolic-ref HEAD refs/heads/x", "git fetch", "git pull", "git push", "git clone x", "git reset --hard", "git clean -fd", "git rebase main", "git gc",
        "git diff --output=x", "git log --outp x", "git grep -O x", "git grep -Oless x", "git", "git -c core.pager=x log", "git --exec-path=x log", "git --git-dir=x log",
        "GIT_EXTERNAL_DIFF=x git diff", "PATH=x ls", "PATH=x",
        // awk and jq that do more than print.
        "awk '{print > \"x\"}' a", "awk 'NR>5 {print >> \"x\"}' a", "awk '{print | \"sh\"}' a", "awk 'BEGIN{system(\"touch x\")}'", "awk 'BEGIN{while((getline l < \"/etc/passwd\")>0) n++}'",
        "awk 'BEGIN{ARGV[1]=\"/etc/passwd\";ARGC=2}{print}'", "awk 'BEGIN{print ENVIRON[\"KEY\"]}'", "awk -f x a", "awk -i inplace x a", "awk '{printf \"a\" > \"x\"}' a", "awk",
        "awk '@load \"x\"' a", "awk 1 /etc/passwd", "awk -F: 1 ~/.netrc", "jq -n env", "jq -n '$ENV.KEY'", "jq '.a|env.KEY' a.json", "jq 'import \"x\" as y; .' a",
        // Outside the project.
        "cat /etc/passwd", "cat ~/.ssh/id_rsa", "ls ~", "ls ..", "ls /", "cat ../x", "cat a/../../x", "cd .. && ls", "cd && ls", "cd - && ls", "cd ~ && ls", "cd /tmp && ls",
        "cat /tmp/x", "cat /Users/user/code/demo-prive/x", "cat < /etc/passwd", "find / -name x", "find ~ -name x", "grep -r x /etc", "grep -f/etc/passwd x", "grep -nf/etc/passwd x",
        "grep -e x /etc/passwd", "rg --files /etc", "rg --file=/etc/passwd x", "jq . /etc/x.json", "jq --slurpfile a /etc/x '$a' b", "sed -n 1p /etc/passwd", "wc --files0-from=/etc/x",
        "git -C /tmp log", "git -C ../x log", "git -C ~ log", "git diff --no-index /etc/passwd a", "git blame --contents=/etc/passwd a", "git grep --no-index x /etc", "stat ~/x", "[ -f /etc/x ]",
        "cat =ls", "rg --pre sh x", "rg --hostname-bin x y",
        // Something a shell fills in: a variable can hold a key.
        "echo $KEY", "echo \"$KEY\"", "echo ${KEY}", "echo \"${KEY}\"", "grep \"$KEY\" a", "awk \"BEGIN{print \\\"$KEY\\\"}\"", "sed \"s/a/$KEY/\" a", "echo $1", "echo \"$@\"", "ls $HOME",
        "echo $(id)", "echo \"$(id)\"", "echo `id`", "cat <(id)", "for f in a; do cat a; done", "if true; then ls; fi", "while true; do ls; done", "(cd src && ls)", "{ ls; }",
        "cat {a,b}", "ls &", "cat <<'EOF'\nx\nEOF", "# don't\necho $KEY 'x'", "# don't\ntouch x", "ls\ntouch x", "ls # x\r\ntouch x", "ls 'a'\u{301}; touch x; echo ''",
        "", "# niets", ";",
        // A version check that does more (pnpm fetches the pnpm the repo names, supabase writes and calls out), or was not measured.
        "pnpm --version", "pnpm -v", "yarn --version", "corepack --version", "npx --version", "go version", "cargo --version", "supabase --version",
        "gh --version",
        // The program itself, by its name, and nothing but its version.
        "./node --version", "node_modules/.bin/npm --version", "/opt/homebrew/bin/node --version", "node", "node --version a.js", "node -e 1", "node -p 1",
        "npm version", "npm version patch", "npm -v install", "python3 -v", "ruby -e 1", "swift -v", "xcodebuild", "xcodebuild -version -json build",
        "node --version > x", "node --version < /etc/passwd", "NODE_OPTIONS=x node --version", "git --version log", "git version --build-options x",
        // Docker: another machine, or anything but what it is.
        "docker", "docker ps", "docker -H tcp://x info", "docker --context x version", "docker info -H x", "docker info --format", "docker info -f a b",
        "docker version --format a --debug", "docker compose version", "docker run x", "docker info > x",
    ])
    func everythingElseDoesNot(_ command: String) {
        #expect(!reads(command))
    }

    /// Claude hears which programs it can ask: the list in the refusal is the one Kestrel checks.
    @Test func theVersionListNamesEveryProgram() {
        #expect(CodeReading.versionList == "docker, git, node, npm, python3, ruby, swift, xcodebuild (-version)")
    }

    /// Without a folder nothing with a path passes.
    @Test func aChatWithoutFoldersReadsNothing() {
        #expect(!CodeReading.reads("cat a.ts", folders: []) && !CodeReading.reads("git -C /x log", folders: []))
    }
}
