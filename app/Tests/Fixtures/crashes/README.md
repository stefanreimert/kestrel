# Fixtures: crashrapporten van macOS

Opgenomen op 19 december 2026 op macOS 27.2.1 met een proefversie van Kestrel die expres crashte: een index buiten
een array (`index-out-of-range.ips`) en een Objective-C-exception (`exception.ips`).

Opgeschoond: alleen de velden die Kestrel leest, plus een paar die nooit naar buiten mogen (`crashReporterKey`,
`bootSessionUUID`, `modelCode`, `userID`, `procPath`) met verzonnen waarden; `CrashReportTests` bewaakt dat ze niet in
een GitHub-issue komen. Van de andere threads staat er één in, ingekort. Doe dat ook bij een nieuwe opname.
