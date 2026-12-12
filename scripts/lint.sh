#!/bin/bash
# Checks the Swift code with `swift format lint` (part of the Swift toolchain) against `.swift-format`.
#
# Only the rules count: layout findings from the pretty printer (indentation, line length, blank lines, spacing,
# trailing commas) are left out, because the code keeps its own hand-made layout. Run it from anywhere; it exits
# non-zero when a rule is broken or a file does not parse.
#
# Rules that are off in `.swift-format`, because the code does it on purpose:
#   DoNotUseSemicolons                   short one-liners such as `{ a = b; c = nil }`
#   OrderedImports                       system frameworks first, then KestrelCore
#   NoAccessLevelOnExtensionDeclaration  `private extension String { … }`
#   OneVariableDeclarationPerLine        pairs such as `let l = waits(lhs), r = waits(rhs)`
#   OneCasePerLine                       `case open = "OPEN", closed = "CLOSED", merged = "MERGED"`
#   ReplaceForEachWithForLoop            `subviews.forEach { $0.removeFromSuperview() }`
set -uo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
layout='\[(AddLines|EndOfLineComment|Indentation|LineLength|RemoveLine|Spacing|SpacingCharacter|TrailingComma|TrailingWhitespace)\]'

output="$(swift format lint --recursive --parallel --configuration "$root/.swift-format" \
    "$root/app/Package.swift" "$root/app/Sources" "$root/app/Tests" 2>&1)"
status=$?

findings="$(printf '%s\n' "$output" | grep -E 'warning:|error:' | grep -v -E "$layout" | sed "s|^$root/||" | sort -u)"

if [ -n "$findings" ]; then
    printf '%s\n' "$findings"
    echo "swift format lint: $(printf '%s\n' "$findings" | wc -l | tr -d ' ') finding(s)." >&2
    exit 1
fi
if [ "$status" -ne 0 ]; then
    printf '%s\n' "$output" >&2
    echo "swift format lint failed (exit $status)." >&2
    exit "$status"
fi
echo "swift format lint: no findings."
